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
    required property var clientManager
    required property bool previewActive
    property int actionHeight: 0
    property bool knownOffline: false
    property var displaySource: null
    property string statusOverride: ""
    property string sessionState: "offline"
    property bool receivedFrame: false
    readonly property bool sessionExists: !!clientManager && (clientManager.connectedDeviceIds || []).indexOf(deviceId) >= 0
    readonly property bool live: sessionState === "connected" && receivedFrame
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
        }
    }
    Component.onCompleted: {
        refreshState()
        if (tile.sessionState === "connected") frames.pushFrame()
    }
    onPreviewActiveChanged: {
        if (!previewActive) refreshLimit.dirty = false
        if (previewActive) Qt.callLater(function() {
            // Let the provider's active binding settle before pulling the latest frame.
            if (tile.previewActive && tile.sessionState === "connected") frames.pushFrame()
        })
    }

    VideoOutput {
        id: video
        anchors.fill: parent
        fillMode: VideoOutput.PreserveAspectFit
        visible: tile.live || tile.sessionState === "reconnecting"
        opacity: tile.live ? 1.0 : 0.28
    }

    // This view consumes pixels only. It has no input, drop, clipboard,
    // cursor, audio or focus-lifecycle wiring.
    VideoFrameProvider {
        id: frames
        deviceId: tile.deviceId
        videoSink: video.videoSink
        sharedMemoryManager: tile.clientManager ? (tile.clientManager.sharedMemoryManager || null) : null
        active: tile.previewActive
        onFrameReceived: tile.receivedFrame = true
    }

    Timer {
        id: refreshLimit
        interval: 200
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
        function onVideoFrameReady(deviceId, frameIndex) {
            if (deviceId !== tile.deviceId || tile.sessionState !== "connected"
                    || !tile.previewActive) return
            if (refreshLimit.running) {
                refreshLimit.dirty = true
                return
            }
            frames.onVideoFrameReady(frameIndex)
            refreshLimit.start()
        }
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

    QDText {
        anchors.centerIn: parent
        anchors.verticalCenterOffset: -tile.actionHeight / 2
        width: Math.max(0, parent.width - 16)
        horizontalAlignment: Text.AlignHCenter
        wrapMode: Text.WordWrap
        visible: !tile.live
        color: "white"
        text: {
            if (tile.statusOverride === "other-workspace") return qsTr("Session belongs to another workspace")
            if (tile.statusOverride === "queued") return qsTr("Queued")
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
        anchors.left: parent.left
        anchors.bottom: parent.bottom
        anchors.margins: 8
        width: sourceLabel.implicitWidth + 14
        height: sourceLabel.implicitHeight + 8
        radius: 4
        color: "#c0000000"
        visible: tile.sessionState === "connected" && !!tile.displaySource
        QDText {
            id: sourceLabel
            objectName: "quickdeskWallDisplaySource-" + tile.deviceId
            anchors.centerIn: parent
            color: "white"
            text: tile.displaySource
                ? qsTr("Current Display %1 / %2").arg(tile.displaySource.index + 1).arg(tile.displaySource.count)
                : ""
        }
    }

    TapHandler {
        acceptedButtons: Qt.LeftButton
        onPressedChanged: if (pressed) tile.previewPressed()
        onTapped: tile.selected()
        onDoubleTapped: tile.openRequested()
    }
}
