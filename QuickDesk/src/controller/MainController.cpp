// Copyright 2026 QuickDesk Authors

#include "MainController.h"
#include "../manager/ProcessManager.h"
#include "../manager/NativeMessaging.h"
#include "../manager/SkillHostManager.h"
#include "../api/WebSocketServer.h"
#include "../api/TrustHandler.h"
#include "../api/OcrEngine.h"
#include "infra/env/applicationcontext.h"
#include "infra/log/log.h"
#include "core/localconfigcenter.h"
#include <QAbstractSocket>
#include <QTimer>
#include <QClipboard>
#include <QGuiApplication>
#include <QApplication>
#include <QDateTime>
#include <QJsonArray>
#include <QJsonDocument>
#include <QNetworkInterface>
#include <QStandardPaths>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QMutexLocker>
#include <QPointer>
#include <QThreadPool>

namespace {
constexpr const char* kMcpHttpBindHost = "0.0.0.0";
constexpr const char* kMcpHttpDisplayHost = "127.0.0.1";

QString firstReachableIpv4Address() {
    const auto interfaces = QNetworkInterface::allInterfaces();
    for (const auto& networkInterface : interfaces) {
        const auto flags = networkInterface.flags();
        if (!flags.testFlag(QNetworkInterface::IsUp) ||
            !flags.testFlag(QNetworkInterface::IsRunning) ||
            flags.testFlag(QNetworkInterface::IsLoopBack)) {
            continue;
        }

        const auto entries = networkInterface.addressEntries();
        for (const auto& entry : entries) {
            const auto address = entry.ip();
            if (address.protocol() == QAbstractSocket::IPv4Protocol &&
                !address.isLoopback()) {
                return address.toString();
            }
        }
    }
    return QString();
}
}

namespace quickdesk {

MainController::MainController(QObject* parent)
    : QObject(parent)
    , m_processManager(std::make_unique<ProcessManager>(this))
    , m_serverManager(std::make_unique<ServerManager>(this))
    , m_turnServerManager(std::make_unique<TurnServerManager>(this))
    , m_hostManager(std::make_unique<HostManager>(this))
    , m_clientManager(std::make_unique<ClientManager>(this))
    , m_remoteDeviceManager(std::make_unique<RemoteDeviceManager>(this))
    , m_presetManager(std::make_unique<PresetManager>(m_serverManager.get(), this))
{
    // Create AuthManager and CloudDeviceManager
    m_authManager = std::make_unique<AuthManager>(m_serverManager.get(), this);
    // §2.11 logout needs access to HostManager for the live device_id;
    // wire it before any user flow can trigger logout().
    m_authManager->setHostManager(m_hostManager.get());
    m_cloudDeviceManager = std::make_unique<CloudDeviceManager>(
        m_serverManager.get(), m_authManager.get(), m_hostManager.get(), this);
    m_clientManager->setTokenVerifier(
        [this](const QString& id, const QString& code, const QString& server, ClientManager::TokenReply reply) {
            if (m_isShutdown || m_hostManager->lanAccess()->lanOnly() || server != getDefaultServerUrl()) {
                reply({}, QStringLiteral("SESSION_CHANGED"));
                return;
            }
            m_cloudDeviceManager->verifyAccessCode(id, code,
                [this, server, reply](const QString& token, const QString& role) {
                    if (m_isShutdown || m_hostManager->lanAccess()->lanOnly() ||
                        server != getDefaultServerUrl() || !role.isEmpty()) {
                        reply({}, QStringLiteral("SESSION_CHANGED"));
                        return;
                    }
                    reply(token, {});
                },
                [reply](int status, const QString& error, const QString&) {
                    reply({}, access::signalVerificationError(status, error));
                });
        });

    m_access = std::make_unique<AccessManager>(m_authManager.get(), m_hostManager.get(),
                                               m_serverManager.get(), this);

    // The node emits only after proving possession of the independent LAN
    // code. The UI may consume this grant once, synchronously, for this ID.
    connect(m_hostManager->lanAccess(), &LanSignalNode::verified, this,
            [this](const QString& id, const QString& code, const QString& token,
                   const QString& url, const QString&) {
        m_lanGrant = [this, id, code, token, url](const QString& target) -> QString {
            if (target != id || m_clientManager->connectedDeviceIds().contains(id)) {
                return {};
            }
            return m_clientManager->connectToHost(id, code, token, url, {});
        };
        QTimer::singleShot(0, this, [this]() { m_lanGrant = {}; });
    });
    // Invalidate the attempt before a pending OS lookup can forward a code
    // to a different endpoint. Already established sessions keep their owner.
    connect(m_cloudDeviceManager.get(), &CloudDeviceManager::invitationsInvalidated, this, [this]() {
        m_clientManager->invalidateSignalRequests();
        // Late completions must not record an old device under the next account.
        m_connectionTracks.clear();
        const auto pending = m_pendingRemoteAttempts.keys();
        m_pendingRemoteAttempts.clear();
        for (const auto& id : pending) {
            emit m_clientManager->errorOccurred(id, QStringLiteral("SESSION_CHANGED"),
                                               tr("Account or server changed. Connect again."));
        }
    });

    connect(m_clientManager.get(), &ClientManager::errorOccurred, this,
            [this](const QString& id, const QString& code, const QString&) {
        if (code == "HOST_OFFLINE" && !m_isShutdown && !m_hostManager->lanAccess()->lanOnly()) {
            m_cloudDeviceManager->reportHostOffline(id, m_connectionTracks.value(id).presenceRevision);
        }
    });

    // Control-side session recorder. It reads the same decoded frames the
    // remote view renders and uploads the result through the authenticated API.
    m_deviceRecorder = std::make_unique<DeviceRecorder>(
        m_clientManager->sharedMemoryManager(), m_authManager.get(), m_serverManager.get(), this);

    // Create SkillHostManager and wire it to HostManager (host-side skill bridge)
    m_skillHostManager = std::make_unique<SkillHostManager>(this);
    m_skillHostManager->setHostManager(m_hostManager.get());

    // Connect ProcessManager signals
    connect(m_processManager.get(), &ProcessManager::hostProcessStarted,
            this, &MainController::onHostProcessStarted);
    connect(m_processManager.get(), &ProcessManager::hostProcessStopped,
            this, &MainController::onHostProcessStopped);
    connect(m_processManager.get(), &ProcessManager::hostProcessError,
            this, &MainController::onHostProcessError);
    connect(m_processManager.get(), &ProcessManager::hostProcessRestarting,
            this, &MainController::onHostProcessRestarting);
    connect(m_processManager.get(), &ProcessManager::hostProcessStatusChanged,
            this, &MainController::hostProcessStatusChanged);
    connect(m_processManager.get(), &ProcessManager::hostLaunchModeChanged,
            this, &MainController::hostLaunchModeChanged);
    
    connect(m_processManager.get(), &ProcessManager::clientProcessStarted,
            this, &MainController::onClientProcessStarted);
    connect(m_processManager.get(), &ProcessManager::clientProcessStopped,
            this, &MainController::onClientProcessStopped);
    connect(m_processManager.get(), &ProcessManager::clientProcessError,
            this, &MainController::onClientProcessError);
    connect(m_processManager.get(), &ProcessManager::clientProcessRestarting,
            this, &MainController::onClientProcessRestarting);
    connect(m_processManager.get(), &ProcessManager::clientProcessStatusChanged,
            this, &MainController::clientProcessStatusChanged);

    // Connect HostManager signals
    connect(m_hostManager.get(), &HostManager::hostReady,
            this, &MainController::onHostReady);
    connect(m_hostManager.get(), &HostManager::deviceIdChanged,
            this, &MainController::deviceIdChanged);
    connect(m_hostManager.get(), &HostManager::accessCodeChanged,
            this, &MainController::accessCodeChanged);
    connect(m_hostManager.get(), &HostManager::connectionStatusChanged,
            this, &MainController::hostConnectionChanged);
    connect(m_hostManager.get(), &HostManager::signalingStateChanged,
            this, &MainController::signalingStateChanged);
    
    // Listen to signaling state to update host server status
    connect(m_hostManager.get(), &HostManager::signalingStateChanged,
            this, [this]() {
        QString state = m_hostManager->signalingState();
        if (state == "connected") {
            m_hostServerStatus = ServerStatus::Connected;
            // A host can recover without a new hostReady notification.
            if (!m_hostEndpoint.isEmpty() && m_hostEndpoint == getDefaultServerUrl() &&
                !m_hostManager->lanAccess()->lanOnly()) {
                if (m_nextRefreshTime.isValid() && m_nextRefreshTime <= QDateTime::currentDateTime()) {
                    onAccessCodeRefreshTimer();
                } else {
                    m_cloudDeviceManager->syncAccessCode(m_hostManager->deviceId(),
                                                        m_hostManager->accessCode());
                }
            }
        } else if (state == "connecting") {
            m_hostServerStatus = ServerStatus::Connecting;
        } else if (state == "disconnected") {
            m_hostServerStatus = ServerStatus::Disconnected;
        } else if (state == "failed") {
            m_hostServerStatus = ServerStatus::Failed;
        } else if (state == "reconnecting") {
            m_hostServerStatus = ServerStatus::Reconnecting;
        }
        emit hostServerStatusChanged();

        // §2.4 new state machine: `logged_in_intent` is a DB column that
        // only flips on explicit bind/unbind/session-clear. A host-WS
        // reconnect after a network switch does NOT require a re-bind —
        // Redis presence (hb TTL=90s + ws key) self-heals and derived
        // `online` recovers automatically. We keep m_lastSignalingConnected
        // tracked only for the server-status UI indicator above.
        m_lastSignalingConnected = (state == "connected");
    });
    
    // Listen to Client signaling state to update client server status
    connect(m_clientManager.get(), &ClientManager::signalingStateChanged,
            this, &MainController::onClientSignalingStateChanged);
    
    // Listen to Client connection removed to update primary device
    connect(m_clientManager.get(), &ClientManager::connectionRemoved,
            this, [this](const QString& deviceId) {
        if (deviceId == m_primaryDeviceId) {
            m_primaryDeviceId.clear();
            
            QStringList devIds = m_clientManager->connectedDeviceIds();
            if (!devIds.isEmpty()) {
                QString newPrimary = devIds.first();
                m_primaryDeviceId = newPrimary;
                LOG_INFO("Primary device removed, new primary: {}", newPrimary.toStdString());
                
                QString state = m_clientManager->getSignalingState(newPrimary);
                if (state == "connected") {
                    m_clientServerStatus = ServerStatus::Connected;
                } else if (state == "connecting") {
                    m_clientServerStatus = ServerStatus::Connecting;
                } else if (state == "disconnected") {
                    m_clientServerStatus = ServerStatus::Disconnected;
                } else if (state == "failed") {
                    m_clientServerStatus = ServerStatus::Failed;
                } else if (state == "reconnecting") {
                    m_clientServerStatus = ServerStatus::Reconnecting;
                }
                emit clientServerStatusChanged();
            } else {
                LOG_INFO("Primary device removed, no more connections");
                m_clientServerStatus = ServerStatus::Disconnected;
                emit clientServerStatusChanged();
            }
        }
    });
    
    // Listen to access code changes to save when in "never refresh" mode
    connect(m_hostManager.get(), &HostManager::accessCodeChanged,
            this, [this]() {
        QString currentCode = m_hostManager->accessCode();
        if (currentCode.isEmpty()) {
            return;
        }
        core::LocalConfigCenter::instance().setSavedAccessCode(currentCode);

        // §2.23: access_code upload is independent of user login state —
        // it uses Bearer device_secret. The PUT only succeeds once the
        // host has delivered device_secret via native-messaging.
        QString deviceId = m_hostManager->deviceId();
        if (!m_hostEndpoint.isEmpty() && m_hostEndpoint == getDefaultServerUrl() &&
            !deviceId.isEmpty() && !m_hostManager->deviceSecret().isEmpty()) {
            m_cloudDeviceManager->syncAccessCode(deviceId, currentCode);
        }
    });

    // §2.23: when device_secret arrives (typically together with hostReady,
    // but it can be re-emitted on host re-provision), push the current
    // access_code to the server so the cloud copy matches the host.
    connect(m_hostManager.get(), &HostManager::deviceSecretReady,
            this, [this](const QString&) {
        QString deviceId = m_hostManager->deviceId();
        QString code = m_hostManager->accessCode();
        if (!m_hostEndpoint.isEmpty() && m_hostEndpoint == getDefaultServerUrl() &&
            !deviceId.isEmpty() && !code.isEmpty()) {
            LOG_INFO("device_secret ready, syncing initial access_code");
            m_cloudDeviceManager->syncAccessCode(deviceId, code);
        }
    });
    
    // Forward PresetManager signals
    connect(m_presetManager.get(), &PresetManager::presetLoadFailed,
            this, &MainController::presetLoadFailed);
    connect(m_presetManager.get(), &PresetManager::forceUpgradeRequired,
            this, &MainController::forceUpgradeRequired);

    // Auth: on login success, start the realtime events WebSocket.
    // §2.8 snapshot: fetchMyDevices/fetchFavorites are NOT needed here —
    // the WS `snapshot` frame replaces the local cache wholesale. We
    // still fetch connection logs (they don't stream over realtime).
    // Device binding (autoBindDevice) happens after the realtime bootstrap
    // snapshot/replay has completed (syncConnected). This makes the WS
    // snapshot the authoritative baseline and avoids HTTP/WS ordering races.
    connect(m_authManager.get(), &AuthManager::loginSuccess, this, [this]() {
        if (m_hostManager->lanAccess()->lanOnly()) {
            return;
        }
        m_cloudSyncReady = false;
        m_cloudDeviceManager->startSync();
        m_cloudDeviceManager->fetchConnectionLogs();
        // syncAccessCode runs on deviceSecretReady (or hostReady), so it
        // does not need to be triggered here.
    });

    // Auth: on logout, stop sync. Logout's two-step flow (§2.11) already
    // cleared logged_in_intent and the user session server-side.
    connect(m_authManager.get(), &AuthManager::loggedOut, this, [this]() {
        m_cloudSyncReady = false;
        m_cloudDeviceManager->stopSync();
    });

    // syncConnected fires only after the WS has completed auth_ok plus
    // snapshot/replay bootstrap. Binding after this point guarantees that
    // the subsequent device.* event has a server_rev newer than the local
    // baseline, so the client converges by ordered incremental patches.
    connect(m_cloudDeviceManager.get(), &CloudDeviceManager::syncConnected, this, [this]() {
        m_cloudSyncReady = true;
        bindHostDeviceIfReady("syncConnected");
    });
    connect(m_cloudDeviceManager.get(), &CloudDeviceManager::syncDisconnected, this, [this]() {
        m_cloudSyncReady = false;
    });

    // Sync access code changes from cloud devices to recent connections
    connect(m_cloudDeviceManager.get(), &CloudDeviceManager::myDevicesChanged, this, [this]() {
        for (const auto& v : m_cloudDeviceManager->myDevices()) {
            QVariantMap device = v.toMap();
            QString deviceId = device["device_id"].toString();
            QString accessCode = device["access_code"].toString();
            if (!deviceId.isEmpty() && !accessCode.isEmpty()) {
                m_remoteDeviceManager->updateDevicePassword(deviceId, accessCode);
            }
        }
    });

    // WebSocket API Server
    m_wsApiServer = std::make_unique<WebSocketApiServer>(this, this);
    connect(m_wsApiServer.get(), &WebSocketApiServer::listeningChanged,
            this, &MainController::mcpServiceRunningChanged);
    connect(m_wsApiServer.get(), &WebSocketApiServer::authenticatedClientCountChanged,
            this, &MainController::mcpConnectedClientsChanged);
    setupWebSocketApiEvents();

    // §5 scenario #35: when the user switches signaling server URL, the
    // cached lastDeviceId belongs to a different server and must not be
    // used for logout (would return 404 at best, or worse — clear the
    // wrong device's logged_in on a colliding id).
    connect(m_serverManager.get(), &ServerManager::serverUrlChanged, this, []() {
        core::LocalConfigCenter::instance().setLastDeviceId("");
        LOG_INFO("Signaling server URL changed — cleared lastDeviceId");
    });

    // The opt-in post-session policy only rotates once the last peer
    // leaves. Existing timed and never-refresh preferences are untouched.
    connect(m_hostManager.get(), &HostManager::clientDisconnected, this, [this]() {
        if (m_accessCodeRefreshIntervalMinutes == -2 && m_hostManager->clientCount() == 0 &&
            m_hostManager->isConnected() && !m_hostManager->lanAccess()->lanOnly() && !m_isShutdown) {
            m_hostManager->refreshAccessCode();
        }
    });

    // Setup access code auto-refresh timer
    connect(&m_accessCodeRefreshTimer, &QTimer::timeout,
            this, &MainController::onAccessCodeRefreshTimer);
    
    // Listen to configuration changes
    connect(&core::LocalConfigCenter::instance(), 
            &core::LocalConfigCenter::signalAccessCodeRefreshIntervalChanged,
            this, [this](int interval) {
        LOG_INFO("Access code refresh interval changed to: {} minutes", interval);
        m_accessCodeRefreshIntervalMinutes = interval;
        updateAccessCodeRefreshTimer();
    });
}

MainController::~MainController()
{
    shutdown();
}

void MainController::initialize()
{
    LOG_INFO("MainController::initialize()");
    
    // Initialize RemoteDeviceManager
    if (!m_remoteDeviceManager->init()) {
        LOG_ERROR("Failed to initialize RemoteDeviceManager");
    } else {
        LOG_INFO("RemoteDeviceManager initialized successfully");
    }
    
    // Auto-detect executable paths
    if (!m_processManager->autoDetectPaths()) {
        LOG_WARN("Could not auto-detect all executable paths");
    }

    // Set log and config directories from ApplicationContext
    QString logDir = infra::ApplicationContext::instance().logPath();
    m_processManager->setLogDir(logDir);
    QString configDir = infra::ApplicationContext::instance().localDataPath();
    m_processManager->setConfigDir(configDir);

    if (!m_hostManager->lanAccess()->lanOnly()) {
        m_presetManager->start();
        m_authManager->restoreSession();
    }

    // Start Host process (status will be managed by ProcessManager)
    if (!m_processManager->startHostProcess()) {
        emit initializationFailed("Failed to start Host process");
    }

    // Start Client process (status will be managed by ProcessManager)
    if (!m_processManager->startClientProcess()) {
        emit initializationFailed("Failed to start Client process");
    }

    // Start WebSocket API server
    if (!m_wsApiServer->start()) {
        LOG_WARN("WebSocket API server failed to start, MCP bridge will not work");
    }

    // Restore persisted MCP transport mode
    QString savedMode = core::LocalConfigCenter::instance().mcpTransportMode();
    if (savedMode != m_mcpTransportMode) {
        m_mcpTransportMode = savedMode;
        if (savedMode == "http") {
            startMcpHttpProcess();
        }
        emit mcpTransportModeChanged();
        emit mcpServiceRunningChanged();
    }
}

void MainController::shutdown()
{
    if (m_isShutdown)
        return;
    m_isShutdown = true;

    LOG_INFO("MainController::shutdown()");

    // Stop cloud sync
    if (m_cloudDeviceManager) {
        m_cloudDeviceManager->stopSync();
    }

    // Stop MCP HTTP process if running
    stopMcpHttpProcess();

    if (m_wsApiServer) {
        m_wsApiServer->stop();
    }
    
    m_presetManager->stop();
    m_hostManager->disconnectFromServer();
    m_clientManager->disconnectAll();

    // Clear messaging references before stopping processes.
    // stopAllProcesses() → cleanupServiceConnection() destroys NativeMessaging,
    // but HostManager/ClientManager won't be notified (signals are disconnected
    // to prevent re-entrancy). Clearing here prevents dangling pointers.
    m_hostManager->setMessaging(nullptr);
    m_clientManager->setMessaging(nullptr);
    
    m_processManager->stopAllProcesses();
}

QString MainController::connectWithAccess(const QString& deviceId, const QString& method,
                                          const QString& role, const QString& password, int trustDays)
{
    if (deviceId.isEmpty() || m_pendingRemoteAttempts.contains(deviceId)) {
        return {};
    }
    if (method == "lan") {
        auto grant = std::exchange(m_lanGrant, {});
        return grant ? grant(deviceId) : QString();
    }
    if (m_hostManager->lanAccess()->lanOnly()) {
        return {};
    }
    const auto server = getDefaultServerUrl();
    const auto attempt = ++m_remoteAttemptSerial;
    m_pendingRemoteAttempts.insert(deviceId, attempt);
    m_connectionTracks[deviceId] = {QDateTime::currentMSecsSinceEpoch(),
                                    m_cloudDeviceManager->presenceRevision()};
    const auto current = [this, deviceId, attempt, server]() {
        return m_pendingRemoteAttempts.value(deviceId) == attempt && server == getDefaultServerUrl();
    };
    const auto fail = [this, deviceId, current](const QString& reason) {
        if (current()) {
            m_pendingRemoteAttempts.remove(deviceId);
            reportVerifyAccessCodeFailure(deviceId, 0, reason, {});
        }
    };
    m_access->start(deviceId, method, role, password, trustDays,
        [this, current, fail, method, attempt, deviceId, server](const QString& error,
                                      const QString& ephemeralCode, const QString& token) {
            if (!current()) {
                return;
            }
            if (error == "LEGACY_ACCOUNT" && method == "owner") {
                m_cloudDeviceManager->refreshDeviceAccessCodeNow(deviceId,
                    [this, deviceId, current, server, attempt](const QString& code) {
                        if (current()) {
                            verifyAndConnectToRemoteHost(deviceId, code, server, attempt);
                        }
                    }, [fail](int, const QString& reason, const QString&) { fail(reason); });
                return;
            }
            if (!error.isEmpty()) {
                fail(error);
                return;
            }
            m_pendingRemoteAttempts.remove(deviceId);
            const auto id = m_clientManager->connectToHost(deviceId, ephemeralCode, token, server,
                                                          m_cloudDeviceManager->getDeviceOs(deviceId));
            if (id.isEmpty()) {
                m_connectionTracks.remove(deviceId);
            }
        });
    return deviceId;
}

QString MainController::connectToRemoteHost(const QString& deviceId,
                                            const QString& accessCode,
                                            const QString& serverUrl)
{
    if (m_hostManager->lanAccess()->lanOnly() || accessCode.startsWith("QDL1-") ||
        accessCode.startsWith("QDT1-")) {
        return {};
    }
    QString url = serverUrl.isEmpty() ? getDefaultServerUrl() : serverUrl;
    LOG_INFO("Connecting to remote host: {} on {}", deviceId.toStdString(), url.toStdString());

    // §2.6: the Chromium client process needs a short-lived signal_token
    // for the WS first-frame auth. Qt verifies the access_code against
    // the signaling server via POST /v1/devices/:id/access-code:verify
    // *before* spawning the native-messaging connectToHost request.
    // This replaces the legacy /api/v1/auth/verify round-trip that the
    // Chromium client used to perform itself (now deleted).
    m_connectionTracks[deviceId] = {QDateTime::currentMSecsSinceEpoch(),
                                    m_cloudDeviceManager->presenceRevision()};
    const auto attempt = ++m_remoteAttemptSerial;
    m_pendingRemoteAttempts.insert(deviceId, attempt);
    // An invalid or revoked invitation must never fall back to saved owner credentials.
    m_access->cancel(deviceId);
    verifyAndConnectToRemoteHost(deviceId, accessCode, url, attempt);

    // Return the device_id as the tentative connection_id (same as before
    // — it was just an echo of ClientManager's generated id, and
    // ClientManager reuses deviceId when it re-keys the connection).
    return deviceId;
}

void MainController::verifyAndConnectToRemoteHost(const QString& deviceId,
                                                  const QString& accessCode,
                                                  const QString& serverUrl,
                                                  quint64 attempt)
{
    const auto isCurrent = [this, deviceId, attempt]() {
        return m_pendingRemoteAttempts.value(deviceId, 0) == attempt;
    };
    const auto reportFailure = [this, deviceId, isCurrent](int status, const QString& code,
                                                          const QString& detail) {
        if (!isCurrent()) return;
        m_pendingRemoteAttempts.remove(deviceId);
        reportVerifyAccessCodeFailure(deviceId, status, code, detail);
    };
    m_cloudDeviceManager->fetchDeviceOs(
        deviceId,
        [this, deviceId, accessCode, serverUrl, isCurrent, reportFailure](
            const QString& remoteOs) {
            if (!isCurrent()) return;
            m_cloudDeviceManager->verifyAccessCode(
                deviceId, accessCode,
                [this, deviceId, accessCode, serverUrl, remoteOs, isCurrent](
                    const QString& signalToken, const QString& role) {
                    if (!isCurrent()) return;
                    if (!role.isEmpty()) emit m_cloudDeviceManager->invitationVerified(deviceId, role);
                    if (!isCurrent()) return;
                    m_pendingRemoteAttempts.remove(deviceId);
                    LOG_INFO("verifyAccessCode OK for device={} — spawning client",
                             deviceId.toStdString());
                    QString result = m_clientManager->connectToHost(
                        deviceId, accessCode, signalToken, serverUrl, remoteOs);
                    if (result.isEmpty()) {
                        m_connectionTracks.remove(deviceId);
                    }
                },
                reportFailure);
        });
}

void MainController::reportVerifyAccessCodeFailure(const QString& deviceId,
                                                   int httpStatus,
                                                   const QString& code,
                                                   const QString& detail)
{
    LOG_WARN("Verification failed for device={} status={}", deviceId.toStdString(), httpStatus);
    const auto failure = httpStatus == 503 && code.isEmpty()
        ? QStringLiteral("SERVICE_UNAVAILABLE") : code;
    Q_EMIT m_clientManager->errorOccurred(
        deviceId, failure.isEmpty() ? QStringLiteral("VERIFY_FAILED") : failure, detail);
    m_connectionTracks.remove(deviceId);
}

void MainController::cancelPendingRemoteConnection(const QString& deviceId)
{
    m_access->cancel(deviceId);
    if (m_pendingRemoteAttempts.remove(deviceId)) {
        m_connectionTracks.remove(deviceId);
    }
}

void MainController::disconnectFromRemoteHost(const QString& deviceId)
{
    cancelPendingRemoteConnection(deviceId);
    m_clientManager->disconnectFromHost(deviceId);
}

void MainController::showRemoteWindowForDevice(const QString& deviceId)
{
    emit requestShowRemoteWindow(deviceId);
}

void MainController::refreshAccessCode()
{
    m_hostManager->refreshAccessCode();
    
    // Reset auto-refresh timer when user manually refreshes
    resetAccessCodeRefreshTimer();
}

void MainController::resetAccessCodeRefreshTimer()
{
    // Only reset if auto-refresh is enabled
    if (m_accessCodeRefreshIntervalMinutes <= 0) {
        return;
    }
    
    // Restart the timer (will reset the countdown)
    updateAccessCodeRefreshTimer();
    
    LOG_INFO("Access code refresh timer reset after manual refresh, next at {}", 
             m_nextRefreshTime.toString("MM-dd HH:mm:ss").toStdString());
}

void MainController::copyToClipboard(const QString& text)
{
    QClipboard* clipboard = QGuiApplication::clipboard();
    if (clipboard) {
        clipboard->setText(text);
        LOG_INFO("Copied text to clipboard");
    }
}

void MainController::playWallAlert()
{
    QApplication::beep();
}

void MainController::copyDeviceInfo()
{
    QString deviceId = m_hostManager->deviceId();
    QString accessCode = m_hostManager->accessCode();
    
    if (deviceId.isEmpty() && accessCode.isEmpty()) {
        LOG_WARN("No device info to copy");
        return;
    }
    
    QString info = tr("Device ID: %1\nAccess Code: %2").arg(deviceId, accessCode);
    copyToClipboard(info);
}

ServerManager* MainController::serverManager() const
{
    return m_serverManager.get();
}

HostManager* MainController::hostManager() const
{
    return m_hostManager.get();
}

ClientManager* MainController::clientManager() const
{
    return m_clientManager.get();
}

DeviceRecorder* MainController::deviceRecorder() const
{
    return m_deviceRecorder.get();
}

TurnServerManager* MainController::turnServerManager() const
{
    return m_turnServerManager.get();
}

RemoteDeviceManager* MainController::remoteDeviceManager() const
{
    return m_remoteDeviceManager.get();
}

PresetManager* MainController::presetManager() const
{
    return m_presetManager.get();
}

AuthManager* MainController::authManager() const
{
    return m_authManager.get();
}

CloudDeviceManager* MainController::cloudDeviceManager() const
{
    return m_cloudDeviceManager.get();
}

QString MainController::deviceId() const
{
    return m_hostManager->deviceId();
}

QString MainController::accessCode() const
{
    return m_hostManager->accessCode();
}

bool MainController::isHostConnected() const
{
    return m_hostManager->isConnected();
}

QString MainController::signalingState() const
{
    return m_hostManager->signalingState();
}

int MainController::signalingRetryCount() const
{
    return m_hostManager->signalingRetryCount();
}

int MainController::signalingNextRetryIn() const
{
    return m_hostManager->signalingNextRetryIn();
}

QString MainController::signalingError() const
{
    return m_hostManager->signalingError();
}

QString MainController::signalingStatusText() const
{
    QString state = m_hostManager->signalingState();
    int retryCount = m_hostManager->signalingRetryCount();
    int nextRetry = m_hostManager->signalingNextRetryIn();
    QString error = m_hostManager->signalingError();
    
    if (state == "connected") {
        return tr("Connected");
    } else if (state == "connecting") {
        return tr("Connecting...");
    } else if (state == "disconnected") {
        return tr("Disconnected");
    } else if (state == "failed") {
        QString msg = tr("Connection failed");
        if (!error.isEmpty()) {
            msg += QString(": %1").arg(error);
        }
        return msg;
    } else if (state == "reconnecting") {
        QString msg = tr("Reconnecting (attempt %1)").arg(retryCount);
        if (nextRetry > 0) {
            msg += tr(", retry in %1s").arg(nextRetry);
        }
        return msg;
    }
    return state;
}

ProcessStatus::Status MainController::hostProcessStatus() const
{
    return m_processManager->hostProcessStatus();
}

ServerStatus::Status MainController::hostServerStatus() const
{
    return m_hostServerStatus;
}

ProcessStatus::Status MainController::clientProcessStatus() const
{
    return m_processManager->clientProcessStatus();
}

ServerStatus::Status MainController::clientServerStatus() const
{
    return m_clientServerStatus;
}

HostLaunchMode::Mode MainController::hostLaunchMode() const
{
    return m_processManager->hostLaunchMode();
}

QString MainController::nextAccessCodeRefreshTime() const
{
    if (m_accessCodeRefreshIntervalMinutes <= 0) {
        return tr("Never");
    }
    
    if (!m_nextRefreshTime.isValid()) {
        return tr("Never");
    }
    
    // Format: "01-29 09:11"
    return m_nextRefreshTime.toString("MM-dd HH:mm");
}

void MainController::onHostProcessStarted()
{
    LOG_INFO("Host process started");

    // Reset retry count on successful start
    m_processManager->resetHostRetryCount();

    // Set up Native Messaging
    m_hostManager->setMessaging(m_processManager->hostMessaging());

    // Set ICE config (may be STUN-only if server fetch hasn't completed yet)
    QJsonObject iceConfig = m_turnServerManager->getEffectiveIceConfig();
    m_hostManager->setIceConfig(iceConfig);

    // Start quickdesk-skill-host if enabled
    if (core::LocalConfigCenter::instance().skillHostEnabled()) {
        QString skillHostPath = getSkillHostBinaryPath();
        if (QFile::exists(skillHostPath)) {
            QStringList skillsDirs;
            skillsDirs << getBuiltinSkillsDir();
            skillsDirs << extraSkillsDirs();
            m_skillHostManager->startSkillHost(skillHostPath, skillsDirs);
        } else {
            LOG_WARN("quickdesk-skill-host not found at {}, skill features disabled",
                     skillHostPath.toStdString());
        }
    } else {
        LOG_INFO("AI Agent disabled in settings, skipping agent start");
    }
    
    // Send hello to verify communication and connect to signaling server
    QTimer::singleShot(500, this, [this]() {
        m_hostManager->sendHello();
        
        // Auto-connect to signaling server
        QTimer::singleShot(500, this, [this]() {
            // Update server status to Connecting
            m_hostServerStatus = ServerStatus::Connecting;
            emit hostServerStatusChanged();
            
            QString savedAccessCode;
            int interval = core::LocalConfigCenter::instance().accessCodeRefreshInterval();
            if (interval == -1) {
                // "Never refresh" mode: always use saved access code
                savedAccessCode = core::LocalConfigCenter::instance().savedAccessCode();
            } else if (interval > 0) {
                // Timed refresh mode: use saved access code if next refresh time hasn't expired
                QString nextRefreshTimeStr = core::LocalConfigCenter::instance().accessCodeNextRefreshTime();
                QDateTime nextRefreshTime = QDateTime::fromString(nextRefreshTimeStr, Qt::ISODate);
                if (nextRefreshTime.isValid() && nextRefreshTime > QDateTime::currentDateTime()) {
                    savedAccessCode = core::LocalConfigCenter::instance().savedAccessCode();
                    if (!savedAccessCode.isEmpty()) {
                        int remainingSecs = QDateTime::currentDateTime().secsTo(nextRefreshTime);
                        LOG_INFO("Resuming saved access code, remaining {}s until next refresh", remainingSecs);
                    }
                } else {
                    LOG_INFO("Saved refresh time expired or not set, will generate new access code");
                }
            }

            QString serverUrl = getDefaultServerUrl();
            LOG_INFO("Auto-connecting to signaling server: {}", serverUrl.toStdString());
            m_hostEndpoint = m_hostManager->lanAccess()->lanOnly() ? QString() : serverUrl;
            m_access->attachHost(m_hostEndpoint);
            m_hostManager->connectToServer(serverUrl, savedAccessCode);
        });
    });
}

void MainController::onHostProcessStopped(int exitCode)
{
    LOG_INFO("Host process stopped with exit code: {}", exitCode);

    if (m_skillHostManager) {
        m_skillHostManager->stopSkillHost();
    }

    // Update server status
    m_hostServerStatus = ServerStatus::Disconnected;
    emit hostServerStatusChanged();
    
    if (m_hostManager) {
        m_hostManager->setMessaging(nullptr);
    }
    // Clear UI state (will be restored after restart)
    m_deviceId.clear();
    m_accessCode.clear();
    emit deviceIdChanged();
    emit accessCodeChanged();
}

void MainController::onHostProcessError(const QString& error)
{
    LOG_WARN("Host process error: {}", error.toStdString());
    emit initializationFailed(QString("Host error: %1").arg(error));
}

void MainController::onHostProcessRestarting(int retryCount, int maxRetries)
{
    LOG_INFO("Host process restarting, attempt {} of {}", retryCount, maxRetries);
}

void MainController::onClientProcessStarted()
{
    LOG_INFO("Client process started");
    
    // Reset retry count on successful start
    m_processManager->resetClientRetryCount();
    
    // Set up Native Messaging
    m_clientManager->setMessaging(m_processManager->clientMessaging());
    
    // Set ICE config on client
    QJsonObject iceConfig = m_turnServerManager->getEffectiveIceConfig();
    m_clientManager->setIceConfig(iceConfig);
    
    // Send hello to verify communication and pass local device_id + preferred video codec
    // Wait for Host's device_id to be ready before sending
    QTimer::singleShot(500, this, [this]() {
        QString videoCodec = core::LocalConfigCenter::instance().preferredVideoCodec();
        QString localDeviceId = m_hostManager->deviceId();
        if (localDeviceId.isEmpty()) {
            LOG_WARN("Client hello: Host device_id not ready yet, waiting for deviceIdChanged signal");
            QMetaObject::Connection* conn = new QMetaObject::Connection();
            *conn = connect(m_hostManager.get(), &HostManager::deviceIdChanged, this, [this, conn, videoCodec]() {
                QString deviceId = m_hostManager->deviceId();
                if (!deviceId.isEmpty()) {
                    LOG_INFO("Client hello: Received device_id from Host: {}", deviceId.toStdString());
                    m_clientManager->sendHello(deviceId, videoCodec);
                    disconnect(*conn);
                    delete conn;
                }
            });
        } else {
            LOG_INFO("Client hello: Using device_id: {}, videoCodec: {}", 
                     localDeviceId.toStdString(), videoCodec.toStdString());
            m_clientManager->sendHello(localDeviceId, videoCodec);
        }
    });
}

void MainController::onClientProcessStopped(int exitCode)
{
    LOG_INFO("Client process stopped with exit code: {}", exitCode);
    
    // Update server status
    m_clientServerStatus = ServerStatus::Disconnected;
    emit clientServerStatusChanged();
    
    if (m_clientManager) {
        m_clientManager->setMessaging(nullptr);
    }
}

void MainController::onClientProcessError(const QString& error)
{
    LOG_WARN("Client process error: {}", error.toStdString());
    emit initializationFailed(QString("Client error: %1").arg(error));
}

void MainController::onClientProcessRestarting(int retryCount, int maxRetries)
{
    LOG_INFO("Client process restarting, attempt {} of {}", retryCount, maxRetries);
}

void MainController::onClientSignalingStateChanged(const QString& deviceId,
                                                    const QString& state,
                                                    int retryCount,
                                                    int nextRetryIn,
                                                    const QString& error)
{
    Q_UNUSED(retryCount);
    Q_UNUSED(nextRetryIn);

    LOG_INFO("Client signaling state changed: device={}, state={}",
             deviceId.toStdString(), state.toStdString());

    if (state == "failed" && (error == "HOST_OFFLINE" || error == "PRESENCE_UNAVAILABLE" ||
                              error == "SERVICE_UNAVAILABLE" || error == "AUTH_INVALID" ||
                              error == "SESSION_CHANGED" || error == "INVALID_CODE" ||
                              error == "ACCESS_CODE_DISABLED" || error == "RATE_LIMITED" ||
                              error == "TOO_MANY_ATTEMPTS" || error == "FORBIDDEN" ||
                              error == "TURN_UNAVAILABLE" || error == "TURN_FAILED" ||
                              error == "NETWORK_ERROR")) {
        emit m_clientManager->errorOccurred(deviceId, error, {});
    }
    if (state == "connected" || state == "failed" || state == "disconnected") {
        auto it = m_connectionTracks.find(deviceId);
        if (it != m_connectionTracks.end()) {
            int durationSec = 0;
            if (state == "disconnected" && it->startTimeMs > 0) {
                durationSec = static_cast<int>((QDateTime::currentMSecsSinceEpoch() - it->startTimeMs) / 1000);
            }
            QString status = (state == "connected") ? "success" : "failed";
            if (state == "disconnected") status = "success";
            m_cloudDeviceManager->recordConnection(deviceId, durationSec, status, error);

            if (state == "failed" || state == "disconnected") {
                m_connectionTracks.erase(it);
            }
        }
    }

    if (m_primaryDeviceId.isEmpty() && !deviceId.isEmpty()) {
        m_primaryDeviceId = deviceId;
        LOG_INFO("Set primary device for client signaling status: {}", deviceId.toStdString());
    }

    if (deviceId == m_primaryDeviceId) {
        if (state == "connected") {
            m_clientServerStatus = ServerStatus::Connected;
        } else if (state == "connecting") {
            m_clientServerStatus = ServerStatus::Connecting;
        } else if (state == "disconnected") {
            m_clientServerStatus = ServerStatus::Disconnected;
        } else if (state == "failed") {
            m_clientServerStatus = ServerStatus::Failed;
        } else if (state == "reconnecting") {
            m_clientServerStatus = ServerStatus::Reconnecting;
        }
        emit clientServerStatusChanged();
    }
}

void MainController::onHostReady(const QString& deviceId, const QString& accessCode)
{
    LOG_INFO("Host ready - Device ID: {}", deviceId.toStdString());
    m_deviceId = deviceId;
    m_accessCode = accessCode;

    if (m_hostManager->lanAccess()->lanOnly()) {
        m_accessCodeRefreshTimer.stop();
        emit deviceIdChanged();
        emit accessCodeChanged();
        return;
    }
    // §2.11 / scenario §5 #19: persist the last known device_id so that
    // a future "logout before host ready" can still call
    // DELETE /v1/me/devices/:id/session with a valid id.
    if (!deviceId.isEmpty()) {
        core::LocalConfigCenter::instance().setLastDeviceId(deviceId);
    }

    // Load access code refresh interval from config
    m_accessCodeRefreshIntervalMinutes = core::LocalConfigCenter::instance().accessCodeRefreshInterval();
    LOG_INFO("Access code refresh interval: {} minutes", m_accessCodeRefreshIntervalMinutes);
    
    if (m_accessCodeRefreshIntervalMinutes == -1) {
        core::LocalConfigCenter::instance().setSavedAccessCode(accessCode);
    } else if (m_accessCodeRefreshIntervalMinutes > 0) {
        // Check if we have a saved next refresh time to resume from
        QString nextRefreshTimeStr = core::LocalConfigCenter::instance().accessCodeNextRefreshTime();
        QDateTime savedNextRefresh = QDateTime::fromString(nextRefreshTimeStr, Qt::ISODate);
        
        if (savedNextRefresh.isValid() && savedNextRefresh > QDateTime::currentDateTime()) {
            int remainingSeconds = QDateTime::currentDateTime().secsTo(savedNextRefresh);
            LOG_INFO("Resuming access code refresh timer with {} seconds remaining", remainingSeconds);
            updateAccessCodeRefreshTimer(remainingSeconds);
        } else {
            LOG_INFO("Starting access code auto-refresh timer: {} minutes", m_accessCodeRefreshIntervalMinutes);
            updateAccessCodeRefreshTimer();
        }
    }

    QTimer::singleShot(0, this, [this, deviceId, accessCode]() {
        emit deviceIdChanged();
        emit accessCodeChanged();

        bindHostDeviceIfReady("hostReady");
        // §2.23: access_code upload uses Bearer device_secret and is
        // independent of user login state. HostManager::deviceSecretReady
        // handler in our constructor already triggers the initial
        // syncAccessCode when the secret arrives. If the secret was
        // delivered earlier (unlikely — it ships with hostReady), do
        // the upload here so a late onHostReady still kicks the sync.
        if (!m_hostEndpoint.isEmpty() && m_hostEndpoint == getDefaultServerUrl() &&
            !deviceId.isEmpty() && !accessCode.isEmpty() &&
            !m_hostManager->deviceSecret().isEmpty()) {
            m_cloudDeviceManager->syncAccessCode(deviceId, accessCode);
        }
    });
}

void MainController::bindHostDeviceIfReady(const char* reason)
{
    if (m_hostEndpoint.isEmpty() || m_hostEndpoint != getDefaultServerUrl() || !m_authManager->isLoggedIn()) {
        return;
    }
    if (!m_cloudSyncReady) {
        LOG_INFO("Cloud sync not bootstrapped yet; defer host device bind ({})", reason);
        return;
    }
    QString deviceId = m_hostManager->deviceId();
    if (deviceId.isEmpty()) {
        LOG_INFO("Host deviceId not ready yet; defer host device bind ({})", reason);
        return;
    }
    LOG_INFO("Binding host device after ordered sync bootstrap (reason={}, device={})",
             reason, deviceId.toStdString());
    m_cloudDeviceManager->autoBindDevice(deviceId);
}

QString MainController::getDefaultServerUrl() const
{
    return m_serverManager->serverUrl();
}

void MainController::onAccessCodeRefreshTimer()
{
    LOG_INFO("Access code auto-refresh timer triggered");
    
    // Check if host is still connected
    if (!m_hostManager->isConnected()) {
        LOG_WARN("Host not connected, skipping auto-refresh");
        return;
    }
    
    // Call refresh access code
    m_hostManager->refreshAccessCode();
    
    // Restart timer with full interval (important when resuming from remaining time)
    updateAccessCodeRefreshTimer();
}

void MainController::updateAccessCodeRefreshTimer(int remainingSeconds)
{
    // Stop existing timer
    m_accessCodeRefreshTimer.stop();
    m_nextRefreshTime = QDateTime();
    emit nextAccessCodeRefreshTimeChanged();
    
    // -1 means never refresh
    if (m_accessCodeRefreshIntervalMinutes <= 0) {
        LOG_INFO("Access code auto-refresh disabled (interval: {})", m_accessCodeRefreshIntervalMinutes);
        core::LocalConfigCenter::instance().setAccessCodeNextRefreshTime("");
        return;
    }
    
    int timerMs;
    if (remainingSeconds > 0) {
        // Resume with remaining time
        timerMs = remainingSeconds * 1000;
        m_nextRefreshTime = QDateTime::currentDateTime().addSecs(remainingSeconds);
    } else {
        // Start with full interval
        timerMs = m_accessCodeRefreshIntervalMinutes * 60 * 1000;
        m_nextRefreshTime = QDateTime::currentDateTime().addSecs(m_accessCodeRefreshIntervalMinutes * 60);
    }
    
    m_accessCodeRefreshTimer.start(timerMs);
    emit nextAccessCodeRefreshTimeChanged();
    
    // Persist next refresh time so it survives restarts
    core::LocalConfigCenter::instance().setAccessCodeNextRefreshTime(
        m_nextRefreshTime.toString(Qt::ISODate));
    
    LOG_INFO("Access code auto-refresh timer started: {} ms, next at {}", 
             timerMs, m_nextRefreshTime.toString("MM-dd HH:mm:ss").toStdString());
}

void MainController::setupWebSocketApiEvents() {
    // Host events → WebSocket broadcast
    connect(m_hostManager.get(), &HostManager::hostReady,
            this, [this](const QString& deviceId, const QString& accessCode) {
        m_wsApiServer->broadcastEvent("hostReady", {
            {"deviceId", deviceId}, {"accessCode", accessCode}
        });
    });
    connect(m_hostManager.get(), &HostManager::accessCodeChanged,
            this, [this]() {
        m_wsApiServer->broadcastEvent("accessCodeChanged", {
            {"accessCode", m_hostManager->accessCode()}
        });
    });
    connect(m_hostManager.get(), &HostManager::clientConnected,
            this, [this](const QString& connectionId, const QJsonObject& info) {
        QJsonObject data = info;
        data["connectionId"] = connectionId;
        m_wsApiServer->broadcastEvent("hostClientConnected", data);
    });
    connect(m_hostManager.get(), &HostManager::clientDisconnected,
            this, [this](const QString& connectionId, const QString& reason) {
        m_wsApiServer->broadcastEvent("hostClientDisconnected", {
            {"connectionId", connectionId}, {"reason", reason}
        });
    });
    connect(m_hostManager.get(), &HostManager::signalingStateChanged,
            this, [this]() {
        m_wsApiServer->broadcastEvent("hostSignalingStateChanged", {
            {"state", m_hostManager->signalingState()},
            {"retryCount", m_hostManager->signalingRetryCount()},
            {"nextRetryIn", m_hostManager->signalingNextRetryIn()},
            {"error", m_hostManager->signalingError()}
        });
    });

    // Client events → WebSocket broadcast
    connect(m_clientManager.get(), &ClientManager::connectionAdded,
            this, [this](const QString& deviceId) {
        m_wsApiServer->broadcastEvent("connectionAdded", {
            {"deviceId", deviceId}
        });
    });
    connect(m_clientManager.get(), &ClientManager::connectionRemoved,
            this, [this](const QString& deviceId) {
        m_wsApiServer->broadcastEvent("connectionRemoved", {
            {"deviceId", deviceId}
        });
    });
    connect(m_clientManager.get(), &ClientManager::connectionStateChanged,
            this, [this](const QString& deviceId, const QString& state,
                         const QJsonObject& hostInfo) {
        QJsonObject data;
        data["deviceId"] = deviceId;
        data["state"] = state;
        data["hostInfo"] = hostInfo;
        m_wsApiServer->broadcastEvent("connectionStateChanged", data);
    });
    connect(m_clientManager.get(), &ClientManager::clipboardReceived,
            this, [this](const QString& deviceId, const QString& text) {
        m_wsApiServer->broadcastEvent("clipboardChanged", {
            {"deviceId", deviceId}, {"text", text}
        });
    });
    connect(m_clientManager.get(), &ClientManager::videoLayoutChanged,
            this, [this](const QString& deviceId, int w, int h) {
        m_wsApiServer->broadcastEvent("videoLayoutChanged", {
            {"deviceId", deviceId},
            {"width", w}, {"height", h}
        });
    });

    // screenChanged: throttle videoFrameReady → hash-based event.
    // Strategy: rate-limit check + QImage read on UI thread (fast),
    // then MD5 hash computation offloaded to Qt global thread pool.
    connect(m_clientManager.get(), &ClientManager::videoFrameReady,
            this, [this](const QString& deviceId, int /*frameIndex*/) {
        const qint64 now = QDateTime::currentMSecsSinceEpoch();
        {
            QMutexLocker locker(&m_screenChangeMutex);
            if (now - m_screenChangeState[deviceId].lastBroadcastMs < 200)
                return;
        }

        auto* shm = m_clientManager->sharedMemoryManager();
        if (!shm || !shm->isAttached(deviceId)) return;
        QImage img = shm->readVideoFrame(deviceId).toImage();
        if (img.isNull()) return;

        QPointer<MainController> self(this);
        QThreadPool::globalInstance()->start([self, deviceId, img = std::move(img), now]() {
            if (!self) return;

            const QString hash = OcrEngine::computeFrameHash(img);

            QMetaObject::invokeMethod(self, [self, deviceId, hash, now]() {
                if (!self) return;
                QMutexLocker locker(&self->m_screenChangeMutex);
                auto& state = self->m_screenChangeState[deviceId];

                if (hash == state.lastBroadcastHash) return;
                if (now - state.lastBroadcastMs < 200) return;

                state.lastBroadcastHash = hash;
                state.lastBroadcastMs   = now;

                self->m_wsApiServer->broadcastEvent("screenChanged", {
                    {"deviceId", deviceId},
                    {"frameHash",    hash},
                    {"timestamp",    now}
                });
            }, Qt::QueuedConnection);
        });
    }, Qt::QueuedConnection);

    connect(m_clientManager.get(), &ClientManager::connectionRemoved,
            this, [this](const QString& deviceId) {
        QMutexLocker locker(&m_screenChangeMutex);
        m_screenChangeState.remove(deviceId);
    });

    // Process events → WebSocket broadcast
    connect(m_processManager.get(), &ProcessManager::hostProcessStatusChanged,
            this, [this]() {
        if (m_processManager == nullptr) {
            return;
        }
        QString status;
        switch (m_processManager->hostProcessStatus()) {
        case ProcessStatus::NotStarted: status = "notStarted"; break;
        case ProcessStatus::Starting:   status = "starting"; break;
        case ProcessStatus::Running:    status = "running"; break;
        case ProcessStatus::Failed:     status = "failed"; break;
        case ProcessStatus::Restarting: status = "restarting"; break;
        }
        m_wsApiServer->broadcastEvent("hostProcessStatusChanged", {
            {"status", status}
        });
    });
    connect(m_processManager.get(), &ProcessManager::clientProcessStatusChanged,
            this, [this]() {
        if (m_processManager == nullptr) {
            return;
        }
        QString status;
        switch (m_processManager->clientProcessStatus()) {
        case ProcessStatus::NotStarted: status = "notStarted"; break;
        case ProcessStatus::Starting:   status = "starting"; break;
        case ProcessStatus::Running:    status = "running"; break;
        case ProcessStatus::Failed:     status = "failed"; break;
        case ProcessStatus::Restarting: status = "restarting"; break;
        }
        m_wsApiServer->broadcastEvent("clientProcessStatusChanged", {
            {"status", status}
        });
    });

    // Trust layer signals → MainController signals → QML
    auto* trust = m_wsApiServer->handler()->trustHandler();
    connect(trust, &TrustHandler::confirmationRequested,
            this, &MainController::trustConfirmationRequested);
    connect(trust, &TrustHandler::emergencyStopActivated,
            this, &MainController::trustEmergencyStopActivated);
    connect(trust, &TrustHandler::emergencyStopDeactivated,
            this, &MainController::trustEmergencyStopDeactivated);
}

// MCP Service
bool MainController::mcpServiceRunning() const {
    // WS API server must be running for either mode
    if (!m_wsApiServer || !m_wsApiServer->isListening())
        return false;
    // HTTP mode additionally requires the HTTP process
    if (m_mcpTransportMode == "http") {
        return m_mcpHttpProcess &&
               m_mcpHttpProcess->state() == QProcess::Running;
    }
    return true;
}

int MainController::mcpConnectedClients() const {
    return m_wsApiServer ? m_wsApiServer->authenticatedClientCount() : 0;
}

int MainController::mcpPort() const {
    if (m_mcpTransportMode == "http") {
        return m_mcpHttpPort;
    }
    return m_wsApiServer ? m_wsApiServer->port() : 0;
}

QString MainController::mcpTransportMode() const {
    return m_mcpTransportMode;
}

void MainController::setMcpTransportMode(const QString& mode) {
    if (m_mcpTransportMode == mode) return;
    if (m_mcpTransportMode == "http") {
        stopMcpHttpProcess();
    }
    m_mcpTransportMode = mode;
    core::LocalConfigCenter::instance().setMcpTransportMode(mode);
    if (mode == "http") {
        startMcpHttpProcess();
    }
    emit mcpTransportModeChanged();
    emit mcpServiceRunningChanged();
}

int MainController::mcpHttpPort() const {
    return m_mcpHttpPort;
}

void MainController::setMcpHttpPort(int port) {
    if (m_mcpHttpPort == port) return;
    m_mcpHttpPort = port;
    emit mcpHttpPortChanged();
}

QString MainController::mcpHttpUrl() const {
    if (m_mcpTransportMode == "http" && mcpServiceRunning()) {
        return QStringLiteral("http://%1:%2/mcp")
            .arg(QString::fromLatin1(kMcpHttpDisplayHost))
            .arg(m_mcpHttpPort);
    }
    return QString();
}

QString MainController::mcpHttpLanUrl() const {
    if (m_mcpTransportMode != "http" || !mcpServiceRunning()) {
        return QString();
    }

    const auto address = firstReachableIpv4Address();
    if (address.isEmpty()) {
        return QString();
    }

    return QStringLiteral("http://%1:%2/mcp").arg(address).arg(m_mcpHttpPort);
}

void MainController::startMcpService() {
    // WS API server is started at init and stays running.
    // This method only needs to start the HTTP process in HTTP mode.
    if (m_mcpTransportMode == "http") {
        startMcpHttpProcess();
    }
    emit mcpServiceRunningChanged();
}

void MainController::stopMcpService() {
    // Only stop the HTTP process. WS API server stays running.
    if (m_mcpTransportMode == "http") {
        stopMcpHttpProcess();
    }
    emit mcpServiceRunningChanged();
}

void MainController::startMcpHttpProcess() {
    if (m_mcpHttpProcess &&
        m_mcpHttpProcess->state() == QProcess::Running) {
        return;  // Already running
    }

    auto mcpPath = getMcpBinaryPath();
    if (!QFileInfo::exists(mcpPath)) {
        LOG_ERROR("quickdesk-mcp binary not found: {}",
                  mcpPath.toStdString());
        return;
    }

    if (!m_mcpHttpProcess) {
        m_mcpHttpProcess = new QProcess(this);
        connect(m_mcpHttpProcess, &QProcess::started,
                this, [this]() {
            LOG_INFO("quickdesk-mcp HTTP process started");
            emit mcpServiceRunningChanged();
        });
        connect(m_mcpHttpProcess,
                QOverload<int, QProcess::ExitStatus>::of(&QProcess::finished),
                this, [this](int exitCode, QProcess::ExitStatus status) {
            LOG_INFO("quickdesk-mcp HTTP process exited: code={}, status={}",
                     exitCode, static_cast<int>(status));
            emit mcpServiceRunningChanged();
            sender()->deleteLater();
        });
        connect(m_mcpHttpProcess, &QProcess::errorOccurred,
                this, [this](QProcess::ProcessError error) {
            LOG_ERROR("quickdesk-mcp HTTP process error: {}",
                      static_cast<int>(error));
            emit mcpServiceRunningChanged();
        });
    }

    auto wsPort = m_wsApiServer ? m_wsApiServer->port() : 9600;
    QStringList args;
    args << "--transport" << "http"
         << "--host" << QString::fromLatin1(kMcpHttpBindHost)
         << "--port" << QString::number(m_mcpHttpPort)
         << "--ws-url" << QStringLiteral("ws://127.0.0.1:%1").arg(wsPort);

    LOG_INFO("Starting quickdesk-mcp HTTP: {} {}",
             mcpPath.toStdString(),
             args.join(" ").toStdString());

    m_mcpHttpProcess->start(mcpPath, args);
}

void MainController::stopMcpHttpProcess() {
    if (!m_mcpHttpProcess) return;
    if (m_mcpHttpProcess->state() == QProcess::NotRunning) return;

    LOG_INFO("Stopping quickdesk-mcp HTTP process");
    m_mcpHttpProcess->closeWriteChannel();

    auto proc = m_mcpHttpProcess;
    m_mcpHttpProcess = nullptr;
    QTimer::singleShot(1000, proc, [proc]() {
        if (!proc) return;
        if (proc->state() == QProcess::NotRunning) return;
        LOG_WARN("quickdesk-mcp did not exit gracefully, terminating...");
        proc->terminate();

        if (!proc) return;
        QTimer::singleShot(1000, proc, [proc]() {
            if (!proc) return;
            if (proc->state() == QProcess::NotRunning) return;
            LOG_WARN("quickdesk-mcp did not terminate, killing...");
            proc->kill();
        });
    });
}

QString MainController::getMcpBinaryPath() const {
    auto appDir = QCoreApplication::applicationDirPath();
#ifdef Q_OS_WIN
    auto mcpPath = appDir + "/quickdesk-mcp.exe";
#elif defined(Q_OS_MAC)
    auto mcpPath = appDir + "/../../../quickdesk-mcp";
    QFileInfo fileInfo(mcpPath);
    if (!fileInfo.exists() || !fileInfo.isExecutable()) {
        LOG_INFO("using Contents/Frameworks/quickdesk-mcp");   
        // appDir = Contents/MacOS, mcp binary is in Contents/Frameworks
        mcpPath = appDir + "/../Frameworks/quickdesk-mcp";
    } else {
        LOG_INFO("using out of bundle quickdesk-mcp");
    }
#else
    auto mcpPath = appDir + "/quickdesk-mcp";
#endif
    return QDir::toNativeSeparators(QDir::cleanPath(mcpPath));
}

QString MainController::getSkillHostBinaryPath() const {
    auto appDir = QCoreApplication::applicationDirPath();
#ifdef Q_OS_WIN
    auto skillHostPath = appDir + "/quickdesk-skill-host.exe";
#elif defined(Q_OS_MAC)
    auto skillHostPath = appDir + "/../../../quickdesk-skill-host";
    QFileInfo fileInfo(skillHostPath);
    if (!fileInfo.exists() || !fileInfo.isExecutable()) {
        LOG_INFO("using Contents/Frameworks/quickdesk-skill-host");
        skillHostPath = appDir + "/../Frameworks/quickdesk-skill-host";
    } else {
        LOG_INFO("using out of bundle quickdesk-skill-host");
    }
#else
    auto skillHostPath = appDir + "/quickdesk-skill-host";
#endif
    return QDir::toNativeSeparators(QDir::cleanPath(skillHostPath));
}

QString MainController::getBuiltinSkillsDir() const {
    auto appDir = QCoreApplication::applicationDirPath();
#if defined(Q_OS_MAC)
    // Dev tree first (output/<arch>/<mode>/skills, next to the dev-built
    // quickdesk-skill-host binary). Falls back to the packaged location
    // under Contents/Resources/skills for the .app bundle.
    QString devSkills = appDir + "/../../../skills";
    if (QFileInfo(devSkills).isDir()) {
        return QDir::cleanPath(devSkills);
    }
    return QDir::cleanPath(appDir + "/../Resources/skills");
#else
    // Windows / Linux: skills directory sits right next to the executable
    // (see publish_qd_win.bat).
    return QDir::toNativeSeparators(QDir::cleanPath(appDir + "/skills"));
#endif
}

QJsonObject MainController::buildMcpServerConfig(const QString& transport) const {
    QJsonObject serverConfig;
    if (transport == "http") {
        // HTTP/SSE mode: URL-based config
        serverConfig["url"] =
            QStringLiteral("http://%1:%2/mcp")
                .arg(QString::fromLatin1(kMcpHttpDisplayHost))
                .arg(m_mcpHttpPort);
    } else {
        // stdio mode: command-based config
        auto mcpPath = getMcpBinaryPath();
#ifdef Q_OS_WIN
        serverConfig["command"] = QStringLiteral("cmd");
        serverConfig["args"] = QJsonArray({QStringLiteral("/c"), mcpPath});
#else
        serverConfig["command"] = mcpPath;
        serverConfig["args"] = QJsonArray();
#endif
    }
    return serverConfig;
}

QString MainController::generateMcpConfig(const QString& clientType) const {
    auto serverConfig = buildMcpServerConfig(m_mcpTransportMode);

    // Set transport type field per client convention
    if (m_mcpTransportMode == "http") {
        if (clientType == "vscode") {
            serverConfig["type"] = QStringLiteral("http");
        } else {
            // Cursor, Claude Desktop, Windsurf: use "sse"
            serverConfig["type"] = QStringLiteral("sse");
        }
    }

    QJsonObject servers;
    servers["quickdesk"] = serverConfig;

    QJsonObject root;
    if (clientType == "vscode") {
        root["servers"] = servers;        // VS Code uses "servers"
    } else {
        root["mcpServers"] = servers;     // Cursor, Claude, Windsurf use "mcpServers"
    }

    return QString::fromUtf8(
        QJsonDocument(root).toJson(QJsonDocument::Indented));
}

void MainController::copyMcpConfig(const QString& clientType) {
    auto config = generateMcpConfig(clientType);
    auto* clipboard = QGuiApplication::clipboard();
    if (clipboard) {
        clipboard->setText(config);
    }
}

QString MainController::getMcpConfigPath(const QString& clientType) const {
    if (clientType == "claude") {
#ifdef Q_OS_WIN
        return QDir::toNativeSeparators(
            qEnvironmentVariable("APPDATA") + "/Claude/claude_desktop_config.json");
#elif defined(Q_OS_MAC)
        return QDir::homePath() +
               "/Library/Application Support/Claude/claude_desktop_config.json";
#endif
    } else if (clientType == "cursor") {
#ifdef Q_OS_WIN
        return QDir::toNativeSeparators(
            QDir::homePath() + "/.cursor/mcp.json");
#elif defined(Q_OS_MAC)
        return QDir::homePath() + "/.cursor/mcp.json";
#endif
    } else if (clientType == "windsurf") {
#ifdef Q_OS_WIN
        return QDir::toNativeSeparators(
            QDir::homePath() + "/.codeium/windsurf/mcp_config.json");
#elif defined(Q_OS_MAC)
        return QDir::homePath() + "/.codeium/windsurf/mcp_config.json";
#endif
    } else if (clientType == "vscode") {
#ifdef Q_OS_WIN
        return QDir::toNativeSeparators(
            qEnvironmentVariable("APPDATA") + "/Code/User/mcp.json");
#elif defined(Q_OS_MAC)
        return QDir::homePath() +
               "/Library/Application Support/Code/User/mcp.json";
#endif
    }
    return QString();
}

int MainController::writeMcpConfig(const QString& clientType) {
    auto configPath = getMcpConfigPath(clientType);
    if (configPath.isEmpty()) {
        return 2;
    }

    QJsonObject existingRoot;
    QFile file(configPath);
    if (file.exists() && file.open(QIODevice::ReadOnly)) {
        auto doc = QJsonDocument::fromJson(file.readAll());
        if (doc.isObject()) {
            existingRoot = doc.object();
        }
        file.close();
    }

    auto serverConfig = buildMcpServerConfig(m_mcpTransportMode);
    if (m_mcpTransportMode == "http") {
        if (clientType == "vscode") {
            serverConfig["type"] = QStringLiteral("http");
        } else {
            serverConfig["type"] = QStringLiteral("sse");
        }
    }

    // VS Code uses "servers" key; others use "mcpServers"
    auto serversKey = (clientType == "vscode")
                          ? QStringLiteral("servers")
                          : QStringLiteral("mcpServers");
    auto servers = existingRoot[serversKey].toObject();
    servers["quickdesk"] = serverConfig;
    existingRoot[serversKey] = servers;

    QDir().mkpath(QFileInfo(configPath).absolutePath());
    if (!file.open(QIODevice::WriteOnly | QIODevice::Truncate)) {
        LOG_ERROR("Failed to write MCP config to: {}",
                  configPath.toStdString());
        return 2;
    }

    file.write(QJsonDocument(existingRoot).toJson(QJsonDocument::Indented));
    file.close();
    LOG_INFO("MCP config written to: {}", configPath.toStdString());
    return 0;
}

// Skill Host control
bool MainController::skillHostEnabled() const {
    return core::LocalConfigCenter::instance().skillHostEnabled();
}

void MainController::setSkillHostEnabled(bool enabled) {
    if (skillHostEnabled() == enabled) return;
    core::LocalConfigCenter::instance().setSkillHostEnabled(enabled);

    if (enabled) {
        QString skillHostPath = getSkillHostBinaryPath();
        if (QFile::exists(skillHostPath)) {
            QStringList skillsDirs;
            skillsDirs << getBuiltinSkillsDir();
            skillsDirs << extraSkillsDirs();
            m_skillHostManager->startSkillHost(skillHostPath, skillsDirs);
        }
    } else {
        m_skillHostManager->stopSkillHost();
        // Notify clients that skill capabilities are gone
        if (m_hostManager) {
            QJsonObject msg;
            msg["type"] = QStringLiteral("capabilitiesChanged");
            msg["tools"] = QJsonArray();
            QByteArray bytes = QJsonDocument(msg).toJson(QJsonDocument::Compact);
            m_hostManager->sendSkillBridgeSend(QString::fromUtf8(bytes));
        }
    }
    emit skillHostEnabledChanged();
}

QStringList MainController::extraSkillsDirs() const {
    QString json = core::LocalConfigCenter::instance().extraSkillsDirs();
    if (json.isEmpty()) return {};
    QJsonDocument doc = QJsonDocument::fromJson(json.toUtf8());
    QStringList dirs;
    for (const auto& v : doc.array()) {
        QString d = v.toString();
        if (!d.isEmpty()) dirs << d;
    }
    return dirs;
}

void MainController::setExtraSkillsDirs(const QStringList& dirs) {
    QJsonArray arr;
    for (const auto& d : dirs) arr.append(d);
    QString json = QString::fromUtf8(QJsonDocument(arr).toJson(QJsonDocument::Compact));
    core::LocalConfigCenter::instance().setExtraSkillsDirs(json);

    // Restart skill host to pick up new directories
    if (skillHostEnabled() && m_skillHostManager->isRunning()) {
        m_skillHostManager->stopSkillHost();
        QTimer::singleShot(500, this, [this]() {
            if (!skillHostEnabled()) return;
            QString skillHostPath = getSkillHostBinaryPath();
            if (QFile::exists(skillHostPath)) {
                QStringList skillsDirs;
                skillsDirs << getBuiltinSkillsDir();
                skillsDirs << extraSkillsDirs();
                m_skillHostManager->startSkillHost(skillHostPath, skillsDirs);
            }
        });
    }
    emit extraSkillsDirsChanged();
}

void MainController::addSkillsDir(const QString& dir) {
    QStringList dirs = extraSkillsDirs();
    if (dirs.contains(dir)) return;
    dirs.append(dir);
    setExtraSkillsDirs(dirs);
}

void MainController::removeSkillsDir(int index) {
    QStringList dirs = extraSkillsDirs();
    if (index < 0 || index >= dirs.size()) return;
    dirs.removeAt(index);
    setExtraSkillsDirs(dirs);
}

QString MainController::trustConfirmMode() const {
    return core::LocalConfigCenter::instance().trustConfirmMode();
}

void MainController::setTrustConfirmMode(const QString& mode) {
    if (trustConfirmMode() == mode) return;
    core::LocalConfigCenter::instance().setTrustConfirmMode(mode);
    emit trustConfirmModeChanged();
}

void MainController::resolveConfirmation(const QString& confirmationId,
                                          bool approved,
                                          const QString& reason)
{
    if (!m_wsApiServer) return;
    m_wsApiServer->handler()->trustHandler()->resolveConfirmation(
        confirmationId, approved, reason);
}

void MainController::activateEmergencyStop(const QString& reason)
{
    if (!m_wsApiServer) return;
    m_wsApiServer->handler()->trustHandler()->handleEmergencyStop(
        QJsonObject{{"reason", reason}});
    m_wsApiServer->broadcastEvent("emergencyStopActivated",
        QJsonObject{{"reason", reason}});
}

void MainController::deactivateEmergencyStop()
{
    if (!m_wsApiServer) return;
    m_wsApiServer->handler()->trustHandler()->handleDeactivateEmergency(QJsonObject{});
    m_wsApiServer->broadcastEvent("emergencyStopDeactivated", QJsonObject{});
}

} // namespace quickdesk
