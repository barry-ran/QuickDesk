import QtQuick
import QtQuick.Window
import QtQuick.Controls
import QtQuick.Layouts
import QtCore
import QuickDesk 1.0

import "../"
import "../component"
import "../util/DeviceSort.js" as DeviceSort
import "../util/WallLayout.js" as WallLayout
import "../pages"
import "../quickdeskcomponent"

ApplicationWindow {
    id: root
    width: 900
    height: 600
    minimumWidth: 900
    maximumWidth: 900
    minimumHeight: 600
    maximumHeight: 600
    visible: true
    title: qsTr("QuickDesk")
    color: Theme.background
    
    onClosing: function(close) {
        close.accepted = false
        root.hide()
        SystemTrayManager.minimizeToTray()
    }

    // A device list can stay on a second monitor while another app has focus.
    Binding {
        target: root.mainController ? root.mainController.cloudDeviceManager : null
        property: "deviceViewsVisible"
        value: (root.visible && root.visibility !== Window.Minimized)
               || !!(root.screenWall && root.screenWall.visible && root.screenWall.visibility !== Window.Minimized)
    }

    readonly property bool deviceViewActive: active || !!(screenWall && screenWall.active)
    onDeviceViewActiveChanged: {
        if (deviceViewActive && workspaceInitialized) {
            deviceListPage.refreshDevicesIfStale()
        }
    }

    // Example {}
    
    // One control view per device, either in the tabbed workspace or detached.
    property var remoteWindow: null
    property var detachedWindows: ({})
    property var tabOrder: []
    property var screenWall: null
    // Only these sessions may be torn down by the wall. An API session
    // or a separately controlled device is never owned by a thumbnail.
    property var wallOnlySessions: ({})
    property var wallAttempts: ({})
    property var wallFailures: ({})
    property var wallDisplaySources: ({})
    property int wallDisplayRevision: 0
    property var wallExcludedSessions: []
    property bool workspaceInitialized: false
    readonly property string workspaceScope: {
        var server = mainController ? mainController.serverManager : null
        var account = mainController ? mainController.authManager : null
        return JSON.stringify([server ? server.serverUrl : "", account && account.isLoggedIn ? account.userId : 0])
    }

    readonly property var wallUnavailableSessions: {
        var manager = mainController ? mainController.clientManager : null
        var server = mainController ? mainController.serverManager : null
        return wallExcludedSessions.concat(manager && server
            ? manager.connectedDeviceIds.filter(function(id) {
                return manager.connectionServerUrl(id) !== server.serverUrl
            }) : [])
    }

    onWorkspaceScopeChanged: {
        if (!workspaceInitialized || !mainController || !mainController.clientManager) return
        remoteControlPage.clearWorkspace()
        grantedDevices.close()
        // Old sessions can remain open, but IDs alone cannot identify them in the new workspace.
        wallExcludedSessions = mainController.clientManager.connectedDeviceIds.slice()
        if (screenWall) screenWall.close()
        fileSessions.cancelAll()
        wallFailures = ({})
        wallInputGroup.stop()
        wallFileBatch.rows = []
    }

    Settings {
        id: workspaceSettings
        category: "RemoteWorkspace"
        property string scopedDetachedGeometry: "{}"
        property string scopedDetachedPreference: "{}"
        property string wallLayouts: "{}"
        property string mediaByDevice: "{}"
    }

    DeviceMediaSettings {
        id: mediaPrefs
        scope: root.workspaceScope
        manager: mainController ? mainController.clientManager : null
        serialized: workspaceSettings.mediaByDevice
        onSave: json => workspaceSettings.mediaByDevice = json
    }

    Component {
        id: controlWindowComponent
        RemoteWindow {}
    }

    WallInputGroup {
        id: wallInputGroup
        manager: mainController ? mainController.clientManager : null
        openSource: root.openWallGroupSource
        ownsPreview: id => !!root.wallOnlySessions[id]
    }

    WallFileBatch {
        id: wallFileBatch
        ownsPreview: id => !!root.wallOnlySessions[id]
        clientManager: mainController ? mainController.clientManager : null
    }

    Component {
        id: wallWindowComponent
        ScreenWall {}
    }
    
    LanApprovalWindow {
        node: root.mainController?.hostManager?.lanAccess || null
        inbound: true
    }
    LanApprovalWindow {
        node: root.mainController?.hostManager?.lanAccess || null
        inbound: false
    }
    IncomingAccessWindow {
        access: root.mainController?.access || null
    }

    // Temporary storage for device credentials during connection
    property var pendingDeviceCredentials: ({})
    property alias connectionProgress: diagnostics
    ConnectionDiagnostics {
        id: diagnostics
        objectName: "quickdeskConnectionDiagnostics"
        manager: mainController ? mainController.clientManager : null
        onRelease: id => remoteControlPage.resetConnectingState(id)
        onAbort: id => {
            delete root.pendingDeviceCredentials[id]
            root.closeRemoteWindowTab(id, false)
            if (!root.wallOnlySessions[id] && !root.wallAttempts[id])
                root.mainController.disconnectFromRemoteHost(id)
        }
    }

    GrantedDevicesDialog {
        id: grantedDevices
        access: root.mainController?.access || null
        nameFor: root.displayDeviceName
        onConnectRequested: (id, role) => {
            navigationView.currentIndex = 0
            remoteControlPage.connectTrusted(id, role)
        }
    }

    StandaloneFiles {
        onReady: id => diagnostics.finish(id, "ok")
        id: fileSessions
        manager: root.mainController ? root.mainController.clientManager : null
        nameFor: root.displayDeviceName
        disconnect: id => root.mainController.disconnectFromRemoteHost(id)
        onUnavailable: id => {
            diagnostics.finish(id, "permission")
            toast.show(qsTr("File access unavailable on %1. Check the host version and permissions.").arg(id), QDToast.Type.Warning)
        }
    }
    
    // Connections aborted due to window creation failure (suppress state change toasts)
    property var abortedConnections: ({})
    
    property string initErrorMessage: ""
    
    // Main controller - reuse existing controller
    property MainController mainController: MainController {
        id: mainControllerObj
        
        onInitializationFailed: function(error) {
            console.error("Initialization failed:", error)
            root.initErrorMessage = qsTr("Initialization failed: ") + error
        }
        
        onDeviceIdChanged: {
            console.log("Device ID changed:", mainControllerObj.deviceId)
        }
        
        onPresetLoadFailed: function(error) {
            presetFailedMessageBox.message = error
            presetFailedMessageBox.show()
        }
        
        onForceUpgradeRequired: function(minVersion) {
            forceUpgradeMessageBox.message = qsTr("Current version is too old. Minimum required version: %1. Please upgrade to continue using.").arg(minVersion)
            forceUpgradeMessageBox.show()
        }
    }
    
    // Listen to API requests to show remote window (e.g. from WebSocket API with showWindow=true)
    Connections {
        target: mainController

        function onTrustConfirmationRequested(confirmationId, deviceId, toolName,
                                               argumentsJson, riskLevel, reasons, timeoutSecs) {
            var window = root.controlWindowFor(deviceId) || root.remoteWindow
            if (!window) {
                var windows = Object.values(root.detachedWindows)
                window = windows.find(function(candidate) { return candidate.active }) || windows[0]
            }
            if (window)
                window.presentTrustConfirmation(confirmationId, deviceId, toolName,
                                                argumentsJson, riskLevel, reasons, timeoutSecs)
        }

        function onRequestShowRemoteWindow(deviceId) {
            console.log("API requested showRemoteWindow:", deviceId)
            root.showRemoteWindow(deviceId)
        }
    }

    // §2.25 — surface native-messaging protocol mismatch to the user so
    // they know to upgrade. Fires once per helloResponse when the host's
    // protocol_version disagrees with Qt's (currently 3).
    Connections {
        target: mainController ? mainController.hostManager : null
        enabled: mainController != null && mainController.hostManager != null

        function onNativeMessagingProtocolMismatch(hostVersion, qtVersion) {
            console.warn("Native-messaging protocol mismatch: host=" + hostVersion
                         + " qt=" + qtVersion)
            toast.show(qsTr("Host version mismatch — please upgrade QuickDesk."),
                       QDToast.Type.Warning)
        }
    }

    Connections {
        target: mainController ? mainController.clientManager : null
        ignoreUnknownSignals: true
        function onConnectionPreparing(deviceId) {
            if (root.wallAttempts[deviceId]) mainController.clientManager.markWallPreview(deviceId)
            else if (root.pendingDeviceCredentials[deviceId]?.purpose && mainController.clientManager.markSessionRole)
                mainController.clientManager.markSessionRole(deviceId, root.pendingDeviceCredentials[deviceId].purpose)
        }
    }

    Connections {
        target: mainController ? mainController.cloudDeviceManager : null
        ignoreUnknownSignals: true
        function onInvitationVerified(deviceId, role) {
            var pending = root.pendingDeviceCredentials[deviceId]
            if (!pending || !pending.invitation) return
            // A control invitation can be narrowed at the receiver's request.
            if (role !== "control") pending.purpose = role
            pending.verified = true
        }
    }

    // Listen to connection state changes to save device credentials
    Connections {
        target: mainController ? mainController.clientManager : null
        
        function onFileTransferTasksChanged() { root.releaseUnusedWallSessions() }

        function onConnectionAdded(deviceId) {
            if (!root.wallAttempts[deviceId]) return
            root.setWallEntry("wallAttempts", deviceId, "connecting")
            mainController.clientManager.setAudioEnabled(deviceId, false)
        }

        function onDisplayListChanged(deviceId, displays, activeDisplayIndex) {
            // Keep the original display geometry separate from thumbnail dimensions.
            root.setWallEntry("wallDisplaySources", deviceId,
                displays.length > 0 && activeDisplayIndex >= 0 && activeDisplayIndex < displays.length
                    ? {index: activeDisplayIndex, count: displays.length, displays: displays, revision: ++root.wallDisplayRevision} : null)
        }

        function onConnectionRemoved(deviceId) {
            root.setWallEntry("wallDisplaySources", deviceId, "")
            root.wallExcludedSessions = root.wallExcludedSessions.filter(function(id) { return id !== deviceId })
            if (root.wallOnlySessions[deviceId]) {
                var remaining = Object.assign({}, root.wallOnlySessions)
                delete remaining[deviceId]
                root.wallOnlySessions = remaining
            }
        }

        function onConnectionStateChanged(deviceId, state, hostInfo) {
            console.log("MainWindow: Connection state changed:", deviceId, "->", state)
            
            if (state === "connected") root.setWallEntry("wallFailures", deviceId, "")
            if (root.wallAttempts[deviceId]) {
                if (state === "connected") {
                    root.setWallEntry("wallAttempts", deviceId, "")
                    if (root.controlWindowFor(deviceId)) {
                        // An API control can take ownership during the handshake.
                        if (mainController.clientManager.clearWallPreview)
                            mainController.clientManager.clearWallPreview(deviceId, 30)
                        mainController.clientManager.setAudioEnabled(deviceId, true)
                    } else {
                        root.retainWallSession(deviceId, {audioEnabled: true, previewOnly: true})
                    }
                } else if (state === "failed" || state === "disconnected") {
                    root.setWallEntry("wallAttempts", deviceId, "")
                    root.setWallEntry("wallFailures", deviceId, "failed")
                }
            }
            if (state === "failed" && root.wallOnlySessions[deviceId]
                    && root.screenWall && root.screenWall.containsDevice(deviceId)
                    && !root.wallUnavailableSessions.includes(deviceId))
                root.setWallEntry("wallFailures", deviceId, "failed")

            // Handle aborted connections (window creation failed)
            if (root.abortedConnections[deviceId]) {
                if (state === "connected") {
                    // Initial disconnect was too early (race condition) — retry now
                    console.log("Retrying disconnect for aborted connection:", deviceId)
                    mainController.clientManager.disconnectFromHost(deviceId)
                } else if (state === "disconnected" || state === "failed") {
                    var cleaned = Object.assign({}, root.abortedConnections)
                    delete cleaned[deviceId]
                    root.abortedConnections = cleaned
                }
                return
            }

            if (state === "connected" && root.pendingDeviceCredentials[deviceId]) {
                var credentials = root.pendingDeviceCredentials[deviceId]
                if (credentials.purpose === "file") {
                    delete root.pendingDeviceCredentials[deviceId]
                    fileSessions.start(deviceId)
                    remoteControlPage.resetConnectingState(deviceId)
                    return
                }
                if (credentials.invitation) {
                    delete root.pendingDeviceCredentials[deviceId]
                    if (!credentials.verified || !root.openRemoteWorkspace(deviceId, false, true))
                        mainController.disconnectFromRemoteHost(deviceId)
                    remoteControlPage.resetConnectingState(deviceId)
                    return
                }
                if (credentials.method === "request" && !root.openRemoteWorkspace(deviceId, false, true)) {
                    delete root.pendingDeviceCredentials[deviceId]
                    mainController.disconnectFromRemoteHost(deviceId)
                    return
                }
                if (credentials.purpose === "control" && credentials.method !== "lan"
                        && !root.wallUnavailableSessions.includes(deviceId))
                    mediaPrefs.start(deviceId, credentials.scope)
                if (credentials.password)
                    mainController.remoteDeviceManager.saveDevice(credentials.deviceId, credentials.password)

                // Clean up pending credentials
                delete root.pendingDeviceCredentials[deviceId]
            }
            
            // Clean up pending credentials on failure
            if ((state === "failed" || state === "disconnected") && root.pendingDeviceCredentials[deviceId]) {
                delete root.pendingDeviceCredentials[deviceId]
                remoteControlPage.resetConnectingState(deviceId)
            }
        }

        function onErrorOccurred(deviceId, code, message) {
            if (root.wallAttempts[deviceId] || root.wallFailures[deviceId]) {
                root.setWallEntry("wallAttempts", deviceId, "")
                root.setWallEntry("wallFailures", deviceId,
                    ["INVALID_CODE", "TRUST_INVALID", "ACCESS_UNSUPPORTED", "ACCESS_CODE_DISABLED"].includes(code) ? "credentials" : "failed")
            }
            if (deviceId && root.abortedConnections[deviceId]) {
                var cleaned = Object.assign({}, root.abortedConnections)
                delete cleaned[deviceId]
                root.abortedConnections = cleaned
            }

            if (deviceId && root.pendingDeviceCredentials[deviceId]) {
                delete root.pendingDeviceCredentials[deviceId]
                root.closeRemoteWindowTab(deviceId, false)
                remoteControlPage.resetConnectingState(deviceId)
            }
        }
    }
    
    Connections {
        target: SystemTrayManager
        function onShowWindowRequested() {
            root.show()
            root.raise()
            root.requestActivate()
        }
    }
    
    Component.onCompleted: {
        console.log("MainWindow.qml loaded, initializing...")
        workspaceInitialized = true
        mainController.initialize()
    }
    
    Component.onDestruction: {
        console.log("MainWindow.qml unloading, shutting down...")
        if (mainController) mainController.shutdown()
        console.log("MainWindow.qml unload finish")
    }
    
    function wallLayouts() {
        try { return JSON.parse(workspaceSettings.wallLayouts) || {} }
        catch (error) { return {} }
    }

    function setWallEntry(propertyName, deviceId, value) {
        var entries = Object.assign({}, root[propertyName])
        if (value) entries[deviceId] = value
        else delete entries[deviceId]
        root[propertyName] = entries
    }

    // A manually supplied code is for this attempt only; it is never saved by the wall.
    function startWallConnection(deviceId, suppliedCode) {
        if (!screenWall || !screenWall.containsDevice(deviceId) || wallAttempts[deviceId]
                || wallUnavailableSessions.includes(deviceId) || controlWindowFor(deviceId)) return
        var rtc = mainController.clientManager.getConnectionRtcState(deviceId)
        if (rtc === RtcStatus.Connected || rtc === RtcStatus.Connecting) return
        var cloud = mainController.cloudDeviceManager
        var history = mainController.remoteDeviceManager
        var account = mainController.authManager
        var v2 = !!mainController.access && !!mainController.connectWithAccess
        var device = account?.isLoggedIn ? (cloud?.myDevices || []).find(row => row.device_id === deviceId) : null
        if (!suppliedCode && device && DeviceSort.presenceUnknown(device, mainController)) {
            deviceListPage.refreshDevicesIfStale()
            return
        }
        var owned = v2 && device?.logged_in === true
        var method = suppliedCode ? (v2 && encodeURIComponent(suppliedCode).replace(/%[0-9A-F]{2}/g, "_").length >= 10 && !suppliedCode.startsWith("QDI1-") ? "password" : "code")
            : owned ? "owner" : mainController.access?.trustedTargets?.includes(deviceId) ? "trusted" : "code"
        var code = suppliedCode || (!v2 && account?.isLoggedIn && cloud ? cloud.getDeviceAccessCode(deviceId) : "")
        if (!code && method === "code" && history) code = history.getDevicePassword(deviceId)
        if (!code && method === "code" && !v2) {
            setWallEntry("wallFailures", deviceId, "credentials")
            return
        }
        if (!code && method === "code") method = "trusted"
        setWallEntry("wallFailures", deviceId, "")
        setWallEntry("wallAttempts", deviceId, "verifying")
        var result = method === "code" ? mainController.connectToRemoteHost(deviceId, code)
            : mainController.connectWithAccess(deviceId, method, method === "trusted" ? "preview" : "control", code, 0)
        if (!result) {
            setWallEntry("wallAttempts", deviceId, "")
            setWallEntry("wallFailures", deviceId, "failed")
        }
    }

    function cancelWallConnection(deviceId) {
        if (!wallAttempts[deviceId]) return
        // Clear the attempt before the synchronous disconnect signal arrives.
        setWallEntry("wallAttempts", deviceId, "")
        setWallEntry("wallFailures", deviceId, "")
        if (!controlWindowFor(deviceId)) mainController.disconnectFromRemoteHost(deviceId)
    }

    function releaseUnusedWallAttempts() {
        for (var id of Object.keys(wallAttempts)) {
            if (screenWall && screenWall.containsDevice(id)) continue
            cancelWallConnection(id)
        }
        for (var failedId of Object.keys(wallFailures)) {
            if (!screenWall || !screenWall.containsDevice(failedId))
                setWallEntry("wallFailures", failedId, "")
        }
    }

    function normalizedWallSlots(stored) {
        var slots = []
        var seen = new Set()
        if (Array.isArray(stored)) {
            for (var id of stored) {
                var valid = typeof id === "string" && !!id && !seen.has(id)
                slots.push(valid ? id : "")
                if (valid) seen.add(id)
            }
        }
        while (slots.length > 4 && !slots[slots.length - 1]) slots.pop()
        while (slots.length < 4) slots.push("")
        return slots
    }

    function wallWorkspace(scope) {
        var stored = wallLayouts()[scope]
        if (!stored || Array.isArray(stored) || !Array.isArray(stored.groups))
            return {active: 0, groups: [{name: "", slots: normalizedWallSlots(stored)}]}
        var first = stored.groups[0] || {}
        var groups = [{name: "", slots: normalizedWallSlots(first.slots),
                      layout: WallLayout.settings(first.layout, stored.gridSize)}]
        var names = new Set()
        for (var row of stored.groups.slice(1, 24)) {
            if (!row || typeof row.name !== "string") continue
            var name = row.name.trim().slice(0, 32)
            var key = name.toLowerCase()
            if (!name || names.has(key)) continue
            names.add(key)
            groups.push({name: name, slots: normalizedWallSlots(row.slots), layout: WallLayout.settings(row.layout, stored.gridSize)})
        }
        var active = Number.isInteger(stored.active) && stored.active >= 0 && stored.active < groups.length
            ? stored.active : 0
        return {active: active, groups: groups, settings: stored}
    }

    function keepWallPreview(deviceId) {
        return mainController.clientManager.sessionRolesAvailable !== false && screenWall && screenWall.visible && screenWall.containsDevice(deviceId)
            && !wallUnavailableSessions.includes(deviceId)
            && mainController.clientManager.getConnectionRtcState(deviceId) === RtcStatus.Connected
    }

    function retainWallSession(deviceId, state) {
        wallOnlySessions = Object.assign({}, wallOnlySessions, {[deviceId]: state})
        mainController.clientManager.setAudioEnabled(deviceId, false)
    }

    function hasOngoingWallTransfer(deviceId) {
        return mainController.clientManager.fileTransferTasks.some(function(task) {
            return task.deviceId === deviceId &&
                ["queued", "uploading", "downloading", "cancelling", "uncertain"].indexOf(task.status) >= 0
        })
    }

    function wallGroupCanStop(deviceId) {
        return !!deviceId && !wallUnavailableSessions.includes(deviceId)
            && !controlWindowFor(deviceId) && !hasOngoingWallTransfer(deviceId)
            && !!(wallAttempts[deviceId] || wallOnlySessions[deviceId])
    }

    function stopWallGroup(devices) {
        for (var id of devices) {
            if (!screenWall || !screenWall.containsDevice(id) || !wallGroupCanStop(id)) continue
            if (wallAttempts[id]) {
                cancelWallConnection(id)
            } else {
                setWallEntry("wallOnlySessions", id, "")
                setWallEntry("wallFailures", id, "")
                mainController.clientManager.disconnectFromHost(id)
            }
        }
    }

    function releaseUnusedWallSessions() {
        var sessions = Object.keys(wallOnlySessions)
        for (var i = 0; i < sessions.length; i++) {
            var id = sessions[i]
            var inWall = screenWall && screenWall.visible && screenWall.containsDevice(id)
                && !wallUnavailableSessions.includes(id)
            if (inWall) continue
            if (hasOngoingWallTransfer(id)) {
                // Retaining a file transfer should not retain a hidden video.
                if (!controlWindowFor(id) && mainController.clientManager.setWallPreview)
                    mainController.clientManager.setWallPreview(id, false, 1, 0, 0, 0)
                continue
            }
            var remaining = Object.assign({}, wallOnlySessions)
            delete remaining[id]
            wallOnlySessions = remaining
            if (!controlWindowFor(id))
                mainController.clientManager.disconnectFromHost(id)
        }
    }

    function wallDeviceCatalog() {
        if (!mainController) return []
        var cloud = mainController.cloudDeviceManager
        var history = mainController.remoteDeviceManager || null
        var rows = cloud && mainController.authManager && mainController.authManager.isLoggedIn
            ? cloud.myDevices.map(function(row) {
                var unknown = DeviceSort.presenceUnknown(row, root.mainController)
                return {id: row.device_id, name: root.displayDeviceName(row.device_id),
                        unknown: unknown,
                        online: !unknown && row.online === true && row.logged_in !== false,
                        offline: !unknown && (row.online === false || row.logged_in === false)}
            })
            : []
        const listed = new Set(rows.map(row => row.id))
        const filesOnly = new Set()
        for (const grant of mainController.access?.grantedDevices || []) {
            if (grant.role === "file") {
                filesOnly.add(grant.device_id)
            } else if (!listed.has(grant.device_id)) {
                rows.push({id: grant.device_id, name: root.displayDeviceName(grant.device_id)})
                listed.add(grant.device_id)
            }
        }
        for (const entry of history?.deviceList || []) {
            if (!listed.has(entry.deviceId) && !filesOnly.has(entry.deviceId)) {
                rows.push({id: entry.deviceId, name: entry.deviceName})
            }
        }
        return rows
    }

    function openScreenWall() {
        deviceListPage.refreshDevicesIfStale()
        if (!screenWall) {
            var scope = workspaceScope
            var workspace = wallWorkspace(scope)
            var saved = workspace.settings || {}
            var window = wallWindowComponent.createObject(null, {
                clientManager: mainController.clientManager,
                fileBatch: wallFileBatch,
                alertSound: () => mainController.playWallAlert(),
                inputGroup: wallInputGroup,
                localDeviceId: mainController.deviceId,
                prepareGroupControl: root.prepareWallGroupControl,
                nameFor: root.displayDeviceName,
                deviceCatalog: Qt.binding(root.wallDeviceCatalog),
                openControl: root.showOrSwitchToDevice,
                slots: workspace.groups[workspace.active].slots,
                wallGroups: workspace.groups,
                activeGroup: workspace.active,
                previewSessions: Qt.binding(function() { return root.wallOnlySessions }),
                rotationSeconds: [5,10,15,30,60].includes(saved.rotationSeconds) ? saved.rotationSeconds : 10,
                qualityPreset: ["auto","text","fluid","economy","fleet","custom"].includes(saved.qualityPreset)
                    ? saved.qualityPreset : saved.previewFps ? "custom" : "auto",
                previewFps: [0,2,5,10,15,30].includes(saved.previewFps) ? saved.previewFps : 0,
                bandwidthMbps: [0,2,5,10,20,50].includes(saved.bandwidthMbps) ? saved.bandwidthMbps : 20,
                pauseOnError: saved.pauseOnError !== false,
                immersiveNames: saved.immersiveNames !== false,
                excludedSessions: Qt.binding(function() { return root.wallUnavailableSessions }),
                attempts: Qt.binding(function() { return root.wallAttempts }),
                failures: Qt.binding(function() { return root.wallFailures }),
                displaySources: Qt.binding(function() { return root.wallDisplaySources }),
                connectDevice: root.startWallConnection,
                cancelConnection: root.cancelWallConnection,
                stopGroup: root.stopWallGroup
            })
            if (!window) {
                toast.show(qsTr("Could Not Open Screen Wall"), QDToast.Type.Error)
                return null
            }
            screenWall = window
            window.stoppableDevices = Qt.binding(function() {
                return window.slots.filter(function(id) { return root.wallGroupCanStop(id) })
            })
            function saveWallLayout() {
                var layouts = root.wallLayouts()
                layouts[scope] = window.exportWallWorkspace()
                workspaceSettings.wallLayouts = JSON.stringify(layouts)
            }
            window.gridEdited.connect(saveWallLayout)
            window.slotsEdited.connect(function(slots) {
                saveWallLayout()
                root.releaseUnusedWallAttempts()
                root.releaseUnusedWallSessions()
            })
            window.finished.connect(function() {
                if (screenWall === window) screenWall = null
                root.releaseUnusedWallAttempts()
                root.releaseUnusedWallSessions()
                window.destroy()
            })
        }
        if (screenWall.visibility === Window.Minimized) screenWall.showNormal()
        else screenWall.show()
        screenWall.raise()
        screenWall.requestActivate()
        return screenWall
    }

    function openWallGroupSource(sourceId) {
        if (!screenWall || !screenWall.containsDevice(sourceId)
                || wallUnavailableSessions.includes(sourceId)
                || !root.showOrSwitchToDevice(sourceId)) return null
        return root.controlWindowFor(sourceId)
    }

    function prepareWallGroupControl(sourceId, selection) {
        wallInputGroup.stop()
        if (!selection.some(row => row.id === sourceId) || !selection.every(wallInputGroup.matches)) return
        var window = root.openWallGroupSource(sourceId)
        if (window) wallInputGroup.prepare(window, sourceId, selection)
    }

    function addDeviceToWall(deviceId) {
        var wall = openScreenWall()
        if (wall && wallUnavailableSessions.includes(deviceId)) {
            toast.show(qsTr("This session belongs to a different workspace."), QDToast.Type.Info)
            return
        }
        if (wall) wall.addDevice(deviceId, -1)
    }

    function controlWindowFor(deviceId) {
        if (detachedWindows[deviceId]) return detachedWindows[deviceId]
        if (remoteWindow && remoteWindow.connectionModel.indexOf(deviceId) >= 0)
            return remoteWindow
        return null
    }

    function focusControlWindow(window, deviceId) {
        window.currentTabIndex = window.connectionModel.indexOf(deviceId)
        if (window.visibility === Window.Minimized) window.showNormal()
        else window.show()
        window.raise()
        window.requestActivate()
        window.focusDesktop()
    }

    function showOrSwitchToDevice(deviceId) {
        return openRemoteWorkspace(deviceId, false, true)
    }

    function showInvitationConflict(deviceId) {
        remoteControlPage.resetConnectingState(deviceId)
        toast.show(qsTr("Disconnect the existing session before using an invitation."), QDToast.Type.Warning)
    }

    function connectionExists(deviceId) {
        return mainController.clientManager.connectedDeviceIds.indexOf(deviceId) >= 0
    }

    function displayDeviceName(deviceId) {
        return mainController && mainController.cloudDeviceManager
            ? mainController.cloudDeviceManager.getDeviceDisplayName(deviceId) || deviceId : deviceId
    }

    function geometryMap() {
        try { return JSON.parse(workspaceSettings.scopedDetachedGeometry) || {} }
        catch (error) { return {} }
    }

    function detachedKey(deviceId) {
        return JSON.stringify([root.workspaceScope, deviceId])
    }

    function detachedPreferences() {
        try { return JSON.parse(workspaceSettings.scopedDetachedPreference) || {} }
        catch (error) { return {} }
    }

    function rememberDetachedPreference(deviceId, detached) {
        if (wallUnavailableSessions.includes(deviceId)) return
        var map = detachedPreferences()
        var key = detachedKey(deviceId)
        if (detached) map[key] = true
        else delete map[key]
        workspaceSettings.scopedDetachedPreference = JSON.stringify(map)
    }

    function saveDetachedGeometry(key, geometry) {
        if (!geometry) return
        var map = geometryMap()
        map[key] = geometry
        workspaceSettings.scopedDetachedGeometry = JSON.stringify(map)
    }

    function fitDetachedGeometry(window, geometry, screen) {
        if (!screen) return
        if (window.screen !== screen) window.screen = screen
        var available = ScreenGeometryProvider.availableGeometryForWindow(window)
        if (!available.valid) return
        var frame = ScreenGeometryProvider.frameMarginsForWindow(window)
        var left = frame.valid && frame.left > 0 ? frame.left : 12
        var top = frame.valid && frame.top > 0 ? frame.top : 40
        var right = frame.valid && frame.right > 0 ? frame.right : 12
        var bottom = frame.valid && frame.bottom > 0 ? frame.bottom : 12
        window.width = Math.min(available.width - left - right, geometry.width)
        window.height = Math.min(available.height - top - bottom, geometry.height)
        window.x = Math.max(available.x + left,
            Math.min(geometry.x, available.x + available.width - right - window.width))
        window.y = Math.max(available.y + top,
            Math.min(geometry.y, available.y + available.height - bottom - window.height))
        window.hasAutoResized = true
    }

    function detachedPlacement(geometry, screens, fallback) {
        var matches = geometry.screenName ? screens.filter(function(screen) {
            return screen.name === geometry.screenName
        }) : []
        if (matches.length === 1 && Number.isFinite(geometry.screenX) && Number.isFinite(geometry.screenY)) {
            var screen = matches[0]
            return {screen: screen, geometry: Object.assign({}, geometry, {
                x: screen.virtualX + geometry.x - geometry.screenX,
                y: screen.virtualY + geometry.y - geometry.screenY
            })}
        }
        var target = screens.find(function(screen) {
            return geometry.x >= screen.virtualX && geometry.y >= screen.virtualY
                && geometry.x < screen.virtualX + screen.width
                && geometry.y < screen.virtualY + screen.height
        }) || fallback
        return {screen: target, geometry: geometry}
    }

    function restoreDetachedGeometry(window, key) {
        var geometry = geometryMap()[key]
        if (!geometry) return
        var placement = detachedPlacement(geometry, Qt.application.screens, root.screen)
        fitDetachedGeometry(window, placement.geometry, placement.screen)
    }

    function rememberTab(deviceId) {
        tabOrder = tabOrder.filter(function(id) {
            return id !== deviceId && root.controlWindowFor(id)
        }).concat([deviceId])
    }

    function tabInsertionIndex(window, deviceId) {
        var rank = tabOrder.indexOf(deviceId)
        if (rank < 0) return window.connectionModel.count
        for (var i = 0; i < window.connectionModel.count; ++i) {
            if (tabOrder.indexOf(window.connectionModel.deviceIdAt(i)) > rank)
                return i
        }
        return window.connectionModel.count
    }

    function createControlWindow(detachedDeviceId) {
        var window = controlWindowComponent.createObject(null, {
            mainController: root.mainController,
            clientManager: mainController.clientManager,
            localDeviceId: mainController.deviceId,
            detachedDeviceId: detachedDeviceId,
            detachedDeviceName: detachedDeviceId ? displayDeviceName(detachedDeviceId) : "",
            keepPreview: root.keepWallPreview,
            retainPreview: root.retainWallSession,
            wallAvailable: true,
            inputGroup: wallInputGroup,
            mediaPreferences: mediaPrefs,
            diagnostics: diagnostics
        })
        if (!window) {
            toast.show(qsTr("Failed to create RemoteWindow"), QDToast.Type.Error)
            return null
        }
        var geometryKey = detachedKey(detachedDeviceId)
        var rememberGeometry = detachedDeviceId && !wallUnavailableSessions.includes(detachedDeviceId)
        if (rememberGeometry) {
            restoreDetachedGeometry(window, geometryKey)
            window.detachedGeometrySettled.connect(function(geometry) {
                root.saveDetachedGeometry(geometryKey, geometry)
            })
        }
        if (detachedDeviceId) window.screenChanged.connect(function() {
            if (!window.visible || window.visibility !== Window.Windowed) return
            Qt.callLater(function() {
                if (root.detachedWindows[detachedDeviceId] !== window
                        || window.visibility !== Window.Windowed) return
                root.fitDetachedGeometry(window, {
                    x: window.x, y: window.y, width: window.width, height: window.height
                }, window.screen || root.screen)
            })
        })
        window.finished.connect(function() {
            if (detachedDeviceId) {
                if (rememberGeometry) saveDetachedGeometry(geometryKey, window.lastWindowedGeometry)
                if (detachedWindows[detachedDeviceId] === window) {
                    var next = Object.assign({}, detachedWindows)
                    delete next[detachedDeviceId]
                    detachedWindows = next
                }
            } else if (remoteWindow === window) {
                remoteWindow = null
            }
            window.destroy()
        })
        window.detachRequested.connect(function(deviceId) { root.moveControlWindow(deviceId, true) })
        window.dockRequested.connect(function(deviceId) { root.moveControlWindow(deviceId, false) })
        window.addToWallRequested.connect(function(deviceId) { root.addDeviceToWall(deviceId) })
        return window
    }

    function moveControlWindow(deviceId, detach) {
        var source = controlWindowFor(deviceId)
        if (!source || (detach ? source !== remoteWindow : !source.detachedDeviceId)) return
        if (source.trustConfirmationOpen) return
        if (detach && mainController.clientManager.getConnectionRtcState(deviceId) !== RtcStatus.Connected)
            return
        var target = detach ? createControlWindow(deviceId) : (remoteWindow || createControlWindow(""))
        if (!target) return
        var index = source.connectionModel.indexOf(deviceId)
        var state = source.captureWindowState(deviceId)
        // Retire the old input owner before activating the new one. This never
        // touches the underlying ClientManager connection.
        source.removeConnection(index)
        if (detach) {
            detachedWindows = Object.assign({}, detachedWindows, {[deviceId]: target})
        } else {
            remoteWindow = target
        }
        target.insertConnection(deviceId, detach ? 0 : tabInsertionIndex(target, deviceId))
        target.restoreWindowState(deviceId, state)
        rememberDetachedPreference(deviceId, detach)
        focusControlWindow(target, deviceId)
    }

    function closeRemoteWindowTab(deviceId, needDisconnect) {
        var window = controlWindowFor(deviceId)
        if (window) window.closeConnection(window.connectionModel.indexOf(deviceId), needDisconnect)
    }

    function showRemoteWindow(deviceId, allowPendingConnection) {
        // API requests retain their original tab behavior.
        return openRemoteWorkspace(deviceId, allowPendingConnection, false)
    }

    function openRemoteWorkspace(deviceId, allowPendingConnection, userInitiated) {
        if (fileSessions.activate(deviceId)) return true
        if (pendingDeviceCredentials[deviceId]?.purpose === "file") return false
        var window = controlWindowFor(deviceId)
        if (!window) {
            if (!allowPendingConnection && !connectionExists(deviceId)) return false
            var restoreDetached = userInitiated && !wallUnavailableSessions.includes(deviceId)
                && detachedPreferences()[detachedKey(deviceId)] === true
            if (restoreDetached) {
                window = createControlWindow(deviceId)
                if (window)
                    detachedWindows = Object.assign({}, detachedWindows, {[deviceId]: window})
            }
            if (!window) {
                if (!remoteWindow) remoteWindow = createControlWindow("")
                if (!remoteWindow) return false
                window = remoteWindow
            }
            rememberTab(deviceId)
            window.addConnection(deviceId)
            var previous = wallOnlySessions[deviceId]
            if (previous) {
                var remaining = Object.assign({}, wallOnlySessions)
                delete remaining[deviceId]
                wallOnlySessions = remaining
                if (mainController.clientManager.clearWallPreview)
                    mainController.clientManager.clearWallPreview(deviceId, previous.targetFramerate || 30)
                else if (mainController.clientManager.setTargetFramerate)
                    mainController.clientManager.setTargetFramerate(deviceId, previous.targetFramerate || 30)
                if (previous.previewOnly !== true) window.restoreWindowState(deviceId, previous)
                mainController.clientManager.setAudioEnabled(deviceId, previous.audioEnabled)
            }
        }
        focusControlWindow(window, deviceId)
        return true
    }

    function disconnectFromRemoteHost(deviceId) {
        closeRemoteWindowTab(deviceId, false)
        if (mainController && mainController.clientManager)
            mainController.clientManager.disconnectFromHost(deviceId)
    }

    // Main layout with navigation and status bar
    ColumnLayout {
        anchors.fill: parent
        spacing: 0
        
        QDAnnouncementBar {
            id: announcementBar
            Layout.fillWidth: true
            text: mainController.presetManager ? mainController.presetManager.announcement : ""
            onLinkActivated: function(link) {
                Qt.openUrlExternally(link)
            }
        }
        
        // Navigation and content area
        QDNavigationView {
            id: navigationView
            Layout.fillWidth: true
            Layout.fillHeight: true
            
            isExpanded: true
            collapsedWidth: 48
            expandedWidth: 200
            
            menuItems: [
                { icon: FluentIconGlyph.remoteGlyph, text: qsTr("Remote Control") },
                { icon: FluentIconGlyph.contactInfoGlyph, text: qsTr("Device List") },
                { icon: FluentIconGlyph.settingsGlyph, text: qsTr("Settings") },
                { icon: FluentIconGlyph.infoGlyph, text: qsTr("About") }
            ]
            
            property var footerLinks: mainController.presetManager ? mainController.presetManager.links : []
            
            showFooter: footerLinks.length > 0
            
            header: Item {
                width: parent.width
                height: 72

                // User login area (replaces QuickDesk title)
                MouseArea {
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor

                    Rectangle {
                        anchors.fill: parent
                        anchors.margins: Theme.spacingXSmall
                        radius: Theme.radiusSmall
                        color: parent.containsMouse ? Theme.surfaceHover : "transparent"

                        Behavior on color {
                            ColorAnimation { duration: Theme.animationDurationFast }
                        }
                    }

                    onClicked: {
                        var loggedIn = root.mainController && root.mainController.authManager
                                       && root.mainController.authManager.isLoggedIn
                        if (loggedIn) {
                            userMenu.open()
                        } else {
                            loginDialog.open()
                        }
                    }

                    RowLayout {
                        anchors.fill: parent
                        anchors.leftMargin: Theme.spacingMedium
                        anchors.rightMargin: Theme.spacingMedium
                        spacing: Theme.spacingSmall

                        // User avatar / icon
                        Rectangle {
                            width: 36
                            height: 36
                            radius: 18
                            color: root.mainController && root.mainController.authManager
                                   && root.mainController.authManager.isLoggedIn
                                   ? Theme.primary : Theme.surfaceVariant

                            Text {
                                anchors.centerIn: parent
                                text: {
                                    if (root.mainController && root.mainController.authManager
                                        && root.mainController.authManager.isLoggedIn) {
                                        var name = root.mainController.authManager.username
                                        return name.length > 0 ? name.charAt(0).toUpperCase() : "U"
                                    }
                                    return FluentIconGlyph.peopleGlyph
                                }
                                font.family: root.mainController && root.mainController.authManager
                                             && root.mainController.authManager.isLoggedIn
                                             ? Theme.fontFamily : "Segoe Fluent Icons"
                                font.pixelSize: root.mainController && root.mainController.authManager
                                                && root.mainController.authManager.isLoggedIn
                                                ? 16 : 18
                                font.weight: Font.Bold
                                color: root.mainController && root.mainController.authManager
                                       && root.mainController.authManager.isLoggedIn
                                       ? "white" : Theme.textSecondary
                            }
                        }

                        // Username or "Login" text (only when expanded)
                        ColumnLayout {
                            visible: navigationView.isExpanded
                            Layout.fillWidth: true
                            spacing: 0

                            Text {
                                text: {
                                    if (root.mainController && root.mainController.authManager
                                        && root.mainController.authManager.isLoggedIn) {
                                        return root.mainController.authManager.username
                                    }
                                    return qsTr("Login")
                                }
                                font.pixelSize: Theme.fontSizeMedium
                                font.weight: Font.DemiBold
                                color: Theme.text
                                elide: Text.ElideRight
                                Layout.fillWidth: true
                            }

                            Text {
                                visible: root.mainController && root.mainController.authManager
                                         && root.mainController.authManager.isLoggedIn
                                text: "QuickDesk v" + APP_VERSION
                                font.pixelSize: Theme.fontSizeSmall
                                color: Theme.textSecondary
                            }

                            Text {
                                visible: !(root.mainController && root.mainController.authManager
                                           && root.mainController.authManager.isLoggedIn)
                                text: qsTr("Click to login")
                                font.pixelSize: Theme.fontSizeSmall
                                color: Theme.textSecondary
                            }
                        }
                    }
                }

                // User menu (when logged in)
                QDMenu {
                    id: userMenu
                    x: parent.width
                    y: parent.height

                    QDMenuItem {
                        text: qsTr("Account Settings")
                        iconText: FluentIconGlyph.contactGlyph
                        onTriggered: {
                            var webclientUrl = root.mainController.presetManager.webclientUrl
                            if (!webclientUrl) {
                                toast.show(qsTr("WebClient URL not configured on the server"), QDToast.Type.Warning)
                                return
                            }
                            var token = root.mainController.authManager.token
                            Qt.openUrlExternally(webclientUrl + "/#/account?token=" + token)
                        }
                    }

                    QDMenuItem {
                        text: qsTr("Logout")
                        iconText: FluentIconGlyph.signOutGlyph
                        isDestructive: true
                        onTriggered: root.mainController.authManager.logout(root.mainController.deviceId)
                    }
                }
            }
            
            footer: Column {
                width: parent.width
                padding: Theme.spacingXSmall
                spacing: 2
                
                Repeater {
                    model: navigationView.footerLinks
                    
                    delegate: Rectangle {
                        required property var modelData
                        
                        width: parent.width - parent.padding * 2
                        height: 36
                        radius: Theme.radiusSmall
                        color: linkMouseArea.containsMouse ? Theme.surfaceHover : "transparent"
                        
                        Behavior on color {
                            ColorAnimation { duration: Theme.animationDurationFast }
                        }
                        
                        RowLayout {
                            anchors.fill: parent
                            anchors.leftMargin: Theme.spacingMedium
                            anchors.rightMargin: Theme.spacingMedium
                            spacing: Theme.spacingMedium
                            
                            Text {
                                visible: modelData.icon !== undefined && modelData.icon !== ""
                                text: modelData.icon ? String.fromCharCode(parseInt(modelData.icon, 16)) : ""
                                font.family: "Segoe Fluent Icons"
                                font.pixelSize: 14
                                color: Theme.primary
                            }
                            
                            Text {
                                visible: navigationView.isExpanded
                                text: modelData.text || ""
                                font.family: Theme.fontFamily
                                font.pixelSize: Theme.fontSizeSmall
                                color: Theme.textSecondary
                                Layout.fillWidth: true
                                elide: Text.ElideRight
                            }
                        }
                        
                        MouseArea {
                            id: linkMouseArea
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                if (modelData.url) {
                                    Qt.openUrlExternally(modelData.url)
                                }
                            }
                        }
                        
                        QDToolTip {
                            visible: linkMouseArea.containsMouse && modelData.url
                            text: modelData.url || ""
                        }
                    }
                }
            }
            
            content: StackLayout {
                anchors.fill: parent
                currentIndex: navigationView.currentIndex
                
                // Remote Control Page
                RemoteControlPage {
                    id: remoteControlPage
                    objectName: "quickdeskRemoteControlPage"
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    mainController: root.mainController
                    diagnostics: root.connectionProgress
                    abortedConnections: root.abortedConnections
                    onWallRequested: root.openScreenWall()
                    onDevicesRequested: navigationView.currentIndex = 1
                    onGrantsRequested: grantedDevices.open()
                    
                    onShowToast: function(message, toastType) {
                        toast.show(message, toastType)
                    }
                    
                    onConnectRequested: function(deviceId, password, purpose, method, trustDays, lanRequestId) {
                        console.log("Connect requested:", deviceId)
                        
                        var managed = !!method && method !== "code"
                        if (method === "lan" && (root.connectionExists(deviceId) || root.wallAttempts[deviceId])) {
                            remoteControlPage.resetConnectingState(deviceId)
                            toast.show(qsTr("Disconnect the existing session before using LAN access."), QDToast.Type.Warning)
                            return
                        }
                        var invitation = password.startsWith("QDI1-")
                        if (invitation && (root.connectionExists(deviceId) || root.wallAttempts[deviceId])) {
                            root.showInvitationConflict(deviceId)
                            return
                        }
                        if (fileSessions.activate(deviceId) || root.pendingDeviceCredentials[deviceId]) {
                            remoteControlPage.resetConnectingState(deviceId)
                            return
                        }
                        if (purpose === "file" && (root.wallAttempts[deviceId] || root.connectionExists(deviceId))) {
                            var existing = root.controlWindowFor(deviceId)
                            if (existing && existing.activeDeviceId === deviceId && existing.activeFileBrowserTarget)
                                existing.openFileBrowser()
                            else toast.show(qsTr("Finish the existing session before starting a files-only connection."), QDToast.Type.Warning)
                            remoteControlPage.resetConnectingState(deviceId)
                            return
                        }
                        if (root.wallAttempts[deviceId]) {
                            root.openScreenWall()
                            remoteControlPage.resetConnectingState(deviceId)
                            return
                        }

                        if (purpose === "view" && root.connectionExists(deviceId)) {
                            if (root.wallOnlySessions[deviceId]) root.openScreenWall().focusOn(deviceId)
                            else if (root.mainController.clientManager.requestSessionRole(deviceId, "view"))
                                root.showOrSwitchToDevice(deviceId)
                            remoteControlPage.resetConnectingState(deviceId)
                            return
                        }
                        // Check if already connected to this device
                        if (root.showOrSwitchToDevice(deviceId)) {
                            if (!managed && root.mainController.clientManager.getConnectionRtcState(deviceId) === RtcStatus.Connected) {
                                var savedPassword = root.mainController.remoteDeviceManager.getDevicePassword(deviceId)
                                root.mainController.remoteDeviceManager.saveDevice(deviceId, savedPassword || password)
                            }
                            // Already connected, reset connecting state and show toast
                            remoteControlPage.resetConnectingState(deviceId)
                            toast.show(qsTr("Already connected, switched to existing window"), QDToast.Type.Info)
                            return
                        }
                        
                        // Not connected yet, create new connection
                        // Register before starting: verification/connection callbacks may
                        // arrive before the remote window has finished opening.
                        root.pendingDeviceCredentials[deviceId] = {
                            deviceId: deviceId, password: invitation || managed ? "" : password, purpose: purpose || "control",
                            invitation: invitation, method: method, scope: root.workspaceScope
                        }
                        diagnostics.start(deviceId, purpose || "control")
                        var connectedDeviceId
                        if (method === "lan") {
                            diagnostics.stage(deviceId, "rtc")
                            connectedDeviceId = root.mainController.connectVerifiedLan(deviceId, lanRequestId)
                        } else {
                            connectedDeviceId = managed
                                ? root.mainController.connectWithAccess(deviceId, method, purpose, password, trustDays)
                                : root.mainController.connectToRemoteHost(deviceId, password)
                        }
                        if (connectedDeviceId) {
                            if (invitation || method === "request" || purpose === "file" || (!root.pendingDeviceCredentials[deviceId] && !root.connectionExists(deviceId))) return
                            if (!root.openRemoteWorkspace(connectedDeviceId, true, true)) {
                                console.error("Remote window creation failed, aborting:", connectedDeviceId)
                                var newAborted = Object.assign({}, root.abortedConnections)
                                newAborted[connectedDeviceId] = true
                                root.abortedConnections = newAborted
                                delete root.pendingDeviceCredentials[deviceId]
                                diagnostics.finish(deviceId, "failed")
                                root.mainController.disconnectFromRemoteHost(connectedDeviceId)
                                remoteControlPage.resetConnectingState(deviceId)
                                return
                            }

                        } else {
                            if (method === "lan" && diagnostics.pending(deviceId)) {
                                diagnostics.finish(deviceId, "lanStartFailed")
                                toast.show(diagnostics.summary(deviceId), QDToast.Type.Error)
                            } else {
                                diagnostics.finish(deviceId, "failed")
                            }
                            delete root.pendingDeviceCredentials[deviceId]
                            remoteControlPage.resetConnectingState(deviceId)
                        }
                    }
                    onViewConnectionRequested: function(deviceId) {
                        console.log("View connection requested:", deviceId)
                        root.showOrSwitchToDevice(deviceId)
                    }
                    onDisconnectRequested: function(deviceId) {
                        console.log("Disconnect requested from RemoteControlPage:", deviceId)
                        // Use unified disconnect function
                        root.disconnectFromRemoteHost(deviceId)
                    }
                }

                // Device List Page
                DeviceListPage {
                    id: deviceListPage
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    mainController: root.mainController

                    onOpenScreenWall: root.openScreenWall()
                    onGrantsRequested: grantedDevices.open()
                    onConnectTrusted: (id, role) => {
                        navigationView.currentIndex = 0
                        remoteControlPage.connectTrusted(id, role)
                    }
                    onConnectOwned: (id, role) => {
                        navigationView.currentIndex = 0
                        remoteControlPage.connectOwned(id, role)
                    }

                    onConnectWithPurpose: function(deviceId, accessCode, purpose) {
                        navigationView.currentIndex = 0
                        remoteControlPage.connectWithCredentials(deviceId, accessCode, purpose)
                    }
                    onConnectToDevice: function(deviceId, accessCode) {
                        navigationView.currentIndex = 0
                        remoteControlPage.connectWithCredentials(deviceId, accessCode)
                    }

                    onShowToast: function(message, toastType) {
                        toast.show(message, toastType)
                    }
                }

                // Settings Page
                SettingsPage {
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    mainController: root.mainController
                    
                    onShowToast: function(message, toastType) {
                        toast.show(message, toastType)
                    }
                }
                
                // About Page
                AboutPage {
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                }
            }
        }
        
        // Status Bar - spans entire window width including navigation pane
        QDStatusBar {
            id: statusBar
            Layout.fillWidth: true
            
            // Host Status
            Row {
                id: hostIndicator
                spacing: Theme.spacingXSmall

                readonly property string problem: {
                    if (root.mainController?.hostProcessStatus !== ProcessStatus.Running
                            || root.mainController?.signalingState === "connected") {
                        return ""
                    }
                    switch (root.mainController.signalingError) {
                    case "SERVICE_UNAVAILABLE": return qsTr("Service unavailable")
                    case "PRESENCE_UNAVAILABLE": return qsTr("Status unknown")
                    case "FORBIDDEN": return qsTr("Check server settings")
                    case "DEVICE_IDENTITY_LOST": return qsTr("Checking device identity")
                    default: return ""
                    }
                }
                
                Rectangle {
                    width: 8
                    height: 8
                    radius: 4
                    anchors.verticalCenter: parent.verticalCenter
                    color: {
                        if (!root.mainController) return Theme.textDisabled
                        var processStatus = root.mainController.hostProcessStatus
                        var serverStatus = root.mainController.hostServerStatus
                        
                        if (processStatus === ProcessStatus.Running) {
                            if (hostIndicator.problem) {
                                return root.mainController.signalingError === "FORBIDDEN" ? Theme.error : Theme.warning
                            }
                            if (serverStatus === ServerStatus.Connected) return Theme.success
                            if (serverStatus === ServerStatus.Connecting || serverStatus === ServerStatus.Reconnecting) return Theme.warning
                            if (serverStatus === ServerStatus.Failed) return Theme.error
                            return Theme.textDisabled
                        }
                        
                        if (processStatus === ProcessStatus.Starting || processStatus === ProcessStatus.Restarting) return Theme.warning
                        if (processStatus === ProcessStatus.Failed) return Theme.error
                        return Theme.textDisabled
                    }
                }
                
                Text {
                    text: {
                        if (!root.mainController) return qsTr("Host") + ": " + qsTr("Unknown")
                        var processStatus = root.mainController.hostProcessStatus
                        var serverStatus = root.mainController.hostServerStatus
                        
                        var statusText = ""
                        if (hostIndicator.problem) {
                            statusText = hostIndicator.problem
                        } else if (processStatus === ProcessStatus.Running) {
                            if (serverStatus === ServerStatus.Disconnected) statusText = qsTr("Disconnected")
                            else if (serverStatus === ServerStatus.Connecting) statusText = qsTr("Connecting")
                            else if (serverStatus === ServerStatus.Connected) statusText = qsTr("Connected")
                            else if (serverStatus === ServerStatus.Failed) statusText = qsTr("Connection Failed")
                            else if (serverStatus === ServerStatus.Reconnecting) statusText = qsTr("Reconnecting")
                            else statusText = qsTr("Unknown")
                        } else if (processStatus === ProcessStatus.NotStarted) {
                            statusText = qsTr("Not Started")
                        } else if (processStatus === ProcessStatus.Starting) {
                            statusText = qsTr("Starting")
                        } else if (processStatus === ProcessStatus.Failed) {
                            statusText = qsTr("Start Failed")
                        } else if (processStatus === ProcessStatus.Restarting) {
                            statusText = qsTr("Restarting")
                        } else {
                            statusText = qsTr("Unknown")
                        }

                        var modeTag = ""
                        var launchMode = root.mainController.hostLaunchMode
                        if (launchMode === HostLaunchMode.Service)
                            modeTag = " [Service]"
                        else if (launchMode === HostLaunchMode.ChildProcess)
                            modeTag = " [Process]"

                        return qsTr("Host") + ": " + statusText + modeTag
                    }
                    font.pixelSize: Theme.fontSizeSmall
                    color: Theme.textSecondary
                    anchors.verticalCenter: parent.verticalCenter
                }
            }
            
            // Client Status
            Row {
                spacing: Theme.spacingXSmall
                
                Rectangle {
                    width: 8
                    height: 8
                    radius: 4
                    anchors.verticalCenter: parent.verticalCenter
                    color: {
                        if (!root.mainController) return Theme.textDisabled
                        var processStatus = root.mainController.clientProcessStatus
                        var serverStatus = root.mainController.clientServerStatus
                        
                        if (processStatus === ProcessStatus.Running) {
                            if (serverStatus === ServerStatus.Connected) return Theme.success
                            if (serverStatus === ServerStatus.Connecting || serverStatus === ServerStatus.Reconnecting) return Theme.warning
                            if (serverStatus === ServerStatus.Failed) return Theme.error
                            return Theme.textDisabled
                        }
                        
                        if (processStatus === ProcessStatus.Starting || processStatus === ProcessStatus.Restarting) return Theme.warning
                        if (processStatus === ProcessStatus.Failed) return Theme.error
                        return Theme.textDisabled
                    }
                }
                
                Text {
                    text: {
                        if (!root.mainController) return qsTr("Client") + ": " + qsTr("Unknown")
                        var processStatus = root.mainController.clientProcessStatus
                        var serverStatus = root.mainController.clientServerStatus
                        
                        if (processStatus === ProcessStatus.Running) {
                            if (serverStatus === ServerStatus.Disconnected) return qsTr("Client") + ": " + qsTr("Disconnected")
                            if (serverStatus === ServerStatus.Connecting) return qsTr("Client") + ": " + qsTr("Connecting")
                            if (serverStatus === ServerStatus.Connected) return qsTr("Client") + ": " + qsTr("Connected")
                            if (serverStatus === ServerStatus.Failed) return qsTr("Client") + ": " + qsTr("Connection Failed")
                            if (serverStatus === ServerStatus.Reconnecting) return qsTr("Client") + ": " + qsTr("Reconnecting")
                            return qsTr("Client") + ": " + qsTr("Unknown")
                        }
                        
                        if (processStatus === ProcessStatus.NotStarted) return qsTr("Client") + ": " + qsTr("Not Started")
                        if (processStatus === ProcessStatus.Starting) return qsTr("Client") + ": " + qsTr("Starting")
                        if (processStatus === ProcessStatus.Failed) return qsTr("Client") + ": " + qsTr("Start Failed")
                        if (processStatus === ProcessStatus.Restarting) return qsTr("Client") + ": " + qsTr("Restarting")
                        return qsTr("Client") + ": " + qsTr("Unknown")
                    }
                    font.pixelSize: Theme.fontSizeSmall
                    color: Theme.textSecondary
                    anchors.verticalCenter: parent.verticalCenter
                }
            }
            
            QDSeparator {}
            
            // MCP (AI) Service Status - clickable indicator
            Rectangle {
                id: mcpIndicator
                width: mcpRow.width + Theme.spacingSmall * 2
                height: parent.height
                color: mcpMouseArea.containsMouse ? Theme.surfaceHover : "transparent"
                radius: Theme.radiusSmall
                
                Behavior on color {
                    ColorAnimation { duration: Theme.animationDurationFast }
                }
                
                Row {
                    id: mcpRow
                    anchors.centerIn: parent
                    spacing: Theme.spacingXSmall
                    
                    Text {
                        text: FluentIconGlyph.robotGlyph
                        font.family: "Segoe Fluent Icons"
                        font.pixelSize: 12
                        color: root.mainController && root.mainController.mcpServiceRunning
                               ? Theme.primary : Theme.textDisabled
                        anchors.verticalCenter: parent.verticalCenter
                        
                        SequentialAnimation on opacity {
                            running: root.mainController && root.mainController.mcpServiceRunning
                                     && root.mainController.mcpConnectedClients > 0
                            loops: Animation.Infinite
                            NumberAnimation { to: 0.4; duration: 800; easing.type: Easing.InOutSine }
                            NumberAnimation { to: 1.0; duration: 800; easing.type: Easing.InOutSine }
                        }
                    }
                    
                    Text {
                        text: {
                            if (!root.mainController) return "MCP"
                            var mode = root.mainController.mcpTransportMode === "http"
                                       ? "HTTP" : "stdio"
                            if (!root.mainController.mcpServiceRunning) return qsTr("MCP [%1]: Off").arg(mode)
                            var clients = root.mainController.mcpConnectedClients
                            if (clients > 0) return qsTr("MCP [%1]: %2 client(s)").arg(mode).arg(clients)
                            return qsTr("MCP [%1]: Ready").arg(mode)
                        }
                        font.pixelSize: Theme.fontSizeSmall
                        color: root.mainController && root.mainController.mcpServiceRunning
                               ? Theme.primary : Theme.textSecondary
                        font.weight: root.mainController && root.mainController.mcpServiceRunning
                                     ? Font.DemiBold : Font.Normal
                        anchors.verticalCenter: parent.verticalCenter
                    }
                }
                
                MouseArea {
                    id: mcpMouseArea
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: mcpConfigPopup.open()
                }
                
                QDToolTip {
                    visible: mcpMouseArea.containsMouse
                    text: qsTr("Click to configure MCP integration")
                }
            }
            
            // Spacer
            Item {
                Layout.fillWidth: true
            }
            
            // Initialization error message (right side)
            Text {
                visible: root.initErrorMessage !== ""
                text: root.initErrorMessage
                font.pixelSize: Theme.fontSizeSmall
                color: Theme.error
                elide: Text.ElideRight
            }
        }
    }
    
    // Monitor client connection state changes
    Connections {
        target: root.mainController ? root.mainController.clientManager : null
        
        function onConnectionStateChanged(deviceId, state, hostInfo) {
            // Skip aborted connections
            if (root.abortedConnections[deviceId]) return
            
            // If connection is established, ensure the window is shown
            if (state === "connected") {
                var window = root.controlWindowFor(deviceId)
                if (window && window.connectionModel.deviceIdAt(window.currentTabIndex) === deviceId)
                    root.focusControlWindow(window, deviceId)
            }
        }
    }
    
    // Toast for error messages
    QDToast {
        id: toast
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.bottom: parent.bottom
        anchors.bottomMargin: 50
        z: 9999
    }
    
    QDMessageBox {
        id: presetFailedMessageBox
        messageType: QDMessageBox.Type.Error
        title: qsTr("Server Connection Error")
        buttons: QDMessageBox.Buttons.Ok
        onClosed: Qt.quit()
    }
    
    QDMessageBox {
        id: forceUpgradeMessageBox
        messageType: QDMessageBox.Type.Warning
        title: qsTr("Upgrade Required")
        buttons: QDMessageBox.Buttons.Ok
        onClosed: Qt.quit()
    }
    
    McpConfigPopup {
        id: mcpConfigPopup
        mainController: root.mainController
    }

    LoginDialog {
        id: loginDialog
        mainController: root.mainController
    }
}
