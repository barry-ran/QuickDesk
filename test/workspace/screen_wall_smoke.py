"""Offscreen Qt 6.8 UI smoke with a synthetic session and frame provider.

Run with PySide6 6.8.x: QT_QPA_PLATFORM=offscreen python test/workspace/screen_wall_smoke.py
No server, native remote host, API key or real device is used.
"""
from enum import IntEnum
from pathlib import Path

from PySide6.QtCore import QObject, QPointF, Property, QEnum, QSize, QTemporaryDir, Qt, QUrl, Signal, Slot
from PySide6.QtGui import QGuiApplication
from PySide6.QtMultimedia import QVideoFrame, QVideoFrameFormat
from PySide6.QtQml import QQmlEngine, QQmlComponent, qmlRegisterType
from PySide6.QtQuick import QQuickWindow  # Register the QML Window wrapper
from PySide6.QtTest import QTest


class RtcStatus(QObject):
    class Status(IntEnum):
        Disconnected = 0
        Connecting = 1
        Connected = 2
        Failed = 3
    QEnum(Status)


class FakeFrameProvider(QObject):
    frameReceived = Signal()
    pushed = []
    deviceId = Property(str, lambda self: self._id, lambda self, v: setattr(self, "_id", v))
    videoSink = Property(QObject, lambda self: self._sink, lambda self, v: setattr(self, "_sink", v))
    sharedMemoryManager = Property(QObject, lambda self: None, lambda self, v: None)
    active = Property(bool, lambda self: self._active, lambda self, v: setattr(self, "_active", v))

    def __init__(self, parent=None):
        super().__init__(parent)
        self._id = ""
        self._sink = None
        self._active = False

    @Slot()
    def pushFrame(self):
        if self._active and self._id in manager.frames:
            self.pushed.append(self._id)
            fmt = QVideoFrameFormat(QSize(16, 16), QVideoFrameFormat.Format_RGBA8888)
            self._sink.setVideoFrame(QVideoFrame(fmt))
            self.frameReceived.emit()

    @Slot(int)
    def onVideoFrameReady(self, _):
        self.pushFrame()


class FakeClientManager(QObject):
    videoFrameReady = Signal(str, int)
    connectionStateChanged = Signal(str, str, "QVariantMap")
    connectionRemoved = Signal(str)
    connectionListChanged = Signal()

    def __init__(self):
        super().__init__()
        self.devices = {letter: "connected" for letter in "ABCDE"}
        self.frames = set()

    connectedDeviceIds = Property("QStringList", lambda self: list(self.devices),
                                  notify=connectionListChanged)
    sharedMemoryManager = Property(QObject, lambda self: None, constant=True)

    @Slot(str, result=int)
    def getConnectionRtcState(self, device):
        return {"connected": 2, "connecting": 1, "failed": 3}.get(self.devices.get(device), 0)

    def state(self, device, value):
        self.devices[device] = value
        self.connectionStateChanged.emit(device, value, {})

    def remove(self, device):
        self.devices.pop(device)
        self.frames.discard(device)
        self.connectionRemoved.emit(device)
        self.connectionListChanged.emit()


def check(condition, message):
    if not condition:
        raise AssertionError(message)


def visual_items(window):
    stack = [window.contentItem()]
    while stack:
        item = stack.pop()
        yield item
        stack.extend(reversed(item.childItems()))


def children_by_name(window, name):
    return [item for item in visual_items(window) if item.objectName() == name]


def visible_text_item(window, text):
    return next((item for item in visual_items(window)
                 if item.isVisible() and item.property("text") == text), None)


def clickable_text_item(window, text):
    return next((item for item in visual_items(window)
                 if item.isVisible() and item.property("text") == text
                 and item.property("pressed") is not None), None)


def click_text(window, text):
    item = clickable_text_item(window, text)
    check(item is not None and item.isEnabled(), "missing clickable item: " + text)
    center = item.mapToScene(QPointF(item.width() / 2, item.height() / 2)).toPoint()
    QTest.mouseClick(window, Qt.LeftButton, Qt.NoModifier, center)
    QTest.qWait(220)


if __name__ == "__main__":
    app = QGuiApplication([])
    app.setOrganizationName("QuickDeskWorkspaceTest")
    sandbox = QTemporaryDir()
    engine = QQmlEngine()
    engine.setOfflineStoragePath(sandbox.path())
    manager = FakeClientManager()
    qmlRegisterType(RtcStatus, "QuickDesk", 1, 0, "RtcStatus")
    qmlRegisterType(FakeFrameProvider, "QuickDesk", 1, 0, "VideoFrameProvider")
    engine.rootContext().setContextProperty("fakeClient", manager)

    component = QQmlComponent(engine)
    url = (Path(__file__).resolve().parents[2] / "QuickDesk/qml/views/ScreenWall.qml").as_uri()
    component.setData(f"""
        import QtQuick
        import "{url.rsplit('/', 1)[0]}" as Views
        Views.ScreenWall {{
            clientManager: fakeClient
            nameFor: function(id) {{ return "Device " + id }}
            openControl: function(id) {{ lastOpened = id }}
            property string lastOpened: ""
        }}
    """.encode(), QUrl("file:///quickdesk-workspace-test.qml"))
    wall = component.create()
    check(wall is not None, component.errorString())
    wall.show()
    QTest.qWait(50)
    check(wall.property("freeSlot") == 0, "empty startup must not connect devices")

    hint = "Choose a device from your current remote sessions."
    click_text(wall, "Add Device")
    check(visible_text_item(wall, hint) is not None, "toolbar should open the picker")
    click_text(wall, "Device A")
    check(wall.containsDevice("A"), "click must add A to the wall")
    check(wall.property("selectedSlot") == 0, "toolbar should fill the first available slot")
    check(visible_text_item(wall, hint) is None, "picker must close after selection")

    wall.chooseDevice(2)
    QTest.qWait(220)
    check(visible_text_item(wall, hint) is not None, "picker should reopen")
    check(clickable_text_item(wall, "Device A") is None, "A must not be offered again")
    click_text(wall, "Device B")
    check(wall.containsDevice("B"), "second selection must add B to the wall")
    check(wall.property("selectedSlot") == 2, "selection must respect the requested slot")
    check(visible_text_item(wall, hint) is None, "reopened picker must close again")

    for letter in "CD":
        check(wall.addDevice(letter, -1), "could not add " + letter)
    check(wall.addDevice("A", -1) and wall.property("selectedSlot") == 0,
          "duplicate add should focus the existing slot")
    check(not wall.addDevice("E", -1), "wall must cap at four")
    QTest.qWait(40)
    tiles = children_by_name(wall, "quickdeskWallPreview")
    check(len(tiles) == 4, "exactly four passive views")
    a = next(tile for tile in tiles if tile.property("deviceId") == "A")
    check(not a.property("live"), "RTC connected alone is not a live image")
    manager.frames.add("A")
    manager.videoFrameReady.emit("A", 1)
    check(a.property("live"), "first received frame makes the card live")
    before = FakeFrameProvider.pushed.count("A")
    manager.videoFrameReady.emit("A", 2)
    check(FakeFrameProvider.pushed.count("A") == before, "rapid notifications should be throttled")
    a.openRequested.emit()
    check(wall.property("lastOpened") == "A", "open routes to the existing control action")

    manager.state("A", "reconnecting")
    check(not a.property("live") and a.property("sessionState") == "reconnecting",
          "old frame must not be reported live during reconnect")
    manager.remove("A")
    check(not a.property("sessionExists") and wall.containsDevice("A"), "offline device keeps its slot")
    check(wall.replaceSlot(0, ""), "cannot remove slot")
    check(wall.addDevice("E", 0), "cannot reuse slot without shifting the other devices")
    QTest.qWait(40)
    e = next(t for t in children_by_name(wall, "quickdeskWallPreview") if t.property("deviceId") == "E")
    check(not e.property("live"), "a replacement slot must not inherit a different device's frame")
    check(not any(tile.property("deviceId") == "A"
                  for tile in children_by_name(wall, "quickdeskWallPreview")), "old preview was not released")
    wall.close()
    print("PASS: slots, frame cadence, read-only view routing and offline/replace states")
