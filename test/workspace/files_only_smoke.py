"""Use the real file browser with a synthetic session and no control view."""
from pathlib import Path
from PySide6.QtCore import QUrl, Signal, Slot
from PySide6.QtGui import QGuiApplication
from PySide6.QtQml import QQmlComponent, QQmlEngine
from PySide6.QtTest import QTest
from control_window_smoke import Manager
from screen_wall_smoke import load_offscreen_fonts


class FileClient(Manager):
    role = "pending"
    sessionRoleChanged = Signal(str, str)
    token = "test-connection"
    priorities = []

    @Slot(str, str, result=bool)
    def setTransferPriority(self, device, mode):
        self.priorities.append((device, mode))
        return True

    @Slot(str, result=str)
    def sessionToken(self, device):
        return self.token

    @Slot(str, result=str)
    def sessionRole(self, device):
        return self.role


app = QGuiApplication([])
load_offscreen_fonts()
client = FileClient()
engine = QQmlEngine()
engine.rootContext().setContextProperty("fake", client)
views = (Path(__file__).resolve().parents[2] / "QuickDesk/qml/views").as_uri()
component = QQmlComponent(engine)
component.setData(f"""
import QtQuick
import "{views}" as Views
Views.StandaloneFiles {{
    manager: fake
    nameFor: id => id
    property int disconnected: 0
    disconnect: id => ++disconnected
    function closeFiles() {{ opened.A.close() }}
}}
""".encode(), QUrl("file:///files-only.qml"))
router = component.create()
assert router is not None, component.errorString()
client.browser_targets["A"] = client.token
router.start("A")
QTest.qWait(100)
assert not client.browser_calls and not client.priorities
client.role = "file"
client.sessionRoleChanged.emit("A", "file")
QTest.qWait(140)
assert len(client.browser_calls) == 2 and client.priorities == [("A", "transfer")]
assert all(w.objectName() == "quickdeskFileBrowserWindow" for w in app.topLevelWindows() if w.isVisible())
assert router.activate("A")
client.token = "replacement"
client.fileBrowserAvailabilityChanged.emit()
QTest.qWait(80)
assert not router.activate("A") and router.property("disconnected") == 0
client.browser_targets["A"] = client.token
router.start("A")
QTest.qWait(100)
router.closeFiles()
QTest.qWait(80)
assert router.property("disconnected") == 1
print("PASS: file-only session requires grant, preserves replacement and disconnects only its owned session")
