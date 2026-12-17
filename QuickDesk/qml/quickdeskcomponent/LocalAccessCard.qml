// Copyright 2026 QuickDesk Authors
import QtQuick
import QtQuick.Layouts
import "../component"

QDCard {
    id: card
    required property var controller
    required property var access
    required property var lan
    signal manage(int tab)
    signal copied()
    readonly property bool localOnly: !!lan?.lanOnly
    readonly property bool sharing: (controller?.hostManager?.clientCount || 0) > 0
    readonly property bool codeAllowed: !localOnly && access?.settings?.code !== false
    readonly property bool active: localOnly ? !!lan?.running : !!controller?.deviceId
    readonly property bool online: active && (localOnly || controller.signalingState === "connected")
    readonly property bool reconnecting: !localOnly && controller?.signalingState === "reconnecting"
    readonly property string device: localOnly ? (lan.running ? lan.address + ":" + lan.port : "") : controller?.deviceId || ""
    readonly property string credential: sharing ? "" : (localOnly ? lan.accessCode : codeAllowed ? controller?.accessCode : "") || ""
    function copy(value) {
        if (!value) return
        controller.copyToClipboard(value)
        copied()
    }
    function share() {
        var url = controller.presetManager?.webclientUrl
        var server = controller.serverManager?.serverUrl
        var value = qsTr("Device ID") + ": " + device
        if (credential) value += "\n" + qsTr("Access code") + ": " + credential
        if (url && server) {
            value += "\n" + qsTr("Access link") + ": " + url.split(/[?#]/)[0]
                + "?server=" + encodeURIComponent(server) + "&device=" + encodeURIComponent(device)
        }
        copy(value)
    }
    component Action: QDIconButton {
        buttonSize: QDIconButton.Size.Small
        buttonStyle: QDIconButton.Style.Transparent
        Accessible.name: toolTipText
    }

    ColumnLayout {
        anchors.fill: parent
        anchors.margins: 15
        spacing: 3
        RowLayout {
            Layout.fillWidth: true
            QDText {
                text: card.localOnly ? qsTr("LAN address") : qsTr("Device ID")
                color: Theme.textSecondary
                type: QDText.Type.Caption
            }
            Item { Layout.fillWidth: true }
            Rectangle {
                width: 7; height: 7; radius: 4
                color: card.online ? Theme.success : card.reconnecting ? Theme.warning : Theme.textSecondary
            }
            QDText {
                type: QDText.Type.Caption
                color: Theme.textSecondary
                text: card.online ? qsTr("Online") : card.reconnecting ? qsTr("Reconnecting") : qsTr("Offline")
            }
        }
        RowLayout {
            Layout.fillWidth: true
            QDText {
                Layout.fillWidth: true
                Layout.minimumWidth: 0
                elide: Text.ElideMiddle
                text: card.device ? card.device.replace(/^(\d{3})(\d{3})(\d{3})$/, "$1 $2 $3") : "—"
                font.pixelSize: card.localOnly ? 19 : 25
                font.weight: Font.DemiBold
                color: Theme.text
                font.letterSpacing: 0.6
            }
            Action {
                iconSource: FluentIconGlyph.copyGlyph
                toolTipText: card.localOnly ? qsTr("Copy address") : qsTr("Copy device ID")
                enabled: !!card.device
                onClicked: card.copy(card.device)
            }
        }
        Rectangle { Layout.fillWidth: true; height: 1; color: Theme.border }
        RowLayout {
            Layout.fillWidth: true
            QDText {
                type: QDText.Type.Caption
                color: Theme.textSecondary
                text: card.localOnly ? qsTr("LAN code") : qsTr("Access code")
            }
            Item { Layout.fillWidth: true }
            QDText {
                visible: !card.localOnly && !!card.access?.settings?.password
                type: QDText.Type.Caption
                color: Theme.textSecondary
                text: qsTr("Security password set")
            }
        }
        RowLayout {
            Layout.fillWidth: true
            QDText {
                Layout.fillWidth: true
                Layout.minimumWidth: 0
                elide: Text.ElideMiddle
                font.pixelSize: card.credential && !card.localOnly ? 21 : Theme.fontSizeMedium
                font.weight: Font.DemiBold
                text: card.credential ? (hideCode.checked || card.localOnly ? "••••••" : card.credential)
                    : card.sharing ? qsTr("Hidden during a session") : card.codeAllowed || card.localOnly ? "—" : qsTr("Disabled")
            }
            Action {
                id: hideCode
                visible: !card.localOnly && !!card.credential
                iconSource: checked ? FluentIconGlyph.viewGlyph : FluentIconGlyph.redEyeGlyph
                toolTipText: checked ? qsTr("Show access code") : qsTr("Hide access code")
                checkable: true
            }
            Action {
                iconSource: FluentIconGlyph.refreshGlyph
                visible: card.codeAllowed && !card.sharing
                enabled: card.online
                toolTipText: qsTr("Refresh access code")
                onClicked: card.controller.refreshAccessCode()
            }
            Action {
                iconSource: FluentIconGlyph.copyGlyph
                toolTipText: qsTr("Copy code")
                enabled: !!card.credential
                onClicked: card.copy(card.credential)
            }
        }
        QDButton {
            Layout.fillWidth: true
            implicitHeight: 32
            text: card.localOnly ? qsTr("Manage LAN access") : qsTr("Copy device info")
            iconText: card.localOnly ? FluentIconGlyph.settingsGlyph : FluentIconGlyph.shareGlyph
            buttonType: QDButton.Type.Secondary
            enabled: card.localOnly || !!card.device
            onClicked: card.localOnly ? card.manage(2) : card.share()
        }
    }
}
