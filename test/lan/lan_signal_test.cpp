// Copyright 2026 QuickDesk Authors
#include "LanSignalNode.h"
#include "AccessVault.h"

#include <QJsonDocument>
#include <QNetworkProxy>
#include <QMutex>
#include <QProcess>
#include <QSettings>
#include <QSignalSpy>
#include <QTcpServer>
#include <QTemporaryDir>
#include <QThreadPool>
#include <QWebSocket>
#include <QtEndian>
#include <QtTest>
#include <atomic>

using quickdesk::LanSignalNode;

// An isolated credential backend keeps this test off the user's real
// Credential Manager / Keychain and permits deterministic write failures.
namespace quickdesk::access {
QMutex mutex;
QHash<QString, QJsonObject> items;
std::atomic_bool denyWrites = false;
std::atomic_bool onGuiThread = false;

QString vaultKey(const QString& server, uint account, const QString& device)
{
    if (QThread::currentThread() == qApp->thread()) {
        onGuiThread = true;
    }
    return server + QString::number(account) + device;
}

QJsonObject readTrust(const QString& key)
{
    QMutexLocker lock(&mutex);
    return items.value(key);
}

bool writeTrust(const QString& key, const QJsonObject& item)
{
    QMutexLocker lock(&mutex);
    if (denyWrites) {
        return false;
    }
    items.insert(key, item);
    return true;
}

bool forgetTrust(const QString& key)
{
    QMutexLocker lock(&mutex);
    items.remove(key);
    return true;
}
} // namespace quickdesk::access

class LanSignalTest final : public QObject {
    Q_OBJECT

private:
    QTemporaryDir m_dir;

    static void write(QWebSocket& socket, const QJsonObject& message)
    {
        socket.sendTextMessage(QString::fromUtf8(QJsonDocument(message).toJson(QJsonDocument::Compact)));
    }

    static int freePort()
    {
        QTcpServer server;
        return server.listen(QHostAddress::LocalHost, 0) ? server.serverPort() : 0;
    }

    static void sendNative(QProcess& client, const QJsonObject& message)
    {
        const QByteArray body = QJsonDocument(message).toJson(QJsonDocument::Compact);
        QByteArray prefix(4, Qt::Uninitialized);
        qToLittleEndian<quint32>(body.size(), prefix.data());
        client.write(prefix + body);
    }

private slots:
    void initTestCase()
    {
        QVERIFY(m_dir.isValid());
        QCoreApplication::setOrganizationName("QuickDeskTests");
        QCoreApplication::setApplicationName("LanSignal");
        QSettings::setDefaultFormat(QSettings::IniFormat);
        QSettings::setPath(QSettings::IniFormat, QSettings::UserScope, m_dir.path());
        QSettings::setPath(QSettings::IniFormat, QSettings::SystemScope, m_dir.path());
    }

    void init()
    {
        QSettings().clear();
    }

    void rejectsPublicAndAmbiguousAddresses()
    {
        for (const auto& ip : {"0.0.0.0", "localhost", "192.168.1.1:80", "1.2.3.4",
                               "172.32.0.1", "169.254.1.2", "10.0.0.1/8", "127.1", "::1"}) {
            QVERIFY(!LanSignalNode::isPrivateAddress(ip));
        }
        for (const auto& ip : {"127.0.0.1", "10.0.1.2", "172.31.1.1", "192.168.0.3"}) {
            QVERIFY(LanSignalNode::isPrivateAddress(ip));
        }
        LanSignalNode node;
        QVERIFY(!node.enabled());
        QVERIFY(!node.configure(true, false, "0.0.0.0", 53211));
        QVERIFY(!node.configure(true, false, "127.0.0.1", 443));
        QVERIFY(!node.running());
        QSignalSpy failed(&node, &LanSignalNode::verifyFailed);
        const auto first = node.verify("127.0.0.1", 53211, "short");
        const auto last = node.verify("1.2.3.4", 53211, node.accessCode());
        QVERIFY(first != last);
        QTRY_COMPARE(failed.size(), 1);
        QCOMPARE(failed.first().at(1).toString(), last);
        QCOMPARE(failed.first().at(0).toString(), "invalid_address");
    }

    void offlineRequiresRestartAndPersistsOnlyInVault()
    {
        QString oldCode;
        {
            LanSignalNode node;
            QVERIFY(node.configure(true, true, "127.0.0.1", freePort()));
            QTRY_VERIFY(!node.volatileCode());
            oldCode = node.accessCode();
            QVERIFY(!node.lanOnly());
            QVERIFY(node.restartRequired());
        }
        LanSignalNode next;
        QVERIFY(next.lanOnly());
        QVERIFY(!next.restartRequired());
        QCOMPARE(next.deviceId().size(), 9);
        QTRY_COMPARE(oldCode, next.accessCode());
        QVERIFY(!quickdesk::access::onGuiThread);
        QSettings settings;
        for (const auto& key : settings.allKeys()) {
            QVERIFY(!settings.value(key).toString().contains("QDL1-"));
        }
    }

    void failedRotationCannotRevivePreviousKey()
    {
        QString previous;
        {
            LanSignalNode node;
            QVERIFY(node.configure(true, false, "127.0.0.1", freePort()));
            QTRY_VERIFY(!node.volatileCode());
            previous = node.accessCode();
            quickdesk::access::denyWrites = true;
            node.rotateCode();
            QVERIFY(node.volatileCode());
            QVERIFY(previous != node.accessCode());
            QThreadPool::globalInstance()->waitForDone(3000);
            quickdesk::access::denyWrites = false;
        }
        LanSignalNode replacement;
        QTRY_VERIFY(!replacement.volatileCode());
        QVERIFY(previous != replacement.accessCode());
        replacement.setRetainCode(false);
        QVERIFY(replacement.volatileCode());
        QTRY_VERIFY(QSettings().value("lan/credentialRevision").toString().isEmpty());
    }

    void authenticatedRelayUsesOneTimeTickets()
    {
        LanSignalNode node;
        const int port = freePort();
        QVERIFY(node.configure(true, false, "127.0.0.1", port));
        node.setHost("123456789", true);
        QTRY_VERIFY(node.running());
        QSignalSpy acquired(&node, &LanSignalNode::verified);
        QSignalSpy relayed(&node, &LanSignalNode::hostMessage);
        const auto request = node.verify("127.0.0.1", port, node.accessCode());
        QTRY_COMPARE(acquired.size(), 1);
        const auto result = acquired.takeFirst();
        QCOMPARE(result.at(4).toString(), request);
        QCOMPARE(result.at(0).toString(), node.deviceId());
        const auto token = result.at(2).toString();
        QCOMPARE(token.size(), 70);
        const auto id = "qdl_client_" + token.mid(5, 32);
        const auto url = QUrl(result.at(3).toString() + "/v1/realtime/signal");
        const QJsonObject auth{{"type", "auth"}, {"role", "client"}, {"device_id", node.deviceId()},
                               {"client_id", id}, {"signal_token", token}};
        QWebSocket socket;
        socket.setProxy(QNetworkProxy::NoProxy);
        QSignalSpy replies(&socket, &QWebSocket::textMessageReceived);
        socket.open(url);
        QTRY_COMPARE(socket.state(), QAbstractSocket::ConnectedState);
        write(socket, auth);
        QTRY_COMPARE(replies.size(), 1);
        QVERIFY(replies.takeFirst().at(0).toString().contains("auth_ok"));
        QWebSocket other;
        other.setProxy(QNetworkProxy::NoProxy);
        other.open(url);
        QTRY_COMPARE(other.state(), QAbstractSocket::ConnectedState);
        write(other, auth);
        QTRY_COMPARE(other.state(), QAbstractSocket::UnconnectedState);
        write(socket, {{"client_id", "spoof"}, {"payload", "<iq/>"}, {"verifier", "spoof"}});
        QTRY_COMPARE(relayed.size(), 1);
        const auto frame = relayed.takeFirst().at(0).toJsonObject();
        QCOMPARE(frame.value("client_id").toString(), id);
        QCOMPARE(frame.value("verifier").toString().size(), 64);
        QVERIFY(!QJsonDocument(frame).toJson().contains(node.accessCode().toUtf8()));
        node.receiveHostMessage({{"client_id", id}, {"device_id", node.deviceId()}, {"payload", "<reply/>"}});
        QTRY_COMPARE(replies.size(), 1);
        QVERIFY(replies.first().at(0).toString().contains("<reply/>"));
        const auto before = node.accessCode();
        node.rotateCode();
        QTRY_COMPARE(socket.state(), QAbstractSocket::UnconnectedState);
        QTRY_VERIFY(node.running());
        QTRY_COMPARE(relayed.size(), 1);
        QVERIFY(relayed.first().at(0).toJsonObject().value("close").toBool());
        QSignalSpy failed(&node, &LanSignalNode::verifyFailed);
        node.verify("127.0.0.1", port, before);
        QTRY_COMPARE(failed.size(), 1);
        QCOMPARE(failed.first().at(0).toString(), "auth_failed");
    }

    void nativeClientUsesLocalV1WithoutDeviceRegistration()
    {
        const auto executable = qEnvironmentVariable("QD_LAN_TEST_CLIENT");
        if (executable.isEmpty()) {
            QSKIP("Set QD_LAN_TEST_CLIENT to test a compiled helper against the mock host");
        }
        LanSignalNode node;
        const int port = freePort();
        QVERIFY(node.configure(true, false, "127.0.0.1", port));
        node.setHost("123456789", true);
        QTRY_VERIFY(node.running());
        QSignalSpy acquired(&node, &LanSignalNode::verified);
        QSignalSpy relay(&node, &LanSignalNode::hostMessage);
        node.verify("127.0.0.1", port, node.accessCode());
        QTRY_COMPARE(acquired.size(), 1);
        const auto result = acquired.first();
        const auto token = result.at(2).toString();
        QProcess client;
        client.setWorkingDirectory(m_dir.path());
        client.start(executable, {"--log-dir=" + m_dir.path()});
        QVERIFY(client.waitForStarted(5000));
        sendNative(client, {{"type", "hello"}, {"protocol_version", 3}});
        sendNative(client, {{"type", "connectToHost"}, {"connectionId", "test_lan"},
                            {"deviceId", node.deviceId()}, {"serverUrl", result.at(3).toString()},
                            {"accessCode", node.accessCode()}, {"signalToken", token},
                            {"sessionRole", "view"}});
        // The test stops on the auth-only Jingle offer. No host is connected,
        // no real screen is captured, and no input is forwarded.
        QTRY_VERIFY_WITH_TIMEOUT(!relay.isEmpty() || client.state() == QProcess::NotRunning, 10000);
        const auto log = client.readAllStandardError();
        QVERIFY(!log.contains(token.toUtf8()));
        QVERIFY(!log.contains(node.accessCode().toUtf8()));
        QVERIFY(!relay.isEmpty());
        const auto frame = relay.first().at(0).toJsonObject();
        QCOMPARE(frame.value("client_id").toString(), "qdl_client_" + token.mid(5, 32));
        const auto xml = frame.value("payload").toString();
        QVERIFY(xml.contains("session-initiate"));
        QVERIFY(xml.contains(node.deviceId() + "@quickdesk.local/chromoting_ftl_" +
                             frame.value("client_id").toString()));
        QVERIFY(xml.contains(node.deviceId() + "@quickdesk.local/chromoting_ftl_quickdesk_host"));
        QVERIFY(!xml.contains(node.accessCode()));
        sendNative(client, {{"type", "disconnectAll"}});
        client.closeWriteChannel();
        if (!client.waitForFinished(5000)) {
            client.kill();
            client.waitForFinished();
        }
    }
};

QTEST_GUILESS_MAIN(LanSignalTest)
#include "lan_signal_test.moc"
