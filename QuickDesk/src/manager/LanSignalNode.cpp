// Copyright 2026 QuickDesk Authors

#include "LanSignalNode.h"
#include "AccessVault.h"
#include "LanPairing.h"

#include <QDateTime>
#include <QDeadlineTimer>
#include <QFutureWatcher>
#include <QHostAddress>
#include <QJsonDocument>
#include <QMessageAuthenticationCode>
#include <QNetworkInterface>
#include <QNetworkProxy>
#include <QPointer>
#include <QRandomGenerator>
#include <QRegularExpression>
#include <QSettings>
#include <QSharedPointer>
#include <QThread>
#include <QTimer>
#include <QWebSocket>
#include <QWebSocketServer>
#include <QtConcurrentRun>
#include <atomic>
#include <memory>
#include <utility>

namespace quickdesk {
namespace {

constexpr int kTimeoutMs = 8000;
// Allow a queued UI handoff without extending the Host ticket lifetime.
constexpr int kVerifiedHandoffMs = 5000;
constexpr int kMaxSockets = 32;
#ifdef QUICKDESK_LAN_TEST_APPROVAL_MS
constexpr int kApprovalMs = QUICKDESK_LAN_TEST_APPROVAL_MS;
#else
constexpr int kApprovalMs = 90000;
#endif
constexpr int kMaxTrusted = 64;

QString hashText(const QString& text)
{
    return QString::fromLatin1(QCryptographicHash::hash(text.toUtf8(), QCryptographicHash::Sha256).toHex());
}

struct Exchange {
    QPointer<QWebSocket> socket;
    QString request;
    QString device;
    QString address;
    QString role;
    QString nonce;
    QString clientNonce;
    QString serverNonce;
    QString clientPublic;
    QString commit;
    QString trustId;
    QJsonObject saved;
    bool forget = false;
    int port = 0;
    int days = 0;
    qint64 expires = QDateTime::currentSecsSinceEpoch() + kApprovalMs / 1000;
    QDeadlineTimer deadline{kApprovalMs};
    std::unique_ptr<lan::PairKey> key;
    lan::Proofs proofs;
    bool reviewing = false;
    bool confirmed = false;
    bool otherConfirmed = false;
    bool finishing = false;

    QVariantMap summary() const
    {
        return {{"id", request}, {"address", address}, {"port", port}, {"role", role},
                {"days", days}, {"sas", proofs.sas()}, {"expiresAt", expires},
                {"confirmed", confirmed}, {"deviceId", device}};
    }
};

using Flow = QSharedPointer<Exchange>;
constexpr int kMaxPayload = 256 * 1024;

QString randomHex()
{
    QByteArray bytes(16, Qt::Uninitialized);
    for (char& byte : bytes) {
        byte = static_cast<char>(QRandomGenerator::system()->generate() & 0xff);
    }
    return QString::fromLatin1(bytes.toHex());
}

bool validDevice(const QString& value)
{
    static const QRegularExpression pattern(QStringLiteral("^[0-9]{9}$"));
    return value.size() == 9 && pattern.match(value).hasMatch();
}

bool validCode(const QString& value)
{
    static const QRegularExpression pattern(QStringLiteral("^QDL1-[0-9a-f]{32}$"));
    return value.size() == 37 && pattern.match(value).hasMatch();
}

QString keyFor(const QString& id, const QString& revision)
{
    return access::vaultKey(QStringLiteral("quickdesk-local://lan/v1"), 0,
                            id + "/" + revision);
}

QString trustKey(const QString& id)
{
    return access::vaultKey(QStringLiteral("quickdesk-local://lan/trust/v1"), 0, id);
}

QString localTrustId(bool inbound, const QString& id)
{
    return (inbound ? "in-" : "out-") + id;
}

bool validTrust(const QString& key, const QJsonObject& entry)
{
    const auto id = entry.value("trustId").toString();
    const auto days = entry.value("days").toInt();
    const auto port = entry.value("port").toInt();
    const auto remaining = entry.value("expiresAt").toInteger() - QDateTime::currentSecsSinceEpoch();
    return entry.value("id") == key && lan::hexString(id, 32) &&
           key == localTrustId(entry.value("inbound").toBool(), id) &&
           validDevice(entry.value("deviceId").toString()) &&
           LanSignalNode::isPrivateAddress(entry.value("address").toString()) &&
           port >= 1024 && port <= 65535 &&
           lan::hexString(entry.value("secret").toString(), 64) &&
           lan::validRole(entry.value("role").toString()) &&
           days && lan::validDuration(days) && remaining > 0 && remaining <= days * 86400 + 300;
}

QByteArray mac(const QString& key, const QString& data)
{
    return QMessageAuthenticationCode::hash(data.toUtf8(), key.toUtf8(),
                                             QCryptographicHash::Sha256).toHex();
}

QByteArray proof(const QString& device, const QString& nonce, const QString& code)
{
    return mac(code, QStringLiteral("QD-LAN/1\n") + device + '\n' + nonce);
}

bool matches(const QByteArray& expected, const QByteArray& input)
{
    if (expected.size() != input.size()) {
        return false;
    }
    unsigned difference = 0;
    for (qsizetype i = 0; i < expected.size(); ++i) {
        difference |= static_cast<unsigned char>(expected.at(i) ^ input.at(i));
    }
    return difference == 0;
}

QString endpoint(const QString& address, int port)
{
    return QStringLiteral("ws://%1:%2").arg(address).arg(port);
}

void send(QWebSocket* socket, const QJsonObject& object)
{
    if (socket->bytesToWrite() > 2 * kMaxPayload) {
        socket->abort();
        return;
    }
    socket->sendTextMessage(QString::fromUtf8(QJsonDocument(object).toJson(QJsonDocument::Compact)));
}

QHash<QString, int> bindings()
{
    QHash<QString, int> result;
    for (const auto& interface : QNetworkInterface::allInterfaces()) {
        if (!interface.flags().testFlag(QNetworkInterface::IsUp) ||
            !interface.flags().testFlag(QNetworkInterface::IsRunning)) {
            continue;
        }
        for (const auto& entry : interface.addressEntries()) {
            const QString address = entry.ip().toString();
            if (entry.prefixLength() > 0 && LanSignalNode::isPrivateAddress(address)) {
                result.insert(address, entry.prefixLength());
            }
        }
    }
    return result;
}

} // namespace

class LanSignalWorker final : public QObject {
    Q_OBJECT
public:
    // Called on the controller thread. A previous controller must not be
    // able to approve a new peer via input sent to the shared desktop.
    void setScreenShared(bool shared)
    {
        m_shared.store(shared);
        if (shared) {
            QMetaObject::invokeMethod(this, [this] {
                if (m_in) {
                    reject(m_in->socket, "busy");
                }
            }, Qt::QueuedConnection);
        }
    }

    void restoreTrust()
    {
        auto timer = new QTimer(this);
        connect(timer, &QTimer::timeout, this, [this] {
            for (const auto& id : m_grants.keys()) {
                if (!validTrust(id, m_grants.value(id))) {
                    removeTrust(id);
                }
            }
        });
        timer->start(1000);

        using Records = QList<QJsonObject>;
        auto watcher = new QFutureWatcher<Records>(this);
        connect(watcher, &QFutureWatcher<Records>::finished, this, [this, watcher] {
            const auto records = watcher->result();
            watcher->deleteLater();
            QSettings settings;
            for (const auto& record : records) {
                const auto id = record.value("id").toString();
                if (settings.value("lan/grants/" + id).toBool() && validTrust(id, record)) {
                    m_grants.insert(id, record);
                }
            }
            publishTrust();
        });
        watcher->setFuture(QtConcurrent::run([] {
            QSettings settings;
            settings.beginGroup("lan/grants");
            Records result;
            for (const auto& id : settings.childKeys()) {
                if ((!id.startsWith("in-") && !id.startsWith("out-")) ||
                    !lan::hexString(id.section('-', 1), 32) || !settings.value(id).toBool() ||
                    result.size() >= kMaxTrusted) {
                    continue;
                }
                const auto entry = access::readTrust(trustKey(id));
                if (validTrust(id, entry)) {
                    result.append(entry);
                } else if (!entry.isEmpty()) {
                    settings.remove(id);
                    access::forgetTrust(trustKey(id));
                }
            }
            return result;
        }));
    }

    void trusted(const QString& id, const QString& request, bool forget)
    {
        const auto entry = m_grants.value(id);
        if (forget && !entry.isEmpty()) {
            removeTrust(id);
            if (entry.value("inbound").toBool()) {
                emit notice("revoked");
                return;
            }
            if (m_out || m_check) {
                emit notice("local_only");
                return;
            }
        }
        if (!validTrust(id, entry) || entry.value("inbound").toBool()) {
            if (forget) {
                emit notice("local_only");
            } else {
                emit failed(request, "trust_expired");
            }
            return;
        }
        const auto flow = Flow::create();
        flow->saved = entry;
        flow->request = request;
        flow->trustId = entry.value("trustId").toString();
        flow->address = entry.value("address").toString();
        flow->port = entry.value("port").toInt();
        flow->role = entry.value("role").toString();
        flow->days = entry.value("days").toInt();
        flow->forget = forget;
        startOutgoing(flow);
    }

    void configureApproval(bool enabled, bool supported)
    {
        m_approve = enabled;
        m_support = supported;
        if ((!enabled || !supported) && m_in) {
            reject(m_in->socket, "denied");
        }
    }

    void approve(const QString& id, bool accepted)
    {
        const auto flow = m_in && m_in->request == id ? m_in : m_out;
        if (!flow || flow->request != id || !flow->reviewing || !flow->socket ||
            flow->deadline.hasExpired() || flow->finishing) {
            return;
        }
        if (flow == m_in && m_shared.load()) {
            reject(flow->socket, "busy");
            return;
        }
        if (!accepted) {
            if (flow == m_in) {
                reject(flow->socket, "denied");
            } else {
                failOutgoing(flow, "cancelled");
            }
            return;
        }
        if (flow->confirmed) {
            return;
        }
        flow->confirmed = true;
        emit review(flow == m_in, id, flow->summary());
        if (flow == m_in) {
            completePair(flow);
        } else {
            send(flow->socket, {{"type", "lan_confirm"}, {"proof", flow->proofs.value("confirm")}});
        }
    }

    void request(const QString& id, const QString& address, int port, const QString& role, int days)
    {
        cancel();
        if (!LanSignalNode::isPrivateAddress(address) || port < 1024 || port > 65535 ||
            !lan::validRole(role) || !lan::validDuration(days)) {
            emit failed(id, "invalid_address");
            return;
        }
        const auto flow = Flow::create();
        flow->request = id;
        flow->address = address;
        flow->port = port;
        flow->role = role;
        flow->days = days;
        startOutgoing(flow);
    }

    void scan()
    {
        auto addresses = bindings().keys();
        addresses.removeAll(QStringLiteral("127.0.0.1"));
        addresses.sort();
        emit interfaces(addresses);
    }

    void listen(quint64 generation, const QString& address, int port,
                const QString& device, const QString& code)
    {
        if (m_server) {
            m_server->close();
            for (auto socket : m_peers.keys()) {
                socket->abort();
            }
            delete m_server;
            m_server = nullptr;
        }
        m_peers.clear();
        m_tickets.clear();
        m_failures.clear();
        m_routes.clear();
        m_generation = generation;
        m_device = device;
        m_code = code;
        if (device.isEmpty()) {
            return;
        }
        const auto interfaces = bindings();
        if (!interfaces.contains(address) || !validDevice(device) || !validCode(code)) {
            emit status(generation, false, "unavailable");
            return;
        }
        m_address = QHostAddress(address);
        m_prefix = interfaces.value(address);
        m_server = new QWebSocketServer(QStringLiteral("QuickDesk LAN"),
                                        QWebSocketServer::NonSecureMode, this);
        m_server->setProxy(QNetworkProxy::NoProxy);
        m_server->setMaxPendingConnections(kMaxSockets);
        m_server->setHandshakeTimeout(kTimeoutMs);
        connect(m_server, &QWebSocketServer::newConnection, this, &LanSignalWorker::accept);
        if (!m_server->listen(m_address, static_cast<quint16>(port))) {
            emit status(generation, false, "listen_failed");
            return;
        }
        emit status(generation, true, {});
    }

    void forward(const QJsonObject& message)
    {
        const QString client = message.value("client_id").toString();
        auto socket = m_routes.value(client);
        if (socket && message.value("device_id").toString() == m_device) {
            send(socket, {{"client_id", client}, {"payload", message.value("payload")}});
        }
    }

    void cancel()
    {
        if (m_out) {
            const auto flow = m_out;
            m_out.reset();
            if (flow->forget && !flow->finishing) {
                emit notice("local_only");
            }
            if (flow->socket) {
                flow->socket->abort();
                flow->socket->deleteLater();
            }
        }
        if (m_check) {
            auto socket = m_check;
            m_check = nullptr;
            socket->abort();
            socket->deleteLater();
        }
    }

    void verify(const QString& request, const QString& address, int port, const QString& code)
    {
        cancel();
        if (!LanSignalNode::isPrivateAddress(address)) {
            emit failed(request, "invalid_address");
            return;
        }
        if (port < 1024 || port > 65535) {
            emit failed(request, "invalid_port");
            return;
        }
        if (!validCode(code)) {
            emit failed(request, "invalid_code");
            return;
        }
        const QString url = endpoint(address, port);
        auto socket = new QWebSocket(QString(), QWebSocketProtocol::VersionLatest, this);
        m_check = socket;
        socket->setProxy(QNetworkProxy::NoProxy);
        socket->setMaxAllowedIncomingMessageSize(4096);
        socket->setMaxAllowedIncomingFrameSize(4096);
        auto fail = [this, socket, request](const QString& reason) {
            if (m_check == socket) {
                cancel();
                emit failed(request, reason);
            }
        };
        QTimer::singleShot(kTimeoutMs, socket, [fail] { fail("timeout"); });
        connect(socket, &QWebSocket::disconnected, this, [fail] { fail("unavailable"); });
        connect(socket, &QWebSocket::errorOccurred, this,
                [fail](QAbstractSocket::SocketError) { fail("unavailable"); });
        connect(socket, &QWebSocket::textMessageReceived, this,
                [this, socket, fail, request, code, url, device = QString()](const QString& text) mutable {
            if (m_check != socket) {
                return;
            }
            const auto message = QJsonDocument::fromJson(text.toUtf8()).object();
            const QString type = message.value("type").toString();
            if (type == "error") {
                fail(message.value("code") == "busy" ? "busy" : "auth_failed");
                return;
            }
            if (device.isEmpty() && type == "lan_challenge") {
                const auto nonce = message.value("nonce").toString();
                device = message.value("device_id").toString();
                if (!validDevice(device) || !validCode("QDL1-" + nonce)) {
                    fail("protocol");
                    return;
                }
                send(socket, {{"type", "lan_proof"},
                              {"proof", QString::fromLatin1(proof(device, nonce, code))}});
                return;
            }
            const auto token = message.value("signal_token").toString();
            if (!device.isEmpty() && type == "lan_ready" && message.value("device_id") == device &&
                token.size() == 70 && validCode(token.left(37)) && token.at(37) == '-' &&
                validCode("QDL1-" + token.right(32)) &&
                message.value("client_id") == "qdl_client_" + token.mid(5, 32)) {
                cancel();
                emit verified(device, code, token, url, request, "control");
                return;
            }
            fail("protocol");
        });
        socket->open(QUrl(url + "/v1/lan"));
    }

signals:
    void interfaces(const QStringList& addresses);
    void status(quint64 generation, bool running, const QString& error);
    void relay(quint64 generation, const QJsonObject& message);
    void verified(const QString& device, const QString& code, const QString& ticket,
                  const QString& url, const QString& request, const QString& role);
    void failed(const QString& request, const QString& reason);
    void review(bool inbound, const QString& id, const QVariantMap& state);
    void trustedChanged(const QVariantList& rows);
    void notice(const QString& reason);

private:
    struct Peer {
        QString nonce;
        QString id;
        QString code;
        QString role;
        QString trustId;
        qint64 validUntil = 0;
        QDeadlineTimer expires{kTimeoutMs};
    };
    struct Ticket {
        QHostAddress peer;
        QString code;
        QString role;
        QString trustId;
        qint64 validUntil = 0;
        QDeadlineTimer expires{15000};
    };

    void publishTrust()
    {
        QVariantList rows;
        for (auto record : std::as_const(m_grants)) {
            record.remove("secret");
            record.remove("trustId");
            rows.append(record.toVariantMap());
        }
        emit trustedChanged(rows);
    }

    void eraseCredential(const QString& id)
    {
        auto watcher = new QFutureWatcher<bool>(this);
        connect(watcher, &QFutureWatcher<bool>::finished, this, [this, watcher] {
            if (!watcher->result()) {
                emit notice("storage");
            }
            watcher->deleteLater();
        });
        watcher->setFuture(QtConcurrent::run([id] { return access::forgetTrust(trustKey(id)); }));
    }

    void removeTrust(const QString& id)
    {
        const auto record = m_grants.take(id);
        if (record.isEmpty()) {
            return;
        }
        const auto trustId = record.value("trustId").toString();
        if (record.value("inbound").toBool()) {
            m_tickets.removeIf([trustId](QHash<QString, Ticket>::iterator it) {
                return it.value().trustId == trustId;
            });
            for (auto socket : m_peers.keys()) {
                if (m_peers.value(socket).trustId == trustId) {
                    socket->abort();
                }
            }
        } else if (m_out && m_out->saved == record) {
            const auto flow = m_out;
            failOutgoing(flow, "trust_expired");
        }
        // Revoke the durable reference before asynchronous keychain cleanup.
        QSettings settings;
        settings.remove("lan/grants/" + id);
        settings.sync();
        if (settings.status() != QSettings::NoError) {
            emit notice("storage");
        }
        eraseCredential(id);
        publishTrust();
    }

    void storeTrust(const Flow& flow, qint64 expiry, const QString& ticket = {})
    {
        const bool inbound = flow == m_in;
        const auto id = localTrustId(inbound, flow->trustId);
        const QJsonObject entry{{"id", id}, {"trustId", flow->trustId}, {"role", flow->role},
                                {"days", flow->days}, {"deviceId", flow->device}, {"expiresAt", expiry},
                                {"address", flow->address}, {"port", flow->port}, {"inbound", inbound},
                                {"secret", flow->proofs.value("trust")}};
        flow->finishing = true;
        auto watcher = new QFutureWatcher<bool>(this);
        connect(watcher, &QFutureWatcher<bool>::finished, this,
                [this, watcher, id, inbound, flow, entry, expiry, ticket] {
            const bool saved = watcher->result();
            watcher->deleteLater();
            if (flow != (inbound ? m_in : m_out) || flow->deadline.hasExpired() ||
                (inbound && (!flow->socket || flow->socket->state() != QAbstractSocket::ConnectedState))) {
                if (saved) {
                    eraseCredential(id);
                }
                return;
            }
            if (inbound && m_shared.load()) {
                if (saved) {
                    eraseCredential(id);
                }
                reject(flow->socket, "busy");
                return;
            }
            const bool accepted = saved && validTrust(id, entry) && m_grants.size() < kMaxTrusted;
            QSettings settings;
            if (accepted) {
                settings.setValue("lan/grants/" + id, true);
                settings.sync();
            }
            if (!accepted || settings.status() != QSettings::NoError) {
                settings.remove("lan/grants/" + id);
                if (saved) {
                    eraseCredential(id);
                }
                if (inbound) {
                    reject(flow->socket, "storage");
                    emit notice("storage");
                } else {
                    failOutgoing(flow, "storage");
                }
                return;
            }
            m_grants.insert(id, entry);
            publishTrust();
            if (inbound) {
                issueGrant(flow, expiry);
            } else {
                finishOutgoing(flow, ticket);
            }
        });
        watcher->setFuture(QtConcurrent::run([entry, id] {
            return access::writeTrust(trustKey(id), entry);
        }));
    }

    void startOutgoing(const Flow& flow)
    {
        m_out = flow;
        auto socket = new QWebSocket(QString(), QWebSocketProtocol::VersionLatest, this);
        flow->socket = socket;
        socket->setProxy(QNetworkProxy::NoProxy);
        socket->setMaxAllowedIncomingMessageSize(4096);
        socket->setMaxAllowedIncomingFrameSize(4096);
        QTimer::singleShot(flow->saved.isEmpty() ? kApprovalMs : kTimeoutMs, socket, [this, flow] {
            failOutgoing(flow, "timeout");
        });
        connect(socket, &QWebSocket::disconnected, this, [this, flow] {
            if (!flow->finishing) {
                failOutgoing(flow, "unavailable");
            }
        });
        connect(socket, &QWebSocket::errorOccurred, this, [this, flow](QAbstractSocket::SocketError) {
            if (!flow->finishing) {
                failOutgoing(flow, "unavailable");
            }
        });
        connect(socket, &QWebSocket::textMessageReceived, this, [this, flow](const QString& text) {
            if (m_out == flow && !flow->finishing) {
                processReply(flow, QJsonDocument::fromJson(text.toUtf8()).object());
            }
        });
        socket->open(QUrl(endpoint(flow->address, flow->port) + "/v1/lan"));
    }

    void failOutgoing(const Flow& flow, const QString& reason)
    {
        if (m_out != flow) {
            return;
        }
        cancel();
        if (!flow->forget) {
            emit failed(flow->request, reason);
        }
    }

    void processReply(const Flow& flow, const QJsonObject& message)
    {
        if (flow->deadline.hasExpired()) {
            failOutgoing(flow, "timeout");
            return;
        }
        const auto type = message.value("type").toString();
        if (type == "error") {
            const QString reason = message.value("code").toString();
            static const QStringList known{"busy", "denied", "timeout", "auth_failed",
                                           "storage", "unsupported", "trust_expired"};
            failOutgoing(flow, known.contains(reason) ? reason : QStringLiteral("protocol"));
            return;
        }
        if (type == "lan_challenge" && flow->device.isEmpty()) {
            flow->device = message.value("device_id").toString();
            flow->nonce = message.value("nonce").toString();
            if (!validDevice(flow->device) || !lan::hexString(flow->nonce, 32)) {
                failOutgoing(flow, "protocol");
                return;
            }
            if (!flow->saved.isEmpty()) {
                flow->clientNonce = randomHex();
                if (flow->device != flow->saved.value("deviceId").toString() ||
                    !flow->proofs.reconnect(flow->saved.value("secret").toString(), flow->device,
                                            flow->nonce, flow->trustId, flow->clientNonce, flow->role)) {
                    failOutgoing(flow, "auth_failed");
                    return;
                }
                flow->reviewing = true;
                flow->confirmed = true;
                send(flow->socket, {{"type", flow->forget ? "lan_forget" : "lan_trust"},
                                    {"nonce", flow->clientNonce}, {"role", flow->role},
                                    {"trust_id", flow->trustId},
                                    {"proof", flow->proofs.value(flow->forget ? "forget" : "client")}});
                return;
            }
            if (!message.value("approval").toBool()) {
                failOutgoing(flow, "unsupported");
                return;
            }
            flow->key = std::make_unique<lan::PairKey>();
            flow->clientPublic = flow->key->publicKey();
            if (flow->clientPublic.isEmpty()) {
                failOutgoing(flow, "unsupported");
                return;
            }
            flow->clientNonce = randomHex();
            flow->commit = lan::commitment(flow->device, flow->nonce, flow->clientPublic,
                                           flow->clientNonce, flow->role, flow->days);
            send(flow->socket, {{"type", "lan_pair"}, {"role", flow->role}, {"days", flow->days},
                                {"public_key", flow->clientPublic}, {"commit", hashText(flow->commit)}});
            return;
        }
        if (type == "lan_pair_key" && flow->key) {
            const auto serverPublic = message.value("public_key").toString();
            const auto serverNonce = message.value("nonce").toString();
            const auto shared = flow->key->agree(serverPublic);
            flow->key.reset();
            if (!flow->proofs.exchange(shared, flow->commit, serverPublic, serverNonce)) {
                failOutgoing(flow, "protocol");
                return;
            }
            send(flow->socket, {{"type", "lan_reveal"}, {"nonce", flow->clientNonce},
                                {"proof", flow->proofs.value("client")}});
            return;
        }
        if (type == "lan_review" && !flow->reviewing &&
            flow->proofs.verify("host", message.value("proof").toString())) {
            flow->reviewing = true;
            emit review(false, flow->request, flow->summary());
            return;
        }
        if (flow->forget) {
            if (type == "lan_forgotten" && flow->proofs.verify("forgotten", message.value("proof").toString())) {
                flow->finishing = true;
                emit notice("revoked");
            }
            cancel();
            return;
        }
        if (type == "lan_ready" && flow->reviewing && flow->confirmed) {
            const auto ticket = message.value("signal_token").toString();
            const auto expiry = message.value("expires_at").toInteger(-1);
            const auto approved = QStringLiteral("approved/") + QString::number(expiry) + "/" + ticket;
            if (message.value("device_id") != flow->device || message.value("role") != flow->role ||
                message.value("days").toInt(-1) != flow->days || ticket.size() != 70 ||
                !validCode(ticket.left(37)) || ticket.at(37) != '-' ||
                !lan::hexString(ticket.right(32), 32) || message.value("client_id") != "qdl_client_" + ticket.mid(5, 32) ||
                !flow->proofs.verify(approved, message.value("proof").toString())) {
                failOutgoing(flow, "auth_failed");
                return;
            }
            const auto trustId = message.value("trust_id").toString();
            if (!flow->saved.isEmpty()) {
                const auto id = flow->saved.value("id").toString();
                if (trustId != flow->trustId || expiry != flow->saved.value("expiresAt").toInteger() ||
                    m_grants.value(id) != flow->saved || !validTrust(id, flow->saved)) {
                    failOutgoing(flow, "trust_expired");
                    return;
                }
            } else if (flow->days) {
                const auto now = QDateTime::currentSecsSinceEpoch();
                if (trustId != flow->proofs.value("id").left(32) || expiry <= now ||
                    expiry > now + flow->days * 86400 + 300) {
                    failOutgoing(flow, "auth_failed");
                    return;
                }
                flow->trustId = trustId;
                storeTrust(flow, expiry, ticket);
                return;
            } else if (expiry || !trustId.isEmpty()) {
                failOutgoing(flow, "auth_failed");
                return;
            }
            finishOutgoing(flow, ticket);
            return;
        }
        failOutgoing(flow, "protocol");
    }

    void finishOutgoing(const Flow& flow, const QString& ticket)
    {
        if (flow == m_out) {
            cancel();
            emit verified(flow->device, flow->proofs.code(), ticket,
                          endpoint(flow->address, flow->port), flow->request, flow->role);
        }
    }

    void beginPair(QWebSocket* socket, const QJsonObject& message)
    {
        if (!m_support || !m_approve) {
            reject(socket, "unsupported");
            return;
        }
        if (m_in || m_shared.load() || m_failures.contains(socket->peerAddress())) {
            reject(socket, "busy");
            return;
        }
        const auto flow = Flow::create();
        flow->socket = socket;
        flow->request = randomHex();
        flow->address = socket->peerAddress().toString();
        flow->port = m_server->serverPort();
        flow->device = m_device;
        flow->role = message.value("role").toString();
        flow->days = message.value("days").toInt(-1);
        flow->clientPublic = message.value("public_key").toString();
        flow->commit = message.value("commit").toString();
        if (!lan::validRole(flow->role) || !lan::validDuration(flow->days) ||
            !lan::hexString(flow->clientPublic, 130) || !lan::hexString(flow->commit, 64)) {
            reject(socket, "protocol");
            return;
        }
        if (flow->days && m_grants.size() >= kMaxTrusted) {
            reject(socket, "storage");
            return;
        }
        flow->key = std::make_unique<lan::PairKey>();
        if (flow->key->publicKey().isEmpty()) {
            reject(socket, "unsupported");
            return;
        }
        flow->nonce = m_peers[socket].nonce;
        flow->serverNonce = randomHex();
        m_in = flow;
        send(socket, {{"type", "lan_pair_key"}, {"public_key", flow->key->publicKey()},
                      {"nonce", flow->serverNonce}});
    }

    void continuePair(const Flow& flow, const QJsonObject& message)
    {
        const auto type = message.value("type").toString();
        if (flow->deadline.hasExpired()) {
            reject(flow->socket, "timeout");
            return;
        }
        if (type == "lan_reveal" && flow->key) {
            const auto nonce = message.value("nonce").toString();
            const auto text = lan::commitment(flow->device, flow->nonce, flow->clientPublic,
                                              nonce, flow->role, flow->days);
            if (!lan::hexString(nonce, 32) || hashText(text) != flow->commit ||
                !flow->proofs.exchange(flow->key->agree(flow->clientPublic), text,
                                       flow->key->publicKey(), flow->serverNonce) ||
                !flow->proofs.verify("client", message.value("proof").toString())) {
                reject(flow->socket, "auth_failed");
                return;
            }
            flow->key.reset();
            flow->reviewing = true;
            m_peers[flow->socket].expires = flow->deadline;
            send(flow->socket, {{"type", "lan_review"}, {"proof", flow->proofs.value("host")}});
            emit review(true, flow->request, flow->summary());
            return;
        }
        if (type == "lan_confirm" && flow->reviewing && !flow->otherConfirmed &&
            flow->proofs.verify("confirm", message.value("proof").toString())) {
            flow->otherConfirmed = true;
            completePair(flow);
            return;
        }
        reject(flow->socket, "protocol");
    }

    void completePair(const Flow& flow)
    {
        if (!flow->confirmed || !flow->otherConfirmed || flow->finishing) {
            return;
        }
        if (m_shared.load()) {
            reject(flow->socket, "busy");
            return;
        }
        flow->finishing = true;
        if (flow->days) {
            flow->trustId = flow->proofs.value("id").left(32);
            storeTrust(flow, QDateTime::currentSecsSinceEpoch() + flow->days * 86400);
            return;
        }
        issueGrant(flow, 0);
    }

    void resumeTrust(QWebSocket* socket, const QJsonObject& message, bool forget)
    {
        const auto trustId = message.value("trust_id").toString();
        const auto id = localTrustId(true, trustId);
        const auto entry = m_grants.value(id);
        if (!m_support) {
            reject(socket, "unsupported");
            return;
        }
        if (!validTrust(id, entry) || entry.value("deviceId") != m_device) {
            reject(socket, "trust_expired");
            return;
        }
        const auto flow = Flow::create();
        flow->saved = entry;
        flow->socket = socket;
        flow->trustId = trustId;
        flow->device = m_device;
        flow->role = entry.value("role").toString();
        flow->days = entry.value("days").toInt();
        if (message.value("role") != flow->role ||
            !flow->proofs.reconnect(entry.value("secret").toString(), m_device,
                                    m_peers.value(socket).nonce, trustId,
                                    message.value("nonce").toString(), flow->role) ||
            !flow->proofs.verify(forget ? "forget" : "client", message.value("proof").toString())) {
            reject(socket, "auth_failed");
            return;
        }
        if (forget) {
            removeTrust(id);
            send(socket, {{"type", "lan_forgotten"}, {"proof", flow->proofs.value("forgotten")}});
            socket->close();
        } else {
            issueGrant(flow, entry.value("expiresAt").toInteger());
        }
    }

    void issueGrant(Flow flow, qint64 expiry)
    {
        if ((m_in != flow && flow->saved.isEmpty()) || !flow->socket || flow->deadline.hasExpired()) {
            return;
        }
        if (m_in == flow && m_shared.load()) {
            if (!flow->trustId.isEmpty()) {
                removeTrust(localTrustId(true, flow->trustId));
            }
            reject(flow->socket, "busy");
            return;
        }
        const auto id = randomHex();
        const auto token = "QDL1-" + id + "-" + randomHex();
        m_tickets.insert(token, Ticket{flow->socket->peerAddress(), flow->proofs.code(),
                                       flow->role, flow->trustId, expiry});
        const auto approved = QStringLiteral("approved/") + QString::number(expiry) + "/" + token;
        send(flow->socket, {{"type", "lan_ready"}, {"device_id", flow->device},
                            {"client_id", "qdl_client_" + id}, {"signal_token", token},
                            {"days", flow->days}, {"role", flow->role},
                            {"trust_id", flow->trustId}, {"expires_at", expiry},
                            {"proof", flow->proofs.value(approved)}});
        if (flow == m_in) {
            m_in.reset();
            emit review(true, flow->request, {});
        }
        flow->socket->close();
    }

    void accept()
    {
        auto socket = m_server->nextPendingConnection();
        if (!socket) {
            return;
        }
        const auto remote = socket->peerAddress();
        const auto path = socket->requestUrl().path();
        if (!LanSignalNode::isPrivateAddress(remote.toString()) ||
            !remote.isInSubnet(m_address, m_prefix) || socket->requestUrl().hasQuery() ||
            (path != "/v1/lan" && path != "/v1/realtime/signal") ||
            m_peers.size() >= kMaxSockets) {
            socket->abort();
            socket->deleteLater();
            return;
        }
        socket->setParent(m_server);
        socket->setMaxAllowedIncomingFrameSize(kMaxPayload);
        socket->setMaxAllowedIncomingMessageSize(kMaxPayload);
        m_peers.insert(socket, Peer{});
        connect(socket, &QWebSocket::disconnected, this, [this, socket] {
            const auto peer = m_peers.take(socket);
            if (m_in && m_in->socket == socket) {
                const auto id = m_in->request;
                m_in.reset();
                emit review(true, id, {});
            }
            if (!peer.id.isEmpty()) {
                m_routes.remove(peer.id);
                emit relay(m_generation, {{"type", "lanSignal"}, {"device_id", m_device},
                                          {"client_id", peer.id}, {"close", true}});
            }
            socket->deleteLater();
        });
        connect(socket, &QWebSocket::binaryMessageReceived, this,
                [socket] { socket->abort(); });
        connect(socket, &QWebSocket::textMessageReceived, this,
                [this, socket](const QString& text) { receive(socket, text); });
        auto timer = new QTimer(socket);
        timer->setInterval(2000);
        connect(timer, &QTimer::timeout, this, [this, socket] {
            const auto peer = m_peers.value(socket);
            if (m_in && m_in->socket == socket && m_in->deadline.hasExpired()) {
                reject(socket, "timeout");
            } else if (peer.expires.hasExpired() ||
                (peer.validUntil && peer.validUntil <= QDateTime::currentSecsSinceEpoch())) {
                socket->abort();
            }
        });
        timer->start();
        m_tickets.removeIf([](QHash<QString, Ticket>::iterator it) {
            return it.value().expires.hasExpired();
        });
        m_failures.removeIf([](QHash<QHostAddress, QDeadlineTimer>::iterator it) {
            return it.value().hasExpired();
        });
        if (path == "/v1/lan") {
            if (m_failures.contains(remote) || m_tickets.size() >= 64) {
                reject(socket, "busy");
                return;
            }
            m_peers[socket].nonce = randomHex();
            send(socket, {{"type", "lan_challenge"}, {"device_id", m_device},
                          {"approval", m_support && m_approve},
                          {"nonce", m_peers[socket].nonce}});
        }
    }

    void reject(QWebSocket* socket, const QString& error)
    {
        if (!socket) {
            return;
        }
        if ((error == "auth_failed" || error == "denied" || error == "timeout") &&
            m_failures.size() < 256) {
            m_failures.insert(socket->peerAddress(), QDeadlineTimer(5000));
        }
        if (m_in && m_in->socket == socket) {
            const auto id = m_in->request;
            m_in.reset();
            emit review(true, id, {});
        }
        send(socket, {{"type", "error"}, {"code", error}});
        socket->close(QWebSocketProtocol::CloseCodePolicyViolated);
    }

    void receive(QWebSocket* socket, const QString& text)
    {
        auto it = m_peers.find(socket);
        if (it == m_peers.end() || it->expires.hasExpired() ||
            (it->validUntil && it->validUntil <= QDateTime::currentSecsSinceEpoch()) ||
            socket->state() != QAbstractSocket::ConnectedState) {
            socket->abort();
            return;
        }
        const auto message = QJsonDocument::fromJson(text.toUtf8()).object();
        const auto type = message.value("type").toString();
        const auto ip = socket->peerAddress();
        if (!it->nonce.isEmpty()) {
            if (m_in && m_in->socket == socket) {
                continuePair(m_in, message);
                return;
            }
            if (type == "lan_pair") {
                beginPair(socket, message);
                return;
            }
            if (type == "lan_trust" || type == "lan_forget") {
                resumeTrust(socket, message, type == "lan_forget");
                return;
            }
            if (type != "lan_proof" ||
                !matches(proof(m_device, it->nonce, m_code), message.value("proof").toString().toLatin1())) {
                reject(socket, "auth_failed");
                return;
            }
            const auto id = randomHex();
            const auto token = "QDL1-" + id + "-" + randomHex();
            m_tickets.insert(token, Ticket{ip, m_code, "control", {}, 0});
            send(socket, {{"type", "lan_ready"}, {"device_id", m_device},
                          {"signal_token", token}, {"client_id", "qdl_client_" + id}});
            socket->close();
            return;
        }
        if (it->id.isEmpty()) {
            const auto ticket = message.value("signal_token").toString();
            const auto client = message.value("client_id").toString();
            const auto grant = m_tickets.constFind(ticket);
            if (type != "auth" || message.value("role") != "client" ||
                message.value("device_id") != m_device || grant == m_tickets.cend() ||
                grant->peer != ip || grant->expires.hasExpired() ||
                (grant->validUntil && grant->validUntil <= QDateTime::currentSecsSinceEpoch()) ||
                client != "qdl_client_" + ticket.mid(5, 32) || m_routes.contains(client)) {
                reject(socket, "auth_failed");
                return;
            }
            it->code = grant->code;
            it->role = grant->role;
            it->trustId = grant->trustId;
            it->validUntil = grant->validUntil;
            m_tickets.remove(ticket);
            it->id = client;
            it->expires = QDeadlineTimer(90000);
            m_routes.insert(client, socket);
            send(socket, {{"type", "auth_ok"}});
            return;
        }
        it->expires = QDeadlineTimer(90000);
        if (type == "ping") {
            send(socket, {{"type", "pong"}});
            return;
        }
        const auto payload = message.value("payload").toString();
        if (!type.isEmpty() || payload.isEmpty() || payload.size() > kMaxPayload ||
            payload.contains("<!")) {
            reject(socket, "protocol");
            return;
        }
        // The routing identity and verifier are generated here. The peer
        // cannot inject an invitation, choose a target or assert a grant.
        emit relay(m_generation, {{"type", "lanSignal"}, {"device_id", m_device},
                                  {"client_id", it->id}, {"payload", payload},
                                  {"grantRole", it->role},
                                  {"verifier", QString::fromLatin1(mac(m_device, m_device + it->code))}});
    }

    QWebSocketServer* m_server = nullptr;
    Flow m_in;
    Flow m_out;
    bool m_approve = false;
    bool m_support = false;
    std::atomic_bool m_shared = false;
    QWebSocket* m_check = nullptr;
    QHash<QWebSocket*, Peer> m_peers;
    QHash<QString, Ticket> m_tickets;
    QHash<QString, QJsonObject> m_grants;
    QHash<QString, QWebSocket*> m_routes;
    QHash<QHostAddress, QDeadlineTimer> m_failures;
    QHostAddress m_address;
    int m_prefix = 0;
    QString m_device;
    QString m_code;
    quint64 m_generation = 0;
};

LanSignalNode::LanSignalNode(QObject* parent)
    : QObject(parent), m_worker(new LanSignalWorker), m_thread(new QThread)
{
    QSettings settings;
    settings.beginGroup("lan");
    m_enabled = settings.value("enabled", false).toBool();
    m_lanOnly = settings.value("lanOnly", false).toBool();
    m_configuredLanOnly = m_lanOnly;
    m_address = settings.value("address").toString();
    m_port = settings.value("port", 53211).toInt();
    m_localId = settings.value("deviceId").toString();
    if (!validDevice(m_localId)) {
        m_localId = QString::number(QRandomGenerator::system()->bounded(100000000, 1000000000));
        settings.setValue("deviceId", m_localId);
    }
    m_retainCode = settings.value("retainCode", true).toBool();
    m_approvalEnabled = settings.value("approvalEnabled", false).toBool();
    m_vaultRevision = settings.value("credentialRevision").toString();
    m_worker->moveToThread(m_thread);
    connect(m_thread, &QThread::finished, m_worker, &QObject::deleteLater);
    connect(m_thread, &QThread::started, m_worker, &LanSignalWorker::restoreTrust);
    connect(m_worker, &LanSignalWorker::trustedChanged, this, [this](const QVariantList& rows) {
        m_trustedPeers = rows;
        emit changed();
    });
    connect(m_worker, &LanSignalWorker::interfaces, this, [this](const QStringList& addresses) {
        m_addresses = addresses;
        emit changed();
    });
    connect(m_worker, &LanSignalWorker::status, this,
            [this](quint64 generation, bool running, const QString& error) {
        if (generation == m_generation) {
            m_running = running;
            m_error = error;
            emit changed();
        }
    });
    connect(m_worker, &LanSignalWorker::relay, this,
            [this](quint64 generation, const QJsonObject& message) {
        if (generation == m_generation || message.value("close").toBool()) {
            emit hostMessage(message);
        }
    });
    connect(m_worker, &LanSignalWorker::verified, this,
            [this](const QString& id, const QString& code, const QString& token,
                   const QString& url, const QString& request, const QString& role) {
        if (request == m_request) {
            m_request.clear();
            m_outgoing.clear();
            m_verifiedRole = role;
            m_verifiedConnection.remember(id, request, {code, token, url}, kVerifiedHandoffMs);
            QTimer::singleShot(kVerifiedHandoffMs, Qt::PreciseTimer, this, [this, request] {
                m_verifiedConnection.clearIfCurrent(request);
            });
            emit changed();
            emit verified(id, code, token, url, request);
        }
    });
    connect(m_worker, &LanSignalWorker::notice, this, &LanSignalNode::notice);
    connect(m_worker, &LanSignalWorker::review, this,
            [this](bool inbound, const QString& id, const QVariantMap& state) {
        auto& current = inbound ? m_incoming : m_outgoing;
        if ((!inbound && m_request != id) ||
            (state.isEmpty() && current.value("id").toString() != id)) {
            return;
        }
        current = state;
        emit changed();
    });
    connect(m_worker, &LanSignalWorker::failed, this,
            [this](const QString& request, const QString& reason) {
        if (request == m_request) {
            m_request.clear();
            m_outgoing.clear();
            emit changed();
            emit verifyFailed(reason, request);
        }
    });
    m_thread->setObjectName("LanSignalNode");
    m_thread->start();
    refreshAddresses();
    if (m_enabled) {
        loadCode();
    }
}

LanSignalNode::~LanSignalNode()
{
    m_thread->quit();
    if (m_thread->wait(2000)) {
        delete m_thread;
    } else {
        connect(m_thread, &QThread::finished, m_thread, &QObject::deleteLater);
    }
}

bool LanSignalNode::isPrivateAddress(const QString& address)
{
    QHostAddress ip(address);
    if (ip.protocol() != QAbstractSocket::IPv4Protocol || ip.toString() != address) {
        return false;
    }
    const quint32 value = ip.toIPv4Address();
    return value == 0x7f000001 || (value >> 24) == 10 ||
           (value >> 20) == 0xac1 || (value >> 16) == 0xc0a8;
}

QString LanSignalNode::generateCode()
{
    return "QDL1-" + randomHex();
}

bool LanSignalNode::configure(bool enabled, bool lanOnly, const QString& address, int port)
{
    if (enabled && !isPrivateAddress(address)) {
        m_error = "invalid_address";
        emit changed();
        return false;
    }
    if (port < 1024 || port > 65535) {
        m_error = "invalid_port";
        emit changed();
        return false;
    }
    m_enabled = enabled;
    m_configuredLanOnly = enabled && lanOnly;
    m_address = address;
    m_port = port;
    QSettings settings;
    settings.beginGroup("lan");
    settings.setValue("enabled", m_enabled);
    settings.setValue("lanOnly", m_configuredLanOnly);
    settings.setValue("address", m_address);
    settings.setValue("port", m_port);
    if (enabled && !m_initializedCode) {
        loadCode();
    }
    updateListener();
    return true;
}

void LanSignalNode::setHost(const QString& deviceId, bool supported, bool approvalsSupported)
{
    m_hostId = deviceId;
    m_supported = supported;
    m_approvalsSupported = approvalsSupported;
    updateListener();
}

void LanSignalNode::setScreenShared(bool shared)
{
    m_worker->setScreenShared(shared);
}

void LanSignalNode::updateListener()
{
    const auto generation = ++m_generation;
    m_running = false;
    m_error.clear();
    const bool open = m_enabled && !m_hostId.isEmpty() && m_supported && !m_code.isEmpty();
    if (m_enabled && !m_hostId.isEmpty() && !m_supported) {
        m_error = "upgrade_required";
    }
    const QString id = open ? deviceId() : QString();
    QMetaObject::invokeMethod(m_worker, [worker = m_worker, generation, address = m_address,
                                        approval = m_approvalEnabled, support = m_approvalsSupported,
                                        port = m_port, id, code = open ? m_code : QString()] {
        worker->configureApproval(approval, support);
        worker->listen(generation, address, port, id, code);
    }, Qt::QueuedConnection);
    emit changed();
}

void LanSignalNode::rotateCode()
{
    m_initializedCode = true;
    m_code = generateCode();
    storeCode();
    updateListener();
}

void LanSignalNode::setRetainCode(bool retain)
{
    if (m_retainCode == retain) {
        return;
    }
    m_retainCode = retain;
    QSettings().setValue("lan/retainCode", retain);
    if (m_code.isEmpty()) {
        m_code = generateCode();
    }
    m_initializedCode = true;
    storeCode();
    updateListener();
}

void LanSignalNode::loadCode()
{
    m_initializedCode = true;
    if (!m_retainCode || !validCode("QDL1-" + m_vaultRevision)) {
        m_code = generateCode();
        storeCode();
        return;
    }
    // Do not bind a listener with a provisional key while the keychain is
    // locked. A rotation or opt-out invalidates this pending read immediately.
    const quint64 generation = ++m_vaultGeneration;
    auto watcher = new QFutureWatcher<QString>(this);
    connect(watcher, &QFutureWatcher<QString>::finished, this, [this, watcher, generation] {
        const auto saved = watcher->result();
        watcher->deleteLater();
        if (generation != m_vaultGeneration) {
            return;
        }
        if (validCode(saved)) {
            m_code = saved;
            m_volatileCode = false;
        } else {
            m_code = generateCode();
            storeCode();
        }
        updateListener();
    });
    watcher->setFuture(QtConcurrent::run([id = m_localId, revision = m_vaultRevision] {
        const auto item = access::readTrust(keyFor(id, revision));
        return item.value("id") == id ? item.value("secret").toString() : QString();
    }));
}

void LanSignalNode::storeCode()
{
    const quint64 generation = ++m_vaultGeneration;
    const auto previous = m_vaultRevision;
    // Rotate the lookup key before the credential write. Even if that write
    // fails, restarting must never fall back to the previous passcode.
    m_vaultRevision = m_retainCode ? randomHex() : QString();
    QSettings().setValue("lan/credentialRevision", m_vaultRevision);
    m_volatileCode = true;
    auto watcher = new QFutureWatcher<bool>(this);
    connect(watcher, &QFutureWatcher<bool>::finished, this, [this, watcher, generation] {
        const bool saved = watcher->result();
        watcher->deleteLater();
        if (generation == m_vaultGeneration) {
            m_volatileCode = !saved;
            emit changed();
        }
    });
    watcher->setFuture(QtConcurrent::run([id = m_localId, code = m_code, previous,
                                          revision = m_vaultRevision] {
        QSettings settings;
        settings.sync();
        if (!previous.isEmpty()) {
            access::forgetTrust(keyFor(id, previous));
        }
        if (revision.isEmpty() || settings.status() != QSettings::NoError ||
            settings.value("lan/credentialRevision").toString() != revision) {
            return false;
        }
        const auto key = keyFor(id, revision);
        if (!access::writeTrust(key, {{"id", id}, {"secret", code}})) {
            return false;
        }
        if (settings.value("lan/credentialRevision").toString() != revision) {
            access::forgetTrust(key);
            return false;
        }
        return true;
    }));
}

void LanSignalNode::refreshAddresses()
{
    QMetaObject::invokeMethod(m_worker, &LanSignalWorker::scan, Qt::QueuedConnection);
}

QString LanSignalNode::verify(const QString& address, int port, const QString& code)
{
    cancelVerification();
    m_request = randomHex();
    QMetaObject::invokeMethod(m_worker, [worker = m_worker, id = m_request, address, port, code] {
        worker->verify(id, address, port, code);
    }, Qt::QueuedConnection);
    return m_request;
}

LanSignalNode::VerifiedConnection LanSignalNode::takeVerifiedConnection(
    const QString& deviceId, const QString& requestId)
{
    return m_verifiedConnection.take(deviceId, requestId);
}

void LanSignalNode::cancelVerification()
{
    m_request.clear();
    m_verifiedConnection.clear();
    if (!m_outgoing.isEmpty()) {
        m_outgoing.clear();
        emit changed();
    }
    QMetaObject::invokeMethod(m_worker, &LanSignalWorker::cancel, Qt::QueuedConnection);
}

void LanSignalNode::setApprovalEnabled(bool enabled)
{
    m_approvalEnabled = enabled;
    QSettings().setValue("lan/approvalEnabled", enabled);
    QMetaObject::invokeMethod(m_worker, [worker = m_worker, enabled, support = m_approvalsSupported] {
        worker->configureApproval(enabled, support);
    }, Qt::QueuedConnection);
    emit changed();
}

QString LanSignalNode::requestApproval(const QString& address, int port,
                                        const QString& role, int days)
{
    cancelVerification();
    m_request = randomHex();
    QMetaObject::invokeMethod(m_worker, [worker = m_worker, id = m_request, address, port, role, days] {
        worker->request(id, address, port, role, days);
    }, Qt::QueuedConnection);
    return m_request;
}

bool LanSignalNode::confirmApproval(const QString& id, bool accepted)
{
    if (id.isEmpty() || (id != m_incoming.value("id").toString() &&
                         id != m_outgoing.value("id").toString())) {
        return false;
    }
    QMetaObject::invokeMethod(m_worker, [worker = m_worker, id, accepted] {
        worker->approve(id, accepted);
    }, Qt::QueuedConnection);
    return true;
}

QString LanSignalNode::verifyTrusted(const QString& id)
{
    cancelVerification();
    m_request = randomHex();
    QMetaObject::invokeMethod(m_worker, [worker = m_worker, id, request = m_request] {
        worker->trusted(id, request, false);
    }, Qt::QueuedConnection);
    return m_request;
}

void LanSignalNode::revokeTrust(const QString& id)
{
    QMetaObject::invokeMethod(m_worker, [worker = m_worker, id] {
        worker->trusted(id, {}, true);
    }, Qt::QueuedConnection);
}

void LanSignalNode::receiveHostMessage(const QJsonObject& message)
{
    if (m_running) {
        QMetaObject::invokeMethod(m_worker, [worker = m_worker, message] {
            worker->forward(message);
        }, Qt::QueuedConnection);
    }
}

} // namespace quickdesk

#include "LanSignalNode.moc"
