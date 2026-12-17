"""Qt 6.8 control-window lifecycle smoke without a native remote connection."""
from screen_wall_smoke import FakeClientManager, FakeFrameProvider, RtcStatus, check, click_text, visible_text_item
from pathlib import Path
from PySide6.QtCore import QObject, Property, QSize, QTemporaryDir, QUrl, Signal, Slot
from PySide6.QtGui import QGuiApplication
from PySide6.QtQml import QQmlEngine, QQmlComponent, qmlRegisterType
from PySide6.QtTest import QTest
from PySide6.QtCore import QAbstractListModel, QPoint, QModelIndex
import screen_wall_smoke

ROOT = Path(__file__).resolve().parents[2] / "QuickDesk/qml/views"

class ConnectionModel(QAbstractListModel):
    countChanged = Signal()
    count = Property(int, lambda s: len(s.devices), notify=countChanged)
    def __init__(self, parent=None):
        super().__init__(parent)
        self.devices = []
        self.states = {}
    def roleNames(self):
        return {257: b'deviceId', 258: b'name', 259: b'state'}
    def rowCount(self, parent=QModelIndex()):
        return 0 if parent.isValid() else len(self.devices)
    def data(self, index, role):
        id = self.devices[index.row()]
        return self.states.get(id, "connecting") if role == 259 else id
    @Slot(str, result=int)
    def indexOf(self, id):
        return self.devices.index(id) if id in self.devices else -1
    @Slot(int, result=str)
    def deviceIdAt(self, i):
        return self.devices[i] if 0 <= i < len(self.devices) else ""
    @Slot(int, result=str)
    def stateAt(self, i):
        return self.states.get(self.deviceIdAt(i), "")
    @Slot(str, result=int)
    def addConnection(self, id):
        return self.insertConnection(id, len(self.devices))
    @Slot(str, int, result=int)
    def insertConnection(self, id, i):
        self.beginInsertRows(QModelIndex(), i, i)
        self.devices.insert(i, id)
        self.states[id] = "connecting"
        self.endInsertRows()
        self.countChanged.emit()
        return i
    @Slot(int)
    def removeConnection(self, i):
        if 0 <= i < len(self.devices):
            self.beginRemoveRows(QModelIndex(), i, i)
            self.states.pop(self.devices.pop(i))
            self.endRemoveRows()
            self.countChanged.emit()
    @Slot(str, str)
    def updateState(self, id, state):
        i = self.indexOf(id)
        if i >= 0:
            self.states[id] = state
            self.dataChanged.emit(self.index(i, 0), self.index(i, 0), [259])

class Config(QObject):
    pinned = Signal()
    remoteTabBarPinned = Property(bool, lambda s: True, notify=pinned)
    remoteDesktopMiniMapVisible = Property(bool, lambda s: False, constant=True)

class Frame(FakeFrameProvider):
    cursorChanged = Signal()
    cursorHotspot = Property(QPoint, lambda s: QPoint(), notify=cursorChanged)
    activeChanged = Signal()
    @Property(bool, notify=activeChanged)
    def active(self):
        return self._active
    @active.setter
    def active(self, value):
        if self._active != value:
            self._active = value
            self.activeChanged.emit()
    frameSizeChanged = Signal()
    ready_devices = set()
    def __init__(self, parent=None):
        super().__init__(parent)
        self.frameReceived.connect(self.frameSizeChanged.emit)

    frameSize = Property(QSize, lambda s: QSize(16, 16) if s._id in s.ready_devices else QSize(),
                         notify=frameSizeChanged)
    frameRate = Property(int, lambda s: 0, constant=True)
    hasCursor = Property(bool, lambda s: False, constant=True)

class Manager(FakeClientManager):
    keyboardCaptureStopped = Signal(str, str)
    performanceStatsUpdated = Signal(str, "QVariantMap")
    transferPriorityChanged = Signal(str, str)
    transferPriorityAvailable = Property(bool, lambda self: True, constant=True)
    priority = {}

    @Slot(str, result=str)
    def transferPriority(self, device):
        return self.priority.get(device, "auto")

    @Slot(str, str, result=bool)
    def setTransferPriority(self, device, mode):
        self.priority[device] = mode
        self.transferPriorityChanged.emit(device, mode)
        return True

    hostCapabilitiesChanged = Signal(str, bool, bool, bool, bool, bool)
    virtualDisplayStateChanged = Signal(str, "QVariantMap")
    displayListChanged = Signal(str, "QVariantList", int)
    routeChanged = Signal(str, "QVariantMap")
    fileTransferTasksChanged = Signal()
    fileTransferNotice = Signal(str, str)
    fileBrowserAvailabilityChanged = Signal()
    remoteFileBrowserDirectory = Signal(str, int, "QVariantMap")
    localFileBrowserDirectory = Signal(str, int, "QVariantMap")
    browser_targets = {}
    browser_batches = []
    browser_calls = []
    browser_busy = False

    @Slot(str, result=str)
    def fileBrowserTarget(self, device):
        return self.browser_targets.get(device, "")

    @Slot(str, result=bool)
    def fileBrowserBusy(self, target):
        return self.browser_busy and target in self.browser_targets.values()

    @Slot(str, result=bool)
    def fileBrowserCanStart(self, target):
        return not self.browser_busy and target in self.browser_targets.values()

    @Slot(str, int, str)
    def listLocalFileBrowserDirectory(self, target, request, directory):
        self.browser_calls.append((target, False, directory))
        self.localFileBrowserDirectory.emit(target, request, dict(ok=True, directory="local-dir",
            displayPath="/test/local", canReceive=True,
            entries=[dict(id="local-example", name="Local example.txt", directory=False)]))

    @Slot(str, int, str)
    def listRemoteFileBrowserDirectory(self, target, request, directory):
        self.browser_calls.append((target, True, directory))
        self.remoteFileBrowserDirectory.emit(target, request, dict(ok=True, directory="remote-dir",
            displayPath="Remote test folder", canReceive=True,
            entries=[dict(id="remote-example", name="Remote example.txt", directory=False)]))

    @Slot(str, bool, "QVariantList", str, result="QStringList")
    def startFileBrowserBatch(self, target, upload, files, directory):
        self.browser_batches.append((target, upload, files, directory))
        self.browser_busy = True
        self.tasks = [{"taskId": "mock-job", "deviceId": "A", "status": "uploading",
                       "progress": .5, "filename": "Local example.txt"}]
        self.fileTransferTasksChanged.emit()
        return ["mock-job"]

    cursorShapeChanged = Signal(str, int, int, int, int, bytes)
    videoLayoutChanged = Signal(str, int, int)
    audioEnabledChanged = Signal(str, bool)
    connectionAdded = Signal(str)
    errorOccurred = Signal(str, str, str)
    disconnects = []
    releases = []
    audio = {}
    tasks = []
    fileTransferTasks = Property("QVariantList", lambda s: s.tasks, notify=fileTransferTasksChanged)
    keyboardCaptureSupported = Property(bool, lambda s: False, constant=True)

    group_geometry = {}
    group_events = []
    group_releases = []
    file_pastes = []
    mock_paste_file = False

    @Slot(str, result=bool)
    def pasteFilesFromClipboard(self, device):
        if not self.mock_paste_file:
            return False
        self.file_pastes.append(device)
        return True

    @Slot(str, result="QVariantMap")
    def groupInputTarget(self, device):
        return self.group_geometry.get(device, {}) if self.devices.get(device) == "connected" else {}

    @Slot(str, str)
    def releaseGroupInput(self, device, token):
        if self.group_geometry.get(device, {}).get("token") == token:
            self.group_releases.append(device)

    @Slot(str, int, int)
    def sendMouseMove(self, device, x, y):
        self.group_events.append(("move", device, x, y))

    @Slot(str, int, int, int)
    def sendMousePress(self, device, x, y, button):
        self.group_events.append(("press", device, x, y, button))

    @Slot(str, int, int, int)
    def sendMouseRelease(self, device, x, y, button):
        self.group_events.append(("release", device, x, y, button))

    @Slot(str, int, int)
    def sendKeyPress(self, device, code, locks):
        self.group_events.append(("keyPress", device, code, locks))

    @Slot(str, int, int)
    def sendKeyRelease(self, device, code, locks):
        self.group_events.append(("keyRelease", device, code, locks))

    @Slot(str, result=str)
    def connectionServerUrl(self, device):
        return "wss://mock.example/a"

    @Slot(str, QObject, bool)
    def setKeyboardCapture(self, device, _window, enabled):
        pass
    @Slot(str)
    def releaseAllInput(self, device):
        self.releases.append(device)
    @Slot(str)
    def disconnectFromHost(self, device):
        self.disconnects.append(device)
        self.remove(device)
    @Slot(str, result=bool)
    def audioEnabled(self, device):
        return self.audio.get(device, True)
    @Slot(str, bool)
    def setAudioEnabled(self, device, enabled):
        self.audio[device] = enabled
        self.audioEnabledChanged.emit(device, enabled)

class Controller(QObject):
    trustConfirmationRequested = Signal(str, str, str, str, str, "QStringList", int)
    trustEmergencyStopActivated = Signal(str)
    trustEmergencyStopDeactivated = Signal()
    deviceRecorder = Property(QObject, lambda s: s, constant=True)
    recordingChanged = Signal()

    def __init__(self, parent=None):
        super().__init__(parent)
        self.recording_device = ""
        self.recording_calls = []

    recording = Property(bool, lambda s: bool(s.recording_device), notify=recordingChanged)

    @Slot(str)
    def startRecording(self, device_id):
        self.recording_calls.append(("start", device_id))
        self.recording_device = device_id
        self.recordingChanged.emit()

    @Slot()
    def stopRecording(self):
        self.recording_calls.append(("stop", self.recording_device))
        self.recording_device = ""
        self.recordingChanged.emit()

if __name__ == "__main__":
    app = QGuiApplication([])
    app.setOrganizationName("QuickDeskWorkspaceTest")
    settings = QTemporaryDir()
    from PySide6.QtCore import QSettings
    QSettings.setPath(QSettings.IniFormat, QSettings.UserScope, settings.path())
    QSettings.setDefaultFormat(QSettings.IniFormat)
    engine = QQmlEngine()
    manager = Manager()
    screen_wall_smoke.manager = manager
    controller = Controller()
    for cls, alias in [(Manager, "ClientManager"), (Config, "ConfigViewModel"),
                       (Frame, "VideoFrameProvider"), (ConnectionModel, "ConnectionListModel"),
                       (RtcStatus, "RtcStatus")]:
        qmlRegisterType(cls, "QuickDesk", 1, 0, alias)
    engine.rootContext().setContextProperty("mainController", controller)
    engine.rootContext().setContextProperty("fakeClient", manager)
    component = QQmlComponent(engine, QUrl.fromLocalFile(str(ROOT / "RemoteWindow.qml")))
    tabbed = component.createWithInitialProperties({"clientManager":manager,"mainController":controller})
    check(tabbed is not None, component.errorString())
    detached = component.createWithInitialProperties({"clientManager":manager, "mainController":controller,"detachedDeviceId":"A"})
    check(detached is not None, component.errorString())
    tabbed.addConnection("A")
    manager.videoLayoutChanged.emit("A", 1280, 720)
    manager.displayListChanged.emit("A", [{"width": 1280, "height": 720, "positionX": -1280, "positionY": 0}], 0)
    tabbed.show()
    QTest.qWait(25)
    browser = tabbed.findChild(QObject, "quickdeskFileBrowserWindow")
    tools = tabbed.findChild(QObject, "quickdeskSessionTools")
    check(browser is not None and tools is not None, "production window and menu exist")
    priority = tabbed.findChild(QObject, "quickdeskTransferPriority")
    check(priority is not None and priority.property("currentIndex") == 0, "default priority is automatic")
    manager.setTransferPriority("A", "control")
    check(priority.property("currentIndex") == 1, "priority follows the active session")
    manager.setTransferPriority("B", "transfer")
    check(priority.property("currentIndex") == 1, "a background transfer cannot change this setting")
    manager.performanceStatsUpdated.emit("A", {"filePacingMs": 35})
    check(tabbed.getPerformanceStats("A").toVariant().get("filePacingMs") == 35, "retain measured file pacing")
    overlay = tabbed.findChild(QObject, "quickdeskVideoStatsOverlay")
    rows = {item.property("label"): item for item in overlay.findChildren(QObject)
            if item.metaObject().indexOfProperty("label") >= 0}
    for key in ("Total", "Frame Rate", "Bandwidth", "Input RTT", "Packet Rate"):
        check(rows[key].property("value") == "—", f"missing sample for {key}")
    manager.performanceStatsUpdated.emit("A", {"frameRate": 0, "bandwidthKbps": 0,
                                                "packetRate": 0, "totalLatencyMs": 0})
    check(rows["Frame Rate"].property("value") == "0 fps", "idle video reports zero frames")
    check(rows["Bandwidth"].property("value") == "0 Kbps", "idle video reports zero bandwidth")
    check(rows["Total"].property("value") == "—", "no timing metadata yet")
    manager.performanceStatsUpdated.emit("A", {"hasFrameStats": False, "frameRate": 30, "bandwidthKbps": 0})
    check(rows["Frame Rate"].property("value") == "30 fps", "render rate independent of metadata")
    check(rows["Bandwidth"].property("value") == "—", "no bandwidth without packet metadata")
    manager.performanceStatsUpdated.emit("A", {"hasLatency": True, "totalLatencyMs": 0,
                                                "hasInputRtt": True, "inputRoundtripMs": 0})
    check(rows["Total"].property("value") == "0.0 ms", "measured zero latency")
    check(rows["Input RTT"].property("value") == "0.0 ms", "measured zero input RTT")
    manager.performanceStatsUpdated.emit("A", {"frameRate": 30, "totalLatencyMs": 31.5})
    check(rows["Total"].property("value") == "31.5 ms", "latency appears when measured")
    check(rows["Bandwidth"].property("value") == "—", "partial samples clear absent counters")
    check(not tools.property("supportsFileBrowser"), "older transport keeps legacy file menu only")
    tabbed.openFileBrowser()
    check(not browser.property("visible") and not manager.browser_calls, "old peer does not browse")
    manager.browser_targets["A"] = "file-session-A"
    manager.fileBrowserAvailabilityChanged.emit()
    check(tools.property("supportsFileBrowser"), "negotiated peer exposes file manager")
    tools.showFileBrowserRequested.emit()
    QTest.qWait(90)
    check(browser.property("visible") and len(manager.browser_calls) == 2, "menu routes both panes")
    click_text(browser, "Local example.txt")
    click_text(browser, "Send to Remote (1)")
    check(manager.browser_batches == [("file-session-A", True, ["local-example"], "remote-dir")],
          "production wiring sends exact IDs to ClientManager controller")
    check(visible_text_item(browser, "50%") is not None, "selected job progress is visible")
    check(browser.property("transferBusy"), "folder navigation is locked while dispatching a batch")
    manager.browser_busy = False
    manager.tasks = []
    manager.fileTransferTasksChanged.emit()
    check(not browser.property("transferBusy"), "folder navigation unlocks after the batch")
    manager.browser_targets.clear()
    manager.fileBrowserAvailabilityChanged.emit()
    check(not browser.property("visible"), "revoked session closes the file browser")
    snapshot = tabbed.captureWindowState("A")
    tabbed.removeConnection(0)
    release_count = manager.releases.count("A")
    detached.addConnection("A")
    detached.restoreWindowState("A", snapshot)
    detached.show()
    QTest.qWait(25)
    check(detached.captureWindowState("A").toVariant()["remoteOffsetX"] == -1280, "secondary display offset was lost")
    check("A" not in manager.disconnects, "moving must not disconnect")
    check(not tabbed.isVisible() and detached.isVisible(), "last emptied workspace should close")
    check(manager.releases.count("A") == release_count, "stale tab must not release the new input owner")
    manager.tasks = [{"taskId": "upload-A", "deviceId": "A", "status": "uploading"}]
    manager.fileTransferTasksChanged.emit()
    check(detached.hasActiveTransfer("A"), "active file is visible to detached controls")
    detached.close()
    check(detached.isVisible() and not manager.disconnects, "close must ask before interrupting a transfer")
    manager.tasks = []
    manager.fileTransferTasksChanged.emit()
    detached.close()
    check(manager.disconnects == ["A"], "closing detached view disconnects that device once")
    print("PASS: real RemoteWindow state handoff, empty close and no duplicate disconnect")
