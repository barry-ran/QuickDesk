// Copyright 2026 QuickDesk Authors
// Client Manager Implementation

#include "ClientManager.h"
#include "LanSignalNode.h"
#include "ClipboardFiles.h"
#include "NativeMessaging.h"
#include "core/localconfigcenter.h"
#include "infra/log/log.h"
#include <QUuid>
#include <limits>
#include <QWindow>
#include <QScopedValueRollback>
#include <QTimer>
#include <QCoreApplication>
#include <QJsonArray>
#include <QJsonDocument>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QFutureWatcher>
#include <QtConcurrentRun>
#include <QDateTime>
#include <QClipboard>
#include <QDesktopServices>
#include <QGuiApplication>
#include <QMimeData>
#include <QStandardPaths>
#include <QUrl>

namespace quickdesk {

ClientManager::ClientManager(QObject* parent)
    : QObject(parent)
    , m_sharedMemoryManager(std::make_unique<SharedMemoryManager>(this))
{
    // A control window can reclaim an existing preview during RTC recovery.
    // Keep the deferred restore on that connection only, never on the device.
    connect(this, &ClientManager::connectionStateChanged, this,
            [this](const QString& deviceId, const QString& state) {
        reconcileWallRole(deviceId);
        if (state != "connected") {
            clearWallDisplay(deviceId);
            return;
        }
        const auto it = m_connections.constFind(deviceId);
        if (it != m_connections.cend() && it->pendingControlFps)
            clearWallPreview(deviceId, it->pendingControlFps);
    });
    connect(&m_fileTransfers, &FileTransferQueue::changed,
            this, &ClientManager::fileTransferTasksChanged);
    connect(&m_fileTransfers, &FileTransferQueue::notice,
            this, &ClientManager::fileTransferNotice);
    connect(&m_fileTransfers, &FileTransferQueue::commandRequested, this,
            [this](const QJsonObject& command) {
        const QString connectionId = command.value("connectionId").toString();
        const QString deviceId = findDeviceId(connectionId);
        if (deviceId.isEmpty() || !canTransfer(deviceId) || !m_messaging || !m_messaging->isReady() ||
            getConnectionRtcState(deviceId) != RtcStatus::Connected) {
            m_fileTransfers.endSession(connectionId);
            return;
        }
        if (command.contains("jobId") && fileBrowserTarget(deviceId) != connectionId) {
            m_fileTransfers.handleMessage({{"type", "selectedFileStartResult"},
                {"connectionId", connectionId}, {"jobId", command.value("jobId")},
                {"upload", command.value("type").toString() == "startFileUpload"},
                {"transferId", QString()}});
            return;
        }
        m_messaging->sendMessage(command);
    });
    connect(this, &ClientManager::connectionStateChanged, this,
            [this](const QString& deviceId, const QString& state, const QJsonObject&) {
        const QString id = connectionIdFor(deviceId);
        m_fileTransfers.reconcileSession(id, deviceId, state == "connected",
                                         state == "disconnected" || state == "failed");
        if (state != "connected")
            disableRemoteFileBrowser(id);
        emit fileBrowserAvailabilityChanged();
    });
}

void ClientManager::setMessaging(NativeMessaging* messaging)
{
    if (m_messaging != messaging) {
        invalidateSignalRequests();
        for (const auto& id : m_wallDisplays.keys()) clearWallDisplay(id);
        m_wallDisplayHelper = false;
        m_roleHelper = false;
        m_lanClient = false;
        m_relayOnlyHelper = false;
        m_folderUpload = false;
        m_transferPriorityHelper = false;
        m_fileTransfers.setFolderUploadAvailable(false);
        if (!m_captureDevice.isEmpty()) setKeyboardCapture(m_captureDevice, nullptr, false);
        m_keyboardCaptureSupported = false;
        m_wallPreviewAvailable = false;
        emit wallPreviewAvailableChanged();
        emit keyboardCaptureChanged();
        m_fileTransfers.endAllSessions();
        m_remoteFileBrowsers.clear();
        m_localFileBrowsers.clear();
        for (auto& connection : m_connections) {
            connection.supportsFileBrowser = false;
            connection.supportsWallPreview = false;
            connection.displayStreams.clear();
            connection.pendingControlFps = 0;
        }
        emit fileBrowserAvailabilityChanged();
    }
    if (m_messaging) {
        QObject::disconnect(m_messaging, nullptr, this, nullptr);
    }

    m_messaging = messaging;

    if (m_messaging) {
        connect(m_messaging, &NativeMessaging::messageReceived,
                this, &ClientManager::onMessageReceived);
        connect(m_messaging, &NativeMessaging::errorOccurred,
                this, &ClientManager::onMessagingError);
    } else {
        QStringList deviceIds = m_connections.keys();
        for (const auto& devId : deviceIds) {
            emit connectionStateChanged(devId, "disconnected", QJsonObject());
            m_sharedMemoryManager->detach(devId);
            emit connectionRemoved(devId);
        }
        m_connections.clear();
        m_connIdToDeviceId.clear();
        m_activeDeviceId.clear();

        if (!deviceIds.isEmpty()) {
            emit connectionCountChanged();
            emit activeConnectionChanged();
            emit connectionListChanged();
        }
    }
}

QString ClientManager::connectToHost(const QString& deviceId,
                                     const QString& accessCode,
                                     const QString& signalToken,
                                     const QString& serverUrl,
                                     const QString& remoteOs)
{
    if (!m_messaging || !m_messaging->isReady()) {
        emit errorOccurred(deviceId, "NOT_READY", "Client process is not ready");
        return QString();
    }
    if (signalToken.isEmpty()) {
        // §2.6: the Chromium client requires signal_token to run
        // first-frame WS auth. Qt must have called
        // CloudDeviceManager::verifyAccessCode() before this point.
        emit errorOccurred(deviceId, "MISSING_SIGNAL_TOKEN",
                           "signalToken is required (call verifyAccessCode first)");
        return QString();
    }
    const bool lan = signalToken.startsWith("QDL1-");
    if (lan || accessCode.startsWith("QDL1-")) {
        const QUrl url(serverUrl, QUrl::StrictMode);
        if (!lan || !accessCode.startsWith("QDL1-") || !m_lanClient ||
            !LanSignalNode::isPrivateAddress(url.host()) || url.scheme() != "ws" ||
            url.port() < 1024 || !url.userInfo().isEmpty() || !url.path().isEmpty() ||
            url.hasQuery() || url.hasFragment()) {
            emit errorOccurred(deviceId, "LAN_UNAVAILABLE", "Cannot use this LAN endpoint");
            return {};
        }
    }

    // Reject duplicate connections to the same device
    if (m_connections.contains(deviceId)) {
        auto& existing = m_connections[deviceId];
        if (existing.rtcState != RtcStatus::Disconnected &&
            existing.rtcState != RtcStatus::Failed) {
            if (existing.serverUrl != serverUrl) {
                emit errorOccurred(deviceId, "DIFFERENT_SESSION", "Another connection is using this device ID");
                return {};
            }
            LOG_INFO("Device {} already connected (connectionId={}), reusing",
                     deviceId.toStdString(), existing.connectionId.toStdString());
            return deviceId;
        }
        // Previous connection is dead — clean up and reconnect
        removeConnection(deviceId);
    }

    // Never issue a relay-only request to an older helper that ignores it.
    const bool relayOnly = !lan && core::LocalConfigCenter::instance().relayOnly();
    if (relayOnly && !m_relayOnlyHelper) {
        emit errorOccurred(deviceId, "RELAY_UNSUPPORTED", {});
        return {};
    }
    QString connectionId = generateConnectionId();

    ConnectionInfo conn;
    conn.connectionId = connectionId;
    conn.deviceId = deviceId;
    conn.serverUrl = serverUrl;
    conn.rtcState = RtcStatus::Connecting;
    m_connections[deviceId] = conn;
    m_connIdToDeviceId[connectionId] = deviceId;

    QJsonObject message;
    message["type"] = "connectToHost";
    message["connectionId"] = connectionId;
    message["deviceId"] = deviceId;
    message["accessCode"] = accessCode;
    // §2.6: deliver the short-lived signal_token to the Chromium client
    // (used as the first-frame WS auth credential, NOT for SPAKE2).
    message["signalToken"] = signalToken;
    message["relayOnly"] = relayOnly;
    message["serverUrl"] = serverUrl;
    message["remoteOs"] = remoteOs.trimmed().toLower();
    
    // Pass runtime API key so client process can authenticate with signaling server
    QString apiKey = core::LocalConfigCenter::instance().apiKey();
    if (!lan && !apiKey.isEmpty()) {
        message["apiKey"] = apiKey;
    }
    
    QString videoCodec = core::LocalConfigCenter::instance().preferredVideoCodec();
    if (!videoCodec.isEmpty()) {
        message["preferredVideoCodec"] = videoCodec;
    }
    
    if (!lan && !m_iceConfig.isEmpty()) {
        message["iceConfig"] = m_iceConfig;
        QJsonArray servers = m_iceConfig.value("iceServers").toArray();
        LOG_INFO("Client: Sending ICE config with {} server(s), lifetime={}",
                 servers.size(),
                 m_iceConfig.value("lifetimeDuration").toString("unset").toStdString());
    } else {
        LOG_INFO("Client: No ICE config available, client will use defaults");
    }

    // Mark the actual connection, not the earlier asynchronous credential
    // verification. A cancelled attempt must not affect a later control.
    {
        QScopedValueRollback<QString> preparing(m_preparingDevice, deviceId);
        QScopedValueRollback<bool> preview(m_startAsPreview, false);
        QScopedValueRollback<QString> role(m_initialRole, QString());
        emit connectionPreparing(deviceId);
        if (connectionIdFor(deviceId) != connectionId) return {};
        auto& pending = m_connections[deviceId];
        pending.requestedRole = m_initialRole.isEmpty()
            ? (m_startAsPreview ? QStringLiteral("preview") : QStringLiteral("control")) : m_initialRole;
        message["sessionRole"] = pending.requestedRole;
        if (!m_roleHelper) {
            if (accessCode.startsWith("QDI1-") || pending.requestedRole != "control") {
                removeConnection(deviceId);
                emit errorOccurred(deviceId, "ROLE_UNSUPPORTED", tr("Update the desktop client to use restricted sessions."));
                return {};
            }
            pending.role = pending.requestedRole;
        }
        if (m_startAsPreview && connectionIdFor(deviceId) == connectionId) {
            message["wallPreview"] = true;
            m_connections[deviceId].wallOwned = true;
        }
    }
    if (!m_messaging || connectionIdFor(deviceId) != connectionId) return {};
    if (m_verifyToken) {
        m_signalRequests.remember(message);
    }
    LOG_INFO("Connecting to host: {} connectionId: {}", deviceId.toStdString(), connectionId.toStdString());
    m_messaging->sendMessage(message);

    emit connectionCountChanged();
    emit connectionAdded(deviceId);
    emit connectionListChanged();

    if (m_activeDeviceId.isEmpty()) {
        setActiveDeviceId(deviceId);
    }

    return deviceId;
}

void ClientManager::disconnectFromHost(const QString& deviceId)
{
    if (!m_messaging || !m_messaging->isReady()) {
        return;
    }

    QString connId = connectionIdFor(deviceId);
    if (connId.isEmpty()) return;

    QJsonObject message;
    message["type"] = "disconnectFromHost";
    message["connectionId"] = connId;
    m_messaging->sendMessage(message);

    if (m_connections.contains(deviceId)) {
        m_connections[deviceId].rtcState = RtcStatus::Disconnected;
        emit connectionStateChanged(deviceId, "disconnected", QJsonObject());
    }

    m_sharedMemoryManager->detach(deviceId);
    removeConnection(deviceId);

    emit connectionCountChanged();
    emit connectionRemoved(deviceId);
    emit connectionListChanged();

    if (m_activeDeviceId == deviceId) {
        if (m_connections.isEmpty()) {
            setActiveDeviceId(QString());
        } else {
            setActiveDeviceId(m_connections.firstKey());
        }
    }
}

void ClientManager::disconnectAll()
{
    invalidateSignalRequests();
    if (!m_messaging || !m_messaging->isReady()) {
        return;
    }

    QJsonObject message;
    message["type"] = "disconnectAll";
    m_messaging->sendMessage(message);

    QStringList deviceIds = m_connections.keys();
    for (const auto& devId : deviceIds) {
        m_connections[devId].rtcState = RtcStatus::Disconnected;
        emit connectionStateChanged(devId, "disconnected", QJsonObject());
        m_sharedMemoryManager->detach(devId);
        emit connectionRemoved(devId);
    }
    m_connections.clear();
    m_connIdToDeviceId.clear();
    m_activeDeviceId.clear();

    emit connectionCountChanged();
    emit activeConnectionChanged();
    emit connectionListChanged();
}

void ClientManager::sendHello(const QString& deviceId,
                              const QString& preferredVideoCodec)
{
    if (!m_messaging || !m_messaging->isReady()) {
        emit errorOccurred("", "NOT_READY", "Client process is not ready");
        return;
    }

    QJsonObject message;
    message["type"] = "hello";
    // §2.25 native-messaging protocol versioning (parity with
    // HostManager::sendHello — the Chromium client echoes the same
    // integer in helloResponse; a mismatch means Qt + nmh drifted and
    // must be upgraded together).
    message["protocol_version"] = 3;
    if (!deviceId.isEmpty()) {
        message["deviceId"] = deviceId;
    }
    if (!preferredVideoCodec.isEmpty()) {
        message["preferredVideoCodec"] = preferredVideoCodec;
    }
    m_messaging->sendMessage(message);
}

QVariantMap ClientManager::groupInputTarget(const QString& deviceId) const
{
    const auto it = m_connections.constFind(deviceId);
    if (it == m_connections.cend() || !m_messaging || !m_messaging->isReady()
            || it->rtcState != RtcStatus::Connected || it->connectionId.isEmpty()
            || it->inputDisplay.isEmpty()) return {};
    auto target = it->inputDisplay;
    target.insert("token", it->connectionId);
    return target;
}

void ClientManager::releaseGroupInput(const QString& deviceId, const QString& confirmedToken)
{
    if (!confirmedToken.isEmpty() && connectionIdFor(deviceId) == confirmedToken)
        releaseAllInput(deviceId);
}

void ClientManager::sendMouseMove(const QString& deviceId, int x, int y)
{
    sendMouseEvent(deviceId, "move", x, y, 0, 0, 0);
}

void ClientManager::sendMousePress(const QString& deviceId, int x, int y, int button)
{
    sendMouseEvent(deviceId, "press", x, y, button, 0, 0);
}

void ClientManager::sendMouseRelease(const QString& deviceId, int x, int y, int button)
{
    sendMouseEvent(deviceId, "release", x, y, button, 0, 0);
}

void ClientManager::sendMouseWheel(const QString& deviceId, int x, int y, int deltaX, int deltaY)
{
    sendMouseEvent(deviceId, "wheel", x, y, 0, deltaX, deltaY);
}

void ClientManager::sendKeyPress(const QString& deviceId, int nativeScanCode, int lockStates)
{
    sendKeyboardEvent(deviceId, "press", nativeScanCode, lockStates);
}

void ClientManager::sendKeyRelease(const QString& deviceId, int nativeScanCode, int lockStates)
{
    sendKeyboardEvent(deviceId, "release", nativeScanCode, lockStates);
}

void ClientManager::releaseAllInput(const QString& deviceId)
{
    sendAction(deviceId, "releaseAllInputAction");
}

void ClientManager::syncClipboard(const QString& deviceId, const QString& text)
{
    if (sessionRole(deviceId) != "control") return;
    if (!m_messaging || !m_messaging->isReady()) {
        return;
    }
    QString connId = connectionIdFor(deviceId);
    if (connId.isEmpty()) return;

    QJsonObject message;
    message["type"] = "clipboardSync";
    message["connectionId"] = connId;
    message["text"] = text;
    m_messaging->sendMessage(message);
}

void ClientManager::sendSkillCommand(const QString& deviceId,
                                     const QString& jsonData)
{
    if (sessionRole(deviceId) != "control") return;
    if (!m_messaging || !m_messaging->isReady()) {
        return;
    }
    QString connId = connectionIdFor(deviceId);
    if (connId.isEmpty()) return;

    QJsonObject message;
    message["type"] = "skillBridgeSend";
    message["connectionId"] = connId;
    message["data"] = jsonData;
    m_messaging->sendMessage(message);
}

void ClientManager::setTargetFramerate(const QString& deviceId, int framerate)
{
    if (!m_messaging || !m_messaging->isReady()) {
        LOG_WARN("Cannot set framerate: messaging not ready");
        return;
    }
    QString connId = connectionIdFor(deviceId);
    if (connId.isEmpty()) return;

    framerate = qBound(1, framerate, 60);
    LOG_INFO("Setting target framerate for {}: {} FPS", deviceId.toStdString(), framerate);

    QJsonObject message;
    message["type"] = "setFramerate";
    message["connectionId"] = connId;
    message["framerate"] = framerate;
    m_messaging->sendMessage(message);
}

bool ClientManager::wallPreviewAvailable() const
{
    return m_wallPreviewAvailable && m_messaging && m_messaging->isReady();
}

bool ClientManager::wallPreviewSupported(const QString& deviceId) const
{
    const auto it = m_connections.constFind(deviceId);
    return wallPreviewAvailable() && it != m_connections.cend()
        && it->rtcState == RtcStatus::Connected && it->supportsWallPreview;
}

namespace {
bool validSessionRole(const QString& role)
{
    return role == "preview" || role == "view" || role == "file"
        || role == "control" || role == "preview-file";
}
}

QString ClientManager::transferPriority(const QString& deviceId) const
{
    const auto it = m_connections.constFind(deviceId);
    return it == m_connections.cend() ? QStringLiteral("auto") : it->transferPriority;
}

bool ClientManager::setTransferPriority(const QString& deviceId, const QString& mode)
{
    const auto token = sessionToken(deviceId);
    if (!m_transferPriorityHelper || token.isEmpty() || !m_messaging || !m_messaging->isReady() ||
        (mode != "auto" && mode != "control" && mode != "transfer")) return false;
    if (transferPriority(deviceId) == mode) return true;
    m_messaging->sendMessage({{"type", "sessionSignal"}, {"connectionId", token},
                              {"kind", "qd-transfer-priority"}, {"data", mode}});
    if (!m_transferPriorityHelper || sessionToken(deviceId) != token) return false;
    m_connections[deviceId].transferPriority = mode;
    emit transferPriorityChanged(deviceId, mode);
    return true;
}

QString ClientManager::sessionToken(const QString& deviceId) const
{
    return getConnectionRtcState(deviceId) == RtcStatus::Connected ? connectionIdFor(deviceId) : QString();
}

QString ClientManager::sessionRole(const QString& deviceId) const
{
    auto it = m_connections.constFind(deviceId);
    return it == m_connections.cend() ? QString() : it->role;
}

bool ClientManager::sessionRoleSupported(const QString& deviceId) const
{
    auto it = m_connections.constFind(deviceId);
    return m_roleHelper && it != m_connections.cend() && it->supportsRoles;
}

bool ClientManager::canTransfer(const QString& deviceId) const
{
    const auto role = sessionRole(deviceId);
    return role == "file" || role == "control" || role == "preview-file";
}

void ClientManager::markSessionRole(const QString& deviceId, const QString& role)
{
    if (!deviceId.isEmpty() && m_preparingDevice == deviceId && validSessionRole(role))
        m_initialRole = role;
}

void ClientManager::reconcileWallRole(const QString& deviceId)
{
    auto it = m_connections.find(deviceId);
    if (it == m_connections.end() || !it->wallOwned) return;
    if (it->rtcState != RtcStatus::Connected) {
        if (it->restorePreviewRole || (it->requestedRole == "preview" && it->role == "preview")) return;
        const auto token = it->connectionId;
        // A temporary lease has ended even if this helper later reports the
        // same connection ID as connected. Do not accept the in-flight grant.
        it->requestedRole = "preview";
        it->role = "pending";
        it->restorePreviewRole = true;
        if (m_captureDevice == deviceId) setKeyboardCapture(deviceId, nullptr, false);
        if (connectionIdFor(deviceId) != token) return;
        // Best effort while the transport may still be writable. The recovery
        // path reasserts the downgrade before accepting any new grant.
        releaseAllInput(deviceId);
        if (m_roleHelper && m_messaging && m_messaging->isReady() && connectionIdFor(deviceId) == token)
            m_messaging->sendMessage({{"type", "sessionSignal"}, {"connectionId", token},
                                      {"kind", "qd-session-role"}, {"data", "preview"}});
        if (connectionIdFor(deviceId) != token) return;
        emit sessionRoleChanged(deviceId, "pending");
        emit fileBrowserAvailabilityChanged();
        return;
    }
    if (!it->restorePreviewRole) return;
    it->restorePreviewRole = false;
    requestSessionRole(deviceId, "preview");
}

bool ClientManager::requestSessionRole(const QString& deviceId, const QString& role)
{
    const auto token = sessionToken(deviceId);
    if (!validSessionRole(role) || token.isEmpty() || !m_messaging || !m_messaging->isReady())
        return false;
    if (sessionRole(deviceId) == role) return true;
    if (!m_roleHelper) {
        emit errorOccurred(deviceId, "ROLE_UNSUPPORTED", tr("Update the desktop client to use restricted sessions."));
        return false;
    }
    if (sessionRole(deviceId) == "control") {
        if (m_captureDevice == deviceId) setKeyboardCapture(deviceId, nullptr, false);
        releaseAllInput(deviceId);
    }
    if (token != sessionToken(deviceId)) return false;
    auto& connection = m_connections[deviceId];
    connection.requestedRole = role;
    connection.role = "pending";
    m_messaging->sendMessage({{"type", "sessionSignal"}, {"connectionId", token},
                              {"kind", "qd-session-role"}, {"data", role}});
    emit sessionRoleChanged(deviceId, sessionRole(deviceId));
    emit fileBrowserAvailabilityChanged();
    return true;
}

void ClientManager::markWallPreview(const QString& deviceId)
{
    if (!deviceId.isEmpty() && m_preparingDevice == deviceId) m_startAsPreview = true;
}

bool ClientManager::setWallPreview(const QString& deviceId, bool enabled, int fps,
                                   int maxBitrateBps, int maxWidth, int maxHeight)
{
    if (getConnectionRtcState(deviceId) != RtcStatus::Connected || fps < 1 || fps > 60
        || maxBitrateBps < 0 || maxWidth < 0 || maxHeight < 0
        || (maxWidth == 0) != (maxHeight == 0)) return false;
    if (!m_roleHelper) return false;
    if (!m_connections[deviceId].wallOwned) {
        if (m_captureDevice == deviceId) setKeyboardCapture(deviceId, nullptr, false);
        if (sessionRole(deviceId) == "control") releaseAllInput(deviceId);
        m_connections[deviceId].role = m_roleHelper ? "pending" : "preview";
        m_connections[deviceId].requestedRole = "preview";
        m_connections[deviceId].wallOwned = true;
        emit sessionRoleChanged(deviceId, sessionRole(deviceId));
    }
    clearWallDisplay(deviceId);
    if (!wallPreviewAvailable()) {
        // Old helpers can lower the frame rate, but cannot pause the stream.
        setTargetFramerate(deviceId, enabled ? fps : 1);
        return false;
    }
    auto even = [](int value) { return value ? (qBound(64, value, 16384) & ~1) : 0; };
    QJsonObject message{{"type", "setWallPreview"}, {"connectionId", connectionIdFor(deviceId)},
                        {"active", true}, {"enabled", enabled}, {"framerate", fps},
                        {"maxBitrateBps", qMin(maxBitrateBps, 100000000)},
                        {"maxWidth", even(maxWidth)}, {"maxHeight", even(maxHeight)}};
    m_messaging->sendMessage(message);
    return wallPreviewAvailable();
}

bool ClientManager::clearWallPreview(const QString& deviceId, int restoreFps)
{
    auto it = m_connections.find(deviceId);
    if (it == m_connections.end()) return false;
    const int fps = qBound(1, restoreFps, 60);
    if (it->wallOwned) {
        it->requestedRole = "control";
        it->role = m_roleHelper ? "pending" : "control";
    }
    it->wallOwned = false;
    it->restorePreviewRole = false;
    it->wallRequested = it->wallAcknowledged = 0;
    it->wallNeedsFrame = true;
    it->wallVideoEnabled = false;
    if (it->rtcState == RtcStatus::Connecting) {
        it->pendingControlFps = fps;
        return false;
    }
    if (it->rtcState != RtcStatus::Connected) return false;
    it->pendingControlFps = 0;
    if (!wallPreviewAvailable()) {
        setTargetFramerate(deviceId, fps);
        return false;
    }
    m_messaging->sendMessage({{"type", "setWallPreview"}, {"connectionId", connectionIdFor(deviceId)},
                              {"active", false}, {"framerate", fps}});
    return wallPreviewAvailable();
}

bool ClientManager::requestWallRefresh(const QString& deviceId)
{
    const auto it = m_connections.constFind(deviceId);
    if (!wallPreviewAvailable() || it == m_connections.cend() || !it->wallOwned ||
        it->rtcState != RtcStatus::Connected || !it->wallVideoEnabled || !it->wallRequested ||
        it->wallRequested != it->wallAcknowledged) return false;
    m_messaging->sendMessage({{"type", "sessionSignal"}, {"connectionId", it->connectionId},
                              {"kind", "qd-wall-refresh"}, {"data", QString::number(it->wallRequested)}});
    return true;
}

bool ClientManager::wallDisplayAvailable(const QString& deviceId) const
{
    const auto it = m_connections.constFind(deviceId);
    return m_wallDisplayHelper && m_messaging && m_messaging->isReady()
        && it != m_connections.cend() && it->rtcState == RtcStatus::Connected
        && !it->wallOwned && it->displayStreams.size() > 1;
}

QString ClientManager::wallDisplayAlias(const QString& deviceId) const
{
    return m_wallDisplays.value(deviceId).alias;
}

QString ClientManager::setWallDisplay(const QString& deviceId, const QString& mediaStreamId)
{
    if (!wallDisplayAvailable(deviceId)
        || !m_connections.value(deviceId).displayStreams.contains(mediaStreamId)) {
        clearWallDisplay(deviceId);
        return {};
    }
    const QString connId = connectionIdFor(deviceId);
    const auto previous = m_wallDisplays.value(deviceId);
    if (previous.connectionId == connId && previous.streamId == mediaStreamId)
        return previous.alias;

    // Separate frame key per subscription, including A -> B -> A on one
    // connection. Keep the POSIX mapping name plus ".sem" within 31 chars.
    const auto alias = QStringLiteral("wall_") + QUuid::createUuid().toString(QUuid::Id128).left(14);
    m_wallDisplays.insert(deviceId, {connId, mediaStreamId, alias});
    if (!previous.alias.isEmpty()) m_sharedMemoryManager->detach(previous.alias);
    m_messaging->sendMessage({{"type", "setWallDisplay"}, {"connectionId", connId},
                              {"mediaStreamId", mediaStreamId}, {"frameAlias", alias}});
    if (wallDisplayAlias(deviceId) != alias) return {};
    emit wallDisplayAliasChanged(deviceId, alias);
    // A layout may advertise a secondary track before WebRTC delivers it.
    // Fall back to the control display if that track never produces a frame.
    QTimer::singleShot(15000, this, [this, deviceId, alias] {
        if (wallDisplayAlias(deviceId) == alias && !m_sharedMemoryManager->isAttached(alias))
            clearWallDisplay(deviceId);
    });
    return alias;
}

void ClientManager::clearWallDisplay(const QString& deviceId)
{
    const auto previous = m_wallDisplays.take(deviceId);
    if (previous.alias.isEmpty()) return;
    m_sharedMemoryManager->detach(previous.alias);
    if (m_wallDisplayHelper && m_messaging && m_messaging->isReady()
        && connectionIdFor(deviceId) == previous.connectionId) {
        m_messaging->sendMessage({{"type", "setWallDisplay"}, {"connectionId", previous.connectionId},
                                  {"mediaStreamId", ""}, {"frameAlias", ""}});
    }
    emit wallDisplayAliasChanged(deviceId, {});
}

void ClientManager::setResolution(const QString& deviceId, int width, int height, int dpi)
{
    if (sessionRole(deviceId) != "control") return;
    if (!m_messaging || !m_messaging->isReady()) {
        LOG_WARN("Cannot set resolution: messaging not ready");
        return;
    }
    QString connId = connectionIdFor(deviceId);
    if (connId.isEmpty()) return;

    if (width <= 0 || height <= 0 || width > 8192 || height > 8192) {
        LOG_WARN("Invalid resolution: {}x{}", width, height);
        return;
    }

    LOG_INFO("Setting resolution for {}: {}x{} @ {} DPI", 
             deviceId.toStdString(), width, height, dpi);

    QJsonObject message;
    message["type"] = "setResolution";
    message["connectionId"] = connId;
    message["width"] = width;
    message["height"] = height;
    message["dpi"] = dpi;
    m_messaging->sendMessage(message);
}

void ClientManager::setFramerateBoost(const QString& deviceId, bool enabled, 
                                      int captureIntervalMs, int boostDurationMs)
{
    if (!m_messaging || !m_messaging->isReady()) {
        LOG_WARN("Cannot set framerate boost: messaging not ready");
        return;
    }
    QString connId = connectionIdFor(deviceId);
    if (connId.isEmpty()) return;

    captureIntervalMs = qBound(10, captureIntervalMs, 1000);
    boostDurationMs = qBound(100, boostDurationMs, 1000);

    LOG_INFO("Setting framerate boost for {}: enabled={}, interval={}ms, duration={}ms", 
             deviceId.toStdString(), enabled, captureIntervalMs, boostDurationMs);

    QJsonObject message;
    message["type"] = "setFramerateBoost";
    message["connectionId"] = connId;
    message["enabled"] = enabled;
    message["captureIntervalMs"] = captureIntervalMs;
    message["boostDurationMs"] = boostDurationMs;
    m_messaging->sendMessage(message);
}

void ClientManager::setBitrate(const QString& deviceId, int minBitrateBps)
{
    if (!m_messaging || !m_messaging->isReady()) {
        LOG_WARN("Cannot set bitrate: messaging not ready");
        return;
    }
    QString connId = connectionIdFor(deviceId);
    if (connId.isEmpty()) return;

    if (minBitrateBps < 0) {
        LOG_WARN("Invalid bitrate: {} (must be >= 0)", minBitrateBps);
        return;
    }

    LOG_INFO("Setting bitrate for {}: {} MiB ({} bps)", 
             deviceId.toStdString(), 
             minBitrateBps / 1024.0 / 1024.0, 
             minBitrateBps);

    QJsonObject message;
    message["type"] = "setBitrate";
    message["connectionId"] = connId;
    message["minBitrateBps"] = minBitrateBps;
    m_messaging->sendMessage(message);
}

QString ClientManager::connectionServerUrl(const QString& deviceId) const
{
    const auto it = m_connections.constFind(deviceId);
    return it == m_connections.cend() ? QString() : it->serverUrl;
}

bool ClientManager::audioEnabled(const QString& deviceId) const
{
    const auto it = m_connections.constFind(deviceId);
    return it == m_connections.cend() || it->audioEnabled;
}

void ClientManager::setAudioEnabled(const QString& deviceId, bool enabled)
{
    if (!m_messaging || !m_messaging->isReady()) {
        LOG_WARN("Cannot set audio: messaging not ready");
        return;
    }
    auto it = m_connections.find(deviceId);
    if (it == m_connections.end() || it->connectionId.isEmpty() || it->audioEnabled == enabled) return;
    const QString connId = it->connectionId;
    it->audioEnabled = enabled;

    LOG_INFO("Setting audio enabled for {}: {}", deviceId.toStdString(), enabled);

    QJsonObject message;
    message["type"] = "setAudioEnabled";
    message["connectionId"] = connId;
    message["enabled"] = enabled;
    m_messaging->sendMessage(message);
    emit audioEnabledChanged(deviceId, enabled);
}

void ClientManager::selectDisplay(const QString& deviceId, int displayIndex)
{
    if (!m_messaging || !m_messaging->isReady()) {
        LOG_WARN("Cannot select display: messaging not ready");
        return;
    }
    QString connId = connectionIdFor(deviceId);
    if (connId.isEmpty()) return;

    LOG_INFO("Selecting display {} for {}", displayIndex, deviceId.toStdString());

    QJsonObject message;
    message["type"] = "selectDisplay";
    message["connectionId"] = connId;
    message["displayId"] = QString::number(displayIndex);
    m_messaging->sendMessage(message);
}

void ClientManager::sendAction(const QString& deviceId, const QString& action)
{
    if (action != "releaseAllInputAction" && sessionRole(deviceId) != "control") return;
    if (!m_messaging || !m_messaging->isReady()) {
        LOG_WARN("Cannot send action: messaging not ready");
        return;
    }
    QString connId = connectionIdFor(deviceId);
    if (connId.isEmpty()) return;

    LOG_INFO("Sending action '{}' for {}", action.toStdString(), deviceId.toStdString());

    QJsonObject message;
    message["type"] = "sendAction";
    message["connectionId"] = connId;
    message["action"] = action;
    m_messaging->sendMessage(message);
}

bool ClientManager::supportsSendAttentionSequence(const QString& deviceId) const
{
    auto it = m_connections.find(deviceId);
    if (it == m_connections.end())
        return false;
    return it.value().supportsSendAttentionSequence;
}

bool ClientManager::supportsLockWorkstation(const QString& deviceId) const
{
    auto it = m_connections.find(deviceId);
    if (it == m_connections.end())
        return false;
    return it.value().supportsLockWorkstation;
}

void ClientManager::togglePrivacyScreen(const QString& deviceId, bool enabled)
{
    sendAction(deviceId, enabled ? "enablePrivacyScreen" : "disablePrivacyScreen");
}

bool ClientManager::supportsPrivacyScreen(const QString& deviceId) const
{
    auto it = m_connections.find(deviceId);
    if (it == m_connections.end())
        return false;
    return it.value().supportsPrivacyScreen;
}

void ClientManager::createVirtualDisplay(const QString& deviceId,
                                          int width, int height, int refreshRate)
{
    if (!m_messaging || !m_messaging->isReady()) {
        LOG_WARN("Cannot create virtual display: messaging not ready");
        return;
    }
    QString connId = connectionIdFor(deviceId);
    if (connId.isEmpty()) return;

    QJsonObject data;
    data["action"] = "create";
    data["width"] = width;
    data["height"] = height;
    data["refreshRate"] = refreshRate;

    QJsonObject msg;
    msg["type"] = "virtualDisplayCommand";
    msg["connectionId"] = connId;
    msg["data"] = QString::fromUtf8(QJsonDocument(data).toJson(QJsonDocument::Compact));
    m_messaging->sendMessage(msg);
}

void ClientManager::removeVirtualDisplay(const QString& deviceId, int index)
{
    if (!m_messaging || !m_messaging->isReady()) return;
    QString connId = connectionIdFor(deviceId);
    if (connId.isEmpty()) return;

    QJsonObject data;
    data["action"] = "remove";
    data["index"] = index;

    QJsonObject msg;
    msg["type"] = "virtualDisplayCommand";
    msg["connectionId"] = connId;
    msg["data"] = QString::fromUtf8(QJsonDocument(data).toJson(QJsonDocument::Compact));
    m_messaging->sendMessage(msg);
}

void ClientManager::removeAllVirtualDisplays(const QString& deviceId)
{
    if (!m_messaging || !m_messaging->isReady()) return;
    QString connId = connectionIdFor(deviceId);
    if (connId.isEmpty()) return;

    QJsonObject data;
    data["action"] = "removeAll";

    QJsonObject msg;
    msg["type"] = "virtualDisplayCommand";
    msg["connectionId"] = connId;
    msg["data"] = QString::fromUtf8(QJsonDocument(data).toJson(QJsonDocument::Compact));
    m_messaging->sendMessage(msg);
}

void ClientManager::queryVirtualDisplays(const QString& deviceId)
{
    if (!m_messaging || !m_messaging->isReady()) return;
    QString connId = connectionIdFor(deviceId);
    if (connId.isEmpty()) return;

    QJsonObject data;
    data["action"] = "query";

    QJsonObject msg;
    msg["type"] = "virtualDisplayCommand";
    msg["connectionId"] = connId;
    msg["data"] = QString::fromUtf8(QJsonDocument(data).toJson(QJsonDocument::Compact));
    m_messaging->sendMessage(msg);
}

bool ClientManager::supportsVirtualDisplay(const QString& deviceId) const
{
    auto it = m_connections.find(deviceId);
    if (it == m_connections.end())
        return false;
    return it.value().supportsVirtualDisplay;
}

bool ClientManager::fileTransferReady(const QString& deviceId) const
{
    return m_messaging && m_messaging->isReady() &&
           getConnectionRtcState(deviceId) == RtcStatus::Connected &&
           canTransfer(deviceId) && supportsFileTransfer(deviceId);
}

void ClientManager::startFileUpload(const QString& deviceId, const QUrl& fileUrl)
{
    if (!fileTransferReady(deviceId)) {
        emit fileTransferNotice(deviceId, tr("File transfer is not available for this connection."));
        return;
    }
    const QString connectionId = connectionIdFor(deviceId);
    m_fileTransfers.beginSession(connectionId, deviceId);
    if (!m_fileTransfers.sessionActive(connectionId)) {
        emit fileTransferNotice(deviceId, tr("Disconnect and reconnect to reset this session's file queue."));
        return;
    }
    m_fileTransfers.enqueueUpload(connectionId, fileUrl);
}

QString ClientManager::fileUploadTarget(const QString& deviceId) const
{
    if (!m_messaging || !m_messaging->isReady() || sessionToken(deviceId).isEmpty() ||
        !supportsFileTransfer(deviceId)) return {};
    const auto id = connectionIdFor(deviceId);
    return m_fileTransfers.acceptsTrackedUploads(id) ? id : QString();
}

QString ClientManager::startTrackedFileUpload(const QString& deviceId, const QUrl& fileUrl,
                                              const QString& confirmedTarget)
{
    // A reconnect after the confirmation must not redirect the upload silently.
    if (!canTransfer(deviceId) || confirmedTarget.isEmpty() || fileUploadTarget(deviceId) != confirmedTarget) return {};
    QString taskId;
    m_fileTransfers.enqueueUpload(confirmedTarget, fileUrl, &taskId);
    return taskId;
}

void ClientManager::clearCompletedFileTasks()
{
    m_fileTransfers.clearCompleted();
}

void ClientManager::cancelFileTask(const QString& taskId)
{
    m_fileTransfers.cancel(taskId);
}

void ClientManager::cancelPausedFileUpload(const QString& taskId)
{
    m_fileTransfers.cancelPausedUpload(taskId);
}

bool ClientManager::copyDownloadedFile(const QString& taskId)
{
    const QString path = m_fileTransfers.completedDownloadPath(taskId);
    if (!copyLocalFileToClipboard(path)) {
        emit fileTransferNotice(QString(), tr("The downloaded file is no longer available."));
        return false;
    }
    return true;
}

void ClientManager::cancelFileUpload(const QString& deviceId,
                                     const QString& transferId)
{
    if (!m_messaging || !m_messaging->isReady()) {
        LOG_WARN("Cannot cancel file upload: messaging not ready");
        return;
    }
    QString connId = connectionIdFor(deviceId);
    if (connId.isEmpty()) return;

    LOG_INFO("Cancelling file upload: transfer={} device={}",
             transferId.toStdString(), deviceId.toStdString());

    QJsonObject message;
    message["type"] = "cancelFileUpload";
    message["connectionId"] = connId;
    message["transferId"] = transferId;
    m_messaging->sendMessage(message);
}

QString ClientManager::fileBrowserTarget(const QString& deviceId) const
{
    const auto it = m_connections.constFind(deviceId);
    if (it == m_connections.cend() || !it->supportsFileBrowser ||
        !fileTransferReady(deviceId))
        return {};
    return it->connectionId;
}

void ClientManager::disableRemoteFileBrowser(const QString& connectionId)
{
    m_remoteFileBrowsers.remove(connectionId);
    m_localFileBrowsers.remove(connectionId);
}

void ClientManager::listRemoteFileBrowserDirectory(const QString& target, int request,
                                                   const QString& directory)
{
    const auto device = findDeviceId(target);
    const auto existing = m_remoteFileBrowsers.constFind(target);
    if (request <= 0 || target.isEmpty() || target != fileBrowserTarget(device) ||
        m_fileTransfers.hasSelectedWork(target) || (!directory.isEmpty() && (existing == m_remoteFileBrowsers.cend() ||
                                  !existing->browseable.contains(directory))) ||
        m_lastFileBrowserRequest == std::numeric_limits<int>::max()) {
        emit remoteFileBrowserDirectory(target, request, {{QStringLiteral("ok"), false}});
        return;
    }
    auto& state = m_remoteFileBrowsers[target];
    // The host replaces its entry ID table on a successful listing. Suspend
    // new path-selected transfers until the current result has arrived.
    state.files.clear();
    state.folders.clear();
    state.writeDirectory.clear();
    state.nativeRequest = ++m_lastFileBrowserRequest;
    state.viewRequest = request;
    m_messaging->sendMessage({{"type", "listFileBrowserDirectory"},
                              {"connectionId", target}, {"directoryId", directory},
                              {"requestId", state.nativeRequest}});
}

void ClientManager::handleRemoteFileBrowserDirectory(const QJsonObject& message)
{
    const QString target = message["connectionId"].toString();
    const int request = message["requestId"].toInt();
    auto it = m_remoteFileBrowsers.find(target);
    if (target.isEmpty() || target != fileBrowserTarget(findDeviceId(target)) ||
        it == m_remoteFileBrowsers.end() || request <= 0 || request != it->nativeRequest)
        return;
    const int viewRequest = it->viewRequest;
    it->nativeRequest = 0;

    if (!message["ok"].toBool() || !message["directoryId"].isString() ||
        !message["parentId"].isString() || !message["entries"].isArray() ||
        message["entries"].toArray().size() > 1024) {
        emit remoteFileBrowserDirectory(target, viewRequest, {{QStringLiteral("ok"), false}});
        return;
    }
    const QString directory = message["directoryId"].toString();
    const QString parent = message["parentId"].toString();
    const bool isRoot = directory.isEmpty();
    QVariantList entries;
    it->browseable.clear();
    if (!isRoot) it->browseable.insert(directory);
    if (!parent.isEmpty()) it->browseable.insert(parent);
    it->writeDirectory = directory;
    for (const auto& raw : message["entries"].toArray()) {
        const QJsonObject entry = raw.toObject();
        const QString id = entry["id"].toString();
        const QString name = entry["name"].toString();
        if (id.isEmpty() || name.isEmpty() || !entry["directory"].isBool())
            continue;
        const bool folder = entry["directory"].toBool();
        if (folder) it->browseable.insert(id);
        if (!folder && !isRoot) it->files.insert(id, name);
        if (folder && !isRoot) it->folders.insert(id, name);
        entries.append(entry.toVariantMap());
    }

    emit remoteFileBrowserDirectory(target, viewRequest, {
        {"ok", true}, {"directory", isRoot ? QStringLiteral("remote-roots") : directory},
        {"parentDirectory", parent}, {"canNavigateUp", !isRoot}, {"canReceive", !isRoot},
        {"displayPath", message["directoryName"].toString()},
        {"truncated", message["truncated"].toBool()}, {"entries", entries}
    });
}

void ClientManager::listLocalFileBrowserDirectory(const QString& target, int request,
                                                  const QString& directory)
{
    const auto it = m_localFileBrowsers.constFind(target);
    const QString path = directory.isEmpty() || it == m_localFileBrowsers.cend()
                            ? QString() : it->directories.value(directory);
    if (request <= 0 || target.isEmpty() || target != fileBrowserTarget(findDeviceId(target)) ||
        m_localFileBrowserBusy || (!directory.isEmpty() && path.isEmpty())) {
        emit localFileBrowserDirectory(target, request, {{QStringLiteral("ok"), false}});
        return;
    }

    // Volume and directory enumeration can be slow; keep it off the UI thread.
    // One outstanding traversal total avoids work piling up on a slow volume.
    m_localFileBrowserBusy = true;
    auto* watcher = new QFutureWatcher<LocalFileListing>(this);
    connect(watcher, &QFutureWatcher<LocalFileListing>::finished, this,
            [this, watcher, target, request] {
        m_localFileBrowserBusy = false;
        auto listing = watcher->result();
        watcher->deleteLater();
        if (target != fileBrowserTarget(findDeviceId(target))) return;
        if (listing.view.value("ok").toBool())
            m_localFileBrowsers.insert(target, listing);
        emit localFileBrowserDirectory(target, request, listing.view);
    });
    watcher->setFuture(QtConcurrent::run([path] { return listLocalFiles(path); }));
}

bool ClientManager::supportsFolderDownload(const QString& deviceId) const
{
    const auto it = m_connections.constFind(deviceId);
    return it != m_connections.cend() && it->supportsFolderDownload && it->supportsFileBrowser;
}

bool ClientManager::fileBrowserBusy(const QString& target) const
{
    return m_fileTransfers.hasSelectedWork(target);
}

bool ClientManager::fileBrowserCanStart(const QString& target) const
{
    return !target.isEmpty() && target == fileBrowserTarget(findDeviceId(target)) &&
           m_fileTransfers.canQueueSelectedBatch(target);
}

QStringList ClientManager::startFileBrowserBatch(const QString& target, bool upload,
                                                 const QVariantList& files,
                                                 const QString& destination)
{
    if (!fileBrowserCanStart(target) || destination.isEmpty() || files.isEmpty() || files.size() > 256)
        return {};
    const auto loc = m_localFileBrowsers.constFind(target);
    const auto rem = m_remoteFileBrowsers.constFind(target);
    if (loc == m_localFileBrowsers.cend() || rem == m_remoteFileBrowsers.cend() || rem->nativeRequest)
        return {};
    const QString localDestination = upload ? QString() : loc->writeDirectory;
    if (upload ? destination != rem->writeDirectory
               : (localDestination.isEmpty() || loc->view.value("directory").toString() != destination))
        return {};

    // Resolve every token against the current snapshots before dispatching
    // anything. No remote name is interpreted as a local filesystem path.
    QList<FileTransferQueue::SelectedFile> batch;
    QSet<QString> seen;
    for (const auto& value : files) {
        if (value.metaType().id() != QMetaType::QString) return {};
        const auto id = value.toString();
        if (id.isEmpty() || seen.contains(id)) return {};
        seen.insert(id);
        if (upload) {
            auto path = loc->files.value(id);
            if (path.isEmpty() && supportsFolderUpload() &&
                loc->view.value("directory").toString() != "local-roots") {
                // Reject navigation, parent and drive tokens. Only a displayed
                // child directory from the last listing can be archived.
                for (const auto& item : loc->view.value("entries").toList()) {
                    const auto row = item.toMap();
                    if (row.value("id").toString() == id && row.value("directory").toBool()) {
                        path = loc->directories.value(id);
                        break;
                    }
                }
            }
            if (path.isEmpty()) return {};
            batch.append({QFileInfo(path).fileName(), path, destination});
        } else {
            if (rem->folders.contains(id) && supportsFolderDownload(findDeviceId(target))) {
                batch.append({rem->folders.value(id) + ".zip", {}, "qd-folder:" + id});
            } else {
                const auto name = rem->files.value(id);
                if (name.isEmpty()) return {};
                batch.append({name, {}, id});
            }
        }
    }
    return m_fileTransfers.enqueueSelectedBatch(target, upload, batch, localDestination);
}

void ClientManager::startFileDownload(const QString& deviceId)
{
    if (!fileTransferReady(deviceId)) {
        emit fileTransferNotice(deviceId, tr("File transfer is not available for this connection."));
        return;
    }
    if (!m_messaging || !m_messaging->isReady()) {
        LOG_WARN("Cannot start file download: messaging not ready");
        return;
    }
    QString connId = connectionIdFor(deviceId);
    if (connId.isEmpty()) return;

    QString saveDir = QStandardPaths::writableLocation(QStandardPaths::DownloadLocation);
    LOG_INFO("Starting file download for {}, saveDir={}",
             deviceId.toStdString(), saveDir.toStdString());

    QJsonObject message;
    m_fileTransfers.beginSession(connId, deviceId);
    if (!m_fileTransfers.sessionActive(connId)) {
        emit fileTransferNotice(deviceId, tr("Disconnect and reconnect to reset this session's file queue."));
        return;
    }
    m_fileTransfers.registerDownload(connId, saveDir);
    message["type"] = "startFileDownload";
    message["connectionId"] = connId;
    message["saveDir"] = saveDir;
    m_messaging->sendMessage(message);
}

void ClientManager::cancelFileDownload(const QString& deviceId,
                                       const QString& transferId)
{
    if (!m_messaging || !m_messaging->isReady()) {
        LOG_WARN("Cannot cancel file download: messaging not ready");
        return;
    }
    QString connId = connectionIdFor(deviceId);
    if (connId.isEmpty()) return;

    LOG_INFO("Cancelling file download: transfer={} device={}",
             transferId.toStdString(), deviceId.toStdString());

    QJsonObject message;
    message["type"] = "cancelFileDownload";
    message["connectionId"] = connId;
    message["transferId"] = transferId;
    m_messaging->sendMessage(message);
}

void ClientManager::openDownloadedFile(const QString& filePath)
{
    QDesktopServices::openUrl(QUrl::fromLocalFile(filePath));
}

void ClientManager::openContainingFolder(const QString& filePath)
{
    QFileInfo fi(filePath);
    QDesktopServices::openUrl(QUrl::fromLocalFile(fi.absolutePath()));
}

bool ClientManager::deleteDownloadedFile(const QString& filePath)
{
    return QFile::remove(filePath);
}

bool ClientManager::pasteFilesFromClipboard(const QString& deviceId)
{
    const auto* clipboard = QGuiApplication::clipboard();
    const QMimeData* mimeData = clipboard ? clipboard->mimeData() : nullptr;
    if (!mimeData || !mimeData->hasUrls()) return false;
    // Snapshot the URLs: publishing notices may re-enter the UI/clipboard owner.
    const QList<QUrl> urls = mimeData->urls();
    bool handled = false;
    for (const auto& url : urls) {
        if (!url.isLocalFile()) continue;
        handled = true;
        startFileUpload(deviceId, url);
    }
    // A local-file paste rejected by validation is still handled: forwarding V
    // would paste stale remote clipboard contents instead.
    return handled;
}

bool ClientManager::supportsFileTransfer(const QString& deviceId) const
{
    auto it = m_connections.find(deviceId);
    if (it == m_connections.end())
        return false;
    return it.value().supportsFileTransfer;
}

int ClientManager::connectionCount() const
{
    return m_connections.size();
}

QString ClientManager::activeDeviceId() const
{
    return m_activeDeviceId;
}

void ClientManager::setActiveDeviceId(const QString& deviceId)
{
    if (m_activeDeviceId != deviceId) {
        m_activeDeviceId = deviceId;
        emit activeConnectionChanged();
    }
}

QList<ConnectionInfo> ClientManager::connections() const
{
    return m_connections.values();
}

ConnectionInfo ClientManager::getConnection(const QString& deviceId) const
{
    return m_connections.value(deviceId);
}

QStringList ClientManager::connectedDeviceIds() const
{
    return m_connections.keys();
}

RtcStatus::Status ClientManager::getConnectionRtcState(const QString& deviceId) const
{
    if (m_connections.contains(deviceId)) {
        return m_connections[deviceId].rtcState;
    }
    return RtcStatus::Disconnected;
}

QString ClientManager::getSignalingState(const QString& deviceId) const
{
    if (m_connections.contains(deviceId)) {
        return m_connections[deviceId].signalingState;
    }
    return "disconnected";
}

int ClientManager::getSignalingRetryCount(const QString& deviceId) const
{
    if (m_connections.contains(deviceId)) {
        return m_connections[deviceId].signalingRetryCount;
    }
    return 0;
}

int ClientManager::getSignalingNextRetryIn(const QString& deviceId) const
{
    if (m_connections.contains(deviceId)) {
        return m_connections[deviceId].signalingNextRetryIn;
    }
    return 0;
}

QString ClientManager::getSignalingError(const QString& deviceId) const
{
    if (m_connections.contains(deviceId)) {
        return m_connections[deviceId].signalingError;
    }
    return QString();
}

// --- Message handling (internal connectionId → external deviceId) ---

void ClientManager::onMessageReceived(const QJsonObject& message)
{
    m_fileTransfers.handleMessage(message);
    QString type = message["type"].toString();

    if (type != "videoFrameReady" && type != "performanceStatsUpdate" && type != "displayListChanged" && type != "routeChanged") {
        LOG_DEBUG("Client received message: {}", type.toStdString());
    }

    if (type == "capturedKeyboardEvent") {
        handleCapturedKeyboardEvent(message);
    } else if (type == "keyboardCaptureState") {
        handleKeyboardCaptureState(message);
    } else if (type == "helloResponse") {
        handleHelloResponse(message);
    } else if (type == "signalingStateChanged") {
        handleSignalingStateChanged(message);
    } else if (type == "connectToHostResponse") {
        handleConnectToHostResponse(message);
    } else if (type == "connectionStateChanged") {
        handleConnectionStateChanged(message);
    } else if (type == "connectionListChanged") {
        handleConnectionListChanged(message);
    } else if (type == "sessionSignal") {
        handleSessionSignal(message);
    } else if (type == "videoFrameReady") {
        handleVideoFrameReady(message);
    } else if (type == "wallDisplayUnavailable") {
        const auto id = findDeviceId(message["connectionId"].toString());
        if (!id.isEmpty() && wallDisplayAlias(id) == message["frameAlias"].toString())
            clearWallDisplay(id);
    } else if (type == "clipboardReceived") {
        handleClipboardReceived(message);
    } else if (type == "error") {
        handleError(message);
    } else if (type == "connectionFailed") {
        handleConnectionFailed(message);
    } else if (type == "onHostConnected") {
        handleHostConnected(message);
    } else if (type == "onHostDisconnected") {
        handleHostDisconnected(message);
    } else if (type == "onHostConnectionFailed") {
        handleHostConnectionFailed(message);
    } else if (type == "disconnectFromHostResponse") {
        handleDisconnectFromHostResponse(message);
    } else if (type == "disconnectAllResponse") {
        handleDisconnectAllResponse(message);
    } else if (type == "cursorShapeChanged") {
        handleCursorShapeChanged(message);
    } else if (type == "performanceStatsUpdate") {
        handlePerformanceStatsUpdate(message);
    } else if (type == "displayListChanged") {
        handleDisplayListChanged(message);
    } else if (type == "routeChanged") {
        handleRouteChanged(message);
    } else if (type == "hostCapabilities") {
        handleHostCapabilities(message);
    } else if (type == "fileBrowserDirectory") {
        handleRemoteFileBrowserDirectory(message);
    } else if (type == "selectedFileStartResult") {
        // FileTransferQueue processed this correlated dispatch receipt above.
    } else if (type == "fileTransferProgress") {
        handleFileTransferProgress(message);
    } else if (type == "fileTransferComplete") {
        handleFileTransferComplete(message);
    } else if (type == "fileTransferError") {
        handleFileTransferError(message);
    } else if (type == "fileDownloadStarted") {
        handleFileDownloadStarted(message);
    } else if (type == "fileDownloadProgress") {
        handleFileDownloadProgress(message);
    } else if (type == "fileDownloadComplete") {
        handleFileDownloadComplete(message);
    } else if (type == "fileDownloadError") {
        handleFileDownloadError(message);
    } else if (type == "skillBridgeResponse") {
        handleSkillBridgeResponse(message);
    } else if (type == "virtualDisplayState") {
        handleVirtualDisplayState(message);
    } else if (type == "setFramerateResponse" || type == "setResolutionResponse" || type == "setFramerateBoostResponse" || type == "setBitrateResponse") {
        bool success = message["success"].toBool();
        if (!success) {
            QString error = message["error"].toString();
            LOG_WARN("{} failed: {}", type.toStdString(), error.toStdString());
        }
    } else {
        LOG_WARN("Unknown message type from client: {}", type.toStdString());
    }
}

void ClientManager::onMessagingError(const QString& error)
{
    m_wallDisplayHelper = false;
    m_roleHelper = false;
    m_lanClient = false;
    m_relayOnlyHelper = false;
    m_transferPriorityHelper = false;
    m_folderUpload = false;
    m_fileTransfers.setFolderUploadAvailable(false);
    for (const auto& id : m_wallDisplays.keys()) clearWallDisplay(id);
    const QString capturedDevice = m_captureDevice;
    m_captureDevice.clear();
    m_captureActive = m_capturePasteHeld = m_keyboardCaptureSupported = false;
    m_wallPreviewAvailable = false;
    emit wallPreviewAvailableChanged();
    emit keyboardCaptureChanged();
    if (!capturedDevice.isEmpty()) emit keyboardCaptureStopped(capturedDevice, "ipc-error");
    m_fileTransfers.endAllSessions();
    emit errorOccurred("", "MESSAGING_ERROR", error);
}

// --- Private helpers ---

QString ClientManager::connectionIdFor(const QString& deviceId) const
{
    auto it = m_connections.find(deviceId);
    if (it != m_connections.end())
        return it->connectionId;
    return {};
}

QString ClientManager::findDeviceId(const QString& connectionId) const
{
    return m_connIdToDeviceId.value(connectionId);
}

QString ClientManager::generateConnectionId()
{
    return QString("conn_%1").arg(++m_connectionCounter);
}

void ClientManager::removeConnection(const QString& deviceId)
{
    m_signalRequests.remove(connectionIdFor(deviceId));
    clearWallDisplay(deviceId);
    if (deviceId == m_captureDevice) setKeyboardCapture(deviceId, nullptr, false);
    disableRemoteFileBrowser(connectionIdFor(deviceId));
    m_fileTransfers.endSession(connectionIdFor(deviceId));
    auto it = m_connections.find(deviceId);
    if (it != m_connections.end()) {
        m_connIdToDeviceId.remove(it->connectionId);
        m_connections.erase(it);
        emit fileBrowserAvailabilityChanged();
    }
}

// --- Message handlers ---

void ClientManager::handleHelloResponse(const QJsonObject& message)
{
    m_lanClient = message.value("lanSignal").toBool();
    m_relayOnlyHelper = message.value("relayOnly").toBool();
    m_roleHelper = message.value("sessionRoles").toBool();
    m_folderUpload = message.value("folderUpload").toBool();
    m_transferPriorityHelper = message.value("transferPriority").toBool();
    m_fileTransfers.setFolderUploadAvailable(m_folderUpload);
    m_wallDisplayHelper = message.value("wallDisplay").toBool();
    m_wallPreviewAvailable = message.value("wallPreview").toBool();
    emit wallPreviewAvailableChanged();
    m_keyboardCaptureSupported = message.value("keyboardCapture").toBool();
    emit keyboardCaptureChanged();
    QString version = message["version"].toString();
    LOG_INFO("Client hello response, version: {}", version.toStdString());
    emit helloResponseReceived(version);
}

void ClientManager::renewSignalToken(const QString& deviceId, QJsonObject request)
{
    // The old connection sends onHostDisconnected after the rejection. Give
    // the replacement its own ID before starting asynchronous verification.
    const auto id = generateConnectionId();
    auto& conn = m_connections[deviceId];
    m_connIdToDeviceId.remove(conn.connectionId);
    conn.connectionId = id;
    m_connIdToDeviceId.insert(id, deviceId);
    conn.signalingState = "reconnecting";
    conn.signalingError.clear();
    conn.signalingRetryCount = 1;
    conn.signalingNextRetryIn = 0;
    emit signalingStateChanged(deviceId, "reconnecting", 1, 0, {});
    if (connectionIdFor(deviceId) != id) {
        return;
    }
    LOG_INFO("Re-verifying access for client signaling, connectionId={}", id.toStdString());
    request["connectionId"] = id;
    const auto code = request.value("accessCode").toString();
    const auto server = request.value("serverUrl").toString();
    m_verifyToken(deviceId, code, server,
        [self = QPointer<ClientManager>(this), deviceId, id, request = std::move(request)](
            const QString& token, const QString& error) mutable {
            if (!self || self->connectionIdFor(deviceId) != id) {
                return;
            }
            if (!error.isEmpty() || token.isEmpty() || !self->m_messaging || !self->m_messaging->isReady()) {
                const auto reason = error.isEmpty() ? QStringLiteral("AUTH_INVALID") : error;
                emit self->signalingStateChanged(deviceId, "failed", 0, 0, reason);
                self->handleHostDisconnected({{"connectionId", id}});
                return;
            }
            request["signalToken"] = token;
            self->m_messaging->sendMessage(request);
        });
}

void ClientManager::handleSignalingStateChanged(const QJsonObject& message)
{
    QString connId = message["connectionId"].toString();
    QString deviceId = findDeviceId(connId);
    if (deviceId.isEmpty()) {
        LOG_WARN("Signaling state changed for unknown connection: {}", connId.toStdString());
        return;
    }

    QString state = message["state"].toString();
    int retryCount = message["retryCount"].toInt();
    int nextRetryIn = message["nextRetryIn"].toInt();
    QString error = message["error"].toString();

    auto request = m_signalRequests.onState(connId, state, error);
    if (!request.isEmpty() && m_verifyToken &&
        m_connections[deviceId].rtcState == RtcStatus::Connecting) {
        renewSignalToken(deviceId, std::move(request));
        return;
    }

    LOG_INFO("Client signaling state changed: device={}, state={}, retry={}, next={}s, error={}",
             deviceId.toStdString(), state.toStdString(), retryCount, nextRetryIn, error.toStdString());

    m_connections[deviceId].signalingState = state;
    m_connections[deviceId].signalingRetryCount = retryCount;
    m_connections[deviceId].signalingNextRetryIn = nextRetryIn;
    m_connections[deviceId].signalingError = error;
    
    emit signalingStateChanged(deviceId, state, retryCount, nextRetryIn, error);
}

void ClientManager::handleConnectToHostResponse(const QJsonObject& message)
{
    QString connId = message["connectionId"].toString();
    if (connId.isEmpty()) {
        LOG_WARN("connectToHostResponse missing connectionId");
        return;
    }

    QString deviceId = findDeviceId(connId);
    if (deviceId.isEmpty()) {
        // Unexpected response — we don't know which device this belongs to
        LOG_WARN("connectToHostResponse for unknown connectionId: {}", connId.toStdString());
        return;
    }
    // Connection already tracked from connectToHost()
}

void ClientManager::handleConnectionStateChanged(const QJsonObject& message)
{
    QString connId = message["connectionId"].toString();
    QString deviceId = findDeviceId(connId);
    if (deviceId.isEmpty()) return;

    QString stateStr = message["state"].toString();
    QJsonObject hostInfo = message["hostInfo"].toObject();

    if (stateStr == "connecting") {
        m_connections[deviceId].rtcState = RtcStatus::Connecting;
    } else if (stateStr == "connected") {
        m_connections[deviceId].rtcState = RtcStatus::Connected;
    } else if (stateStr == "disconnected") {
        m_connections[deviceId].rtcState = RtcStatus::Disconnected;
    } else if (stateStr == "failed") {
        m_connections[deviceId].rtcState = RtcStatus::Failed;
    }
    
    if (hostInfo.contains("resolution")) {
        QString resolution = hostInfo["resolution"].toString();
        QStringList parts = resolution.split('x');
        if (parts.size() == 2) {
            m_connections[deviceId].width = parts[0].toInt();
            m_connections[deviceId].height = parts[1].toInt();
        }
    }
    if (hostInfo.contains("deviceName")) {
        m_connections[deviceId].deviceName = hostInfo["deviceName"].toString();
    }

    LOG_INFO("Connection {} (device {}) RTC state changed to: {}", connId.toStdString(), deviceId.toStdString(), stateStr.toStdString());
    emit connectionStateChanged(deviceId, stateStr, hostInfo);
    emit connectionListChanged();
}

void ClientManager::handleConnectionListChanged(const QJsonObject& message)
{
    const auto oldConnections = m_connections;
    m_connections.clear();
    m_connIdToDeviceId.clear();
    
    QJsonArray connections = message["connections"].toArray();
    for (const QJsonValue& value : connections) {
        QJsonObject obj = value.toObject();
        ConnectionInfo conn;
        conn.connectionId = obj["connectionId"].toString();
        conn.deviceId = obj["deviceId"].toString();
        const auto previous = oldConnections.constFind(conn.deviceId);
        if (previous != oldConnections.cend() && previous->connectionId == conn.connectionId) {
            conn.inputDisplay = previous->inputDisplay;
            conn.audioEnabled = previous->audioEnabled;
            conn.serverUrl = previous->serverUrl;
            conn.supportsFileTransfer = previous->supportsFileTransfer;
            conn.supportsFileBrowser = previous->supportsFileBrowser;
            conn.supportsWallPreview = previous->supportsWallPreview;
            conn.wallOwned = previous->wallOwned;
            conn.restorePreviewRole = previous->restorePreviewRole;
            conn.role = previous->role;
            conn.requestedRole = previous->requestedRole;
            conn.transferPriority = previous->transferPriority;
            conn.supportsRoles = previous->supportsRoles;
            conn.supportsFolderDownload = previous->supportsFolderDownload;
            conn.wallRequested = previous->wallRequested;
            conn.wallAcknowledged = previous->wallAcknowledged;
            conn.wallNeedsFrame = previous->wallNeedsFrame;
            conn.wallVideoEnabled = previous->wallVideoEnabled;
            conn.displayStreams = previous->displayStreams;
            conn.pendingControlFps = previous->pendingControlFps;
            conn.supportsSendAttentionSequence = previous->supportsSendAttentionSequence;
            conn.supportsLockWorkstation = previous->supportsLockWorkstation;
            conn.supportsPrivacyScreen = previous->supportsPrivacyScreen;
            conn.supportsVirtualDisplay = previous->supportsVirtualDisplay;
        }
        conn.deviceName = obj["deviceName"].toString();
        conn.connectedAt = obj["connectedAt"].toString();
        
        QString stateStr = obj["state"].toString();
        if (stateStr == "connecting") {
            conn.rtcState = RtcStatus::Connecting;
        } else if (stateStr == "connected") {
            conn.rtcState = RtcStatus::Connected;
        } else if (stateStr == "disconnected") {
            conn.rtcState = RtcStatus::Disconnected;
        } else if (stateStr == "failed") {
            conn.rtcState = RtcStatus::Failed;
        } else {
            conn.rtcState = RtcStatus::Disconnected;
        }
        
        m_connections[conn.deviceId] = conn;
        m_connIdToDeviceId[conn.connectionId] = conn.deviceId;
    }

    for (const auto& id : m_wallDisplays.keys()) {
        if (!wallDisplayAvailable(id) || connectionIdFor(id) != m_wallDisplays.value(id).connectionId)
            clearWallDisplay(id);
    }
    for (const auto& id : m_connections.keys()) reconcileWallRole(id);
    for (const auto& old : oldConnections) {
        if (!m_connections.contains(old.deviceId) ||
            m_connections.value(old.deviceId).connectionId != old.connectionId) {
            m_signalRequests.remove(old.connectionId);
            disableRemoteFileBrowser(old.connectionId);
            m_fileTransfers.endSession(old.connectionId);
        }
    }
    for (const auto& current : m_connections) {
        if (current.rtcState != RtcStatus::Connected)
            disableRemoteFileBrowser(current.connectionId);
        m_fileTransfers.reconcileSession(current.connectionId, current.deviceId,
            current.rtcState == RtcStatus::Connected,
            current.rtcState == RtcStatus::Disconnected || current.rtcState == RtcStatus::Failed);
    }
    emit fileBrowserAvailabilityChanged();

    emit connectionCountChanged();
    emit connectionListChanged();
}

void ClientManager::handleSessionSignal(const QJsonObject& message)
{
    const auto connection = message["connectionId"].toString();
    const auto id = findDeviceId(connection);
    auto it = m_connections.find(id);
    if (it == m_connections.end() || it->connectionId != connection) return;
    const auto kind = message["kind"].toString();
    const auto data = message["data"].toString();
    if (kind == "folderSupport") {
        it->supportsFolderDownload = data == "1";
        emit fileBrowserAvailabilityChanged();
        return;
    }
    if (kind == "roleSupport") {
        it->supportsRoles = data == "1";
        return;
    }
    if (kind == "sessionRole") {
        if (it->restorePreviewRole) return;
        if (data != "denied" && data != "pending" && data != it->requestedRole) return;
        if (data == it->role) return;
        it->role = data;
        emit sessionRoleChanged(id, data);
        emit fileBrowserAvailabilityChanged();
        return;
    }
    const int sequence = data.toInt();
    if (!it->wallOwned || sequence <= 0) return;
    if (kind == "wallRequest" || kind == "wallPaused") {
        it->wallRequested = sequence;
        it->wallVideoEnabled = kind == "wallRequest";
        if (!it->wallVideoEnabled) it->wallNeedsFrame = true;
    } else if (kind == "wallAck" && sequence == it->wallRequested) {
        it->wallAcknowledged = sequence;
        if (it->wallVideoEnabled && it->wallNeedsFrame) {
            for (int delay : {1500, 4500, 10000}) {
                QTimer::singleShot(delay, this, [this, id, connection, sequence] {
                    auto current = m_connections.constFind(id);
                    if (current != m_connections.cend() && current->connectionId == connection &&
                        current->wallNeedsFrame && current->wallRequested == sequence)
                        requestWallRefresh(id);
                });
            }
        }
    } else return;
    emit wallPreviewAckChanged(id, it->wallRequested, it->wallAcknowledged);
}

void ClientManager::handleVideoFrameReady(const QJsonObject& message)
{
    QString connId = message["connectionId"].toString();
    QString deviceId = findDeviceId(connId);
    if (deviceId.isEmpty()) return;

    int frameIndex = message["frameIndex"].toInt();
    int width = message["width"].toInt();
    int height = message["height"].toInt();
    QString sharedMemoryName = message["sharedMemoryName"].toString();
    const auto alias = message["frameAlias"].toString();
    if (!alias.isEmpty()) {
        // Never update control dimensions, membership, cursor or input routing
        // with the secondary sink's pixels. Ignore late frames after release.
        const auto entry = m_wallDisplays.value(deviceId);
        if (entry.connectionId != connId || entry.alias != alias) return;
        if (!m_sharedMemoryManager->isAttached(alias)
            && !m_sharedMemoryManager->attach(alias, sharedMemoryName)) {
            clearWallDisplay(deviceId);
            return;
        }
        emit videoFrameReady(alias, frameIndex);
        return;
    }
    
    if (!m_sharedMemoryManager->isAttached(deviceId)) {
        if (!m_sharedMemoryManager->attach(deviceId, sharedMemoryName)) {
            LOG_WARN("Failed to attach to shared memory for device {}", 
                     deviceId.toStdString());
            return;
        }
        LOG_INFO("Attached to shared memory: {} ({}x{})", 
                 sharedMemoryName.toStdString(), width, height);
    }
    
    if (m_connections.contains(deviceId)) {
        auto& session = m_connections[deviceId];
        // A frame already in flight when a hidden tile paused cannot satisfy
        // the next visible subscription. Require delivery after its ack.
        if (session.wallVideoEnabled && session.wallRequested == session.wallAcknowledged)
            session.wallNeedsFrame = false;
        m_connections[deviceId].width = width;
        m_connections[deviceId].height = height;
    }
    
    emit videoFrameReady(deviceId, frameIndex);
}

void ClientManager::handleClipboardReceived(const QJsonObject& message)
{
    QString connId = message["connectionId"].toString();
    QString deviceId = findDeviceId(connId);
    if (deviceId.isEmpty()) return;

    QString text = message["text"].toString();
    emit clipboardReceived(deviceId, text);
}

void ClientManager::handleError(const QJsonObject& message)
{
    QString connId = message["connectionId"].toString();
    QString deviceId = findDeviceId(connId);
    QString code = message["code"].toString();
    QString errorMsg = message["message"].toString();
    
    LOG_WARN("Client error: device={} {} {}", deviceId.toStdString(), code.toStdString(), errorMsg.toStdString());
    emit errorOccurred(deviceId, code, errorMsg);
}

void ClientManager::handleConnectionFailed(const QJsonObject& message)
{
    QString connId = message["connectionId"].toString();
    QString deviceId = findDeviceId(connId);
    if (deviceId.isEmpty()) return;

    QString errorCode = message["errorCode"].toString();
    QString errorMsg = message["message"].toString();
    
    qWarning() << "Connection failed: device" << deviceId
               << "error:" << errorCode << "-" << errorMsg;
    
    if (m_connections.contains(deviceId)) {
        m_connections[deviceId].rtcState = RtcStatus::Failed;
        emit connectionStateChanged(deviceId, "failed", QJsonObject());
    }
    
    emit errorOccurred(deviceId, errorCode, errorMsg);
    
    removeConnection(deviceId);
    emit connectionCountChanged();
    emit connectionRemoved(deviceId);
    emit connectionListChanged();
    
    if (m_activeDeviceId == deviceId) {
        if (m_connections.isEmpty()) {
            setActiveDeviceId(QString());
        } else {
            setActiveDeviceId(m_connections.firstKey());
        }
    }
}

void ClientManager::handleHostConnected(const QJsonObject& message)
{
    QString connId = message["connectionId"].toString();
    QString deviceId = findDeviceId(connId);
    if (deviceId.isEmpty()) return;

    LOG_INFO("Host connected: device={}", deviceId.toStdString());
    
    if (m_connections.contains(deviceId)) {
        m_connections[deviceId].rtcState = RtcStatus::Connected;
        emit connectionStateChanged(deviceId, "connected", QJsonObject());
    }
    emit connectionListChanged();
}

void ClientManager::handleHostDisconnected(const QJsonObject& message)
{
    QString connId = message["connectionId"].toString();
    QString deviceId = findDeviceId(connId);
    if (deviceId.isEmpty()) return;

    LOG_INFO("Host disconnected: device={}", deviceId.toStdString());
    
    if (m_connections.contains(deviceId)) {
        m_connections[deviceId].rtcState = RtcStatus::Disconnected;
        emit connectionStateChanged(deviceId, "disconnected", QJsonObject());
    }
    
    m_sharedMemoryManager->detach(deviceId);
    
    removeConnection(deviceId);
    emit connectionCountChanged();
    emit connectionRemoved(deviceId);
    emit connectionListChanged();
    
    if (m_activeDeviceId == deviceId) {
        if (m_connections.isEmpty()) {
            setActiveDeviceId(QString());
        } else {
            setActiveDeviceId(m_connections.firstKey());
        }
    }
}

void ClientManager::handleHostConnectionFailed(const QJsonObject& message)
{
    QString connId = message["connectionId"].toString();
    QString deviceId = findDeviceId(connId);
    if (deviceId.isEmpty()) return;

    int errorCode = message["errorCode"].toInt();
    
    LOG_WARN("Host connection failed: device={} error code: {}", deviceId.toStdString(), errorCode);
    
    if (m_connections.contains(deviceId)) {
        m_connections[deviceId].rtcState = RtcStatus::Failed;
        emit connectionStateChanged(deviceId, "failed", QJsonObject());
    }
    
    QString errorMsg;
    switch (errorCode) {
        case 1: errorMsg = tr("Authentication failed"); break;
        case 2: errorMsg = tr("Channel error"); break;
        case 3: errorMsg = tr("Connection timeout"); break;
        case 4: errorMsg = tr("Network error"); break;
        default: errorMsg = tr("Connection failed (error code: %1)").arg(errorCode); break;
    }
    
    emit errorOccurred(deviceId, "CONNECTION_FAILED", errorMsg);
    
    removeConnection(deviceId);
    emit connectionCountChanged();
    emit connectionRemoved(deviceId);
    emit connectionListChanged();
    
    if (m_activeDeviceId == deviceId) {
        if (m_connections.isEmpty()) {
            setActiveDeviceId(QString());
        } else {
            setActiveDeviceId(m_connections.firstKey());
        }
    }
}

void ClientManager::handleDisconnectFromHostResponse(const QJsonObject& message)
{
    QString connId = message["connectionId"].toString();
    if (!connId.isEmpty()) {
        LOG_INFO("Disconnect response received for connection: {}", connId.toStdString());
    }
}

void ClientManager::handleDisconnectAllResponse(const QJsonObject& message)
{
    Q_UNUSED(message);
    LOG_INFO("Disconnect all response received");
}

void ClientManager::handleCursorShapeChanged(const QJsonObject& message)
{
    QString connId = message["connectionId"].toString();
    QString deviceId = findDeviceId(connId);
    if (deviceId.isEmpty()) return;

    int width = message["width"].toInt();
    int height = message["height"].toInt();
    int hotspotX = message["hotspotX"].toInt();
    int hotspotY = message["hotspotY"].toInt();
    QString base64Data = message["data"].toString();
    
    QByteArray data = QByteArray::fromBase64(base64Data.toLatin1());
    
    emit cursorShapeChanged(deviceId, width, height, hotspotX, hotspotY, data);
}

void ClientManager::handlePerformanceStatsUpdate(const QJsonObject& message)
{
    QString connId = message["connectionId"].toString();
    QString deviceId = findDeviceId(connId);
    if (deviceId.isEmpty()) return;

    QVariantMap stats;
    stats["captureMs"]      = message["captureMs"].toDouble();
    stats["encodeMs"]       = message["encodeMs"].toDouble();
    stats["networkDelayMs"] = message["networkDelayMs"].toDouble();
    stats["decodeMs"]       = message["decodeMs"].toDouble();
    stats["paintMs"]        = message["paintMs"].toDouble();
    stats["totalLatencyMs"] = message["totalLatencyMs"].toDouble();
    stats["inputRoundtripMs"] = message["inputRoundtripMs"].toDouble();
    stats["bandwidthKbps"]  = message["bandwidthKbps"].toDouble();
    stats["wallHeartbeatAgeMs"] = message["wallHeartbeatAgeMs"].toDouble(-1);
    stats["wallHeartbeatReceived"] = message["wallHeartbeatReceived"].toBool();
    stats["filePacingMs"] = message["filePacingMs"].toInt();
    stats["frameRate"]      = message["frameRate"].toDouble();
    stats["packetRate"]     = message["packetRate"].toDouble();
    stats["codec"]              = message["codec"].toString("Unknown");
    stats["frameQuality"]       = message["frameQuality"].toInt(-1);
    stats["encodedRectWidth"]   = message["encodedRectWidth"].toInt();
    stats["encodedRectHeight"]  = message["encodedRectHeight"].toInt();
    
    emit performanceStatsUpdated(deviceId, stats);
}

void ClientManager::handleDisplayListChanged(const QJsonObject& message)
{
    QString connId = message["connectionId"].toString();
    QString deviceId = findDeviceId(connId);
    if (deviceId.isEmpty()) return;

    QJsonArray displays = message["displays"].toArray();
    int activeDisplayIndex = message["activeDisplayIndex"].toInt(0);

    LOG_DEBUG("DisplayList changed: device={}, displays={}, active={}",
              deviceId.toStdString(), displays.size(), activeDisplayIndex);

    auto& streams = m_connections[deviceId].displayStreams;
    streams.clear();
    for (const auto& display : displays) {
        const auto stream = display.toObject().value("mediaStreamId").toString();
        if (!stream.isEmpty()) streams.insert(stream);
    }
    if (m_wallDisplays.contains(deviceId) &&
        (streams.size() < 2 || !streams.contains(m_wallDisplays.value(deviceId).streamId)))
        clearWallDisplay(deviceId);
    auto& geometry = m_connections[deviceId].inputDisplay;
    const QString previousStream = geometry.value("mediaStreamId").toString();
    geometry.clear();
    if (activeDisplayIndex >= 0 && activeDisplayIndex < displays.size()) {
        const auto d = displays[activeDisplayIndex].toObject();
        const int width = d.value("width").toInt();
        const int height = d.value("height").toInt();
        if (width > 0 && height > 0)
            geometry = {{"width", width}, {"height", height},
                        {"x", d.value("positionX").toInt()}, {"y", d.value("positionY").toInt()},
                        {"mediaStreamId", d.value("mediaStreamId").toString()},
                        {"display", activeDisplayIndex}};
    }

    if (previousStream != geometry.value("mediaStreamId").toString()) {
        m_connections[deviceId].wallNeedsFrame = true;
        // The frame mapping is per connection, not per display. A delegate
        // created while switching must not pull the previous display's pixels.
        // handleVideoFrameReady reattaches once the new stream publishes.
        m_sharedMemoryManager->detach(deviceId);
    }

    // Emit the new displayListChanged signal with full display info.
    emit displayListChanged(deviceId, displays, activeDisplayIndex);

    // Also emit the legacy videoLayoutChanged for backward compatibility.
    // Use the active display's dimensions.
    if (activeDisplayIndex >= 0 && activeDisplayIndex < displays.size()) {
        QJsonObject activeDisplay = displays[activeDisplayIndex].toObject();
        int widthDips = activeDisplay["width"].toInt();
        int heightDips = activeDisplay["height"].toInt();
        emit videoLayoutChanged(deviceId, widthDips, heightDips);
    }
}

void ClientManager::handleRouteChanged(const QJsonObject& message)
{
    QString connId = message["connectionId"].toString();
    QString deviceId = findDeviceId(connId);
    if (deviceId.isEmpty()) return;

    QVariantMap routeInfo;
    routeInfo["routeType"] = message["routeType"].toString();
    routeInfo["transportProtocol"] = message["transportProtocol"].toString();
    routeInfo["localCandidateType"] = message["localCandidateType"].toString();
    routeInfo["remoteCandidateType"] = message["remoteCandidateType"].toString();
    routeInfo["localAddress"] = message["localAddress"].toString();
    routeInfo["remoteAddress"] = message["remoteAddress"].toString();

    QVariantList localCandidates;
    for (const auto& val : message["localCandidates"].toArray()) {
        QJsonObject obj = val.toObject();
        QVariantMap c;
        c["address"] = obj["address"].toString();
        c["type"] = obj["type"].toString();
        c["protocol"] = obj["protocol"].toString();
        c["isIpv6"] = obj["isIpv6"].toBool();
        c["priority"] = obj["priority"].toInt();
        localCandidates.append(c);
    }
    routeInfo["localCandidates"] = localCandidates;

    QVariantList remoteCandidates;
    for (const auto& val : message["remoteCandidates"].toArray()) {
        QJsonObject obj = val.toObject();
        QVariantMap c;
        c["address"] = obj["address"].toString();
        c["type"] = obj["type"].toString();
        c["protocol"] = obj["protocol"].toString();
        c["isIpv6"] = obj["isIpv6"].toBool();
        c["priority"] = obj["priority"].toInt();
        remoteCandidates.append(c);
    }
    routeInfo["remoteCandidates"] = remoteCandidates;

    LOG_INFO("Route changed: device={}, type={}, local={}, remote={}",
             deviceId.toStdString(),
             routeInfo["routeType"].toString().toStdString(),
             routeInfo["localCandidateType"].toString().toStdString(),
             routeInfo["remoteCandidateType"].toString().toStdString());

    emit routeChanged(deviceId, routeInfo);
}

void ClientManager::sendMouseEvent(const QString& deviceId, const QString& eventType,
                                   int x, int y, int button,
                                   int wheelDeltaX, int wheelDeltaY)
{
    if (sessionRole(deviceId) != "control") return;
    if (!m_messaging || !m_messaging->isReady()) {
        return;
    }
    QString connId = connectionIdFor(deviceId);
    if (connId.isEmpty()) return;

    QJsonObject message;
    message["type"] = "mouseEvent";
    message["connectionId"] = connId;
    message["eventType"] = eventType;
    message["x"] = x;
    message["y"] = y;
    message["button"] = button;
    message["wheelDeltaX"] = wheelDeltaX;
    message["wheelDeltaY"] = wheelDeltaY;
    m_messaging->sendMessage(message);
}

void ClientManager::sendKeyboardEvent(const QString& deviceId, const QString& eventType,
                                      int nativeScanCode, int lockStates)
{
    if (sessionRole(deviceId) != "control") return;
    // Pending and active capture both own the physical keyboard. Captured
    // events use the sequence/ack path below, never the QML event path.
    if (deviceId == m_captureDevice) return;
    if (!m_messaging || !m_messaging->isReady()) {
        return;
    }
    QString connId = connectionIdFor(deviceId);
    if (connId.isEmpty()) return;

    QJsonObject message;
    message["type"] = "keyboardEvent";
    message["connectionId"] = connId;
    message["eventType"] = eventType;
    message["nativeScanCode"] = nativeScanCode;
    message["lockStates"] = lockStates;
    m_messaging->sendMessage(message);
}

bool ClientManager::saveFrameToFile(const QString& deviceId, 
                                     const QString& filePath)
{
    if (!m_sharedMemoryManager->isAttached(deviceId)) {
        LOG_WARN("Cannot save frame: not attached to shared memory for {}", 
                 deviceId.toStdString());
        return false;
    }
    
    QVideoFrame videoFrame = m_sharedMemoryManager->readVideoFrame(deviceId);
    if (!videoFrame.isValid()) {
        LOG_WARN("Cannot save frame: failed to read video frame for {}", 
                 deviceId.toStdString());
        return false;
    }
    
    QImage frame = videoFrame.toImage();
    if (frame.isNull()) {
        LOG_WARN("Cannot save frame: failed to convert video frame to image for {}", 
                 deviceId.toStdString());
        return false;
    }
    
    QFileInfo fileInfo(filePath);
    QDir dir = fileInfo.dir();
    if (!dir.exists()) {
        dir.mkpath(".");
    }
    
    bool success = frame.save(filePath);
    if (success) {
        LOG_INFO("Saved frame to: {} ({}x{})", 
                 filePath.toStdString(), frame.width(), frame.height());
    } else {
        LOG_WARN("Failed to save frame to: {}", filePath.toStdString());
    }
    
    return success;
}

void ClientManager::setIceConfig(const QJsonObject& iceConfig)
{
    m_iceConfig = iceConfig;
    QJsonArray servers = m_iceConfig.value("iceServers").toArray();
    LOG_INFO("Client: ICE config updated: {} server(s)", servers.size());
}

QJsonObject ClientManager::getIceConfig() const
{
    return m_iceConfig;
}

void ClientManager::handleHostCapabilities(const QJsonObject& message)
{
    QString connId = message["connectionId"].toString();
    QString deviceId = findDeviceId(connId);
    if (deviceId.isEmpty()) return;

    bool supportsSAS = message["supportsSendAttentionSequence"].toBool();
    bool supportsLock = message["supportsLockWorkstation"].toBool();
    bool supportsFile = message["supportsFileTransfer"].toBool();
    bool supportsPrivacy = message["supportsPrivacyScreen"].toBool();
    bool supportsVD = message["supportsVirtualDisplay"].toBool();

    auto it = m_connections.find(deviceId);
    if (it != m_connections.end()) {
        it->supportsSendAttentionSequence = supportsSAS;
        it->supportsLockWorkstation = supportsLock;
        it->supportsFileTransfer = supportsFile;
        it->supportsFileBrowser = supportsFile && message["supportsFileBrowser"].toBool();
        it->supportsWallPreview = message["supportsWallPreview"].toBool();
        it->supportsPrivacyScreen = supportsPrivacy;
        it->supportsVirtualDisplay = supportsVD;
    }

    LOG_INFO("Host capabilities for {}: SAS={} Lock={} FileTransfer={} PrivacyScreen={} VirtualDisplay={}",
             deviceId.toStdString(), supportsSAS, supportsLock, supportsFile, supportsPrivacy, supportsVD);

    if (!m_connections.value(deviceId).supportsFileBrowser)
        disableRemoteFileBrowser(connId);
    emit hostCapabilitiesChanged(deviceId, supportsSAS, supportsLock, supportsFile, supportsPrivacy, supportsVD);
    emit fileBrowserAvailabilityChanged();
}

void ClientManager::handleFileTransferProgress(const QJsonObject& message)
{
    QString connId = message["connectionId"].toString();
    QString deviceId = findDeviceId(connId);
    if (deviceId.isEmpty()) return;

    QString transferId = message["transferId"].toString();
    QString filename = message["filename"].toString();
    double bytesSent = message["bytesSent"].toDouble();
    double totalBytes = message["totalBytes"].toDouble();

    emit fileTransferProgress(deviceId, transferId, filename, bytesSent, totalBytes);
}

void ClientManager::handleFileTransferComplete(const QJsonObject& message)
{
    QString connId = message["connectionId"].toString();
    QString deviceId = findDeviceId(connId);
    if (deviceId.isEmpty()) return;

    QString transferId = message["transferId"].toString();
    QString filename = message["filename"].toString();

    LOG_INFO("File transfer complete: {} (transfer={})",
             filename.toStdString(), transferId.toStdString());

    emit fileTransferComplete(deviceId, transferId, filename);
}

void ClientManager::handleFileTransferError(const QJsonObject& message)
{
    QString connId = message["connectionId"].toString();
    QString deviceId = findDeviceId(connId);
    if (deviceId.isEmpty()) return;

    QString transferId = message["transferId"].toString();
    QString errorMessage = message["errorMessage"].toString();

    LOG_ERROR("File transfer error: {} (transfer={})",
              errorMessage.toStdString(), transferId.toStdString());

    emit fileTransferError(deviceId, transferId, errorMessage);
}

void ClientManager::handleFileDownloadStarted(const QJsonObject& message)
{
    QString connId = message["connectionId"].toString();
    QString deviceId = findDeviceId(connId);
    if (deviceId.isEmpty()) return;

    QString transferId = message["transferId"].toString();
    QString filename = message["filename"].toString();
    double totalBytes = message["totalBytes"].toDouble();

    LOG_INFO("File download started: {} ({} bytes, transfer={})",
             filename.toStdString(), static_cast<uint64_t>(totalBytes),
             transferId.toStdString());

    emit fileDownloadStarted(deviceId, transferId, filename, totalBytes);
}

void ClientManager::handleFileDownloadProgress(const QJsonObject& message)
{
    QString connId = message["connectionId"].toString();
    QString deviceId = findDeviceId(connId);
    if (deviceId.isEmpty()) return;

    QString transferId = message["transferId"].toString();
    QString filename = message["filename"].toString();
    double bytesReceived = message["bytesReceived"].toDouble();
    double totalBytes = message["totalBytes"].toDouble();

    emit fileDownloadProgress(deviceId, transferId, filename, bytesReceived, totalBytes);
}

void ClientManager::handleFileDownloadComplete(const QJsonObject& message)
{
    QString connId = message["connectionId"].toString();
    QString deviceId = findDeviceId(connId);
    if (deviceId.isEmpty()) return;

    QString transferId = message["transferId"].toString();
    QString filename = message["filename"].toString();
    QString savePath = message["savePath"].toString();

    LOG_INFO("File download complete: {} -> {} (transfer={})",
             filename.toStdString(), savePath.toStdString(),
             transferId.toStdString());

    emit fileDownloadComplete(deviceId, transferId, filename, savePath);
}

void ClientManager::handleFileDownloadError(const QJsonObject& message)
{
    QString connId = message["connectionId"].toString();
    QString deviceId = findDeviceId(connId);
    if (deviceId.isEmpty()) return;

    QString transferId = message["transferId"].toString();
    QString errorMessage = message["errorMessage"].toString();

    LOG_ERROR("File download error: {} (transfer={})",
              errorMessage.toStdString(), transferId.toStdString());

    emit fileDownloadError(deviceId, transferId, errorMessage);
}

void ClientManager::handleSkillBridgeResponse(const QJsonObject& message)
{
    QString connId = message["connectionId"].toString();
    QString deviceId = findDeviceId(connId);
    if (deviceId.isEmpty()) return;

    QString data = message["data"].toString();
    QJsonDocument doc = QJsonDocument::fromJson(data.toUtf8());
    QJsonObject response = doc.isObject() ? doc.object() : QJsonObject{{"raw", data}};

    emit skillBridgeResponseReceived(deviceId, response);
}

void ClientManager::handleVirtualDisplayState(const QJsonObject& message)
{
    QString connId = message["connectionId"].toString();
    QString deviceId = findDeviceId(connId);
    if (deviceId.isEmpty()) return;

    QString data = message["data"].toString();
    QJsonDocument doc = QJsonDocument::fromJson(data.toUtf8());
    QJsonObject state = doc.isObject() ? doc.object() : QJsonObject{{"raw", data}};

    LOG_INFO("Virtual display state for {}: {}", deviceId.toStdString(),
             data.toStdString());

    emit virtualDisplayStateChanged(deviceId, state);
}

void ClientManager::setKeyboardCapture(const QString& deviceId, QObject* object, bool enabled)
{
    if (enabled && sessionRole(deviceId) != "control") return;
    if (!enabled && deviceId != m_captureDevice) return;
    auto* window = qobject_cast<QWindow*>(object);
    if (enabled && (!m_keyboardCaptureSupported || !window ||
                    !window->isActive() || window->visibility() != QWindow::FullScreen ||
                    getConnectionRtcState(deviceId) != RtcStatus::Connected)) return;
    if (enabled && m_captureDevice != deviceId) {
        if (!m_captureDevice.isEmpty()) setKeyboardCapture(m_captureDevice, nullptr, false);
        m_captureDevice = deviceId;
        // Stay within the JSON integer domain used by Chromium base::Value.
        m_captureGeneration = m_captureGeneration == 2147483647 ? 1 : m_captureGeneration + 1;
        m_captureActive = false;
        m_capturePasteHeld = false;
        emit keyboardCaptureChanged();
    }
    QJsonObject message{{"type", "keyboardCapture"},
                        {"connectionId", connectionIdFor(deviceId)},
                        {"generation", m_captureGeneration}, {"enabled", enabled}};
    if (enabled) {
        message["windowHandle"] = QString::number(static_cast<qulonglong>(window->winId()));
        message["processId"] = static_cast<int>(QCoreApplication::applicationPid());
    }
    if (m_messaging && m_messaging->isReady()) m_messaging->sendMessage(message);
    if (!enabled) {
        m_captureDevice.clear();
        m_captureActive = m_capturePasteHeld = false;
        emit keyboardCaptureChanged();
    }
}

void ClientManager::handleKeyboardCaptureState(const QJsonObject& message)
{
    if (message.value("generation").toInt() != m_captureGeneration ||
        findDeviceId(message.value("connectionId").toString()) != m_captureDevice ||
        m_captureDevice.isEmpty()) return;
    m_captureActive = message.value("active").toBool();
    const QString reason = message.value("reason").toString();
    emit keyboardCaptureChanged();
    // ARMING is retried by the view's lease timer after existing keys lift.
    if (!m_captureActive && reason != "keys-held") {
        const QString device = m_captureDevice;
        setKeyboardCapture(device, nullptr, false);
        emit keyboardCaptureStopped(device, reason);
    }
}

void ClientManager::handleCapturedKeyboardEvent(const QJsonObject& message)
{
    if (!m_messaging || message.value("generation").toInt() != m_captureGeneration ||
        findDeviceId(message.value("connectionId").toString()) != m_captureDevice ||
        m_captureDevice.isEmpty()) return;
    const int scan = message.value("nativeScanCode").toInt();
    const bool down = message.value("eventType").toString() == "press";
    bool consume = false;
    // Same file-paste policy as RemoteDesktopView, using physical Ctrl state
    // from the capture owner instead of Qt's unrelated thread modifier state.
    if (scan == 0x2f) {
        if (m_capturePasteHeld) {
            consume = true;
            if (!down) m_capturePasteHeld = false;
        } else if (down && message.value("control").toBool() &&
                   pasteFilesFromClipboard(m_captureDevice)) {
            consume = m_capturePasteHeld = true;
        }
    }
    QJsonObject ack{{"type", "keyboardEvent"},
                    {"connectionId", message.value("connectionId")},
                    {"captureGeneration", m_captureGeneration},
                    {"captureSequence", message.value("sequence")},
                    {"consume", consume}};
    m_messaging->sendMessage(ack);
}

} // namespace quickdesk
