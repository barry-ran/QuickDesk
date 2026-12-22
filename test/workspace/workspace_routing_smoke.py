"""Exercise QuickDesk's workspace routing with real QML and fake sessions.

Unrelated account, MCP, resource and tray services are not available here.
Use a native Windows or macOS Debug build to verify actual input, video and transfers.
"""
from control_window_smoke import Config, ConnectionModel, Controller, Frame, Manager, ROOT
from screen_wall_smoke import RtcStatus, check, click_text, click_menu_text, children_by_name, visible_text_item, visual_items
import screen_wall_smoke
from enum import IntEnum

from PySide6.QtCore import QCoreApplication, QEvent, QObject, Property, QPointF, Qt, QEnum, QSettings, QTemporaryDir, QUrl, Signal, Slot
from PySide6.QtGui import QGuiApplication, QKeyEvent
from PySide6.QtQml import QQmlComponent, QQmlEngine, qmlRegisterType
from PySide6.QtTest import QTest

class ProcessStatus(QObject):
    class Status(IntEnum):
        NotStarted=0
        Starting=1
        Running=2
        Failed=3
        Restarting=4
    QEnum(Status)

class Cloud(QObject):
    views_visible = False
    deviceViewsVisible = Property(bool, lambda s: s.views_visible,
                                   lambda s, value: setattr(s, "views_visible", value))
    refresh_checks = 0

    @Slot()
    def refreshDevicesIfStale(self):
        self.refresh_checks += 1

    myDevices = Property("QVariantList", lambda s: [
        {"device_id": "X", "online": True, "logged_in": True},
        {"device_id": "Y", "online": True, "logged_in": True},
        {"device_id": "Z", "online": False, "logged_in": False}], constant=True)
    @Slot(str, result=str)
    def getDeviceAccessCode(self, device):
        return "fake-access-code" if device in "XY" or device.startswith("Queue") else ""
    myFavorites = Property("QVariantList", lambda s: [], constant=True)
    @Slot(str, result=str)
    def getDeviceDisplayName(self, id):
        return f"Host {id}"

cloud = Cloud()
class DesktopManager(Manager):
    role_changes = {}
    sessionRoleChanged = Signal(str, str)

    @Slot(str, result=str)
    def sessionToken(self, device):
        return device + "-session" if self.devices.get(device) == "connected" else ""

    @Slot(str, result=str)
    def sessionRole(self, device):
        return self.role_changes.get(device, "control")

    @Slot(str, str, result=bool)
    def requestSessionRole(self, device, role):
        self.role_changes[device] = role
        self.sessionRoleChanged.emit(device, role)
        return True

fake_events = DesktopManager()
class ScreenGeometry(QObject):
    @Slot(QObject, result="QVariantMap")
    def frameMarginsForWindow(self, window):
        return {"valid": True, "left": 8, "top": 36, "right": 8, "bottom": 8}

    @Slot(QObject, result="QVariantMap")
    def availableGeometryForWindow(self, window):
        geometry = window.screen().availableGeometry()
        return {"valid": True, "x": geometry.x(), "y": geometry.y(),
                "width": geometry.width(), "height": geometry.height()}


class Keyboard(QObject):
    @Slot(result=int)
    def getLastNativeKeycode(self):
        return 30

    @Slot(result=int)
    def getLockStates(self):
        return 0


class Account(QObject):
    loginStateChanged = Signal()
    uid = 7
    isLoggedIn = Property(bool, lambda s: True, notify=loginStateChanged)
    userId = Property(int, lambda s: s.uid, notify=loginStateChanged)

class Server(QObject):
    serverUrlChanged = Signal()
    address = "wss://mock.example/a"
    serverUrl = Property(str, lambda s: s.address, notify=serverUrlChanged)

account = Account()
server = Server()

class GrantedAccess(QObject):
    targetsChanged = Signal()
    grantedDevices = Property("QVariantList", lambda s: [
        {"device_id": "123456781", "role": "view", "expires_at": 1900000000000},
        {"device_id": "123456782", "role": "file", "expires_at": 1900000000000}
    ], notify=targetsChanged)
    trustedTargets = Property("QStringList", lambda s: ["123456781", "123456782"], notify=targetsChanged)

    @Slot(str)
    def inspect(self, device):
        pass

class MainController(Controller):
    initializationFailed = Signal(str)
    deviceIdChanged = Signal()
    accessCodeChanged = Signal()
    presetLoadFailed = Signal(str)
    forceUpgradeRequired = Signal(str)
    requestShowRemoteWindow = Signal(str)
    clientManager = Property(Manager, lambda s: fake_events, constant=True)
    cloudDeviceManager = Property(Cloud, lambda s: cloud, constant=True)
    deviceId = Property(str, lambda s: "SELF", notify=deviceIdChanged)
    accessCode = Property(str, lambda s: "", notify=accessCodeChanged)
    authManager = Property(QObject, lambda s: account, constant=True)
    serverManager = Property(QObject, lambda s: server, constant=True)
    remoteDeviceManager = Property(QObject, lambda s: None, constant=True)
    starts = []
    codes = []
    cancels = []
    accessChanged = Signal()
    grants = None
    access = Property(QObject, lambda s: s.grants, notify=accessChanged)
    trusted_calls = []
    lan_calls = []

    @Slot(str, str, str, str, int, result=str)
    def connectWithAccess(self, device, method, role, password, days):
        self.trusted_calls.append((device, method, role, password, days))
        return ""

    @Slot(str, str, result=str)
    def connectVerifiedLan(self, device, request):
        self.lan_calls.append((device, request))
        return device if request == "verified-test" else ""

    @Slot(str, str, result=str)
    def connectToRemoteHost(self, device, code):
        self.codes.append(code)
        self.starts.append(device)
        return device

    @Slot(str)
    def disconnectFromRemoteHost(self, device):
        self.cancels.append(device)
        if device in fake_events.devices:
            fake_events.disconnectFromHost(device)
    hostManager = Property(QObject, lambda s: None, constant=True)
    @Slot()
    def initialize(self):
        pass
    @Slot()
    def shutdown(self):
        pass

if __name__ == "__main__":
    app = QGuiApplication([])
    screen_wall_smoke.load_offscreen_fonts()
    app.setOrganizationName("QuickDeskWorkspaceTest")
    settings = QTemporaryDir()
    QSettings.setPath(QSettings.IniFormat, QSettings.UserScope, settings.path())
    QSettings.setDefaultFormat(QSettings.IniFormat)
    engine = QQmlEngine()
    screen_wall_smoke.manager = fake_events
    for cls, alias in [(Manager, "ClientManager"), (Config, "ConfigViewModel"),
                       (Frame, "VideoFrameProvider"), (ConnectionModel, "ConnectionListModel"),
                       (RtcStatus, "RtcStatus"), (MainController, "MainController"),
                       (ProcessStatus,"ProcessStatus"), (ProcessStatus,"ServerStatus"),
                       (ProcessStatus,"HostLaunchMode")]:
        qmlRegisterType(cls, "QuickDesk", 1, 0, alias)
    geometry = ScreenGeometry()
    engine.rootContext().setContextProperty("ScreenGeometryProvider", geometry)
    engine.rootContext().setContextProperty("APP_VERSION", "0.0.0")
    keyboard = Keyboard()
    engine.rootContext().setContextProperty("KeyboardStateTracker", keyboard)
    component = QQmlComponent(engine,QUrl.fromLocalFile(str(ROOT / "MainWindow.qml")))
    main = component.create()
    check(main is not None, component.errorString())
    page = main.findChild(QObject, "quickdeskRemoteControlPage")
    progress = main.findChild(QObject, "quickdeskConnectionDiagnostics")
    check(page is not None and progress is not None, "production diagnostics wiring exists")
    page.connectWithCredentials("123456789", "dummy", "control")
    QTest.qWait(80)
    attempt = main.controlWindowFor("123456789")
    check(attempt and progress.pending("123456789"), "manual attempt opens progress")
    fake_events.connectionStateChanged.emit("unrelated", "connected", {})
    check(page.property("connectingDevice") == "123456789", "another device never dismisses progress")
    progress.cancel("123456789")
    QTest.qWait(100)
    check(not main.controlWindowFor("123456789") and not page.property("connectingDevice"),
          "cancel removes only its own pending tab")
    check(MainController.cancels[-1:] == ["123456789"], "cancel reaches pending credential verification")
    MainController.cancels.clear()
    MainController.starts.clear()
    MainController.codes.clear()
    print("PASS: progress cancellation and cross-device isolation")
    page.connectRequested.emit("123456780", "", "control", "lan", 0, "no-handoff")
    QTest.qWait(80)
    check(progress.summary("123456780").startswith("LAN verification succeeded"),
          "known verified LAN failure must not tell the user to check the code")
    check(visible_text_item(main, progress.summary("123456780")),
          "the verified-start failure is shown in the main window")
    check(not page.property("connectingDevice") and not main.controlWindowFor("123456780"),
          "failed LAN launch releases the form without opening a workspace")
    page.connectRequested.emit("123456780", "", "control", "lan", 0, "verified-test")
    QTest.qWait(80)
    check(MainController.lan_calls == [("123456780", "no-handoff"), ("123456780", "verified-test")],
          "each LAN attempt routes once through the request-bound method")
    check(not MainController.starts and not MainController.trusted_calls,
          "LAN launch never falls through to cloud connection")
    check(main.controlWindowFor("123456780"), "successful LAN launch opens the workspace")
    page.connectRequested.emit("123456780", "", "control", "lan", 0, "verified-test")
    check(len(MainController.lan_calls) == 2, "a duplicate pending LAN launch is not dispatched")
    progress.cancel("123456780")
    MainController.cancels.clear()
    print("PASS: LAN launch routes by request and failed handoff has a visible reason")
    check(main.showRemoteWindow("A", False), "open A")
    check(main.showRemoteWindow("B", False), "open B")
    def click_tools_action(window, label):
        tools = children_by_name(window, "quickdeskSessionTools")[0]
        pos = tools.mapToScene(QPointF(tools.width() / 2, tools.height() / 2)).toPoint()
        QTest.mouseClick(window, Qt.LeftButton, Qt.NoModifier, pos)
        QTest.qWait(220)
        def inside_menu(item):
            while item:
                if item.objectName() == "quickdeskSessionToolsMenu":
                    return True
                item = item.parentItem()
            return False

        row = next((item for item in visual_items(window)
                    if item.isVisible() and item.property("text") == label
                    and inside_menu(item)), None)
        check(row is not None, "session tools must expose " + label)
        pos = row.mapToScene(QPointF(row.width() / 2, row.height() / 2)).toPoint()
        QTest.mouseClick(window, Qt.LeftButton, Qt.NoModifier, pos)
        QTest.qWait(220)

    control = main.controlWindowFor("A")
    control.requestActivate()
    QTest.qWait(40)
    check(not main.isActive() and cloud.deviceViewsVisible,
          "an unfocused main window must keep polling device status")
    control.setProperty("currentTabIndex", 0)
    # Background jobs update the transfer badge but never open the modal drawer.
    drawer = control.findChild(QObject, "quickdeskFileTransferDrawer")
    check(drawer is not None, "real remote window exposes its transfer drawer")
    fake_events.tasks = [{"taskId": "background-upload", "deviceId": "A",
                          "filename": "test.dat", "direction": "upload",
                          "status": "uploading", "progress": 0.4}]
    fake_events.fileTransferTasksChanged.emit()
    QTest.qWait(100)
    check(control.property("activeTransferCount") == 1 and not drawer.property("visible"),
          "a shared task update must not cover the remote view")
    control.resize(640, 480)
    QTest.qWait(100)
    fake_events.hostCapabilitiesChanged.emit("A", False, False, True, False, False)
    click_tools_action(control, "Transfers (1)")
    QTest.qWait(200)
    check(drawer.property("visible") and visible_text_item(control, "test.dat") is not None,
          "the existing transfer panel still opens on request with the current task")
    drawer.close()
    QTest.qWait(260)
    fake_events.tasks[0]["status"] = "complete"
    fake_events.tasks += [{"taskId": "second-upload", "deviceId": "B",
                           "filename": "second.dat", "status": "queued"}]
    fake_events.fileTransferTasksChanged.emit()
    QTest.qWait(100)
    check(control.property("activeTransferCount") == 1 and not drawer.property("visible"),
          "new transfers in another tab must not reopen a manually closed drawer")
    fake_events.tasks = []
    fake_events.fileTransferTasksChanged.emit()
    print("PASS: background file transfer updates are non-intrusive; manual details still open")
    recorder = control.property("mainController")
    Frame.ready_devices.add("A")
    fake_events.frames.add("A")
    fake_events.state("A", "connected")
    fake_events.videoFrameReady.emit("A", 0)
    QTest.qWait(60)

    control.resize(640, 480)
    QTest.qWait(160)
    tab = children_by_name(control, "quickdeskRemoteTab-A")[0]
    # Reveal the tab bar if the auto-hide timer started during fixture setup.
    QTest.mouseMove(control, QPointF(120, 2).toPoint())
    QTest.qWait(240)
    pos = tab.mapToScene(QPointF(max(32, tab.width()/2), tab.height()/2)).toPoint()
    QTest.mouseClick(control, Qt.RightButton, Qt.NoModifier, pos)
    QTest.qWait(220)
    check(visible_text_item(control, "Move to Separate Window") is not None
          and visible_text_item(control, "Add to Screen Wall") is not None,
          "right-click uses the themed tab menu")
    QTest.keyClick(control, Qt.Key_Escape)
    QTest.qWait(200)
    check(visible_text_item(control, "Move to Separate Window") is None
          and control.property("tabCount") == 2, "Escape closes menu without operating a tab")

    def check_former_record_button_area(window):
        if window.width() < 300 or window.height() < 150:
            window.resize(640, 480)
            QTest.qWait(35)
        # The deleted 34×34 overlay was centered at x=41 and shared its
        # top offset with the tools button. Stretch the synthetic square frame
        # so those coordinates are in the remote content rather than letterbox.
        view = next(item for item in visual_items(window)
                    if item.isVisible() and item.property("deviceId") == "A"
                    and item.property("hasVideo"))
        previous_mode = view.property("displayMode")
        view.setProperty("displayMode", 2)
        QTest.qWait(35)
        tools = children_by_name(window, "quickdeskSessionTools")[0]
        point = QPointF(41, tools.y() + 17).toPoint()
        edge = point + QPointF(24, 18).toPoint()
        sent = len(fake_events.group_events)
        QTest.mouseClick(window, Qt.LeftButton, Qt.NoModifier, point)
        QTest.mousePress(window, Qt.LeftButton, Qt.NoModifier, point)
        QTest.mouseMove(window, edge, 20)
        QTest.mouseRelease(window, Qt.LeftButton, Qt.NoModifier, edge)
        new_events = [event[0] for event in fake_events.group_events[sent:] if event[1] == "A"]
        check([kind for kind in new_events if kind != "move"] ==
              ["press", "release", "press", "release"] and "move" in new_events,
              f"the former overlay area must forward both click and drag to the host: {new_events}, {point}")
        view.setProperty("displayMode", previous_mode)

    check_former_record_button_area(control)
    control.changeSessionRole()
    QTest.qWait(120)
    check(control.property("currentRole") == "view", "a live session can explicitly switch to view only")
    before_view = len(fake_events.group_events)
    QTest.mouseClick(control, Qt.LeftButton, Qt.NoModifier, QPointF(control.width()/2, control.height()/2).toPoint())
    check(len(fake_events.group_events) == before_view, "view-only clicks never reach the host")
    control.changeSessionRole()
    QTest.qWait(100)
    check(control.property("currentRole") == "control", "grant re-enables the same session")
    # The test video is square. Both sides of this wide view are letterboxed.
    control.resize(920, 520)
    QTest.qWait(80)
    mid = QPointF(460, 260).toPoint()
    outside = QPointF(10, 260).toPoint()
    before_drag = len(fake_events.group_events)
    QTest.mousePress(control, Qt.RightButton, Qt.NoModifier, mid)
    QTest.mouseMove(control, outside, 20)
    QTest.mouseRelease(control, Qt.RightButton, Qt.NoModifier, outside)
    QTest.mousePress(control, Qt.LeftButton, Qt.NoModifier, outside)
    QTest.mouseRelease(control, Qt.LeftButton, Qt.NoModifier, mid)
    pairs = [row for row in fake_events.group_events[before_drag:] if row[0] in ("press", "release")]
    check([row[0] for row in pairs] == ["press", "release"] and pairs[0][1:] == pairs[1][1:],
          f"black bars must preserve valid press/release pairs and ignore unmatched releases: {pairs}")
    click_tools_action(control, "Start recording")
    indicator = children_by_name(control, "quickdeskRecordingIndicator")[0]
    check(recorder.recording_calls == [("start", "A")] and indicator.isVisible(),
          "menu starts recording the active tab and shows status inside the tools button")
    check_former_record_button_area(control)
    click_tools_action(control, "Stop recording and upload")
    check(recorder.recording_calls[-1] == ("stop", "A") and not indicator.isVisible(),
          "menu stops the original recording and resets the indicator")
    click_tools_action(control, "Move to Separate Window")
    detached = main.controlWindowFor("A")
    check(detached and detached.property("detachedDeviceId") == "A", "A should move out")
    check(main.controlWindowFor("B") != detached, "B should stay in old workspace")
    fake_events.videoFrameReady.emit("A", 0)
    QTest.qWait(45)
    check_former_record_button_area(detached)
    detached.toggleFullscreen()
    QTest.qWait(100)
    check_former_record_button_area(detached)
    click_tools_action(detached, "Start recording")
    QTest.keyClick(detached, Qt.Key_R, Qt.ControlModifier | Qt.ShiftModifier)
    QTest.qWait(20)
    check(recorder.recording_calls == [("start", "A"), ("stop", "A"),
                                       ("start", "A"), ("stop", "A")],
          "detached fullscreen exposes the same menu and recording shortcut")
    detached.toggleFullscreen()
    QTest.qWait(100)
    # Release the test frame before reusing the workspace in later scenarios.
    Frame.ready_devices.discard("A")
    fake_events.frames.discard("A")
    del indicator, recorder
    click_tools_action(detached, "Move Back to Tabs")
    print("PASS: recording menu and shortcut, status, and input through former overlay")
    check(main.controlWindowFor("A") == main.controlWindowFor("B"), "tools action must dock")
    main.moveControlWindow("A", True)
    detached = main.controlWindowFor("A")
    main.addDeviceToWall("A")
    wall = main.property("screenWall")
    check(wall.containsDevice("A") and main.showOrSwitchToDevice("A"), "add existing connection")
    check(main.controlWindowFor("A") == detached, "preview must not create another control window")
    main.hide()
    detached.requestActivate()
    QTest.qWait(40)
    check(not wall.isActive() and cloud.deviceViewsVisible,
          "a visible wall keeps polling even when the main window is hidden")
    wall.showMinimized()
    QTest.qWait(40)
    check(not cloud.deviceViewsVisible, "minimized wall and hidden main window use tray polling")
    checks = cloud.refresh_checks
    wall.showNormal()
    wall.requestActivate()
    QTest.qWait(40)
    check(cloud.deviceViewsVisible and cloud.refresh_checks > checks,
          "restoring an existing wall immediately checks device status")
    main.show()
    fake_events.tasks = [{"taskId":"a","deviceId":"A","status":"uploading"}]
    fake_events.fileTransferTasksChanged.emit()
    wall.close()
    QTest.qWait(25)
    check(cloud.deviceViewsVisible, "closing the wall preserves main-window polling")
    print("PASS: unfocused, minimized and restored device views")
    check(not fake_events.disconnects and detached.isVisible() and detached.hasActiveTransfer("A"),
          "closing the wall must preserve detached controls and upload")
    detached.resize(580, 400)
    QTest.qWait(25)
    main.moveControlWindow("A", False)
    check(main.controlWindowFor("A") == main.controlWindowFor("B"), "A and B must share workspace after docking")
    model = main.controlWindowFor("A").findChild(ConnectionModel)
    check([model.deviceIdAt(0), model.deviceIdAt(1)] == ["A", "B"], "docking should restore original sequence")
    main.moveControlWindow("A", True)
    main.moveControlWindow("B", True)
    main.moveControlWindow("B", False)
    main.moveControlWindow("A", False)
    model = main.controlWindowFor("A").findChild(ConnectionModel)
    check([model.deviceIdAt(0), model.deviceIdAt(1)] == ["A", "B"], "order survives two detached windows docking in reverse")

    main.moveControlWindow("A", True)
    moved = main.controlWindowFor("A")
    check(moved.width() == 580, "detached window width should be restored")
    moved.setPosition(-4000, -3000)
    QTest.qWait(40)
    main.moveControlWindow("A", False)
    main.moveControlWindow("A", True)
    moved = main.controlWindowFor("A")
    screen_rect = moved.screen().availableGeometry()
    check(moved.x() >= screen_rect.x() + 8 and moved.y() >= screen_rect.y() + 36,
          "saved off-screen placement must come back with its title bar reachable")
    main.moveControlWindow("A", False)
    main.addDeviceToWall("A")
    wall = main.property("screenWall")
    main.controlWindowFor("A").requestTabClose("A")
    check(not fake_events.disconnects and fake_events.audio.get("A") is False, "A should remain on wall as a silent preview")
    main.showOrSwitchToDevice("A")
    check(fake_events.audio["A"] is True, "reopening controls should restore audio")
    main.controlWindowFor("A").requestTabClose("A")
    wall.close()
    check(not fake_events.disconnects, "an active transfer must survive even without its control window")
    fake_events.tasks = []
    fake_events.fileTransferTasksChanged.emit()
    check(fake_events.disconnects == ["A"], "after transfer completes, only the unused A session is closed")
    remaining = main.controlWindowFor("B")
    fake_events.tasks = [{"taskId":"b","deviceId":"B","status":"uploading"}]
    fake_events.fileTransferTasksChanged.emit()
    remaining.resize(640, 480)
    remaining.requestTabClose("B")
    QTest.qWait(200)
    check(visible_text_item(remaining, "File Transfer in Progress") is not None
          and remaining.property("tabCount") == 1, "themed modal protects active upload")
    click_text(remaining, "Cancel")
    check(remaining.property("tabCount") == 1 and "B" not in fake_events.disconnects,
          "cancel must leave the session alone")
    remaining.requestTabClose("B")
    QTest.qWait(200)
    click_text(remaining, "OK")
    QTest.qWait(50)
    check("B" in fake_events.disconnects, "explicit confirmation closes the original tab")
    fake_events.tasks = []
    fake_events.fileTransferTasksChanged.emit()
    wall = main.openScreenWall()
    for i, device in enumerate("XYZ"):
        check(wall.addDevice(device, i), "add catalog device " + device)
    QTest.qWait(100)
    check(not MainController.starts, "putting devices in wall must not connect")
    check(visible_text_item(wall, "Offline") is not None, "known offline state")
    for device in "XYZ":
        box = children_by_name(wall, "quickdeskWallSelect-" + device)[0]
        pos = box.mapToScene(QPointF(box.width() / 2, box.height() / 2)).toPoint()
        QTest.mouseClick(wall, Qt.LeftButton, Qt.NoModifier, pos)
    click_text(wall, "Connect Selected (2)")
    check(MainController.starts == ["X", "Y"], "batch excludes the known offline device before dialing")
    check(visible_text_item(wall, "Verifying access…") is not None, "verification shown")
    for device in "XY":
        fake_events.devices[device] = "connecting"
        fake_events.connectionAdded.emit(device)
        fake_events.connectionListChanged.emit()
    check(visible_text_item(wall, "Connecting…") is not None, "network connection shown")
    fake_events.state("X", "connected")
    fake_events.state("Y", "failed")
    fake_events.remove("Y")
    QTest.qWait(40)
    check(visible_text_item(wall, "Connection Failed") is not None, "failure persists after removal")
    check(fake_events.audio.get("X") is False and not main.controlWindowFor("X"),
          "successful wall connection stays muted and opens no control")
    fake_events.role_changes["X"] = "preview"
    wall.focusOn("X")
    wall.requestActivate()
    QTest.qWait(200)
    click_text(wall, "Take control")
    check(wall.property("inlineActive") and fake_events.sessionRole("X") == "control",
          "explicit takeover uses the current stream without opening a control window")
    check(not main.controlWindowFor("X"), "inline takeover must not duplicate the session")
    click_text(wall, "Release control")
    check(not wall.property("inlineActive") and fake_events.sessionRole("X") == "preview",
          "release restores the original role")
    click_text(wall, "Take control")
    wall.changeFocus(1)
    check(not wall.property("inlineActive") and fake_events.sessionRole("X") == "preview",
          "changing displays releases control before showing another device")
    wall.setProperty("enlargedSlot", -1)
    QTest.qWait(120)
    click_text(wall, "Open Control")
    check(main.controlWindowFor("X") and fake_events.audio["X"], "explicit take-control restores audio")
    wall.close()
    QTest.qWait(30)
    wall = main.openScreenWall()
    check(wall.containsDevice("Y") and MainController.starts == ["X", "Y"], "restore layout without reconnect")
    main.startWallConnection("Y", "")
    check(MainController.starts == ["X", "Y", "Y"], "failed device can retry independently")
    account.uid = 8
    account.loginStateChanged.emit()
    QTest.qWait(50)
    check("Y" in MainController.cancels, "pending check must be canceled on workspace change")
    wall = main.openScreenWall()
    check(not wall.containsDevice("X"), "another account must not inherit slots")
    check("X" in wall.property("excludedSessions").toVariant(), "do not preview an old-account live session")
    check(main.controlWindowFor("X"), "scope switch does not kill unrelated control")
    wall.close()
    account.uid = 7
    account.loginStateChanged.emit()
    QTest.qWait(30)
    wall = main.openScreenWall()
    check(wall.containsDevice("Y"), "returning to original scope restores membership")
    wall.close()
    main.controlWindowFor("X").requestTabClose("X")
    QTest.qWait(100)
    wall = main.openScreenWall()
    main.startWallConnection("Z", "")
    QTest.qWait(50)
    click_text(wall, "Enter Access Code")
    code_field = children_by_name(wall, "quickdeskWallAccessCode")[0]
    check(code_field.isVisible(), "open card access-code field")
    code_field.setProperty("text", "wrong")
    check(code_field.property("displayText") != "wrong", "mask manual access code")
    QTest.keyClick(wall, Qt.Key_Return)
    QTest.qWait(220)
    check(MainController.starts[-1] == "Z" and MainController.codes[-1] == "wrong", "submit code from wall")
    fake_events.errorOccurred.emit("Z", "INVALID_CODE", "")
    QTest.qWait(50)
    click_text(wall, "Enter Access Code")
    check(code_field.property("text") == "", "do not retain rejected code")
    code_field.setProperty("text", "one-time")
    QTest.keyClick(wall, Qt.Key_Return)
    QTest.qWait(220)
    check(MainController.codes[-1] == "one-time", "retry in place with a replacement code")
    click_text(wall, "Cancel Connection")
    check(MainController.cancels[-1] == "Z", "cancel before native connection exists")
    main.startWallConnection("Z", "one-time")
    fake_events.devices["Z"] = "connecting"
    fake_events.connectionAdded.emit("Z")
    fake_events.connectionListChanged.emit()
    QTest.qWait(50)
    click_text(wall, "Cancel Connection")
    check("Z" not in fake_events.devices and wall.containsDevice("Z"), "cancel during connection keeps the card")
    def save_group(menu_label, name):
        click_text(wall, "Manage Groups")
        click_menu_text(wall, menu_label)
        editor = children_by_name(wall, "quickdeskWallGroupName")[0]
        check(editor.isVisible(), "open group name editor")
        editor.setProperty("text", name)
        click_text(wall, "Save Group")

    start_count = len(MainController.starts)
    save_group("Save Current as Group", "Morning check")
    check(wall.property("activeGroup") == 1 and wall.containsDevice("Y"), "save a copy of current layout")
    check(len(MainController.starts) == start_count, "saving a group must not connect")
    click_text(wall, "Connect Group")
    check(MainController.starts[start_count:] == ["X", "Y"], "group connect targets only current wall members with codes")
    save_group("New Empty Group", "Lab")
    check(wall.property("activeGroup") == 2 and not wall.containsDevice("Y"), "empty group should not borrow other slots")
    check("X" in MainController.cancels and "Y" in MainController.cancels, "switch cancels pending wall-only attempts outside new layout")
    save_group("Rename Group", "QA Lab")
    check(not wall.editGroup("new", "qa lab"), "reject duplicate names, irrespective of case")
    wall.close()
    QTest.qWait(80)
    wall = main.openScreenWall()
    check(wall.property("activeGroup") == 2, "reopening restores the active group")
    selector = children_by_name(wall, "quickdeskWallGroupSelector")[0]
    check(selector.property("currentText") == "QA Lab", "restore renamed group")
    selector.forceActiveFocus()
    QTest.keyClick(wall, Qt.Key_Up)
    QTest.qWait(80)
    check(wall.property("activeGroup") == 1 and wall.containsDevice("Y"), "one action reloads saved wall positions")
    check(MainController.starts[start_count:] == ["X", "Y"], "loading a group must not auto-connect")
    click_text(wall, "Manage Groups")
    click_menu_text(wall, "Delete Group")
    click_text(wall, "OK")
    check(wall.property("activeGroup") == 0 and wall.containsDevice("Y"), "delete selected layout without removing default members")
    account.uid = 9
    account.loginStateChanged.emit()
    QTest.qWait(80)
    wall = main.openScreenWall()
    check(len(wall.property("wallGroups")) == 1 and not wall.containsDevice("Y"), "wall groups are account scoped")
    wall.close()
    QTest.qWait(100)
    # A fresh group: X stays in use by a transfer, Y is retried and stopped,
    # Z is offline and needs manual credentials, A is an unrelated control.
    wall = main.openScreenWall()
    for i, device in enumerate("XYZA"):
        check(wall.addDevice(device, i), "populate recovery group")
    fake_events.state("A", "connected")
    check(main.showRemoteWindow("A", False), "open shared A control")
    main.startWallConnection("X", "fake")
    fake_events.state("X", "connected")
    main.startWallConnection("Y", "fake")
    fake_events.state("Y", "failed")
    fake_events.remove("Y")
    QTest.qWait(65)
    check(visible_text_item(wall, "Connected: 2 · Offline: 1 · Failed: 1") is not None,
          "rollup distinguishes connected/known-offline/failed from unused slots")
    main.startWallConnection("Z", "")
    QTest.qWait(30)
    check(visible_text_item(wall, "Connected: 2 · Failed: 1 · Needs Code: 1") is not None,
          "missing access codes stay on the individual card")
    start_count = len(MainController.starts)
    click_text(wall, "Retry Failed")
    check(MainController.starts[start_count:] == ["Y"], "retry precisely the failed, eligible member")
    fake_events.tasks = [{"taskId":"x","deviceId":"X","status":"uploading"}]
    fake_events.fileTransferTasksChanged.emit()
    before = len(fake_events.disconnects)
    click_text(wall, "Stop Group Previews")
    check(MainController.cancels[-1] == "Y", "stop cancels in-flight group verification")
    check(len(fake_events.disconnects) == before, "shared controls and transfers are protected")
    main.startWallConnection("Y", "fake")
    fake_events.state("Y", "connected")
    QTest.qWait(30)
    click_text(wall, "Stop Group Previews")
    check(fake_events.disconnects[before:] == ["Y"], "stop disconnects only eligible wall-owned stream")
    check(main.controlWindowFor("A") and wall.containsDevice("Y"), "stop preserves controls and slots")
    # A report received while the wall is closed must still show on reopen;
    # preview never asks the shared control session to switch its source.
    wall.close()
    displays = [{"displayName": "Primary"}, {"displayName": "Secondary"}]
    fake_events.displayListChanged.emit("A", displays, 1)
    wall = main.openScreenWall()
    QTest.qWait(60)
    check(visible_text_item(wall, "Current Display 2 / 2") is not None, "read existing multi-monitor source")
    fake_events.displayListChanged.emit("A", displays, 0)
    QTest.qWait(30)
    check(visible_text_item(wall, "Current Display 1 / 2") is not None, "follow active source, not a separate switch")
    fake_events.displayListChanged.emit("A", displays[:1], 0)
    QTest.qWait(30)
    check(visible_text_item(wall, "Current Display 1 / 2") is None, "hide indicator after monitor removal")
    wall.close()
    fake_events.tasks = []
    fake_events.fileTransferTasksChanged.emit()
    main.controlWindowFor("A").requestTabClose("A")
    QTest.qWait(50)
    # A user can reopen the last detached layout, without autoconnecting or
    # changing the API's default tab routing for a new window.
    fake_events.state("A", "connected")
    fake_events.connectionListChanged.emit()
    check(main.showOrSwitchToDevice("A"), "open controls on user action")
    main.moveControlWindow("A", True)
    moved = main.controlWindowFor("A")
    moved.resize(595, 395)
    QTest.qWait(450)
    moved.requestTabClose("A")
    QTest.qWait(30)
    check(not main.controlWindowFor("A"), "close the detached view")
    start_count = len(MainController.starts)
    account.uid = 10
    account.loginStateChanged.emit()
    QTest.qWait(30)
    fake_events.state("A", "connected")
    fake_events.connectionListChanged.emit()
    check(main.showOrSwitchToDevice("A")
          and main.controlWindowFor("A").property("detachedDeviceId") == "",
          "same device ID in another account does not inherit detached preference")
    main.controlWindowFor("A").requestTabClose("A")
    account.uid = 9
    account.loginStateChanged.emit()
    QTest.qWait(30)
    check(len(MainController.starts) == start_count and not main.controlWindowFor("A"),
          "restore preference never connects or opens automatically")
    fake_events.state("A", "connected")
    fake_events.connectionListChanged.emit()
    check(main.showRemoteWindow("A", False)
          and main.controlWindowFor("A").property("detachedDeviceId") == "",
          "programmatic new windows retain tab behavior")
    main.controlWindowFor("A").requestTabClose("A")
    QTest.qWait(30)
    check(main.openRemoteWorkspace("A", True, True), "user-initiated pending connect restores layout")
    moved = main.controlWindowFor("A")
    check(moved.property("detachedDeviceId") == "A" and moved.width() == 595,
          "user reopens last detached view at saved size")
    main.moveControlWindow("A", False)
    main.closeRemoteWindowTab("A", False)
    QTest.qWait(30)
    check(main.openRemoteWorkspace("A", True, True)
          and main.controlWindowFor("A").property("detachedDeviceId") == "",
          "explicit dock cancels the saved detached preference")

    original = {"x": 2100, "y": 120, "width": 600, "height": 400,
                "screenName": "Dock", "screenX": 1920, "screenY": 0}
    primary = {"name": "Built-in", "virtualX": 0, "virtualY": 0, "width": 1920, "height": 1080}
    dock = {"name": "Dock", "virtualX": -1920, "virtualY": 40, "width": 1920, "height": 1080}
    placement = main.detachedPlacement(original, [primary, dock], primary).toVariant()
    check(placement["screen"]["name"] == "Dock"
          and placement["geometry"]["x"] == -1740 and placement["geometry"]["y"] == 160,
          "same named display after rearrangement restores relative placement")
    placement = main.detachedPlacement(original, [primary], primary).toVariant()
    check(placement["screen"]["name"] == "Built-in", "missing display falls back to remaining screen")
    main.closeRemoteWindowTab("A", False)
    wall = main.openScreenWall()
    wall.setProperty("slots", ["G", "H", "I", "J"])
    wall.setProperty("checkedDevices", ["G", "H", "I"])
    Frame.ready_devices.update("GHIJ")
    fake_events.frames.update("GHIJ")
    for device in "GHJ":
        fake_events.state(device, "connected")
    fake_events.group_geometry.update({
        "G": {"token": "g1", "width": 640, "height": 480, "x": 0, "y": 0, "display": 0},
        "H": {"token": "h1", "width": 1000, "height": 700, "x": -1000, "y": 20, "display": 1},
        "J": {"token": "j1", "width": 640, "height": 480, "x": 0, "y": 0, "display": 0}})
    QTest.qWait(160)
    # Cross-page selection can yield a long group review too.
    group_fixture = ["G", "H", "I", "J"] + [f"Bulk{i}" for i in range(100)]
    wall.setProperty("slots", group_fixture)
    wall.setProperty("checkedDevices", ["G", "H", "I"] + group_fixture[4:])
    wall.resize(650, 450)
    QTest.qWait(120)
    click_text(wall, "Group Control")
    review_list = children_by_name(wall, "quickdeskWallGroupTargets")[0]
    check(review_list.property("count") == 103 and review_list.height() < review_list.property("contentHeight"),
          "all selected targets fit a scrollable group review")
    review_list.positionViewAtEnd()
    QTest.qWait(100)
    last = visible_text_item(wall, "Host Bulk99 · Bulk99 (not ready)")
    confirm = children_by_name(wall, "quickdeskWallGroupContinue")[0]
    check(last is not None and last.mapToScene(QPointF(0, 0)).y() < wall.height()
          and confirm.mapToScene(QPointF(0, confirm.height())).y() < wall.height(),
          "last target and group confirmation stay reachable")
    click_text(wall, "Cancel")
    wall.resize(1000, 660)
    wall.setProperty("slots", ["G", "H", "I", "J"])
    wall.setProperty("checkedDevices", ["G", "H", "I"])
    QTest.qWait(120)
    click_text(wall, "Group Control")
    check(visible_text_item(wall, "Host I · I (not ready)") is not None, "review explains skipped device")
    click_text(wall, "Continue to Control")
    group = wall.property("inputGroup")
    check(not group.property("running") and len(group.property("targets").toVariant()) == 2,
          "review alone must not start mirroring")
    source = main.controlWindowFor("G")
    QTest.qWait(150)
    fake_events.videoFrameReady.emit("G", 0)
    QTest.qWait(80)
    source.resize(640, 480)
    QTest.qWait(100)
    source.toggleFullscreen()
    QTest.qWait(100)
    check(visible_text_item(source, "Exit fullscreen to start group control") is not None
          and not children_by_name(source, "quickdeskGroupStartStop")[0].isEnabled(),
          "group control is explicitly windowed, not a second keyboard-capture mode")
    source.toggleFullscreen()
    QTest.qWait(100)
    check(len(group.property("targets").toVariant()) == 2, "leaving fullscreen preserves the reviewed group")
    source.resize(640, 480)
    QTest.qWait(100)
    click_text(source, "Start Sync")
    check(group.property("running"), "explicit start from focused source view")
    QTest.mouseClick(source, Qt.LeftButton, Qt.NoModifier, QPointF(source.width()/2, source.height()/2).toPoint())
    sends = [event for event in fake_events.group_events if event[0] in ("press", "release")]
    check([event[:2] for event in sends[-4:]] == [
          ("press","G"), ("press","H"), ("release","G"), ("release","H")],
          "actual click is mirrored once to selected receiver, not other connected devices")
    check(-530 <= sends[-3][2] <= -470 and 340 <= sends[-3][3] <= 400,
          "receiver coordinates must use its own dimensions and negative origin")
    QTest.keyClick(source, Qt.Key_A)
    keys = [event[:2] for event in fake_events.group_events if event[0].startswith("key")]
    check(keys[-4:] == [("keyPress","G"), ("keyPress","H"), ("keyRelease","G"), ("keyRelease","H")],
          "keyboard goes from the focused source to its fixed target only")
    fake_events.mock_paste_file = True
    key_count = len(fake_events.group_events)
    for action in [QEvent.KeyPress, QEvent.KeyRelease]:
        QCoreApplication.sendEvent(source, QKeyEvent(action, Qt.Key_V, Qt.ControlModifier))
    fake_events.mock_paste_file = False
    check(fake_events.file_pastes == ["G"] and len(fake_events.group_events) == key_count,
          "a consumed file paste is not transmitted as a follower key or file upload")
    wall.requestActivate()
    QTest.qWait(150)
    check(not group.property("running") and fake_events.group_releases == ["G", "H"],
          "window focus loss releases both sessions and stops mirroring")
    check(group.property("paused") and group.roleFor("G") == "source"
          and group.roleFor("H") == "follower" and not group.roleFor("I"),
          "focus loss keeps only the reviewed members for an explicit resume")
    check(not group.switchSource("J") and group.showSource(), "cannot promote an unchecked device")
    QTest.qWait(150)
    click_text(source, "Resume Sync")
    check(group.property("running"), "same verified members resume without another review")
    fake_events.group_releases.clear()
    QTest.keyPress(source, Qt.Key_A)
    click_text(source, "Pause Sync")
    key_count = len(fake_events.group_events)
    QTest.keyRelease(source, Qt.Key_A)
    check(group.property("paused") and not group.property("running")
          and fake_events.group_releases == ["G", "H"]
          and not any(event[0] == "keyRelease" for event in fake_events.group_events[key_count:]),
          "pause releases held input and discards the late physical release")
    click_text(source, "Resume Sync")
    fake_events.group_releases.clear()
    click_text(source, "Members (2)")
    check(group.property("paused") and fake_events.group_releases == ["G", "H"],
          "opening member list first releases all held input")
    click_text(source, "Make Source")
    source = main.controlWindowFor("H")
    fake_events.videoFrameReady.emit("H", 0)
    QTest.qWait(150)
    check(group.roleFor("G") == "follower" and group.roleFor("H") == "source"
          and source.property("activeDeviceId") == "H" and not group.property("running"),
          "promotion focuses the chosen session and never implicitly resumes")
    click_text(source, "Resume Sync")
    QTest.keyClick(source, Qt.Key_B)
    keys = [event[:2] for event in fake_events.group_events if event[0].startswith("key")]
    check(keys[-4:] == [("keyPress","H"), ("keyPress","G"), ("keyRelease","H"), ("keyRelease","G")],
          "new source becomes the only sender")
    fake_events.group_releases.clear()
    key_count = len(fake_events.group_events)
    QTest.keyClick(source, Qt.Key_F12)
    QTest.qWait(80)
    check(not group.property("targets").toVariant() and not group.property("paused")
          and fake_events.group_releases == ["G", "H"]
          and not any(event[0].startswith("key") for event in fake_events.group_events[key_count:]),
          "F12 exits the group locally without forwarding the emergency shortcut")
    wall.requestActivate()
    QTest.qWait(120)
    click_text(wall, "Group Control")
    click_text(wall, "Continue to Control")
    source = main.controlWindowFor("G")
    click_text(source, "Start Sync")
    click_text(source, "Pause Sync")
    fake_events.group_geometry["H"]["display"] = 2
    click_text(source, "Resume Sync")
    check(not group.property("targets").toVariant() and not group.property("running"),
          "resume revalidates display geometry even without a display change signal")
    wall.requestActivate()
    QTest.qWait(120)
    click_text(wall, "Group Control")
    click_text(wall, "Continue to Control")
    click_text(source, "Exit Group (F12)")
    check(not group.property("targets").toVariant(), "explicit exit also discards a prepared group")
    wall.requestActivate()
    QTest.qWait(120)
    fake_events.group_releases.clear()
    click_text(wall, "Group Control")
    click_text(wall, "Continue to Control")
    click_text(source, "Start Sync")
    check(group.property("running"), "restart requires another explicit confirmation")
    fake_events.group_geometry["H"]["token"] = "h2"
    fake_events.connectionStateChanged.emit("H", "connected", {})
    check(not group.property("running") and fake_events.group_releases == ["G"],
          "stop on session replacement and never release into the new session")
    recent = len([event for event in fake_events.group_events if event[1] == "H"])
    QTest.mouseClick(source, Qt.LeftButton, Qt.NoModifier, QPointF(source.width()/2, source.height()/2).toPoint())
    check(len([event for event in fake_events.group_events if event[1] == "H"]) == recent,
          "after stop only ordinary single-window control remains")
    # Swap two live cards during a transfer, then move one to an empty slot.
    wall.requestActivate()
    wall.setGridSize(4)  # Fixed positions, including the empty drop target.
    QTest.qWait(120)
    fake_events.tasks = [{"taskId":"swap-f","deviceId":"H","status":"uploading"}]
    fake_events.fileTransferTasksChanged.emit()
    def drag_card(device, slot, cancel=False):
        grip = children_by_name(wall, "quickdeskWallDrag-" + device)[0]
        tile = children_by_name(wall, f"quickdeskWallSlot-{slot}")[0]
        p0 = grip.mapToScene(QPointF(grip.width()/2, grip.height()/2)).toPoint()
        p1 = tile.mapToScene(QPointF(tile.width()/2, tile.height()/2)).toPoint()
        QTest.mousePress(wall, Qt.LeftButton, Qt.NoModifier, p0)
        QTest.mouseMove(wall, (p0+p1)/2, 20)
        QTest.mouseMove(wall, p1, 20)
        check(wall.property("reorderTarget") == slot, "hovered slot is highlighted")
        if cancel:
            QTest.keyClick(wall, Qt.Key_Escape)
        QTest.mouseRelease(wall, Qt.LeftButton, Qt.NoModifier, p1)
        QTest.qWait(100)

    def positions():
        value = wall.property("slots")
        return value.toVariant() if hasattr(value, "toVariant") else value

    starts_before = list(MainController.starts)
    disconnects_before = list(fake_events.disconnects)
    drag_card("G", 1, cancel=True)
    check(positions()[:2] == ["G","H"], "Escape cancels a drag")
    drag_card("G", 1)
    check(positions()[:2] == ["H","G"], "drop on another card swaps")
    wall.replaceSlot(3, "")
    drag_card("H", 3)
    check(positions() == ["","G","I","H"], "drop on empty slot moves without shifting")
    wall.close()
    QTest.qWait(80)
    wall = main.openScreenWall()
    check(positions() == ["","G","I","H"], "current layout retains drag order")
    check(MainController.starts == starts_before and fake_events.disconnects == disconnects_before
          and fake_events.tasks[0]["status"] == "uploading", "moving cards does not restart sessions or transfer")
    # Page changes must not use the group-switch/session-cleanup path.
    for i in range(12):
        check(wall.addDevice(f"PageFixture{i}", -1), "append device beyond original capacity")
    home = positions()
    check(len(home) > 9, "there are enough devices for another 9-grid page")
    # Exercise both active wall-only ownership and an attempt while its
    # device has no visible card. Neither has a control window to protect it.
    fake_events.state("I", "connected")
    main.retainWallSession("I", {"previewOnly": True})
    main.startWallConnection("PageFixture11", "fake")
    starts_before = list(MainController.starts)
    cancels_before = list(MainController.cancels)
    disconnects_before = list(fake_events.disconnects)
    wall.setGridSize(9)
    wall.setPage(0)
    click_text(wall, "Next Page")
    check(wall.property("pageIndex") == 1 and main.keepWallPreview("I")
          and "I" in fake_events.devices, "a wall-only connection on the hidden page stays alive")
    click_text(wall, "Previous Page")
    check(positions() == home and MainController.starts == starts_before
          and MainController.cancels == cancels_before and fake_events.disconnects == disconnects_before
          and fake_events.tasks[0]["status"] == "uploading"
          and "PageFixture11" in main.property("wallAttempts").toVariant(),
          "paging and changing layout do not restart or interrupt any connection, attempt or transfer")
    wall.close()
    QTest.qWait(80)
    wall = main.openScreenWall()
    check(positions() == home and wall.property("gridSize") == 9,
          "restore every page and the grid choice, not just the first four slots")
    print("PASS: drag reorder, pagination, layout persistence and session/transfer continuity")
    print("PASS: selected-device group control, normalization, and replacement fail-closed")
    print("PASS: routing, access-code recovery, cancellation, saved groups, group recovery, transfer-safe stop, shared display preview and scoped manual window restore")

    check(wall.editGroup("new", "Queue tests"), "fresh batch group")
    batch = [f"Queue{i}" for i in range(7)]
    wall.addDevices(batch, -1)
    before = len(MainController.starts)
    click_text(wall, "Connect Group")
    check(MainController.starts[before:] == batch[:4], "cap concurrent batch starts at four")
    wall.toggleChecked("Queue0")
    wall.toggleChecked("Queue4")
    QTest.qWait(100)  # let the contextual toolbar finish laying out
    click_text(wall, "Stop selected (2)")
    check(MainController.starts[before:] == batch[:4] + ["Queue5"] and "Queue0" in MainController.cancels,
          "stop selected removes queued requests before another can start")
    wall.setProperty("checkedDevices", [])
    QTest.qWait(100)
    click_text(wall, "Stop Group Previews")
    check("Queue6" not in MainController.starts and not wall.property("queue").toVariant(),
          "group stop never dials pending members")
    print("PASS: queued batch admission and scoped cancellation")

    wall.close()
    QTest.qWait(80)
    controller = main.findChild(MainController)
    controller.grants = GrantedAccess(controller)
    controller.accessChanged.emit()
    QTest.qWait(80)
    catalog = main.wallDeviceCatalog().toVariant()
    ids = [row["id"] for row in catalog]
    check("123456781" in ids and "123456782" not in ids,
          "wall lists granted desktops but excludes files-only grants")
    device_page = main.findChild(QObject, "quickdeskGrantedDevicesButton").parentItem().parentItem()
    device_page.connectFavorite({"device_id": "123456781", "access_password": "older-code"}, "view")
    check(controller.trusted_calls == [("123456781", "trusted", "view", "", 0)],
          "favorite uses trusted access without a stored password or a new request")
    device_page.connectFavorite({"device_id": "123456782", "access_password": "older-code"}, "control")
    QTest.qWait(300)
    check(len(controller.trusted_calls) == 1, "a files-only grant cannot silently start control")
    grant_button = children_by_name(main, "quickdeskGrantConnect-123456782")[0]
    grant_button.click()
    check(controller.trusted_calls[-1] == ("123456782", "trusted", "file", "", 0),
          "explicit direct connection uses only the granted role")
    print("PASS: saved trust routes for favorites, screen wall and files-only access")

    # Destroy QML windows while the Qt application, Python mock types and
    # multimedia backend are all still alive.
    for window in app.topLevelWindows():
        window.hide()
    main.deleteLater()
    QCoreApplication.sendPostedEvents(None, QEvent.DeferredDelete)
    QTest.qWait(30)
