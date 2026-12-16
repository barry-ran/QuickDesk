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
    signal sessionRoleChanged(string deviceId, string role)
    function sessionToken(id) {{ return tokens[id] }}
    function sessionRole(id) {{ return roles[id] }}
    function requestSessionRole(id, role) {{ roles[id] = role === 'preview' ? role : 'pending'; return true }}
    function answer(id, role) {{ roles[id] = role; sessionRoleChanged(id, role) }}
    property Views.WallRoleGate gate: Views.WallRoleGate {{ manager: fake }}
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
print('PASS: deferred group roles, generation check and permission release')
