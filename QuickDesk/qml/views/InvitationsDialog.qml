// Copyright 2026 QuickDesk Authors
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "../component"

WorkspaceDialog {
    id: dialog
    objectName: "quickdeskInvitations"
    required property var manager
    property string deviceId: ""
    property string code: ""
    property string createdId: ""
    property string confirming: ""
    property string error: ""
    property var entries: []
    property bool busy: false
    property bool unsupported: false
    property bool copied: false
    readonly property var roles: ["view", "file", "control"]
    readonly property var roleNames: [qsTr("View only"), qsTr("Files only"), qsTr("Remote control")]
    readonly property var durations: [300, 1800, 3600, 86400]
    title: qsTr("Temporary invitations · %1").arg(deviceId)
    dialogWidth: Math.min(width - 32, 580)
    dialogHeight: Math.min(height - 32, 470)

    function openFor(id) {
        if (!id || !manager) return
        reset()
        deviceId = id
        open()
        load()
    }
    function reset() {
        if (manager) manager.cancelInvitationRequest()
        deviceId = error = confirming = createdId = code = ""
        entries = []
        unsupported = busy = copied = false
        role.currentIndex = duration.currentIndex = 0
        uses.value = 1
    }
    function load() {
        busy = true
        confirming = error = ""
        manager.fetchInvitations(deviceId)
    }
    function create() {
        if (busy || unsupported || !deviceId) return
        copied = false
        confirming = error = createdId = code = ""
        busy = true
        manager.createInvitation(deviceId, roles[role.currentIndex], durations[duration.currentIndex], uses.value)
    }
    function revoke(id) {
        if (!id || busy || !deviceId) return
        if (confirming !== id) { confirming = id; return }
        confirming = ""
        busy = true
        manager.revokeInvitation(deviceId, id)
    }
    onClosed: reset()

    property Connections invitationEvents: Connections {
        target: dialog.manager
        function onInvitationsInvalidated() {
            dialog.reset()
            dialog.close()
        }
        function onInvitationsLoaded(id, list) {
            if (!dialog.visible || id !== dialog.deviceId) return
            dialog.busy = false
            dialog.entries = list.filter(row => row.remaining > 0 && dialog.roles.includes(row.role))
        }
        function onInvitationCreated(id, inviteId, value) {
            if (!dialog.visible || id !== dialog.deviceId) return
            dialog.createdId = inviteId
            dialog.code = value
            dialog.load()
        }
        function onInvitationRevoked(id, inviteId) {
            if (!dialog.visible || id !== dialog.deviceId) return
            if (inviteId === dialog.createdId) dialog.createdId = dialog.code = ""
            dialog.load()
        }
        function onInvitationFailed(id, unavailable) {
            if (!dialog.visible || id !== dialog.deviceId) return
            dialog.unsupported = unavailable
            dialog.busy = false
            dialog.error = unavailable ? qsTr("Invitations are unavailable on this server.") : qsTr("Request failed. Please retry.")
        }
    }

    body: [ColumnLayout {
        anchors.fill: parent
        spacing: Theme.spacingSmall
        RowLayout {
            Layout.fillWidth: true
            QDComboBox {
                id: role
                objectName: "invitationRole"
                Layout.fillWidth: true
                Layout.preferredWidth: 145
                model: dialog.roleNames
                enabled: !dialog.busy
            }
            QDComboBox {
                id: duration
                Layout.fillWidth: true
                Layout.preferredWidth: 135
                model: [qsTr("5 minutes"), qsTr("30 minutes"), qsTr("1 hour"), qsTr("24 hours")]
                enabled: !dialog.busy
            }
            QDText { text: qsTr("Uses") }
            SpinBox {
                id: uses
                from: 1
                to: 20
                value: 1
                Accessible.name: qsTr("Uses")
                enabled: !dialog.busy
            }
        }
        QDText {
            Layout.fillWidth: true
            wrapMode: Text.Wrap
            visible: text.length > 0
            text: dialog.error || (dialog.busy ? qsTr("Loading…") : "")
        }
        RowLayout {
            visible: dialog.code.length > 0
            TextField {
                id: secret
                Layout.fillWidth: true
                readOnly: true
                selectByMouse: true
                text: dialog.code
                objectName: "invitationCode"
            }
            QDButton {
                text: dialog.copied ? qsTr("Copied") : qsTr("Copy")
                onClicked: { secret.selectAll(); secret.copy(); secret.deselect(); dialog.copied = true }
            }
        }
        QDText {
            Layout.fillWidth: true
            visible: !!dialog.code
            wrapMode: Text.Wrap
            color: Theme.textSecondary
            text: qsTr("This code is shown only once. Share it only with the intended recipient.")
        }
        ListView {
            id: list
            Layout.fillHeight: true
            Layout.fillWidth: true
            model: dialog.entries
            clip: true
            ScrollBar.vertical: ScrollBar {}
            QDText {
                anchors.centerIn: parent
                visible: list.count === 0 && !dialog.busy && !dialog.error
                text: qsTr("No active invitations")
            }
            delegate: RowLayout {
                required property var modelData
                width: list.width - 12
                height: 58
                ColumnLayout {
                    Layout.fillWidth: true
                    QDText { text: dialog.roleNames[dialog.roles.indexOf(modelData.role)] }
                    QDText {
                        Layout.fillWidth: true
                        color: Theme.textSecondary
                        elide: Text.ElideRight
                        text: qsTr("%1 of %2 left · %3").arg(modelData.remaining).arg(modelData.max_uses)
                            .arg(Qt.formatDateTime(new Date(modelData.expires_at), "yyyy-MM-dd hh:mm"))
                    }
                }
                QDButton {
                    enabled: !dialog.busy
                    text: dialog.confirming === modelData.id ? qsTr("Confirm revoke") : qsTr("Revoke")
                    buttonType: QDButton.Type.Secondary
                    onClicked: dialog.revoke(modelData.id)
                }
            }
        }
    }]
    footer: [
        QDButton {
            text: qsTr("Close")
            buttonType: QDButton.Type.Secondary
            onClicked: dialog.close()
        },
        QDButton {
            enabled: !dialog.busy
            text: qsTr("Refresh")
            buttonType: QDButton.Type.Secondary
            onClicked: { dialog.unsupported = false; dialog.load() }
        },
        QDButton {
            text: qsTr("Create code")
            enabled: !dialog.busy && !dialog.unsupported
            onClicked: dialog.create()
        }
    ]
}
