// Copyright 2026 QuickDesk Authors
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "../component"

WorkspaceDialog {
    id: dialog
    objectName: "quickdeskAccessSettings"
    required property var access
    required property var lan
    required property var controller
    property var refreshPolicy: null
    property int tab: 0
    property string message: ""
    property bool failed: false
    property string confirmId: ""
    readonly property var settings: access?.settings || ({})
    readonly property bool supported: !!settings.available && !lan?.lanOnly
    readonly property bool busy: !!access?.saving
    title: qsTr("Access settings")
    dialogWidth: 554
    dialogHeight: 505

    function notify(text, error) {
        failed = !!error
        message = text
    }
    function clearSensitive() {
        first.clear()
        second.clear()
        confirmId = ""
    }
    function openTab(page) {
        clearSensitive()
        tab = page
        message = ""
        if (access && !lan?.lanOnly) access.refreshSettings()
        if (page === 1 && access && supported) access.refreshTrusted()
        if (lan) {
            lan.refreshAddresses()
            enabledLan.checked = lan.enabled
            onlyLan.checked = lan.configuredLanOnly
            retain.checked = !!lan.retainCode
            lanPort.text = String(lan.port)
            selectAddress()
        }
        open()
    }
    function selectAddress() {
        if (!lan) return
        addresses.currentIndex = Math.max(0, lan.addresses.indexOf(lan.address))
    }
    function roleLabel(role) {
        return role === "view" ? qsTr("View only") : role === "file" ? qsTr("Files only") : qsTr("Control")
    }
    onClosed: clearSensitive()
    Connections {
        target: dialog.access
        function onSaved() {
            dialog.clearSensitive()
            dialog.notify(qsTr("Access settings updated."), false)
        }
        function onNotice(code) {
            if (!dialog.visible) return
            dialog.notify(code === "BAD_PASSWORD" ? qsTr("Use 10–72 bytes including a letter and a number.")
                : code === "SECURE_REQUIRED" ? qsTr("Use an encrypted signaling server to manage access.")
                : code === "RATE_LIMITED" ? qsTr("Too many attempts. Try again later.")
                : qsTr("Could not update access. Check the server and try again."), true)
        }
        function onSettingsChanged() {
            if (dialog.visible && dialog.tab === 1 && dialog.supported) dialog.access.refreshTrusted()
        }
    }
    Connections {
        target: dialog.lan
        function onChanged() {
            if (dialog.visible && addresses.currentIndex < 0) dialog.selectAddress()
        }
    }

    component Caption: QDText {
        Layout.fillWidth: true
        wrapMode: Text.WordWrap
        color: Theme.textSecondary
        type: QDText.Type.Caption
    }
    component Title: QDText {
        Layout.fillWidth: true
        font.weight: Font.DemiBold
        wrapMode: Text.WordWrap
    }
    component PlainButton: QDButton {
        buttonType: QDButton.Type.Secondary
        implicitWidth: contentItem.implicitWidth + 20
    }
    body: [ColumnLayout {
        anchors.fill: parent
        spacing: 10
        RowLayout {
            Layout.fillWidth: true
            Repeater {
                model: [qsTr("Security"), qsTr("Trusted devices"), qsTr("LAN access")]
                delegate: QDButton {
                    required property int index
                    required property string modelData
                    objectName: "quickdeskAccessTab" + index
                    text: modelData
                    enabled: !dialog.busy && (index === 2 ? !!dialog.lan : !dialog.lan?.lanOnly)
                    Layout.fillWidth: true
                    Layout.preferredWidth: 1
                    buttonType: dialog.tab === index ? QDButton.Type.Primary : QDButton.Type.Ghost
                    onClicked: {
                        dialog.tab = index
                        dialog.clearSensitive()
                        dialog.message = ""
                        if (index === 1 && dialog.supported) dialog.access.refreshTrusted()
                    }
                }
            }
        }
        Caption {
            visible: !!dialog.message
            text: dialog.message
            color: dialog.failed ? Theme.error : Theme.success
        }
        ColumnLayout {
            visible: dialog.tab !== 2 && !dialog.supported
            Layout.fillHeight: true
            Layout.fillWidth: true
            Item { Layout.fillHeight: true }
            Title { text: qsTr("Access management unavailable") }
            Caption {
                text: dialog.settings.error === "SECURE_REQUIRED"
                    ? qsTr("Use an encrypted signaling server to manage access.")
                    : qsTr("Check the host connection and server version. Existing access codes still work with older servers.")
            }
            PlainButton {
                text: qsTr("Retry")
                enabled: !!dialog.access
                onClicked: dialog.access.refreshSettings()
            }
            Item { Layout.fillHeight: true }
        }
        Flickable {
            visible: dialog.tab === 0 && dialog.supported
            Layout.fillWidth: true
            Layout.fillHeight: true
            boundsBehavior: Flickable.StopAtBounds
            clip: true
            contentHeight: security.implicitHeight
            ScrollBar.vertical: QDScrollBar { autoHide: false }
            ColumnLayout {
                id: security
                width: parent.width - 14
                spacing: 10
                enabled: !dialog.busy
                RowLayout {
                    ColumnLayout {
                        Title { text: qsTr("Allow access codes") }
                        Caption { text: qsTr("Keep your existing code and refresh schedule. Turning this off also blocks older clients using the code.") }
                    }
                    QDSwitch {
                        objectName: "quickdeskEnableAccessCode"
                        checked: !!dialog.settings.code
                        checkable: false
                        Accessible.name: qsTr("Allow access codes")
                        onClicked: {
                            if (checked) dialog.confirmId = "disable"
                            else dialog.access.updateSettings({access_code_enabled:true})
                        }
                    }
                }
                RowLayout {
                    visible: !!dialog.refreshPolicy && !!dialog.settings.code
                    QDText { text: qsTr("Refresh access code"); Layout.fillWidth: true }
                    QDComboBox {
                        Layout.preferredWidth: 202
                        readonly property var intervals: [-1,-2,30,120,360,720,1440]
                        model: [qsTr("Manually"), qsTr("After the last session"), qsTr("Every 30 minutes"),
                            qsTr("Every 2 hours"), qsTr("Every 6 hours"), qsTr("Every 12 hours"), qsTr("Every 24 hours")]
                        currentIndex: intervals.indexOf(dialog.refreshPolicy?.accessCodeRefreshInterval)
                        onActivated: index => dialog.refreshPolicy.accessCodeRefreshInterval = intervals[index]
                    }
                }
                RowLayout {
                    ColumnLayout {
                        Title { text: qsTr("Allow requests without a password") }
                        Caption { text: qsTr("You must approve each request within 60 seconds. Only approve people you recognize.") }
                    }
                    QDSwitch {
                        objectName: "quickdeskEnableRequests"
                        checked: !!dialog.settings.requests
                        checkable: false
                        Accessible.name: qsTr("Allow requests without a password")
                        onClicked: dialog.access.updateSettings({allow_requests:!checked})
                    }
                }
                Rectangle { Layout.fillWidth: true; height: 1; color: Theme.border }
                RowLayout {
                    Title { text: dialog.settings.password ? qsTr("Change security password") : qsTr("Set a security password") }
                    PlainButton {
                        visible: !!dialog.settings.password
                        text: qsTr("Remove")
                        onClicked: dialog.confirmId = "remove"
                    }
                }
                Caption { text: qsTr("Independent of your access code. Use 10–72 bytes including a letter and a number.") }
                RowLayout {
                    Layout.fillWidth: true
                    QDTextField {
                        id: first
                        objectName: "quickdeskSecurityPassword"
                        Layout.fillWidth: true
                        Layout.preferredWidth: 1
                        echoMode: TextInput.Password
                        maximumLength: 72
                        placeholderText: qsTr("New password")
                        onAccepted: second.forceActiveFocus()
                    }
                    QDTextField {
                        id: second
                        objectName: "quickdeskRepeatPassword"
                        Layout.fillWidth: true
                        Layout.preferredWidth: 1
                        echoMode: TextInput.Password
                        maximumLength: 72
                        placeholderText: qsTr("Confirm password")
                    }
                    PlainButton {
                        objectName: "quickdeskSavePassword"
                        text: qsTr("Save")
                        enabled: !!first.text && !!second.text && !dialog.confirmId
                        onClicked: {
                            if (first.text !== second.text) {
                                dialog.notify(qsTr("Passwords do not match."), true)
                                return
                            }
                            dialog.access.updateSettings({password:first.text})
                        }
                    }
                }
            }
        }
        ColumnLayout {
            Layout.fillHeight: true
            Layout.fillWidth: true
            visible: dialog.tab === 1 && dialog.supported
            Caption { text: qsTr("Only devices you approved appear here. Revoking access prevents future connections.") }
            QDText {
                visible: !trustedList.count
                Layout.alignment: Qt.AlignHCenter
                text: qsTr("No trusted devices")
            }
            ListView {
                id: trustedList
                objectName: "quickdeskTrustedList"
                Layout.fillWidth: true
                Layout.fillHeight: true
                clip: true
                ScrollBar.vertical: QDScrollBar { autoHide: false }
                model: dialog.access?.trusted || []
                delegate: RowLayout {
                    id: row
                    required property var modelData
                    width: ListView.view.width - 16
                    height: 76
                    ColumnLayout {
                        Layout.minimumWidth: 0
                        Layout.fillWidth: true
                        QDText {
                            Layout.fillWidth: true
                            textFormat: Text.PlainText
                            elide: Text.ElideMiddle
                            font.weight: Font.DemiBold
                            text: row.modelData.name + " · " + dialog.roleLabel(row.modelData.role)
                        }
                        Caption {
                            text: qsTr("Expires %1").arg(Qt.formatDateTime(new Date(row.modelData.expires_at), "yyyy-MM-dd hh:mm"))
                        }
                        Caption {
                            text: row.modelData.last_used_at ? qsTr("Last used %1").arg(Qt.formatDateTime(new Date(row.modelData.last_used_at), "yyyy-MM-dd hh:mm"))
                                : qsTr("Not used yet")
                        }
                    }
                    PlainButton {
                        text: qsTr("Revoke")
                        onClicked: dialog.confirmId = row.modelData.id
                    }
                }
            }
        }
        Flickable {
            clip: true
            Layout.fillWidth: true
            Layout.fillHeight: true
            visible: dialog.tab === 2
            boundsBehavior: Flickable.StopAtBounds
            contentHeight: network.implicitHeight
            ScrollBar.vertical: QDScrollBar { autoHide: false }
            ColumnLayout {
                id: network
                width: parent.width - 14
                spacing: 9
                RowLayout {
                    Title { text: qsTr("Allow connections on this LAN") }
                    QDSwitch {
                        id: enabledLan
                        objectName: "quickdeskEnableLan"
                        Accessible.name: qsTr("Allow connections on this LAN")
                    }
                }
                Caption { text: qsTr("Only clients on the selected local network can connect. Share the LAN code separately from the address.") }
                RowLayout {
                    Layout.fillWidth: true
                    enabled: enabledLan.checked
                    QDComboBox {
                        id: addresses
                        objectName: "quickdeskLanAddress"
                        Layout.fillWidth: true
                        model: dialog.lan?.addresses || []
                        Accessible.name: qsTr("Local network interface")
                    }
                    QDTextField {
                        id: lanPort
                        Layout.preferredWidth: 95
                        maximumLength: 5
                        validator: IntValidator { bottom: 1024; top: 65535 }
                        placeholderText: qsTr("Port")
                        Accessible.name: placeholderText
                    }
                    PlainButton {
                        text: qsTr("Refresh")
                        onClicked: dialog.lan.refreshAddresses()
                    }
                }
                QDCheckBox {
                    id: onlyLan
                    enabled: enabledLan.checked
                    text: qsTr("LAN only · disconnect cloud services after restart")
                }
                QDCheckBox {
                    id: retain
                    visible: !!dialog.lan?.setRetainCode
                    enabled: enabledLan.checked
                    text: qsTr("Keep the LAN code after restart on this computer")
                }
                RowLayout {
                    PlainButton {
                        objectName: "quickdeskApplyLan"
                        text: qsTr("Apply")
                        enabled: !enabledLan.checked || (!!addresses.currentText && lanPort.acceptableInput)
                        onClicked: {
                            const ok = dialog.lan.configure(enabledLan.checked, enabledLan.checked && onlyLan.checked,
                                addresses.currentText, Number(lanPort.text || 53211))
                            if (ok && dialog.lan.setRetainCode && dialog.lan.retainCode !== retain.checked)
                                dialog.lan.setRetainCode(retain.checked)
                            if (!ok) dialog.notify(qsTr("Check the LAN address and port."), true)
                            else dialog.notify(dialog.lan.restartRequired ? qsTr("Restart QuickDesk to switch connection modes.") : qsTr("LAN settings updated."), false)
                        }
                    }
                    Caption {
                        text: dialog.lan?.error ? qsTr("Listener unavailable. Check the address, port and client version.")
                            : dialog.lan?.running ? dialog.lan.address + ":" + dialog.lan.port : qsTr("Not listening")
                        color: dialog.lan?.error ? Theme.error : Theme.textSecondary
                    }
                }
                RowLayout {
                    visible: !!dialog.lan?.running
                    PlainButton {
                        text: qsTr("Copy address")
                        onClicked: {
                            dialog.controller.copyToClipboard(dialog.lan.address + ":" + dialog.lan.port)
                            dialog.notify(qsTr("Address copied."), false)
                        }
                    }
                    PlainButton {
                        text: qsTr("Copy LAN code")
                        onClicked: {
                            dialog.controller.copyToClipboard(dialog.lan.accessCode)
                            dialog.notify(qsTr("LAN code copied."), false)
                        }
                    }
                    PlainButton { text: qsTr("Reset code"); onClicked: dialog.confirmId = "rotate" }
                }
                Caption {
                    visible: !!dialog.lan?.volatileCode
                    text: qsTr("The LAN code could not be saved. It will change after a restart.")
                }
            }
        }
        RowLayout {
            visible: !!dialog.confirmId
            Caption {
                text: dialog.confirmId === "rotate" ? qsTr("Reset the LAN code? Existing LAN connections may end.")
                    : dialog.confirmId === "remove" ? qsTr("Remove the security password?")
                    : dialog.confirmId === "disable" ? qsTr("Block new connections using the access code?")
                    : qsTr("Revoke this device's trust?")
            }
            PlainButton { text: qsTr("Cancel"); onClicked: dialog.confirmId = "" }
            QDButton {
                enabled: !dialog.busy
                text: qsTr("Confirm")
                buttonType: QDButton.Type.Danger
                onClicked: {
                    const id = dialog.confirmId
                    dialog.confirmId = ""
                    if (id === "rotate") dialog.lan.rotateCode()
                    else if (id === "remove") dialog.access.updateSettings({password:""})
                    else if (id === "disable") dialog.access.updateSettings({access_code_enabled:false})
                    else dialog.access.revoke(id)
                }
            }
        }
    }]
    footer: [QDButton { text: qsTr("Done"); enabled: !dialog.busy; onClicked: dialog.close() }]
}
