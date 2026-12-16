"""Exercise the real wall layout, gestures and saved groups with fake sessions."""
import json
from pathlib import Path

from PySide6.QtCore import QObject, QPointF, Qt, QUrl, Slot, Signal
from PySide6.QtGui import QGuiApplication
from PySide6.QtQml import QQmlComponent, QQmlEngine, qmlRegisterType
from PySide6.QtTest import QTest

import screen_wall_smoke as mock


class MultiDisplayClient(mock.WallClientManager):
    selections = []
    generation = 0

    @Slot(str, result=str)
    def sessionToken(self, device):
        return f"{device}-{self.generation}"
    wallDisplayAliasChanged = Signal(str, str)
    aliases = {}
    alias_count = 0

    @Slot(str, result=bool)
    def wallDisplayAvailable(self, device):
        return device == "C"

    @Slot(str, str, result=str)
    def setWallDisplay(self, device, stream):
        self.alias_count += 1
        alias = f"wall-{device}-{stream}-{self.alias_count}"
        self.aliases[device] = alias
        self.wallDisplayAliasChanged.emit(device, alias)
        return alias

    @Slot(str)
    def clearWallDisplay(self, device):
        self.aliases.pop(device, None)
        self.wallDisplayAliasChanged.emit(device, "")


    @Slot(str, int)
    def selectDisplay(self, device, index):
        self.selections.append((device, index))


def value(item, name):
    result = item.property(name)
    return result.toVariant() if hasattr(result, "toVariant") else result


def child(window, suffix):
    matches = mock.children_by_name(window, "quickdeskWall" + suffix)
    assert len(matches) == 1, (suffix, len(matches))
    return matches[0]


def center(item):
    return item.mapToScene(QPointF(item.width() / 2, item.height() / 2)).toPoint()


def point(window, slot):
    tile = child(window, f"Slot-{slot}")
    return tile.mapToScene(QPointF(tile.width() * 0.25, tile.height() * 0.6)).toPoint()


def key(window, code, modifiers=Qt.NoModifier):
    QTest.keyClick(window, code, modifiers)
    QTest.qWait(70)


def make_wall(component, saved=None):
    properties = {}
    if saved:
        groups = saved["groups"]
        active = saved["active"]
        properties = {"wallGroups": groups, "activeGroup": active, "slots": groups[active]["slots"]}
    window = component.createWithInitialProperties(properties)
    mock.check(window is not None, component.errorString())
    window.show()
    window.requestActivate()
    QTest.qWait(250)
    return window


def test_auto(window):
    selector = child(window, "GridSelector")
    QTest.mouseClick(window, Qt.LeftButton, Qt.NoModifier, center(selector))
    QTest.qWait(180)
    key(window, Qt.Key_End)
    key(window, Qt.Key_Return)
    QTest.qWait(200)
    assert window.property("dialogOpen")
    key(window, Qt.Key_Escape)
    QTest.qWait(200)
    assert not window.property("dialogOpen") and selector.property("currentIndex") == 0
    window.resize(1300, 480)
    window.setProperty("slots", ["A", "", "B", ""])
    QTest.qWait(260)
    assert value(window, "preferences")["mode"] == "auto"
    assert value(window, "grid")["indices"] == [0, 2]
    assert window.property("columnCount") == 2
    window.resize(660, 980)
    QTest.qWait(260)
    assert window.property("columnCount") == 1
    assert child(window, "Slot-2").y() > child(window, "Slot-0").y()
    for device in ["A", "B"]:
        window.noteAspect(device, 9 / 16)
    QTest.qWait(260)
    assert window.property("columnCount") == 2
    assert value(window, "slots") == ["A", "", "B", ""]
    for device in ["A", "B"]:
        window.noteAspect(device, 16 / 9)
    print("PASS: auto layout adapts to window and video shape without collapsing stored positions")


def test_displays(window):
    window.setProperty("slots", ["A", "B"])
    def sources(index):
        return {"index": index, "count": 2, "displays": [
            {"mediaStreamId": "left", "displayName": "Left"},
            {"mediaStreamId": "right", "displayName": "Right"}]}
    window.setProperty("displaySources", {"A": sources(0), "B": sources(0)})
    window.setProperty("previewSessions", {"A": {"previewOnly": True}})
    QTest.qWait(230)
    assert child(window, "Slot-0").property("canSwitchDisplay")
    assert not child(window, "Slot-1").property("canSwitchDisplay")
    QTest.mouseClick(window, Qt.LeftButton, Qt.NoModifier, center(child(window, "DisplaySource-A")))
    QTest.qWait(220)
    dialog = window.findChild(QObject, "quickdeskWallDisplayDialog")
    assert dialog.property("opened") and dialog.property("valid")
    dialog.setProperty("selected", 1)
    QTest.qWait(70)
    mock.click_text(window, "Apply")
    assert mock.manager.selections == [("A", 1)]
    dialog.choose("A")
    QTest.qWait(180)
    window.setProperty("displaySources", {"A": sources(1)})
    assert not dialog.property("valid")
    dialog.applyDisplay()
    QTest.qWait(180)
    assert mock.manager.selections == [("A", 1)]
    window.setProperty("slots", ["C", "D"])
    window.setProperty("previewSessions", {})
    window.setProperty("displaySources", {"C": sources(0)})
    window.setGridSize(1)
    QTest.qWait(200)
    dialog.choose("C")
    QTest.qWait(200)
    dialog.setProperty("selected", 1)
    dialog.applyDisplay()
    QTest.qWait(170)
    alias = mock.manager.aliases["C"]
    assert alias.startswith("wall-C-right-")
    assert mock.manager.selections == [("A", 1)], "local preview must never switch the control display"
    current = child(window, "Preview")
    assert current.property("frameDeviceId") == alias
    assert current.property("deviceId") == "C" and not window.groupInputTarget("C").toVariant()
    window.setProperty("displaySources", {"C": sources(1)})
    QTest.qWait(90)
    window.setProperty("displaySources", {"C": sources(0)})
    QTest.qWait(90)
    assert mock.manager.aliases["C"] == alias, "switching control screens never follows or rebinds a pinned preview"
    mock.manager.frames.update({"C", alias})
    mock.manager.videoFrameReady.emit("C", 1)
    assert not current.property("receivedFrame"), "the control frame must not leak into the wall tile"
    mock.manager.videoFrameReady.emit(alias, 2)
    assert current.property("receivedFrame")
    window.takeControl("C")
    QTest.qWait(200)
    handoff = window.findChild(QObject, "quickdeskWallHandoff")
    assert handoff.property("opened") and handoff.property("valid")
    handoff.switchToPreview()
    mock.manager.generation += 1
    window.setProperty("displaySources", {"C": sources(1)})
    mock.manager.videoFrameReady.emit("C", 10)
    QTest.qWait(160)
    assert not window.property("lastOpened"), "a replacement session cannot inherit a handoff"
    handoff.close()
    QTest.qWait(180)
    window.setProperty("displaySources", {"C": sources(0)})
    window.takeControl("C")
    QTest.qWait(210)
    assert handoff.property("opened") and handoff.property("valid")
    handoff.switchToPreview()
    mock.manager.videoFrameReady.emit("C", 11)
    assert not window.property("lastOpened"), "old display must not open control"
    window.setProperty("displaySources", {"C": sources(1)})
    assert not window.property("lastOpened"), "metadata alone is not a fresh frame"
    mock.manager.videoFrameReady.emit("C", 12)
    QTest.qWait(220)
    assert window.property("lastOpened") == "C"
    window.setProperty("lastOpened", "")
    window.setProperty("displaySources", {"C": sources(0)})
    dialog.choose("C")
    QTest.qWait(200)
    dialog.setProperty("selected", 1)
    dialog.applyDisplay()
    QTest.qWait(220)
    window.setPage(1)
    QTest.qWait(140)
    assert not mock.manager.aliases
    window.setPage(0)
    QTest.qWait(140)
    assert mock.manager.aliases["C"] != alias, "visible tile obtains a new local subscription"
    mock.manager.clearWallDisplay("C")
    QTest.qWait(130)
    assert not mock.manager.aliases, "a rejected subscription is not retried endlessly"
    dialog.choose("C")
    QTest.qWait(190)
    dialog.setProperty("selected", 1)
    dialog.applyDisplay()
    QTest.qWait(200)
    window.setProperty("previewSessions", {"C": {"previewOnly": True}})
    QTest.qWait(140)
    assert not mock.manager.aliases and mock.manager.selections[-1] == ("C", 1)
    window.setProperty("previewSessions", {})
    window.setProperty("displaySources", {})
    window.updatePreferences({"mode": "auto"})
    print("PASS: choose a wall-only display, guard shared controls and stale monitor lists")


def test_free(window):
    window.resize(1060, 660)
    devices = [f"Host{i}" for i in range(80)]
    window.setProperty("slots", devices)
    QTest.qWait(260)
    assert window.property("pageCount") > 1
    window.resize(1940, 645)
    QTest.qWait(260)
    grid = value(window, "grid")
    assert grid["cols"] * grid["rows"] >= len(grid["indices"])
    assert child(window, "Slot-" + str(grid["indices"][-1])).y() < child(window, "Viewport").height()
    window.resize(1060, 660)
    QTest.qWait(260)
    window.updatePreferences({"mode": "free", "size": 260})
    QTest.qWait(240)
    viewport = child(window, "Viewport")
    assert window.property("pageCount") == 1 and window.property("scrolling")
    assert viewport.property("contentHeight") > viewport.height()
    width = child(window, "Slot-0").width()
    key(window, Qt.Key_Equal, Qt.ControlModifier)
    assert child(window, "Slot-0").width() > width
    key(window, Qt.Key_Minus, Qt.ControlModifier)
    assert child(window, "Slot-0").width() == width
    viewport.setProperty("contentY", viewport.property("contentHeight") - viewport.height())
    QTest.qWait(150)
    assert viewport.property("rowStart") > 0
    assert not mock.children_by_name(window, "quickdeskWallSlot-0")
    last = child(window, "Slot-79")
    assert last.property("deviceId") == devices[-1]
    assert 0 <= center(last).y() < window.height()
    assert len(mock.children_by_name(window, "quickdeskWallPreview")) < len(devices)
    key(window, Qt.Key_Equal, Qt.ControlModifier)
    assert viewport.property("contentY") > 0, "zoom preserves the scrolled region"
    key(window, Qt.Key_0, Qt.ControlModifier)
    assert value(window, "preferences")["mode"] == "auto"
    assert viewport.property("contentY") == 0 and value(window, "slots") == devices
    print("PASS: free zoom shortcuts, scrolling and bounded delegate creation")


def test_fixed_and_selection(window):
    devices = list("ABCDEFGHIJKLM")
    window.setProperty("slots", devices)
    QTest.qWait(240)
    QTest.mouseClick(window, Qt.LeftButton, Qt.NoModifier, center(child(window, "Options")))
    QTest.qWait(240)
    options = window.findChild(QObject, "quickdeskWallPreferences")
    assert options and options.property("opened")
    original = window.size()
    window.resize(650, 450)
    QTest.qWait(270)
    bar = window.findChild(QObject, "quickdeskWallOptionsScroll")
    assert bar and bar.isVisible() and bar.opacity() > 0.9, "quality settings must be discoverable below the fold"
    window.resize(original)
    QTest.qWait(150)
    options.setProperty("columns", 5)
    options.setProperty("rows", 2)
    mock.click_text(window, "Apply")
    mock.click_text(window, "Lock device positions")
    mock.click_text(window, "Done")
    assert window.property("fixedGrid") and window.property("gridSize") == 10
    assert window.property("columnCount") == 5 and window.property("pageCount") == 2
    # MouseArea.enabled is distinct from its inherited QQuickItem flag.
    handle = child(window, "Drag-A")
    assert not handle.property("enabled")
    QTest.mousePress(window, Qt.LeftButton, Qt.NoModifier, center(handle))
    QTest.mouseMove(window, point(window, 2), 30)
    QTest.mouseRelease(window, Qt.LeftButton, Qt.NoModifier, point(window, 2))
    assert not window.property("reorderingDevice") and value(window, "slots") == devices
    assert not window.replaceSlot(0, "")
    window.swapSlots(0, 2)
    assert value(window, "slots") == devices
    QTest.mouseClick(window, Qt.LeftButton, Qt.ControlModifier, point(window, 0))
    QTest.mouseClick(window, Qt.LeftButton, Qt.ShiftModifier, point(window, 2))
    assert value(window, "checkedDevices") == ["A", "B", "C"]
    key(window, Qt.Key_PageDown)
    assert window.property("pageIndex") == 1 and window.property("checkedElsewhere") == 3
    assert child(window, "Slot-10").property("deviceId") == "K"
    key(window, Qt.Key_A, Qt.ControlModifier)
    assert value(window, "checkedDevices") == devices
    key(window, Qt.Key_Escape)
    key(window, Qt.Key_PageUp)
    assert not value(window, "checkedDevices") and window.property("pageIndex") == 0
    QTest.mousePress(window, Qt.LeftButton, Qt.NoModifier, point(window, 0))
    QTest.mouseMove(window, point(window, 1), 30)
    QTest.mouseMove(window, point(window, 2), 30)
    QTest.mouseRelease(window, Qt.LeftButton, Qt.NoModifier, point(window, 2))
    assert value(window, "checkedDevices") == ["A", "B", "C"]
    key(window, Qt.Key_Escape)
    print("PASS: custom fixed grid, lock, cross-page selection, Ctrl/Shift and marquee")


def test_monitor(window):
    window.setGridSize(4)
    window.setProperty("slots", [str(i) for i in range(1, 15)])
    window.setPage(0)
    window.requestActivate()
    QTest.qWait(250)
    key(window, Qt.Key_F11)
    QTest.qWait(220)
    assert window.property("immersive")
    for y in (200, 4):
        QTest.mouseMove(window, QPointF(160, y).toPoint(), 30)
    assert window.property("chromeShown")
    QTest.mouseMove(window, QPointF(160, 200).toPoint(), 30)
    assert not window.property("chromeShown")
    key(window, Qt.Key_Escape)
    QTest.qWait(180)
    assert not window.property("immersive")
    window.setProperty("rotating", True)
    window.setProperty("failures", {"13": "failed"})
    QTest.qWait(80)
    assert not window.property("rotating")
    assert window.property("pageIndex") == 3 and window.property("selectedSlot") == 12
    incidents = window.findChild(QObject, "quickdeskWallIncidents")
    assert value(incidents, "current")[0]["id"] == "13"
    incidents.setProperty("filterIndex", 1)
    assert not value(incidents, "filtered")
    window.setProperty("failures", {})
    QTest.qWait(80)
    assert not value(incidents, "current") and value(incidents, "history")[0]["id"] == "13"
    window.setPage(0)
    print("PASS: fullscreen chrome and automatic pause at a newly failed device")


def test_focus(window, component):
    QTest.mouseDClick(window, Qt.LeftButton, Qt.NoModifier, point(window, 0))
    QTest.qWait(250)
    strip = child(window, "Strip")
    viewport = child(window, "Viewport")
    assert window.property("focusId") == "A" and strip.isVisible()
    assert strip.property("count") == 13 and strip.height() == viewport.height()
    second = strip.mapToScene(QPointF(strip.width() / 2, strip.property("step") * 1.5))
    QTest.mouseClick(window, Qt.LeftButton, Qt.NoModifier, second.toPoint())
    QTest.qWait(120)
    assert window.property("focusId") == "B"
    window.updatePreferences({"strip": "bottom", "ratio": 0.33})
    QTest.qWait(180)
    assert strip.width() == viewport.width() and strip.height() < viewport.height()
    key(window, Qt.Key_PageDown)
    assert window.property("focusId") == "C"
    window.togglePin()
    assert window.property("pinnedDevice") == "C"
    assert window.editGroup("new", "Different layout")
    window.updatePreferences({"mode": "free", "size": 360})
    window.selectGroup(0, None)
    QTest.qWait(200)
    assert window.property("focusId") == "C" and window.property("fixedGrid")
    assert window.property("lastOpened") == ""
    saved = json.loads(json.dumps(window.exportWallWorkspace().toVariant()))
    assert saved["groups"][1]["layout"]["mode"] == "free"
    window.close()
    restored = make_wall(component, saved)
    assert restored.property("zoomed") and restored.property("focusId") == "C"
    assert restored.property("gridSize") == 10 and value(restored, "preferences")["locked"]
    assert value(restored, "preferences")["strip"] == "bottom"
    assert value(restored, "preferences")["ratio"] == 0.33
    restored.togglePin()
    key(restored, Qt.Key_Escape)
    assert not restored.property("zoomed") and not restored.property("pinnedDevice")
    assert value(restored, "slots") == list("ABCDEFGHIJKLM") and not restored.property("lastOpened")
    restored.close()
    print("PASS: focus strip navigation, pinning, per-group settings and workspace round trip")


if __name__ == "__main__":
    app = QGuiApplication([])
    mock.load_offscreen_fonts()
    qmlRegisterType(mock.RtcStatus, "QuickDesk", 1, 0, "RtcStatus")
    qmlRegisterType(mock.FakeFrameProvider, "QuickDesk", 1, 0, "VideoFrameProvider")
    mock.manager = MultiDisplayClient()
    engine = QQmlEngine()
    engine.rootContext().setContextProperty("fakeClient", mock.manager)
    views = (Path(__file__).resolve().parents[2] / "QuickDesk/qml/views").as_uri()
    component = QQmlComponent(engine)
    component.setData(f"""
        import QtQuick
        import "{views}" as Views
        Views.ScreenWall {{
            clientManager: fakeClient
            fileBatch: Views.WallFileBatch {{ clientManager: fakeClient }}
            nameFor: function(id) {{ return "Device " + id }}
            property string lastOpened: ""
            openControl: function(id) {{ lastOpened = id }}
        }}
    """.encode(), QUrl("file:///quickdesk-wall-layout-test.qml"))
    wall = make_wall(component)
    test_auto(wall)
    test_displays(wall)
    test_free(wall)
    test_monitor(wall)
    test_fixed_and_selection(wall)
    test_focus(wall, component)
