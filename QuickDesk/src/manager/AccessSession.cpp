// Copyright 2026 QuickDesk Authors
#include "AccessManager.h"
#include "AuthManager.h"
#include "HostManager.h"
#include "ServerManager.h"

#include <QJsonDocument>

namespace quickdesk {

AccessManager::AccessManager(AuthManager* auth, HostManager* host, ServerManager* server, QObject* parent)
    : AccessManager([auth, host, server]() {
        return Endpoint{server->serverUrl(), auth->httpBaseUrl(),
                        auth->isLoggedIn() ? auth->userId() : 0,
                        auth->publicHeaders(), host->deviceId(), host->deviceSecret(), host->isConnected(),
                        host->clientCount() > 0};
    }, [auth](const QUrl& url, const QByteArray& data, Reply reply) {
        auth->request("POST", url, QString::fromUtf8(data),
            [reply = std::move(reply)](int status, const std::string&, const std::string& payload) {
                reply(status, QJsonDocument::fromJson(QByteArray::fromStdString(payload)).object());
            });
    }, parent)
{
    connect(server, &ServerManager::serverUrlChanged, this, &AccessManager::invalidate);
    connect(auth, &AuthManager::loginStateChanged, this, &AccessManager::invalidate);
    connect(host, &HostManager::deviceIdChanged, this, &AccessManager::refreshSettings);
    connect(host, &HostManager::deviceSecretReady, this, &AccessManager::refreshSettings);
    connect(host, &HostManager::clientCountChanged, this, &AccessManager::rejectWhileSharing);
    connect(host, &HostManager::connectionStatusChanged, this, &AccessManager::refreshSettings);
}

} // namespace quickdesk
