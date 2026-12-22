"""Exercise real, localized connection controls with a synthetic peer."""
from datetime import datetime, timedelta, timezone
from pathlib import Path
from PySide6.QtCore import QObject, Property, Signal, Slot, QTranslator, QUrl
from PySide6.QtGui import QGuiApplication
from PySide6.QtQuick import QQuickWindow
from PySide6.QtQml import QQmlComponent, QQmlEngine
from PySide6.QtTest import QTest
from screen_wall_smoke import load_offscreen_fonts, visual_items


class Access(QObject):
    requestsChanged = Signal()
    targetChanged = Signal()
    targetsChanged = Signal()
    settingsChanged = Signal()
    trustedChanged = Signal()
    saved = Signal()
    notice = Signal(str)
    inbound = []
    calls = []
    caps = {}
    target = Property("QVariantMap", lambda s: s.caps, notify=targetChanged)
    grants = []
    inspected = []
    grantedDevices = Property("QVariantList", lambda s: s.grants, notify=targetsChanged)
    trustedTargets = Property("QStringList", lambda s: [g["device_id"] for g in s.grants], notify=targetsChanged)
    settings = Property("QVariantMap", lambda s: dict(available=True, password=True, requests=True, code=True),
                        notify=settingsChanged)
    trusted = Property("QVariantList", lambda s: [dict(id="only", name="Front desk", role="view",
                       expires_at="2030-02-01T00:00:00Z")], notify=trustedChanged)
    requests = Property("QVariantList", lambda s: s.inbound, notify=requestsChanged)
    saving = Property(bool, lambda s: False, constant=True)

    @Slot()
    def refreshSettings(self):
        pass

    @Slot()
    def refreshTrusted(self):
        pass

    @Slot(str)
    def inspect(self, device):
        self.inspected.append(device)
        self.caps = {"device": device, "request": True, "trust": "view" if device == "123123123" else ""}
        self.targetChanged.emit()

    @Slot("QVariantMap")
    def updateSettings(self, patch):
        self.calls.append(patch)
        self.saved.emit()

    @Slot(str, bool, int)
    def decide(self, request, accept, days):
        self.calls.append((request, accept, days))
        self.inbound = []
        self.requestsChanged.emit()


app = QGuiApplication([])
load_offscreen_fonts()
engine = QQmlEngine()
root = Path(__file__).resolve().parents[2] / "QuickDesk"
directory = (root / "qml").as_uri()
access = Access()
engine.rootContext().setContextProperty("api", access)
translation = QTranslator(app)
if translation.load(str(root / "res/i18n/zh_CN.qm")):
    app.installTranslator(translation)
component = QQmlComponent(engine)
component.setData("""
import QtQuick
import QtQuick.Controls
import "BASE/views" as V
import "BASE/quickdeskcomponent" as C
ApplicationWindow {
    id: win
    width: 900; height: 600; visible: true
    property var result: []
    property string lastCopy: ""
    property string problemText: ""
    property QtObject owner: QtObject {
        property var authManager: ({isLoggedIn:true})
        property var cloudDeviceManager: ({myDevices:[{device_id:"555555555",logged_in:true}]})
        property var remoteDeviceManager: null
        property var presetManager: ({webclientUrl:"https://web.invalid/"})
        property var serverManager: ({serverUrl:"wss://signal.invalid"})
        property string signalingState: "connected"
        property string deviceId: "120000001"
        property string accessCode: "FAKE88"
        function copyToClipboard(value) { win.lastCopy = value }
    }
    property QtObject node: QtObject {
        property bool enabled: true
        property bool lanOnly: false
        property bool configuredLanOnly: false
        property bool running: true
        property bool volatileCode: false
        property var incoming: ({})
        property var outgoing: ({})
        property bool retainCode: true
        property bool approvalEnabled: true
        property var trustedPeers: []
        property string verifiedRole: "control"
        function setRetainCode(value) { retainCode = value }
        function setApprovalEnabled(value) { approvalEnabled = value }
        function confirmApproval(id, accepted) {
            win.result = [id,accepted]
            incoming = ({})
        }
        function requestApproval(address, port, role, days) {
            win.result = [address,port,role,days]
            return "test"
        }
        property int port: 53211
        property string address: "192.168.1.2"
        property var addresses: [address]
        property string error: ""
        signal changed()
        signal verified(string device, string code, string token, string url, string requestId)
        signal verifyFailed(string reason, string requestId)
        function refreshAddresses() {}
        function verify(address, port, code) { win.result = [address,port]; return "test" }
        function verifyTrusted(id) { return "trusted-request" }
        function cancelVerification() {}
        function complete(request) { verified("123456789", "mock-only", "mock-only", "ws://192.168.1.2", request) }
        function fail(reason, request) { verifyFailed(reason, request) }
    }
    C.LocalAccessCard {
        id: local; objectName: "host"; x: 14; y: 22; width: 318; height: 208
        controller: win.owner; lan: win.node; access: api
    }
    C.AccessConnectCard {
        id: form; objectName: "form"; x: 14; y: 280; width: 318; height: 194
        controller: win.owner; access: api; lan: win.node; busyDevice: ""
        onConnect: (id, secret, role, method, days, request) => {
            win.result = method === "lan" ? [id,role,method,days,request,secret] : [id,role,method,days]
        }
        onProblem: message => win.problemText = message
    }
    V.AccessSettingsDialog {
        objectName: "dialog"; controller: win.owner; access: api; lan: win.node
        refreshPolicy: QtObject { property int accessCodeRefreshInterval: 120 }
    }
    V.IncomingAccessWindow { access: api }
    V.GrantedDevicesDialog {
        access: api
        nameFor: id => "Test " + id
        onConnectRequested: (id, role) => win.result = [id, role]
    }
    V.LanApprovalWindow { node: win.node; inbound: true }
    function pair(id, sas) {
        node.incoming = {id:id, address:"192.168.1.4", days:7, role:"view", sas:sas,
                         expiresAt:Math.floor(Date.now()/1000) + 90}
    }
}
""".replace("BASE", directory).encode(), QUrl("file:///quickdesk-access-smoke.qml"))
win = component.create()
assert win is not None, component.errorString()
QTest.qWait(200)


def get(name):
    obj = win.findChild(QObject, "quickdesk" + name)
    if obj is None:
        obj = next((node for node in visual_items(win) if node.objectName() == "quickdesk" + name), None)
    assert obj is not None, name
    return obj


def result():
    return win.property("result").toVariant()


form = win.findChild(QObject, "form")
win.findChild(QObject, "host").share()
assert "FAKE88" in win.property("lastCopy") and "code=" not in win.property("lastCopy")
get("AccessDestination").setProperty("deviceId", "123456789")
QTest.qWait(450)
assert get("AskToConnect").property("visible"), "first valid target must reveal manual requests"
form.preset("123456789", "901234", "control")
form.submit()
assert result() == ["123456789", "control", "code", 0]
form.preset("123456789", "long-example-9", "file")
form.submit()
assert result()[2] == "password" and not get("AccessSecret").property("text")
form.preset("555555555", "", "view")
form.submit()
assert result() == ["555555555", "view", "owner", 0]
form.preset("123123123", "", "view")
QTest.qWait(420)
form.submit()
assert result()[2] == "trusted"
get("AccessMode0").click()
assert not form.property("quick"), "view trust must not select control"
get("AskToConnect").click()
QTest.qWait(240)
get("SendAccessRequest").click()
assert result() == ["123123123", "control", "request", 0]
# A later approval on the same ID must leave password editing mode. A host
# capability refresh can fail while the local grant is still available.
form.setProperty("editing", True)
get("AskToConnect").click()
QTest.qWait(220)
get("TrustDuration").setProperty("currentIndex", 2)
get("SendAccessRequest").click()
assert result() == ["123123123", "control", "request", 7]
access.caps = {"device": "123123123", "ready": False}
access.targetChanged.emit()
access.grants = [dict(device_id="123123123", role="control", expires_at=1900000000000)]
access.targetsChanged.emit()
QTest.qWait(240)
assert form.property("quick") and not get("AskToConnect").property("visible")
form.setProperty("editing", True)
get("AccessSecret").setProperty("text", "old-code")
before = len(access.inspected)
get("AccessDestination").deviceSelected.emit("123123123")
QTest.qWait(400)
assert len(access.inspected) == before + 1
assert form.property("quick") and not get("AccessSecret").property("text")
form.submit()
assert result() == ["123123123", "control", "trusted", 0]
access.grants = [dict(device_id="123123123", role="view", expires_at=1900000000000)]
access.targetsChanged.emit()
get("AccessDestination").deviceSelected.emit("123123123")
assert form.property("purpose") == "view" and form.property("quick")
grants = get("GrantedDevices")
grants.open()
QTest.qWait(260)
assert get("GrantedList").property("count") == 1
get("GrantConnect-123123123").click()
assert result() == ["123123123", "view"]
QTest.qWait(240)
print("PASS: seven-day trust, same-ID refresh, direct connection and granted device list")
form.preset("192.168.1.2:53211", "fake-local", "file")
form.submit()
assert result() == ["192.168.1.2", 53211]
node = win.property("node")
node.complete("wrong-request")
assert result() == ["192.168.1.2", 53211]
node.complete("test")
assert result() == ["123456789", "file", "lan", 0, "test", ""], "only request ID reaches the session route"
form.reset()
form.preset("192.168.1.2:53211", "fake-local", "control")
form.submit()
form.submit()  # cancel, then ignore late verification
node.complete("test")
assert result() == ["192.168.1.2", 53211]
node.setProperty("trustedPeers", [
    dict(inbound=False, address="192.168.1.2", port=53211, role="control", expiresAt=1900000000, id="saved")
])
form.preset("192.168.1.2:53211", "", "control")
assert form.property("quick")
form.submit()
node.fail("auth_failed", "trusted-request")
assert win.property("problemText") in (
    "Saved LAN trust is no longer valid. Switch to the LAN code.",
    "已保存的局域网信任已失效，请改用专用码。",
)
form.preset("192.168.1.2:53211", "fake-local", "control")
form.submit()
node.fail("auth_failed", "test")
assert win.property("problemText") in ("Incorrect LAN code.", "局域网专用码不正确。")
print("PASS: correlated LAN handoff, late cancellation and distinct saved-trust error")
node.setProperty("trustedPeers", [])
form.reset()
form.preset("192.168.1.2", "", "view")
form.submit()
QTest.qWait(220)
get("SendAccessRequest").click()
assert result() == ["192.168.1.2", 53211, "view", 0]
form.reset()
form.preset("8.8.8.8:53211", "dummy", "file")
assert not form.property("validAddress")
dialog = win.findChild(QObject, "dialog")
dialog.openTab(0)
QTest.qWait(300)
assert get("RefreshSchedule").property("currentIndex") == 3, "existing refresh schedule is preserved"
get("EnableRequests").click()
assert access.calls.pop() == {"allow_requests": False}
get("SecurityPassword").setProperty("text", "example-pw-1")
get("RepeatPassword").setProperty("text", "example-pw-2")
get("SavePassword").click()
assert not access.calls
get("RepeatPassword").setProperty("text", "example-pw-1")
get("SavePassword").click()
assert access.calls == [{"password": "example-pw-1"}] and not get("SecurityPassword").property("text")
get("AccessTab1").click()
assert get("TrustedList").property("count") == 1
get("AccessTab2").click()
assert get("LanAddress").property("currentText") == "192.168.1.2"
dialog.close()
prompt = get("IncomingAccess")
for request, trust in [("request1", False), ("request2", True)]:
    expires = (datetime.now(timezone.utc) + timedelta(seconds=60)).isoformat()
    access.inbound = [dict(id=request, name="<unverified>", role="view", trust_days=7,
                           ip="192.168.1.17", expires_at=expires)]
    access.requestsChanged.emit()
    QTest.qWait(60)
    assert prompt.property("visible") and not get("ConfirmTrust").property("checked")
    assert not get("ApproveAccess").property("enabled")
    QTest.qWait(970)
    if trust:
        get("ConfirmTrust").click()
    get("ApproveAccess").click()
    assert access.calls[-1] == (request, True, 7 if trust else 0)
    assert not prompt.property("visible")
win.pair("first", "ABCDE09876")
QTest.qWait(180)
assert get("LanIncoming").property("visible")
assert not get("ConfirmLan").property("enabled")
get("LanMatches").click()
assert get("ConfirmLan").property("enabled")
win.pair("replacement", "ABCDF09876")
QTest.qWait(160)
assert not get("ConfirmLan").property("enabled"), "a different challenge requires a fresh comparison"
get("LanMatches").click()
get("ConfirmLan").click()
QTest.qWait(100)
assert result() == ["replacement", True] and not get("LanIncoming").property("visible")
print("PASS: access modes, owner, trusted role ceiling, LAN, secret clearing, explicit trust, approval guard")
win.close()
