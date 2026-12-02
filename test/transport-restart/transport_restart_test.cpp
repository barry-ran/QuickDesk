// Copyright 2026 QuickDesk Authors
// Exercises the actual native-messaging framing without any real core or session.
#include "ClientManager.h"
#include "NativeMessaging.h"
#include "core/localconfigcenter.h"
#include "infra/env/applicationcontext.h"

#include <QCoreApplication>
#include <QElapsedTimer>
#include <QJsonDocument>
#include <QLocalServer>
#include <QLocalSocket>
#include <QSignalSpy>
#include <QStandardPaths>
#include <QTemporaryDir>
#include <QtTest>
#include <memory>

using quickdesk::ClientManager;
using quickdesk::NativeMessaging;
using quickdesk::RtcStatus;

namespace {
QByteArray framed(const QJsonObject& object)
{
    const auto json = QJsonDocument(object).toJson(QJsonDocument::Compact);
    const auto length = static_cast<quint32>(json.size());
    QByteArray result;
    for (int shift = 0; shift < 32; shift += 8) result.append(char((length >> shift) & 255));
    return result + json;
}

class FakeNativePeer {
public:
    bool open()
    {
        if (!directory.isValid() || !server.listen(directory.filePath("native"))) return false;
        readSocket.connectToServer(server.fullServerName());
        if (!readSocket.waitForConnected(1000) || !server.waitForNewConnection(1000)) return false;
        peerWriter.reset(server.nextPendingConnection());
        writeSocket.connectToServer(server.fullServerName());
        if (!writeSocket.waitForConnected(1000) || !server.waitForNewConnection(1000)) return false;
        peerReader.reset(server.nextPendingConnection());
        return peerWriter && peerReader;
    }

    void send(const QJsonObject& message)
    {
        peerWriter->write(framed(message));
        peerWriter->flush();
    }

    QJsonObject take(int timeoutMs = 1000)
    {
        QElapsedTimer clock;
        clock.start();
        do {
            QCoreApplication::processEvents();
            buffer += peerReader->readAll();
            if (buffer.size() >= 4) {
                quint32 length = 0;
                for (int i = 0; i != 4; ++i) length |= quint32(quint8(buffer[i])) << (8 * i);
                if (buffer.size() >= static_cast<qsizetype>(length) + 4) {
                    const auto json = buffer.mid(4, length);
                    buffer.remove(0, length + 4);
                    return QJsonDocument::fromJson(json).object();
                }
            }
            if (clock.elapsed() < timeoutMs) QTest::qWait(1);
        } while (clock.elapsed() < timeoutMs);
        return {};
    }

    QTemporaryDir directory;
    QLocalServer server;
    QLocalSocket readSocket;
    QLocalSocket writeSocket;
    std::unique_ptr<QLocalSocket> peerWriter;
    std::unique_ptr<QLocalSocket> peerReader;
    QByteArray buffer;
};
} // namespace

class TransportRestartTest : public QObject {
    Q_OBJECT
private slots:
    void initTestCase()
    {
        QVERIFY(configDirectory.isValid());
        QStandardPaths::setTestModeEnabled(true);
        qputenv("XDG_DATA_HOME", configDirectory.path().toUtf8());
        QCoreApplication::setApplicationName("QuickDeskRestartContractTests");
        QVERIFY(infra::ApplicationContext::instance().init());
        QVERIFY(core::LocalConfigCenter::instance().init());
    }

    void init()
    {
        peer = std::make_unique<FakeNativePeer>();
        QVERIFY(peer->open());
        messaging = std::make_unique<NativeMessaging>(&peer->readSocket, &peer->writeSocket);
        manager = std::make_unique<ClientManager>();
        manager->setMessaging(messaging.get());
        results = std::make_unique<QSignalSpy>(manager.get(), &ClientManager::transportRestartResult);
        errors = std::make_unique<QSignalSpy>(manager.get(), &ClientManager::errorOccurred);
    }

    void cleanup()
    {
        manager.reset();
        messaging.reset();
        peer.reset();
        results.reset();
        errors.reset();
    }

    void oldCoreNeverReceivesUnknownRestart()
    {
        const auto connection = connectDevice("device-a");
        QVERIFY(!connection.isEmpty());
        peer->send({{"type", "helloResponse"}, {"version", "legacy"}});
        QCoreApplication::processEvents();
        QVERIFY(!manager->iceRestartSupported());
        QVERIFY(!manager->sdpRestartSupported());
        QVERIFY(manager->requestIceRestart("device-a").isEmpty());
        QCOMPARE(results->count(), 1);
        QCOMPARE(result().value("errorCode").toString(), "UNSUPPORTED");
        QCOMPARE(result().value("sent").toBool(), false);
        QVERIFY(peer->take(30).isEmpty());
        QCOMPARE(errors->count(), 0);
        QCOMPARE(manager->getConnectionRtcState("device-a"), RtcStatus::Connected);
    }

    void capabilityFlagsRequireBooleanAndResetWhenMissing()
    {
        peer->send({{"type", "helloResponse"}, {"requestIceRestartSupported", "true"},
                    {"requestSdpRestartSupported", 1}});
        QCoreApplication::processEvents();
        QVERIFY(!manager->iceRestartSupported());
        QVERIFY(!manager->sdpRestartSupported());
        advertise();
        QVERIFY(manager->iceRestartSupported());
        QVERIFY(manager->sdpRestartSupported());
        peer->send({{"type", "helloResponse"}});
        QTRY_VERIFY(!manager->iceRestartSupported());
        QVERIFY(!manager->sdpRestartSupported());
    }

    void acceptedOnlyMeansForwardedAndDuplicateIsIgnored()
    {
        const auto connection = connectDevice("device-a");
        advertise();
        const auto request = manager->requestIceRestart("device-a");
        QVERIFY(!request.isEmpty());
        QVERIFY(manager->isTransportRestartPending("device-a"));
        const auto wire = peer->take();
        QCOMPARE(wire.size(), 3);
        QCOMPARE(wire.value("type").toString(), "requestIceRestart");
        QCOMPARE(wire.value("connectionId").toString(), connection);
        QCOMPARE(wire.value("requestId").toString(), request);
        const auto response = accepted(request, connection, "ice");
        peer->send(response);
        QTRY_COMPARE(results->count(), 1);
        QCOMPARE(result().value("status").toString(), "requested");
        QCOMPARE(result().value("accepted").toBool(), true);
        QCOMPARE(result().value("hostAcknowledged").toBool(), false);
        QVERIFY(!result().contains("success"));
        QVERIFY(!result().contains("repaired"));
        QVERIFY(!manager->isTransportRestartPending("device-a"));
        peer->send(response);
        QTest::qWait(10);
        QCOMPARE(results->count(), 1);
        QCOMPARE(errors->count(), 0);
    }

    void sdpRejectionDoesNotFailSession()
    {
        const auto connection = connectDevice("device-a");
        advertise();
        const auto request = manager->requestSdpRestart("device-a");
        QCOMPARE(peer->take().value("type").toString(), "requestSdpRestart");
        auto response = accepted(request, connection, "sdp");
        response["accepted"] = false;
        response["transportReady"] = false;
        response["status"] = "rejected";
        response["errorCode"] = "NOT_READY";
        peer->send(response);
        QTRY_COMPARE(results->count(), 1);
        QCOMPARE(result().value("accepted").toBool(), false);
        QCOMPARE(result().value("errorCode").toString(), "NOT_READY");
        QCOMPARE(manager->getConnectionRtcState("device-a"), RtcStatus::Connected);
        QCOMPARE(errors->count(), 0);
    }

    void correlationsAndOtherSessionsStaySeparate()
    {
        const auto a = connectDevice("device-a");
        const auto b = connectDevice("device-b");
        advertise();
        const auto first = manager->requestIceRestart("device-a");
        const auto second = manager->requestSdpRestart("device-b");
        QVERIFY(!peer->take().isEmpty());
        QVERIFY(!peer->take().isEmpty());
        peer->send(accepted(first, b, "ice"));
        peer->send(accepted(first, a, "sdp"));
        peer->send(accepted("unknown-request", a, "ice"));
        QTest::qWait(10);
        QCOMPARE(results->count(), 0);
        QVERIFY(manager->isTransportRestartPending("device-a"));
        QVERIFY(manager->isTransportRestartPending("device-b"));
        peer->send(accepted(first, a, "ice"));
        QTRY_COMPARE(results->count(), 1);
        QCOMPARE(results->at(0).at(0).toString(), "device-a");
        QVERIFY(manager->isTransportRestartPending("device-b"));
        peer->send(accepted(second, b, "sdp"));
        QTRY_COMPARE(results->count(), 2);
        QCOMPARE(results->at(1).at(0).toString(), "device-b");
    }

    void repeatedClickIsRefusedWithoutReplacingPending()
    {
        connectDevice("device-a");
        advertise();
        const auto first = manager->requestIceRestart("device-a");
        QVERIFY(!first.isEmpty());
        QVERIFY(!peer->take().isEmpty());
        QVERIFY(manager->requestSdpRestart("device-a").isEmpty());
        QCOMPARE(results->count(), 1);
        QCOMPARE(result().value("errorCode").toString(), "BUSY");
        QVERIFY(manager->isTransportRestartPending("device-a"));
        QVERIFY(peer->take(30).isEmpty());
        QCOMPARE(errors->count(), 0);
    }

    void absentResponseTimesOutAndLateResponseIsIgnored()
    {
        const auto connection = connectDevice("device-a");
        advertise();
        const auto request = manager->requestIceRestart("device-a");
        QVERIFY(!peer->take().isEmpty());
        QTRY_COMPARE_WITH_TIMEOUT(results->count(), 1, 6500);
        QCOMPARE(result().value("status").toString(), "timeout");
        QCOMPARE(result().value("errorCode").toString(), "TIMEOUT");
        QVERIFY(!manager->isTransportRestartPending("device-a"));
        peer->send(accepted(request, connection, "ice"));
        QTest::qWait(10);
        QCOMPARE(results->count(), 1);
        QCOMPARE(errors->count(), 0);
        QCOMPARE(manager->getConnectionRtcState("device-a"), RtcStatus::Connected);
    }

    void terminalSessionCancelsAndOldReplyCannotCompleteReconnect()
    {
        const auto oldConnection = connectDevice("device-a");
        advertise();
        const auto oldRequest = manager->requestIceRestart("device-a");
        QVERIFY(!peer->take().isEmpty());
        manager->disconnectFromHost("device-a");
        QCOMPARE(results->count(), 1);
        QCOMPARE(result().value("status").toString(), "cancelled");
        QCOMPARE(result().value("errorCode").toString(), "SESSION_ENDED");
        QCOMPARE(peer->take().value("type").toString(), "disconnectFromHost");
        const auto newConnection = connectDevice("device-a");
        QVERIFY(oldConnection != newConnection);
        const auto newRequest = manager->requestIceRestart("device-a");
        QVERIFY(!peer->take().isEmpty());
        peer->send(accepted(oldRequest, oldConnection, "ice"));
        QTest::qWait(10);
        QCOMPARE(results->count(), 1);
        QVERIFY(manager->isTransportRestartPending("device-a"));
        peer->send(accepted(newRequest, newConnection, "ice"));
        QTRY_COMPARE(results->count(), 2);
        QCOMPARE(result(1).value("requestId").toString(), newRequest);
    }

    void connectionListGenerationChangeCancels()
    {
        connectDevice("device-a");
        advertise();
        manager->requestIceRestart("device-a");
        QVERIFY(!peer->take().isEmpty());
        peer->send({{"type", "connectionListChanged"},
                    {"connections", QJsonArray{QJsonObject{{"deviceId", "device-a"},
                        {"connectionId", "replacement"}, {"state", "connected"}}}}});
        QTRY_COMPARE(results->count(), 1);
        QCOMPARE(result().value("status").toString(), "cancelled");
        QCOMPARE(result().value("errorCode").toString(), "SESSION_CHANGED");
        QVERIFY(!manager->isTransportRestartPending("device-a"));
    }

    void messagingResetCancelsAndRevokesCapabilities()
    {
        connectDevice("device-a");
        advertise();
        manager->requestIceRestart("device-a");
        QVERIFY(!peer->take().isEmpty());
        manager->setMessaging(nullptr);
        QCOMPARE(results->count(), 1);
        QCOMPARE(result().value("errorCode").toString(), "MESSAGING_RESET");
        QVERIFY(!manager->iceRestartSupported());
        QVERIFY(!manager->sdpRestartSupported());
        QVERIFY(!manager->isTransportRestartPending("device-a"));
        manager->setMessaging(messaging.get());
        QVERIFY(manager->requestIceRestart("device-a").isEmpty());
        QCOMPARE(result(1).value("errorCode").toString(), "UNSUPPORTED");
        QCOMPARE(errors->count(), 0);
    }

    void nativeObjectDestructionCancelsAndRevokesCapabilities()
    {
        connectDevice("device-a");
        advertise();
        manager->requestIceRestart("device-a");
        QVERIFY(!peer->take().isEmpty());
        messaging.reset();
        QCOMPARE(results->count(), 1);
        QCOMPARE(result().value("errorCode").toString(), "MESSAGING_RESET");
        QVERIFY(!manager->iceRestartSupported());
        QVERIFY(!manager->isTransportRestartPending("device-a"));
    }

    void removedCapabilitiesCancelPendingRequest()
    {
        connectDevice("device-a");
        advertise();
        manager->requestIceRestart("device-a");
        QVERIFY(!peer->take().isEmpty());
        peer->send({{"type", "helloResponse"}});
        QTRY_COMPARE(results->count(), 1);
        QCOMPARE(result().value("errorCode").toString(), "UNSUPPORTED");
        QCOMPARE(errors->count(), 0);
    }

    void malformedCorrelatedResponseCannotClaimHostAcknowledgement()
    {
        const auto connection = connectDevice("device-a");
        advertise();
        const auto request = manager->requestIceRestart("device-a");
        QVERIFY(!peer->take().isEmpty());
        auto response = accepted(request, connection, "ice");
        response["hostAcknowledged"] = true;
        peer->send(response);
        QTRY_COMPARE(results->count(), 1);
        QCOMPARE(result().value("accepted").toBool(), false);
        QCOMPARE(result().value("errorCode").toString(), "INVALID_RESPONSE");
        QCOMPARE(errors->count(), 0);
    }

    void changedRtcStateCannotClaimAcceptance()
    {
        const auto connection = connectDevice("device-a");
        advertise();
        const auto request = manager->requestIceRestart("device-a");
        QVERIFY(!peer->take().isEmpty());
        peer->send({{"type", "connectionStateChanged"}, {"connectionId", connection},
                    {"state", "connecting"}});
        peer->send(accepted(request, connection, "ice"));
        QTRY_COMPARE(results->count(), 1);
        QCOMPARE(result().value("status").toString(), "cancelled");
        QCOMPARE(result().value("errorCode").toString(), "SESSION_CHANGED");
    }

    void statsKeepMissingInvalidAndMeasuredZeroDistinct()
    {
        const auto connection = connectDevice("device-a");
        QSignalSpy stats(manager.get(), &ClientManager::performanceStatsUpdated);
        peer->send({{"type", "performanceStatsUpdate"}, {"connectionId", connection},
                    {"captureMs", 12.5}, {"encodeMs", 0}, {"networkDelayMs", QJsonValue::Null},
                    {"decodeMs", "5"}, {"paintMs", -1}, {"frameRate", 30}});
        QTRY_COMPARE(stats.count(), 1);
        const auto values = stats.at(0).at(1).toMap();
        QCOMPARE(values.value("captureMs").toDouble(), 12.5);
        QVERIFY(values.contains("encodeMs"));
        QCOMPARE(values.value("encodeMs").toDouble(), 0.0);
        QCOMPARE(values.value("frameRate").toDouble(), 30.0);
        for (const auto* key : {"networkDelayMs", "decodeMs", "paintMs", "totalLatencyMs",
                               "inputRoundtripMs", "bandwidthKbps", "packetRate"}) {
            QVERIFY2(!values.contains(key), key);
        }
        peer->send({{"type", "performanceStatsUpdate"}, {"connectionId", connection},
                    {"encodeMs", 15}});
        QTRY_COMPARE(stats.count(), 2);
        const auto next = stats.at(1).at(1).toMap();
        QVERIFY(!next.contains("captureMs"));
        QCOMPARE(next.value("encodeMs").toDouble(), 15.0);
    }

private:
    QString connectDevice(const QString& device)
    {
        const auto returned = manager->connectToHost(device, "test-only-code", "test-only-token",
                                                      "ws://not-used.invalid");
        if (returned != device) return {};
        const auto request = peer->take();
        if (request.value("type") != "connectToHost") return {};
        const auto connection = request.value("connectionId").toString();
        peer->send({{"type", "connectionStateChanged"}, {"connectionId", connection},
                    {"state", "connected"}});
        QElapsedTimer clock;
        clock.start();
        while (manager->getConnectionRtcState(device) != RtcStatus::Connected && clock.elapsed() < 1000) {
            QCoreApplication::processEvents();
            QTest::qWait(1);
        }
        return manager->getConnectionRtcState(device) == RtcStatus::Connected ? connection : QString();
    }

    void advertise()
    {
        peer->send({{"type", "helloResponse"}, {"version", "test"},
                    {"requestIceRestartSupported", true}, {"requestSdpRestartSupported", true}});
        QTRY_VERIFY(manager->iceRestartSupported() && manager->sdpRestartSupported());
    }

    static QJsonObject accepted(const QString& request, const QString& connection,
                                const QString& type)
    {
        return {{"type", "transportRestartResponse"}, {"requestId", request},
                {"connectionId", connection}, {"restartType", type},
                {"accepted", true}, {"hostAcknowledged", false},
                {"transportReady", true}, {"status", "requested"}};
    }

    QVariantMap result(int index = 0) const { return results->at(index).at(1).toMap(); }

    QTemporaryDir configDirectory;
    std::unique_ptr<FakeNativePeer> peer;
    std::unique_ptr<NativeMessaging> messaging;
    std::unique_ptr<ClientManager> manager;
    std::unique_ptr<QSignalSpy> results;
    std::unique_ptr<QSignalSpy> errors;
};

QTEST_GUILESS_MAIN(TransportRestartTest)
#include "transport_restart_test.moc"
