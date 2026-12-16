// Copyright 2026 QuickDesk Authors

#include "LanSignalNode.h"
#include "AccessVault.h"

#include <QDeadlineTimer>
#include <QFutureWatcher>
#include <QHostAddress>
#include <QJsonDocument>
#include <QMessageAuthenticationCode>
#include <QNetworkInterface>
#include <QNetworkProxy>
#include <QRandomGenerator>
#include <QRegularExpression>
#include <QSettings>
#include <QThread>
#include <QTimer>
#include <QWebSocket>
#include <QWebSocketServer>
#include <QtConcurrentRun>

namespace quickdesk {
namespace {

constexpr int kTimeoutMs = 8000;
constexpr int kMaxSockets = 32;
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
                emit verified(device, code, token, url, request);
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
                  const QString& url, const QString& request);
    void failed(const QString& request, const QString& reason);

private:
    struct Peer {
        QString nonce;
        QString id;
        QDeadlineTimer expires{kTimeoutMs};
    };
    struct Ticket {
        QHostAddress peer;
        QDeadlineTimer expires{15000};
    };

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
            if (m_peers.value(socket).expires.hasExpired()) {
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
                          {"nonce", m_peers[socket].nonce}});
        }
    }

    void reject(QWebSocket* socket, const QString& error)
    {
        send(socket, {{"type", "error"}, {"code", error}});
        socket->close(QWebSocketProtocol::CloseCodePolicyViolated);
    }

    void receive(QWebSocket* socket, const QString& text)
    {
        auto it = m_peers.find(socket);
        if (it == m_peers.end() || it->expires.hasExpired() ||
            socket->state() != QAbstractSocket::ConnectedState) {
            socket->abort();
            return;
        }
        const auto message = QJsonDocument::fromJson(text.toUtf8()).object();
        const auto type = message.value("type").toString();
        const auto ip = socket->peerAddress();
        if (!it->nonce.isEmpty()) {
            if (type != "lan_proof" ||
                !matches(proof(m_device, it->nonce, m_code), message.value("proof").toString().toLatin1())) {
                if (m_failures.size() < 256) {
                    m_failures.insert(ip, QDeadlineTimer(3000));
                }
                reject(socket, "auth_failed");
                return;
            }
            const auto id = randomHex();
            const auto token = "QDL1-" + id + "-" + randomHex();
            m_tickets.insert(token, Ticket{ip});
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
                client != "qdl_client_" + ticket.mid(5, 32) || m_routes.contains(client)) {
                reject(socket, "auth_failed");
                return;
            }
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
                                  {"verifier", QString::fromLatin1(mac(m_device, m_device + m_code))}});
    }

    QWebSocketServer* m_server = nullptr;
    QWebSocket* m_check = nullptr;
    QHash<QWebSocket*, Peer> m_peers;
    QHash<QString, Ticket> m_tickets;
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
    m_vaultRevision = settings.value("credentialRevision").toString();
    m_worker->moveToThread(m_thread);
    connect(m_thread, &QThread::finished, m_worker, &QObject::deleteLater);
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
                   const QString& url, const QString& request) {
        if (request == m_request) {
            m_request.clear();
            emit verified(id, code, token, url, request);
        }
    });
    connect(m_worker, &LanSignalWorker::failed, this,
            [this](const QString& request, const QString& reason) {
        if (request == m_request) {
            m_request.clear();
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

void LanSignalNode::setHost(const QString& deviceId, bool supported)
{
    m_hostId = deviceId;
    m_supported = supported;
    updateListener();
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
                                        port = m_port, id, code = open ? m_code : QString()] {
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
    m_request = randomHex();
    QMetaObject::invokeMethod(m_worker, [worker = m_worker, id = m_request, address, port, code] {
        worker->verify(id, address, port, code);
    }, Qt::QueuedConnection);
    return m_request;
}

void LanSignalNode::cancelVerification()
{
    m_request.clear();
    QMetaObject::invokeMethod(m_worker, &LanSignalWorker::cancel, Qt::QueuedConnection);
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
