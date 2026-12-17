// Copyright 2026 QuickDesk Authors
#include "CloudDeviceManager.h"
#include "ServerManager.h"
#include "AuthManager.h"
#include "HostManager.h"
#include "infra/http/httprequest.h"
#include "infra/log/log.h"

#include <QGuiApplication>
#include <QJsonDocument>
#include <QJsonObject>
#include <QJsonArray>
#include <QUrl>
#include <QTimer>
#include <QRandomGenerator>
#include <QPointer>
#include <QRegularExpression>

#include <algorithm>
#include <utility>

#ifndef QUICKDESK_API_KEY
#define QUICKDESK_API_KEY ""
#endif

namespace quickdesk {

namespace {
constexpr int kRequestTimeoutMs = 10000;
constexpr int kSyncReconnectBaseMs = 1000;   // exponential backoff base
constexpr int kSyncReconnectMaxMs  = 30000;  // cap
}

CloudDeviceManager::CloudDeviceManager(ServerManager* serverManager,
                                         AuthManager* authManager,
                                         HostManager* hostManager,
                                         QObject* parent)
    : QObject(parent)
    , m_serverManager(serverManager)
    , m_authManager(authManager)
    , m_hostManager(hostManager)
{
    m_clock.start();
    m_accessSyncRetry.setSingleShot(true);
    if (m_hostManager) {
        connect(m_hostManager, &HostManager::deviceSecretReady,
                this, &CloudDeviceManager::resetAccessSync);
        connect(&m_accessSyncRetry, &QTimer::timeout, this, [this]() {
            if (m_hostManager->isConnected() && !m_hostManager->lanAccess()->lanOnly()) {
                syncAccessCode(m_hostManager->deviceId(), m_hostManager->accessCode());
            }
        });
    }
    m_reconnectTimer.setSingleShot(true);
    connect(&m_reconnectTimer, &QTimer::timeout, this, &CloudDeviceManager::startSync);
    m_presenceTimer.setInterval(10000);
    connect(&m_presenceTimer, &QTimer::timeout, this, [this]() {
        const auto now = m_clock.elapsed();
        if (m_presence.expire(now) && !m_myDevices.isEmpty()) {
            emit myDevicesChanged();
        }
        if (QGuiApplication::applicationState() == Qt::ApplicationActive &&
            m_presence.due(now, DevicePresence::refreshIntervalMs)) {
            fetchMyDevices();
        }
    });
    const auto invalidate = [this]() {
        ++m_accountEpoch;
        stopSync();
        if (!m_myDevices.isEmpty()) {
            m_myDevices.clear();
            emit myDevicesChanged();
        }
        if (!m_myFavorites.isEmpty()) {
            m_myFavorites.clear();
            emit myFavoritesChanged();
        }
        cancelInvitationRequest();
        emit invitationsInvalidated();
    };
    if (m_authManager) {
        connect(m_authManager, &AuthManager::loginStateChanged, this, invalidate);
    }
    if (m_serverManager) {
        connect(m_serverManager, &ServerManager::serverUrlChanged, this, invalidate);
        connect(m_serverManager, &ServerManager::serverUrlChanged,
                this, &CloudDeviceManager::resetAccessSync);
    }
}

CloudDeviceManager::~CloudDeviceManager()
{
    stopSync();
}

QString CloudDeviceManager::httpBaseUrl() const
{
    QString wsUrl = m_serverManager->serverUrl();
    QString httpUrl = wsUrl;
    httpUrl.replace("ws://", "http://");
    httpUrl.replace("wss://", "https://");
    if (!httpUrl.endsWith("/")) httpUrl += "/";
    return httpUrl;
}

QList<QPair<QString, QString>> CloudDeviceManager::deviceSecretHeaders() const
{
    QList<QPair<QString, QString>> headers;

    // AuthManager::publicHeaders() injects X-API-Key (runtime override
    // > compile-time) when available. apiKeyAuth.Required() wraps the
    // entire /v1 group per main.go.
    for (const auto& h : m_authManager->publicHeaders()) {
        headers.append(h);
    }
    headers.append(qMakePair(QStringLiteral("Content-Type"),
                              QStringLiteral("application/json")));

    if (m_hostManager) {
        QString secret = m_hostManager->deviceSecret();
        if (!secret.isEmpty()) {
            headers.append(qMakePair(QStringLiteral("Authorization"),
                                      QStringLiteral("Bearer ") + secret));
        }
    }
    return headers;
}

// ========================================================================
// My Devices
// ========================================================================

void CloudDeviceManager::cancelInvitationRequest() {
    ++m_invitationRequest;
}

void CloudDeviceManager::fetchInvitations(const QString& deviceId) {
    requestInvitation(QStringLiteral("GET"), deviceId);
}

void CloudDeviceManager::createInvitation(const QString& deviceId, const QString& role,
                                          int expiresIn, int maxUses) {
    if ((role != "view" && role != "file" && role != "control") ||
        (expiresIn != 300 && expiresIn != 1800 && expiresIn != 3600 && expiresIn != 86400) ||
        maxUses < 1 || maxUses > 20) {
        emit invitationFailed(deviceId, false);
        return;
    }
    const QJsonObject settings{{"role", role}, {"expires_in", expiresIn}, {"max_uses", maxUses}};
    requestInvitation(QStringLiteral("POST"), deviceId, {},
                      QString::fromUtf8(QJsonDocument(settings).toJson(QJsonDocument::Compact)));
}

void CloudDeviceManager::revokeInvitation(const QString& deviceId, const QString& id) {
    static const QRegularExpression inviteId(QStringLiteral("^[a-f0-9]{64}$"));
    if (!inviteId.match(id).hasMatch()) {
        emit invitationFailed(deviceId, false);
        return;
    }
    requestInvitation(QStringLiteral("DELETE"), deviceId, id);
}

void CloudDeviceManager::requestInvitation(const QString& method, const QString& deviceId,
                                           const QString& id, const QString& body) {
    const auto request = ++m_invitationRequest;
    static const QRegularExpression devicePattern(QStringLiteral("^[A-Za-z0-9_-]{1,64}$"));
    if (!m_authManager || !m_authManager->isLoggedIn() || !devicePattern.match(deviceId).hasMatch()) {
        emit invitationFailed(deviceId, false);
        return;
    }
    const auto user = m_authManager->userId();
    const auto base = httpBaseUrl();
    const QUrl url(base + "v1/me/devices/" + deviceId + "/invitations" +
                   (id.isEmpty() ? QString() : "/" + id));
    const QPointer<CloudDeviceManager> self(this);
    m_authManager->request(method, url, body,
        [self, user, base, deviceId, id, request, method](int status, const std::string& err, const std::string& data) {
            if (!self) return;
            QMetaObject::invokeMethod(self, [=]() {
                if (!self || request != self->m_invitationRequest || !self->m_authManager->isLoggedIn() ||
                    user != self->m_authManager->userId() || base != self->httpBaseUrl()) return;
                if (!err.empty() || status < 200 || status >= 300) {
                    emit self->invitationFailed(deviceId, status == 404 || status == 405 || status == 501);
                    return;
                }
                if (method == "DELETE") {
                    emit self->invitationRevoked(deviceId, id);
                    return;
                }
                const auto result = QJsonDocument::fromJson(QByteArray::fromStdString(data)).object();
                if (method == "POST") {
                    const auto code = result.value("code").toString();
                    static const QRegularExpression validCode(QStringLiteral("^QDI1-[a-f0-9]{26}$"));
                    if (!validCode.match(code).hasMatch() || result.value("id").toString().isEmpty()) {
                        emit self->invitationFailed(deviceId, false);
                        return;
                    }
                    emit self->invitationCreated(deviceId, result.value("id").toString(), code);
                    return;
                }
                if (!result.value("items").isArray()) {
                    emit self->invitationFailed(deviceId, false);
                    return;
                }
                QVariantList entries;
                for (const auto& item : result.value("items").toArray()) {
                    const auto row = item.toObject();
                    QVariantMap entry;
                    for (const auto* key : {"id", "role", "expires_at", "remaining", "max_uses"})
                        entry.insert(QString::fromLatin1(key), row.value(QString::fromLatin1(key)).toVariant());
                    entries.append(entry);
                }
                emit self->invitationsLoaded(deviceId, entries);
            }, Qt::QueuedConnection);
        });
}

void CloudDeviceManager::refreshDevicesIfStale()
{
    if (m_presence.due(m_clock.elapsed(), DevicePresence::openIntervalMs)) {
        fetchMyDevices();
    }
}

void CloudDeviceManager::reportHostOffline(const QString& deviceId, quint64 attemptRevision)
{
    if (!m_authManager->isLoggedIn() || deviceId.isEmpty()) {
        return;
    }
    if (m_presence.markOffline(deviceId, attemptRevision, m_myDevices)) {
        emit myDevicesChanged();
    }
    // A concurrent event may already have brought this device back online.
    // Only recheck presence, never replay a remote control request.
    if (m_fetchingDevices) {
        m_refreshPending = true;
    } else {
        fetchMyDevices();
    }
}

void CloudDeviceManager::fetchMyDevices()
{
    if (!m_authManager->isLoggedIn() || m_fetchingDevices ||
        (m_hostManager && m_hostManager->lanAccess()->lanOnly())) {
        return;
    }
    m_fetchingDevices = true;
    const auto request = ++m_listRequest;
    const auto revision = m_presence.revision();
    const QUrl url(httpBaseUrl() + "v1/me/devices?access_v2=1");
    m_authManager->request("GET", url, QString(),
        [self = QPointer<CloudDeviceManager>(this), request, revision](
            int status, const std::string& error, const std::string& data) {
            if (!self) {
                return;
            }
            QMetaObject::invokeMethod(self, [self, request, revision, status, error, data]() {
                if (!self || request != self->m_listRequest) {
                    return;
                }
                self->m_fetchingDevices = false;
                if (status != 200 || !error.empty()) {
                    LOG_WARN("[CloudDeviceManager] Device list unavailable: status={}", status);
                } else {
                    const auto doc = QJsonDocument::fromJson(QByteArray::fromStdString(data));
                    if (self->m_presence.applyList(revision, doc.object()["items"],
                                                   self->m_clock.elapsed(), self->m_myDevices)) {
                        emit self->myDevicesChanged();
                    }
                }
                if (self && std::exchange(self->m_refreshPending, false)) {
                    self->fetchMyDevices();
                }
            });
        });
}

void CloudDeviceManager::autoBindDevice(const QString& deviceId)
{
    if (!m_authManager->isLoggedIn() || deviceId.isEmpty()) return;

    // Prove physical host registration as well as user identity. A device ID
    // by itself must never confer owner access on a new client.
    QUrl url(httpBaseUrl() + "v1/me/devices");
    QJsonObject body;
    body["device_id"] = deviceId;
    if (!m_hostManager || m_hostManager->deviceId() != deviceId || m_hostManager->deviceSecret().isEmpty()) {
        return;
    }
    body["device_secret"] = m_hostManager->deviceSecret();
    body["access_v2"] = true;
    QString bodyData = QString::fromUtf8(QJsonDocument(body).toJson(QJsonDocument::Compact));

    m_authManager->request("POST", url, bodyData,
        [this, deviceId](int statusCode, const std::string& errorMsg, const std::string& data) {
            Q_UNUSED(data);
            QMetaObject::invokeMethod(this, [statusCode, errorMsg, deviceId]() {
                if (statusCode != 200 || !errorMsg.empty()) {
                    LOG_WARN("[CloudDeviceManager] autoBindDevice({}) failed: status={} err={}",
                             deviceId.toStdString(), statusCode, errorMsg);
                    return;
                }
                LOG_INFO("[CloudDeviceManager] Device bound: {}",
                         deviceId.toStdString());
                // Authoritative list state converges through WS snapshot +
                // server_rev-ordered device.* events. Do not issue an HTTP
                // fetch here: its derived presence can be older than the
                // queued realtime events and would reintroduce cross-channel
                // ordering races.
            });
        });
}

void CloudDeviceManager::unbindDevice(const QString& deviceId)
{
    if (!m_authManager->isLoggedIn() || deviceId.isEmpty()) return;

    QUrl url(httpBaseUrl() + "v1/me/devices/" + deviceId);

    m_authManager->request("DELETE", url, QString(),
        [this, deviceId](int statusCode, const std::string& errorMsg, const std::string& data) {
            Q_UNUSED(data);
            QMetaObject::invokeMethod(this, [this, statusCode, errorMsg, deviceId]() {
                if (statusCode != 200 || !errorMsg.empty()) {
                    LOG_WARN("[CloudDeviceManager] unbindDevice({}) failed: status={} err={}",
                             deviceId.toStdString(), statusCode, errorMsg);
                    return;
                }
                LOG_INFO("[CloudDeviceManager] Device unbound: {}",
                         deviceId.toStdString());
                // Realtime will emit device.unbound; patch local cache
                // proactively so the UI updates instantly.
                m_presence.changed();
                for (int i = m_myDevices.size() - 1; i >= 0; --i) {
                    if (m_myDevices[i].toMap()["device_id"].toString() == deviceId) {
                        m_myDevices.removeAt(i);
                    }
                }
                emit myDevicesChanged();
            });
        });
}

void CloudDeviceManager::setDeviceRemark(const QString& deviceId, const QString& remark)
{
    if (!m_authManager->isLoggedIn() || deviceId.isEmpty()) return;

    // §2.2: PATCH /v1/me/devices/:device_id {remark?, device_name?}
    QUrl url(httpBaseUrl() + "v1/me/devices/" + deviceId);
    QJsonObject body;
    body["remark"] = remark;
    QString bodyData = QString::fromUtf8(QJsonDocument(body).toJson(QJsonDocument::Compact));

    m_authManager->request("PATCH", url, bodyData,
        [this, deviceId](int statusCode, const std::string& errorMsg, const std::string& data) {
            Q_UNUSED(data);
            QMetaObject::invokeMethod(this, [statusCode, errorMsg, deviceId]() {
                if (statusCode != 200 || !errorMsg.empty()) {
                    LOG_WARN("[CloudDeviceManager] setDeviceRemark({}) failed: status={} err={}",
                             deviceId.toStdString(), statusCode, errorMsg);
                    return;
                }
                LOG_INFO("[CloudDeviceManager] Remark updated for {}",
                         deviceId.toStdString());
                // Local patch — server will emit device.remark.changed
                // via realtime too, but we front-run for snappier UI.
                // Field name is intentionally `remark` (matches server envelope).
                // Note: we don't have the new value echoed back in the
                // response envelope, so rely on the next realtime event
                // for an authoritative refresh. Still, patch what we set
                // ourselves for immediate visibility.
                // (realtime event will overwrite on arrival)
            });
        });
}

void CloudDeviceManager::refreshDeviceAccessCode(const QString& deviceId, qint64 eventRev)
{
    refreshDeviceAccessCodeNow(
        deviceId,
        [deviceId](const QString&) {
            LOG_INFO("[CloudDeviceManager] Refreshed access_code for device: {}",
                     deviceId.toStdString());
        },
        [deviceId](int statusCode, const QString&, const QString& detail) {
            LOG_WARN("[CloudDeviceManager] refreshDeviceAccessCode({}) failed: status={} err={}",
                     deviceId.toStdString(), statusCode, detail.toStdString());
        });
    Q_UNUSED(eventRev);
}

void CloudDeviceManager::refreshDeviceAccessCodeNow(
    const QString& deviceId,
    std::function<void(const QString& accessCode)> onSuccess,
    std::function<void(int httpStatus, const QString& code, const QString& detail)> onError)
{
    if (!m_authManager->isLoggedIn() || deviceId.isEmpty()) {
        if (onError) {
            onError(0, QStringLiteral("NOT_LOGGED_IN"),
                    QStringLiteral("User is not logged in"));
        }
        return;
    }

    QUrl url(httpBaseUrl() + "v1/me/devices/" + deviceId);

    LOG_INFO("[CloudDeviceManager] Refreshing access_code for device={}",
             deviceId.toStdString());

    m_authManager->request("GET", url, QString(),
        [this, deviceId, epoch = m_accountEpoch, rev = deviceRev(deviceId),
         onSuccess = std::move(onSuccess), onError = std::move(onError)](
            int statusCode, const std::string& errorMsg, const std::string& data) mutable {
            QMetaObject::invokeMethod(this, [this, statusCode, errorMsg, data, deviceId, epoch, rev,
                                             onSuccess = std::move(onSuccess),
                                             onError = std::move(onError)]() mutable {
                if (epoch != m_accountEpoch) {
                    return;
                }
                if (statusCode != 200 || !errorMsg.empty()) {
                    QJsonDocument errDoc = QJsonDocument::fromJson(QByteArray::fromStdString(data));
                    QJsonObject errObj = errDoc.object();
                    QString code = errObj.value("code").toString();
                    QString detail = errObj.value("detail").toString();
                    if (detail.isEmpty()) detail = QString::fromStdString(errorMsg);
                    LOG_WARN("[CloudDeviceManager] refreshDeviceAccessCode({}) failed: status={} code={} err={}",
                             deviceId.toStdString(), statusCode, code.toStdString(), detail.toStdString());
                    if (code.isEmpty() && statusCode == 503) {
                        code = QStringLiteral("SERVICE_UNAVAILABLE");
                    }
                    if (onError) {
                        onError(statusCode, code, detail);
                    }
                    return;
                }

                QJsonDocument doc = QJsonDocument::fromJson(QByteArray::fromStdString(data));
                QJsonObject obj = doc.object();
                if (obj["device_id"].toString() != deviceId || rev != deviceRev(deviceId)) {
                    if (onError) {
                        onError(0, QStringLiteral("SESSION_CHANGED"), {});
                    }
                    return;
                }
                if (obj["online"].isBool() && !obj["online"].toBool()) {
                    if (onError) {
                        onError(409, QStringLiteral("HOST_OFFLINE"), {});
                    }
                    return;
                }
                QString accessCode = obj["access_code"].toString();
                if (accessCode.isEmpty()) {
                    LOG_WARN("[CloudDeviceManager] refreshDeviceAccessCode({}) returned empty access_code",
                             deviceId.toStdString());
                    if (onError) {
                        onError(statusCode, QStringLiteral("INVALID_RESPONSE"),
                                QStringLiteral("server returned empty access_code"));
                    }
                    return;
                }

                int idx = -1;
                for (int i = 0; i < m_myDevices.size(); ++i) {
                    if (m_myDevices[i].toMap()["device_id"].toString() == deviceId) {
                        idx = i;
                        break;
                    }
                }

                if (idx < 0) {
                    // The device was removed by a newer snapshot or unbound.
                    // A late credential lookup must never reinsert it.
                    if (onError) {
                        onError(0, QStringLiteral("SESSION_CHANGED"), {});
                    }
                    return;
                }

                QVariantMap row = m_myDevices[idx].toMap();
                if (row["access_code"].toString() == accessCode) {
                    if (m_serverRev > deviceRev(deviceId)) {
                        setDeviceRev(deviceId, m_serverRev);
                    }
                    LOG_INFO("[CloudDeviceManager] access_code already current for device={}",
                             deviceId.toStdString());
                    if (onSuccess) onSuccess(accessCode);
                    return;
                }

                row["access_code"] = accessCode;
                if (m_serverRev > deviceRev(deviceId)) {
                    setDeviceRev(deviceId, m_serverRev);
                }
                m_myDevices[idx] = row;
                emit myDevicesChanged();
                LOG_INFO("[CloudDeviceManager] Refreshed access_code for device: {}",
                         deviceId.toStdString());
                if (onSuccess) onSuccess(accessCode);
            });
        });
}

void CloudDeviceManager::resetAccessSync()
{
    ++m_accessSyncRequest;
    m_accessSyncRetry.stop();
    m_uploadingCode.clear();
    m_lastSyncedDeviceId.clear();
    m_lastSyncedAccessCode.clear();
}

// §2.23: Qt syncs access_code using Bearer <device_secret>. device_secret
// is NOT the user access_token — so we bypass AuthManager::request()
// (which injects the user Bearer) and build headers manually.
void CloudDeviceManager::syncAccessCode(const QString& deviceId, const QString& accessCode)
{
    if (deviceId.isEmpty() || accessCode.isEmpty()) return;
    if (!m_hostManager || m_hostManager->deviceSecret().isEmpty()) {
        LOG_WARN("[CloudDeviceManager] syncAccessCode skipped: no device_secret yet");
        return;
    }

    // R28: MainController wires THREE host-side signals
    // (hostReady / accessCodeChanged / deviceSecretReady) to this
    // method; they all fire within a few ms when the host finishes
    // starting up. Suppress duplicate uploads of the exact same
    // (device_id, access_code) pair so we don't PUT 3× and publish 3
    // `device.access_code.changed` events in succession.
    if (m_hostManager->lanAccess()->lanOnly() || deviceId != m_hostManager->deviceId() ||
        accessCode != m_hostManager->accessCode() || m_uploadingCode == accessCode) {
        return;
    }
    if (deviceId == m_lastSyncedDeviceId && accessCode == m_lastSyncedAccessCode) {
        LOG_INFO("[CloudDeviceManager] syncAccessCode skipped (already up-to-date) for device={}",
                 deviceId.toStdString());
        return;
    }

    m_accessSyncRetry.stop();
    m_uploadingCode = accessCode;
    const auto request = ++m_accessSyncRequest;
    QUrl url(httpBaseUrl() + "v1/devices/" + deviceId + "/access-code");
    auto headers = deviceSecretHeaders();

    QJsonObject body;
    body["access_code"] = accessCode;
    QString bodyData = QString::fromUtf8(QJsonDocument(body).toJson(QJsonDocument::Compact));

    LOG_INFO("[CloudDeviceManager] Syncing access_code for device={} (Bearer device_secret)",
             deviceId.toStdString());

    infra::HttpRequest::instance().sendPutRequest(
        url, headers, bodyData, kRequestTimeoutMs,
        [self = QPointer<CloudDeviceManager>(this), request, deviceId, accessCode](
            int statusCode, const std::string& errorMsg, const std::string&) {
            if (!self) {
                return;
            }
            QMetaObject::invokeMethod(self, [self, request, statusCode, errorMsg,
                                             deviceId, accessCode]() {
                if (!self || request != self->m_accessSyncRequest) {
                    return;
                }
                self->m_uploadingCode.clear();
                if (self->m_hostManager->deviceId() != deviceId || self->m_hostManager->accessCode() != accessCode) {
                    return;
                }
                if (statusCode != 200 || !errorMsg.empty()) {
                    LOG_WARN("[CloudDeviceManager] syncAccessCode failed: status={}", statusCode);
                    if (statusCode == 0 || statusCode == 408 || statusCode == 429 || statusCode >= 500) {
                        self->m_accessSyncRetry.start(30000);
                    }
                    return;
                }
                LOG_INFO("[CloudDeviceManager] Access code synced for device: {}",
                         deviceId.toStdString());
                // R28: remember what we successfully pushed so the next
                // MainController signal with the same (deviceId, code)
                // short-circuits in syncAccessCode().
                self->m_lastSyncedDeviceId = deviceId;
                self->m_lastSyncedAccessCode = accessCode;
                // Local cache patch (realtime will confirm via
                // device.access_code.changed event — which does NOT
                // include the plaintext code; that's why we patch locally).
                for (int i = 0; i < self->m_myDevices.size(); ++i) {
                    QVariantMap d = self->m_myDevices[i].toMap();
                    if (d["device_id"].toString() == deviceId) {
                        d["access_code"] = accessCode;
                        self->m_myDevices[i] = d;
                        emit self->myDevicesChanged();
                        break;
                    }
                }
            });
        });
}

// §2.6: POST /v1/devices/:device_id/access-code:verify.
// Auth path here is X-API-Key (via publicHeaders), NOT device_secret:
// any Qt instance can mint a client-side signal_token for any host
// whose access_code it knows — mirrors the WebClient flow.
void CloudDeviceManager::verifyAccessCode(
    const QString& deviceId,
    const QString& accessCode,
    std::function<void(const QString& signalToken, const QString& role)> onSuccess,
    std::function<void(int, const QString&, const QString&)> onError) {
    if (deviceId.isEmpty() || accessCode.isEmpty()) {
        if (onError) onError(0, QStringLiteral("INVALID_ARGUMENT"),
                             QStringLiteral("deviceId / accessCode empty"));
        return;
    }

    QUrl url(httpBaseUrl() + "v1/devices/" + deviceId +
             "/access-code:verify");

    QList<QPair<QString, QString>> headers;
    // publicHeaders gives us X-API-Key (runtime override > compile-time).
    if (m_authManager) {
        for (const auto& h : m_authManager->publicHeaders()) {
            headers.append(h);
        }
    }
    headers.append(qMakePair(QStringLiteral("Content-Type"),
                              QStringLiteral("application/json")));

    QJsonObject body;
    body["code"] = accessCode;
    QString bodyData =
        QString::fromUtf8(QJsonDocument(body).toJson(QJsonDocument::Compact));

    LOG_INFO("[CloudDeviceManager] verifyAccessCode device={} (X-API-Key)",
             deviceId.toStdString());

    infra::HttpRequest::instance().sendPostRequest(
        url, headers, bodyData, kRequestTimeoutMs,
        [self = QPointer<CloudDeviceManager>(this), epoch = m_accountEpoch,
         invitation = accessCode.startsWith("QDI1-"),
         onSuccess = std::move(onSuccess),
         onError = std::move(onError)](int statusCode,
                                        const std::string& errorMsg,
                                        const std::string& data) {
            if (!self) return;
            QMetaObject::invokeMethod(
                self, [=, onSuccess = std::move(onSuccess),
                       onError = std::move(onError)]() mutable {
                    if (invitation && epoch != self->m_accountEpoch) {
                        if (onError) onError(0, QStringLiteral("SESSION_CHANGED"), QString());
                        return;
                    }
                    QJsonDocument doc = QJsonDocument::fromJson(
                        QByteArray::fromStdString(data));
                    QJsonObject obj = doc.object();
                    if (statusCode == 200 && errorMsg.empty()) {
                        QString token = obj.value("signal_token").toString();
                        if (token.isEmpty()) {
                            if (onError) {
                                onError(statusCode,
                                        QStringLiteral("INVALID_RESPONSE"),
                                        QStringLiteral(
                                            "server returned no signal_token"));
                            }
                            return;
                        }
                        const auto role = obj.value("invite_role").toString();
                        if (invitation && role != "view" && role != "file" && role != "control") {
                            if (onError) onError(statusCode, QStringLiteral("INVALID_RESPONSE"), QString());
                            return;
                        }
                        if (onSuccess) onSuccess(token, invitation ? role : QString());
                        return;
                    }
                    // RFC 7807 problem+json: {code, title, detail, status}.
                    QString code = obj.value("code").toString();
                    QString detail = obj.value("detail").toString();
                    if (detail.isEmpty()) detail = QString::fromStdString(errorMsg);
                    LOG_WARN("[CloudDeviceManager] verifyAccessCode failed: status={}", statusCode);
                    if (invitation) detail.clear();
                    if (onError) onError(statusCode, code, detail);
                });
        });
}

QString CloudDeviceManager::getDeviceAccessCode(const QString& deviceId) const
{
    for (const auto& v : m_myDevices) {
        QVariantMap d = v.toMap();
        if (d["device_id"].toString() == deviceId) {
            return d["access_code"].toString();
        }
    }
    return QString();
}

QString CloudDeviceManager::getDeviceOs(const QString& deviceId) const
{
    // Unknown devices keep the native mapping; never infer OS from a name.
    for (const auto* devices : {&m_myDevices, &m_myFavorites}) {
        for (const auto& value : *devices) {
            const auto device = value.toMap();
            if (device.value("device_id").toString() == deviceId) {
                const QString os = device.value("os").toString().trimmed().toLower();
                if (!os.isEmpty()) return os;
            }
        }
    }
    return {};
}

QString CloudDeviceManager::getDeviceDisplayName(const QString& deviceId) const
{
    for (const auto& v : m_myDevices) {
        QVariantMap d = v.toMap();
        if (d["device_id"].toString() == deviceId) {
            QString remark = d["remark"].toString();
            if (!remark.isEmpty())
                return remark + " (" + deviceId + ")";
            QString name = d["device_name"].toString();
            if (!name.isEmpty())
                return name + " (" + deviceId + ")";
            break;
        }
    }

    for (const auto& v : m_myFavorites) {
        QVariantMap f = v.toMap();
        if (f["device_id"].toString() == deviceId) {
            QString name = f["device_name"].toString();
            if (!name.isEmpty())
                return name + " (" + deviceId + ")";
            break;
        }
    }

    return deviceId;
}

void CloudDeviceManager::fetchDeviceOs(
    const QString& deviceId,
    std::function<void(const QString& os)> callback)
{
    const QString cachedOs = getDeviceOs(deviceId);
    if (!cachedOs.isEmpty() || !m_authManager->isLoggedIn()) {
        callback(cachedOs);
        return;
    }

    QUrl url(httpBaseUrl() + "v1/me/devices/" + deviceId + "?access_v2=1");
    m_authManager->request(
        "GET", url, QString(),
        [this, deviceId, callback = std::move(callback)](
            int statusCode, const std::string& errorMsg,
            const std::string& data) mutable {
            QMetaObject::invokeMethod(
                this, [deviceId, callback = std::move(callback), statusCode,
                       errorMsg, data]() mutable {
                    if (statusCode != 200 || !errorMsg.empty()) {
                        LOG_WARN("[CloudDeviceManager] fetchDeviceOs failed: "
                                 "device={} status={} err={}",
                                 deviceId.toStdString(), statusCode, errorMsg);
                        callback(QString());
                        return;
                    }
                    const QJsonObject device = QJsonDocument::fromJson(
                        QByteArray::fromStdString(data)).object();
                        callback(device.value("os").toString().trimmed().toLower());
                });
        });
}

// ========================================================================
// Connection record
// ========================================================================

void CloudDeviceManager::recordConnection(const QString& deviceId, int duration,
                                           const QString& status, const QString& errorMsg)
{
    if (!m_authManager->isLoggedIn() || deviceId.isEmpty()) return;

    QUrl url(httpBaseUrl() + "v1/me/connections");
    QJsonObject body;
    body["device_id"] = deviceId;
    body["duration"]  = duration;
    body["status"]    = status;
    if (!errorMsg.isEmpty()) body["error_msg"] = errorMsg;
    // Best-effort enrichment: look up display name from current cache.
    QString name = getDeviceDisplayName(deviceId);
    if (name != deviceId) body["device_name"] = name;

    QString bodyData = QString::fromUtf8(QJsonDocument(body).toJson(QJsonDocument::Compact));

    m_authManager->request("POST", url, bodyData,
        [deviceId, status](int statusCode, const std::string& errorMsg, const std::string& data) {
            Q_UNUSED(data);
            if (statusCode != 200 || !errorMsg.empty()) {
                LOG_WARN("[CloudDeviceManager] recordConnection failed: status={} err={}",
                         statusCode, errorMsg);
                return;
            }
            LOG_INFO("[CloudDeviceManager] Connection recorded: device={}, status={}",
                     deviceId.toStdString(), status.toStdString());
        });
}

void CloudDeviceManager::fetchConnectionLogs()
{
    if (!m_authManager->isLoggedIn()) return;

    QUrl url(httpBaseUrl() + "v1/me/connections");

    m_authManager->request("GET", url, QString(),
        [this](int statusCode, const std::string& errorMsg, const std::string& data) {
            QMetaObject::invokeMethod(this, [this, statusCode, errorMsg, data]() {
                if (statusCode != 200 || !errorMsg.empty()) {
                    LOG_WARN("[CloudDeviceManager] fetchConnectionLogs failed: status={} err={}",
                             statusCode, errorMsg);
                    return;
                }
                QJsonDocument doc = QJsonDocument::fromJson(QByteArray::fromStdString(data));
                // §2.3 list envelope: {items:[], next_cursor}
                QJsonArray logs = doc.object()["items"].toArray();
                m_connectionLogs.clear();
                for (const auto& v : logs) {
                    m_connectionLogs.append(v.toObject().toVariantMap());
                }
                LOG_INFO("[CloudDeviceManager] Fetched {} connection logs",
                         m_connectionLogs.size());
                emit connectionLogsChanged();
            });
        });
}

// ========================================================================
// Favorites
// ========================================================================

void CloudDeviceManager::fetchFavorites()
{
    if (!m_authManager->isLoggedIn()) return;

    QUrl url(httpBaseUrl() + "v1/me/favorites");

    m_authManager->request("GET", url, QString(),
        [this](int statusCode, const std::string& errorMsg, const std::string& data) {
            QMetaObject::invokeMethod(this, [this, statusCode, errorMsg, data]() {
                if (statusCode != 200 || !errorMsg.empty()) {
                    LOG_WARN("[CloudDeviceManager] fetchFavorites failed: status={} err={}",
                             statusCode, errorMsg);
                    return;
                }
                QJsonDocument doc = QJsonDocument::fromJson(QByteArray::fromStdString(data));
                QJsonArray favorites = doc.object()["items"].toArray();
                m_myFavorites.clear();
                for (const auto& v : favorites) {
                    m_myFavorites.append(v.toObject().toVariantMap());
                }
                LOG_INFO("[CloudDeviceManager] Fetched {} favorites",
                         m_myFavorites.size());
                emit myFavoritesChanged();
            });
        });
}

void CloudDeviceManager::addFavorite(const QString& deviceId,
                                       const QString& name,
                                       const QString& password)
{
    if (!m_authManager->isLoggedIn() || deviceId.isEmpty()) return;

    QString favName = name;
    if (favName.isEmpty()) {
        for (const auto& v : m_myDevices) {
            QVariantMap d = v.toMap();
            if (d["device_id"].toString() == deviceId) {
                favName = d["remark"].toString();
                if (favName.isEmpty()) favName = d["device_name"].toString();
                break;
            }
        }
    }

    QUrl url(httpBaseUrl() + "v1/me/favorites");
    QJsonObject body;
    body["device_id"] = deviceId;
    if (!favName.isEmpty()) body["device_name"] = favName;
    if (!password.isEmpty() && !password.startsWith("QDI1-")) body["access_password"] = password;
    QString bodyData = QString::fromUtf8(QJsonDocument(body).toJson(QJsonDocument::Compact));

    m_authManager->request("POST", url, bodyData,
        [this](int statusCode, const std::string& errorMsg, const std::string& data) {
            Q_UNUSED(data);
            QMetaObject::invokeMethod(this, [this, statusCode, errorMsg]() {
                if (statusCode != 200 || !errorMsg.empty()) {
                    LOG_WARN("[CloudDeviceManager] addFavorite failed: status={} err={}",
                             statusCode, errorMsg);
                    return;
                }
                LOG_INFO("[CloudDeviceManager] Favorite added");
                // realtime favorite.added will arrive shortly; refetch
                // once as a fallback for immediate visibility.
                fetchFavorites();
            });
        });
}

void CloudDeviceManager::updateFavorite(const QString& deviceId,
                                         const QString& name,
                                         const QString& password)
{
    if (!m_authManager->isLoggedIn() || deviceId.isEmpty()) return;

    QUrl url(httpBaseUrl() + "v1/me/favorites/" + deviceId);
    QJsonObject body;
    if (!name.isEmpty())     body["device_name"]     = name;
    if (!password.isEmpty() && !password.startsWith("QDI1-")) body["access_password"] = password;
    QString bodyData = QString::fromUtf8(QJsonDocument(body).toJson(QJsonDocument::Compact));

    m_authManager->request("PATCH", url, bodyData,
        [this](int statusCode, const std::string& errorMsg, const std::string& data) {
            Q_UNUSED(data);
            QMetaObject::invokeMethod(this, [this, statusCode, errorMsg]() {
                if (statusCode != 200 || !errorMsg.empty()) {
                    LOG_WARN("[CloudDeviceManager] updateFavorite failed: status={} err={}",
                             statusCode, errorMsg);
                    return;
                }
                LOG_INFO("[CloudDeviceManager] Favorite updated");
                fetchFavorites();
            });
        });
}

void CloudDeviceManager::removeFavorite(const QString& deviceId)
{
    if (!m_authManager->isLoggedIn() || deviceId.isEmpty()) return;

    QUrl url(httpBaseUrl() + "v1/me/favorites/" + deviceId);

    m_authManager->request("DELETE", url, QString(),
        [this, deviceId](int statusCode, const std::string& errorMsg, const std::string& data) {
            Q_UNUSED(data);
            QMetaObject::invokeMethod(this, [this, statusCode, errorMsg, deviceId]() {
                if (statusCode != 200 || !errorMsg.empty()) {
                    LOG_WARN("[CloudDeviceManager] removeFavorite failed: status={} err={}",
                             statusCode, errorMsg);
                    return;
                }
                LOG_INFO("[CloudDeviceManager] Favorite removed");
                // Local patch plus refetch fallback.
                for (int i = m_myFavorites.size() - 1; i >= 0; --i) {
                    if (m_myFavorites[i].toMap()["device_id"].toString() == deviceId) {
                        m_myFavorites.removeAt(i);
                    }
                }
                emit myFavoritesChanged();
            });
        });
}

// ========================================================================
// Realtime events WebSocket (§2.7 / §2.8)
// ========================================================================

void CloudDeviceManager::startSync()
{
    if (!m_authManager->isLoggedIn() || (m_hostManager && m_hostManager->lanAccess()->lanOnly())) {
        return;
    }
    m_reconnectTimer.stop();
    if (!m_presenceTimer.isActive()) {
        m_presenceTimer.start();
    }
    if (m_syncSocket) {
        disconnect(m_syncSocket, nullptr, this, nullptr);
        m_syncSocket->close();
        m_syncSocket->deleteLater();
        m_syncSocket = nullptr;
        m_syncAuthOk = false;
        m_syncBootstrapComplete = false;
        m_syncFamilyId.clear();
    }

    m_syncAuthOk = false;
    m_syncBootstrapComplete = false;
    m_syncFamilyId.clear();
    m_syncSocket = new QWebSocket(QString(),
                                    QWebSocketProtocol::VersionLatest, this);
    connect(m_syncSocket, &QWebSocket::textMessageReceived,
            this, &CloudDeviceManager::onSyncTextMessageReceived);
    connect(m_syncSocket, &QWebSocket::disconnected,
            this, &CloudDeviceManager::onSyncDisconnected);
    connect(m_syncSocket, &QWebSocket::connected,
            this, &CloudDeviceManager::onSyncConnected);

    QString wsUrl = m_serverManager->serverUrl();
    if (!wsUrl.endsWith("/")) wsUrl += "/";
    // §2.16: WS URL does NOT carry the token. First-frame auth (§2.13).
    wsUrl += "v1/realtime/events";

    LOG_INFO("[CloudDeviceManager] Connecting realtime events WebSocket: {}",
             wsUrl.toStdString());
    m_syncSocket->open(QUrl(wsUrl));
}

void CloudDeviceManager::stopSync()
{
    m_presenceTimer.stop();
    m_reconnectTimer.stop();
    ++m_listRequest;
    m_fetchingDevices = false;
    m_refreshPending = false;
    m_presence.reset();
    m_reconnectAttempt = 0;
    if (m_syncSocket) {
        disconnect(m_syncSocket, nullptr, this, nullptr);
        m_syncSocket->close();
        m_syncSocket->deleteLater();
        m_syncSocket = nullptr;
        m_syncAuthOk = false;
        m_syncBootstrapComplete = false;
        m_syncFamilyId.clear();
        m_serverRev = 0;
        m_lastAppliedRev = 0;
        m_deviceRevs.clear();
        LOG_INFO("[CloudDeviceManager] Realtime events WebSocket stopped");
    }
}

void CloudDeviceManager::onSyncConnected()
{
    // Server expects first-frame auth (§2.13). Don't fire syncConnected()
    // yet — we want to wait for auth_ok so subscribers (autoBindDevice)
    // act only after the server has accepted the token.
    sendAuthFrame();
}

void CloudDeviceManager::sendAuthFrame()
{
    if (!m_syncSocket || !m_authManager->isLoggedIn()) return;

    QJsonObject auth;
    auth["type"] = "auth";
    auth["access_v2"] = true;
    auth["access_token"] = m_authManager->token();
    // Presence may have changed during an outage without an event being
    // appended. Always bootstrap from a new snapshot instead of replay alone.
    QString payload = QString::fromUtf8(QJsonDocument(auth).toJson(QJsonDocument::Compact));
    m_syncSocket->sendTextMessage(payload);
    LOG_INFO("[CloudDeviceManager] Requested full WS snapshot");
}

void CloudDeviceManager::onSyncTextMessageReceived(const QString& message)
{
    QJsonDocument doc = QJsonDocument::fromJson(message.toUtf8());
    if (!doc.isObject()) return;
    QJsonObject msg = doc.object();
    QString type = msg["type"].toString();

    qint64 frameRev = 0;
    if (msg.contains("server_rev")) {
        frameRev = msg["server_rev"].toVariant().toLongLong();
    }

    // Track the latest revision within this WebSocket session.
    if (frameRev > 0) {
        if (frameRev > m_serverRev) m_serverRev = frameRev;
    }

    LOG_DEBUG("[CloudDeviceManager] WS frame type={} server_rev={}",
              type.toStdString(), m_serverRev);

    if (type == "auth_ok") {
        m_syncAuthOk = true;
        m_syncBootstrapComplete = false;
        QString familyId = msg["data"].toObject()["family_id"].toString();
        if (!familyId.isEmpty()) {
            m_syncFamilyId = familyId;
        }
        LOG_INFO("[CloudDeviceManager] Realtime events auth_ok (family_id_present={})",
                 !m_syncFamilyId.isEmpty());
        return;
    }
    if (type == "error") {
        QString code = msg["data"].toObject()["code"].toString();
        LOG_WARN("[CloudDeviceManager] WS server error code={}", code.toStdString());
        // TOKEN_INVALID / AUTH_INVALID — the WS auth token was rejected.
        // Proactively kick an HTTP refresh so the next reconnect uses a
        // fresh access_token (otherwise we'd loop on the same bad token).
        // We rely on AuthManager's internal de-dup (m_refreshQueue) to
        // avoid storming refresh when HTTP traffic is already refreshing.
        if (code == QLatin1String("TOKEN_INVALID") ||
            code == QLatin1String("AUTH_INVALID")) {
            // Use a GET /v1/me to trigger the 401 → refresh cascade; it
            // has no side effects server-side and is the minimum call
            // that routes through AuthManager::request().
            QUrl url(httpBaseUrl() + "v1/me");
            m_authManager->request("GET", url, QString(),
                [](int, const std::string&, const std::string&) { /* no-op */ });
        }
        m_syncSocket->close();
        return;
    }
    if (type == "snapshot_required") {
        LOG_INFO("[CloudDeviceManager] snapshot_required — waiting for full snapshot");
        return;
    }
    if (type == "snapshot") {
        if (!m_syncAuthOk || !msg["data"].toObject()["devices"].isArray()) {
            return;
        }
        if (m_syncBootstrapComplete && !shouldApplyWireFrame(type, frameRev)) {
            return;
        }
        m_lastAppliedRev = frameRev;
        m_serverRev = frameRev;
        m_presence.confirmed(m_clock.elapsed());
        handleSnapshotFrame(msg);
        return;
    }
    if (type == "bootstrap_done") {
        if (frameRev > m_lastAppliedRev) m_lastAppliedRev = frameRev;
        m_syncBootstrapComplete = true;
        // Authentication may succeed even if reading the initial snapshot
        // failed. Reset backoff only after the full bootstrap completed.
        m_reconnectAttempt = 0;
        LOG_INFO("[CloudDeviceManager] Realtime events bootstrap_done (server_rev={})", m_lastAppliedRev);
        emit syncConnected();
        return;
    }
    if (type == "session.revoked") {
        if (frameRev <= m_lastAppliedRev) {
            LOG_INFO("[CloudDeviceManager] Ignoring stale session.revoked rev={} applied_rev={}",
                     frameRev, m_lastAppliedRev);
            return;
        }
        m_lastAppliedRev = frameRev;
        handleEventFrame(msg);
        return;
    }
    if (!shouldApplyWireFrame(type, frameRev)) return;
    // Anything else is a domain event (§2.7).
    handleEventFrame(msg);
    emit syncMessage(msg);
}

void CloudDeviceManager::onSyncDisconnected()
{
    bool wasAuthOk = m_syncAuthOk;
    m_syncAuthOk = false;
    m_syncBootstrapComplete = false;
    m_syncFamilyId.clear();
    int attempt = ++m_reconnectAttempt;
    int delayMs = qMin(kSyncReconnectBaseMs * (1 << qMin(attempt - 1, 5)),
                        kSyncReconnectMaxMs);
    // Add a small random jitter (§2.15 thundering-herd).
    delayMs += QRandomGenerator::global()->bounded(500);

    LOG_WARN("[CloudDeviceManager] Realtime WS disconnected (was_auth_ok={}, attempt={}), reconnecting in {}ms",
             wasAuthOk, attempt, delayMs);
    emit syncDisconnected();
    if (m_authManager->isLoggedIn()) {
        m_reconnectTimer.start(delayMs);
    }
}

bool CloudDeviceManager::shouldApplyWireFrame(const QString& type, qint64 rev)
{
    if (rev <= 0) {
        LOG_WARN("[CloudDeviceManager] Ignoring {} without server_rev", type.toStdString());
        return false;
    }
    if (rev <= m_lastAppliedRev) {
        LOG_INFO("[CloudDeviceManager] Ignoring stale {} rev={} applied_rev={}",
                 type.toStdString(), rev, m_lastAppliedRev);
        return false;
    }
    m_lastAppliedRev = rev;
    return true;
}

void CloudDeviceManager::setDeviceRev(const QString& deviceId, qint64 rev)
{
    if (!deviceId.isEmpty() && rev > 0) {
        m_deviceRevs[deviceId] = rev;
    }
}

qint64 CloudDeviceManager::deviceRev(const QString& deviceId) const
{
    return m_deviceRevs.value(deviceId, 0);
}

void CloudDeviceManager::handleSnapshotFrame(const QJsonObject& msg)
{
    QJsonObject data = msg["data"].toObject();
    qint64 rev = msg["server_rev"].toVariant().toLongLong();

    QJsonArray devices = data["devices"].toArray();
    m_myDevices.clear();
    m_deviceRevs.clear();
    int onlineCount = 0;
    int loggedInCount = 0;
    QStringList diagParts;
    for (const auto& v : devices) {
        QJsonObject obj = v.toObject();
        QVariantMap row = obj.toVariantMap();
        if (obj["online"].toBool()) ++onlineCount;
        if (obj["logged_in"].toBool()) ++loggedInCount;
        diagParts.append(QStringLiteral("%1{online=%2 logged_in=%3 os=%4}")
            .arg(obj["device_id"].toString(),
                 obj["online"].toBool() ? QStringLiteral("true") : QStringLiteral("false"),
                 obj["logged_in"].toBool() ? QStringLiteral("true") : QStringLiteral("false"),
                 obj["os"].toString()));
        setDeviceRev(obj["device_id"].toString(), rev);
        m_myDevices.append(row);
    }
    emit myDevicesChanged();

    QJsonArray favorites = data["favorites"].toArray();
    m_myFavorites.clear();
    for (const auto& v : favorites) {
        m_myFavorites.append(v.toObject().toVariantMap());
    }
    emit myFavoritesChanged();

    std::sort(diagParts.begin(), diagParts.end());
    LOG_INFO("[CloudDeviceManager] snapshot applied: devices={} online={} logged_in={} favorites={} server_rev={} details={}",
             m_myDevices.size(), onlineCount, loggedInCount, m_myFavorites.size(), m_serverRev,
             diagParts.join(';').toStdString());
}

void CloudDeviceManager::handleEventFrame(const QJsonObject& msg)
{
    QString type = msg["type"].toString();
    QJsonObject data = msg["data"].toObject();

    if (type.startsWith("device.")) {
        m_presence.changed();
        applyDeviceEvent(type, data);
    } else if (type.startsWith("favorite.")) {
        applyFavoriteEvent(type, data);
    } else if (type == "session.revoked") {
        QString revokedFamily = data["family_id"].toString();
        if (!revokedFamily.isEmpty() && !m_syncFamilyId.isEmpty() &&
            revokedFamily != m_syncFamilyId) {
            LOG_WARN("[CloudDeviceManager] Ignoring session.revoked for different family (rev={}, has_current_family=true)",
                     msg["server_rev"].toVariant().toLongLong());
            return;
        }
        LOG_WARN("[CloudDeviceManager] session.revoked received — clearing user session without changing device session intent");
        m_authManager->handleServerSessionRevoked();
    } else {
        LOG_DEBUG("[CloudDeviceManager] unhandled event type: {}",
                  type.toStdString());
    }
}

// Patch m_myDevices in-place for a device event. §2.8: "直接 patch 本地设备
// 列表，不回拉 fetchMyDevices"。
void CloudDeviceManager::applyDeviceEvent(const QString& type, const QJsonObject& data)
{
    QString deviceId = data["device_id"].toString();
    if (deviceId.isEmpty()) return;
    qint64 rev = m_lastAppliedRev;

    // Find existing row (if any).
    int idx = -1;
    for (int i = 0; i < m_myDevices.size(); ++i) {
        if (m_myDevices[i].toMap()["device_id"].toString() == deviceId) {
            idx = i;
            break;
        }
    }

    if (type == "device.unbound" || type == "device.ownership.lost") {
        if (idx >= 0) {
            m_myDevices.removeAt(idx);
            emit myDevicesChanged();
        }
        setDeviceRev(deviceId, rev);
        return;
    }
    if (type == "device.bound" || type == "device.added") {
        // Insert or patch from the event payload only. The snapshot is the
        // authoritative full baseline; subsequent events are revision-ordered
        // patches. Avoid HTTP refetch here so cross-channel ordering cannot
        // reintroduce stale online/offline state.
        if (idx < 0) {
            QVariantMap stub;
            stub["device_id"] = deviceId;
            for (auto it = data.constBegin(); it != data.constEnd(); ++it) {
                stub[it.key()] = it.value().toVariant();
            }
            setDeviceRev(deviceId, rev);
            m_myDevices.append(stub);
            emit myDevicesChanged();
        } else {
            QVariantMap row = m_myDevices[idx].toMap();
            if (rev <= deviceRev(deviceId)) return;
            for (auto it = data.constBegin(); it != data.constEnd(); ++it) {
                row[it.key()] = it.value().toVariant();
            }
            setDeviceRev(deviceId, rev);
            m_myDevices[idx] = row;
            emit myDevicesChanged();
        }
        return;
    }
    // For update events, patch selected fields on the existing row.
    if (idx < 0) {
        // A revision-ordered event for a device missing from the local
        // cache can happen when a minimal event follows a replay/snapshot
        // boundary. Insert a sparse row and let later patch/snapshot fill it.
        QVariantMap stub;
        stub["device_id"] = deviceId;
        for (auto it = data.constBegin(); it != data.constEnd(); ++it) {
            stub[it.key()] = it.value().toVariant();
        }
        setDeviceRev(deviceId, rev);
        m_myDevices.append(stub);
        emit myDevicesChanged();
        return;
    }

    QVariantMap row = m_myDevices[idx].toMap();
    if (rev <= deviceRev(deviceId)) return;
    bool changed = false;
    auto copyField = [&](const QString& key) {
        if (data.contains(key)) {
            row[key] = data[key].toVariant();
            changed = true;
        }
    };

    if (type == "device.online.changed") {
        bool prevOnline = row["online"].toBool();
        bool prevLoggedIn = row["logged_in"].toBool();
        copyField("online");
        // logged_in is derived from logged_in_intent && online; if the
        // server didn't send it, recompute locally.
        if (data.contains("logged_in")) {
            copyField("logged_in");
        } else if (data.contains("online")) {
            bool online = data["online"].toBool();
            bool prevLI = row["logged_in"].toBool();
            row["logged_in"] = online && prevLI;
            changed = true;
        }
        LOG_INFO("[CloudDeviceManager] device.online.changed device={} rev={} online {}->{} logged_in {}->{} payload_online={} payload_logged_in={}",
                 deviceId.toStdString(), rev,
                 prevOnline, row["online"].toBool(),
                 prevLoggedIn, row["logged_in"].toBool(),
                 data.contains("online"), data.contains("logged_in"));
    } else if (type == "device.session.updated") {
        bool prevOnline = row["online"].toBool();
        bool prevLoggedIn = row["logged_in"].toBool();
        copyField("logged_in");
        copyField("online");
        LOG_INFO("[CloudDeviceManager] device.session.updated device={} rev={} online {}->{} logged_in {}->{}",
                 deviceId.toStdString(), rev,
                 prevOnline, row["online"].toBool(),
                 prevLoggedIn, row["logged_in"].toBool());
    } else if (type == "device.access_code.changed") {
        // Owner sessions mint a one-shot grant on demand. Do not download
        // fresh plaintext codes in response to a device change event.
        row.remove("access_code");
        changed = true;
    } else if (type == "device.remark.changed") {
        copyField("remark");
    } else if (type == "device.device_name.changed") {
        copyField("device_name");
    } else if (type == "device.secret.rotated") {
        // §2.17: we're no longer a valid device_secret holder. HostManager
        // will rediscover via next provision cycle (stage 4); for now,
        // just log.
        LOG_WARN("[CloudDeviceManager] device.secret.rotated for {}",
                 deviceId.toStdString());
        return;
    }

    if (changed) {
        setDeviceRev(deviceId, rev);
        m_myDevices[idx] = row;
        emit myDevicesChanged();
    }
}

void CloudDeviceManager::applyFavoriteEvent(const QString& type, const QJsonObject& data)
{
    QString deviceId = data["device_id"].toString();
    if (deviceId.isEmpty()) return;

    if (type == "favorite.removed") {
        for (int i = m_myFavorites.size() - 1; i >= 0; --i) {
            if (m_myFavorites[i].toMap()["device_id"].toString() == deviceId) {
                m_myFavorites.removeAt(i);
            }
        }
        emit myFavoritesChanged();
        return;
    }

    // added/updated: favorite events don't always carry the full row
    // (server may choose to only send device_id for privacy). Refetch.
    fetchFavorites();
}

QVariantList CloudDeviceManager::myDevices()       const { return m_presence.visibleRows(m_myDevices); }
QVariantList CloudDeviceManager::myFavorites()     const { return m_myFavorites; }
QVariantList CloudDeviceManager::connectionLogs()  const { return m_connectionLogs; }

} // namespace quickdesk
