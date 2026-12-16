// Copyright 2026 QuickDesk Authors
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "../component"

ApplicationWindow {
    id: prompt
    required property var access
    objectName: "quickdeskIncomingAccess"
    transientParent: null
    title: qsTr("QuickDesk · Access request")
    color: Theme.background
    width: 428
    height: 335
    minimumWidth: width
    minimumHeight: height
    maximumWidth: 428
    maximumHeight: 335
    flags: Qt.Dialog | Qt.WindowTitleHint | Qt.WindowCloseButtonHint
    property var item: null
    property double now: Date.now()
    readonly property int remaining: item ? Math.max(0, Math.ceil((Date.parse(item.expires_at) - now) / 1000)) : 0
    function sync() {
        var list = access?.requests || []
        var next = list.find(row => Date.parse(row.expires_at) > Date.now())
        if (!next) {
            item = null
            hide()
            return
        }
        if (item?.id === next.id) return
        now = Date.now()
        allowTrust.checked = false
        item = next
        guard.restart()
        show()
        alert(0)
    }
    function decide(allow) {
        if (!item || !remaining || (allow && guard.running)) return
        var id = item.id
        var days = allow && allowTrust.checked ? item.trust_days : 0
        item = null
        hide()
        access.decide(id, allow, days)
    }
    onClosing: event => { event.accepted = false; decide(false) }
    Component.onCompleted: sync()
    Connections {
        target: prompt.access
        function onRequestsChanged() { prompt.sync() }
    }
    Timer { id: guard; interval: 900 }
    Timer {
        interval: 500
        running: prompt.visible
        repeat: true
        onTriggered: {
            prompt.now = Date.now()
            if (!prompt.remaining) prompt.sync()
        }
    }
    Shortcut { sequence: "Escape"; onActivated: prompt.decide(false) }
    ColumnLayout {
        anchors.fill: parent
        anchors.margins: 22
        spacing: 9
        RowLayout {
            Layout.fillWidth: true
            QDText {
                Layout.fillWidth: true
                font.pixelSize: 18
                font.weight: Font.DemiBold
                text: prompt.item?.role === "file" ? qsTr("Request to transfer files")
                    : prompt.item?.role === "view" ? qsTr("Request to view your screen") : qsTr("Request to control your device")
            }
            QDText {
                text: qsTr("%1 s").arg(prompt.remaining)
                color: Theme.textSecondary
            }
        }
        QDText {
            Layout.fillWidth: true
            textFormat: Text.PlainText
            elide: Text.ElideMiddle
            text: prompt.item?.name || "—"
            font.weight: Font.DemiBold
        }
        QDText {
            Layout.fillWidth: true
            textFormat: Text.PlainText
            elide: Text.ElideMiddle
            text: qsTr("Reported name · Source IP %1").arg(prompt.item?.ip || "—")
            type: QDText.Type.Caption
            color: Theme.textSecondary
        }
        QDText {
            Layout.fillWidth: true
            wrapMode: Text.WordWrap
            text: prompt.item?.role === "file" ? qsTr("They can browse and transfer files, without seeing or controlling your screen.")
                : prompt.item?.role === "view" ? qsTr("They can see your screen, without typing or transferring files.")
                : qsTr("They can see and control your screen, use the clipboard and transfer files. Only accept requests you recognize.")
        }
        Item { Layout.fillHeight: true }
        QDCheckBox {
            id: allowTrust
            objectName: "quickdeskConfirmTrust"
            visible: !!prompt.item?.trust_days
            text: qsTr("Allow future access without asking for %1 days").arg(prompt.item?.trust_days || 0)
        }
        RowLayout {
            Layout.fillWidth: true
            QDButton {
                Layout.fillWidth: true
                objectName: "quickdeskRejectAccess"
                text: qsTr("Decline")
                buttonType: QDButton.Type.Secondary
                onClicked: prompt.decide(false)
            }
            QDButton {
                Layout.fillWidth: true
                objectName: "quickdeskApproveAccess"
                text: allowTrust.checked ? qsTr("Allow and trust") : qsTr("Allow once")
                enabled: prompt.remaining > 0 && !guard.running
                onClicked: prompt.decide(true)
            }
        }
    }
}
