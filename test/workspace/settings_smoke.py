"""离屏验证设置页的主机能力提示及主控选路开关，不访问真实主机。"""
from pathlib import Path

from PySide6.QtCore import QObject, Property, QUrl, Slot
from PySide6.QtGui import QGuiApplication
from PySide6.QtQml import QQmlComponent, QQmlEngine, qmlRegisterType
from PySide6.QtTest import QTest


class Config(QObject):
    accessCodeRefreshInterval = Property(int, lambda _: 120, constant=True)
    autoPrivacyScreenOnConnect = Property(bool, lambda _: False, constant=True)
    apiKey = Property(str, lambda _: "", constant=True)
    preferredVideoCodec = Property(str, lambda _: "AV1", constant=True)
    darkTheme = Property(int, lambda _: 1, constant=True)
    autoStart = Property(bool, lambda _: False, constant=True)


class Languages(QObject):
    @Slot(result="QVariantList")
    def getSupportLanguages(self):
        return []

    @Slot(result=str)
    def getCurrentLanguage(self):
        return "Auto"


app = QGuiApplication([])
qmlRegisterType(Config, "QuickDesk", 1, 0, "ConfigViewModel")
engine = QQmlEngine()
languages = Languages()
engine.rootContext().setContextProperty("LanguageManage", languages)
pages = (Path(__file__).resolve().parents[2] / "QuickDesk/qml/pages").as_uri()
component = QQmlComponent(engine)
component.setData(f'''
import QtQuick
import "{pages}" as Pages
Pages.SettingsPage {{
    width: 850
    height: 900
    mainController: QtObject {{
        property QtObject serverManager: QtObject {{ property string serverUrl: "wss://example.test" }}
        property QtObject turnServerManager: QtObject {{
            property var servers: []
            property bool relayOnly: false
        }}
        property QtObject hostManager: QtObject {{
            objectName: "host"
            property bool autoLockCapabilityReported: false
            property bool supportsAutoLockOnSessionEnd: false
            property bool autoLockOnSessionEnd: false
            property int writes: 0
            function setAutoLockOnSessionEnd(value) {{ ++writes }}
        }}
        property bool skillHostEnabled: false
        property string trustConfirmMode: "ask"
        property var extraSkillsDirs: []
    }}
}}
'''.encode(), QUrl("file:///settings-smoke.qml"))
page = component.create()
assert page is not None, component.errorString()
for obj in page.findChildren(QObject):
    if obj.property("title") in ("Security", "Network"):
        obj.setProperty("expanded", True)
QTest.qWait(350)
label = next(obj for obj in page.findChildren(QObject)
             if obj.property("text") == "Lock device when remote sessions end")
assert label.property("visible"), "missing host capability must not hide the setting"
host = page.findChild(QObject, "host")
lock = page.findChild(QObject, "autoLockSwitch")
hint = page.findChild(QObject, "autoLockHint")
assert not lock.property("enabled") and "host" in hint.property("text").lower()
waiting = hint.property("text")
host.setProperty("autoLockCapabilityReported", True)
assert not lock.property("enabled") and hint.property("text") != waiting
host.setProperty("supportsAutoLockOnSessionEnd", True)
host.setProperty("autoLockOnSessionEnd", True)
assert lock.property("enabled") and lock.property("checked")
assert host.property("writes") == 0
lock.toggled.emit()
assert host.property("writes") == 1
host.setProperty("supportsAutoLockOnSessionEnd", False)
assert not lock.property("enabled")
assert not page.findChild(QObject, "relayOnlySwitch").property("checked")
print("PASS: settings reflect missing, unsupported and enabled host capabilities")
