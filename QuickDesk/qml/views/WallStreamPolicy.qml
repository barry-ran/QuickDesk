// Copyright 2026 QuickDesk Authors
import QtQuick
import QuickDesk 1.0

// Only wall-owned sessions accept target FPS requests. A control window owns
// the rate as soon as it takes over, even while its pixels remain in the grid.
QtObject {
    id: policy
    required property var clientManager
    property var sessions: ({})
    property var visibleDevices: []
    property var tileSizes: ({})
    property string focusedDevice: ""
    property int previewFps: 0
    property real bandwidthMbps: 0
    property real measuredKbps: -1

    // Mutable caches deliberately do not notify QML on every incoming frame.
    property var frameTimes: new Map()
    property var samples: new Map()
    property var applied: new Map()
    property real rateScale: 1
    property int underBudget: 0

    function frameTimeFor(id) {
        return policy.frameTimes.get(id) || 0
    }

    function adjustedFps(id) {
        if (!id || !visibleDevices.includes(id)) return 1
        var focus = id === focusedDevice
        var count = visibleDevices.length
        var fps = previewFps
        if (fps <= 0) {
            var size = tileSizes[id]
            var pixels = size ? size.width * size.height : 0
            var bySize = !pixels ? 10 : pixels < 32000 ? 3 : pixels < 80000 ? 5 : pixels < 200000 ? 8 : 10
            var byCount = count > 16 ? 2 : count > 9 ? 3 : count > 4 ? 4 : count > 2 ? 6 : 10
            fps = focus ? 24 : Math.min(bySize, byCount)
        }
        // Protect the large view first when other tiles can absorb a reduction.
        var scale = focus && count > 1 ? Math.min(1, rateScale * 2) : rateScale
        return Math.max(1, Math.round(Math.min(fps, 60) * scale))
    }

    function applyTargets() {
        if (!clientManager || !clientManager.setTargetFramerate) return
        for (var id of Object.keys(sessions)) {
            if (clientManager.getConnectionRtcState(id) !== RtcStatus.Connected) continue
            var fps = adjustedFps(id)
            if (applied.get(id) === fps) continue
            applied.set(id, fps)
            clientManager.setTargetFramerate(id, fps)
        }
    }

    // The protocol exposes a minimum bitrate only. Use observed video throughput
    // to adjust target FPS gradually. This is a soft budget, never a traffic cap.
    function evaluateBudget() {
        var now = Date.now()
        var count = 0
        var total = 0
        for (var id of Object.keys(sessions)) {
            var sample = samples.get(id)
            if (!sample || now - sample.at > 4000) continue
            total += sample.kbps
            count++
        }
        measuredKbps = count ? Math.round(total) : -1
        if (!count || bandwidthMbps <= 0) {
            rateScale = 1
            underBudget = 0
            return
        }
        // QuickDeskClient::UpdatePerformanceStats converts bytes/s using 1024.
        var budget = bandwidthMbps * 1024
        if (total > budget * 1.1) {
            underBudget = 0
            rateScale = Math.max(1 / 60, rateScale * Math.max(0.5, budget / total))
        } else if (total < budget * 0.75) {
            if (++underBudget >= 3) {
                rateScale = Math.min(1, rateScale * 1.25 + 0.05)
                underBudget = 0
            }
        } else underBudget = 0
    }

    // Continuous scrolling and batch admission must not postpone updates
    // indefinitely. At most one application runs per 200 ms window.
    function schedule() { if (!update.running) update.start() }
    property Timer update: Timer {
        interval: 200
        onTriggered: policy.applyTargets()
    }
    property Timer feedback: Timer {
        interval: 2000
        repeat: true
        running: Object.keys(policy.sessions).length > 0
        onTriggered: policy.evaluateBudget()
    }
    onSessionsChanged: {
        for (var id of applied.keys()) if (!sessions[id]) applied.delete(id)
        for (var key of samples.keys()) if (!sessions[key]) samples.delete(key)
        if (!samples.size) {
            measuredKbps = -1
            rateScale = 1
            underBudget = 0
        }
        schedule()
    }
    onVisibleDevicesChanged: schedule()
    onTileSizesChanged: schedule()
    onFocusedDeviceChanged: schedule()
    onPreviewFpsChanged: schedule()
    onRateScaleChanged: schedule()
    onBandwidthMbpsChanged: {
        rateScale = 1
        underBudget = 0
        evaluateBudget()
    }
    Component.onCompleted: schedule()

    function forget(id) {
        applied.delete(id)
        samples.delete(id)
        frameTimes.delete(id)
    }
    property Connections notifications: Connections {
        target: policy.clientManager
        ignoreUnknownSignals: true
        function onVideoFrameReady(deviceId, frameIndex) {
            policy.frameTimes.set(deviceId, Date.now())
        }
        function onPerformanceStatsUpdated(deviceId, stats) {
            if (!policy.sessions[deviceId] || !Number.isFinite(stats.bandwidthKbps)
                    || stats.bandwidthKbps < 0) return
            policy.samples.set(deviceId, {at: Date.now(), kbps: stats.bandwidthKbps})
        }
        function onConnectionStateChanged(deviceId, state, hostInfo) {
            if (state !== "connected") policy.forget(deviceId)
            else if (policy.sessions[deviceId]) policy.schedule()
        }
        function onConnectionRemoved(deviceId) { policy.forget(deviceId) }
    }
}
