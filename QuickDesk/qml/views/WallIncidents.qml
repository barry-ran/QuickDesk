import QtQuick
import QtQuick.Layouts
import QtQuick.Controls
import "../component"

WorkspaceDialog {
    id: panel
    required property var wall
    required property var health
    required property var refresh
    objectName: "quickdeskWallIncidents"
    dialogWidth: Math.min(640, wall.width - 24)
    dialogHeight: Math.min(wall.height - 28, 490, 218 + 70 * Math.max(1, current.length, history.length))
    title: qsTr("Incidents · %1").arg(current.length)
    property var current: []
    property var history: []
    property bool showHistory: false
    property real now: Date.now()
    property int scope: -1
    property bool audible: false
    property int filterIndex: 0
    readonly property var filtered: (showHistory ? history : current).filter(row =>
        !filterIndex || row.kind === ["","offline","credentials","failed","stalled","unresponsive"][filterIndex])
    function problem(id) {
        if (wall.failures[id] === "credentials") return "credentials"
        if (wall.isKnownOffline(id)) return "offline"
        if (["stalled","unresponsive"].includes(health[id])) return health[id]
        return "failed"
    }
    function update() {
        var stamp = Date.now()
        if (scope !== wall.activeGroup) {
            current = []
            history = []
            scope = wall.activeGroup
        }
        var changed = false
        var old = new Map(current.map(row => [row.id, row]))
        var next = wall.issues.filter(id => !wall.excludedSessions.includes(id)).map(function(id) {
            var row = old.get(id)
            old.delete(id)
            var kind = problem(id)
            if (row && row.kind === kind) return row
            changed = true
            return {id:id, kind:kind, since:stamp}
        })
        for (var item of old.values()) {
            if (wall.containsDevice(item.id) && !wall.attempts[item.id])
                history = [Object.assign({}, item, {ended:stamp})].concat(history).slice(0, 50)
        }
        if (changed && audible && !visible) wall.alertSound()
        current = next
    }
    function label(kind) {
        if (kind === "offline") return qsTr("Offline")
        if (kind === "stalled") return qsTr("Video stalled")
        if (kind === "unresponsive") return qsTr("No heartbeat")
        if (kind === "credentials") return qsTr("Access code required")
        return qsTr("Connection failed")
    }
    function locate(id) {
        if (!wall.containsDevice(id)) return
        close()
        if (wall.zoomed) wall.focusOn(id)
        else wall.reveal(wall.slots.indexOf(id))
    }
    Connections {
        target: panel.wall
        function onIssuesChanged() { Qt.callLater(panel.update) }
        function onActiveGroupChanged() { panel.scope = -1; Qt.callLater(panel.update) }
    }
    Component.onCompleted: Qt.callLater(update)
    onOpened: { update(); now = Date.now(); filterIndex = 0; showHistory = !current.length }
    Timer { running: panel.visible; repeat: true; interval: 1000; onTriggered: panel.now = Date.now() }
    body: [ColumnLayout {
        anchors.fill: parent
        RowLayout {
            QDButton {
                text: panel.showHistory ? qsTr("Current") : qsTr("Recent changes (%1)").arg(panel.history.length)
                buttonType: QDButton.Type.Secondary
                onClicked: panel.showHistory = !panel.showHistory
            }
            QDComboBox {
                Layout.fillWidth: true
                Layout.minimumWidth: 126
                model: [qsTr("All issues"), panel.label("offline"), panel.label("credentials"),
                        panel.label("failed"), panel.label("stalled"), panel.label("unresponsive")]
                currentIndex: panel.filterIndex
                onActivated: index => panel.filterIndex = index
            }
            QDCheckBox { text: qsTr("Sound on new issues"); checked: panel.audible; onClicked: panel.audible = checked }
        }
        QDText {
            visible: !list.count
            text: panel.showHistory ? qsTr("No recent changes") : qsTr("All clear")
        }
        ListView {
            id: list
            clip: true
            Layout.fillWidth: true
            Layout.fillHeight: true
            ScrollBar.vertical: QDScrollBar { autoHide: false }
            model: panel.filtered
            delegate: RowLayout {
                id: entry
                required property var modelData
                width: ListView.view.width - 12
                height: 70
                ColumnLayout {
                    Layout.fillWidth: true
                    Layout.minimumWidth: 0
                    QDText {
                        Layout.fillWidth: true
                        text: panel.wall.nameFor(entry.modelData.id) + " · " + entry.modelData.id
                        textFormat: Text.PlainText
                        elide: Text.ElideMiddle
                    }
                    QDText {
                        Layout.fillWidth: true
                        elide: Text.ElideRight
                        color: Theme.textSecondary
                        type: QDText.Type.Caption
                        text: panel.label(entry.modelData.kind) + " · " +
                            Qt.formatTime(new Date(entry.modelData.since), "hh:mm:ss") + " · " +
                            qsTr("%1 s").arg(Math.max(0, Math.floor(((entry.modelData.ended || panel.now) - entry.modelData.since) / 1000)))
                    }
                }
                QDButton {
                    text: qsTr("Locate")
                    buttonType: QDButton.Type.Secondary
                    onClicked: panel.locate(entry.modelData.id)
                }
                QDButton {
                    visible: !panel.showHistory && entry.modelData.kind !== "offline"
                    text: entry.modelData.kind === "credentials" ? qsTr("Enter code")
                        : entry.modelData.kind === "failed" ? qsTr("Retry") : qsTr("Refresh video")
                    onClicked: {
                        var id = entry.modelData.id
                        if (entry.modelData.kind === "credentials") {
                            panel.locate(id)
                            panel.wall.askForCode(id)
                        } else if (entry.modelData.kind === "failed") panel.wall.connectBatch([id])
                        else { panel.locate(id); Qt.callLater(function() { panel.refresh(id) }) }
                    }
                }
            }
        }
    }]
    footer: [
        QDButton {
            visible: panel.wall.retryDevices.length > 0
            text: qsTr("Retry eligible (%1)").arg(panel.wall.retryDevices.length)
            onClicked: panel.wall.connectBatch(panel.wall.retryDevices.slice())
        },
        QDButton { text: qsTr("Close"); buttonType: QDButton.Type.Secondary; onClicked: panel.close() }
    ]
}
