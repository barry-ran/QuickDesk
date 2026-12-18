// Copyright 2026 QuickDesk Authors
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "../component"

WorkspaceDialog {
    id: dialog
    objectName: "quickdeskGrantedDevices"
    required property var access
    required property var nameFor
    property string confirming: ""
    signal connectRequested(string deviceId, string role)

    title: qsTr("Devices you can access")
    dialogWidth: Math.min(width - 32, 610)
    dialogHeight: Math.min(height - 32, 448)
    onClosed: confirming = ""
    function roleName(role) {
        return role === "view" ? qsTr("View only") : role === "file" ? qsTr("Files only") : qsTr("Control")
    }

    body: [ColumnLayout {
        anchors.fill: parent
        spacing: Theme.spacingSmall
        QDText {
            Layout.fillWidth: true
            color: Theme.textSecondary
            wrapMode: Text.Wrap
            text: dialog.confirming
                ? qsTr("Forget this authorization on this computer? You will need permission again.")
                : qsTr("Access saved on this computer for the current account and server. The host checks each connection.")
        }
        ListView {
            id: list
            objectName: "quickdeskGrantedList"
            Layout.fillWidth: true
            Layout.fillHeight: true
            clip: true
            model: dialog.access?.grantedDevices || []
            ScrollBar.vertical: QDScrollBar {}
            QDText {
                anchors.centerIn: parent
                width: parent.width - 30
                horizontalAlignment: Text.AlignHCenter
                wrapMode: Text.Wrap
                color: Theme.textSecondary
                visible: list.count === 0
                text: qsTr("No saved access yet. Request trust for 1, 7 or 30 days when connecting to a device.")
            }
            delegate: RowLayout {
                id: row
                required property var modelData
                readonly property string deviceId: modelData.device_id
                width: list.width - 16
                height: 72
                spacing: Theme.spacingSmall
                ColumnLayout {
                    Layout.fillWidth: true
                    Layout.minimumWidth: 0
                    QDText {
                        Layout.fillWidth: true
                        elide: Text.ElideMiddle
                        textFormat: Text.PlainText
                        font.weight: Font.DemiBold
                        text: dialog.nameFor(row.deviceId) || row.deviceId
                    }
                    QDText {
                        Layout.fillWidth: true
                        type: QDText.Type.Caption
                        color: Theme.textSecondary
                        text: qsTr("%1 · Expires %2").arg(dialog.roleName(row.modelData.role))
                            .arg(Qt.formatDateTime(new Date(row.modelData.expires_at), "yyyy-MM-dd hh:mm"))
                    }
                }
                QDButton {
                    text: dialog.confirming === row.deviceId ? qsTr("Confirm") : qsTr("Forget")
                    buttonType: QDButton.Type.Ghost
                    onClicked: {
                        if (dialog.confirming === row.deviceId) {
                            dialog.confirming = ""
                            dialog.access.forget(row.deviceId)
                        } else {
                            dialog.confirming = row.deviceId
                        }
                    }
                }
                QDButton {
                    objectName: "quickdeskGrantConnect-" + row.deviceId
                    text: dialog.confirming === row.deviceId ? qsTr("Cancel") : qsTr("Connect directly")
                    onClicked: {
                        if (dialog.confirming === row.deviceId) {
                            dialog.confirming = ""
                            return
                        }
                        dialog.close()
                        dialog.connectRequested(row.deviceId, row.modelData.role)
                    }
                }
            }
        }
    }]
    footer: [QDButton {
        text: qsTr("Close")
        buttonType: QDButton.Type.Secondary
        onClicked: dialog.close()
    }]
}
