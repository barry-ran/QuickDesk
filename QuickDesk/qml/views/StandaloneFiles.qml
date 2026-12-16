// Files-only sessions never construct a desktop view. The host must grant
// the file role before the first directory request or action becomes available.
import QtQuick
import "../component"

QtObject {
    id: controller
    required property var manager
    required property var disconnect
    required property var nameFor
    property var opened: ({})
    signal unavailable(string id)
    signal ready(string id)
    property Component component: Component {
        FileBrowserWindow {
            id: files
            required property string targetDeviceId
            required property string ownership
            property bool finishing: false
            property bool canQuit: false
            title: qsTr("File transfer · %1").arg(deviceName)
            clientManager: controller.manager
            deviceName: controller.nameFor(targetDeviceId)
            connectionToken: ""
            Timer {
                id: deadline
                interval: 15000
                running: !files.visible && !files.finishing
                onTriggered: {
                    controller.unavailable(files.targetDeviceId)
                    files.finish()
                }
            }
            function sync() {
                if (finishing) return
                var manager = controller.manager
                if (manager.sessionToken(targetDeviceId) !== ownership) { finish(); return }
                var role = manager.sessionRole(targetDeviceId)
                if (role === "pending" && !visible) return
                if (role !== "file") { controller.unavailable(targetDeviceId); finish(); return }
                var token = manager.fileBrowserTarget(targetDeviceId)
                if (!token && !visible) return
                if (token !== ownership) { finish(); return }
                if (!visible) {
                    if (manager.setTransferPriority) manager.setTransferPriority(targetDeviceId, "transfer")
                    connectionToken = token
                    controller.ready(targetDeviceId)
                    show()
                    raise()
                    requestActivate()
                }
            }
            function finish() {
                if (finishing) return
                finishing = true
                connectionToken = ""
                hide()
                controller.remove(files)
                destroy()
            }
            onClosing: event => {
                if (!canQuit && transferBusy) {
                    event.accepted = false
                    confirm.open()
                } else finish()
            }
            WorkspaceDialog {
                id: confirm
                title: qsTr("Stop active transfers?")
                dialogWidth: 390
                dialogHeight: 218
                body: [Text {
                    anchors.fill: parent
                    wrapMode: Text.WordWrap
                    color: files.palette.text
                    text: qsTr("Closing this window disconnects the file session and interrupts pending transfers.")
                }]
                footer: [
                    QDButton { text: qsTr("Cancel"); onClicked: confirm.close() },
                    QDButton { text: qsTr("Disconnect"); onClicked: { files.canQuit = true; confirm.close(); files.close() } }
                ]
            }
        }
    }
    function start(id) {
        if (activate(id)) return
        var token = manager.sessionToken(id)
        if (!token) return
        var window = component.createObject(null, {targetDeviceId: id, ownership: token})
        if (!window) { unavailable(id); disconnect(id); return }
        opened = Object.assign({}, opened, {[id]: window})
        window.sync()
    }
    function activate(id) {
        var win = opened[id]
        if (!win) return false
        if (win.visible) { win.showNormal(); win.raise(); win.requestActivate() }
        return true
    }
    function remove(win) {
        var id = win.targetDeviceId
        if (opened[id] !== win) return
        var next = Object.assign({}, opened)
        delete next[id]
        opened = next
        if (manager && manager.sessionToken(id) === win.ownership) disconnect(id)
    }
    function cancelAll() {
        for (var id of Object.keys(opened)) opened[id].finish()
    }
    property Connections events: Connections {
        target: controller.manager
        ignoreUnknownSignals: true
        function onFileBrowserAvailabilityChanged() {
            for (var id of Object.keys(controller.opened)) controller.opened[id]?.sync()
        }
        function onSessionRoleChanged(id, role) { controller.opened[id]?.sync() }
        function onConnectionRemoved(id) { controller.opened[id]?.finish() }
        function onConnectionStateChanged(id, state, info) {
            if (state === "failed" || state === "disconnected") controller.opened[id]?.finish()
        }
    }
}
