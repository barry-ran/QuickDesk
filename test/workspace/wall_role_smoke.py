"""Role leases never carry over to a replacement connection."""
from pathlib import Path
from PySide6.QtCore import QUrl
from PySide6.QtGui import QGuiApplication
from PySide6.QtQml import QQmlComponent, QQmlEngine

app = QGuiApplication([])
engine = QQmlEngine()
views = (Path(__file__).resolve().parents[2] / 'QuickDesk/qml/views').as_uri()
component = QQmlComponent(engine)
component.setData(f"""
import QtQuick
import "{views}" as Views
QtObject {{
    id: fake
    property var tokens: ({{A:'a', B:'b'}})
    property var roles: ({{A:'preview', B:'preview'}})
    property int accepted: 0
    property bool sharedA: false
    property var released: []
    signal sessionRoleChanged(string deviceId, string role)
    function sessionToken(id) {{ return tokens[id] }}
    function sessionRole(id) {{ return roles[id] }}
    function requestSessionRole(id, role) {{ roles[id] = role === 'preview' ? role : 'pending'; return true }}
    function answer(id, role) {{ roles[id] = role; sessionRoleChanged(id, role) }}
    function owns(id) {{ return !sharedA || id !== "A" }}
    property Views.WallRoleGate gate: Views.WallRoleGate {{ manager: fake; ownsPreview: fake.owns }}
    property Views.WallInputGroup group: Views.WallInputGroup {{ manager: fake; ownsPreview: fake.owns }}
    function releaseGroupInput(id, token) {{ if (token === tokens[id]) released = released.concat([id]) }}
    function groupInputTarget(id) {{
        return {{token: tokens[id], width: 800, height: 600, x: 0, y: 0, display: 0}}
    }}
    function groupStart() {{
        var window = {{activeDeviceId: "A", active: true, visibility: 2}}
        var view = {{deviceId: "A", hasVideo: true, ownsInput: true, inputEnabled: true,
                     activeFocus: true, releaseRemoteInput: () => {{}}, forceActiveFocus: () => {{}}}}
        group.prepare(window, "A", ["A","B"].map(id => ({{id: id, geometry: groupInputTarget(id)}})))
        group.begin(window, view)
    }}
    function files() {{ gate.request(['A','B'], 'preview-file', () => ++accepted) }}
    function eligible(id) {{ return gate.eligible(id) }}
    function running() {{ return group.running }}
    function paused() {{ return group.paused }}
    function start() {{ gate.request(['A', 'B'], 'control', () => ++accepted) }}
    function done() {{ gate.release() }}
    function change() {{ tokens.B = 'new'; answer('B','control') }}
}}
""".encode(), QUrl('file:///gate-test.qml'))
test = component.create()
assert test, component.errorString()
test.start()
test.answer('A', 'control')
assert test.property('accepted') == 0
test.change()
assert test.property('accepted') == 0
assert test.property('roles').toVariant() == {'A': 'preview', 'B': 'control'}
test.answer('B', 'preview')
test.start()
test.answer('B', 'control')
test.answer('A', 'control')
assert test.property('accepted') == 1
test.done()
assert test.property('roles').toVariant() == {'A': 'preview', 'B': 'preview'}
test.setProperty("sharedA", True)
test.answer("A", "control")
test.files()
test.answer("A", "view")
test.answer("B", "preview-file")
assert test.property("accepted") == 1, "a late upload grant cannot authorize a downgraded batch"
assert not test.eligible("A")
test.answer("B", "preview")
test.answer("A", "control")
test.start()
test.setProperty("tokens", {"A": "another", "B": "new"})
test.answer("B", "control")
assert test.property("accepted") == 1, "check shared session generation as well as leased sessions"
assert test.property("roles").toVariant() == {"A": "control", "B": "preview"}
test.groupStart()
test.answer("B", "control")
assert test.running()
test.answer("A", "view")
assert test.paused() and not test.running()
assert test.property("released").toVariant() == ["A", "B"]
assert test.property("roles").toVariant() == {"A": "view", "B": "preview"}
print('PASS: deferred group roles, generation check and permission release')
