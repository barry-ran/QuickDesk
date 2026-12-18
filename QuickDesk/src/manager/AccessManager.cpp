// Copyright 2026 QuickDesk Authors
#include "AccessManager.h"
#include "AccessPolicy.h"
#include "AccessVault.h"

#include <QHostAddress>
#include <QJsonArray>
#include <QJsonDocument>
#include <QNetworkReply>
#include <QPointer>
#include <QSysInfo>
#include <QSettings>
#include <QtConcurrentRun>

namespace quickdesk {
namespace {
bool validKey(const QString& key)
{
    static const QRegularExpression pattern("^[A-Za-z0-9_-]{1,128}$");
    return pattern.match(key).hasMatch();
}

bool allowedDays(int days)
{
    return days == 0 || days == 1 || days == 7 || days == 30;
}

QString failure(int status, const QJsonObject& data)
{
    const auto code = data.value("code").toString();
    if (!code.isEmpty()) {
        return code;
    }
    if (status == 503) {
        return QStringLiteral("SERVICE_UNAVAILABLE");
    }
    if (status == 429) {
        return QStringLiteral("RATE_LIMITED");
    }
    return status == 0 ? QStringLiteral("NETWORK_ERROR") : QStringLiteral("ACCESS_UNSUPPORTED");
}

bool usable(const QJsonObject& record)
{
    return validKey(record.value("id").toString()) && !record.value("secret").toString().isEmpty() &&
           access::validRole(record.value("role").toString()) &&
           QDateTime::fromString(record.value("expires_at").toString(), Qt::ISODate) > QDateTime::currentDateTimeUtc();
}

QVariantMap grantInfo(const QString& deviceId, const QJsonObject& record)
{
    if (!usable(record)) {
        return {};
    }
    // Neither the trust ID nor its rotating secret belongs in QML or QSettings.
    return {{"device_id", deviceId}, {"role", record.value("role").toString()},
            {"expires_at", QDateTime::fromString(record.value("expires_at").toString(), Qt::ISODate)
                               .toMSecsSinceEpoch()}};
}
} // namespace

AccessManager::AccessManager(Snapshot endpoint, OwnerPost ownerPost, QObject* parent,
                             access::TrustStore store)
    : QObject(parent), m_endpoint(std::move(endpoint)), m_ownerPost(std::move(ownerPost)),
      m_store(std::move(store))
{
    m_expiryTimer.setInterval(60000);
    connect(&m_expiryTimer, &QTimer::timeout, this, &AccessManager::expireTargets);
    loadTargets();
    m_heartbeat.setSingleShot(true);
    connect(&m_heartbeat, &QTimer::timeout, this, &AccessManager::monitor);
}

QString AccessManager::key(const QString& id) const
{
    const auto endpoint = m_endpoint();
    return access::vaultKey(endpoint.baseUrl, endpoint.userId, id);
}

// This index is deliberately non-secret. The actual grant is read from
// the system vault and revalidated for every connection, including the wall.
void AccessManager::loadTargets()
{
    m_expiryTimer.stop();
    m_grants.clear();
    m_targets = QSettings().value(key("recent")).toStringList().mid(0, 100);
    m_targets.removeDuplicates();
    emit targetsChanged();
    if (m_targets.isEmpty()) {
        return;
    }
    const auto endpoint = m_endpoint();
    QtConcurrent::run([ids = m_targets, read = m_store.read, server = endpoint.baseUrl,
                       user = endpoint.userId]() {
        QHash<QString, QVariantMap> grants;
        for (const auto& id : ids) {
            if (access::validDevice(id)) {
                const auto info = grantInfo(id, read(access::vaultKey(server, user, id)));
                if (!info.isEmpty()) {
                    grants.insert(id, info);
                }
            }
        }
        return grants;
    }).then(this, [this, scope = m_scope](const QHash<QString, QVariantMap>& grants) {
        if (scope != m_scope) {
            return;
        }
        for (const auto& id : std::as_const(m_targets)) {
            if (!m_grants.contains(id) && grants.contains(id)) {
                m_grants.insert(id, grants.value(id));
            }
        }
        // A recent ID alone does not prove that its credential still exists.
        m_targets.removeIf([this](const QString& id) { return !m_grants.contains(id); });
        if (!m_grants.isEmpty()) {
            m_expiryTimer.start();
        }
        emit targetsChanged();
        emit targetChanged();
    });
}

QVariantMap AccessManager::target() const
{
    auto result = m_target;
    const auto grant = m_grants.value(result.value("device").toString());
    if (!grant.isEmpty()) {
        result.insert("trust", grant.value("role"));
        result.insert("expires_at", grant.value("expires_at"));
    }
    return result;
}

QVariantList AccessManager::grantedDevices() const
{
    QVariantList result;
    for (const auto& id : m_targets) {
        if (m_grants.contains(id)) {
            result.append(m_grants.value(id));
        }
    }
    return result;
}

void AccessManager::rememberTarget(const QString& id, const QVariantMap& grant)
{
    m_targets.removeAll(id);
    m_grants.remove(id);
    if (!grant.isEmpty()) {
        m_targets.prepend(id);
        m_grants.insert(id, grant);
    }
    while (m_targets.size() > 100) {
        m_grants.remove(m_targets.takeLast());
    }
    if (m_grants.isEmpty()) {
        m_expiryTimer.stop();
    } else if (!m_expiryTimer.isActive()) {
        m_expiryTimer.start();
    }
    QSettings().setValue(key("recent"), m_targets);
    emit targetsChanged();
    if (m_target.value("device") == id) {
        emit targetChanged();
    }
}

void AccessManager::expireTargets()
{
    const auto now = QDateTime::currentMSecsSinceEpoch();
    const auto ids = m_grants.keys();
    for (const auto& id : ids) {
        if (m_grants.value(id).value("expires_at").toLongLong() <= now) {
            rememberTarget(id, {});
        }
    }
}

void AccessManager::invalidate()
{
    ++m_scope;
    loadTargets();
    ++m_targetVersion;
    ++m_listVersion;
    ++m_inboxVersion;
    m_heartbeat.stop();
    m_attempts.clear();
    m_target.clear();
    m_settings.clear();
    m_requests.clear();
    m_trusted.clear();
    m_saving = false;
    emit targetChanged();
    emit settingsChanged();
    emit savingChanged();
    emit requestsChanged();
    emit trustedChanged();
    QTimer::singleShot(0, this, &AccessManager::refreshSettings);
}

void AccessManager::attachHost(const QString& serverUrl)
{
    m_hostServer = serverUrl;
    refreshSettings();
}

bool AccessManager::hostReady() const
{
    const auto endpoint = m_endpoint();
    return !m_hostServer.isEmpty() && m_hostServer == endpoint.server && endpoint.online &&
           access::validDevice(endpoint.hostId) && !endpoint.deviceSecret.isEmpty();
}

void AccessManager::request(const QString& id, const QString& path, Identity identity,
                            const QByteArray& method, const QJsonObject& body, Reply reply)
{
    const auto endpoint = m_endpoint();
    const QUrl base(endpoint.baseUrl);
    const bool secure = base.scheme() == "https" || QHostAddress(base.host()).isLoopback() ||
                        base.host() == "localhost";
    const bool local = identity == Identity::Host;
    if (!access::validDevice(id) || (local && (!hostReady() || m_endpoint().hostId != id)) ||
        (identity == Identity::Owner && !endpoint.userId) ||
        (!secure && path != "capabilities")) {
        const auto reason = secure ? "SESSION_CHANGED" : "SECURE_REQUIRED";
        QTimer::singleShot(0, this, [reply, reason]() { reply(0, {{"code", reason}}); });
        return;
    }

    const QUrl url(endpoint.baseUrl + (identity == Identity::Owner ? "v1/me/devices/" : "v1/devices/") +
                   id + "/access/" + path);
    const auto data = QJsonDocument(body).toJson(QJsonDocument::Compact);
    const auto scope = m_scope;
    if (identity == Identity::Owner) {
        m_ownerPost(url, data, [self = QPointer<AccessManager>(this), scope, reply](int status, const QJsonObject& result) {
            if (self && self->m_scope == scope) {
                reply(status, result);
            }
        });
        return;
    }

    QNetworkRequest req(url);
    req.setTransferTimeout(9000);
    req.setAttribute(QNetworkRequest::RedirectPolicyAttribute, QNetworkRequest::ManualRedirectPolicy);
    req.setAttribute(QNetworkRequest::CacheLoadControlAttribute, QNetworkRequest::AlwaysNetwork);
    req.setAttribute(QNetworkRequest::CookieLoadControlAttribute, QNetworkRequest::Manual);
    req.setAttribute(QNetworkRequest::CookieSaveControlAttribute, QNetworkRequest::Manual);
    for (const auto& h : endpoint.publicHeaders) {
        req.setRawHeader(h.first.toUtf8(), h.second.toUtf8());
    }
    req.setHeader(QNetworkRequest::ContentTypeHeader, "application/json");
    const QString secret = local ? endpoint.deviceSecret : QString();
    if (local) {
        req.setRawHeader("Authorization", "Bearer " + secret.toUtf8());
    }
    auto* response = m_network.sendCustomRequest(req, method, method == "GET" || method == "DELETE" ? QByteArray() : data);
    connect(response, &QNetworkReply::finished, this,
            [this, scope, response, reply, local, id, secret, origin = endpoint.baseUrl]() {
        response->deleteLater();
        if (scope != m_scope) {
            return;
        }
        if (origin != m_endpoint().baseUrl || (local && (!hostReady() || m_endpoint().hostId != id || secret != m_endpoint().deviceSecret))) {
            reply(0, {{"code", "SESSION_CHANGED"}});
            return;
        }
        const auto status = response->attribute(QNetworkRequest::HttpStatusCodeAttribute).toInt();
        const auto result = QJsonDocument::fromJson(response->readAll()).object();
        reply(status, result);
    });
}

void AccessManager::inspect(const QString& id)
{
    const auto generation = ++m_targetVersion;
    const bool checkVault = access::validDevice(id) && !m_grants.contains(id);
    m_target = {{"device", id}};
    if (checkVault) {
        m_target.insert("checkingTrust", true);
    }
    emit targetChanged();
    if (!access::validDevice(id)) {
        return;
    }
    // Discovery is independent of the capabilities request. A temporary failure
    // must not turn an existing local authorization into another access request.
    if (checkVault) {
        const auto vault = key(id);
        QtConcurrent::run(m_store.read, vault).then(this, [this, generation, id, vault](const QJsonObject& trust) {
            if (generation != m_targetVersion || vault != key(id)) {
                return;
            }
            m_target.remove("checkingTrust");
            const auto info = grantInfo(id, trust);
            if (!info.isEmpty() && !m_grants.contains(id)) {
                rememberTarget(id, info);
            } else {
                emit targetChanged();
            }
        });
    }
    request(id, "capabilities", Identity::Public, "GET", {}, [this, generation](int status, const auto& caps) {
        if (generation != m_targetVersion) {
            return;
        }
        const auto state = access::support(status, caps);
        const bool ready = state == access::Support::Ready;
        m_target.insert("ready", ready);
        m_target.insert("offline", state == access::Support::Offline);
        m_target.insert("legacy", state == access::Support::Legacy);
        m_target.insert("request", ready && caps.value("allow_requests").toBool());
        m_target.insert("password", ready && caps.value("password_set").toBool());
        emit targetChanged();
    });
}

void AccessManager::forget(const QString& id)
{
    if (!access::validDevice(id)) {
        return;
    }
    const auto vault = key(id);
    QtConcurrent::run(m_store.remove, vault).then(this, [this, vault, id](bool ok) {
        if (vault != key(id)) {
            return;
        }
        if (!ok) {
            emit notice("VAULT_UNAVAILABLE");
        } else {
            rememberTarget(id, {});
        }
        if (m_target.value("device") == id) {
            inspect(id);
        }
    });
}

bool AccessManager::current(const QString& id, quint64 serial) const
{
    return serial && m_attempts.value(id).serial == serial;
}

void AccessManager::cancel(const QString& id)
{
    const auto attempt = m_attempts.take(id);
    if (!attempt.requestId.isEmpty()) {
        request(id, "requests/" + attempt.requestId + "/cancel", Identity::Public,
                "POST", {{"poll_token", attempt.nonce}}, [](int, const QJsonObject&) {});
    }
}

void AccessManager::end(const QString& id, quint64 serial, const QString& error, const QJsonObject& grant)
{
    if (!current(id, serial)) {
        return;
    }
    auto attempt = m_attempts.take(id);
    attempt.complete(error, grant.value("session_code").toString(), grant.value("signal_token").toString());
}

void AccessManager::start(const QString& id, const QString& method, const QString& role,
                          const QString& password, int trustDays, Completion done)
{
    cancel(id);
    const auto serial = ++m_next;
    m_attempts.insert(id, {serial, method, role, {}, {}, 0, std::move(done)});
    request(id, "capabilities", Identity::Public, "GET", {},
            [this, id, method, role, password, trustDays, serial](int status, const QJsonObject& caps) {
        if (!current(id, serial)) {
            return;
        }
        const auto state = access::support(status, caps);
        const bool trustedPreview = method == "trusted" && role == "preview";
        if ((!access::validRole(role) && !trustedPreview) || !allowedDays(trustDays)) {
            end(id, serial, "INVALID_REQUEST");
        } else if (method == "owner" && access::legacyOwner(status, caps)) {
            end(id, serial, "LEGACY_ACCOUNT");
        } else if (state != access::Support::Ready) {
            end(id, serial, state == access::Support::Offline ? "HOST_OFFLINE" :
                            state == access::Support::Unknown ? failure(status, caps) : QStringLiteral("ACCESS_UNSUPPORTED"));
        } else if (method == "owner") {
            redeem(id, serial, {{"role", role}});
        } else if (method == "password") {
            if (!caps.value("password_set").toBool() || !access::validPassword(password)) {
                end(id, serial, "INVALID_CODE");
                return;
            }
            redeem(id, serial, {{"method", "password"}, {"password", password}, {"role", role}});
        } else if (method == "trusted") {
            QtConcurrent::run(m_store.read, key(id)).then(this, [this, id, serial, role](const QJsonObject& trust) {
                if (!current(id, serial)) {
                    return;
                }
                const auto limit = trust.value("role").toString();
                const auto effective = role == "preview" ? access::wallCeiling(limit) : role;
                if (!usable(trust)) {
                    rememberTarget(id, {});
                    end(id, serial, "TRUST_INVALID");
                    return;
                }
                if (!access::canGrant(limit, effective)) {
                    end(id, serial, "TRUST_INVALID");
                    return;
                }
                m_attempts[id].role = effective;
                redeem(id, serial, {{"method", "trusted"}, {"trust_id", trust.value("id")},
                                    {"trust_secret", trust.value("secret")}, {"role", effective}});
            });
        } else if (method == "request" && caps.value("allow_requests").toBool()) {
            if (trustDays == 0) {
                requestApproval(id, serial, 0, {});
            } else {
                const auto vault = key(id);
                QtConcurrent::run(m_store.read, vault).then(this, [this, id, serial, vault, trustDays](const QJsonObject& trust) {
                    if (current(id, serial) && vault == key(id)) {
                        requestApproval(id, serial, trustDays, trust);
                    }
                });
            }
        } else {
            end(id, serial, "REQUESTS_DISABLED");
        }
    });
}

void AccessManager::requestApproval(const QString& id, quint64 serial, int trustDays, const QJsonObject& previous)
{
    const auto name = QSysInfo::machineHostName().left(48);
    QJsonObject body{{"name", name.isEmpty() ? "QuickDesk" : name},
                     {"role", m_attempts.value(id).role}, {"trust_days", trustDays}};
    if (trustDays > 0 && usable(previous)) {
        body.insert("trust_id", previous.value("id"));
        body.insert("trust_secret", previous.value("secret"));
    }
    request(id, "requests", Identity::Public, "POST", body,
            [this, id, serial](int code, const QJsonObject& result) {
        if (code != 201 || !validKey(result.value("id").toString()) || result.value("poll_token").toString().isEmpty()) {
            end(id, serial, failure(code, result));
            return;
        }
        const auto path = result.value("id").toString();
        const auto token = result.value("poll_token").toString();
        if (!current(id, serial)) {
            request(id, "requests/" + path + "/cancel", Identity::Public, "POST",
                    {{"poll_token", token}}, [](int, const QJsonObject&) {});
            return;
        }
        auto& attempt = m_attempts[id];
        attempt.requestId = path;
        attempt.nonce = token;
        attempt.until = QDateTime::currentMSecsSinceEpoch() + 60000;
        emit awaitingDecision(id);
        poll(id, serial);
    });
}

void AccessManager::poll(const QString& id, quint64 serial)
{
    QTimer::singleShot(2000, this, [this, id, serial]() {
        if (!current(id, serial)) {
            return;
        }
        const auto attempt = m_attempts.value(id);
        if (QDateTime::currentMSecsSinceEpoch() >= attempt.until) {
            end(id, serial, "REQUEST_EXPIRED");
            return;
        }
        request(id, "requests/" + attempt.requestId + "/poll", Identity::Public, "POST",
                {{"poll_token", attempt.nonce}}, [this, id, serial](int code, const QJsonObject& data) {
            if (!current(id, serial)) {
                return;
            }
            if (code != 200) {
                end(id, serial, failure(code, data));
            } else if (data.value("status") == "pending") {
                poll(id, serial);
            } else if (data.value("status") == "approved") {
                acceptGrant(id, serial, data);
            } else {
                end(id, serial, "REQUEST_DENIED");
            }
        });
    });
}

void AccessManager::redeem(const QString& id, quint64 serial, const QJsonObject& body)
{
    const bool owner = m_attempts.value(id).method == "owner";
    request(id, "connect", owner ? Identity::Owner : Identity::Public, "POST", body,
            [this, id, serial](int status, const QJsonObject& grant) {
        if (!current(id, serial)) {
            return;
        }
        if (status != 200) {
            if (m_attempts.value(id).method == "trusted" && grant.value("code") == "TRUST_INVALID") {
                forget(id);
            }
            end(id, serial, failure(status, grant));
            return;
        }
        acceptGrant(id, serial, grant);
    });
}

void AccessManager::acceptGrant(const QString& id, quint64 serial, const QJsonObject& grant)
{
    if (!current(id, serial) || !access::validGrant(grant, m_attempts.value(id).role)) {
        end(id, serial, "INVALID_RESPONSE");
        return;
    }
    const auto trust = grant.value("trust").toObject();
    const auto info = grantInfo(id, trust);
    const auto attempt = m_attempts.value(id);
    if (!info.isEmpty() && (attempt.method == "trusted" ||
                            (attempt.method == "request" && info.value("role").toString() == attempt.role))) {
        const auto vault = key(id);
        QtConcurrent::run(m_store.write, vault, trust).then(this, [this, vault, id, info, scope = m_scope](bool saved) {
            if (scope != m_scope || vault != key(id)) {
                return;
            }
            if (!saved) {
                emit notice("VAULT_UNAVAILABLE");
            } else {
                rememberTarget(id, info);
            }
        });
    }
    end(id, serial, {}, grant);
}

void AccessManager::refreshSettings()
{
    if (m_saving) {
        return;
    }
    const auto generation = ++m_configVersion;
    if (!hostReady()) {
        m_heartbeat.stop();
        ++m_inboxVersion;
        ++m_listVersion;
        m_settings.clear();
        m_requests.clear();
        m_trusted.clear();
        emit settingsChanged();
        emit requestsChanged();
        emit trustedChanged();
        return;
    }
    request(m_endpoint().hostId, "settings", Identity::Host, "GET", {},
            [this, generation](int status, const QJsonObject& data) {
        if (generation != m_configVersion) {
            return;
        }
        if (status == 200 && data.value("password_set").isBool()) {
            applySettings(data);
        } else {
            m_settings = {{"error", failure(status, data)}};
            emit settingsChanged();
            if (hostReady() && status != 404 && status != 405 && status != 501) {
                m_heartbeat.start(30000);
            }
        }
    });
}

void AccessManager::applySettings(const QJsonObject& settings)
{
    m_settings = {{"available", true}, {"password", settings.value("password_set").toBool()},
                  {"requests", settings.value("allow_requests").toBool()},
                  {"code", settings.value("access_code_enabled").toBool(true)}};
    emit settingsChanged();
    ++m_inboxVersion;
    m_heartbeat.stop();
    if (!m_settings.value("requests").toBool()) {
        m_requests.clear();
        emit requestsChanged();
        return;
    }
    monitor();
}

void AccessManager::updateSettings(const QVariantMap& changes)
{
    if (m_endpoint().sharing) {
        emit notice("LOCAL_CONFIRMATION_ONLY");
        return;
    }
    if (m_saving || !hostReady() || !m_settings.value("available").toBool()) {
        emit notice("ACCESS_UNSUPPORTED");
        return;
    }
    QJsonObject body;
    if (changes.contains("password")) {
        const QString value = changes.value("password").toString();
        if (!value.isEmpty() && !access::validPassword(value)) {
            emit notice("BAD_PASSWORD");
            return;
        }
        body["password"] = value;
    }
    for (const QString& field : {QStringLiteral("allow_requests"), QStringLiteral("access_code_enabled")}) {
        if (changes.contains(field)) {
            body[field] = changes.value(field).toBool();
        }
    }
    if (body.isEmpty()) {
        return;
    }
    ++m_configVersion;
    m_saving = true;
    emit savingChanged();
    request(m_endpoint().hostId, "settings", Identity::Host, "PUT", body,
            [this](int status, const QJsonObject& updated) {
        m_saving = false;
        emit savingChanged();
        if (status == 200 && updated.value("password_set").isBool()) {
            applySettings(updated);
            emit saved();
        } else {
            emit notice(failure(status, updated));
            refreshSettings();
        }
    });
}

void AccessManager::monitor()
{
    if (!hostReady()) {
        return;
    }
    if (!m_settings.value("available").toBool()) {
        refreshSettings();
        return;
    }
    if (!m_settings.value("requests").toBool()) {
        return;
    }
    const auto generation = ++m_inboxVersion;
    request(m_endpoint().hostId, "requests", Identity::Host, "GET", {},
            [this, generation](int status, const QJsonObject& data) {
        if (generation != m_inboxVersion) {
            return;
        }
        QVariantList items;
        for (const auto& value : data.value("items").toArray()) {
            const auto row = value.toObject();
            if (status == 200 && validKey(row.value("id").toString()) &&
                access::validRole(row.value("role").toString()) &&
                QDateTime::fromString(row.value("expires_at").toString(), Qt::ISODate) > QDateTime::currentDateTimeUtc()) {
                items.append(row.toVariantMap());
            }
        }
        if (items != m_requests) {
            m_requests = items;
            if (!m_requests.isEmpty() && m_endpoint().sharing) {
                rejectWhileSharing();
                return;
            }
            emit requestsChanged();
        }
        m_heartbeat.start(status == 200 ? 3500 : 15000);
    });
}

void AccessManager::rejectWhileSharing()
{
    if (!m_endpoint().sharing) {
        return;
    }
    const auto pending = m_requests;
    for (const auto& item : pending) {
        decide(item.toMap().value("id").toString(), false, 0);
    }
}

void AccessManager::decide(const QString& requestId, bool accept, int days)
{
    // An existing controller must not use remote input to approve another
    // peer. Check again at submission, not just when drawing the request.
    if (m_endpoint().sharing) {
        accept = false;
        days = 0;
    }
    for (int i = 0; i < m_requests.size(); ++i) {
        const auto item = m_requests.at(i).toMap();
        if (item.value("id").toString() != requestId || !allowedDays(days) ||
            days > item.value("trust_days").toInt() || (!accept && days != 0)) {
            continue;
        }
        m_heartbeat.stop();
        ++m_inboxVersion;
        m_requests.removeAt(i);
        emit requestsChanged();
        request(m_endpoint().hostId, "requests/" + requestId + "/decision", Identity::Host, "POST",
                {{"allow", accept}, {"trust_days", days}}, [this](int status, const QJsonObject& data) {
            if (status != 204) {
                emit notice(failure(status, data));
            }
            monitor();
            refreshTrusted();
        });
        break;
    }
}

void AccessManager::refreshTrusted()
{
    if (!hostReady()) {
        return;
    }
    const auto generation = ++m_listVersion;
    request(m_endpoint().hostId, "trusted", Identity::Host, "GET", {},
            [this, generation](int status, const QJsonObject& data) {
        if (generation != m_listVersion) {
            return;
        }
        m_trusted.clear();
        if (status == 200) {
            m_trusted = data.value("items").toArray().toVariantList();
        } else {
            emit notice(failure(status, data));
        }
        emit trustedChanged();
    });
}

void AccessManager::revoke(const QString& trustId)
{
    if (!validKey(trustId)) {
        return;
    }
    for (const auto& value : std::as_const(m_trusted)) {
        if (value.toMap().value("id").toString() == trustId) {
            ++m_listVersion;
            request(m_endpoint().hostId, "trusted/" + trustId, Identity::Host, "DELETE", {},
                    [this](int status, const QJsonObject& data) {
                if (status != 204) {
                    emit notice(failure(status, data));
                }
                refreshTrusted();
            });
            return;
        }
    }
}
} // namespace quickdesk
