"""Invitation lifecycle with a fake manager, including late callbacks after logout."""
import os
from pathlib import Path

os.environ.setdefault("QT_QPA_PLATFORM", "offscreen")
os.environ.setdefault("QT_QUICK_CONTROLS_STYLE", "Basic")

from PySide6.QtCore import QUrl
from PySide6.QtGui import QGuiApplication
from PySide6.QtQml import QQmlComponent, QQmlEngine
from PySide6.QtTest import QTest

app = QGuiApplication([])
engine = QQmlEngine()
views = (Path(__file__).resolve().parents[2] / 'QuickDesk/qml/views').as_uri()
component = QQmlComponent(engine)
component.setData(f"""
import QtQuick
import QtQuick.Controls
import "{views}" as Views
ApplicationWindow {{
    id: base
    width: 860
    height: 600
    visible: true
    QtObject {{
        id: fake
        signal invitationsInvalidated()
        signal invitationsLoaded(string device, var rows)
        signal invitationCreated(string device, string id, string code)
        signal invitationRevoked(string device, string id)
        signal invitationFailed(string device, bool unsupported)
        function cancelInvitationRequest() {{}}
        function fetchInvitations(device) {{
            invitationsLoaded(device, [{{id:"fixture",role:"view",max_uses:2,remaining:1,expires_at:"2030-01-01T00:00:00Z"}}])
        }}
        function createInvitation(device, role, seconds, uses) {{
            if (role === "view" && seconds === 300 && uses === 1)
                invitationCreated(device, "fixture", "synthetic-code")
        }}
        function revokeInvitation(device, id) {{ invitationRevoked(device, id) }}
    }}
    Views.InvitationsDialog {{ id: panel; manager: fake }}
    function showDialog() {{ panel.openFor('42') }}
    function createCode() {{ panel.create() }}
    function revokeCode() {{ panel.revoke('fixture') }}
    function codeVisible() {{ return !!panel.code }}
    function unsupported() {{ fake.invitationFailed('42', true); return panel.unsupported && !panel.busy }}
    function invalidate() {{
        fake.invitationsInvalidated()
        fake.invitationCreated('42','old','stale')
        return !panel.code && !panel.deviceId && !panel.entries.length
    }}
}}
""".encode(), QUrl('file:///quickdesk-invitations-test.qml'))
window = component.create()
assert window, component.errorString()
window.showDialog()
QTest.qWait(100)
window.createCode()
assert window.codeVisible()
window.revokeCode()
assert window.codeVisible()
window.revokeCode()
assert not window.codeVisible()
window.createCode()
assert window.invalidate()
QTest.qWait(100)
window.showDialog()
assert window.unsupported()
assert window.invalidate()
window.close()
print("Invitation dialog lifecycle passed")
