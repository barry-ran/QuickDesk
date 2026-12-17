"""Exercise real desktop connection progress without any network traffic."""
from pathlib import Path
from PySide6.QtCore import QObject, QUrl, Signal, Slot
from PySide6.QtGui import QGuiApplication
from PySide6.QtQml import QQmlComponent, QQmlEngine


class Manager(QObject):
    connectionPreparing = Signal(str)
    connectionStateChanged = Signal(str, str, "QVariantMap")
    signalingStateChanged = Signal(str, str, int, int, str)
    sessionRoleChanged = Signal(str, str)
    videoFrameReady = Signal(str, int)
    errorOccurred = Signal(str, str, str)
    routeChanged = Signal(str, "QVariantMap")
    role = "pending"

    @Slot(str, result=str)
    def sessionRole(self, device_id):
        return self.role


app = QGuiApplication([])
engine = QQmlEngine()
source = Path(__file__).resolve().parents[2] / "QuickDesk/qml/views/ConnectionDiagnostics.qml"
component = QQmlComponent(engine, QUrl.fromLocalFile(str(source)))
manager = Manager()
flow = component.createWithInitialProperties({"manager": manager})
assert flow is not None, component.errorString()
aborts = []
flow.abort.connect(aborts.append)
first = "123456789"
flow.start(first, "control")
flow.start("B", "file")
manager.connectionPreparing.emit(first)
manager.signalingStateChanged.emit(first, "connected", 0, 0, "private.host")
manager.routeChanged.emit(first, {"routeType": "relay", "localIp": "10.0.0.1"})
manager.connectionStateChanged.emit(first, "connected", {})
assert "permission" in flow.summary(first)
manager.role = "control"
manager.sessionRoleChanged.emit(first, "control")
assert "first frame" in flow.summary(first)
manager.videoFrameReady.emit("B", 0)
assert flow.pending(first)
manager.videoFrameReady.emit(first, 0)
assert not flow.pending(first) and flow.pending("B")
report = flow.report(first)
assert "relay" in report and "10.0.0.1" not in report and first not in report and "private" not in report
flow.cancel("B")
assert aborts == ["B"]
flow.start("C", "view")
manager.errorOccurred.emit("C", "INVALID_CODE", "QDI1-test-secret")
assert "invitation" in flow.summary("C") and "secret" not in flow.report("C")
flow.start("D", "view")
flow.start("E", "control")
manager.connectionStateChanged.emit("E", "connected", {})
flow.tick(flow.property("now") + 60000)
assert aborts == ["B", "D"] and not flow.pending("E")
assert "timed out" in flow.report("E") and "capture" in flow.report("E")

auth_message = "Signaling authentication failed. Please reconnect."
private_detail = "signal_token=private-ticket"
releases = []
flow.release.connect(releases.append)
for key in ("before", "after"):
    flow.start(key, "control")
    manager.connectionPreparing.emit(key)
    if key == "before":
        manager.connectionStateChanged.emit(key, "failed", {})
    manager.errorOccurred.emit(key, "AUTH_INVALID", private_detail)
    if key == "after":
        manager.connectionStateChanged.emit(key, "failed", {})
    manager.connectionStateChanged.emit(key, "disconnected", {})
    assert not flow.pending(key) and flow.summary(key) == auth_message
    assert auth_message in flow.report(key) and "private-ticket" not in flow.report(key)

# A reconnect can fail after the first frame already completed diagnostics.
manager.errorOccurred.emit(first, "AUTH_INVALID", private_detail)
assert flow.summary(first) == auth_message and "private-ticket" not in flow.report(first)
assert releases == ["before", "after"]
flow.start("expired", "control")
manager.errorOccurred.emit("expired", "REQUEST_EXPIRED", "")
for key in ("B", "C", "D", "E", "expired"):
    previous = flow.report(key)
    manager.errorOccurred.emit(key, "AUTH_INVALID", private_detail)
    assert flow.report(key) == previous

for reason in ("TURN_UNAVAILABLE", "TURN_FAILED", "RELAY_UNSUPPORTED"):
    flow.start(reason, "control")
    manager.errorOccurred.emit(reason, reason, private_detail)
    assert not flow.pending(reason)
    assert ("TURN" in flow.summary(reason) or "relay-only" in flow.summary(reason))
    assert "private-ticket" not in flow.report(reason)

for i in range(35):
    key = str(i)
    flow.start(key, "control")
    flow.finish(key, "ok")
assert len(flow.property("order").toVariant()) == 20
flow.start("X", "control")
flow.stage("X", "approval")
flow.tick(flow.property("now") + 30000)
assert flow.pending("X")
manager.errorOccurred.emit("X", "REQUEST_DENIED", "private")
assert "declined" in flow.summary("X") and "private" not in flow.report("X")
flow.clear()
assert not flow.property("latest") and not flow.property("busy") and not flow.report("34")
print("PASS: concurrent diagnostics, grant and first frame, scoped timeout, cancellation and redaction")
