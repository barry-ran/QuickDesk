// Copyright 2026 QuickDesk Authors
#include "AccessPolicy.h"
#include "DevicePresence.h"
#include "AccessManager.h"
#include <QSettings>
#include <QTemporaryDir>
#include <QTcpServer>
#include <QTcpSocket>
#include "AccessVault.h"
#include <QtTest>
using namespace quickdesk::access;

class AccessTest : public QObject {
    Q_OBJECT
private slots:
    void accessCodeRotationDuringReconnect()
    {
        AccessCodeSync sync;
        const QString id = "123456789";
        const auto first = sync.begin(id, "previous");
        QVERIFY(first);
        // Reconnect and the refresh timer can both fire before the old PUT
        // completes. Only the latest host code should be sent afterwards.
        QVERIFY(!sync.begin(id, "previous"));
        QVERIFY(!sync.begin(id, "intermediate"));
        QVERIFY(!sync.begin(id, "current"));
        QCOMPARE(sync.finish(first, id, "current", true), AccessCodeSync::Result::Changed);
        const auto latest = sync.begin(id, "current");
        QVERIFY(latest);
        QVERIFY(!sync.begin(id, "current"));
        QCOMPARE(sync.finish(latest, id, "current", true), AccessCodeSync::Result::Synced);
        QVERIFY(!sync.begin(id, "current"));
    }

    void accessCodeUploadFailureKeepsLatestCodeRetryable()
    {
        AccessCodeSync sync;
        const QString id = "123456789";
        const auto initial = sync.begin(id, "first");
        QCOMPARE(sync.finish(initial, id, "first", true), AccessCodeSync::Result::Synced);
        const auto next = sync.begin(id, "second");
        QVERIFY(!sync.begin(id, "first"));
        // Even a lost response can mean the server wrote "second". Do not
        // trust the previously confirmed "first" after another PUT started.
        QCOMPARE(sync.finish(next, id, "first", false), AccessCodeSync::Result::Changed);
        const auto restore = sync.begin(id, "first");
        QVERIFY(restore);
        QCOMPARE(sync.finish(restore, id, "first", false), AccessCodeSync::Result::Failed);
        QVERIFY(sync.begin(id, "first"));
    }

    void reattachingSameHostDoesNotReleasePendingUpload()
    {
        AccessCodeSync sync;
        const QString id = "123456789";
        const auto previous = sync.begin(id, "previous");
        sync.hostReattached();
        QVERIFY(!sync.begin(id, "current"));
        QCOMPARE(sync.finish(previous, id, "current", true), AccessCodeSync::Result::Changed);
        const auto current = sync.begin(id, "current");
        QVERIFY(current);
        sync.hostReattached();
        QVERIFY(!sync.begin(id, "current"));
        QCOMPARE(sync.finish(current, id, "current", false), AccessCodeSync::Result::Changed);
        QVERIFY(sync.begin(id, "current"));
    }

    void accessCodeUploadIsScopedToHostIdentity()
    {
        AccessCodeSync sync;
        const QString id = "123456789";
        const auto old = sync.begin(id, "code");
        sync.reset();
        const auto replacement = sync.begin(id, "code");
        QVERIFY(replacement);
        QCOMPARE(sync.finish(old, id, "code", true), AccessCodeSync::Result::Ignored);
        QVERIFY(!sync.begin(id, "new"));
        QCOMPARE(sync.finish(replacement, {}, {}, true), AccessCodeSync::Result::Ignored);
        const auto active = sync.begin(id, "code");
        QVERIFY(active);
        const auto other = sync.begin("987654321", "other");
        QVERIFY(other);
        QCOMPARE(sync.finish(active, "987654321", "other", true), AccessCodeSync::Result::Ignored);
        QCOMPARE(sync.finish(other, "987654321", "other", true), AccessCodeSync::Result::Synced);
    }

    void renewOnlyOnceBeforeSignalAuthentication()
    {
        PendingSignalRequests pending;
        QJsonObject request{{"connectionId", "first"}, {"deviceId", "123456789"},
                            {"accessCode", "fixture"}, {"signalToken", "old"},
                            {"sessionRole", "preview"}, {"wallPreview", true}};
        pending.remember(request);
        QVERIFY(pending.onState("first", "reconnecting", "Network error").isEmpty());
        auto retry = pending.onState("first", "failed", "AUTH_INVALID");
        QVERIFY(!retry.contains("signalToken"));
        request.remove("signalToken");
        QCOMPARE(retry, request);
        QVERIFY(pending.onState("first", "failed", "AUTH_INVALID").isEmpty());
        QVERIFY(pending.onState("replacement", "failed", "AUTH_INVALID").isEmpty());
    }

    void neverRenewSingleUseGrants()
    {
        PendingSignalRequests pending;
        for (const auto* code : {"QDI1-invite", "QDL1-local", "QDT1-trust", ""}) {
            pending.remember({{"connectionId", "id"}, {"accessCode", code}, {"signalToken", "fixture"}});
            QVERIFY(pending.onState("id", "failed", "AUTH_INVALID").isEmpty());
        }
        pending.remember({{"connectionId", "id"}, {"accessCode", "ordinary"}, {"signalToken", "QDL1-local"}});
        QVERIFY(pending.onState("id", "failed", "AUTH_INVALID").isEmpty());
    }

    void forgetSignalCredentialsAtSessionBoundaries()
    {
        PendingSignalRequests pending;
        for (const auto* id : {"authenticated", "offline", "cancelled", "different", "stale"}) {
            pending.remember({{"connectionId", id}, {"accessCode", "fixture"}, {"signalToken", "old"}});
        }
        QVERIFY(pending.onState("authenticated", "connected", {}).isEmpty());
        QVERIFY(pending.onState("offline", "failed", "HOST_OFFLINE").isEmpty());
        pending.remove("cancelled");
        for (const auto* id : {"authenticated", "offline", "cancelled"}) {
            QVERIFY(pending.onState(id, "failed", "AUTH_INVALID").isEmpty());
        }
        QVERIFY(!pending.onState("different", "failed", "AUTH_INVALID").isEmpty());
        pending.clear();
        QVERIFY(pending.onState("stale", "failed", "AUTH_INVALID").isEmpty());
    }

    void normalizeSignalRenewalErrors()
    {
        QCOMPARE(signalVerificationError(503, {}), "SERVICE_UNAVAILABLE");
        QCOMPARE(signalVerificationError(0, {}), "NETWORK_ERROR");
        QCOMPARE(signalVerificationError(0, "SESSION_CHANGED"), "SESSION_CHANGED");
        QCOMPARE(signalVerificationError(429, "TOO_MANY_ATTEMPTS"), "TOO_MANY_ATTEMPTS");
        QCOMPARE(signalVerificationError(401, "INVALID_CODE"), "INVALID_CODE");
        QCOMPARE(signalVerificationError(200, "INVALID_RESPONSE"), "AUTH_INVALID");
        QCOMPARE(signalVerificationError(400, "untrusted-detail"), "AUTH_INVALID");
    }

    void noDowngrade()
    {
        for (int status : {0, 400, 401, 403, 409, 410, 429, 500, 503}) {
            QCOMPARE(support(status, {}), Support::Unknown);
        }
        for (int status : {404, 405, 501}) {
            QCOMPARE(support(status, {}), Support::Legacy);
        }
        QJsonObject caps{{"version", 2}, {"online", true}, {"host_supported", false}};
        QCOMPARE(support(200, caps), Support::Restricted);
        caps["access_code_enabled"] = true;
        QCOMPARE(support(200, caps), Support::Restricted);
        caps["legacy_host"] = true;
        QCOMPARE(support(200, caps), Support::Legacy);
        caps["host_supported"] = true;
        QCOMPARE(support(200, caps), Support::Ready);
        caps["legacy_account"] = true;
        QVERIFY(legacyOwner(200, caps));
        QVERIFY(!legacyOwner(403, caps));
        caps["access_code_enabled"] = false;
        QVERIFY(!legacyOwner(200, caps));
        caps["access_code_enabled"] = true;
        caps["legacy_account"] = false;
        caps["host_supported"] = false;
        QVERIFY(!legacyOwner(200, caps));
        caps["legacy_account"] = true;
        caps["online"] = false;
        QVERIFY(!legacyOwner(200, caps));
        QCOMPARE(support(200, caps), Support::Offline);
    }
    void presenceRecovery()
    {
        quickdesk::DevicePresence cache;
        QVariantList rows;
        const QString id = QStringLiteral("123456789");
        const QJsonArray online{QJsonObject{{"device_id", id}, {"online", true}, {"logged_in", true}}};
        QVERIFY(cache.applyList(cache.revision(), online, 0, rows));
        QVERIFY(!cache.due(29999, cache.openIntervalMs));
        QVERIFY(cache.due(30000, cache.openIntervalMs));
        QVERIFY(cache.due(60000, cache.refreshIntervalMs));

        // A late success must not overwrite an explicit HOST_OFFLINE.
        const auto revision = cache.revision();
        QVERIFY(cache.markOffline(id, revision, rows));
        QVERIFY(!cache.applyList(revision, online, 200, rows));
        QVERIFY(!rows.first().toMap()["online"].toBool());
        QVERIFY(cache.applyList(cache.revision(), online, 300, rows));
        QVERIFY(!cache.markOffline(id, revision, rows));
        QVERIFY(rows.first().toMap()["online"].toBool());

        // An unavailable or malformed snapshot never empties the catalog.
        QVERIFY(!cache.applyList(cache.revision(), QJsonValue(), 50000, rows));
        QVERIFY(!cache.applyList(cache.revision(), QJsonArray{QJsonObject{}}, 60000, rows));
        QVERIFY(!cache.expire(120299));
        QVERIFY(cache.expire(120300));
        auto stale = cache.visibleRows(rows).first().toMap();
        QVERIFY(stale["presence_unknown"].toBool());
        QVERIFY(!stale.contains("online"));
        QVERIFY(!stale.contains("logged_in"));
        QVERIFY(rows.first().toMap()["online"].toBool());
        QVERIFY(cache.applyList(cache.revision(), online, 130000, rows));
        QVERIFY(!cache.unknown());
    }

    void presencePollingWithoutFocus()
    {
        const QJsonArray list{
            QJsonObject{{"device_id", "123456789"}, {"online", true}, {"logged_in", true}},
            QJsonObject{{"device_id", "987654321"}, {"online", false}, {"logged_in", false}}
        };

        // Both visible and tray polling must keep unchanged lists fresh.
        for (const bool visible : {true, false}) {
            quickdesk::DevicePresence cache;
            QVariantList rows;
            QVERIFY(cache.applyList(cache.revision(), list, 0, rows));
            const qint64 interval = visible ? 60000 : 90000;
            QVERIFY(!cache.pollDue(interval - 1, visible));
            QVERIFY(cache.pollDue(interval, visible));
            int requests = 0;
            for (qint64 now = 10000; now <= 360000; now += 10000) {
                QVERIFY(!cache.expire(now));
                if (cache.pollDue(now, visible)) {
                    cache.requestStarted(now);
                    ++requests;
                    QVERIFY(!cache.applyList(cache.revision(), list, now + 50, rows));
                }
                QVERIFY(!cache.unknown());
            }
            QCOMPARE(requests, visible ? 5 : 3);
        }
    }

    void failedTrayRefreshDoesNotExtendPresence()
    {
        quickdesk::DevicePresence cache;
        QVariantList rows;
        const QJsonArray list{QJsonObject{{"device_id", "123456789"}, {"online", true}, {"logged_in", true}}};
        QVERIFY(cache.applyList(cache.revision(), list, 0, rows));
        cache.requestStarted(90000);
        QVERIFY(!cache.applyList(cache.revision(), QJsonValue(), 95000, rows));
        QVERIFY(!cache.pollDue(100000, false));
        QVERIFY(cache.pollDue(100000, true));
        cache.changed();
        QVERIFY(cache.expire(120000));
        QVERIFY(cache.pollDue(120000, false));
        cache.requestStarted(120000);
        QVERIFY(cache.visibleRows(rows).first().toMap()["presence_unknown"].toBool());
        QVERIFY(cache.applyList(cache.revision(), list, 120100, rows));
        QVERIFY(!cache.unknown());
        cache.reset();
        QVERIFY(cache.pollDue(120200, false));
    }

    void staleDeviceResponses()
    {
        quickdesk::DevicePresence cache;
        QVariantList rows;
        const QJsonArray devices{QJsonObject{{"device_id", "123456789"}, {"online", true}, {"logged_in", true}}};
        auto request = cache.revision();
        cache.changed();
        QVERIFY(!cache.applyList(request, devices, 1, rows));
        request = cache.revision();
        cache.confirmed(2);
        QVERIFY(!cache.applyList(request, devices, 3, rows));
        request = cache.revision();
        cache.reset();
        QVERIFY(!cache.applyList(request, devices, 4, rows));
        QVERIFY(rows.isEmpty());
        QCOMPARE(support(200, {{"version", 2}}), Support::Unknown);
        QCOMPARE(support(404, {{"code", "DEVICE_NOT_FOUND"}}), Support::Unknown);
    }

    void proofAndRoles()
    {
        QJsonObject grant{{"session_code", "QDI1-01234567890123456789012345"},
                          {"invite_role", "view"}, {"signal_token", "local-fake"}};
        QVERIFY(validGrant(grant, "view"));
        QVERIFY(!validGrant(grant, "control"));
        grant["signal_token"] = "";
        QVERIFY(!validGrant(grant, "view"));
        QVERIFY(canGrant("control", "file"));
        QVERIFY(!canGrant("view", "file"));
        QCOMPARE(wallCeiling("view"), "view");
        QCOMPARE(wallCeiling("control"), "control");
        QVERIFY(wallCeiling("file").isEmpty());
        QVERIFY(!canGrant("file", "control"));
        QVERIFY(!canGrant("control", "unknown"));
    }
    void input()
    {
        QVERIFY(validDevice("123456789"));
        QVERIFY(!validDevice("../.."));
        QVERIFY(validPassword("sample-long-1"));
        QVERIFY(!validPassword("short1"));
        QVERIFY(!validPassword(QString(80, 'x') + "3"));
        QVERIFY(!validPassword("QDI1-fake-example-1"));
    }
    void localAccessService()
    {
        using quickdesk::AccessManager;
        QTcpServer server;
        QVERIFY(server.listen(QHostAddress::LocalHost, 0));
        QString origin = "http://127.0.0.1:" + QString::number(server.serverPort()) + "/";
        const QString device = "123456789";
        const QJsonObject session{{"session_code", "QDI1-01234567890123456789012345"},
                                  {"invite_role", "view"}, {"signal_token", "one-shot"}};
        int connects = 0;
        int owners = 0;
        int cancels = 0;
        int caps = 200;
        bool sharing = false;
        bool requests = false;
        int rejected = 0;
        QTemporaryDir settings;
        QVERIFY(settings.isValid());
        QCoreApplication::setOrganizationName("QuickDeskAccessTests");
        QSettings::setDefaultFormat(QSettings::IniFormat);
        QSettings::setPath(QSettings::IniFormat, QSettings::UserScope, settings.path());
        const auto vault = vaultKey(origin, 7, device);
        const auto expires = QDateTime::currentDateTimeUtc().addDays(7).toString(Qt::ISODate)
                                 .replace("Z", ".123456789Z");
        QJsonObject trust{{"id", "grant-7"}, {"secret", "test-secret"}, {"role", "view"},
                          {"expires_at", expires}};
        struct TestStore {
            QMutex mutex;
            QHash<QString, QJsonObject> records;
        };
        const auto store = QSharedPointer<TestStore>::create();
        const TrustStore memory{
            [store](const QString& key) {
                QMutexLocker lock(&store->mutex);
                return store->records.value(key);
            },
            [store](const QString& key, const QJsonObject& data) {
                QMutexLocker lock(&store->mutex);
                store->records.insert(key, data);
                return true;
            },
            [store](const QString& key) {
                QMutexLocker lock(&store->mutex);
                store->records.remove(key);
                return true;
            }};
        QJsonObject approval;
        bool revoked = false;
        QString result;
        QString received;
        QList<QByteArray> unexpected;
        connect(&server, &QTcpServer::newConnection, this, [&]() {
            auto* socket = server.nextPendingConnection();
            connect(socket, &QTcpSocket::readyRead, socket, [&, socket, buf = QByteArray()]() mutable {
                buf.append(socket->readAll());
                auto end = buf.indexOf("\r\n\r\n");
                if (end < 0) {
                    return;
                }
                const auto head = buf.left(end).toLower();
                const auto path = head.split(' ').value(1);
                const auto body = buf.mid(end + 4);
                const auto length = QRegularExpression("content-length: ([0-9]+)")
                    .match(QString::fromLatin1(head)).captured(1).toInt();
                if (body.size() < length) {
                    return;
                }
                auto data = QJsonDocument::fromJson(body).object();
                QJsonObject reply;
                int status = 200;
                if (path.endsWith("/capabilities")) {
                    status = caps;
                    reply = {{"version", 2}, {"host_supported", true}, {"online", true},
                             {"password_set", true}, {"allow_requests", true}};
                } else if (path.endsWith("/settings")) {
                    if (!head.contains("authorization: bearer host-test-only")) {
                        unexpected << path;
                    }
                    reply = {{"password_set", true}, {"allow_requests", requests}, {"access_code_enabled", true}};
                } else if (path.endsWith("/connect")) {
                    ++connects;
                    reply = session;
                    if (data.value("method") == "trusted") {
                        if (data.value("trust_id") != trust.value("id") ||
                            data.value("trust_secret") != trust.value("secret") || data.value("role") != "view") {
                            unexpected << path;
                        }
                        if (revoked) {
                            status = 403;
                            reply = {{"code", "TRUST_INVALID"}};
                        } else {
                            trust.insert("secret", "rotated-test-secret");
                            reply.insert("trust", trust);
                        }
                    } else if (data.value("password") != "only-test123" || head.contains("authorization:")) {
                        unexpected << path;
                    }
                } else if (path.endsWith("/requests") && head.startsWith("get ")) {
                    QJsonArray pending;
                    if (!rejected) {
                        pending.append(QJsonObject{{"id", "incoming"}, {"role", "view"}, {"trust_days", 7},
                           {"expires_at", QDateTime::currentDateTimeUtc().addSecs(60).toString(Qt::ISODate)}});
                    }
                    reply = {{"items", pending}};
                } else if (path.endsWith("/incoming/decision")) {
                    if (!data.value("allow").isBool() || data.value("allow").toBool() ||
                        data.value("trust_days").toInt() != 0) {
                        unexpected << path;
                    }
                    ++rejected;
                    status = 204;
                } else if (path.endsWith("/trusted")) {
                    reply = {{"items", QJsonArray{}}};
                } else if (path.endsWith("/requests")) {
                    approval = data;
                    status = 201;
                    reply = {{"id", "pending-id"}, {"poll_token", "test-poll-token"}};
                } else if (path.endsWith("/pending-id/cancel")) {
                    ++cancels;
                    status = 204;
                } else if (path.endsWith("/pending-id/poll")) {
                    reply = session;
                    reply.insert("status", "approved");
                    if (approval.value("trust_days").toInt() > 0) {
                        reply.insert("trust", trust);
                    }
                } else {
                    unexpected << path;
                    status = 400;
                }
                const auto bytes = status == 204 ? QByteArray() : QJsonDocument(reply).toJson(QJsonDocument::Compact);
                socket->write("HTTP/1.1 " + QByteArray::number(status) + " Mock\r\nConnection: close\r\n"
                              "Content-Type: application/json\r\nContent-Length: " + QByteArray::number(bytes.size())
                              + "\r\n\r\n" + bytes);
                socket->disconnectFromHost();
            });
        });
        auto endpoint = [&]() {
            return AccessManager::Endpoint{origin, origin, 7, {}, device, "host-test-only", true, sharing};
        };
        AccessManager manager(endpoint, [&](const QUrl& url, const QByteArray& body, AccessManager::Reply respond) {
            ++owners;
            QVERIFY(url.path().endsWith("/me/devices/123456789/access/connect"));
            QVERIFY(!body.contains("password"));
            respond(200, session);
        }, nullptr, memory);
        manager.attachHost(origin);
        QTRY_VERIFY(manager.settings().value("password").toBool());
        const auto done = [&](const QString& reason, const QString&, const QString& token) {
            result = reason.isEmpty() ? "ok" : reason;
            received = token;
        };
        manager.start(device, "password", "view", "only-test123", 0, done);
        QTRY_COMPARE(result, "ok");
        QCOMPARE(received, "one-shot");
        QCOMPARE(connects, 1);
        result.clear();
        manager.start(device, "password", "control", "only-test123", 0, done);
        QTRY_COMPARE(result, "INVALID_RESPONSE");
        QVERIFY(received.isEmpty());
        result.clear();
        manager.start(device, "owner", "view", {}, 0, done);
        QTRY_COMPARE(result, "ok");
        QCOMPARE(owners, 1);
        result.clear();
        caps = 404;
        manager.start(device, "owner", "view", {}, 0, done);
        QTRY_COMPARE(result, "LEGACY_ACCOUNT");
        result.clear();
        caps = 403;
        manager.start(device, "owner", "view", {}, 0, done);
        QTRY_VERIFY(!result.isEmpty());
        QVERIFY(result != "LEGACY_ACCOUNT");
        QCOMPARE(owners, 1);
        result.clear();
        caps = 200;
        QSignalSpy waiting(&manager, &AccessManager::awaitingDecision);
        manager.start(device, "request", "view", {}, 7, done);
        QTRY_COMPARE(waiting.count(), 1);
        manager.cancel(device);
        QTRY_COMPARE(cancels, 1);
        QVERIFY(result.isEmpty());
        manager.start(device, "request", "view", {}, 0, done);
        QTRY_COMPARE(waiting.count(), 2);
        QTRY_COMPARE(result, "ok");
        QVERIFY(manager.grantedDevices().isEmpty());

        // A seven-day approval updates the same selection, even before another
        // capability lookup. Only display metadata crosses the QML boundary.
        manager.inspect(device);
        QTRY_VERIFY(manager.target().value("request").toBool());
        result.clear();
        manager.start(device, "request", "view", {}, 7, done);
        QTRY_COMPARE(result, "ok");
        QTRY_COMPARE(manager.grantedDevices().size(), 1);
        QVERIFY(!approval.contains("trust_secret"));
        QCOMPARE(manager.target().value("trust").toString(), "view");
        const auto row = manager.grantedDevices().first().toMap();
        QCOMPARE(row.size(), 3);
        QCOMPARE(row.value("device_id").toString(), device);
        QCOMPARE(row.value("role").toString(), "view");
        QVERIFY(row.value("expires_at").toLongLong() > QDateTime::currentMSecsSinceEpoch());
        QCOMPARE(memory.read(vault), trust);
        {
            AccessManager reopened(endpoint, {}, nullptr, memory);
            QTRY_COMPARE(reopened.grantedDevices(), manager.grantedDevices());
            QCOMPARE(reopened.trustedTargets(), QStringList{device});
            AccessManager guest([&]() {
                auto profile = endpoint();
                profile.userId = 0;
                return profile;
            }, {}, nullptr, memory);
            QVERIFY(guest.trustedTargets().isEmpty());
            QVERIFY(guest.grantedDevices().isEmpty());
        }
        caps = 503;
        manager.inspect(device);
        QTRY_VERIFY(manager.target().contains("ready"));
        QVERIFY(!manager.target().value("ready").toBool());
        QCOMPARE(manager.target().value("trust").toString(), "view");
        caps = 200;
        result.clear();
        manager.start(device, "trusted", "control", {}, 0, done);
        QTRY_COMPARE(result, "TRUST_INVALID");
        QCOMPARE(connects, 2);
        result.clear();
        manager.start(device, "trusted", "view", {}, 0, done);
        QTRY_COMPARE(result, "ok");
        QTRY_COMPARE(memory.read(vault).value("secret").toString(), "rotated-test-secret");
        QCOMPARE(connects, 3);
        QCOMPARE(waiting.count(), 3);
        QCOMPARE(manager.grantedDevices().size(), 1);

        manager.start(device, "request", "view", {}, 7, done);
        QTRY_COMPARE(waiting.count(), 4);
        QCOMPARE(approval.value("trust_id"), trust.value("id"));
        QCOMPARE(approval.value("trust_secret"), trust.value("secret"));
        manager.cancel(device);
        QTRY_COMPARE(cancels, 2);
        manager.start(device, "request", "view", {}, 0, done);
        QTRY_COMPARE(waiting.count(), 5);
        QVERIFY(!approval.contains("trust_id") && !approval.contains("trust_secret"));
        manager.cancel(device);
        QTRY_COMPARE(cancels, 3);
        revoked = true;
        result.clear();
        manager.start(device, "trusted", "view", {}, 0, done);
        QTRY_COMPARE(result, "TRUST_INVALID");
        QTRY_VERIFY(manager.grantedDevices().isEmpty());
        QVERIFY(memory.read(vault).isEmpty());
        requests = true;
        manager.refreshSettings();
        QTRY_COMPARE(manager.requests().size(), 1);
        sharing = true;
        manager.decide("incoming", true, 7);
        QTRY_COMPARE(rejected, 1);
        QSignalSpy notices(&manager, &AccessManager::notice);
        manager.updateSettings({{"allow_requests", true}});
        QCOMPARE(notices.count(), 1);
        QVERIFY(unexpected.isEmpty());
    }
    void scopes()
    {
        const QString a = vaultKey("a", 1, "123456789");
        QVERIFY(!a.contains("123456789"));
        QVERIFY(a != vaultKey("b", 1, "123456789"));
        QVERIFY(a != vaultKey("a", 2, "123456789"));
        QVERIFY(a != vaultKey("a", 1, "123456780"));
    }
};

QTEST_GUILESS_MAIN(AccessTest)
#include "access_test.moc"
