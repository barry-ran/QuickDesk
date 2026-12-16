"""Offscreen checks for the screen-wall stream budget and frame freshness."""
from pathlib import Path

from PySide6.QtCore import Property, QSize, QUrl, Signal, Slot
from PySide6.QtGui import QGuiApplication
from PySide6.QtQml import QQmlComponent, QQmlEngine, qmlRegisterType
from PySide6.QtTest import QTest

import screen_wall_smoke as wall


class Streams(wall.FakeClientManager):
    performanceStatsUpdated = Signal(str, "QVariantMap")
    wallPreviewAvailableChanged = Signal()
    wallPreviewAckChanged = Signal(str, int, int)
    wallPreviewAvailable = Property(bool, lambda self: self.available, notify=wallPreviewAvailableChanged)
    available = False

    @Slot(str, result=bool)
    def wallPreviewSupported(self, device):
        return device == "A"

    @Slot(str, bool, int, int, int, int, result=bool)
    def setWallPreview(self, device, enabled, fps, bps, width, height):
        self.plans.append((device, enabled, fps, bps, width, height))
        return self.available

    def __init__(self):
        super().__init__()
        self.requests = []
        self.plans = []

    @Slot(str, int)
    def setTargetFramerate(self, device, fps):
        self.requests.append((device, fps))


class PortraitFrame(wall.FakeFrameProvider):
    frameSize = Property(QSize, lambda self: QSize(1080, 1920), constant=True)


if __name__ == "__main__":
    app = QGuiApplication([])
    wall.load_offscreen_fonts()
    qmlRegisterType(wall.RtcStatus, "QuickDesk", 1, 0, "RtcStatus")
    qmlRegisterType(PortraitFrame, "QuickDesk", 1, 0, "VideoFrameProvider")
    wall.manager = manager = Streams()
    engine = QQmlEngine()
    engine.rootContext().setContextProperty("streams", manager)
    source = (Path(__file__).resolve().parents[2] / "QuickDesk/qml/views").as_uri()
    component = QQmlComponent(engine)
    component.setData(f"""
        import QtQuick
        import "{source}" as Views
        Views.WallPreview {{
            id: tile
            width: 320
            height: 180
            deviceId: "A"
            clientManager: streams
            previewActive: true
            frameTimeFor: rates.frameTimeFor
            previewFps: rates.adjustedFps(tile.deviceId)
            Views.WallStreamPolicy {{
                id: rates
                clientManager: streams
                // C is a shared control. D belongs to another page.
                sessions: ({{A: {{}}, B: {{}}, D: {{}}}})
                visibleDevices: ["A", "B", "C"]
                tileSizes: ({{A: {{width: 400, height: 250}}, B: {{width: 160, height: 90}}}})
                bandwidthMbps: 1
            }}
            function policy() {{ return rates }}
            function oldFrame() {{ rates.frameTimes.set("A", Date.now() - 9000) }}
        }}
    """.encode(), QUrl("file:///wall-stream-test.qml"))
    tile = component.create()
    wall.check(tile is not None, component.errorString())
    rates = tile.policy()
    QTest.qWait(300)
    assert dict(manager.requests) == {"A": 6, "B": 3, "D": 1}
    assert tile.property("frameAspect") == 1080 / 1920
    assert rates.property("measuredKbps") == -1

    tile.setProperty("previewActive", False)
    manager.frames.add("A")
    manager.videoFrameReady.emit("A", 1)
    assert not tile.property("receivedFrame") and tile.property("effectiveFps") == 0
    tile.oldFrame()
    tile.setProperty("previewActive", True)
    QTest.qWait(50)
    assert tile.property("stale") and not tile.property("live")
    assert tile.property("frameAgeSeconds") >= 9
    manager.videoFrameReady.emit("A", 2)
    assert tile.property("live") and not tile.property("stale")
    before = wall.FakeFrameProvider.pushed.count("A")
    manager.videoFrameReady.emit("A", 3)
    assert wall.FakeFrameProvider.pushed.count("A") == before
    QTest.qWait(250)
    assert wall.FakeFrameProvider.pushed.count("A") == before + 1

    manager.performanceStatsUpdated.emit("C", {"bandwidthKbps": 10000})
    manager.performanceStatsUpdated.emit("A", {"bandwidthKbps": 2048})
    rates.evaluateBudget()
    assert rates.property("measuredKbps") == 2048 and tile.property("effectiveFps") == 3
    manager.performanceStatsUpdated.emit("A", {"bandwidthKbps": 100})
    for _ in range(2):
        rates.evaluateBudget()
        assert tile.property("effectiveFps") == 3
    rates.evaluateBudget()
    assert tile.property("effectiveFps") > 3

    rates.setProperty("bandwidthMbps", 0)
    rates.setProperty("focusedDevice", "A")
    QTest.qWait(300)
    assert dict(manager.requests)["A"] == 24
    manager.requests.clear()
    rates.setProperty("previewFps", 10)
    rates.setProperty("sessions", {"B": {}, "D": {}})
    QTest.qWait(300)
    assert manager.requests == [("B", 10)], "never change an independent control session"
    rates.setProperty("visibleDevices", [])
    QTest.qWait(300)
    assert manager.requests[-1] == ("B", 1)
    manager.available = True
    manager.wallPreviewAvailableChanged.emit()
    rates.setProperty("sessions", {"A": {}, "B": {}, "D": {}})
    rates.setProperty("visibleDevices", ["A", "B", "C"])
    rates.setProperty("previewFps", 0)
    rates.setProperty("pixelRatio", 1.5)
    rates.setProperty("bandwidthMbps", 5)
    QTest.qWait(310)
    plans = {r[0]: r[1:] for r in manager.plans}
    assert set(plans) == {"A", "B", "D"}
    assert plans["D"] == (False, 1, 0, 0, 0)
    assert plans["A"][2] > plans["B"][2] and plans["A"][2] + plans["B"][2] < 5000000
    assert plans["A"][3:] == (608, 384) and plans["A"][1] == 24
    assert rates.property("compatibleCount") == 1
    rates.setProperty("bandwidthMbps", 1)
    assert sum(plan["bps"] for plan in rates.targetPlans().toVariant()) == 1000000
    rates.setProperty("bandwidthMbps", 5)
    manager.wallPreviewAckChanged.emit("A", 6, 6)
    manager.plans.clear()
    rates.setProperty("visibleDevices", [])
    QTest.qWait(280)
    assert sorted(row[0] for row in manager.plans) == ["A", "B"]
    assert all(not row[1] for row in manager.plans)
    manager.wallPreviewAckChanged.emit("A", 7, 7)
    manager.videoFrameReady.emit("A", 50)
    assert rates.property("recovery").toVariant()["A"] == "paused"
    rates.setProperty("visibleDevices", ["D"])
    QTest.qWait(260)
    assert manager.plans[-1][0:2] == ("D", True) and 0 < manager.plans[-1][3] < 5000000
    rates.setProperty("preset", "fleet")
    rates.setProperty("tileSizes", {"D": {"width": 1024, "height": 640}})
    QTest.qWait(280)
    assert manager.plans[-1][2] == 2 and manager.plans[-1][4] <= 384
    rates.setProperty("preset", "text")
    QTest.qWait(260)
    assert manager.plans[-1][2] == 5 and manager.plans[-1][4] > 1024
    rates.setProperty("preset", "auto")
    rates.setProperty("visibleDevices", ["A"])
    QTest.qWait(290)
    manager.wallPreviewAckChanged.emit("A", 8, 7)
    manager.videoFrameReady.emit("A", 51)
    assert rates.property("recovery").toVariant()["A"] == "ack"
    manager.wallPreviewAckChanged.emit("A", 8, 8)
    assert rates.property("recovery").toVariant()["A"] == "frame"
    manager.videoFrameReady.emit("A", 52)
    assert "A" not in rates.property("recovery").toVariant()
    manager.performanceStatsUpdated.emit("A", {"bandwidthKbps": 0, "wallHeartbeatAgeMs": 16500})
    rates.evaluateBudget()
    assert rates.property("health").toVariant()["A"] == "unresponsive"
    tile.oldFrame()
    manager.performanceStatsUpdated.emit("A", {"bandwidthKbps": 0, "wallHeartbeatAgeMs": 200, "wallHeartbeatReceived": True})
    rates.evaluateBudget()
    assert rates.property("health").toVariant()["A"] == "static"
    manager.remove("A")
    assert not tile.property("live") and tile.property("lastFrameAt") == 0
    print("Wall stream policy and frame freshness checks passed")
