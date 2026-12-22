// Copyright 2026 QuickDesk Authors
#include "LanSignalNode.h"
#include "LanPairing.h"
#include "AccessVault.h"

#include <QCryptographicHash>
#include <QDir>
#include <QFileInfo>
#include <QJsonDocument>
#include <QNetworkProxy>
#include <QMutex>
#include <QProcess>
#include <QSemaphore>
#include <QSettings>
#include <QSignalSpy>
#include <QStandardPaths>
#include <QTcpServer>
#include <QTemporaryDir>
#include <QThreadPool>
#include <QTimer>
#include <QWebSocket>
#include <QtEndian>
#include <QtTest>
#include <atomic>

using quickdesk::LanSignalNode;

// An isolated credential backend keeps this test off the user's real
// Credential Manager / Keychain and permits deterministic write failures.
namespace quickdesk::access {
QMutex mutex;
QHash<QString, QJsonObject> items;
std::atomic_bool denyWrites = false;
std::atomic_bool onGuiThread = false;
std::atomic_bool holdTrustWrite = false;
QSemaphore entered;
QSemaphore resume;

QString vaultKey(const QString& server, uint account, const QString& device)
{
    if (QThread::currentThread() == qApp->thread()) {
        onGuiThread = true;
    }
    return server + QString::number(account) + device;
}

QJsonObject readTrust(const QString& key)
{
    QMutexLocker lock(&mutex);
    return items.value(key);
}

bool writeTrust(const QString& key, const QJsonObject& item)
{
    if (item.value("inbound").toBool() && holdTrustWrite.exchange(false)) {
        entered.release();
        if (!resume.tryAcquire(1, 4000)) {
            return false;
        }
    }
    QMutexLocker lock(&mutex);
    if (denyWrites) {
        return false;
    }
    items.insert(key, item);
    return true;
}

bool forgetTrust(const QString& key)
{
    QMutexLocker lock(&mutex);
    items.remove(key);
    return true;
}
} // namespace quickdesk::access

class LanSignalTest final : public QObject {
    Q_OBJECT

private:
    QTemporaryDir m_dir;

    static void write(QWebSocket& socket, const QJsonObject& message)
    {
        socket.sendTextMessage(QString::fromUtf8(QJsonDocument(message).toJson(QJsonDocument::Compact)));
    }

    static int freePort()
    {
        QTcpServer server;
        return server.listen(QHostAddress::LocalHost, 0) ? server.serverPort() : 0;
    }

    static void sendNative(QProcess& client, const QJsonObject& message)
    {
        const QByteArray body = QJsonDocument(message).toJson(QJsonDocument::Compact);
        QByteArray prefix(4, Qt::Uninitialized);
        qToLittleEndian<quint32>(body.size(), prefix.data());
        client.write(prefix + body);
    }

    static QString trustId(const LanSignalNode& node, bool inbound)
    {
        for (const auto& row : node.trustedPeers()) {
            const auto record = row.toMap();
            if (record.value("inbound").toBool() == inbound) {
                return record.value("id").toString();
            }
        }
        return {};
    }

    static void pairFileAccess(LanSignalNode& node, int port)
    {
        QVERIFY(node.configure(true, false, "127.0.0.1", port));
        node.setHost("123456789", true);
        node.setApprovalEnabled(true);
        QTRY_VERIFY(node.running() && !node.volatileCode());
        const auto id = node.requestApproval("127.0.0.1", port, "file", 7);
        QTRY_VERIFY(!node.incoming().isEmpty() && !node.outgoing().isEmpty());
        QCOMPARE(node.incoming().value("role").toString(), "file");
        QCOMPARE(node.incoming().value("days").toInt(), 7);
        QVERIFY(node.confirmApproval(id, true));
        QTRY_VERIFY(node.outgoing().value("confirmed").toBool());
        QVERIFY(node.trustedPeers().isEmpty());
        QVERIFY(node.confirmApproval(node.incoming().value("id").toString(), true));
        QTRY_COMPARE(node.trustedPeers().size(), 2);
        QTRY_COMPARE(node.verifiedRole(), "file");
        QTRY_VERIFY(node.incoming().isEmpty() && node.outgoing().isEmpty());
        node.setApprovalEnabled(false);
    }

    static void openSession(QWebSocket& socket, const QVariantList& result)
    {
        socket.setProxy(QNetworkProxy::NoProxy);
        QSignalSpy replies(&socket, &QWebSocket::textMessageReceived);
        socket.open(QUrl(result.at(3).toString() + "/v1/realtime/signal"));
        QTRY_COMPARE(socket.state(), QAbstractSocket::ConnectedState);
        const auto token = result.at(2).toString();
        write(socket, {{"type", "auth"}, {"role", "client"}, {"device_id", result.first().toString()},
                       {"client_id", "qdl_client_" + token.mid(5, 32)}, {"signal_token", token}});
        QTRY_COMPARE(replies.size(), 1);
        QVERIFY(replies.first().at(0).toString().contains("auth_ok"));
    }

private slots:
    void initTestCase()
    {
        QVERIFY(m_dir.isValid());
        QCoreApplication::setOrganizationName("QuickDeskTests");
        QCoreApplication::setApplicationName("LanSignal");
        QSettings::setDefaultFormat(QSettings::IniFormat);
        QSettings::setPath(QSettings::IniFormat, QSettings::UserScope, m_dir.path());
        QSettings::setPath(QSettings::IniFormat, QSettings::SystemScope, m_dir.path());
    }

    void init()
    {
        QThreadPool::globalInstance()->waitForDone(3000);
        QMutexLocker lock(&quickdesk::access::mutex);
        quickdesk::access::denyWrites = false;
        quickdesk::access::items.clear();
        QSettings().clear();
    }

    void rejectsPublicAndAmbiguousAddresses()
    {
        for (const auto& ip : {"0.0.0.0", "localhost", "192.168.1.1:80", "1.2.3.4",
                               "172.32.0.1", "169.254.1.2", "10.0.0.1/8", "127.1", "::1"}) {
            QVERIFY(!LanSignalNode::isPrivateAddress(ip));
        }
        for (const auto& ip : {"127.0.0.1", "10.0.1.2", "172.31.1.1", "192.168.0.3"}) {
            QVERIFY(LanSignalNode::isPrivateAddress(ip));
        }
        LanSignalNode node;
        QVERIFY(!node.enabled());
        QVERIFY(!node.configure(true, false, "0.0.0.0", 53211));
        QVERIFY(!node.configure(true, false, "127.0.0.1", 443));
        QVERIFY(!node.running());
        QSignalSpy failed(&node, &LanSignalNode::verifyFailed);
        const auto first = node.verify("127.0.0.1", 53211, "short");
        const auto last = node.verify("1.2.3.4", 53211, node.accessCode());
        QVERIFY(first != last);
        QTRY_COMPARE(failed.size(), 1);
        QCOMPARE(failed.first().at(1).toString(), last);
        QCOMPARE(failed.first().at(0).toString(), "invalid_address");
    }

    void offlineRequiresRestartAndPersistsOnlyInVault()
    {
        QString oldCode;
        {
            LanSignalNode node;
            QVERIFY(node.configure(true, true, "127.0.0.1", freePort()));
            QTRY_VERIFY(!node.volatileCode());
            oldCode = node.accessCode();
            QVERIFY(!node.lanOnly());
            QVERIFY(node.restartRequired());
        }
        LanSignalNode next;
        QVERIFY(next.lanOnly());
        QVERIFY(!next.restartRequired());
        QCOMPARE(next.deviceId().size(), 9);
        QTRY_COMPARE(oldCode, next.accessCode());
        QVERIFY(!quickdesk::access::onGuiThread);
        QSettings settings;
        for (const auto& key : settings.allKeys()) {
            QVERIFY(!settings.value(key).toString().contains("QDL1-"));
        }
    }

    void failedRotationCannotRevivePreviousKey()
    {
        QString previous;
        {
            LanSignalNode node;
            QVERIFY(node.configure(true, false, "127.0.0.1", freePort()));
            QTRY_VERIFY(!node.volatileCode());
            previous = node.accessCode();
            quickdesk::access::denyWrites = true;
            node.rotateCode();
            QVERIFY(node.volatileCode());
            QVERIFY(previous != node.accessCode());
            QThreadPool::globalInstance()->waitForDone(3000);
            quickdesk::access::denyWrites = false;
        }
        LanSignalNode replacement;
        QTRY_VERIFY(!replacement.volatileCode());
        QVERIFY(previous != replacement.accessCode());
        replacement.setRetainCode(false);
        QVERIFY(replacement.volatileCode());
        QTRY_VERIFY(QSettings().value("lan/credentialRevision").toString().isEmpty());
    }

    void verifiedHandoffState()
    {
        quickdesk::LanVerifiedHandoff handoff;
        const quickdesk::LanVerifiedHandoff::Connection data{"synthetic-code", "synthetic-token",
                                                             "synthetic-url"};
        handoff.remember("device", "attempt-a", data, 1000);
        handoff.remember("device", "attempt-b", data, 1000);
        QObject eventContext;
        bool ran = false;
        QTimer::singleShot(0, &eventContext, [&] {
            handoff.clearIfCurrent("attempt-a");
            ran = true;
        });
        QTRY_VERIFY(ran);
        QVERIFY(handoff.take("device", "attempt-a").signalToken.isEmpty());
        QVERIFY(handoff.take("other-device", "attempt-b").signalToken.isEmpty());
        QCOMPARE(handoff.take("device", "attempt-b").signalToken, data.signalToken);
        QVERIFY(handoff.take("device", "attempt-b").signalToken.isEmpty());

        handoff.remember("device", "cancelled", data, 1000);
        handoff.clear();
        QVERIFY(handoff.take("device", "cancelled").signalToken.isEmpty());

        handoff.remember("device", "expired", data, 0);
        QVERIFY(handoff.take("device", "expired").signalToken.isEmpty());
    }

    void verifiedHandoffSurvivesQueuedUiAndIsScoped()
    {
        LanSignalNode node;
        const int port = freePort();
        QVERIFY(node.configure(true, false, "127.0.0.1", port));
        node.setHost("123456789", true);
        QTRY_VERIFY(node.running());
        QSignalSpy acquired(&node, &LanSignalNode::verified);

        const auto first = node.verify("127.0.0.1", port, node.accessCode());
        QTRY_COMPARE(acquired.size(), 1);
        QTest::qWait(30); // Allow subsequent event-loop turns before the UI consumes it.
        QVERIFY(node.takeVerifiedConnection(node.deviceId(), "wrong-request").signalToken.isEmpty());
        QVERIFY(node.takeVerifiedConnection("123456780", first).signalToken.isEmpty());
        const auto grant = node.takeVerifiedConnection(node.deviceId(), first);
        QVERIFY(!grant.signalToken.isEmpty());
        QVERIFY(grant.signalToken == acquired.takeFirst().at(2).toString());
        QVERIFY(node.takeVerifiedConnection(node.deviceId(), first).signalToken.isEmpty());

        const auto cancelled = node.verify("127.0.0.1", port, node.accessCode());
        QTRY_COMPARE(acquired.size(), 1);
        node.cancelVerification();
        QVERIFY(node.takeVerifiedConnection(node.deviceId(), cancelled).signalToken.isEmpty());
        acquired.clear();

        const auto superseded = node.verify("127.0.0.1", port, node.accessCode());
        QTRY_COMPARE(acquired.size(), 1);
        const auto latest = node.verify("127.0.0.1", port, node.accessCode());
        QVERIFY(node.takeVerifiedConnection(node.deviceId(), superseded).signalToken.isEmpty());
        QTRY_COMPARE(acquired.size(), 2);
        QVERIFY(!node.takeVerifiedConnection(node.deviceId(), latest).signalToken.isEmpty());
    }

    void authenticatedRelayUsesOneTimeTickets()
    {
        LanSignalNode node;
        const int port = freePort();
        QVERIFY(node.configure(true, false, "127.0.0.1", port));
        node.setHost("123456789", true);
        QTRY_VERIFY(node.running());
        QSignalSpy acquired(&node, &LanSignalNode::verified);
        QSignalSpy relayed(&node, &LanSignalNode::hostMessage);
        const auto request = node.verify("127.0.0.1", port, node.accessCode());
        QTRY_COMPARE(acquired.size(), 1);
        const auto result = acquired.takeFirst();
        QCOMPARE(result.at(4).toString(), request);
        QCOMPARE(result.at(0).toString(), node.deviceId());
        const auto token = result.at(2).toString();
        QCOMPARE(token.size(), 70);
        const auto id = "qdl_client_" + token.mid(5, 32);
        const auto url = QUrl(result.at(3).toString() + "/v1/realtime/signal");
        const QJsonObject auth{{"type", "auth"}, {"role", "client"}, {"device_id", node.deviceId()},
                               {"client_id", id}, {"signal_token", token}};
        QWebSocket socket;
        socket.setProxy(QNetworkProxy::NoProxy);
        QSignalSpy replies(&socket, &QWebSocket::textMessageReceived);
        socket.open(url);
        QTRY_COMPARE(socket.state(), QAbstractSocket::ConnectedState);
        write(socket, auth);
        QTRY_COMPARE(replies.size(), 1);
        QVERIFY(replies.takeFirst().at(0).toString().contains("auth_ok"));
        QWebSocket other;
        other.setProxy(QNetworkProxy::NoProxy);
        other.open(url);
        QTRY_COMPARE(other.state(), QAbstractSocket::ConnectedState);
        write(other, auth);
        QTRY_COMPARE(other.state(), QAbstractSocket::UnconnectedState);
        write(socket, {{"client_id", "spoof"}, {"payload", "<iq/>"}, {"verifier", "spoof"}});
        QTRY_COMPARE(relayed.size(), 1);
        const auto frame = relayed.takeFirst().at(0).toJsonObject();
        QCOMPARE(frame.value("client_id").toString(), id);
        QCOMPARE(frame.value("verifier").toString().size(), 64);
        QVERIFY(!QJsonDocument(frame).toJson().contains(node.accessCode().toUtf8()));
        node.receiveHostMessage({{"client_id", id}, {"device_id", node.deviceId()}, {"payload", "<reply/>"}});
        QTRY_COMPARE(replies.size(), 1);
        QVERIFY(replies.first().at(0).toString().contains("<reply/>"));
        const auto before = node.accessCode();
        node.rotateCode();
        QTRY_COMPARE(socket.state(), QAbstractSocket::UnconnectedState);
        QTRY_VERIFY(node.running());
        QTRY_COMPARE(relayed.size(), 1);
        QVERIFY(relayed.first().at(0).toJsonObject().value("close").toBool());
        QSignalSpy failed(&node, &LanSignalNode::verifyFailed);
        node.verify("127.0.0.1", port, before);
        QTRY_COMPARE(failed.size(), 1);
        QCOMPARE(failed.first().at(0).toString(), "auth_failed");
    }

    void p256AndConfirmationUsePortableByteOrder()
    {
        quickdesk::lan::PairKey key;
        const auto point = QStringLiteral("046b17d1f2e12c4247f8bce6e563a440f277037d812deb33a0f4a13945d898c296"
                                          "4fe342e2fe1a7f9b8ee7eb4a7c0f9e162bce33576b315ececbb6406837bf51f5");
        QCOMPARE(key.publicKey().size(), 130);
        QCOMPARE(key.agree(point).toHex(), key.publicKey().mid(2, 64).toLatin1());
        QVERIFY(key.agree("04" + QString(128, '0')).isEmpty());
        QVERIFY(key.agree(key.publicKey()).isEmpty());
        const auto text = quickdesk::lan::commitment("123456789", QString(32, 'a'),
            "04" + QString(128, 'b'), QString(32, 'c'), "view", 0);
        quickdesk::lan::Proofs proofs;
        QVERIFY(proofs.exchange(QByteArray(32, '\1'), text, "04" + QString(128, 'd'), QString(32, 'e')));
        QCOMPARE(proofs.sas(), "1B9CA780A6");
        QCOMPARE(proofs.code(), "QDL1-8774e7d694b87d72f80ed406f6cb02b3");
        QVERIFY(proofs.verify("host", "1ab6e4c4c8dbd1506197d2737b3db4b5131d629910e954706a3b47dee739a580"));
        QVERIFY(!proofs.verify("client", proofs.value("host")));
    }

    void bothPeopleMustConfirmTheSameRoleAndShortCode()
    {
        LanSignalNode node;
        const int port = freePort();
        QVERIFY(node.configure(true, false, "127.0.0.1", port));
        node.setHost("123456789", true);
        QTRY_VERIFY(node.running());
        QSignalSpy acquired(&node, &LanSignalNode::verified);
        QSignalSpy failed(&node, &LanSignalNode::verifyFailed);
        node.requestApproval("127.0.0.1", port, "view", 0);
        QTRY_COMPARE(failed.size(), 1);
        QCOMPARE(failed.takeFirst().first().toString(), "unsupported");
        node.setApprovalEnabled(true);
        const auto request = node.requestApproval("127.0.0.1", port, "view", 0);
        QTRY_VERIFY(!node.incoming().isEmpty() && !node.outgoing().isEmpty());
        QCOMPARE(node.incoming().value("sas"), node.outgoing().value("sas"));
        QCOMPARE(node.incoming().value("sas").toString().size(), 10);
        QCOMPARE(node.incoming().value("role").toString(), "view");
        const auto host = node.incoming().value("id").toString();
        QVERIFY(!node.confirmApproval("wrong", true));
        QVERIFY(node.confirmApproval(host, true));
        QTRY_VERIFY(node.incoming().value("confirmed").toBool());
        QVERIFY(acquired.isEmpty());
        QVERIFY(node.confirmApproval(request, true));
        QTRY_COMPARE(acquired.size(), 1);
        QTRY_VERIFY(node.incoming().isEmpty() && node.outgoing().isEmpty());
        QCOMPARE(node.verifiedRole(), "view");
        QVERIFY(acquired.first().at(1).toString() != node.accessCode());
        QVERIFY(node.trustedPeers().isEmpty());
        node.requestApproval("127.0.0.1", port, "file", 0);
        QTRY_VERIFY(!node.incoming().isEmpty() && !node.outgoing().isEmpty());
        node.cancelVerification();
        QTRY_VERIFY(node.incoming().isEmpty() && node.outgoing().isEmpty());
        QCOMPARE(acquired.size(), 1);
    }

    void trustedResumeBindsRoleAndHostAndClientRevocationClosesSession()
    {
        const auto port = freePort();
        QString outbound;
        QString previous;
        {
            LanSignalNode node;
            QSignalSpy acquired(&node, &LanSignalNode::verified);
            pairFileAccess(node, port);
            QTRY_COMPARE(acquired.size(), 1);
            previous = acquired.first().at(1).toString();
            outbound = trustId(node, false);
            QVERIFY(!outbound.isEmpty());
            for (const auto& row : node.trustedPeers()) {
                QVERIFY(!row.toMap().contains("secret"));
                QCOMPARE(row.toMap().value("role").toString(), "file");
                QCOMPARE(row.toMap().value("deviceId").toString(), "123456789");
            }
            QSettings settings;
            settings.beginGroup("lan/grants");
            QCOMPARE(settings.childKeys().size(), 2);
            for (const auto& key : settings.childKeys()) {
                QCOMPARE(settings.value(key).toString(), "true");
            }
        }
        LanSignalNode node;
        node.setHost("987654321", true);
        QTRY_VERIFY(node.running() && node.trustedPeers().size() == 2);
        QVERIFY(!node.approvalEnabled());
        QSignalSpy failures(&node, &LanSignalNode::verifyFailed);
        QSignalSpy acquired(&node, &LanSignalNode::verified);
        node.verifyTrusted(outbound);
        QTRY_COMPARE(failures.size(), 1);
        QCOMPARE(failures.takeFirst().first().toString(), "auth_failed");
        node.setHost("123456789", true);
        QTRY_VERIFY(node.running());
        node.verifyTrusted(trustId(node, true));
        QTRY_COMPARE(failures.size(), 1);
        QCOMPARE(failures.takeFirst().first().toString(), "trust_expired");
        const auto request = node.verifyTrusted(outbound);
        QTRY_COMPARE(acquired.size(), 1);
        QCOMPARE(acquired.first().at(4).toString(), request);
        QVERIFY(previous != acquired.first().at(1).toString());
        QVERIFY(node.incoming().isEmpty() && node.outgoing().isEmpty());
        QCOMPARE(node.verifiedRole(), "file");
        QWebSocket socket;
        openSession(socket, acquired.first());
        QSignalSpy relayed(&node, &LanSignalNode::hostMessage);
        write(socket, {{"payload", "<iq/>"}, {"grantRole", "control"}});
        QTRY_COMPARE(relayed.size(), 1);
        QCOMPARE(relayed.takeFirst().first().toJsonObject().value("grantRole").toString(), "file");
        QSignalSpy notice(&node, &LanSignalNode::notice);
        node.revokeTrust(outbound);
        QTRY_VERIFY(node.trustedPeers().isEmpty());
        QTRY_COMPARE(notice.size(), 1);
        QCOMPARE(notice.first().first().toString(), "revoked");
        QTRY_COMPARE(socket.state(), QAbstractSocket::UnconnectedState);
        QTRY_COMPARE(relayed.size(), 1);
        QVERIFY(relayed.first().first().toJsonObject().value("close").toBool());
        node.verifyTrusted(outbound);
        QTRY_COMPARE(failures.size(), 1);
        QCOMPARE(failures.first().first().toString(), "trust_expired");
        QVERIFY(!quickdesk::access::onGuiThread);
    }

    void hostRevocationInvalidatesUnusedTicketsAndRefusesTrust()
    {
        LanSignalNode node;
        QSignalSpy acquired(&node, &LanSignalNode::verified);
        pairFileAccess(node, freePort());
        QTRY_COMPARE(acquired.size(), 1);
        const auto result = acquired.first();
        const auto outbound = trustId(node, false);
        node.revokeTrust(trustId(node, true));
        QTRY_COMPARE(node.trustedPeers().size(), 1);
        QWebSocket socket;
        socket.setProxy(QNetworkProxy::NoProxy);
        socket.open(QUrl(result.at(3).toString() + "/v1/realtime/signal"));
        QTRY_COMPARE(socket.state(), QAbstractSocket::ConnectedState);
        QSignalSpy failed(&node, &LanSignalNode::verifyFailed);
        node.verifyTrusted(outbound);
        QTRY_COMPARE(failed.size(), 1);
        QCOMPARE(failed.first().first().toString(), "trust_expired");
        const auto token = result.at(2).toString();
        write(socket, {{"type", "auth"}, {"role", "client"}, {"device_id", node.deviceId()},
                       {"client_id", "qdl_client_" + token.mid(5, 32)}, {"signal_token", token}});
        QTRY_COMPARE(socket.state(), QAbstractSocket::UnconnectedState);
        QCOMPARE(acquired.size(), 1);
    }

    void expiryClosesAnAlreadyActiveSession()
    {
        const auto port = freePort();
        {
            LanSignalNode node;
            pairFileAccess(node, port);
        }
        {
            QMutexLocker lock(&quickdesk::access::mutex);
            const auto expiry = QDateTime::currentSecsSinceEpoch() + 4;
            for (auto& entry : quickdesk::access::items) {
                if (entry.contains("trustId")) {
                    entry.insert("expiresAt", expiry);
                }
            }
        }
        LanSignalNode node;
        node.setHost("123456789", true);
        QTRY_VERIFY(node.running() && node.trustedPeers().size() == 2);
        QSignalSpy acquired(&node, &LanSignalNode::verified);
        node.verifyTrusted(trustId(node, false));
        QTRY_COMPARE(acquired.size(), 1);
        QWebSocket socket;
        openSession(socket, acquired.first());
        QTRY_VERIFY_WITH_TIMEOUT(node.trustedPeers().isEmpty(), 7000);
        QTRY_COMPARE(socket.state(), QAbstractSocket::UnconnectedState);
    }

    void refusalAndTimeoutNeverIssueTrust()
    {
        LanSignalNode node;
        const auto port = freePort();
        QVERIFY(node.configure(true, false, "127.0.0.1", port));
        node.setHost("123456789", true);
        node.setApprovalEnabled(true);
        QTRY_VERIFY(node.running());
        QSignalSpy failed(&node, &LanSignalNode::verifyFailed);
        QSignalSpy acquired(&node, &LanSignalNode::verified);
        node.requestApproval("127.0.0.1", port, "view", 30);
        QTRY_VERIFY(!node.incoming().isEmpty());
        QVERIFY(node.confirmApproval(node.incoming().value("id").toString(), false));
        QTRY_COMPARE(failed.size(), 1);
        QCOMPARE(failed.takeFirst().first().toString(), "denied");
        node.requestApproval("127.0.0.1", port, "view", 30);
        QTRY_COMPARE(failed.size(), 1);
        QCOMPARE(failed.takeFirst().first().toString(), "busy");
        node.rotateCode();
        QTRY_VERIFY(node.running());
        const auto request = node.requestApproval("127.0.0.1", port, "view", 30);
        QTRY_VERIFY(!node.incoming().isEmpty() && !node.outgoing().isEmpty());
        QVERIFY(node.confirmApproval(request, true));
        QTRY_COMPARE_WITH_TIMEOUT(failed.size(), 1, 6500);
        QCOMPARE(failed.takeFirst().first().toString(), "timeout");
        QTRY_VERIFY(node.incoming().isEmpty() && node.outgoing().isEmpty());
        QVERIFY(node.trustedPeers().isEmpty());
        QVERIFY(acquired.isEmpty());
    }

    void trustRequiresSecureStorage()
    {
        LanSignalNode node;
        const auto port = freePort();
        QVERIFY(node.configure(true, false, "127.0.0.1", port));
        node.setHost("123456789", true);
        node.setApprovalEnabled(true);
        QTRY_VERIFY(node.running() && !node.volatileCode());
        QSignalSpy failed(&node, &LanSignalNode::verifyFailed);
        QSignalSpy acquired(&node, &LanSignalNode::verified);
        const auto request = node.requestApproval("127.0.0.1", port, "control", 1);
        QTRY_VERIFY(!node.incoming().isEmpty() && !node.outgoing().isEmpty());
        quickdesk::access::denyWrites = true;
        QVERIFY(node.confirmApproval(request, true));
        QVERIFY(node.confirmApproval(node.incoming().value("id").toString(), true));
        QTRY_COMPARE(failed.size(), 1);
        QCOMPARE(failed.first().first().toString(), "storage");
        QVERIFY(node.trustedPeers().isEmpty());
        QVERIFY(acquired.isEmpty());
    }

    void sharedDesktopCannotApprovePeersEvenDuringCredentialWrite()
    {
        LanSignalNode node;
        const auto port = freePort();
        QVERIFY(node.configure(true, false, "127.0.0.1", port));
        node.setHost("123456789", true);
        node.setApprovalEnabled(true);
        QTRY_VERIFY(node.running() && !node.volatileCode());
        QSignalSpy failed(&node, &LanSignalNode::verifyFailed);
        QSignalSpy acquired(&node, &LanSignalNode::verified);
        node.setScreenShared(true);
        node.requestApproval("127.0.0.1", port, "view", 0);
        QTRY_COMPARE(failed.size(), 1);
        QCOMPARE(failed.takeFirst().first().toString(), "busy");
        QVERIFY(node.incoming().isEmpty());

        node.setScreenShared(false);
        node.requestApproval("127.0.0.1", port, "control", 0);
        QTRY_VERIFY(!node.incoming().isEmpty());
        const auto stale = node.incoming().value("id").toString();
        node.setScreenShared(true);
        QTRY_COMPARE(failed.size(), 1);
        QCOMPARE(failed.takeFirst().first().toString(), "busy");
        QTRY_VERIFY(node.incoming().isEmpty());
        QVERIFY(!node.confirmApproval(stale, true));

        node.setScreenShared(false);
        const auto request = node.requestApproval("127.0.0.1", port, "control", 30);
        QTRY_VERIFY(!node.incoming().isEmpty() && !node.outgoing().isEmpty());
        quickdesk::access::holdTrustWrite = true;
        QVERIFY(node.confirmApproval(request, true));
        QVERIFY(node.confirmApproval(node.incoming().value("id").toString(), true));
        QTRY_COMPARE_WITH_TIMEOUT(quickdesk::access::entered.available(), 1, 1800);
        quickdesk::access::entered.acquire();
        node.setScreenShared(true);
        quickdesk::access::resume.release();
        QTRY_COMPARE(failed.size(), 1);
        QCOMPARE(failed.takeFirst().first().toString(), "busy");
        QTRY_VERIFY(node.incoming().isEmpty() && node.outgoing().isEmpty());
        QVERIFY(node.trustedPeers().isEmpty());
        QVERIFY(acquired.isEmpty());
        node.verify("127.0.0.1", port, node.accessCode());
        QTRY_COMPARE(acquired.size(), 1);
        node.setScreenShared(false);
        pairFileAccess(node, port);
        node.setScreenShared(true);
        node.verifyTrusted(trustId(node, false));
        QTRY_COMPARE(acquired.size(), 3);
        QCOMPARE(node.verifiedRole(), "file");
    }

    void webClientVerifiesPairingAndRevocationAgainstQt()
    {
        const auto executable = QStandardPaths::findExecutable("node");
        const auto script = QFINDTESTDATA("web_client_loopback.mjs");
        QVERIFY(!script.isEmpty());
        if (executable.isEmpty() || !QFileInfo::exists(QFileInfo(script).dir().filePath(
                "../../WebClient/node_modules/@noble/hashes"))) {
            QSKIP("Install Node 22+ and WebClient dependencies to run the cross-client test");
        }
        LanSignalNode node;
        const int port = freePort();
        QVERIFY(node.configure(true, false, "127.0.0.1", port));
        node.setHost("123456789", true);
        node.setApprovalEnabled(true);
        QTRY_VERIFY(node.running());
        QList<QJsonObject> requests;
        QStringList closed;
        connect(&node, &LanSignalNode::hostMessage, this, [&](const QJsonObject& frame) {
            if (frame.value("close").toBool()) {
                closed.append(frame.value("client_id").toString());
            } else {
                requests.append(frame);
            }
        });
        QProcess client;
        client.setWorkingDirectory(m_dir.path());
        auto env = QProcessEnvironment::systemEnvironment();
        env.remove("NODE_OPTIONS");
        env.remove("NODE_USE_ENV_PROXY");
        env.insert("NO_PROXY", "127.0.0.1");
        client.setProcessEnvironment(env);
        client.start(executable, {script});
        QVERIFY(client.waitForStarted(5000));
        auto sendLine = [&client](const QJsonObject& value) {
            client.write(QJsonDocument(value).toJson(QJsonDocument::Compact) + '\n');
        };
        sendLine({{"port", port}, {"code", node.accessCode()}});
        for (const QString stage : {"strong", "review", "paired", "resumed", "revoked"}) {
            QTRY_VERIFY_WITH_TIMEOUT(client.canReadLine() || client.state() == QProcess::NotRunning, 6000);
            if (client.state() == QProcess::NotRunning && client.exitCode() == 77) {
                QSKIP("This Node runtime lacks WebSocket or WebCrypto");
            }
            QVERIFY2(client.canReadLine(), qPrintable("Web client stopped before " + stage));
            const auto output = QJsonDocument::fromJson(client.readLine()).object();
            QCOMPARE(output.value("stage").toString(), stage);
            if (stage == "review") {
                QTRY_VERIFY(!node.incoming().isEmpty());
                const auto incoming = node.incoming();
                QVERIFY(output.value("sas").toString() == incoming.value("sas").toString());
                QCOMPARE(output.value("device").toString(), node.deviceId());
                QCOMPARE(output.value("role").toString(), incoming.value("role").toString());
                QCOMPARE(output.value("days").toInt(), incoming.value("days").toInt());
                QVERIFY(node.confirmApproval(incoming.value("id").toString(), true));
                QTRY_VERIFY(node.incoming().value("confirmed").toBool());
                sendLine({{"accepted", true}});
                continue;
            }
            if (stage == "revoked") {
                QTRY_VERIFY(node.trustedPeers().isEmpty());
                QTRY_COMPARE(closed.size(), 3);
                continue;
            }
            QTRY_COMPARE(requests.size(), 1);
            const auto frame = requests.takeFirst();
            QCOMPARE(frame.value("device_id").toString(), node.deviceId());
            QCOMPARE(frame.value("payload").toString(), "<iq/>");
            QCOMPARE(frame.value("grantRole").toString(), stage == "strong" ? "control" : "view");
            const auto hash = QByteArray::fromHex(frame.value("verifier").toString().toLatin1());
            QCOMPARE(hash.size(), 32);
            QVERIFY(output.value("digest").toString().toLatin1() ==
                    QCryptographicHash::hash(hash, QCryptographicHash::Sha256).toHex());
            if (stage == "paired") {
                QTRY_COMPARE(node.trustedPeers().size(), 1);
                QVERIFY(!trustId(node, true).isEmpty());
                node.setApprovalEnabled(false);
            }
            if (stage == "resumed") {
                QVERIFY(node.incoming().isEmpty());
            }
            node.receiveHostMessage({{"client_id", frame.value("client_id")},
                                     {"device_id", node.deviceId()}, {"payload", "<ok/>"}});
        }
        client.closeWriteChannel();
        QTRY_COMPARE(client.state(), QProcess::NotRunning);
        QCOMPARE(client.exitStatus(), QProcess::NormalExit);
        QCOMPARE(client.exitCode(), 0);
        QVERIFY(!client.readAllStandardError().contains(node.accessCode().toUtf8()));
    }

    void nativeClientUsesLocalV1WithoutDeviceRegistration()
    {
        const auto executable = qEnvironmentVariable("QD_LAN_TEST_CLIENT");
        if (executable.isEmpty()) {
            QSKIP("Set QD_LAN_TEST_CLIENT to test a compiled helper against the mock host");
        }
        LanSignalNode node;
        const int port = freePort();
        QVERIFY(node.configure(true, false, "127.0.0.1", port));
        node.setHost("123456789", true);
        QTRY_VERIFY(node.running());
        QSignalSpy acquired(&node, &LanSignalNode::verified);
        QSignalSpy relay(&node, &LanSignalNode::hostMessage);
        node.verify("127.0.0.1", port, node.accessCode());
        QTRY_COMPARE(acquired.size(), 1);
        const auto result = acquired.first();
        const auto token = result.at(2).toString();
        QProcess client;
        client.setWorkingDirectory(m_dir.path());
        client.start(executable, {"--log-dir=" + m_dir.path()});
        QVERIFY(client.waitForStarted(5000));
        sendNative(client, {{"type", "hello"}, {"protocol_version", 3}});
        sendNative(client, {{"type", "connectToHost"}, {"connectionId", "test_lan"},
                            {"deviceId", node.deviceId()}, {"serverUrl", result.at(3).toString()},
                            {"accessCode", node.accessCode()}, {"signalToken", token},
                            {"sessionRole", "view"}});
        // The test stops on the auth-only Jingle offer. No host is connected,
        // no real screen is captured, and no input is forwarded.
        QTRY_VERIFY_WITH_TIMEOUT(!relay.isEmpty() || client.state() == QProcess::NotRunning, 10000);
        const auto log = client.readAllStandardError();
        QVERIFY(!log.contains(token.toUtf8()));
        QVERIFY(!log.contains(node.accessCode().toUtf8()));
        QVERIFY(!relay.isEmpty());
        const auto frame = relay.first().at(0).toJsonObject();
        QCOMPARE(frame.value("client_id").toString(), "qdl_client_" + token.mid(5, 32));
        const auto xml = frame.value("payload").toString();
        QVERIFY(xml.contains("session-initiate"));
        QVERIFY(xml.contains(node.deviceId() + "@quickdesk.local/chromoting_ftl_" +
                             frame.value("client_id").toString()));
        QVERIFY(xml.contains(node.deviceId() + "@quickdesk.local/chromoting_ftl_quickdesk_host"));
        QVERIFY(!xml.contains(node.accessCode()));
        sendNative(client, {{"type", "disconnectAll"}});
        client.closeWriteChannel();
        if (!client.waitForFinished(5000)) {
            client.kill();
            client.waitForFinished();
        }
    }
};

QTEST_GUILESS_MAIN(LanSignalTest)
#include "lan_signal_test.moc"
