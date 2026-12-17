// Copyright 2026 QuickDesk Authors

#include "TurnServerManager.h"
#include "infra/log/log.h"
#include "../core/localconfigcenter.h"
#include <QJsonDocument>
#include <QRegularExpression>
#include <QUrl>

namespace quickdesk {

TurnServerManager::TurnServerManager(QObject* parent)
    : QObject(parent)
{
    loadSettings();
}

bool TurnServerManager::relayOnly() const
{
    return core::LocalConfigCenter::instance().relayOnly();
}

void TurnServerManager::setRelayOnly(bool enabled)
{
    if (relayOnly() != enabled) {
        core::LocalConfigCenter::instance().setRelayOnly(enabled);
        emit relayOnlyChanged();
    }
}

QJsonArray TurnServerManager::servers() const
{
    return m_userServers;
}

void TurnServerManager::setServers(const QJsonArray& servers)
{
    if (m_userServers != servers) {
        m_userServers = servers;
        saveSettings();
        emit serversChanged();
        LOG_INFO("User ICE servers updated, count: {}", m_userServers.size());
    }
}

QJsonObject TurnServerManager::getEffectiveIceConfig() const
{
    LOG_INFO("ICE config: {} user-configured server(s)", m_userServers.size());
    if (m_userServers.isEmpty()) {
        return QJsonObject();
    }

    QJsonObject config;
    config["iceServers"] = m_userServers;
    return config;
}

bool TurnServerManager::addTurnServer(const QString& url,
                                       const QString& username,
                                       const QString& credential,
                                       int maxRateKbps)
{
    const QString endpoint = url.trimmed();
    if (!validateServerUrl(endpoint) || endpoint.startsWith("stun:", Qt::CaseInsensitive) ||
        username.trimmed().isEmpty() || username.toUtf8().size() > 509 || credential.trimmed().isEmpty()) {
        LOG_WARN("Invalid TURN server address or credentials");
        return false;
    }
    
    QJsonObject server;
    server["urls"] = QJsonArray{endpoint};
    server["username"] = username;
    server["credential"] = credential;
    if (maxRateKbps > 0) {
        server["maxRateKbps"] = maxRateKbps;
    }
    
    QJsonArray newServers = m_userServers;
    newServers.append(server);
    setServers(newServers);
    
    return true;
}

bool TurnServerManager::addStunServer(const QString& url)
{
    const QString endpoint = url.trimmed();
    if (!validateServerUrl(endpoint) || !endpoint.startsWith("stun:", Qt::CaseInsensitive)) {
        LOG_WARN("Invalid STUN server address");
        return false;
    }
    
    QJsonObject server;
    server["urls"] = QJsonArray{endpoint};
    
    QJsonArray newServers = m_userServers;
    newServers.append(server);
    setServers(newServers);
    
    return true;
}

void TurnServerManager::removeServer(int index)
{
    if (index >= 0 && index < m_userServers.size()) {
        QJsonArray newServers = m_userServers;
        
        newServers.removeAt(index);
        setServers(newServers);
    }
}

void TurnServerManager::clearServers()
{
    if (!m_userServers.isEmpty()) {
        setServers(QJsonArray());
        LOG_INFO("Cleared all user-configured servers");
    }
}

bool TurnServerManager::validateServerUrl(const QString& url)
{
    // ICE URIs are opaque to QUrl. Parse the scheme and transport first,
    // then let Qt check the authority, including bracketed IPv6 addresses.
    static const QRegularExpression pattern(
        QStringLiteral(R"(^(stun|turn|turns):(\[[0-9a-f:.]+\]|[a-z0-9._-]+)(?::(\d{1,5}))?(?:\?transport=(tcp|udp))?$)"),
        QRegularExpression::CaseInsensitiveOption);
    const auto match = pattern.match(url.trimmed());
    if (!match.hasMatch()) {
        return false;
    }
    const auto scheme = match.captured(1).toLower();
    const auto transport = match.captured(4).toLower();
    if ((scheme == "stun" && !transport.isEmpty()) ||
        (scheme == "turns" && transport == "udp")) {
        return false;
    }
    const int port = match.captured(3).isEmpty() ? 3478 : match.captured(3).toInt();
    QUrl parsed;
    parsed.setHost(match.captured(2), QUrl::StrictMode);
    return parsed.isValid() && !parsed.host().isEmpty() && port > 0 && port <= 65535;
}

void TurnServerManager::loadSettings()
{
    QString jsonStr = core::LocalConfigCenter::instance().turnServersJson("");
    
    if (jsonStr.isEmpty()) {
        m_userServers = QJsonArray();
        LOG_INFO("No user-configured ICE servers");
        return;
    }
    
    QJsonDocument doc = QJsonDocument::fromJson(jsonStr.toUtf8());
    if (doc.isArray()) {
        m_userServers = doc.array();
        LOG_INFO("Loaded {} user-configured ICE server(s)", m_userServers.size());
    } else {
        m_userServers = QJsonArray();
        LOG_WARN("Failed to parse user ICE servers JSON, using empty array");
    }
}

void TurnServerManager::saveSettings()
{
    QJsonDocument doc(m_userServers);
    QString jsonStr = QString::fromUtf8(doc.toJson(QJsonDocument::Compact));
    core::LocalConfigCenter::instance().setTurnServersJson(jsonStr);
}

} // namespace quickdesk
