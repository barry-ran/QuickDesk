"""Per-device settings are only applied to the original authorized session."""
from pathlib import Path
from PySide6.QtCore import QUrl
from PySide6.QtGui import QGuiApplication
from PySide6.QtQml import QQmlComponent, QQmlEngine

app = QGuiApplication([])
engine = QQmlEngine()
directory = (Path(__file__).resolve().parents[2] / "QuickDesk/qml/views").as_uri()
component = QQmlComponent(engine)
component.setData(f'''
import QtQuick
import "{directory}" as Views
Views.DeviceMediaSettings {{
    id: prefs
    scope: "account-a"
    serialized: "{{}}"
    onSave: json => serialized = json
    property string token: "first"
    property string role: "control"
    property int applied: 0
    property int bitrate: -1
    property int bitrateCalls: 0
    manager: QtObject {{
        signal sessionRoleChanged(string id, string role)
        signal connectionRemoved(string id)
        function sessionToken(id) {{ return prefs.token }}
        function sessionRole(id) {{ return prefs.role }}
        function setTargetFramerate(id, fps) {{ if (id === "A" && fps === 60) ++prefs.applied }}
        function setAudioEnabled(id, value) {{ if (id === "A" && value === false) ++prefs.applied }}
        function setFramerateBoost(id, on, interval, duration) {{ if (!on) ++prefs.applied }}
        function setTransferPriority(id, mode) {{ if (mode === "auto") ++prefs.applied }}
        function setBitrate(id, bps) {{
            if (id === "A") {{
                prefs.bitrate = bps
                ++prefs.bitrateCalls
            }}
        }}
    }}
    function grant() {{ role = "control"; manager.sessionRoleChanged("A", role) }}
}}
'''.encode(), QUrl("file:///settings-test.qml"))
prefs = component.create()
assert prefs is not None, component.errorString()
prefs.start("A", "account-a")
assert prefs.property("bitrate") == 0
prefs.remember("A", "bitrate", 5242880)
assert "5242880" in prefs.property("serialized")
prefs.remember("A", "bitrate", 0)
assert '"bitrate":0' in prefs.property("serialized")
for key, value in [("fps", 60), ("audio", False), ("boost", 0), ("priority", "auto")]:
    prefs.remember("A", key, value)
saved = prefs.property("serialized")
for key, value in [("fps", 300), ("password", "secret"), ("privacyScreen", True), ("boost", True)]:
    prefs.remember("A", key, value)
assert prefs.property("serialized") == saved and "secret" not in saved
prefs.setProperty("token", "next")
prefs.remember("A", "fps", 5)
assert prefs.property("serialized") == saved
prefs.setProperty("role", "pending")
prefs.start("A", "account-a")
assert not prefs.property("applied")
prefs.grant()
prefs.grant()
assert prefs.property("applied") == 4
assert prefs.property("bitrate") == 0 and prefs.property("bitrateCalls") == 2
prefs.setProperty("scope", "account-b")
prefs.start("A", "account-a")
prefs.start("A", "account-b")
assert prefs.property("applied") == 4
print("PASS: scope, session replacement, deferred grant, single restore and media allowlist")
