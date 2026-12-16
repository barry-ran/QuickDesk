// Remote Desktop Window - Independent window for remote desktop connections
import QtQuick
import QtQuick.Window
import QtQuick.Controls
import QtQuick.Layouts
import QtQuick.Dialogs
import QuickDesk 1.0

import "../component"
import "../quickdeskcomponent"

Window {
    id: remoteWindow
    width: 1280
    height: 720
    visible: false
    title: detachedDeviceId ? qsTr("%1 · QuickDesk").arg(detachedDeviceName || detachedDeviceId)
                            : qsTr("QuickDesk - Remote Desktop")

    property string detachedDeviceId: ""
    property string detachedDeviceName: ""
    property var lastWindowedGeometry: null
    function rememberGeometry() {
        if (!detachedDeviceId || visibility !== Window.Windowed) return
        lastWindowedGeometry = {x: x, y: y, width: width, height: height,
            screenName: screen ? screen.name : "",
            screenX: screen ? screen.virtualX : 0,
            screenY: screen ? screen.virtualY : 0}
        if (geometrySaveTimer) geometrySaveTimer.restart()
    }
    onXChanged: rememberGeometry()
    onYChanged: rememberGeometry()
    onWidthChanged: rememberGeometry()
    onHeightChanged: rememberGeometry()
    onVisibilityChanged: {
        rememberGeometry()
        if (isGroupSource && inputGroup.running
                && (visibility === Window.FullScreen || visibility === Window.Minimized || visibility === Window.Hidden))
            inputGroup.pause()
    }
    onScreenChanged: rememberGeometry()
    signal detachedGeometrySettled(var geometry)

    Timer {
        id: geometrySaveTimer
        interval: 400
        onTriggered: remoteWindow.detachedGeometrySettled(remoteWindow.lastWindowedGeometry)
    }

    function focusDesktop() {
        Qt.callLater(function() {
            var item = desktopRepeater.itemAt(currentTabIndex)
            if (item && !closingWindow && !interruptTransferDialog.visible)
                item.remoteDesktopView.forceActiveFocus()
        })
    }
    property var keepPreview: null
    property var retainPreview: null
    property bool wallAvailable: false
    property var inputGroup: null
    property var mediaPreferences: null
    property var diagnostics: null
    property var mediaInWindow: ({})
    function mediaFor(id) {
        return mediaInWindow[id] || (mediaPreferences ? mediaPreferences.options(id) : {})
    }
    function syncMedia() {
        if (!sessionTools || !activeDeviceId) return
        var values = mediaFor(activeDeviceId)
        sessionTools.targetFramerate = values.fps || 30
        sessionTools.framerateBoostMode = values.boost === undefined ? 1 : values.boost
        sessionTools.preferredMinBitrate = values.bitrate || 10485760
    }
    Connections {
        target: remoteWindow.mediaPreferences
        function onChanged(id) {
            if (id === remoteWindow.activeDeviceId) remoteWindow.syncMedia()
        }
    }
    readonly property bool isGroupSource: inputGroup !== null && inputGroup.controlWindow === remoteWindow
        && inputGroup.sourceId === activeDeviceId
    function stopGroupIfSource() {
        if (inputGroup && inputGroup.controlWindow === remoteWindow) inputGroup.stop()
    }
    onActiveChanged: if (!active && isGroupSource) inputGroup.pause()
    onActiveDeviceIdChanged: {
        if (inputGroup && inputGroup.controlWindow === remoteWindow
                && inputGroup.sourceId !== activeDeviceId) inputGroup.pause()
        refreshFileBrowserTarget()
        syncMedia()
    }
    onIsGroupSourceChanged: if (!isGroupSource && groupMembers.visible) groupMembers.close()
    Connections {
        target: remoteWindow.inputGroup
        function onInvalidated() {
            if (remoteWindow.inputGroup.controlWindow !== remoteWindow) return
            toast.show(qsTr("Group control ended because a session or display changed. Review the devices again."), QDToast.Type.Warning)
        }
    }
    property bool closeApproved: false
    property bool closingWindow: false
    readonly property bool trustConfirmationOpen: trustDialog.showing
    signal finished()
    signal detachRequested(string deviceId)
    signal dockRequested(string deviceId)
    signal addToWallRequested(string deviceId)

    function captureWindowState(deviceId) {
        var index = connectionModel.indexOf(deviceId)
        var item = desktopRepeater.itemAt(index)
        return {
            stats: performanceStatsMap[deviceId],
            display: displayListMap[deviceId],
            virtualDisplays: virtualDisplayMap[deviceId],
            state: connectionModel.stateAt(index),
            displayMode: item ? item.remoteDesktopView.displayMode : 0,
            remoteDipWidth: item ? item.remoteDesktopView.remoteDipWidth : 0,
            remoteDipHeight: item ? item.remoteDesktopView.remoteDipHeight : 0,
            remoteOffsetX: item ? item.remoteDesktopView.remoteOffsetX : 0,
            remoteOffsetY: item ? item.remoteDesktopView.remoteOffsetY : 0,
            audioEnabled: clientManager ? clientManager.audioEnabled(deviceId) : true,
            framerateBoostMode: mediaFor(deviceId).boost ?? 1,
            targetFramerate: mediaFor(deviceId).fps || 30,
            preferredMinBitrate: mediaFor(deviceId).bitrate || 10485760,
            showVideoStats: showVideoStats
        }
    }

    function restoreWindowState(deviceId, state) {
        var index = connectionModel.indexOf(deviceId)
        if (index < 0) return
        if (state.state) connectionModel.updateState(deviceId, state.state)
        if (state.stats) {
            performanceStatsMap = Object.assign({}, performanceStatsMap, {[deviceId]: state.stats})
            statsVersion++
        }
        if (state.display) {
            displayListMap = Object.assign({}, displayListMap, {[deviceId]: state.display})
            displayListVersion++
        }
        if (state.virtualDisplays) {
            virtualDisplayMap = Object.assign({}, virtualDisplayMap, {[deviceId]: state.virtualDisplays})
            virtualDisplayVersion++
        }
        var item = desktopRepeater.itemAt(index)
        if (item) {
            const view = item.remoteDesktopView
            view.displayMode = state.displayMode
            // The display may have changed while only the wall preview was open.
            if (view.remoteDipWidth <= 0 || view.remoteDipHeight <= 0) {
                view.remoteDipWidth = state.remoteDipWidth
                view.remoteDipHeight = state.remoteDipHeight
                view.remoteOffsetX = state.remoteOffsetX
                view.remoteOffsetY = state.remoteOffsetY
            }
        }
        mediaInWindow[deviceId] = {boost: state.framerateBoostMode,
            fps: state.targetFramerate, bitrate: state.preferredMinBitrate}
        if (activeDeviceId === deviceId) syncMedia()
        showVideoStats = state.showVideoStats
    }

    function hasActiveTransfer(deviceId) {
        var tasks = clientManager ? clientManager.fileTransferTasks : []
        return tasks.some(function(task) {
            return (!deviceId || task.deviceId === deviceId) && transferIsActive(task.status)
        })
    }

    function requestTabClose(deviceId) {
        if (!hasActiveTransfer(deviceId) || (keepPreview && keepPreview(deviceId))) {
            closeConnection(connectionModel.indexOf(deviceId))
            return
        }
        interruptTransferDialog.deviceId = deviceId
        interruptTransferDialog.open()
    }

    
    // Properties
    required property var mainController
    property var clientManager: null
    property int roleRevision: 0
    function roleFor(id) {
        var revision = roleRevision
        return clientManager && clientManager.sessionRole ? clientManager.sessionRole(id) : "control"
    }
    readonly property string currentRole: roleFor(activeDeviceId)
    readonly property bool controlsEnabled: currentRole === "control"
    function changeSessionRole() {
        if (!activeDeviceId || currentRole === "pending" || !clientManager.requestSessionRole) return
        if (isGroupSource) inputGroup.stop()
        if (controlsEnabled && hasActiveTransfer(activeDeviceId)) {
            toast.show(qsTr("Finish the transfer before switching to view only."), QDToast.Type.Warning)
            return
        }
        if (!clientManager.requestSessionRole(activeDeviceId, controlsEnabled ? "view" : "control"))
            toast.show(qsTr("Permission unavailable"), QDToast.Type.Warning)
    }
    Connections {
        target: remoteWindow.clientManager
        ignoreUnknownSignals: true
        function onSessionRoleChanged(id, role) {
            remoteWindow.roleRevision++
            if (id === remoteWindow.activeDeviceId && role === "denied")
                toast.show(qsTr("Permission unavailable"), QDToast.Type.Warning)
        }
        function onConnectionStateChanged(id, state, info) { remoteWindow.roleRevision++ }
        function onConnectionListChanged() { remoteWindow.roleRevision++ }
    }
    property string activeFileBrowserTarget: ""
    function refreshFileBrowserTarget() {
        const manager = clientManager
        activeFileBrowserTarget = manager && typeof manager.fileBrowserTarget === "function"
            ? manager.fileBrowserTarget(activeDeviceId) : ""
        if (fileBrowser && fileBrowser.visible
                && (!manager || typeof manager.fileBrowserTarget !== "function"
                    || manager.fileBrowserTarget(fileBrowser.targetDeviceId) !== fileBrowser.connectionToken)) {
            fileBrowser.close()
            fileBrowser.connectionToken = ""
        }
    }
    function openFileBrowser() {
        refreshFileBrowserTarget()
        if (!activeFileBrowserTarget || trustConfirmationOpen) return
        const device = activeDeviceId
        if (fileBrowser.visible && fileBrowser.connectionToken !== activeFileBrowserTarget)
            fileBrowser.close()
        fileBrowser.targetDeviceId = device
        fileBrowser.deviceName = detachedDeviceName || device
        fileBrowser.connectionToken = activeFileBrowserTarget
        fileBrowser.show()
        fileBrowser.raise()
        fileBrowser.requestActivate()
    }
    readonly property var recorder: mainController ? mainController.deviceRecorder : null
    readonly property bool isRecording: recorder ? recorder.recording : false
    property string localDeviceId: ""  // Local device ID — used to detect self-connection
    property alias connectionModel: connectionModelObj  // C++ model for incremental updates
    property int currentTabIndex: 0
    readonly property int tabCount: connectionModel ? connectionModel.count : 0
    readonly property string activeDeviceId: currentTabIndex >= 0 && currentTabIndex < tabCount
                                            ? connectionModel.deviceIdAt(currentTabIndex) : ""
    property bool hasAutoResized: false  // Only auto-resize once on first frame
    property bool showVideoStats: false  // Toggle video stats overlay
    property var closingConnections: ({})  // Guard against re-entrant closeConnection calls
    property bool emergencyStopActive: false
    property int windowedVisibility: Window.Windowed
    function toggleFullscreen() {
        if (isGroupSource) inputGroup.pause()
        if (visibility === Window.FullScreen) {
            visibility = windowedVisibility
        } else {
            windowedVisibility = visibility
            showFullScreen()
        }
        var item = desktopRepeater.itemAt(currentTabIndex)
        if (item) Qt.callLater(function() { item.remoteDesktopView.forceActiveFocus() })
    }
    Connections {
        target: remoteWindow.clientManager
        function onKeyboardCaptureStopped(deviceId, reason) {
            if (remoteWindow.visibility !== Window.FullScreen
                    || connectionModel.deviceIdAt(currentTabIndex) !== deviceId) return
            if (reason === "escape-shortcut") {
                remoteWindow.visibility = remoteWindow.windowedVisibility
            } else if (["hook-failed", "wrong-session", "capture-busy", "unsupported",
                         "frontend-stalled", "lease-expired", "ipc-error"].indexOf(reason) >= 0) {
                remoteWindow.visibility = remoteWindow.windowedVisibility
                toast.show(qsTr("Fullscreen keyboard control is unavailable. Returned to windowed mode."), QDToast.Type.Error)
            }
        }
    }
    readonly property bool tabBarPinned: tabBarConfig ? tabBarConfig.remoteTabBarPinned : false
    readonly property bool miniMapEnabled: tabBarConfig ? tabBarConfig.remoteDesktopMiniMapVisible : false
    property bool tabBarExpanded: false
    readonly property bool tabBarPointerActive: tabBarHover.hovered || tabBarRevealHover.hovered
    readonly property bool tabBarShown: !detachedDeviceId && (tabBarPinned || tabBarExpanded)

    // Multi-monitor: display list per device. Map: deviceId -> { displays: [], activeIndex: 0 }
    property var displayListMap: ({})
    property int displayListVersion: 0  // Increment to notify changes

    // Virtual displays per device. Map: deviceId -> [{index, width, height, refreshRate}]
    property var virtualDisplayMap: ({})
    property int virtualDisplayVersion: 0
    
    // C++ ConnectionListModel — only affected delegates are created/destroyed
    ConnectionListModel {
        id: connectionModelObj
        onCountChanged: remoteWindow.syncTransferTasks()
    }

    ConfigViewModel {
        id: tabBarConfig
    }
    
    // Performance stats stored separately to avoid triggering model rebuild
    // Map: deviceId -> { frameWidth, frameHeight, frameRate, ping,
    //   originalWidth, originalHeight, captureMs, encodeMs, networkDelayMs,
    //   decodeMs, paintMs, totalLatencyMs, inputRoundtripMs, bandwidthKbps,
    //   packetRate, codec, frameQuality, encodedRectWidth, encodedRectHeight }
    property var performanceStatsMap: ({})
    property int statsVersion: 0  // Increment to notify changes

    // Toggle control-side session recording for the active connection.
    function toggleSessionRecording() {
        var devId = currentTabIndex >= 0 && currentTabIndex < connectionModel.count
            ? connectionModel.deviceIdAt(currentTabIndex)
            : ""
        if (!devId || !recorder) return
        if (isRecording) {
            recorder.stopRecording()
        } else {
            recorder.startRecording(devId)
        }
    }
    
    // Get performance stats for a connection
    function getPerformanceStats(deviceId) {
        return performanceStatsMap[deviceId] || {
            frameWidth: 0, frameHeight: 0, frameRate: 0, ping: 0,
            originalWidth: 0, originalHeight: 0,
            captureMs: 0, encodeMs: 0, networkDelayMs: 0, decodeMs: 0, paintMs: 0,
            totalLatencyMs: 0, inputRoundtripMs: 0,
            bandwidthKbps: 0, packetRate: 0,
            codec: "", frameQuality: -1,
            encodedRectWidth: 0, encodedRectHeight: 0
        }
    }
    
    // Update performance stats without modifying connections model
    function updatePerformanceStats(deviceId, width, height, fps, ping) {
        var stats = performanceStatsMap[deviceId]
        
        // Handle video size update
        if (width !== undefined && height !== undefined && width > 0 && height > 0) {
            // Ensure fps is non-negative and round to integer for comparison
            if (fps !== undefined) {
                fps = Math.max(0, Math.round(fps))
            }
            
            // Check if there's any actual change
            if (stats && stats.frameWidth === width && stats.frameHeight === height && 
                (fps === undefined || stats.frameRate === fps)) {
                // No video change, but might need to update ping
                if (ping === undefined) {
                    return  // Nothing to update
                }
            }
            
            // Record original resolution on first valid frame
            var originalWidth = stats ? stats.originalWidth : 0
            var originalHeight = stats ? stats.originalHeight : 0
            
            if (!stats || (stats.originalWidth === 0 && width > 0 && height > 0)) {
                originalWidth = width
                originalHeight = height
                console.log("✓ Recorded original resolution for", deviceId, ":", width + "x" + height)
            }
            
            // Merge into existing stats to preserve route data etc.
            var newStatsMap = Object.assign({}, performanceStatsMap)
            newStatsMap[deviceId] = Object.assign({}, stats || {}, {
                frameWidth: width,
                frameHeight: height,
                frameRate: fps !== undefined ? fps : (stats ? stats.frameRate : 0),
                ping: ping !== undefined ? ping : (stats ? stats.ping : 0),
                originalWidth: originalWidth,
                originalHeight: originalHeight
            })
            performanceStatsMap = newStatsMap
            
            // Only increment version if width or height changed (affects layout)
            if (!stats || stats.frameWidth !== width || stats.frameHeight !== height) {
                statsVersion++
            }
        } 
        // Handle ping-only update
        else if (ping !== undefined && stats) {
            var newStatsMap = Object.assign({}, performanceStatsMap)
            newStatsMap[deviceId] = Object.assign({}, stats, {ping: ping})
            performanceStatsMap = newStatsMap
        }
    }
    
    // Add connection to this window
    function addConnection(deviceId) { insertConnection(deviceId, -1) }

    function insertConnection(deviceId, preferredIndex) {
        var existingIdx = connectionModel.indexOf(deviceId)
        if (existingIdx >= 0) {
            console.log("Connection already exists in window:", deviceId)
            currentTabIndex = existingIdx
            return
        }
        
        var index = preferredIndex >= 0
            ? connectionModel.insertConnection(deviceId, preferredIndex)
            : connectionModel.addConnection(deviceId)
        delete mediaInWindow[deviceId]
        initializeConnectionState(deviceId)
        if (activeDeviceId === deviceId) syncMedia()
        
        // Initialize performance stats
        var newStatsMap = Object.assign({}, performanceStatsMap)
        newStatsMap[deviceId] = {
            frameWidth: 0, frameHeight: 0, frameRate: 0, ping: 0,
            originalWidth: 0, originalHeight: 0,
            captureMs: 0, encodeMs: 0, networkDelayMs: 0, decodeMs: 0, paintMs: 0,
            totalLatencyMs: 0, inputRoundtripMs: 0,
            bandwidthKbps: 0, packetRate: 0,
            codec: "", frameQuality: -1,
            encodedRectWidth: 0, encodedRectHeight: 0
        }
        performanceStatsMap = newStatsMap
        
        currentTabIndex = index
        console.log("Added connection to remote window:", deviceId, "Total tabs:", connectionModel.count)
    }

    function initializeConnectionState(deviceId) {
        if (!clientManager) return

        var connectedDeviceIds = clientManager.connectedDeviceIds
        var connectionExists = false
        for (var i = 0; i < connectedDeviceIds.length; i++) {
            if (connectedDeviceIds[i] === deviceId) {
                connectionExists = true
                break
            }
        }

        if (!connectionExists) {
            return
        }

        var rtcState = clientManager.getConnectionRtcState(deviceId)
        var state = "connecting"
        if (rtcState === RtcStatus.Connected) {
            state = "connected"
        } else if (rtcState === RtcStatus.Disconnected) {
            state = "disconnected"
        } else if (rtcState === RtcStatus.Failed) {
            state = "failed"
        }

        connectionModel.updateState(deviceId, state)
    }
    
    // Close connection and remove tab (unified function for both scenarios)
    // needDisconnect=true when user initiates close; false when reacting to an already-disconnected signal
    function closeConnection(index, needDisconnect) {
        if (needDisconnect === undefined) needDisconnect = true

        if (index < 0 || index >= connectionModel.count) {
            return
        }
        
        var tabDeviceId = connectionModel.deviceIdAt(index)
        
        // Prevent re-entrant calls (disconnectFromHost may trigger onConnectionStateChanged synchronously)
        if (closingConnections[tabDeviceId]) {
            return
        }
        closingConnections[tabDeviceId] = true
        
        console.log("Closing connection:", tabDeviceId, "at index:", index, "needDisconnect:", needDisconnect)
        
        var preserve = needDisconnect && keepPreview && keepPreview(tabDeviceId)
        if (preserve && retainPreview)
            retainPreview(tabDeviceId, captureWindowState(tabDeviceId))

        // 1. Remove the tab first (before disconnect to avoid re-entrant state change handler)
        removeConnection(index)
        
        // 2. Only call disconnectFromHost when the caller is initiating the disconnect
        //    (skip if we're reacting to a connectionStateChanged/connectionRemoved signal)
        if (needDisconnect && clientManager && !preserve) {
            if (diagnostics && diagnostics.pending(tabDeviceId))
                diagnostics.cancel(tabDeviceId)
            else clientManager.disconnectFromHost(tabDeviceId)
        }
        
        delete closingConnections[tabDeviceId]
    }
    
    // Remove connection from this window (internal helper)
    function removeConnection(index) {
        if (index < 0 || index >= connectionModel.count) return
        
        var tabDeviceId = connectionModel.deviceIdAt(index)
        if (inputGroup && inputGroup.sourceId === tabDeviceId) stopGroupIfSource()
        
        var view = desktopRepeater.itemAt(index)
        if (view) view.remoteDesktopView.relinquishInput()

        // Remove from performance stats map
        var newStatsMap = Object.assign({}, performanceStatsMap)
        delete newStatsMap[tabDeviceId]
        performanceStatsMap = newStatsMap
        
        // Remove from model — only destroys this one delegate
        connectionModel.removeConnection(index)
        
        // Update current tab index
        if (index < currentTabIndex) currentTabIndex--
        if (currentTabIndex >= connectionModel.count) {
            currentTabIndex = Math.max(0, connectionModel.count - 1)
        }
        
        // Close window if no connections left
        if (!closingWindow && connectionModel.count === 0) {
            remoteWindow.close()
        }
        
        console.log("Removed connection from remote window:", tabDeviceId, "Remaining tabs:", connectionModel.count)
    }

    function revealTabBar() {
        tabBarExpanded = true
        tabBarHideTimer.stop()
    }

    function scheduleTabBarHide() {
        if (!tabBarPinned && !tabBar.contextMenuOpen) {
            tabBarHideTimer.restart()
        }
    }

    function toggleTabBarPin() {
        tabBarConfig.remoteTabBarPinned = !tabBarPinned
        if (tabBarPinned) {
            revealTabBar()
        } else if (!tabBarHover.hovered && !tabBarRevealHotspot.hovered) {
            scheduleTabBarHide()
        }
    }
    
    function closingWouldInterruptTransfer() {
        for (var i = 0; i < connectionModel.count; i++) {
            var id = connectionModel.deviceIdAt(i)
            if (hasActiveTransfer(id) && !(keepPreview && keepPreview(id))) return true
        }
        return false
    }

    onClosing: function(close) {
        stopGroupIfSource()
        if (!closeApproved && closingWouldInterruptTransfer()) {
            close.accepted = false
            interruptTransferDialog.deviceId = ""
            interruptTransferDialog.open()
            return
        }
        closingWindow = true
        while (connectionModel.count > 0) closeConnection(connectionModel.count - 1)
        finished()
    }

    WorkspaceDialog {
        id: interruptTransferDialog
        objectName: "quickdeskInterruptTransfer"
        property string deviceId: ""
        title: qsTr("File Transfer in Progress")
        dialogWidth: Math.min(remoteWindow.width - 24, 360)
        dialogHeight: Math.min(remoteWindow.height - 16, 248)
        body: [QDText {
            anchors.fill: parent
            text: qsTr("Closing the control window may interrupt file transfers. Continue?")
            wrapMode: Text.WordWrap
        }]
        footer: [
            QDButton {
                text: qsTr("Cancel")
                buttonType: QDButton.Type.Secondary
                onClicked: interruptTransferDialog.close()
            },
            QDButton {
                text: qsTr("OK")
                onClicked: interruptTransferDialog.accept()
            }
        ]
        onClosed: remoteWindow.focusDesktop()
        onAccepted: {
            if (deviceId) remoteWindow.closeConnection(connectionModel.indexOf(deviceId))
            else {
                remoteWindow.closeApproved = true
                remoteWindow.close()
            }
        }
    }

    // Core resize logic — resize window to best fit the given remote desktop resolution
    // Can be called manually at any time (e.g. from toolbar "Fit Window" button)
    function resizeToFit(fw, fh) {
        if (fw <= 0 || fh <= 0) return

        var scr = remoteWindow.screen
        if (!scr) {
            console.warn("resizeToFit: screen not available")
            return false
        }

        // QML Screen does not expose per-screen availableGeometry. Use C++
        // QScreen::availableGeometry() for the actual current screen bounds.
        var nativeAvailable = ScreenGeometryProvider.availableGeometryForWindow(remoteWindow)
        var available = {
            x: nativeAvailable && nativeAvailable.valid ? nativeAvailable.x : scr.virtualX,
            y: nativeAvailable && nativeAvailable.valid ? nativeAvailable.y : scr.virtualY,
            width: nativeAvailable && nativeAvailable.valid ? nativeAvailable.width : scr.width,
            height: nativeAvailable && nativeAvailable.valid ? nativeAvailable.height : scr.height
        }
        var frameMargins = ScreenGeometryProvider.frameMarginsForWindow(remoteWindow)
        var frameLeft = frameMargins && frameMargins.valid ? Math.max(0, frameMargins.left) : 0
        var frameTop = frameMargins && frameMargins.valid ? Math.max(0, frameMargins.top) : 0
        var frameRight = frameMargins && frameMargins.valid ? Math.max(0, frameMargins.right) : 0
        var frameBottom = frameMargins && frameMargins.valid ? Math.max(0, frameMargins.bottom) : 0
        var frameExtraWidth = frameLeft + frameRight
        var frameExtraHeight = frameTop + frameBottom

        // Leave an additional outer margin so native window decorations,
        // including the title bar, remain reachable.
        var outerMargin = 16
        var maxWidth = Math.max(1, available.width - outerMargin * 2 - frameExtraWidth)
        var maxHeight = Math.max(1, available.height - outerMargin * 2 - frameExtraHeight)

        // A pinned tab bar uses the vertical layout and therefore reserves
        // space above video; the auto-hidden bar remains an overlay.
        var tabBarH = tabBarPinned
            ? (tabBar.height > 0 ? tabBar.height : tabBar.implicitHeight)
            : 0
        var contentMaxHeight = Math.max(1, maxHeight - tabBarH)

        // Calculate scale factor (never upscale)
        var scale = Math.min(maxWidth / fw, contentMaxHeight / fh, 1.0)

        var newWidth  = Math.round(fw * scale)
        var newHeight = Math.round(fh * scale) + tabBarH

        // Center the native window frame on screen, then convert to client position.
        var frameWidth = newWidth + frameExtraWidth
        var frameHeight = newHeight + frameExtraHeight
        var frameX = available.x + Math.round((available.width - frameWidth) / 2)
        var frameY = available.y + Math.round((available.height - frameHeight) / 2)
        var newX = frameX + frameLeft
        var newY = frameY + frameTop

        remoteWindow.width  = newWidth
        remoteWindow.height = newHeight
        remoteWindow.x = newX
        remoteWindow.y = newY

        console.log("Resized window to", newWidth + "x" + newHeight,
                     "for remote desktop", fw + "x" + fh,
                     "(scale:", scale.toFixed(3) + ")",
                     "screen:", scr.width + "x" + scr.height,
                     "available:", available.width + "x" + available.height)
        return true
    }

    // Auto-resize window to best fit the remote desktop resolution (called once on first frame)
    // Triggered from onStatsVersionChanged (at window level, not inside Repeater delegate)
    function autoResizeToFit(fw, fh) {
        if (fw <= 0 || fh <= 0) return
        if (hasAutoResized) return

        if (!remoteWindow.screen) {
            // Screen not ready — retry via Timer
            console.log("autoResizeToFit: screen not ready, scheduling retry")
            retryResizeTimer.pendingWidth = fw
            retryResizeTimer.pendingHeight = fh
            retryResizeTimer.retryCount = 0
            retryResizeTimer.start()
            return
        }

        // Mark AFTER screen check so retries work
        hasAutoResized = true
        resizeToFit(fw, fh)
    }

    // When frame dimensions change (statsVersion incremented), try auto-resize
    // Using Qt.callLater ensures execution on a clean call stack,
    // avoiding issues with nested signal handler / delegate destruction races.
    onStatsVersionChanged: {
        if (hasAutoResized) return
        if (connectionModel.count === 0) return

        var tabDeviceId = currentTabIndex >= 0 && currentTabIndex < connectionModel.count
                     ? connectionModel.deviceIdAt(currentTabIndex) : ""
        if (!tabDeviceId) return

        var s = getPerformanceStats(tabDeviceId)
        if (s && s.frameWidth > 0 && s.frameHeight > 0) {
            var w = s.frameWidth
            var h = s.frameHeight
            Qt.callLater(function() {
                autoResizeToFit(w, h)
            })
        }
    }

    // Update connection state
    function updateConnectionState(deviceId, state, ping) {
        // Update state in model (only emits dataChanged for the affected row)
        if (state !== "") {
            connectionModel.updateState(deviceId, state)
        }
        
        // Update ping in performance stats map (doesn't trigger model rebuild)
        if (ping !== undefined) {
            updatePerformanceStats(deviceId, undefined, undefined, undefined, ping)
        }
    }
    
    // In auto-hide mode the tab bar overlays video. Pinning it switches back to
    // a vertical layout, reserving a non-interactive strip above the video.
    StackLayout {
        id: desktopStack
        anchors.fill: parent
        anchors.topMargin: remoteWindow.tabBarPinned && !remoteWindow.detachedDeviceId ? tabBar.height : 0
        currentIndex: remoteWindow.currentTabIndex

        Repeater {
            id: desktopRepeater
            model: connectionModel

            Item {
                id: delegateItem
                required property int index
                required property string deviceId
                required property string name
                required property string state
                property alias remoteDesktopView: desktopView

                // Detect self-connection: remote deviceId matches local deviceId
                readonly property bool isSelfConnection: remoteWindow.localDeviceId !== "" && delegateItem.deviceId === remoteWindow.localDeviceId

                // Remote desktop video view (ONLY video, no overlay UI)
                RemoteDesktopView {
                    id: desktopView
                    anchors.fill: parent
                    deviceId: delegateItem.deviceId
                    clientManager: remoteWindow.clientManager
                    active: delegateItem.index === remoteWindow.currentTabIndex
                    inputEnabled: !delegateItem.isSelfConnection && remoteWindow.roleFor(deviceId) === "control"
                        && !(remoteWindow.diagnostics && remoteWindow.diagnostics.pending(deviceId))
                    localControlActive: sessionTools.menuOpen || tabBar.contextMenuOpen || groupMembers.visible
                        || interruptTransferDialog.visible || fileTransferDrawer.visible
                    groupArmed: remoteWindow.isGroupSource && remoteWindow.inputGroup.running
                        && desktopView.deviceId === remoteWindow.activeDeviceId
                    onGroupInput: function(type, event) {
                        if (groupArmed) remoteWindow.inputGroup.forward(remoteWindow, desktopView.deviceId, type, event)
                    }
                    onGroupControlLost: {
                        if (groupArmed && remoteWindow.inputGroup.running) remoteWindow.inputGroup.pause()
                    }
                    suppressRemoteCursor: remoteWindow.tabBarPointerActive
                    showMiniMap: remoteWindow.miniMapEnabled

                    onFilesDropped: function(urls) {
                        var devId = delegateItem.deviceId
                        if (!devId || !remoteWindow.clientManager) return
                        for (var i = 0; i < urls.length; i++)
                            remoteWindow.clientManager.startFileUpload(devId, urls[i])
                    }

                    // Monitor video size changes (frameRate and ping updated from PerformanceTracker)
                    onFrameWidthChanged: {
                        if (frameWidth > 0 && frameHeight > 0) {
                            var devId = delegateItem.deviceId
                            var stats = remoteWindow.getPerformanceStats(devId)
                            remoteWindow.updatePerformanceStats(devId, frameWidth, frameHeight, stats.frameRate, stats.ping)
                        }
                    }
                    onFrameHeightChanged: {
                        if (frameWidth > 0 && frameHeight > 0) {
                            var devId = delegateItem.deviceId
                            var stats = remoteWindow.getPerformanceStats(devId)
                            remoteWindow.updatePerformanceStats(devId, frameWidth, frameHeight, stats.frameRate, stats.ping)
                        }
                    }
                }
            }
        }
    }

    Rectangle {
        id: startup
        objectName: "quickdeskConnectionProgress"
        readonly property string device: remoteWindow.activeDeviceId
        visible: !!device && !!remoteWindow.diagnostics && remoteWindow.diagnostics.pending(device)
        anchors.centerIn: parent
        width: Math.min(parent.width - 32, 380)
        height: 64
        radius: 10
        color: "#ee20232a"
        z: 980
        RowLayout {
            anchors.fill: parent
            anchors.margins: 12
            Text {
                Layout.fillWidth: true
                elide: Text.ElideRight
                color: "white"
                text: remoteWindow.diagnostics ? remoteWindow.diagnostics.summary(startup.device) : ""
            }
            QDButton {
                text: qsTr("Cancel")
                buttonType: QDButton.Type.Secondary
                onClicked: remoteWindow.diagnostics.cancel(startup.device)
            }
        }
    }

    // A small, visible top-center hot zone reveals the otherwise hidden bar.
    Rectangle {
        id: tabBarRevealHotspot
        width: 48
        height: 10
        anchors.top: parent.top
        anchors.horizontalCenter: parent.horizontalCenter
        radius: height / 2
        color: "#99000000"
        border.width: 1
        border.color: "#80ffffff"
        visible: !remoteWindow.detachedDeviceId && !remoteWindow.tabBarPinned && !remoteWindow.tabBarExpanded
        z: 2001

        Text {
            anchors.centerIn: parent
            text: FluentIconGlyph.chevronDownGlyph
            font.family: "Segoe Fluent Icons"
            font.pixelSize: 8
            color: "#ffffffff"
        }

        HoverHandler {
            id: tabBarRevealHover
            onHoveredChanged: {
                if (hovered) {
                    remoteWindow.revealTabBar()
                } else {
                    remoteWindow.scheduleTabBarHide()
                }
            }
        }
    }

    // The navigation bar overlays video and only participates in pointer input
    // while it is shown.
    RemoteTabBar {
        id: tabBar
        anchors.left: parent.left
        anchors.right: parent.right
        y: remoteWindow.tabBarShown ? 0 : -height
        z: 2000
        visible: !remoteWindow.detachedDeviceId
        enabled: visible && remoteWindow.tabBarShown
        wallAvailable: remoteWindow.wallAvailable
        pinned: remoteWindow.tabBarPinned
        connectionModel: remoteWindow.connectionModel
        currentIndex: remoteWindow.currentTabIndex
        performanceStatsMap: remoteWindow.performanceStatsMap
        statsVersion: remoteWindow.statsVersion

        Behavior on y {
            NumberAnimation {
                duration: Theme.animationDurationMedium
                easing.type: Easing.OutCubic
            }
        }

        HoverHandler {
            id: tabBarHover
            onHoveredChanged: {
                if (hovered) {
                    remoteWindow.revealTabBar()
                } else {
                    remoteWindow.scheduleTabBarHide()
                }
            }
        }

        onTabClicked: function(index) {
            remoteWindow.currentTabIndex = index
            remoteWindow.focusDesktop()
        }

        onTabCloseRequested: function(index) {
            remoteWindow.requestTabClose(connectionModel.deviceIdAt(index))
        }

        onDetachRequested: function(deviceId) { remoteWindow.detachRequested(deviceId) }
        onAddToWallRequested: function(deviceId) { remoteWindow.addToWallRequested(deviceId) }
        onContextMenuOpenChanged: if (!contextMenuOpen) remoteWindow.scheduleTabBarHide()

        onPinToggled: remoteWindow.toggleTabBarPin()

        onNewTabRequested: {
            // TODO: Show quick connect dialog
            console.log("New tab requested")
        }
    }

    Timer {
        id: tabBarHideTimer
        interval: 700
        repeat: false
        onTriggered: {
            if (!remoteWindow.tabBarPinned
                    && !tabBar.contextMenuOpen
                    && !tabBarHover.hovered
                    && !tabBarRevealHotspot.hovered) {
                remoteWindow.tabBarExpanded = false
            }
        }
    }
        
    Item {
        anchors.fill: parent
        
        Shortcut {
            sequence: "Ctrl+Shift+R"
            enabled: !!remoteWindow.recorder && !!remoteWindow.activeDeviceId
            onActivated: remoteWindow.toggleSessionRecording()
        }

        QDButton {
            anchors.horizontalCenter: parent.horizontalCenter
            anchors.top: parent.top
            anchors.topMargin: Theme.spacingSmall
            z: 1001
            visible: !!remoteWindow.detachedDeviceId
            text: qsTr("Move Back to Tabs")
            onClicked: remoteWindow.dockRequested(remoteWindow.detachedDeviceId)
        }

        QDButton {
            objectName: "quickdeskRoleBadge"
            anchors.top: parent.top
            anchors.topMargin: remoteWindow.tabBarShown ? tabBar.height + 8 : 8
            anchors.horizontalCenter: parent.horizontalCenter
            z: 1001
            visible: !!remoteWindow.currentRole && !remoteWindow.controlsEnabled
            enabled: remoteWindow.currentRole === "view"
            text: remoteWindow.currentRole === "view"
                ? qsTr("View only · Request control") : remoteWindow.currentRole === "denied"
                ? qsTr("Permission unavailable") : qsTr("Confirming permissions…")
            onClicked: remoteWindow.changeSessionRole()
        }
        Shortcut {
            sequence: "F12"
            context: Qt.WindowShortcut
            autoRepeat: false
            enabled: remoteWindow.isGroupSource && remoteWindow.visibility !== Window.FullScreen
            onActivated: remoteWindow.stopGroupIfSource()
        }

        Rectangle {
            id: groupBar
            objectName: "quickdeskGroupBar"
            anchors.bottom: parent.bottom
            anchors.horizontalCenter: parent.horizontalCenter
            anchors.bottomMargin: Theme.spacingMedium
            z: 1002
            visible: remoteWindow.isGroupSource
            color: Theme.surface
            radius: Theme.radiusMedium
            readonly property var group: remoteWindow.inputGroup
            readonly property bool syncing: !!group && group.running
            readonly property bool fullscreen: remoteWindow.visibility === Window.FullScreen
            readonly property var sourceView: {
                if (!visible || desktopRepeater.count <= remoteWindow.currentTabIndex) return null
                var item = desktopRepeater.itemAt(remoteWindow.currentTabIndex)
                return item ? item.remoteDesktopView : null
            }
            readonly property bool videoReady: !!sourceView && sourceView.hasVideo
                && sourceView.deviceId === remoteWindow.activeDeviceId
            border.color: syncing ? Theme.primary : Theme.border
            width: Math.min(660, parent.width - 24)
            height: groupControls.implicitHeight + 16

            // Do not pass clicks or wheel events in the bar's gaps to the host.
            MouseArea {
                anchors.fill: parent
                acceptedButtons: Qt.AllButtons
                hoverEnabled: true
                onWheel: function(wheel) { wheel.accepted = true }
            }

            GridLayout {
                id: groupControls
                anchors.centerIn: parent
                width: parent.width - 16
                columns: width < 556 || groupBar.fullscreen ? 1 : 2
                columnSpacing: Theme.spacingMedium
                RowLayout {
                    Layout.fillWidth: true
                    QDText {
                        visible: !groupBar.fullscreen
                        text: !groupBar.videoReady ? qsTr("Waiting for Video") : groupBar.syncing ? qsTr("Syncing")
                            : groupBar.group && groupBar.group.paused ? qsTr("Paused") : qsTr("Ready")
                        color: groupBar.syncing ? Theme.success : Theme.textSecondary
                        font.weight: Font.DemiBold
                    }
                    QDText {
                        Layout.fillWidth: true
                        Layout.minimumWidth: 0
                        textFormat: Text.PlainText
                        elide: Text.ElideRight
                        text: groupBar.fullscreen ? qsTr("Exit fullscreen to start group control")
                            : groupBar.group && groupBar.group.source
                            ? qsTr("Source") + " · " + groupBar.group.source.name : ""
                        HoverHandler { id: groupLabelHover }
                        QDToolTip { visible: groupLabelHover.hovered && parent.truncated; text: parent.text }
                    }
                }
                GridLayout {
                    Layout.alignment: Qt.AlignHCenter
                    columns: groupBar.width < 386 ? 1 : 3
                    columnSpacing: Theme.spacingSmall
                    QDButton {
                        objectName: "quickdeskGroupMembers"
                        text: qsTr("Members (%1)").arg(groupBar.group ? groupBar.group.targets.length : 0)
                        buttonType: QDButton.Type.Secondary
                        focusPolicy: Qt.NoFocus
                        leftPadding: 8
                        rightPadding: 8
                        enabled: !groupBar.fullscreen
                        onClicked: {
                            groupBar.group.pause()
                            groupMembers.open()
                        }
                    }
                    QDButton {
                        objectName: "quickdeskGroupStartStop"
                        text: groupBar.syncing ? qsTr("Pause Sync")
                            : groupBar.group && groupBar.group.paused ? qsTr("Resume Sync") : qsTr("Start Sync")
                        enabled: remoteWindow.isGroupSource && remoteWindow.active && !groupBar.fullscreen
                            && (groupBar.syncing || groupBar.videoReady)
                        focusPolicy: Qt.NoFocus
                        leftPadding: 8
                        rightPadding: 8
                        onClicked: {
                            if (groupBar.syncing) groupBar.group.pause()
                            else groupBar.group.begin(remoteWindow, groupBar.sourceView)
                        }
                    }
                    QDButton {
                        objectName: "quickdeskGroupExit"
                        text: groupBar.fullscreen ? qsTr("Exit Group") : qsTr("Exit Group (F12)")
                        buttonType: QDButton.Type.Ghost
                        focusPolicy: Qt.NoFocus
                        leftPadding: 8
                        rightPadding: 8
                        onClicked: remoteWindow.stopGroupIfSource()
                    }
                }
            }
        }

        WorkspaceDialog {
            id: groupMembers
            title: qsTr("Group Members")
            dialogWidth: Math.min(480, remoteWindow.width - 24)
            dialogHeight: Math.min(360, remoteWindow.height - 24)
            function promote(deviceId) {
                // Closing the popup releases its delegates synchronously.
                close()
                remoteWindow.inputGroup.switchSource(deviceId)
            }
            body: [ListView {
                anchors.fill: parent
                clip: true
                ScrollBar.vertical: QDScrollBar {}
                model: groupMembers.visible && remoteWindow.isGroupSource ? remoteWindow.inputGroup.targets : []
                delegate: RowLayout {
                    required property var modelData
                    readonly property bool isSource: modelData.id === remoteWindow.activeDeviceId
                    width: ListView.view.width - Theme.spacingMedium
                    height: 48
                    QDText {
                        text: isSource ? qsTr("Source") : qsTr("Follower")
                        color: isSource ? Theme.primary : Theme.textSecondary
                    }
                    QDText {
                        Layout.fillWidth: true
                        Layout.minimumWidth: 0
                        textFormat: Text.PlainText
                        text: modelData.name + " · " + modelData.id
                        elide: Text.ElideMiddle
                    }
                    QDButton {
                        objectName: "quickdeskGroupSource-" + modelData.id
                        text: qsTr("Make Source")
                        visible: !isSource
                        buttonType: QDButton.Type.Secondary
                        onClicked: groupMembers.promote(modelData.id)
                    }
                }
            }]
            footer: [
                QDButton {
                    text: qsTr("Close")
                    onClicked: groupMembers.close()
                }
            ]
        }

        // Single floating button bound to current active connection
        FloatingToolButton {
            id: sessionTools
            objectName: "quickdeskSessionTools"
            recordingAvailable: !!remoteWindow.recorder && !!remoteWindow.activeDeviceId
            recording: remoteWindow.isRecording
            onRecordingToggleRequested: remoteWindow.toggleSessionRecording()
            workspaceActionVisible: !!remoteWindow.activeDeviceId
            workspaceActionEnabled: {
                if (remoteWindow.trustConfirmationOpen) return false
                if (remoteWindow.detachedDeviceId) return true
                var manager = remoteWindow.clientManager
                var id = remoteWindow.activeDeviceId
                return !!manager && (manager.connectedDeviceIds || []).includes(id)
                    && manager.getConnectionRtcState(id) === RtcStatus.Connected
            }
            workspaceDetached: !!remoteWindow.detachedDeviceId
            onWorkspaceActionRequested: {
                if (remoteWindow.detachedDeviceId) remoteWindow.dockRequested(remoteWindow.detachedDeviceId)
                else remoteWindow.detachRequested(remoteWindow.activeDeviceId)
            }
            fullscreen: remoteWindow.visibility === Window.FullScreen
            onToggleFullscreenRequested: remoteWindow.toggleFullscreen()
            x: parent.width - width - Theme.spacingXLarge
            y: Theme.spacingXLarge + (remoteWindow.tabBarShown ? tabBar.height : 0)
            z: 1000
            visible: remoteWindow.tabCount > 0
            
            deviceId: remoteWindow.activeDeviceId
            clientManager: remoteWindow.clientManager
            readOnlySession: !remoteWindow.controlsEnabled
            onToggleRoleRequested: remoteWindow.changeSessionRole()
            onMediaChosen: (name, value) => {
                if (!deviceId) return
                remoteWindow.mediaInWindow[deviceId] = Object.assign({}, remoteWindow.mediaFor(deviceId), {[name]: value})
                if (remoteWindow.mediaPreferences) remoteWindow.mediaPreferences.remember(deviceId, name, value)
            }
            miniMapEnabled: remoteWindow.miniMapEnabled
            supportsSendAttentionSequence: {
                if (!remoteWindow.controlsEnabled) return false
                var devId = remoteWindow.activeDeviceId
                var stats = devId ? remoteWindow.getPerformanceStats(devId) : null
                return stats ? (stats.supportsSendAttentionSequence || false) : false
            }
            supportsLockWorkstation: {
                if (!remoteWindow.controlsEnabled) return false
                var devId = remoteWindow.activeDeviceId
                var stats = devId ? remoteWindow.getPerformanceStats(devId) : null
                return stats ? (stats.supportsLockWorkstation || false) : false
            }
            supportsFileBrowser: remoteWindow.controlsEnabled && !!remoteWindow.activeFileBrowserTarget && !remoteWindow.trustConfirmationOpen
            onShowFileBrowserRequested: remoteWindow.openFileBrowser()
            supportsFileTransfer: {
                if (!remoteWindow.controlsEnabled) return false
                var devId = remoteWindow.activeDeviceId
                var stats = devId ? remoteWindow.getPerformanceStats(devId) : null
                return stats ? (stats.supportsFileTransfer || false) : false
            }
            supportsPrivacyScreen: {
                if (!remoteWindow.controlsEnabled) return false
                var devId = remoteWindow.activeDeviceId
                var stats = devId ? remoteWindow.getPerformanceStats(devId) : null
                return stats ? (stats.supportsPrivacyScreen || false) : false
            }
            supportsVirtualDisplay: {
                if (!remoteWindow.controlsEnabled) return false
                var devId = remoteWindow.activeDeviceId
                var stats = devId ? remoteWindow.getPerformanceStats(devId) : null
                return stats ? (stats.supportsVirtualDisplay || false) : false
            }
            virtualDisplays: {
                var devId = remoteWindow.activeDeviceId
                var _ = remoteWindow.virtualDisplayVersion
                return devId ? (remoteWindow.virtualDisplayMap[devId] || []) : []
            }
            emergencyStopActive: remoteWindow.emergencyStopActive
            displayList: {
                var devId = remoteWindow.activeDeviceId
                var _ = remoteWindow.displayListVersion  // force re-evaluate on change
                var info = devId ? remoteWindow.displayListMap[devId] : null
                return info ? info.displays : []
            }
            activeDisplayIndex: {
                var devId = remoteWindow.activeDeviceId
                var _ = remoteWindow.displayListVersion
                var info = devId ? remoteWindow.displayListMap[devId] : null
                return info ? info.activeIndex : -1
            }
            videoInfo: {
                var devId = remoteWindow.activeDeviceId
                return devId ? remoteWindow.getPerformanceStats(devId) : null
            }
            desktopView: {
                if (remoteWindow.currentTabIndex >= 0 &&
                    remoteWindow.currentTabIndex < desktopRepeater.count) {
                    var delegateItem = desktopRepeater.itemAt(remoteWindow.currentTabIndex)
                    return delegateItem ? delegateItem.remoteDesktopView : null
                }
                return null
            }
            
            onDisconnectRequested: function(deviceId) {
                console.log("FloatingToolButton disconnect requested for:", deviceId)
                var idx = connectionModel.indexOf(deviceId)
                if (idx >= 0) {
                    remoteWindow.requestTabClose(deviceId)
                }
            }

            onEmergencyStopRequested: {
                if (remoteWindow.emergencyStopActive) {
                    mainController.deactivateEmergencyStop()
                    remoteWindow.emergencyStopActive = false
                    toast.show(qsTr("Emergency stop deactivated"))
                } else {
                    mainController.activateEmergencyStop("user_manual")
                    remoteWindow.emergencyStopActive = true
                    toast.show(qsTr("Emergency stop activated - all AI operations halted"))
                }
            }
            
            onFitToRemoteDesktopRequested: {
                // Get current tab's frame dimensions and resize window
                var devId = remoteWindow.activeDeviceId
                if (!devId) return

                var s = remoteWindow.getPerformanceStats(devId)
                if (s && s.frameWidth > 0 && s.frameHeight > 0) {
                    remoteWindow.resizeToFit(s.frameWidth, s.frameHeight)
                }
            }
            
            onToggleVideoStats: {
                remoteWindow.showVideoStats = !remoteWindow.showVideoStats
            }

            onMiniMapEnabledRequested: function(enabled) {
                tabBarConfig.remoteDesktopMiniMapVisible = enabled
            }
            
            onShowToast: function(message, toastType) {
                toast.show(message, toastType)
            }

            activeTransferCount: remoteWindow.activeTransferCount

            onUploadFileRequested: {
                // Keep the destination stable while the native dialog is open.
                fileDialog.targetDeviceId = remoteWindow.activeDeviceId
                if (fileDialog.targetDeviceId) fileDialog.open()
            }

            onDownloadFileRequested: {
                var devId = remoteWindow.activeDeviceId
                if (devId && remoteWindow.clientManager) {
                    remoteWindow.clientManager.startFileDownload(devId)
                }
            }

            onShowTransferPanelRequested: {
                fileTransferDrawer.open()
            }
        }
        
        // Video Stats Overlay — semi-transparent panel with detailed stats
        VideoStatsOverlay {
            id: videoStatsOverlay
            anchors.left: parent.left
            anchors.top: parent.top
            anchors.margins: Theme.spacingMedium
            z: 999
            visible: remoteWindow.showVideoStats && remoteWindow.tabCount > 0
            
            stats: {
                // Force re-evaluation when statsVersion changes
                var _version = remoteWindow.statsVersion
                var devId = remoteWindow.activeDeviceId
                return devId ? remoteWindow.getPerformanceStats(devId) : null
            }
        }
    }
    
    // Monitor connection state changes
    Connections {
        target: remoteWindow.clientManager
        
        function onConnectionStateChanged(deviceId, state, hostInfo) {
            console.log("Remote window: connection state changed:", deviceId, state)

            if (!remoteWindow || !remoteWindow.closingConnections) return

            // Skip if this connection is already being closed
            if (remoteWindow.closingConnections[deviceId]) {
                return
            }
            
            // Update connection state
            remoteWindow.updateConnectionState(deviceId, state, 0)
            
            // Auto-close tab when connection is disconnected or failed
            // needDisconnect=false: the connection is already gone, just remove the tab
            if (state === "disconnected" || state === "failed") {
                if (connectionModel.indexOf(deviceId) < 0) return
                var deviceIdCopy = deviceId
                Qt.callLater(function() {
                    var idx = connectionModel.indexOf(deviceIdCopy)
                    if (idx >= 0) {
                        console.log("Auto-closing tab for", state, "connection:", deviceIdCopy, "at index:", idx)
                        remoteWindow.closeConnection(idx, false)
                    }
                })
            }
        }
    }
    
    // Fallback: clean up tab when connection is removed from ClientManager
    // This catches cases where connectionStateChanged might not fire (e.g. disconnectAll, process crash)
    Connections {
        target: remoteWindow.clientManager
        
        function onConnectionRemoved(deviceId) {
            if (!remoteWindow || !remoteWindow.closingConnections) return
            if (remoteWindow.closingConnections[deviceId]) {
                return
            }
            
            if (connectionModel.indexOf(deviceId) < 0) return
            var deviceIdCopy = deviceId
            Qt.callLater(function() {
                var idx = connectionModel.indexOf(deviceIdCopy)
                if (idx >= 0) {
                    console.log("Fallback: removing orphan tab for removed connection:", deviceIdCopy)
                    remoteWindow.closeConnection(idx, false)
                }
            })
        }
    }
    
    // Monitor performance stats updates (detailed stats from C++ PerformanceTracker)
    Connections {
        target: remoteWindow.clientManager
        
        function onPerformanceStatsUpdated(deviceId, detailedStats) {
            var totalLatencyMs = detailedStats.totalLatencyMs || 0
            var frameRate = detailedStats.frameRate || 0
            
            // Update connection latency value (for tab bar display)
            remoteWindow.updateConnectionState(deviceId, "", totalLatencyMs)
            
            // Update frameRate and merge detailed stats
            var existing = remoteWindow.getPerformanceStats(deviceId)
            if (existing && existing.frameWidth > 0 && existing.frameHeight > 0) {
                remoteWindow.updatePerformanceStats(deviceId,
                    existing.frameWidth, existing.frameHeight, frameRate, totalLatencyMs)
            }
            
            // Merge detailed timing/codec stats into performanceStatsMap
            var current = remoteWindow.performanceStatsMap[deviceId]
            if (current) {
                var newStatsMap = Object.assign({}, remoteWindow.performanceStatsMap)
                newStatsMap[deviceId] = Object.assign({}, current, {
                    captureMs:         detailedStats.captureMs || 0,
                    encodeMs:          detailedStats.encodeMs || 0,
                    networkDelayMs:    detailedStats.networkDelayMs || 0,
                    decodeMs:          detailedStats.decodeMs || 0,
                    paintMs:           detailedStats.paintMs || 0,
                    totalLatencyMs:    totalLatencyMs,
                    inputRoundtripMs:  detailedStats.inputRoundtripMs || 0,
                    filePacingMs:      detailedStats.filePacingMs || 0,
                    bandwidthKbps:     detailedStats.bandwidthKbps || 0,
                    packetRate:        detailedStats.packetRate || 0,
                    codec:             detailedStats.codec || "",
                    frameQuality:      detailedStats.frameQuality !== undefined ? detailedStats.frameQuality : -1,
                    encodedRectWidth:  detailedStats.encodedRectWidth || 0,
                    encodedRectHeight: detailedStats.encodedRectHeight || 0
                })
                remoteWindow.performanceStatsMap = newStatsMap
            }
        }
    }

    // Monitor host capabilities negotiation
    Connections {
        target: remoteWindow.clientManager

        function onHostCapabilitiesChanged(deviceId, supportsSendAttentionSequence, supportsLockWorkstation, supportsFileTransfer, supportsPrivacyScreen, supportsVirtualDisplay) {
            var current = remoteWindow.performanceStatsMap[deviceId] || {}
            var newStatsMap = Object.assign({}, remoteWindow.performanceStatsMap)
            newStatsMap[deviceId] = Object.assign({}, current, {
                supportsSendAttentionSequence: supportsSendAttentionSequence,
                supportsLockWorkstation: supportsLockWorkstation,
                supportsFileTransfer: supportsFileTransfer,
                supportsPrivacyScreen: supportsPrivacyScreen,
                supportsVirtualDisplay: supportsVirtualDisplay
            })
            remoteWindow.performanceStatsMap = newStatsMap
        }
    }

    // Monitor virtual display state changes
    Connections {
        target: remoteWindow.clientManager

        function onVirtualDisplayStateChanged(deviceId, state) {
            var type = state.type || ""
            if (type === "created" || type === "removed" || type === "removedAll") {
                // Re-query to get the latest list
                remoteWindow.clientManager.queryVirtualDisplays(deviceId)
            } else if (type === "state") {
                var displays = state.displays || []
                var newMap = Object.assign({}, remoteWindow.virtualDisplayMap)
                newMap[deviceId] = displays
                remoteWindow.virtualDisplayMap = newMap
                remoteWindow.virtualDisplayVersion++
            } else if (type === "error") {
                console.warn("Virtual display error:", state.message)
            }
        }
    }

    // Monitor display list changes (multi-monitor)
    Connections {
        target: remoteWindow.clientManager

        function onDisplayListChanged(deviceId, displays, activeDisplayIndex) {
            var newMap = Object.assign({}, remoteWindow.displayListMap)
            newMap[deviceId] = {
                displays: displays,
                activeIndex: activeDisplayIndex
            }
            remoteWindow.displayListMap = newMap
            remoteWindow.displayListVersion++
            console.log("Display list updated for", deviceId,
                        ": displays=", displays.length,
                        ", active=", activeDisplayIndex)
        }
    }

    // Monitor ICE route changes
    Connections {
        target: remoteWindow.clientManager

        function onRouteChanged(deviceId, routeInfo) {
            var current = remoteWindow.performanceStatsMap[deviceId]
            if (current) {
                var newStatsMap = Object.assign({}, remoteWindow.performanceStatsMap)
                newStatsMap[deviceId] = Object.assign({}, current, {
                    routeType: routeInfo.routeType || "",
                    transportProtocol: routeInfo.transportProtocol || "",
                    localCandidateType: routeInfo.localCandidateType || "",
                    remoteCandidateType: routeInfo.remoteCandidateType || "",
                    localAddress: routeInfo.localAddress || "",
                    remoteAddress: routeInfo.remoteAddress || "",
                    localCandidates: routeInfo.localCandidates || [],
                    remoteCandidates: routeInfo.remoteCandidates || []
                })
                remoteWindow.performanceStatsMap = newStatsMap
            }
        }
    }

    // All entry points submit to the C++ queue; QML never guesses transfer identity.
    FileDialog {
        id: fileDialog
        property string targetDeviceId: ""
        title: qsTr("Select Files to Upload")
        fileMode: FileDialog.OpenFiles
        onAccepted: {
            var devId = targetDeviceId
            targetDeviceId = ""
            if (devId && remoteWindow.clientManager) {
                for (var i = 0; i < selectedFiles.length; i++)
                    remoteWindow.clientManager.startFileUpload(devId, selectedFiles[i])
            }
        }
        onRejected: targetDeviceId = ""
    }

    ListModel {
        id: transferModel
    }

    // Dismissal/deletion are local presentation choices, not transport state.
    property var clearedTransferTasks: ({})
    property var deletedTransferTasks: ({})
    property bool transferViewReady: false

    function transferIsActive(status) {
        return status === "queued" || status === "uploading" || status === "downloading"
            || status === "cancelling" || status === "uncertain"
    }

    property int activeTransferCount: {
        var count = 0
        for (var i = 0; i < transferModel.count; i++) {
            if (transferIsActive(transferModel.get(i).status)) count++
        }
        return count
    }

    function findTransferTask(taskId) {
        for (var i = 0; i < transferModel.count; i++) {
            if (transferModel.get(i).taskId === taskId) return i
        }
        return -1
    }

    function syncTransferTasks() {
        if (!transferViewReady) return
        var tasks = clientManager ? clientManager.fileTransferTasks : []
        var present = ({})
        for (var i = 0; i < tasks.length; i++) {
            var source = tasks[i]
            var id = source.taskId
            if (!id || clearedTransferTasks[id] || (detachedDeviceId && source.deviceId !== detachedDeviceId)) continue
            present[id] = true
            var item = {
                taskId: id, transferId: source.transferId || "",
                deviceId: source.deviceId || "", filename: source.filename || "",
                direction: source.direction || "upload", progress: source.progress || 0,
                status: deletedTransferTasks[id] ? "deleted" : source.status,
                errorMessage: deletedTransferTasks[id] ? qsTr("File deleted") : (source.errorMessage || ""),
                savePath: source.savePath || ""
            }
            var index = findTransferTask(id)
            if (index < 0) transferModel.append(item)
            else transferModel.set(index, item)
        }
        for (var j = transferModel.count - 1; j >= 0; j--) {
            if (!present[transferModel.get(j).taskId]) transferModel.remove(j)
        }
        // These updates are shared by wall batches, drag/drop, and clipboard
        // jobs. Keep the badge current without covering the remote desktop.
        // The user can open the transfer drawer from the session tools.
    }

    Component.onCompleted: {
        transferViewReady = true
        syncTransferTasks()
        refreshFileBrowserTarget()
    }
    onClientManagerChanged: {
        syncTransferTasks()
        refreshFileBrowserTarget()
    }

    Connections {
        target: remoteWindow.clientManager
        ignoreUnknownSignals: true
        function onFileBrowserAvailabilityChanged() { remoteWindow.refreshFileBrowserTarget() }
    }

    FileBrowserWindow {
        id: fileBrowser
        property string targetDeviceId: ""
        transientParent: remoteWindow
        connectionToken: ""
        clientManager: remoteWindow.clientManager
    }

    Connections {
        target: remoteWindow.clientManager
        function onFileTransferTasksChanged() {
            remoteWindow.syncTransferTasks()
        }
        function onFileTransferNotice(deviceId, message) {
            toast.show(deviceId ? deviceId + ": " + message : message, QDToast.Type.Error)
        }
    }

    // File Transfer Drawer (right side panel)
    QDDrawer {
        id: fileTransferDrawer
        objectName: "quickdeskFileTransferDrawer"
        edge: Qt.RightEdge
        width: 360
        title: qsTr("File Transfers") + (remoteWindow.activeTransferCount > 0
            ? " (" + remoteWindow.activeTransferCount + ")" : "")

        ColumnLayout {
            anchors.fill: parent
            spacing: 0

            ColumnLayout {
                visible: sessionTools.supportsFileTransfer && !!remoteWindow.clientManager
                    && remoteWindow.clientManager.transferPriorityAvailable === true
                Layout.fillWidth: true
                Layout.margins: Theme.spacingMedium
                spacing: Theme.spacingSmall
                RowLayout {
                    Layout.fillWidth: true
                    Text {
                        text: qsTr("Priority")
                        color: remoteWindow.palette.text
                    }
                    QDComboBox {
                        id: transferPriority
                        objectName: "quickdeskTransferPriority"
                        Layout.fillWidth: true
                        readonly property var modes: ["auto", "control", "transfer"]
                        readonly property string device: remoteWindow.activeDeviceId
                        model: [qsTr("Automatic"), qsTr("Remote control first"), qsTr("File transfer first")]
                        function sync() {
                            var manager = remoteWindow.clientManager
                            currentIndex = manager && manager.transferPriority && device
                                ? Math.max(0, modes.indexOf(manager.transferPriority(device))) : 0
                        }
                        onDeviceChanged: { popup.close(); sync() }
                        Component.onCompleted: sync()
                        onActivated: index => {
                            if (!remoteWindow.controlsEnabled || !device ||
                                !remoteWindow.clientManager.setTransferPriority(device, modes[index])) {
                                sync()
                                toast.show(qsTr("Priority unavailable for this session"), QDToast.Type.Warning)
                            } else if (remoteWindow.mediaPreferences)
                                remoteWindow.mediaPreferences.remember(device, "priority", modes[index])
                        }
                        Connections {
                            target: remoteWindow.clientManager
                            ignoreUnknownSignals: true
                            function onTransferPriorityChanged(id, mode) {
                                if (id === transferPriority.device) transferPriority.sync()
                            }
                        }
                    }
                }
                Text {
                    Layout.fillWidth: true
                    wrapMode: Text.WordWrap
                    color: remoteWindow.palette.text
                    opacity: 0.78
                    readonly property var stats: remoteWindow.getPerformanceStats(remoteWindow.activeDeviceId)
                    readonly property int pacingMs: stats ? (stats.filePacingMs || 0) : 0
                    text: pacingMs > 0 ? qsTr("Transfers paced at %1 ms per block").arg(pacingMs)
                        : transferPriority.currentIndex === 2 ? qsTr("Faster transfers can increase input delay.")
                        : qsTr("Transfers slow down during interaction or congestion.")
                }
            }

            // Empty state
            QDEmptyState {
                visible: transferModel.count === 0
                Layout.fillWidth: true
                Layout.fillHeight: true
                iconSource: FluentIconGlyph.sortGlyph
                title: qsTr("No Transfers")
                description: qsTr("Use the menu to upload or download files")
            }

            // Transfer list
            ListView {
                id: transferListView
                Layout.fillWidth: true
                Layout.fillHeight: true
                visible: transferModel.count > 0
                model: transferModel
                clip: true
                spacing: 2

                delegate: Rectangle {
                    width: transferListView.width
                    height: transferItemLayout.implicitHeight + Theme.spacingMedium * 2
                    color: delegateHover.hovered ? Theme.surfaceHover : "transparent"
                    radius: Theme.radiusSmall

                    HoverHandler { id: delegateHover }

                    ColumnLayout {
                        id: transferItemLayout
                        anchors.fill: parent
                        anchors.margins: Theme.spacingMedium
                        spacing: Theme.spacingSmall

                        RowLayout {
                            Layout.fillWidth: true
                            spacing: Theme.spacingSmall

                            // Direction icon (upload/download)
                            Text {
                                text: model.direction === "download"
                                    ? FluentIconGlyph.downloadGlyph
                                    : FluentIconGlyph.uploadGlyph
                                font.family: "Segoe Fluent Icons"
                                font.pixelSize: Theme.iconSizeMedium
                                color: {
                                    if (model.status === "complete") return Theme.success
                                    if (model.status === "error" || model.status === "cancelled") return Theme.error
                                    return Theme.primary
                                }
                            }

                            // Filename
                            Text {
                                Layout.fillWidth: true
                                text: model.filename
                                textFormat: Text.PlainText
                                font.family: Theme.fontFamily
                                font.pixelSize: Theme.fontSizeMedium
                                color: Theme.text
                                elide: Text.ElideMiddle
                            }

                            // Status / action
                            Text {
                                visible: remoteWindow.transferIsActive(model.status)
                                text: model.status === "queued" ? qsTr("Queued")
                                    : model.status === "cancelling" ? qsTr("Cancelling")
                                    : model.status === "uncertain" ? qsTr("Waiting")
                                    : Math.round(model.progress * 100) + "%"
                                font.family: Theme.fontFamily
                                font.pixelSize: Theme.fontSizeSmall
                                color: Theme.textSecondary
                            }

                            // Cancel uses our stable local task ID, including before a wire ID exists.
                            QDIconButton {
                                visible: model.status === "queued" || model.status === "uploading" || model.status === "downloading"
                                iconSource: FluentIconGlyph.cancelGlyph
                                buttonSize: QDIconButton.Size.Small
                                buttonStyle: QDIconButton.Style.Transparent
                                onClicked: {
                                    if (remoteWindow.clientManager)
                                        remoteWindow.clientManager.cancelFileTask(model.taskId)
                                }
                            }

                            // Completed download actions
                            Row {
                                visible: model.status === "complete" && model.direction === "download" && model.savePath !== ""
                                spacing: 2

                                QDIconButton {
                                    iconSource: FluentIconGlyph.copyGlyph
                                    buttonSize: QDIconButton.Size.Small
                                    buttonStyle: QDIconButton.Style.Transparent
                                    ToolTip.visible: hovered
                                    ToolTip.text: qsTr("Copy Downloaded File")
                                    onClicked: {
                                        if (remoteWindow.clientManager.copyDownloadedFile(model.taskId))
                                            toast.show(qsTr("File copied to clipboard"), QDToast.Type.Success)
                                    }
                                }

                                QDIconButton {
                                    iconSource: FluentIconGlyph.openFileGlyph
                                    buttonSize: QDIconButton.Size.Small
                                    buttonStyle: QDIconButton.Style.Transparent
                                    ToolTip.visible: hovered
                                    ToolTip.text: qsTr("Open File")
                                    onClicked: remoteWindow.clientManager.openDownloadedFile(model.savePath)
                                }

                                QDIconButton {
                                    iconSource: FluentIconGlyph.folderOpenGlyph
                                    buttonSize: QDIconButton.Size.Small
                                    buttonStyle: QDIconButton.Style.Transparent
                                    ToolTip.visible: hovered
                                    ToolTip.text: qsTr("Open Folder")
                                    onClicked: remoteWindow.clientManager.openContainingFolder(model.savePath)
                                }

                                QDIconButton {
                                    iconSource: FluentIconGlyph.deleteGlyph
                                    buttonSize: QDIconButton.Size.Small
                                    buttonStyle: QDIconButton.Style.Transparent
                                    ToolTip.visible: hovered
                                    ToolTip.text: qsTr("Delete File")
                                    onClicked: {
                                        if (remoteWindow.clientManager.deleteDownloadedFile(model.savePath)) {
                                            remoteWindow.deletedTransferTasks[model.taskId] = true
                                            remoteWindow.syncTransferTasks()
                                        }
                                    }
                                }
                            }

                            // Upload complete icon
                            Text {
                                visible: model.status === "complete" && (model.direction === "upload" || model.savePath === "")
                                text: FluentIconGlyph.checkMarkGlyph
                                font.family: "Segoe Fluent Icons"
                                font.pixelSize: 14
                                color: Theme.success
                            }

                            // Error icon
                            Text {
                                visible: model.status === "error" || model.status === "cancelled" || model.status === "deleted"
                                text: model.status === "deleted" ? FluentIconGlyph.deleteGlyph : FluentIconGlyph.errorGlyph
                                font.family: "Segoe Fluent Icons"
                                font.pixelSize: 14
                                color: model.status === "deleted" ? Theme.textSecondary : Theme.error
                            }
                        }

                        Text {
                            Layout.fillWidth: true
                            text: qsTr("Device: %1").arg(model.deviceId)
                            textFormat: Text.PlainText
                            font.family: Theme.fontFamily
                            font.pixelSize: Theme.fontSizeSmall
                            color: Theme.textSecondary
                            elide: Text.ElideMiddle
                        }

                        // Progress bar (for uploading or downloading)
                        QDProgressBar {
                            visible: model.status === "uploading" || model.status === "downloading"
                            Layout.fillWidth: true
                            value: model.progress
                            from: 0
                            to: 1
                        }

                        // Status message
                        Text {
                            visible: model.errorMessage !== "" || model.status === "uncertain"
                            Layout.fillWidth: true
                            text: model.errorMessage || qsTr("Transfer state is uncertain. Reconnect before starting another transfer.")
                            font.family: Theme.fontFamily
                            font.pixelSize: Theme.fontSizeSmall
                            color: model.status === "deleted" ? Theme.textSecondary : Theme.error
                            wrapMode: Text.Wrap
                            textFormat: Text.PlainText
                        }
                    }
                }
            }

            // Clear completed button
            Rectangle {
                visible: transferModel.count > 0
                Layout.fillWidth: true
                Layout.preferredHeight: 48
                color: Theme.surfaceVariant

                QDButton {
                    anchors.centerIn: parent
                    text: qsTr("Clear Completed")
                    onClicked: {
                        for (var i = transferModel.count - 1; i >= 0; i--) {
                            var s = transferModel.get(i).status
                            if (!remoteWindow.transferIsActive(s)) {
                                remoteWindow.clearedTransferTasks[transferModel.get(i).taskId] = true
                                transferModel.remove(i)
                            }
                        }
                        // Existing tabbed UI retains app-wide clearing. Detaching a
                        // device must not let its window clear other devices' history.
                        if (remoteWindow.clientManager && !remoteWindow.detachedDeviceId)
                            remoteWindow.clientManager.clearCompletedFileTasks()
                    }
                }
            }
        }
    }

    // Trust confirmation dialog
    TrustConfirmationDialog {
        id: trustDialog
        onApproved: function(confirmationId, reason) {
            mainController.resolveConfirmation(confirmationId, true, reason)
        }
        onRejected: function(confirmationId, reason) {
            mainController.resolveConfirmation(confirmationId, false, reason)
        }
    }

    function presentTrustConfirmation(confirmationId, deviceId, toolName,
                                      argumentsJson, riskLevel, reasons, timeoutSecs) {
        var parsedArgs = {}
        try { parsedArgs = JSON.parse(argumentsJson) } catch (error) {}
        trustDialog.showConfirmation(confirmationId, deviceId, toolName,
                                     parsedArgs, riskLevel, reasons, timeoutSecs)
    }

    Connections {
        target: mainController
        function onTrustEmergencyStopActivated(reason) {
            remoteWindow.emergencyStopActive = true
            toast.show(qsTr("Emergency stop activated: ") + reason)
        }
        function onTrustEmergencyStopDeactivated() {
            remoteWindow.emergencyStopActive = false
            toast.show(qsTr("Emergency stop deactivated"))
        }
    }

    // Toast for notifications
    QDToast {
        id: toast
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.bottom: parent.bottom
        anchors.bottomMargin: 50
        z: 9999
    }
}
