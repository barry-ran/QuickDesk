import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "../component"
import "../quickdeskcomponent"
import "../views" as Views

Item {
    id: root
    
    // Controller reference passed from MainWindow
    property var mainController
    property var diagnostics: null
    property string connectingDevice: ""
    readonly property string recent: diagnostics ? diagnostics.latest : ""
    
    // Aborted connections (window creation failed) - suppress state change toasts
    property var abortedConnections: ({})
    
    // Signal for connection request
    signal connectRequested(string deviceId, string password, string purpose)
    
    // Signal for viewing existing connection
    signal viewConnectionRequested(string deviceId)
    
    // Signal for disconnecting from remote host (unified)
    signal disconnectRequested(string deviceId)
    
    // Signal for showing toast (unified toast in MainWindow)
    signal showToast(string message, int toastType)
    
    // All connection entry points fill the same form and use the same flow.
    function connectWithCredentials(deviceId, password, purpose) {
        remoteDeviceSelector.deviceId = deviceId
        remotePasswordInput.text = password
        if (!/^\d{9}$/.test(deviceId)) {
            root.showToast(qsTr("Device ID must be 9 digits"), 2)
            return
        }
        if (password.length === 0) {
            root.showToast(qsTr("Please enter access password"), 2)
            return
        }
        connectingDevice = deviceId
        root.connectRequested(deviceId, password, purpose || "control")
        if (password.startsWith("QDI1-")) remotePasswordInput.clear()
    }

    function clearWorkspace() {
        connectingDevice = ""
        remotePasswordInput.clear()
        showPasswordBtn.checked = false
        details.close()
        details.selected = ""
        if (diagnostics) diagnostics.clear()
    }
    // Function to reset connecting state (called when duplicate connection detected)
    function resetConnectingState(id) {
        if (!id || id === connectingDevice) connectingDevice = ""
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
                
                Text {
                    text: qsTr("Host Information")
                    font.pixelSize: Theme.fontSizeLarge
                    font.weight: Font.DemiBold
                    color: Theme.text
                }
                
                QDCard {
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    
                    Column {
                        id: cardColumn
                        anchors.fill: parent
                        anchors.margins: Theme.spacingLarge
                        spacing: Theme.spacingMedium
                        
                        // Device ID
                        Text {
                            width: parent.width
                            text: qsTr("Device ID")
                            font.pixelSize: Theme.fontSizeSmall
                            color: Theme.textSecondary
                        }
                        
                        Row {
                            width: parent.width
                            height: copyIdBtn.height
                            spacing: Theme.spacingSmall
                            
                            Text {
                                width: parent.width - copyIdBtn.width - parent.spacing
                                text: mainController.deviceId || qsTr("Loading...")
                                font.pixelSize: 26
                                font.weight: Font.Bold
                                font.family: "Consolas"
                                color: mainController.deviceId ? Theme.primary : Theme.textDisabled
                                elide: Text.ElideMiddle
                                verticalAlignment: Text.AlignVCenter
                                anchors.verticalCenter: parent.verticalCenter
                            }
                            
                            QDIconButton {
                                id: copyIdBtn
                                iconSource: FluentIconGlyph.copyGlyph
                                enabled: mainController.deviceId && mainController.deviceId.length > 0
                                anchors.verticalCenter: parent.verticalCenter
                                onClicked: {
                                    mainController.copyToClipboard(mainController.deviceId)
                                    root.showToast(qsTr("Device ID copied"), QDToast.Type.Success)
                                }
                                
                                QDToolTip {
                                    visible: parent.hovered
                                    text: qsTr("Copy Device ID")
                                }
                            }
                        }
                        
                        Rectangle {
                            width: parent.width
                            height: 1
                            color: Theme.border
                        }
                        
                        // Temporary Password Header with Auto-refresh Info
                        Row {
                            width: parent.width
                            spacing: Theme.spacingXXLarge
                            
                            Text {
                                text: qsTr("Access Code")
                                font.pixelSize: Theme.fontSizeSmall
                                color: Theme.textSecondary
                                anchors.verticalCenter: parent.verticalCenter
                            }
                            
                            Text {
                                text: qsTr("Auto-refresh: ") + (mainController.nextAccessCodeRefreshTime || qsTr("Never"))
                                font.pixelSize: Theme.fontSizeSmall - 1
                                color: Theme.textSecondary
                                anchors.verticalCenter: parent.verticalCenter
                                visible: mainController.accessCode
                            }
                        }
                        
                        Row {
                            width: parent.width
                            height: refreshBtn.height
                            spacing: Theme.spacingSmall
                            
                            Text {
                                width: parent.width - refreshBtn.width - copyPwdBtn.width - parent.spacing * 2
                                text: mainController.accessCode || qsTr("Loading...")
                                font.pixelSize: 24
                                font.weight: Font.Bold
                                font.family: "Consolas"
                                color: mainController.accessCode ? Theme.success : Theme.textDisabled
                                verticalAlignment: Text.AlignVCenter
                                anchors.verticalCenter: parent.verticalCenter
                            }
                            
                            QDIconButton {
                                id: refreshBtn
                                iconSource: FluentIconGlyph.refreshGlyph
                                enabled: mainController.signalingState === "connected"
                                anchors.verticalCenter: parent.verticalCenter
                                onClicked: {
                                    console.log("Refresh access code clicked")
                                    mainController.refreshAccessCode()
                                }
                                
                                QDToolTip {
                                    visible: parent.hovered
                                    text: mainController.signalingState === "connected" ? 
                                          qsTr("Refresh Access Code") : qsTr("Connect to server first")
                                }
                            }
                            
                            QDIconButton {
                                id: copyPwdBtn
                                iconSource: FluentIconGlyph.copyGlyph
                                enabled: mainController.accessCode && mainController.accessCode.length > 0
                                anchors.verticalCenter: parent.verticalCenter
                                onClicked: {
                                    mainController.copyToClipboard(mainController.accessCode)
                                    root.showToast(qsTr("Access Code copied"), QDToast.Type.Success)
                                }
                                
                                QDToolTip {
                                    visible: parent.hovered
                                    text: qsTr("Copy Access Code")
                                }
                            }
                        }
                        
                        QDButton {
                            width: parent.width
                            text: qsTr("Copy Device Info")
                            buttonType: QDButton.Type.Secondary
                            iconText: FluentIconGlyph.shareGlyph
                            enabled: mainController.deviceId && mainController.deviceId.length > 0
                                     && mainController.accessCode && mainController.accessCode.length > 0
                            onClicked: {
                                var serverUrl = mainController.serverManager.serverUrl
                                var deviceId = mainController.deviceId
                                var accessCode = mainController.accessCode
                                var shareText = qsTr("Device ID") + ": " + deviceId + "\n"
                                              + qsTr("Access Code") + ": " + accessCode
                                var webclientUrl = mainController.presetManager.webclientUrl
                                if (webclientUrl) {
                                    var accessLink = webclientUrl + "?server="
                                        + encodeURIComponent(serverUrl)
                                        + "&device=" + encodeURIComponent(deviceId)
                                        + "&code=" + encodeURIComponent(accessCode)
                                    shareText += "\n" + qsTr("Access Link") + ": " + accessLink
                                }
                                mainController.copyToClipboard(shareText)
                                root.showToast(qsTr("Device info copied to clipboard"), QDToast.Type.Success)
                            }
                        }
                    }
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
                    Text {
                        Layout.fillWidth: true
                        text: root.recent ? root.diagnostics.summary(root.recent) : qsTr("Connect to Remote")
                        elide: Text.ElideRight
                        font.pixelSize: Theme.fontSizeLarge
                        font.weight: Font.DemiBold
                        color: Theme.text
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

                QDCard {
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    
                    Column {
                        id: connectCardColumn
                        anchors.fill: parent
                        anchors.margins: Theme.spacingLarge
                        spacing: Theme.spacingMedium
                        
                        // Device ID input with history
                        Column {
                            width: parent.width
                            spacing: 4
                            
                            Text {
                                text: qsTr("Remote Device ID")
                                font.pixelSize: Theme.fontSizeSmall
                                color: Theme.textSecondary
                            }
                            
                            RemoteDeviceSelector {
                                id: remoteDeviceSelector
                                width: parent.width
                                placeholderText: qsTr("Enter 9-digit device ID")
                                mainController: root.mainController
                                
                                deviceList: mainController && mainController.remoteDeviceManager ? 
                                           mainController.remoteDeviceManager.deviceList : []
                                
                                // When user selects a device from history
                                onDeviceSelected: function(deviceId) {
                                    console.log("Device selected from history:", deviceId)
                                    // Auto-fill password
                                    var savedPassword = mainController.remoteDeviceManager.getDevicePassword(deviceId)
                                    if (savedPassword) {
                                        remotePasswordInput.text = savedPassword
                                    }
                                }
                                
                                // When user deletes a device from history
                                onDeviceDeleted: function(deviceId) {
                                    console.log("Deleting device from history:", deviceId)
                                    mainController.remoteDeviceManager.removeDevice(deviceId)
                                    root.showToast(qsTr("Device removed from history"), 1) // Info type
                                    
                                    // Clear input if the deleted device was currently entered
                                    if (remoteDeviceSelector.deviceId === deviceId) {
                                        remoteDeviceSelector.deviceId = ""
                                        remotePasswordInput.text = ""
                                    }
                                }
                            }
                            
                            Text {
                                visible: remoteDeviceSelector.deviceId.length > 0 && remoteDeviceSelector.deviceId.length !== 9
                                text: qsTr("Device ID must be 9 digits")
                                font.pixelSize: Theme.fontSizeSmall - 1
                                color: Theme.error
                            }
                        }
                        
                        // Password input
                        Column {
                            width: parent.width
                            spacing: 4
                            
                            Text {
                                text: qsTr("Access Password")
                                font.pixelSize: Theme.fontSizeSmall
                                color: Theme.textSecondary
                            }
                            
                            QDTextField {
                                id: remotePasswordInput
                                width: parent.width
                                placeholderText: qsTr("Access password or invitation code")
                                echoMode: showPasswordBtn.checked ? TextInput.Normal : TextInput.Password
                                
                                Row {
                                    anchors.right: parent.right
                                    anchors.rightMargin: Theme.spacingSmall
                                    anchors.verticalCenter: parent.verticalCenter
                                    spacing: 4
                                    
                                    QDIconButton {
                                        id: showPasswordBtn
                                        iconSource: checked ? FluentIconGlyph.redEyeGlyph : FluentIconGlyph.viewGlyph
                                        buttonSize: QDIconButton.Size.Small
                                        buttonStyle: QDIconButton.Style.Transparent
                                        checkable: true
                                        
                                        QDToolTip {
                                            visible: parent.hovered
                                            text: showPasswordBtn.checked ? qsTr("Hide password") : qsTr("Show password")
                                        }
                                    }
                                }
                            }
                        }
                        
                        RowLayout {
                            width: parent.width
                            QDComboBox {
                                id: purposeSelector
                                objectName: "quickdeskConnectPurpose"
                                Layout.preferredWidth: 148
                                Layout.minimumWidth: 96
                                model: [qsTr("Remote control"), qsTr("View only"), qsTr("Files only")]
                            }
                            QDButton {
                                id: connectBtn
                                Layout.fillWidth: true
                                readonly property bool connectingState: !!root.connectingDevice
                                text: connectingState ? qsTr("Cancel") : qsTr("Connect")
                                buttonType: connectingState ? QDButton.Type.Secondary : QDButton.Type.Primary
                                enabled: connectingState || (remoteDeviceSelector.deviceId.length === 9 &&
                                     remotePasswordInput.text.length > 0)
                                onClicked: {
                                    if (connectingState) root.diagnostics.cancel(root.connectingDevice)
                                    else root.connectWithCredentials(remoteDeviceSelector.deviceId, remotePasswordInput.text,
                                        ["control", "view", "file"][purposeSelector.currentIndex])
                                }
                            }
                        }
                    }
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
                root.showToast(qsTr("Refresh failed: ") + errorMessage, QDToast.Type.Error)
            }
        }
    }
}
