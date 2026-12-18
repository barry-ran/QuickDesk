// Copyright 2026 QuickDesk Authors
#pragma once

#include "AccessVault.h"

#include <QHash>
#include <QJsonObject>
#include <QNetworkAccessManager>
#include <QTimer>
#include <QVariantMap>
#include <functional>

namespace quickdesk {
class AuthManager;
class HostManager;
class ServerManager;

// Public QML state contains only display metadata. Access secrets, the polling
// nonce and the short-lived session grant remain inside the C++ connection flow.
class AccessManager final : public QObject {
    Q_OBJECT
    Q_PROPERTY(QVariantMap target READ target NOTIFY targetChanged)
    Q_PROPERTY(QVariantMap settings READ settings NOTIFY settingsChanged)
    Q_PROPERTY(QVariantList trusted READ trusted NOTIFY trustedChanged)
    Q_PROPERTY(QVariantList requests READ requests NOTIFY requestsChanged)
    Q_PROPERTY(QStringList trustedTargets READ trustedTargets NOTIFY targetsChanged)
    Q_PROPERTY(QVariantList grantedDevices READ grantedDevices NOTIFY targetsChanged)
    Q_PROPERTY(bool saving READ saving NOTIFY savingChanged)
public:
    using Reply = std::function<void(int, const QJsonObject&)>;
    using Completion = std::function<void(const QString&, const QString&, const QString&)>;
    struct Endpoint {
        QString server;
        QString baseUrl;
        uint userId;
        QList<QPair<QString, QString>> publicHeaders;
        QString hostId;
        QString deviceSecret;
        bool online;
        bool sharing = false;
    };
    using Snapshot = std::function<Endpoint()>;
    using OwnerPost = std::function<void(const QUrl&, const QByteArray&, Reply)>;
    AccessManager(Snapshot endpoint, OwnerPost ownerPost, QObject* parent,
                  access::TrustStore store = {});
    AccessManager(AuthManager* auth, HostManager* host, ServerManager* server, QObject* parent);
    QVariantMap target() const;
    QVariantMap settings() const { return m_settings; }
    QVariantList trusted() const { return m_trusted; }
    QVariantList requests() const { return m_requests; }
    QStringList trustedTargets() const { return m_targets; }
    QVariantList grantedDevices() const;
    bool saving() const { return m_saving; }

    // Completion arguments: error, ephemeral code, one-shot signaling token.
    void start(const QString& id, const QString& method, const QString& role,
               const QString& password, int trustDays, Completion done);
    void cancel(const QString& id);
    void attachHost(const QString& serverUrl);
    Q_INVOKABLE void inspect(const QString& deviceId);
    Q_INVOKABLE void forget(const QString& deviceId);
    Q_INVOKABLE void refreshSettings();
    Q_INVOKABLE void updateSettings(const QVariantMap& changes);
    Q_INVOKABLE void decide(const QString& requestId, bool accept, int trustDays);
    Q_INVOKABLE void refreshTrusted();
    Q_INVOKABLE void revoke(const QString& trustId);
signals:
    void targetChanged();
    void targetsChanged();
    void settingsChanged();
    void requestsChanged();
    void trustedChanged();
    void savingChanged();
    void saved();
    void notice(const QString& code);
    void awaitingDecision(const QString& deviceId);
private:
    enum class Identity { Public, Host, Owner };
    struct Attempt {
        quint64 serial = 0;
        QString method;
        QString role;
        QString requestId;
        QString nonce;
        qint64 until = 0;
        Completion complete;
    };
    void invalidate();
    void request(const QString& id, const QString& path, Identity identity,
                 const QByteArray& method, const QJsonObject& body, Reply reply);
    bool current(const QString& id, quint64 serial) const;
    void end(const QString& id, quint64 serial, const QString& error, const QJsonObject& grant = {});
    void redeem(const QString& id, quint64 serial, const QJsonObject& body);
    void poll(const QString& id, quint64 serial);
    void requestApproval(const QString& id, quint64 serial, int trustDays, const QJsonObject& previous);
    void acceptGrant(const QString& id, quint64 serial, const QJsonObject& result);
    void monitor();
    void rejectWhileSharing();
    void applySettings(const QJsonObject& settings);
    QString key(const QString& id) const;
    void loadTargets();
    void rememberTarget(const QString& id, const QVariantMap& grant);
    void expireTargets();
    bool hostReady() const;

    Snapshot m_endpoint;
    OwnerPost m_ownerPost;
    access::TrustStore m_store;
    QNetworkAccessManager m_network;
    QTimer m_heartbeat;
    quint64 m_scope = 0;
    quint64 m_next = 0;
    quint64 m_targetVersion = 0;
    quint64 m_configVersion = 0;
    quint64 m_listVersion = 0;
    quint64 m_inboxVersion = 0;
    QString m_hostServer;
    QHash<QString, Attempt> m_attempts;
    QStringList m_targets;
    QHash<QString, QVariantMap> m_grants;
    QTimer m_expiryTimer;
    QVariantMap m_target;
    QVariantMap m_settings;
    QVariantList m_trusted;
    QVariantList m_requests;
    bool m_saving = false;
};
} // namespace quickdesk
