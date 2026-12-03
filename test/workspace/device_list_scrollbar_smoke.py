"""Verify the actual My Devices scrollbar without login or a remote device."""
from pathlib import Path

from PySide6.QtCore import QObject, QUrl
from PySide6.QtGui import QGuiApplication
from PySide6.QtQml import QQmlComponent, QQmlEngine
from PySide6.QtQuick import QQuickWindow  # Register the QML Window wrapper
from PySide6.QtTest import QTest

from screen_wall_smoke import check


if __name__ == "__main__":
    app = QGuiApplication([])
    engine = QQmlEngine()
    component = QQmlComponent(engine)
    pages = (Path(__file__).resolve().parents[2] / "QuickDesk/qml/pages").as_uri()
    component.setData(f"""
        import QtQuick
        import "{pages}" as Pages
        Window {{
            width: 680
            height: 580
            function fillDevices(count) {{
                cloud.myDevices = Array.from({{length: count}}, (_, i) => ({{
                    device_id: "fixture-" + i, device_name: "Device " + i,
                    online: false, logged_in: false
                }}))
            }}
            Pages.DeviceListPage {{
                anchors.fill: parent
                mainController: QtObject {{
                    property QtObject authManager: QtObject {{ property bool isLoggedIn: true }}
                    property QtObject cloudDeviceManager: QtObject {{
                        id: cloud
                        property var myDevices: []
                        property var myFavorites: []
                        property var connectionLogs: []
                    }}
                }}
            }}
        }}
    """.encode(), QUrl("file:///quickdesk-devices-scrollbar-smoke.qml"))
    window = component.create()
    check(window is not None, component.errorString())
    window.show()
    scrollbar = window.findChild(QObject, "quickdeskMyDevicesScrollBar")
    devices = window.findChild(QObject, "quickdeskMyDevicesList")
    for count, needed in ((0, False), (12, True), (4, False), (5, True), (1, False)):
        window.fillDevices(count)
        QTest.qWait(150)
        check(devices.property("count") == count, "mock list must contain the fixture devices")
        check(scrollbar.property("visible") == needed, f"wrong scrollbar visibility for {count}")
        if needed:
            check(scrollbar.property("opacity") == 1 and not scrollbar.property("hovered")
                  and not scrollbar.property("active"), "overflow bar stays visible while idle")
            devices.positionViewAtEnd()
            QTest.qWait(50)
            check(scrollbar.property("position") > 0, "visible thumb tracks the scroll position")
    window.close()
    print("PASS: My Devices scrollbar is always visible when scrollable, idle or scrolled")
