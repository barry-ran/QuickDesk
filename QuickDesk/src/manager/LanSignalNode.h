// Copyright 2026 QuickDesk Authors
#ifndef QUICKDESK_MANAGER_LANSIGNALNODE_H
#define QUICKDESK_MANAGER_LANSIGNALNODE_H

#include "LanVerifiedHandoff.h"

#include <QJsonObject>
#include <QObject>
#include <QStringList>
#include <QVariantMap>

class QThread;

namespace quickdesk {

class LanSignalWorker;

// The public object stays on the controller thread. All sockets, network
// interface enumeration and challenge handling run on a separate event loop.
class LanSignalNode final : public QObject {
    Q_OBJECT
    Q_PROPERTY(bool enabled READ enabled NOTIFY changed)
    Q_PROPERTY(bool lanOnly READ lanOnly CONSTANT)
    Q_PROPERTY(bool configuredLanOnly READ configuredLanOnly NOTIFY changed)
    Q_PROPERTY(bool restartRequired READ restartRequired NOTIFY changed)
    Q_PROPERTY(QStringList addresses READ addresses NOTIFY changed)
    Q_PROPERTY(QString address READ address NOTIFY changed)
    Q_PROPERTY(int port READ port NOTIFY changed)
    Q_PROPERTY(bool running READ running NOTIFY changed)
    Q_PROPERTY(QString deviceId READ deviceId NOTIFY changed)
    Q_PROPERTY(QString accessCode READ accessCode NOTIFY changed)
    Q_PROPERTY(bool retainCode READ retainCode NOTIFY changed)
    Q_PROPERTY(bool volatileCode READ volatileCode NOTIFY changed)
    Q_PROPERTY(bool approvalEnabled READ approvalEnabled NOTIFY changed)
    Q_PROPERTY(QVariantMap incoming READ incoming NOTIFY changed)
    Q_PROPERTY(QVariantMap outgoing READ outgoing NOTIFY changed)
    Q_PROPERTY(QVariantList trustedPeers READ trustedPeers NOTIFY changed)
    Q_PROPERTY(QString verifiedRole READ verifiedRole NOTIFY changed)
    Q_PROPERTY(QString error READ error NOTIFY changed)

public:
    explicit LanSignalNode(QObject* parent = nullptr);
    ~LanSignalNode() override;

    bool enabled() const { return m_enabled; }
    bool lanOnly() const { return m_lanOnly; }
    bool configuredLanOnly() const { return m_configuredLanOnly; }
    bool restartRequired() const { return m_configuredLanOnly != m_lanOnly; }
    QStringList addresses() const { return m_addresses; }
    QString address() const { return m_address; }
    int port() const { return m_port; }
    bool running() const { return m_running; }
    QString deviceId() const { return m_lanOnly ? m_localId : m_hostId; }
    QString accessCode() const { return m_code; }
    bool retainCode() const { return m_retainCode; }
    bool volatileCode() const { return m_volatileCode; }
    bool approvalEnabled() const { return m_approvalEnabled; }
    QVariantMap incoming() const { return m_incoming; }
    QVariantMap outgoing() const { return m_outgoing; }
    QVariantList trustedPeers() const { return m_trustedPeers; }
    QString verifiedRole() const { return m_verifiedRole; }
    QString error() const { return m_error; }

    Q_INVOKABLE bool configure(bool enabled, bool lanOnly, const QString& address, int port);
    Q_INVOKABLE void rotateCode();
    Q_INVOKABLE void setRetainCode(bool retain);
    Q_INVOKABLE void refreshAddresses();
    Q_INVOKABLE QString verify(const QString& address, int port, const QString& code);
    Q_INVOKABLE void cancelVerification();
    Q_INVOKABLE void setApprovalEnabled(bool enabled);
    Q_INVOKABLE QString requestApproval(const QString& address, int port,
                                       const QString& role, int days);
    Q_INVOKABLE bool confirmApproval(const QString& id, bool accepted);
    Q_INVOKABLE QString verifyTrusted(const QString& id);
    Q_INVOKABLE void revokeTrust(const QString& id);

    using VerifiedConnection = LanVerifiedHandoff::Connection;
    VerifiedConnection takeVerifiedConnection(const QString& deviceId, const QString& requestId);

    void setHost(const QString& deviceId, bool supported, bool approvalsSupported = true);
    void setScreenShared(bool shared);
    void receiveHostMessage(const QJsonObject& message);
    static bool isPrivateAddress(const QString& address);
    static QString generateCode();

signals:
    void changed();
    void notice(const QString& reason);
    void hostMessage(const QJsonObject& message);
    void verified(const QString& deviceId, const QString& accessCode,
                  const QString& signalToken, const QString& serverUrl,
                  const QString& requestId);
    void verifyFailed(const QString& reason, const QString& requestId);

private:
    void updateListener();
    void loadCode();
    void storeCode();
    LanSignalWorker* m_worker = nullptr;
    QThread* m_thread = nullptr;
    QStringList m_addresses;
    QString m_address;
    QString m_localId;
    QString m_hostId;
    QString m_code;
    QString m_error;
    QString m_request;
    QString m_verifiedRole;
    LanVerifiedHandoff m_verifiedConnection;
    QVariantMap m_incoming;
    QVariantMap m_outgoing;
    QVariantList m_trustedPeers;
    QString m_vaultRevision;
    quint64 m_vaultGeneration = 0;
    int m_port = 53211;
    quint64 m_generation = 0;
    bool m_enabled = false;
    bool m_lanOnly = false;
    bool m_configuredLanOnly = false;
    bool m_running = false;
    bool m_supported = false;
    bool m_approvalEnabled = false;
    bool m_approvalsSupported = false;
    bool m_retainCode = true;
    bool m_volatileCode = true;
    bool m_initializedCode = false;
};

} // namespace quickdesk
#endif
