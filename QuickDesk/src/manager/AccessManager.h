// Copyright 2026 QuickDesk Authors
#pragma once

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
    Q_PROPERTY(bool saving READ saving NOTIFY savingChanged)
public:
    using Reply = std::function<void(int, const QJsonObject&)>;
    using Completion = std::function<void(const QString&, const QString&, const QString&)>;
    AccessManager(AuthManager* auth, HostManager* host, ServerManager* server, QObject* parent);
    QVariantMap target() const { return m_target; }
    QVariantMap settings() const { return m_settings; }
    QVariantList trusted() const { return m_trusted; }
    QVariantList requests() const { return m_requests; }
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
    void acceptGrant(const QString& id, quint64 serial, const QJsonObject& result);
    void monitor();
    void applySettings(const QJsonObject& settings);
    QString key(const QString& id) const;
    bool hostReady() const;

    AuthManager* m_auth;
    HostManager* m_host;
    ServerManager* m_server;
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
    QVariantMap m_target;
    QVariantMap m_settings;
    QVariantList m_trusted;
    QVariantList m_requests;
    bool m_saving = false;
};
} // namespace quickdesk
