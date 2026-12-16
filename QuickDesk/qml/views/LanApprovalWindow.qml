// Copyright 2026 QuickDesk Authors
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "../component"

ApplicationWindow {
    id: prompt
    required property var node
    required property bool inbound
    objectName: inbound ? "quickdeskLanIncoming" : "quickdeskLanOutgoing"
    transientParent: null
    flags: Qt.Dialog | Qt.WindowTitleHint | Qt.WindowCloseButtonHint
    title: inbound ? qsTr("QuickDesk · LAN access request") : qsTr("QuickDesk · Verify the remote device")
    width: 448
    height: 404
    minimumWidth: 448
    maximumWidth: 448
    minimumHeight: 404
    maximumHeight: 404
    color: Theme.background
    readonly property var request: (inbound ? node?.incoming : node?.outgoing) || ({})
    readonly property string currentId: request.id || ""
    readonly property string digits: request.sas || ""
    readonly property bool valid: !!currentId && /^[0-9A-F]{10}$/.test(digits)
        && ["control","view","file"].includes(request.role) && [0,1,7,30].includes(request.days)
    readonly property string roleName: request.role === "control" ? qsTr("Remote control")
        : request.role === "view" ? qsTr("View only") : qsTr("Files only")
    property double now: Date.now()
    property string displayedId: ""
    property string fingerprint: ""
    readonly property int remaining: Math.max(0, Math.ceil((request.expiresAt || 0) - now / 1000))
    function sync() {
        if (!valid) {
            displayedId = ""
            hide()
            return
        }
        if (displayedId === currentId && fingerprint === digits) return
        fingerprint = digits
        displayedId = currentId
        now = Date.now()
        matching.checked = false
        if (remaining > 0) {
            show()
            alert(0)
        }
    }
    function decide(accept) {
        if (!displayedId || displayedId !== currentId || fingerprint !== digits) return
        if (accept && (!matching.checked || !remaining || request.confirmed)) return
        node.confirmApproval(displayedId, accept)
        if (!accept) hide()
    }
    onRequestChanged: Qt.callLater(sync)
    Component.onCompleted: sync()
    onClosing: event => { event.accepted = false; decide(false) }
    Shortcut { sequence: "Escape"; onActivated: prompt.decide(false) }
    Timer {
        running: prompt.visible
        repeat: true
        interval: 500
        onTriggered: {
            prompt.now = Date.now()
            if (!prompt.remaining) prompt.decide(false)
        }
    }
    ColumnLayout {
        anchors.fill: parent
        anchors.margins: 22
        spacing: 10
        RowLayout {
            QDText {
                Layout.fillWidth: true
                font.weight: Font.DemiBold
                font.pixelSize: 19
                text: prompt.inbound ? qsTr("Incoming LAN request") : qsTr("Check both screens")
            }
            QDText { color: Theme.textSecondary; text: qsTr("%1 s").arg(prompt.remaining) }
        }
        QDText {
            Layout.fillWidth: true
            textFormat: Text.PlainText
            elide: Text.ElideRight
            text: prompt.roleName + " · " + (prompt.request.address || "—")
        }
        QDText {
            Layout.fillWidth: true
            color: prompt.request.days ? Theme.warning : Theme.textSecondary
            wrapMode: Text.WordWrap
            text: prompt.request.days
                ? qsTr("Trust for %1 days. Future connections with this permission will not need approval.").arg(prompt.request.days)
                : qsTr("This permission ends when you disconnect.")
        }
        Rectangle {
            Layout.fillWidth: true
            Layout.preferredHeight: 65
            color: Theme.surfaceVariant
            radius: Theme.radiusMedium
            Text {
                anchors.centerIn: parent
                text: prompt.digits.slice(0,5) + "   " + prompt.digits.slice(5)
                font.pixelSize: 25
                font.letterSpacing: 2
                font.bold: true
                color: Theme.text
            }
        }
        QDText {
            Layout.fillWidth: true
            wrapMode: Text.WordWrap
            color: Theme.textSecondary
            text: qsTr("Compare all 10 characters with the other person on a call or in person. If the codes differ, decline.")
        }
        Item { Layout.fillHeight: true }
        QDCheckBox {
            id: matching
            objectName: "quickdeskLanMatches"
            visible: !prompt.request.confirmed
            text: qsTr("I checked both codes and they match")
        }
        QDText {
            visible: !!prompt.request.confirmed
            text: qsTr("Waiting for confirmation on the other device…")
        }
        RowLayout {
            QDButton {
                Layout.fillWidth: true
                text: prompt.inbound ? qsTr("Decline") : qsTr("Cancel")
                buttonType: QDButton.Type.Secondary
                onClicked: prompt.decide(false)
            }
            QDButton {
                objectName: "quickdeskConfirmLan"
                Layout.fillWidth: true
                enabled: matching.checked && prompt.remaining > 0 && !prompt.request.confirmed
                text: prompt.request.days ? qsTr("Confirm and trust") : qsTr("Confirm once")
                onClicked: prompt.decide(true)
            }
        }
    }
}
