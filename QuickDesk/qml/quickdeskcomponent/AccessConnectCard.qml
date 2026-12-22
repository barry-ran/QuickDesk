// Copyright 2026 QuickDesk Authors
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "../component"
import "../util/DeviceSort.js" as DeviceSort
import "../views" as Views

QDCard {
    id: card
    required property var controller
    required property var access
    required property var lan
    required property string busyDevice
    signal connect(string device, string credential, string purpose, string method, int days, string lanRequestId)
    signal cancel(string device)
    signal problem(string message)

    readonly property string destination: selector.deviceId.trim()
    readonly property bool byId: /^\d{9}$/.test(destination)
    readonly property string address: destination.split(":")[0]
    readonly property int port: destination.includes(":") ? Number(destination.split(":")[1]) : 53211
    readonly property bool byAddress: !!lan && (destination.includes(".") || !!lan.lanOnly)
    readonly property bool validAddress: {
        if (!/^\d{1,3}(\.\d{1,3}){3}(:\d{1,5})?$/.test(destination) || port < 1 || port > 65535) return false
        var bytes = address.split(".").map(Number)
        if (bytes.some(x => x > 255)) return false
        return bytes[0] === 10 || (bytes[0] === 172 && bytes[1] >= 16 && bytes[1] <= 31)
            || (bytes[0] === 192 && bytes[1] === 168)
    }
    readonly property var capability: access && access.target?.device === destination ? access.target : ({})
    readonly property string purpose: ["control", "view", "file"][modes.choice]
    readonly property var accountDevice: byId && controller?.authManager?.isLoggedIn
        ? (controller.cloudDeviceManager?.myDevices || []).find(row => row.device_id === destination) : null
    readonly property bool unknown: !!accountDevice && DeviceSort.presenceUnknown(accountDevice, controller)
    readonly property bool owned: !!access && !unknown && accountDevice?.logged_in === true
    readonly property var savedGrant: byId ? (access?.grantedDevices || []).find(row => row.device_id === destination) : null
    readonly property string trustedRole: savedGrant?.role || capability.trust || ""
    readonly property bool trusted: byId && (trustedRole === "control" || trustedRole === purpose)
    readonly property var lanTrust: validAddress ? (lan?.trustedPeers || []).find(item =>
        !item.inbound && item.address === address && item.port === port && item.role === purpose
        && item.expiresAt > Date.now() / 1000) : null
    readonly property bool quick: !editing && !password.text && (byAddress ? !!lanTrust : owned || trusted)
    readonly property bool canAsk: !quick && !password.text && (byAddress
        ? validAddress && !!lan?.requestApproval : !capability.checkingTrust && !!capability.request)
    readonly property bool locked: !!busyDevice || !!lanAttempt
    property bool editing: false
    property string lanAttempt: ""
    property string lanPurpose: ""
    property bool lanByCode: false
    property bool lanByTrust: false

    function reset() {
        if (lanAttempt) lan.cancelVerification()
        lanAttempt = ""
        selector.deviceId = ""
        password.clear()
        reveal.checked = false
        approval.close()
        editing = false
    }
    function preset(id, value, mode) {
        editing = false
        selector.deviceId = id
        modes.choice = Math.max(0, ["control", "view", "file"].indexOf(mode))
        password.text = value || ""
        reveal.checked = false
    }
    function recheck(id) {
        if (byId && !byAddress && id === destination) {
            inspectDelay.restart()
        }
    }
    function submit() {
        if (locked) {
            if (lanAttempt) {
                lan.cancelVerification()
                lanAttempt = ""
            } else card.cancel(busyDevice)
            return
        }
        if (canAsk) {
            requestButton.click()
            return
        }
        if (byAddress) {
            if (!validAddress) {
                problem(qsTr("Enter a private IPv4 address and optional port."))
                return
            }
            lanPurpose = purpose
            lanByTrust = quick && !!lanTrust
            lanByCode = !lanByTrust
            lanAttempt = quick && lanTrust ? lan.verifyTrusted(lanTrust.id)
                : lan.verify(address, port, password.text.trim())
            password.clear()
            reveal.checked = false
            if (!lanAttempt) problem(qsTr("Check the LAN address and LAN code."))
            return
        }
        if (!byId) return
        if (quick) {
            card.connect(destination, "", purpose, owned ? "owner" : "trusted", 0, "")
            return
        }
        if (!password.text) return
        var secret = password.text
        if (secret.startsWith("QDL1-") || secret.startsWith("QDT1-")) {
            problem(qsTr("For a LAN code, enter a LAN IP instead of a device ID."))
            return
        }
        var fixed = !secret.startsWith("QDI1-") && encodeURIComponent(secret).replace(/%[0-9A-F]{2}/g, "_").length >= 10
        if (fixed || secret.startsWith("QDI1-")) {
            password.clear()
            reveal.checked = false
        }
        card.connect(destination, secret, purpose, fixed ? "password" : "code", 0, "")
    }
    onDestinationChanged: {
        editing = false
        password.clear()
        reveal.checked = false
        // Read derived address/ID bindings only after the edit has settled.
        inspectDelay.restart()
    }
    Timer {
        id: inspectDelay
        interval: 280
        onTriggered: if (card.access && card.byId && !card.byAddress) card.access.inspect(card.destination)
    }
    Connections {
        target: card.lan
        ignoreUnknownSignals: true
        function onVerified(id, secret, token, server, requestId) {
            if (!card.lanAttempt || card.lanAttempt !== requestId) return
            card.lanAttempt = ""
            if (card.lan.verifiedRole && card.lan.verifiedRole !== card.lanPurpose
                    && !(card.lanByCode && card.lan.verifiedRole === "control")) {
                card.problem(qsTr("The approved permission changed. Please reconnect."))
                return
            }
            card.connect(id, "", card.lanPurpose, "lan", 0, requestId)
        }
        function onVerifyFailed(reason, requestId) {
            if (!card.lanAttempt || card.lanAttempt !== requestId) return
            card.lanAttempt = ""
            if (reason === "cancelled") return
            card.problem(reason === "busy" ? qsTr("The remote device is busy. Please try again later.")
                : reason === "denied" ? qsTr("The other person declined the request.")
                : card.lanByTrust && (reason === "auth_failed" || reason === "trust_expired")
                    ? qsTr("Saved LAN trust is no longer valid. Switch to the LAN code.")
                : reason === "trust_expired" ? qsTr("LAN trust expired. Ask the other person again.")
                : reason === "unsupported" ? qsTr("Ask the other person to enable LAN requests or enter their LAN code.")
                : reason === "storage" ? qsTr("Could not save trust. Check the system credential store.")
                : reason === "timeout" ? qsTr("The LAN request timed out.")
                : reason === "auth_failed" || reason === "invalid_code" ? qsTr("Incorrect LAN code.")
                : reason === "upgrade_required" ? qsTr("Update both desktops to use LAN access.")
                : qsTr("LAN connection failed. Check the address, port and remote listener."))
        }
    }

    ColumnLayout {
        anchors.fill: parent
        anchors.margins: Math.min(16, Math.max(8, (parent.height - 151) / 2))
        spacing: 6
        Rectangle {
            id: modes
            objectName: "quickdeskConnectPurpose"
            property int choice: 0
            Layout.fillWidth: true
            Layout.preferredHeight: 31
            radius: Theme.radiusMedium
            color: Theme.background
            enabled: !card.locked
            RowLayout {
                anchors.fill: parent
                anchors.margins: 2
                spacing: 2
                Repeater {
                    model: [qsTr("Control"), qsTr("View only"), qsTr("Files only")]
                    delegate: Button {
                        id: mode
                        required property int index
                        required property string modelData
                        Layout.fillWidth: true
                        Layout.preferredWidth: 1
                        Layout.fillHeight: true
                        readonly property bool selected: modes.choice === index
                        objectName: "quickdeskAccessMode" + index
                        text: modelData
                        checked: selected
                        Accessible.name: text
                        onClicked: modes.choice = index
                        background: Rectangle {
                            radius: Theme.radiusSmall + 1
                            color: mode.selected ? Theme.surfaceVariant : mode.hovered ? Theme.surfaceHover : "transparent"
                            border.width: mode.visualFocus ? 1 : 0
                            border.color: Theme.primary
                        }
                        contentItem: Text {
                            text: mode.text
                            color: mode.selected ? Theme.text : Theme.textSecondary
                            font.pixelSize: Theme.fontSizeSmall + 1
                            font.weight: mode.selected ? Font.DemiBold : Font.Normal
                            verticalAlignment: Text.AlignVCenter
                            horizontalAlignment: Text.AlignHCenter
                            elide: Text.ElideRight
                        }
                    }
                }
            }
        }
        RemoteDeviceSelector {
            id: selector
            objectName: "quickdeskAccessDestination"
            Layout.fillWidth: true
            mainController: card.controller
            allowAddress: !!card.lan
            enabled: !card.locked
            placeholderText: card.lan?.lanOnly ? qsTr("LAN IP or IP:port") : qsTr("Device ID or LAN IP")
            deviceList: {
                if (card.lan?.lanOnly) return []
                const ids = card.access?.trustedTargets || []
                const history = card.controller?.remoteDeviceManager?.deviceList || []
                return ids.map(id => ({deviceId:id, trusted:true})).concat(
                    history.filter(row => !ids.includes(row.deviceId || row)))
            }
            onDeviceSelected: id => {
                // Reselecting the current row does not emit destinationChanged.
                card.editing = false
                password.clear()
                reveal.checked = false
                card.recheck(id)
                if (!card.owned && card.savedGrant && !card.trusted) {
                    modes.choice = ["control", "view", "file"].indexOf(card.savedGrant.role)
                }
                if (card.owned || card.trusted || card.access?.trustedTargets?.includes(id)) return
                var saved = card.controller.remoteDeviceManager?.getDevicePassword(id)
                if (saved && !saved.startsWith("QDI1-")) password.text = saved
            }
            onDeviceDeleted: id => {
                if (card.access?.trustedTargets?.includes(id)) {
                    forgetPrompt.device = id
                    forgetPrompt.open()
                } else {
                    card.controller.remoteDeviceManager.removeDevice(id)
                    if (id === card.destination) card.reset()
                }
            }
            onNextField: {
                if (card.quick) card.submit()
                else password.forceActiveFocus()
            }
        }
        RowLayout {
            visible: card.quick
            Layout.fillWidth: true
            Layout.preferredHeight: Theme.buttonHeightMedium
            enabled: !card.locked
            QDText {
                Layout.fillWidth: true
                elide: Text.ElideRight
                color: Theme.success
                text: card.byAddress ? qsTr("Trusted LAN device") : card.owned ? qsTr("My device · verified account") : qsTr("Trusted on this computer")
            }
            QDButton {
                text: card.byAddress ? qsTr("Use LAN code") : qsTr("Use password")
                implicitWidth: contentItem.implicitWidth + 12
                buttonType: QDButton.Type.Ghost
                onClicked: {
                    card.editing = true
                    password.forceActiveFocus()
                }
            }
        }
        QDTextField {
            id: password
            objectName: "quickdeskAccessSecret"
            Layout.fillWidth: true
            visible: !card.quick
            enabled: !card.locked
            echoMode: reveal.checked ? TextInput.Normal : TextInput.Password
            placeholderText: card.byAddress ? qsTr("LAN code from the remote device")
                : card.capability.request ? qsTr("Optional · Enter a password to connect directly")
                : qsTr("Access code, password or invitation")
            rightPadding: 40
            maximumLength: 96
            onAccepted: card.submit()
            QDIconButton {
                id: reveal
                anchors.right: parent.right
                anchors.rightMargin: 4
                anchors.verticalCenter: parent.verticalCenter
                checkable: true
                iconSource: checked ? FluentIconGlyph.redEyeGlyph : FluentIconGlyph.viewGlyph
                buttonSize: QDIconButton.Size.Small
                buttonStyle: QDIconButton.Style.Transparent
                Accessible.name: checked ? qsTr("Hide password") : qsTr("Show password")
            }
        }
        RowLayout {
            Layout.fillWidth: true
            QDButton {
                id: requestButton
                objectName: "quickdeskAskToConnect"
                visible: !card.locked && card.canAsk
                Layout.fillWidth: true
                text: card.byAddress ? qsTr("Ask on LAN") : qsTr("Ask for access")
                onClicked: {
                    approval.device = card.destination
                    approval.role = card.purpose
                    duration.currentIndex = 0
                    approval.open()
                }
            }
            QDButton {
                visible: !card.locked && !card.byAddress && !!card.trustedRole && !card.owned
                buttonType: QDButton.Type.Ghost
                text: card.trusted ? qsTr("Forget") : card.trustedRole === "view" ? qsTr("View only") : qsTr("Files only")
                implicitWidth: contentItem.implicitWidth + 14
                onClicked: {
                    if (card.trusted) {
                        forgetPrompt.device = card.destination
                        forgetPrompt.open()
                    } else {
                        card.preset(card.destination, "", card.trustedRole)
                    }
                }
            }
            QDButton {
                objectName: "quickdeskStartConnection"
                visible: card.locked || !card.canAsk
                Layout.fillWidth: true
                Layout.minimumWidth: 78
                text: card.locked ? qsTr("Cancel") : card.byAddress ? qsTr("Connect via LAN")
                    : card.quick ? qsTr("Connect directly") : qsTr("Connect")
                buttonType: card.locked ? QDButton.Type.Secondary : QDButton.Type.Primary
                enabled: card.locked || (card.byAddress ? card.validAddress && (card.quick || !!password.text)
                    : card.byId && (card.quick || !!password.text))
                onClicked: card.submit()
            }
        }
    }
    Views.WorkspaceDialog {
        id: approval
        property string device: ""
        property string role: ""
        title: qsTr("Ask for access")
        dialogWidth: 420
        dialogHeight: 300
        body: [ColumnLayout {
            anchors.fill: parent
            QDText {
                Layout.fillWidth: true
                font.weight: Font.DemiBold
                text: qsTr("%1 · %2").arg(approval.device).arg(approval.role === "file" ? qsTr("Files only")
                    : approval.role === "view" ? qsTr("View only") : qsTr("Control"))
            }
            QDText {
                Layout.fillWidth: true
                color: Theme.textSecondary
                wrapMode: Text.WordWrap
                text: card.byAddress
                    ? qsTr("Both people must compare the codes within 90 seconds. LAN requests must be enabled on the remote device.")
                    : qsTr("The other person has 60 seconds to respond. They will see this computer's name and network address.")
            }
            QDComboBox {
                id: duration
                objectName: "quickdeskTrustDuration"
                Layout.fillWidth: true
                model: [qsTr("This session only"), qsTr("Request trust for 1 day"),
                        qsTr("Request trust for 7 days"), qsTr("Request trust for 30 days")]
            }
        }]
        footer: [
            QDButton { text: qsTr("Cancel"); buttonType: QDButton.Type.Secondary; onClicked: approval.close() },
            QDButton {
                objectName: "quickdeskSendAccessRequest"
                text: qsTr("Send request")
                onClicked: {
                    approval.close()
                    if (approval.device !== card.destination || card.locked) return
                    card.editing = false
                    var days = [0,1,7,30][duration.currentIndex]
                    if (card.byAddress) {
                        card.lanPurpose = approval.role
                        card.lanByCode = false
                        card.lanByTrust = false
                        card.lanAttempt = card.lan.requestApproval(card.address, card.port, approval.role, days)
                        if (!card.lanAttempt) card.problem(qsTr("Check the LAN address and LAN code."))
                    } else {
                        card.connect(approval.device, "", approval.role, "request", days, "")
                    }
                }
            }
        ]
    }
    Views.WorkspaceDialog {
        id: forgetPrompt
        property string device: ""
        title: qsTr("Forget this device?")
        dialogWidth: 390
        dialogHeight: 215
        body: [QDText {
            width: parent.width
            wrapMode: Text.WordWrap
            text: qsTr("Remove the trusted credential for %1 from this computer. Future connections will require authorization.").arg(forgetPrompt.device)
        }]
        footer: [
            QDButton { text: qsTr("Cancel"); buttonType: QDButton.Type.Secondary; onClicked: forgetPrompt.close() },
            QDButton { text: qsTr("Forget"); onClicked: { forgetPrompt.close(); card.access.forget(forgetPrompt.device) } }
        ]
    }
}
