import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import QuickDesk 1.0
import "../component"
import "../quickdeskcomponent"
import "../views" as Views

Item {
    id: root
    
    // Controller reference passed from MainWindow
    property var mainController
    property var diagnostics: null
    readonly property var access: mainController?.access || null
    readonly property var lan: mainController?.hostManager?.lanAccess || null
    property string connectingDevice: ""
    readonly property string recent: diagnostics ? diagnostics.latest : ""
    
    // Aborted connections (window creation failed) - suppress state change toasts
    property var abortedConnections: ({})
    
    // Signal for connection request
    signal connectRequested(string deviceId, string password, string purpose, string method, int trustDays, string lanRequestId)
    
    // Signal for viewing existing connection
    signal wallRequested()
    signal devicesRequested()
    signal grantsRequested()
    signal viewConnectionRequested(string deviceId)
    
    // Signal for disconnecting from remote host (unified)
    signal disconnectRequested(string deviceId)
    
    // Signal for showing toast (unified toast in MainWindow)
    signal showToast(string message, int toastType)
    
    // All connection entry points fill the same form and use the same flow.
    function connectWithCredentials(deviceId, password, purpose) {
        if (connectingDevice) return
        connectCard.preset(deviceId, password, purpose)
        if (!/^\d{9}$/.test(deviceId)) {
            root.showToast(qsTr("Device ID must be 9 digits"), 2)
            return
        }
        if (password.length === 0) {
            root.showToast(qsTr("Please enter access password"), 2)
            return
        }
        connectCard.submit()
    }

    function clearWorkspace() {
        connectingDevice = ""
        connectCard.reset()
        accessDialog.close()
        details.close()
        details.selected = ""
        if (diagnostics) diagnostics.clear()
    }
    // Function to reset connecting state (called when duplicate connection detected)
    function resetConnectingState(id) {
        if (!id || id === connectingDevice) {
            connectingDevice = ""
        }
        connectCard.recheck(id)
    }

    Rectangle {
        anchors.fill: parent
        color: Theme.background
        
        // 2x2 Grid Layout
        GridLayout {
            anchors.fill: parent
            anchors.margins: Theme.spacingLarge
            columns: 2
            rows: 2
            columnSpacing: Theme.spacingLarge
            rowSpacing: Theme.spacingLarge
            
            // ========== Row 1: Left (Host Info) and Right (Connected Clients) ==========
            
            // Host Information Card (Row 1, Col 1)
            ColumnLayout {
                Layout.row: 0
                Layout.column: 0
                Layout.fillWidth: true
                Layout.fillHeight: true
                Layout.preferredWidth: parent.width / 2
                Layout.minimumHeight: 200
                spacing: Theme.spacingSmall
                
                RowLayout {
                    Layout.fillWidth: true
                    Text {
                        Layout.fillWidth: true
                        text: qsTr("This device")
                        font.pixelSize: Theme.fontSizeLarge
                        font.weight: Font.DemiBold
                        color: Theme.text
                        elide: Text.ElideRight
                    }
                    QDButton {
                        objectName: "quickdeskManageAccess"
                        text: qsTr("Access settings")
                        iconText: FluentIconGlyph.settingsGlyph
                        implicitWidth: contentItem.implicitWidth + 12
                        implicitHeight: 26
                        buttonType: QDButton.Type.Ghost
                        onClicked: accessDialog.openTab(root.lan?.lanOnly ? 2 : 0)
                    }
                }
                LocalAccessCard {
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    controller: root.mainController
                    access: root.access
                    lan: root.lan
                    onCopied: root.showToast(qsTr("Copied to clipboard"), QDToast.Type.Success)
                    onManage: tab => accessDialog.openTab(tab)
                }
            }

            // Connected Clients List (Row 1, Col 2)
            ConnectionListPanel {
                Layout.row: 0
                Layout.column: 1
                Layout.fillWidth: true
                Layout.fillHeight: true
                Layout.preferredWidth: parent.width / 2
                Layout.minimumWidth: 200
                Layout.minimumHeight: 200
                mainController: root.mainController
                panelType: "clients"
                
                onViewConnectionRequested: function(deviceId) {
                    console.log("View connection requested:", deviceId)
                    root.viewConnectionRequested(deviceId)
                }
            }
            
            // ========== Row 2: Left (Connect to Remote) and Right (My Remote Connections) ==========
            
            // Connect to Remote Card (Row 2, Col 1)
            ColumnLayout {
                Layout.row: 1
                Layout.column: 0
                Layout.fillWidth: true
                Layout.fillHeight: true
                Layout.preferredWidth: parent.width / 2
                Layout.minimumHeight: 200
                spacing: Theme.spacingSmall
                
                RowLayout {
                    Layout.fillWidth: true
                    Layout.preferredHeight: 26
                    Text {
                        Layout.fillWidth: true
                        text: root.recent && (root.connectingDevice || connectCard.destination === root.recent)
                            ? root.diagnostics.summary(root.recent) : qsTr("Connect to Remote")
                        elide: Text.ElideRight
                        font.pixelSize: Theme.fontSizeLarge
                        font.weight: Font.DemiBold
                        color: Theme.text
                    }
                    QDButton {
                        objectName: "quickdeskShowGrants"
                        visible: !root.lan?.lanOnly && !!root.access?.grantedDevices?.length && !root.connectingDevice
                        text: qsTr("Granted access (%1)").arg(root.access?.grantedDevices?.length || 0)
                        buttonType: QDButton.Type.Ghost
                        implicitWidth: contentItem.implicitWidth + 12
                        implicitHeight: 26
                        onClicked: root.grantsRequested()
                    }
                    QDButton {
                        visible: !!root.recent
                        objectName: "quickdeskOpenDiagnostics"
                        buttonType: QDButton.Type.Ghost
                        implicitWidth: contentItem.implicitWidth + 16
                        implicitHeight: 26
                        text: qsTr("Diagnostics")
                        onClicked: { details.selected = root.recent; details.open() }
                    }
                }

                AccessConnectCard {
                    id: connectCard
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    controller: root.mainController
                    access: root.access
                    lan: root.lan
                    busyDevice: root.connectingDevice
                    onConnect: (id, value, role, method, days, lanRequestId) => {
                        root.connectingDevice = id
                        root.connectRequested(id, value, role, method, days, lanRequestId)
                    }
                    onCancel: id => root.diagnostics.cancel(id)
                    onProblem: message => root.showToast(message, QDToast.Type.Warning)
                }
            }

            // My Remote Connections List (Row 2, Col 2)
            ConnectionListPanel {
                Layout.row: 1
                Layout.column: 1
                Layout.fillWidth: true
                Layout.fillHeight: true
                Layout.preferredWidth: parent.width / 2
                Layout.minimumWidth: 200
                Layout.minimumHeight: 200
                mainController: root.mainController
                panelType: "connections"
                onWallRequested: root.wallRequested()
                onDevicesRequested: root.devicesRequested()
                
                onViewConnectionRequested: function(deviceId) {
                    console.log("View connection requested:", deviceId)
                    // Emit signal to parent (MainWindow) to show remote window
                    // MainWindow will handle validation and error messages
                    root.viewConnectionRequested(deviceId)
                }
                
                onDisconnectRequested: function(deviceId) {
                    console.log("Disconnect requested:", deviceId)
                    // Forward to MainWindow for unified handling
                    root.disconnectRequested(deviceId)
                }
            }
        }
    }
    
    function connectOwned(id, role) {
        if (connectingDevice) return
        connectCard.preset(id, "", role)
        connectingDevice = id
        connectRequested(id, "", role || "control", "owner", 0, "")
    }
    function connectTrusted(id, role) {
        if (connectingDevice || lan?.lanOnly) return
        connectCard.preset(id, "", role)
        connectingDevice = id
        connectRequested(id, "", role, "trusted", 0, "")
    }
    ConfigViewModel { id: refreshPolicyModel }
    Views.AccessSettingsDialog {
        refreshPolicy: refreshPolicyModel
        id: accessDialog
        access: root.access
        lan: root.lan
        controller: root.mainController
    }
    Connections {
        target: root.lan
        ignoreUnknownSignals: true
        function onNotice(reason) {
            if (!accessDialog.visible)
                root.showToast(accessDialog.lanNotice(reason), reason === "revoked" ? QDToast.Type.Success : QDToast.Type.Warning)
        }
    }
    Connections {
        target: root.access
        function onAwaitingDecision(id) {
            if (root.diagnostics) root.diagnostics.stage(id, "approval")
        }
        function onNotice(code) {
            if (!accessDialog.visible && code === "VAULT_UNAVAILABLE")
                root.showToast(qsTr("Could not save trust in the system credential store."), QDToast.Type.Warning)
        }
    }
    Views.WorkspaceDialog {
        id: details
        objectName: "quickdeskDiagnosticsDialog"
        property string selected: ""
        title: qsTr("Connection diagnostics")
        dialogWidth: 450
        dialogHeight: 395
        body: [ColumnLayout {
            anchors.fill: parent
            QDComboBox {
                Layout.fillWidth: true
                model: root.diagnostics ? root.diagnostics.order : []
                currentIndex: model.indexOf(details.selected)
                onActivated: index => details.selected = model[index]
            }
            Text {
                Layout.fillWidth: true
                Layout.fillHeight: true
                wrapMode: Text.WordWrap
                color: Theme.text
                textFormat: Text.PlainText
                lineHeight: 1.3
                text: root.diagnostics ? root.diagnostics.report(details.selected) : ""
            }
            Text {
                Layout.fillWidth: true
                color: Theme.textSecondary
                wrapMode: Text.WordWrap
                text: qsTr("Reports exclude IDs, addresses and access codes.")
            }
        }]
        footer: [
            QDButton {
                text: qsTr("Copy report")
                enabled: !!details.selected
                onClicked: {
                    root.mainController.copyToClipboard(root.diagnostics.report(details.selected))
                    root.showToast(qsTr("Report copied"), QDToast.Type.Success)
                    details.close()
                }
            },
            QDButton {
                text: qsTr("Close")
                buttonType: QDButton.Type.Secondary
                onClicked: details.close()
            }
        ]
    }

    // Listen to connection state changes
    Connections {
        target: mainController.clientManager
        
        function onConnectionStateChanged(deviceId, state, hostInfo) {
            console.log("Connection state changed:", deviceId, state)
            
            if (state === "failed" || state === "disconnected") root.resetConnectingState(deviceId)
            
            // Skip toasts for aborted connections (window creation failed)
            if (root.abortedConnections && root.abortedConnections[deviceId]) {
                return
            }
            
            if (state === "failed" && root.diagnostics?.records[deviceId]) {
                root.showToast(qsTr("Connection failed. Open diagnostics for details."), QDToast.Type.Error)
            }
        }
        function onErrorOccurred(deviceId, code, message) {
            root.resetConnectingState(deviceId)
            if (root.diagnostics?.records[deviceId]) {
                Qt.callLater(function() {
                    if (root.diagnostics) root.showToast(root.diagnostics.summary(deviceId), QDToast.Type.Error)
                })
            }
        }
    }

    Component.onCompleted: {
        console.log("RemoteControlPage loaded, size:", width, "x", height)
        console.log("mainController:", mainController)
        if (mainController) {
            console.log("  deviceId:", mainController.deviceId)
        }
    }
    
    // Connect to refresh access code result
    Connections {
        target: mainController.hostManager
        function onRefreshAccessCodeResult(success, errorCode, errorMessage) {
            if (success) {
                root.showToast(qsTr("Access code refreshed successfully"), QDToast.Type.Success)
            } else {
                var reason = root.diagnostics?.serviceMessage(errorCode) || errorMessage
                root.showToast(qsTr("Refresh failed: ") + reason, QDToast.Type.Error)
            }
        }
    }
}
