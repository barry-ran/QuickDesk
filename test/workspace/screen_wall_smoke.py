"""Offscreen Qt 6.8 UI smoke with a synthetic session and frame provider.

Run with PySide6 6.8.x: QT_QPA_PLATFORM=offscreen python test/workspace/screen_wall_smoke.py
No server, native remote host, API key or real device is used.
"""
from enum import IntEnum
from pathlib import Path
import os
import shutil
import subprocess
import sys

from PySide6.QtCore import QObject, QPointF, Property, QEnum, QSize, QTemporaryDir, QTranslator, Qt, QUrl, Signal, Slot
from PySide6.QtGui import QFontDatabase, QGuiApplication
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
    displayListChanged = Signal(str, "QVariantList", int)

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


class WallClientManager(FakeClientManager):
    @Slot(result=bool)
    def supportsFolderUpload(self):
        return True

    hostCapabilitiesChanged = Signal(str, bool, bool, bool, bool, bool)
    fileTransferTasksChanged = Signal()
    fileTransferTasks = Property("QVariantList", lambda s: s.tasks, notify=fileTransferTasksChanged)

    def __init__(self):
        super().__init__()
        self.tasks = []
        self.tokens = {letter: letter + "-connection" for letter in "ABC"}
        self.uploads = []

    @Slot(str, result=str)
    def fileUploadTarget(self, device):
        return self.tokens.get(device, "") if self.devices.get(device) == "connected" else ""

    @Slot(str, QUrl, str, result=str)
    def startTrackedFileUpload(self, device, url, token):
        if token != self.fileUploadTarget(device):
            return ""
        task_id = f"task-{len(self.uploads)}"
        self.uploads.append((device, url.fileName(), token, task_id))
        self.tasks.append(dict(taskId=task_id, deviceId=device, status="uploading", progress=0, errorMessage=""))
        self.fileTransferTasksChanged.emit()
        return task_id

    @Slot(str)
    def cancelPausedFileUpload(self, task_id):
        for index, task in enumerate(self.tasks):
            if task["taskId"] == task_id and task["status"] == "queued" and task.get("paused"):
                self.update(index, "cancelled")
                break

    def update(self, index, status, progress=0, paused=False):
        self.tasks[index] = dict(self.tasks[index], status=status, progress=progress, paused=paused)
        self.fileTransferTasksChanged.emit()

def load_offscreen_fonts():
    # Windows offscreen builds may have no platform font database at all.
    if os.name == "nt" and not QFontDatabase.families():
        for name in ("segoeui.ttf", "seguisb.ttf", "msyh.ttc", "msyhbd.ttc"):
            QFontDatabase.addApplicationFont(str(Path(os.environ["WINDIR"]) / "Fonts" / name))
        QFontDatabase.addApplicationFont(str(Path(__file__).resolve().parents[2] /
                                              "QuickDesk/res/font/SegoeFluentIcons.ttf"))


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


def click_menu_text(window, text):
    # QDMenu paints a Text with a sibling hit area, not a native MenuItem.
    item = visible_text_item(window, text)
    check(item is not None, "missing themed menu entry: " + text)
    center = item.mapToScene(QPointF(item.width() / 2, item.height() / 2)).toPoint()
    QTest.mouseClick(window, Qt.LeftButton, Qt.NoModifier, center)
    QTest.qWait(240)


if __name__ == "__main__":
    app = QGuiApplication([])
    load_offscreen_fonts()
    app.setOrganizationName("QuickDeskWorkspaceTest")
    sandbox = QTemporaryDir()
    engine = QQmlEngine()
    engine.setOfflineStoragePath(sandbox.path())
    manager = WallClientManager()
    qmlRegisterType(RtcStatus, "QuickDesk", 1, 0, "RtcStatus")
    qmlRegisterType(FakeFrameProvider, "QuickDesk", 1, 0, "VideoFrameProvider")
    engine.rootContext().setContextProperty("fakeClient", manager)

    component = QQmlComponent(engine)
    url = (Path(__file__).resolve().parents[2] / "QuickDesk/qml/views/ScreenWall.qml").as_uri()
    component.setData(f"""
        import QtQuick
        import "{url.rsplit('/', 1)[0]}" as Views
        import "{(Path(__file__).resolve().parents[2] / 'QuickDesk/qml/component').as_uri()}" as Components
        Views.ScreenWall {{
            function setLightTheme(light) {{
                Components.Theme.currentTheme = light ? Components.Theme.ThemeType.FluentLight
                    : Components.Theme.ThemeType.FluentDark
            }}
            property color expectedPanelColor: Components.Theme.surface
            clientManager: fakeClient
            fileBatch: Views.WallFileBatch {{ clientManager: fakeClient }}
            deviceCatalog: [{{id: "E", name: "Warehouse"}}, {{id: "F", name: "Never Connected"}}]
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

    check(clickable_text_item(wall, "Next Page") is None
          and clickable_text_item(wall, "Retry Failed") is None
          and clickable_text_item(wall, "Connect Selected (0)") is None, "idle wall hides unavailable commands")
    # Exercise legacy fixed slots and single-tile focus explicitly. The
    # adaptive grid and its live filmstrip are covered by wall_layout_smoke.
    wall.setGridSize(4)
    wall.updatePreferences({"strip": "none"})
    click_text(wall, "Add Device")
    click_text(wall, "Device A (A)")
    check(not wall.containsDevice("A"), "selection must not commit on click")
    click_text(wall, "Add Selected (1)")
    check(wall.containsDevice("A"), "confirm must add A to the wall")
    check(wall.property("selectedSlot") == 0, "toolbar should fill the first available slot")
    check(visible_text_item(wall, "Add Selected (1)") is None, "picker must close after confirmation")

    QTest.qWait(80)
    first = children_by_name(wall, "quickdeskWallSlot-0")[0]
    check(first.mapToScene(QPointF(0, 0)).y() <= 100, "the toolbar leaves room for previews")
    check(sum(t.isVisible() and t.property("text") == "Add Device" and t.property("pressed") is not None
              for t in visual_items(wall)) == 1, "one Add Device action regardless of empty slots")
    click_text(wall, "Hide empty slots")
    first = children_by_name(wall, "quickdeskWallSlot-0")[0]
    check(first.width() > 900 and not children_by_name(wall, "quickdeskWallSlot-1"),
          "fit mode enlarges existing devices without filling or shifting empty slots")
    click_text(wall, "Show empty slots")
    wall.chooseDevice(2)
    QTest.qWait(220)
    check(clickable_text_item(wall, "Device A (A)") is None, "A must not be offered again")
    click_text(wall, "Device B (B)")
    search = children_by_name(wall, "quickdeskWallSearch")[0]
    search.setProperty("text", "never")
    QTest.qWait(50)
    check(clickable_text_item(wall, "Device C (C)") is None, "search must filter other rows")
    click_text(wall, "Never Connected (F)")
    click_text(wall, "Add Selected (2)")
    check(wall.containsDevice("B") and wall.containsDevice("F"), "multi-select must include an unconnected catalog device")
    check(wall.property("slots").toVariant()[2] == "B", "first selection must respect the requested slot")
    check("F" not in manager.devices, "adding must not start a session")
    wall.swapSlots(1, 3)
    check(wall.property("slots").toVariant()[3] == "F", "move to an empty slot")
    wall.swapSlots(2, 3)
    check(wall.property("slots").toVariant()[3] == "B" and wall.property("slots").toVariant()[2] == "F", "swap two occupied slots")
    check(wall.addDevice("C", -1), "could not add C")
    check(wall.addDevice("A", -1) and wall.property("selectedSlot") == 0,
          "duplicate add should focus the existing slot")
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
    QTest.qWait(260)
    check(FakeFrameProvider.pushed.count("A") == before + 1, "last frame in burst must be sampled")
    center = a.mapToScene(QPointF(a.width() / 2, a.height() / 2)).toPoint()
    QTest.mouseDClick(wall, Qt.LeftButton, Qt.NoModifier, center)
    QTest.qWait(100)
    check(wall.property("enlargedSlot") == 0, "double-click opens a read-only enlarged tile")
    check(wall.property("lastOpened") == "", "double-click must not take control")
    click_text(wall, "Open Control")
    check(wall.property("lastOpened") == "A", "explicit button opens existing control action")
    # While enlarged, the other live tiles must stop requesting frames.
    manager.frames.add("B")
    before_b = FakeFrameProvider.pushed.count("B")
    manager.videoFrameReady.emit("B", 9)
    check(FakeFrameProvider.pushed.count("B") == before_b, "hidden tile must not request preview frames")
    QTest.keyClick(wall, Qt.Key_Escape)
    QTest.qWait(100)
    check(wall.property("enlargedSlot") == -1, "Escape returns to the grid")
    check(FakeFrameProvider.pushed.count("B") > before_b, "visible tile should resume preview")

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
    # The file picker is OS owned. Supply only its synthetic result while
    # exercising the real wall trigger, confirmation, status and Retry buttons.
    wall.replaceSlot(0, "A")
    manager.state("A", "connected")
    for device in ("A", "B", "C", "F"):
        wall.toggleChecked(device)
    click_text(wall, "Send Files")
    dialog = wall.findChild(QObject, "quickdeskWallFileTransfer")
    check(dialog is not None and dialog.property("opened"), "wall file review is open")
    check(visible_text_item(wall, "Device F · F · Skipped (Not connected)") is not None,
          "an offline selection is explained without connecting")
    dialog.loadFiles([QUrl("file:///tmp/report.pdf"), QUrl("file:///tmp/report.pdf")])
    dialog.appendFiles([QUrl("file:///tmp/Project%20A"), QUrl("file:///tmp/Project%20A")], True)
    QTest.qWait(80)
    chosen = dialog.property("files").toVariant()
    check(len(chosen) == 2 and chosen[1]["name"] == "Project A.zip"
          and chosen[1]["url"].endswith(("Project A", "Project%20A")),
          "folder selection appends a ZIP preview but preserves the original directory URL")
    remove = children_by_name(wall, "quickdeskWallRemoveFile-1")[0]
    QTest.mouseClick(wall, Qt.LeftButton, Qt.NoModifier,
                     remove.mapToScene(QPointF(remove.width()/2, remove.height()/2)).toPoint())
    QTest.qWait(80)
    check(len(dialog.property("files").toVariant()) == 1, "remove one item without losing other files")
    check(not manager.uploads, "selecting a file must not start a transfer")
    manager.tokens["C"] = "replacement-connection"
    manager.connectionStateChanged.emit("C", "connected", {})
    click_text(wall, "Send to 2 Devices")
    check([row[:2] for row in manager.uploads] == [("A", "report.pdf"), ("B", "report.pdf")],
          "only connected, originally confirmed generations receive the unique file")
    manager.update(0, "complete", 1)
    manager.update(1, "uploading", 0.45)
    QTest.qWait(60)
    check(visible_text_item(wall, "Sending 45%") is not None, "real progress is visible per destination")
    manager.update(1, "error")
    # Clearing transfer history elsewhere must not erase the batch's last result.
    manager.tasks = []
    manager.fileTransferTasksChanged.emit()
    click_text(wall, "Retry Failed for Device")
    check([row[0] for row in manager.uploads] == ["A", "B", "B"],
          "retry must send only failed items for that device")
    manager.update(0, "disconnected")
    QTest.qWait(60)
    check(visible_text_item(wall, "Delivery not confirmed") is not None,
          "a disconnect is not a successful send")
    check(clickable_text_item(wall, "Retry Failed for Device") is None,
          "an unconfirmed delivery must not be blindly duplicated")
    click_text(wall, "Close")
    click_text(wall, "File Transfers")
    check(visible_text_item(wall, "Delivery not confirmed") is not None, "last batch remains available")
    click_text(wall, "Close")
    wall.setProperty("checkedDevices", ["A", "B"])
    click_text(wall, "Send Files")
    dialog.loadFiles([QUrl("file:///tmp/alpha.dat"), QUrl("file:///tmp/beta.dat")])
    click_text(wall, "Send to 2 Devices")
    check([row[:2] for row in manager.uploads[-4:]] ==
          [("A","alpha.dat"),("A","beta.dat"),("B","alpha.dat"),("B","beta.dat")],
          "two files are independently submitted for each receiver")
    offset = len(manager.tasks)-4
    manager.tokens["A"] = ""
    manager.update(offset, "uncertain")
    manager.update(offset+1, "queued", paused=True)
    manager.update(offset+2, "complete", 1)
    manager.update(offset+3, "complete", 1)
    QTest.qWait(50)
    check(visible_text_item(wall, "Delivery not confirmed") is not None and
          visible_text_item(wall, "Paused: previous delivery not confirmed") is not None,
          "mark the uncertain delivery and the paused sibling distinctly")
    click_text(wall, "Close")
    click_text(wall, "Send Files")
    dialog.loadFiles([QUrl("file:///tmp/gamma.dat")])
    click_text(wall, "Send to 1 Device")
    check(manager.uploads[-1][:2] == ("B","gamma.dat"), "healthy receiver is not stalled by A")
    check(visible_text_item(wall, "Delivery not confirmed") is not None, "retain uncertain receipt across new send")
    count = len(manager.uploads)
    click_text(wall, "Cancel Queued File")
    check(manager.tasks[offset+1]["status"] == "cancelled" and manager.tasks[offset]["status"] == "uncertain"
          and len(manager.uploads) == count, "only the explicitly selected paused file is cancelled, no resend")
    click_text(wall, "Close")
    # Fill all four cards, then use the real picker to add a fifth anyway.
    wall.setProperty("deviceCatalog", [
        {"id": f"W{i}", "name": f"Wall Device {i}"} for i in range(1, 15)
    ])
    click_text(wall, "Add Device")
    click_text(wall, "Wall Device 1 (W1)")
    click_text(wall, "Wall Device 2 (W2)")
    click_text(wall, "Add Selected (2)")
    check(wall.property("pageIndex") == 1 and wall.property("pageCount") == 2,
          "a full page still accepts multiple new devices and opens their page")
    check(wall.containsDevice("A") and wall.containsDevice("W2") and "W1" not in manager.devices,
          "membership spans pages and adding does not connect")
    wall.toggleChecked("W2")
    click_text(wall, "Previous Page")
    check(wall.property("checkedDevices").toVariant() == ["A", "B", "W2"],
          "batch selection persists across pages")
    check(visible_text_item(wall, "Page 1 of 2") is not None, "page counter follows navigation")
    wall.chooseDevice(-1)
    QTest.qWait(220)
    search = children_by_name(wall, "quickdeskWallSearch")[0]
    search.setProperty("text", "W2")
    QTest.qWait(50)
    check(clickable_text_item(wall, "Wall Device 2 (W2)") is None, "picker excludes members on later pages")
    click_text(wall, "Cancel")
    check(wall.addDevices([f"W{i}" for i in range(3, 14)], -1), "a group can hold more than nine devices")
    click_text(wall, "Previous Page")
    selector = children_by_name(wall, "quickdeskWallGridSelector")[0]
    center = selector.mapToScene(QPointF(selector.width()/2, selector.height()/2)).toPoint()
    for size in (6, 9):
        QTest.mouseClick(wall, Qt.LeftButton, Qt.NoModifier, center)
        QTest.keyClick(wall, Qt.Key_Down)
        QTest.keyClick(wall, Qt.Key_Return)
        QTest.qWait(100)
        check(wall.property("gridSize") == size, f"real grid selector activates {size}")
        check(sum(t.isVisible() and t.objectName().startswith("quickdeskWallSlot-")
                  for t in visual_items(wall)) == size, "only one page of tile delegates is created")

    # Find a member on another page without reordering or dialing.
    wall.findDevice()
    QTest.qWait(220)
    search.setProperty("text", "W13")
    QTest.keyClick(wall, Qt.Key_Return)
    QTest.qWait(220)
    check(wall.property("pageIndex") == 1 and wall.property("selectedSlot") == 16,
          "search result jumps to the correct global slot")
    wall.setProperty("enlargedSlot", 16)
    wall.changeFocus(1)
    check(wall.property("enlargedSlot") == 0 and wall.property("pageIndex") == 0,
          "next device wraps across page boundaries")
    wall.addDevice("B", -1)
    check(wall.property("enlargedSlot") == -1, "external locate must leave zoom even on the same page")
    wall.setProperty("checkedDevices", [])
    click_text(wall, "Auto page · 10 s")
    check(wall.property("rotating"), "rotation starts only when requested")
    box = children_by_name(wall, "quickdeskWallSelect-A")[0]
    pos = box.mapToScene(QPointF(box.width()/2, box.height()/2)).toPoint()
    QTest.mousePress(wall, Qt.LeftButton, Qt.NoModifier, pos)
    check(not wall.property("rotating"), "pause on pointer press before the target can change")
    QTest.mouseRelease(wall, Qt.LeftButton, Qt.NoModifier, pos)
    wall.setProperty("checkedDevices", ["W13"])
    wall.selectPage()
    check(wall.property("checkedElsewhere") == 1 and wall.property("checkedHere") == 9,
          "page selection preserves and counts off-page selections")
    wall.selectPage()
    check(wall.property("checkedDevices").toVariant() == ["W13"], "deselect page leaves other pages intact")
    # At the minimum window size, compact card actions remain accessible.
    wall.resize(650, 450)
    QTest.qWait(220)  # allow the debounced viewport measurement
    check(selector.width() >= 100 and selector.property("displayText") == "3 × 3",
          "complete grid label fits at minimum width")
    for item in visual_items(wall):
        if item.isVisible() and item.objectName().startswith("quickdeskWallSlot-"):
            check(item.mapToScene(QPointF(item.width(), item.height())).x() <= wall.width(),
                  "compact toolbar must not force tiles out of the window")
    wall.setProperty("lastOpened", "")
    actions = children_by_name(wall, "quickdeskWallActions-A")[0]
    pos = actions.mapToScene(QPointF(actions.width()/2, actions.height()/2)).toPoint()
    QTest.mouseClick(wall, Qt.LeftButton, Qt.NoModifier, pos)
    QTest.qWait(220)
    click_menu_text(wall, "Open Control")
    check(wall.property("lastOpened") == "A", "compact card menu still opens control explicitly")
    before = FakeFrameProvider.pushed.count("A")
    manager.frames.add("A")
    click_text(wall, "Next Page")
    manager.videoFrameReady.emit("A", 100)
    check(FakeFrameProvider.pushed.count("A") == before, "other pages do not read local preview frames")
    check(not children_by_name(wall, "quickdeskWallSlot-0")
          and children_by_name(wall, "quickdeskWallSlot-9"), "later pages use global slot indices")
    click_text(wall, "Previous Page")
    check(FakeFrameProvider.pushed.count("A") > before, "returning resumes preview from the current session")
    # The last page disappears only when its last member is removed.
    wall.setProperty("slots", [f"Bulk{i:02d}" for i in range(99)])
    check(wall.addDevices(["Bulk99"], -1) and wall.containsDevice("Bulk99"),
          "adding the hundredth device is supported by the layout model")
    check(wall.property("pageCount") == 12 and wall.property("pageIndex") == 11,
          "one additional device creates another page and opens it")
    check(wall.replaceSlot(99, "") and wall.property("pageCount") == 11
          and wall.property("pageIndex") == 10,
          "removing the final device clamps to the last remaining page")
    # At minimum size, a 100-device review must scroll independently of
    # its chooser and confirmation buttons. This never opens a native picker.
    dialog.review([{"id": f"T{i}", "name": f"Test {i}", "reason": "fixture", "token": ""}
                   for i in range(100)])
    QTest.qWait(220)
    targets = children_by_name(wall, "quickdeskWallFileTargets")[0]
    check(targets.property("count") == 100 and targets.property("contentHeight") > targets.height(),
          "all targets belong to the bounded review list")
    targets.positionViewAtEnd()
    QTest.qWait(100)
    last = visible_text_item(wall, "Test 99 · T99 · Skipped (fixture)")
    choose = clickable_text_item(wall, "Choose Files…")
    check(last is not None and 0 < last.mapToScene(QPointF(0, 0)).y() < wall.height()
          and 0 < choose.mapToScene(QPointF(0, choose.height())).y() < wall.height(),
          "last target and file chooser remain reachable in the minimum window")
    QTest.keyClick(wall, Qt.Key_Escape)
    QTest.qWait(120)
    check(not dialog.property("opened"), "Escape closes themed modal")

    # Use real generated app catalogs, not a mock translator or Qt defaults.
    launcher = "pyside6-lrelease.exe" if os.name == "nt" else "pyside6-lrelease"
    translator = QTranslator(app)
    for locale, light, group_text, delete_text, ok, cancel in (
        ("en_US", False, "Manage Groups", "Delete Group", "OK", "Cancel"),
        ("zh_CN", True, "管理分组", "删除分组", "确定", "取消"),
    ):
        ts = Path(__file__).resolve().parents[2] / "QuickDesk/res/i18n" / (locale + ".ts")
        qm = Path(sandbox.path()) / (locale + ".qm")
        subprocess.run([shutil.which(launcher) or str(Path(sys.executable).with_name(launcher)), str(ts), "-qm", str(qm)],
                       check=True, capture_output=True)
        check(translator.load(str(qm)), f"load {locale} product catalog")
        app.installTranslator(translator)
        engine.retranslate()
        wall.setLightTheme(light)
        check(wall.editGroup("new", locale + " fixture"), "create group for confirmation")
        manage = children_by_name(wall, "quickdeskWallGroups")[0]
        check(manage.property("hint") == group_text, "compact group action is localized")
        QTest.mouseClick(wall, Qt.LeftButton, Qt.NoModifier,
                         manage.mapToScene(QPointF(manage.width()/2, manage.height()/2)).toPoint())
        QTest.qWait(200)
        # Up from the initial state selects the bottom available menu entry.
        QTest.keyClick(wall, Qt.Key_Up)
        QTest.keyClick(wall, Qt.Key_Return)
        QTest.qWait(240)
        check(visible_text_item(wall, delete_text) is not None, "keyboard can open themed group confirmation")
        panel = next(t for t in children_by_name(wall, "quickdeskQDDialogPanel") if t.isVisible())
        check(panel.property("color") == wall.property("expectedPanelColor"), "dialog uses the current application theme")
        # An unsupported shader can leave a visible, clickable tree with
        # completely transparent pixels. Sample the untinted body margin.
        QTest.qWait(160)
        image = wall.grabWindow()
        sample = panel.mapToScene(QPointF(9, 79)) * image.devicePixelRatio()
        check(image.pixelColor(sample.toPoint()).name() == panel.property("color").name(),
              f"{locale} modal panel must actually render on a software scene graph")
        check(clickable_text_item(wall, ok) is not None and clickable_text_item(wall, cancel) is not None,
              f"{locale} confirmation buttons are localized")
        click_text(wall, cancel)
        app.removeTranslator(translator)
        engine.retranslate()
    wall.close()
    print("PASS: bounded 100-target review and en/zh dark/light themed confirmation")
    print("PASS: wall slots, 4/6/9 selection, pagination, compact actions, frame cadence and batch uploads")
