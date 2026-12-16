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
    property string preset: "auto"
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
        if (preset === "text") fps = focus ? 12 : 5
        if (preset === "fluid") fps = focus ? 30 : (count > 9 ? 10 : 15)
        if (preset === "economy") fps = focus ? 10 : 3
        if (preset === "fleet") fps = focus ? 15 : 2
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

    property real pixelRatio: 1
    property var health: ({})
    readonly property bool helperReady: !!clientManager && !!clientManager.wallPreviewAvailable
    property int compatibleCount: 0
    property var acknowledgements: new Map()
    property var recovery: ({})
    property var waitingSince: new Map()

    // A late frame from the paused stream cannot satisfy a resume. Require
    // the current host acknowledgement, then a fresh local frame notification.
    function recover(id, state) {
        if ((recovery[id] || "") === state) return
        var copy = Object.assign({}, recovery)
        if (state) copy[id] = state
        else delete copy[id]
        if (state === "paused" || !state) waitingSince.delete(id)
        else if (!waitingSince.has(id)) waitingSince.set(id, Date.now())
        recovery = copy
    }

    function refreshPreview(id) {
        if (!sessions[id] || !visibleDevices.includes(id) || !clientManager.requestWallRefresh) return
        if (clientManager.requestWallRefresh(id)) {
            waitingSince.set(id, Date.now())
            recover(id, "frame")
        } else {
            applied.delete(id)
            schedule()
        }
    }

    function targetPlans() {
        var plans = []
        var total = 0
        var visibleCount = 0
        for (var id of Object.keys(sessions)) {
            if (clientManager.getConnectionRtcState(id) !== RtcStatus.Connected) continue
            var visible = visibleDevices.includes(id)
            var size = tileSizes[id] || {width: 320, height: 180}
            // Quantize bounds to avoid starting a fresh codec epoch for
            // every pixel of a splitter drag. Source aspect is preserved by host.
            var w = Math.max(64, Math.min(8192, Math.ceil(size.width * pixelRatio / 16) * 16))
            var h = Math.max(64, Math.min(8192, Math.ceil(size.height * pixelRatio / 16) * 16))
            var main = id === focusedDevice
            var cap = preset === "economy" ? (main ? 1280 : 480)
                : preset === "fleet" ? (main ? 1600 : 384)
                : preset === "fluid" ? (main ? 1920 : 960) : 8192
            var scale = Math.min(cap / Math.max(w,h), preset === "text" ? 1.25 : 1)
            w = Math.max(64, Math.floor(w * scale / 2) * 2)
            h = Math.max(64, Math.floor(h * scale / 2) * 2)
            var fps = adjustedFps(id)
            var row = samples.get(id)
            // Cap the allocation by useful pixel throughput. A quiet stream
            // keeps a small reserve and can grow again as soon as activity returns.
            var demand = Math.max(128000, Math.ceil(w*h*fps*(preset === "text" ? 1.2 : 0.85)))
            if (!main && row && row.quiet >= 3 && Date.now() - row.at < 4000)
                demand = Math.min(demand, Math.max(128000, Math.ceil(row.kbps * 2048)))
            var weight = !visible ? 0 : main ? 12
                : Math.min(8, Math.max(1, Math.sqrt(w * h / 40000)))
            plans.push({id: id, enabled: visible, fps: fps, bps: 0, demand: demand,
                        width: visible ? w : 0, height: visible ? h : 0, weight: weight})
            total += weight
            if (visible) visibleCount++
        }
        // Allocate the entire decimal Mbps budget once, with cumulative
        // rounding. Paused streams consume no share. Send reductions first.
        var budget = Math.round(bandwidthMbps * 1000000)
        if (budget && visibleCount) {
            var minimum = Math.min(32000, Math.floor(budget / visibleCount))
            var remaining = budget - minimum * visibleCount
            var active = plans.filter(p => p.enabled)
            for (var item of active) item.bps = minimum
            while (active.length && remaining > 0) {
                var available = remaining, usedWeight = 0, distributed = 0
                for (var plan of active) {
                    usedWeight += plan.weight
                    var fair = Math.round(available * usedWeight / total)
                    var extra = Math.min(fair - distributed, plan.demand - plan.bps)
                    plan.bps += extra
                    remaining -= extra
                    distributed = fair
                }
                var unsatisfied = active.filter(p => p.bps < p.demand)
                if (active.length === unsatisfied.length) break
                active = unsatisfied
                total = active.reduce((sum,p) => sum + p.weight, 0)
            }
        }
        return plans.sort(function(a, b) {
            var beforeA = applied.get(a.id)
            var beforeB = applied.get(b.id)
            return a.bps - (beforeA ? beforeA.bps : 0) - b.bps + (beforeB ? beforeB.bps : 0)
        })
    }

    function applyTargets() {
        if (!clientManager) return
        var supported = 0
        for (var plan of targetPlans()) {
            var id = plan.id, old = applied.get(id)
            var extended = helperReady && clientManager.wallPreviewSupported(id)
            if (extended) supported++
            if (old && old.fps === plan.fps && old.enabled === plan.enabled &&
                    old.extended === extended && old.helper === helperReady &&
                    old.bps === plan.bps && old.width === plan.width && old.height === plan.height) continue
            if (helperReady) {
                if (!clientManager.setWallPreview(id, plan.enabled, plan.fps, plan.bps, plan.width, plan.height)) {
                    applied.delete(id)
                    continue
                }
            } else if (clientManager.setTargetFramerate && (!old || old.fps !== plan.fps || old.helper)) {
                clientManager.setTargetFramerate(id, plan.fps)
            }
            if (!plan.enabled && helperReady) {
                recover(id, "paused")
                frameTimes.delete(id)
            } else if (recovery[id] === "paused") {
                recover(id, acknowledgements.has(id) ? "request" : "frame")
            }
            plan.extended = extended
            plan.helper = helperReady
            applied.set(id, plan)
        }
        compatibleCount = supported
    }

    // New hosts enforce a per-session encoded payload budget. Feedback also
    // reduces capture load when a legacy encoder overshoots the preference.
    function updateHealth(now) {
        var next = {}
        for (var id of Object.keys(sessions)) {
            if (waitingSince.has(id) && now - waitingSince.get(id) >= 14000 && visibleDevices.includes(id)) {
                next[id] = "stalled"
                recover(id, "timeout")
                continue
            }
            var row = samples.get(id)
            if (!row || !(row.heartbeat >= 0)) continue
            var elapsed = Math.max(0, now - row.at)
            var lastFrame = frameTimeFor(id)
            if (elapsed + row.heartbeat >= 12000) next[id] = "unresponsive"
            else if (row.heartbeat + elapsed < 7000 && row.acknowledged) {
                if (row.pendingSince && now - row.pendingSince >= 10000) next[id] = "stalled"
                else if (lastFrame && now - lastFrame >= 5000) next[id] = "static"
            }
        }
        health = next
    }

    function evaluateBudget() {
        var now = Date.now()
        updateHealth(now)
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
        var budget = bandwidthMbps * 1000000 / 1024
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
        for (var id of applied.keys()) if (!sessions[id]) {
            applied.delete(id)
            acknowledgements.delete(id)
            recover(id, "")
        }
        for (var key of samples.keys()) if (!sessions[key]) samples.delete(key)
        updateHealth(Date.now())
        if (!samples.size) {
            measuredKbps = -1
            rateScale = 1
            underBudget = 0
        }
        schedule()
    }
    onPixelRatioChanged: schedule()
    onHelperReadyChanged: schedule()
    onVisibleDevicesChanged: schedule()
    onTileSizesChanged: schedule()
    onFocusedDeviceChanged: schedule()
    onPreviewFpsChanged: schedule()
    onPresetChanged: schedule()
    onRateScaleChanged: schedule()
    onBandwidthMbpsChanged: {
        rateScale = 1
        underBudget = 0
        evaluateBudget()
        schedule()
    }
    Component.onCompleted: schedule()

    function forget(id) {
        applied.delete(id)
        samples.delete(id)
        frameTimes.delete(id)
        acknowledgements.delete(id)
        recover(id, "")
    }
    property Connections notifications: Connections {
        target: policy.clientManager
        ignoreUnknownSignals: true
        function onWallPreviewAckChanged(id, requested, acknowledged) {
            if (!policy.sessions[id]) return
            if (requested <= 0) {
                policy.acknowledgements.delete(id)
                if (policy.recovery[id] && policy.visibleDevices.includes(id)) policy.recover(id, "frame")
                return
            }
            policy.acknowledgements.set(id, {requested: requested, acknowledged: acknowledged})
            if (!policy.recovery[id] || policy.recovery[id] === "paused") return
            policy.recover(id, requested === acknowledged ? "frame" : "ack")
        }
        function onVideoFrameReady(deviceId, frameIndex) {
            var state = policy.recovery[deviceId]
            if (state) {
                var receipt = policy.acknowledgements.get(deviceId)
                if (state === "paused" || state === "request" || state === "ack"
                        || (receipt && receipt.requested !== receipt.acknowledged)) return
                policy.recover(deviceId, "")
            }
            policy.frameTimes.set(deviceId, Date.now())
        }
        function onPerformanceStatsUpdated(deviceId, stats) {
            if (!policy.sessions[deviceId] || !Number.isFinite(stats.bandwidthKbps)
                    || stats.bandwidthKbps < 0) return
            var now = Date.now()
            var old = policy.samples.get(deviceId)
            var heartbeat = stats.wallHeartbeatAgeMs
            // A local stats tick alone is not evidence of a host response.
            var acknowledged = heartbeat >= 0 && (stats.wallHeartbeatReceived === true ||
                (old && old.heartbeat >= 0 && (old.acknowledged || heartbeat + 400 < old.heartbeat + now - old.at)))
            var pendingSince = 0
            if (policy.visibleDevices.includes(deviceId) && stats.frameRate > 0 && old &&
                    policy.frameTimeFor(deviceId) <= old.at)
                pendingSince = old.pendingSince || now
            var quiet = stats.frameRate <= 1 && stats.bandwidthKbps < 64 ? ((old?.quiet || 0)+1) : 0
            if (quiet === 3 || (!quiet && old?.quiet >= 3)) policy.schedule()
            policy.samples.set(deviceId, {at: now, kbps: stats.bandwidthKbps, quiet: quiet,
                heartbeat: heartbeat, acknowledged: !!acknowledged, pendingSince: pendingSince})
        }
        function onHostCapabilitiesChanged(deviceId) { policy.schedule() }
        function onDisplayListChanged(deviceId, displays, activeDisplayIndex) {
            policy.applied.delete(deviceId)
            policy.schedule()
        }
        function onConnectionStateChanged(deviceId, state, hostInfo) {
            if (state !== "connected") policy.forget(deviceId)
            else if (policy.sessions[deviceId]) policy.schedule()
        }
        function onConnectionRemoved(deviceId) { policy.forget(deviceId) }
    }
}
