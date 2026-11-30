// Copyright 2026 QuickDesk Authors
import QtQuick
import QtMultimedia
import QuickDesk 1.0

Rectangle {
    id: tile
    objectName: "quickdeskWallPreview"
    color: "#151515"
    clip: true
    required property string deviceId
    required property var clientManager
    required property bool previewActive
    property string sessionState: "offline"
    property bool receivedFrame: false
    readonly property bool sessionExists: !!clientManager && clientManager.connectedDeviceIds.indexOf(deviceId) >= 0
    readonly property bool live: sessionState === "connected" && receivedFrame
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
    Component.onCompleted: {
        refreshState()
        if (tile.sessionState === "connected") frames.pushFrame()
    }
    onPreviewActiveChanged: {
        if (previewActive && sessionState === "connected") frames.pushFrame()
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
        sharedMemoryManager: tile.clientManager ? tile.clientManager.sharedMemoryManager : null
        active: tile.previewActive
        onFrameReceived: tile.receivedFrame = true
    }

    Timer {
        id: refreshLimit
        interval: 200
    }

    Connections {
        target: tile.clientManager
        function onVideoFrameReady(deviceId, frameIndex) {
            if (deviceId !== tile.deviceId || tile.sessionState !== "connected"
                    || !tile.previewActive || refreshLimit.running) return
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

    Text {
        anchors.centerIn: parent
        visible: !tile.live
        color: "white"
        text: {
            if (tile.sessionState === "connected") return qsTr("Waiting for Video")
            if (tile.sessionState === "failed") return qsTr("Connection Failed")
            if (tile.sessionState === "reconnecting") return qsTr("Reconnecting…")
            if (tile.sessionState === "connecting") return qsTr("Connecting…")
            return qsTr("Offline")
        }
    }

    TapHandler {
        acceptedButtons: Qt.LeftButton
        onTapped: tile.selected()
        onDoubleTapped: if (tile.sessionExists) tile.openRequested()
    }
}
