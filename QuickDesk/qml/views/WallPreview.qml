// Copyright 2026 QuickDesk Authors
import QtQuick
import QtMultimedia
import QuickDesk 1.0
import "../component"

Rectangle {
    id: tile
    objectName: "quickdeskWallPreview"
    color: "#151515"
    clip: true
    required property string deviceId
    property string frameDeviceId: deviceId
    required property var clientManager
    required property bool previewActive
    property bool interactionEnabled: true
    property bool focusedPreview: false
    property int visibleCount: 1
    property int previewFps: 0
    property var frameTimeFor: null
    property int actionHeight: 0
    property bool knownOffline: false
    property bool presenceUnknown: false
    property var displaySource: null
    property bool selectableDisplay: false
    property string healthState: ""
    property string recoveryState: ""
    onRecoveryStateChanged: if (recoveryState) invalidateFrame()
    readonly property string streamKey: displaySource
        ? String(displaySource.displays?.[displaySource.index]?.mediaStreamId || displaySource.index) : ""
    property bool initialized: false
    property bool switching: false
    readonly property bool fault: healthState === "stalled" || healthState === "unresponsive"
    signal chooseDisplay()
    onStreamKeyChanged: invalidateFrame()
    onFrameDeviceIdChanged: invalidateFrame()
    function invalidateFrame() {
        if (!initialized) return
        // Do not display the previous monitor under the new label.
        switching = true
        receivedFrame = false
        refreshLimit.stop()
        refreshLimit.dirty = false
        age.lastPresented = 0
        age.seconds = -1
        age.latest = 0
    }
    property string statusOverride: ""
    property string sessionState: "offline"
    property bool receivedFrame: false
    readonly property bool sessionExists: !!clientManager && (clientManager.connectedDeviceIds || []).indexOf(deviceId) >= 0
    readonly property int effectiveFps: !previewActive ? 0 : previewFps > 0
        ? Math.min(60, previewFps) : focusedPreview ? 24 : visibleCount > 16 ? 2
        : visibleCount > 9 ? 3 : visibleCount > 4 ? 4 : visibleCount > 2 ? 6 : 10
    readonly property real frameAspect: {
        var size = frames.frameSize
        return size && size.width > 0 && size.height > 0 ? size.width / size.height : 0
    }
    readonly property real lastFrameAt: age.lastPresented
    readonly property int frameAgeSeconds: age.seconds
    readonly property bool stale: sessionState === "connected" && receivedFrame
        && (frameAgeSeconds < 0 || frameAgeSeconds >= 5)
    readonly property bool live: sessionState === "connected" && receivedFrame && !stale && !fault
    signal previewPressed()
    signal selected()
    signal openRequested()

    function refreshState() {
        if (!sessionExists) {
            sessionState = "offline"
            return
        }
        var rtc = clientManager.getConnectionRtcState(deviceId)
        if (rtc === RtcStatus.Connected) sessionState = "connected"
        else if (rtc === RtcStatus.Failed) sessionState = "failed"
        else if (rtc === RtcStatus.Disconnected) sessionState = "offline"
        else sessionState = "connecting"
    }

    onSessionExistsChanged: refreshState()
    onSessionStateChanged: {
        if (sessionState !== "connected") {
            refreshLimit.stop()
            refreshLimit.dirty = false
            age.latest = 0
            if (sessionState !== "reconnecting") {
                receivedFrame = false
                age.lastPresented = 0
                age.seconds = -1
            }
        }
    }
    function pullVisibleFrame() {
        if (previewActive && sessionState === "connected") {
            age.refresh()
            frames.pushFrame()
        }
    }
    Component.onCompleted: {
        refreshState()
        initialized = true
        Qt.callLater(pullVisibleFrame)
    }
    onPreviewActiveChanged: {
        if (!previewActive) {
            refreshLimit.stop()
            refreshLimit.dirty = false
        }
        // Coalesce initial visibility and component creation into one read.
        if (previewActive) Qt.callLater(pullVisibleFrame)
    }

    VideoOutput {
        id: video
        anchors.fill: parent
        fillMode: VideoOutput.PreserveAspectFit
        visible: tile.live || tile.stale || (tile.fault && tile.receivedFrame) || tile.sessionState === "reconnecting"
        opacity: tile.live ? 1.0 : tile.stale ? 0.75 : 0.28
    }

    // This view consumes pixels only. It has no input, drop, clipboard,
    // cursor, audio or focus-lifecycle wiring.
    VideoFrameProvider {
        id: frames
        deviceId: tile.frameDeviceId
        videoSink: video.videoSink
        sharedMemoryManager: tile.clientManager ? (tile.clientManager.sharedMemoryManager || null) : null
        active: tile.previewActive && !!tile.frameDeviceId
        onFrameReceived: {
            if (tile.switching || tile.recoveryState) return
            // A shared-memory read can return an old frame after a page change.
            // Only actual video notifications advance its arrival time.
            age.lastPresented = Math.max(age.latest, tile.frameTimeFor ? tile.frameTimeFor(tile.frameDeviceId) : 0)
            age.refresh()
            tile.receivedFrame = true
        }
    }

    Timer {
        id: age
        property real latest: 0
        property real lastPresented: 0
        property int seconds: -1
        function refresh() {
            seconds = lastPresented ? Math.max(0, Math.floor((Date.now() - lastPresented) / 1000)) : -1
        }
        interval: 1000
        running: tile.previewActive && tile.receivedFrame && tile.sessionState === "connected"
        repeat: true
        onTriggered: refresh()
    }

    Timer {
        id: refreshLimit
        interval: Math.ceil(1000 / Math.max(1, tile.effectiveFps))
        property bool dirty: false
        onTriggered: {
            // Pull the final change of a burst even if the desktop is now static.
            if (!dirty || !tile.previewActive || tile.sessionState !== "connected") return
            dirty = false
            frames.pushFrame()
            restart()
        }
    }

    Connections {
        target: tile.clientManager
        enabled: tile.previewActive
        function onVideoFrameReady(deviceId, frameIndex) {
            if (deviceId !== tile.frameDeviceId || tile.sessionState !== "connected"
                    || !tile.previewActive) return
            if (tile.recoveryState) return
            tile.switching = false
            age.latest = Date.now()
            if (refreshLimit.running) {
                refreshLimit.dirty = true
                return
            }
            frames.onVideoFrameReady(frameIndex)
            refreshLimit.start()
        }
    }
    Connections {
        target: tile.clientManager
        function onConnectionStateChanged(deviceId, state, hostInfo) {
            if (deviceId !== tile.deviceId) return
            if (state === "connected" && tile.sessionState !== "connected") tile.receivedFrame = false
            tile.sessionState = state === "connecting" && tile.receivedFrame ? "reconnecting" : state
            if (tile.sessionState === "connected") frames.pushFrame()
        }
        function onConnectionRemoved(deviceId) {
            if (deviceId === tile.deviceId && tile.sessionState !== "failed") tile.sessionState = "offline"
        }
    }

    // Keep every pixel for the video in dense layouts. Only the large
    // inactive cards need a visual distinction between unreachable and idle.
    readonly property bool idleSurface: !statusOverride && !recoveryState && !receivedFrame
        && (sessionState === "offline" || sessionState === "disconnected")
    readonly property int statusOffset: idleSurface && width >= 164 && height >= 154 ? 4 + actionHeight / 2 : 0
    Item {
        id: displayIcon
        visible: tile.statusOffset > 0
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.bottom: statusText.top
        anchors.bottomMargin: 10
        width: 30
        height: 26
        readonly property color stroke: tile.knownOffline ? "#e1ad62" : "#8a99ae"
        Rectangle {
            width: 30; height: 21; radius: 4
            color: "transparent"
            border.color: displayIcon.stroke
            border.width: 2
        }
        Rectangle { x: 14; y: 21; width: 2; height: 4; color: displayIcon.stroke }
        Rectangle { x: 9; y: 24; width: 12; height: 2; radius: 1; color: displayIcon.stroke }
        Repeater {
            model: tile.knownOffline && displayIcon.visible ? 2 : 0
            Rectangle {
                required property int index
                x: 10; y: 9; width: 10; height: 2; radius: 1
                color: displayIcon.stroke
                rotation: index ? 45 : -45
            }
        }
    }
    QDText {
        id: statusText
        anchors.centerIn: parent
        anchors.verticalCenterOffset: -tile.actionHeight / 2 + tile.statusOffset
        width: Math.max(0, parent.width - 16)
        horizontalAlignment: Text.AlignHCenter
        wrapMode: Text.WordWrap
        visible: !tile.live && !tile.stale && !(tile.fault && tile.receivedFrame)
        color: tile.idleSurface ? "#c2cbd6" : "white"
        text: {
            if (tile.statusOverride === "other-workspace") return qsTr("Session belongs to another workspace")
            if (tile.recoveryState === "timeout") return qsTr("No fresh video. Refresh from the device menu.")
            if (tile.recoveryState === "frame") return qsTr("Waiting for new video…")
            if (tile.recoveryState) return qsTr("Resuming preview…")
            if (tile.statusOverride === "queued") return qsTr("Queued")
            if (tile.presenceUnknown && ["offline", "disconnected", "failed"].includes(tile.sessionState)
                    && !["verifying", "connecting"].includes(tile.statusOverride)) {
                return qsTr("Status unknown")
            }
            if (tile.statusOverride === "credentials") return qsTr("A valid access code is required")
            if (tile.statusOverride === "failed") return qsTr("Connection Failed")
            if (tile.statusOverride === "verifying") return qsTr("Verifying access…")
            if (tile.statusOverride === "connecting") return qsTr("Connecting…")
            if (tile.sessionState === "connected") return qsTr("Waiting for Video")
            if (tile.sessionState === "failed") return qsTr("Connection Failed")
            if (tile.sessionState === "reconnecting") return qsTr("Reconnecting…")
            if (tile.sessionState === "connecting") return qsTr("Connecting…")
            return tile.knownOffline ? qsTr("Offline") : qsTr("Not Connected")
        }
    }

    Rectangle {
        anchors.top: parent.top
        anchors.right: parent.right
        anchors.margins: 4
        width: Math.max(12, Math.min(parent.width - 8, ageLabel.implicitWidth + 12))
        height: ageLabel.implicitHeight + 6
        color: "#dd191610"
        radius: 4
        visible: tile.stale || tile.fault
        QDText {
            id: ageLabel
            anchors.centerIn: parent
            width: parent.width - 12
            horizontalAlignment: Text.AlignHCenter
            elide: Text.ElideRight
            type: QDText.Type.Caption
            color: "#ffda88"
            text: tile.healthState === "unresponsive" ? qsTr("Host heartbeat timed out")
                : tile.healthState === "stalled" ? qsTr("Video update stalled")
                : tile.healthState === "static" ? qsTr("Host responding · Last frame %1 s ago").arg(tile.frameAgeSeconds)
                : tile.frameAgeSeconds < 0 ? qsTr("Frame time unknown")
                : qsTr("Last frame %1 s ago").arg(tile.frameAgeSeconds)
        }
    }

    Rectangle {
        anchors.left: parent.left
        anchors.bottom: parent.bottom
        anchors.margins: 8
        width: Math.min(parent.width - 8, sourceLabel.implicitWidth + (tile.selectableDisplay ? 34 : 14))
        height: sourceLabel.implicitHeight + 8
        radius: 4
        color: "#c0000000"
        visible: tile.sessionState === "connected" && (tile.displaySource?.count || 0) > 1
        QDText {
            id: sourceLabel
            objectName: "quickdeskWallDisplaySource-" + tile.deviceId
            anchors.left: parent.left
            anchors.leftMargin: 7
            anchors.verticalCenter: parent.verticalCenter
            width: Math.max(0, parent.width - (tile.selectableDisplay ? 34 : 14))
            elide: Text.ElideRight
            color: "white"
            text: tile.displaySource
                ? qsTr("Current Display %1 / %2").arg(tile.displaySource.index + 1).arg(tile.displaySource.count)
                : ""
        }
        QDText {
            visible: tile.selectableDisplay
            anchors.right: parent.right
            anchors.rightMargin: 7
            anchors.verticalCenter: parent.verticalCenter
            text: FluentIconGlyph.chevronDownGlyph
            font.family: "Segoe Fluent Icons"
            color: "white"
        }
        MouseArea {
            anchors.fill: parent
            enabled: tile.selectableDisplay
            cursorShape: Qt.PointingHandCursor
            z: 2
            onPressed: tile.previewPressed()
            onClicked: tile.chooseDisplay()
        }
        z: 2
    }

    TapHandler {
        enabled: tile.interactionEnabled
        acceptedButtons: Qt.LeftButton
        onPressedChanged: if (pressed) tile.previewPressed()
        onTapped: tile.selected()
        onDoubleTapped: tile.openRequested()
    }
}
