// Transient, bounded diagnostics. Reports contain no device IDs, addresses,
// user-provided data, transport payloads, tokens or remote error messages.
import QtQuick

QtObject {
    id: monitor
    required property var manager
    property var records: ({})
    property var order: []
    property double now: Date.now()
    readonly property string latest: order.length ? order[0] : ""
    readonly property bool busy: order.some(id => pending(id))
    signal release(string deviceId)
    signal abort(string deviceId)
    function clear() {
        order = []
        records = {}
    }
    function pending(id) { return !!records[id] && !records[id].result }
    function start(id, purpose) {
        if (!id || pending(id)) return
        now = Date.now()
        var recent = [id].concat(order.filter(item => item !== id))
        var data = Object.assign({}, records)
        for (var i = recent.length - 1; i >= 20; --i) {
            if (!pending(recent[i])) delete data[recent.splice(i, 1)[0]]
        }
        data[id] = {phase: "verify", purpose: purpose, start: now, since: now,
            marks: {}, result: "", route: "", frame: false, ready: false}
        records = data
        order = recent
    }
    function update(id, patch) {
        if (!records[id]) return
        records = Object.assign({}, records, {[id]: Object.assign({}, records[id], patch)})
    }
    function stage(id, phase) {
        if (!pending(id) || records[id].phase === phase) return
        var row = records[id]
        var elapsed = Date.now() - row.start
        update(id, {phase: phase, since: Date.now(),
            marks: Object.assign({}, row.marks, {[row.phase]: elapsed})})
    }
    function finish(id, result) {
        if (!pending(id)) return
        var row = records[id]
        var total = Math.max(0, Date.now() - row.start)
        update(id, {result: result, total: total,
            marks: Object.assign({}, row.marks, {[row.phase]: total})})
        release(id)
    }
    function cancel(id) {
        if (!pending(id)) return
        finish(id, "cancel")
        abort(id)
    }
    function tick(time) {
        now = time
        for (var id of order) {
            var row = records[id]
            var timeout = row.phase === "approval" ? 65000 : row.phase === "rtc" ? 30000 : 20000
            if (!pending(id) || time - row.since < timeout) continue
            finish(id, "timeout")
            // Never terminate a live session or a transfer due to a missing frame.
            if (!row.ready) abort(id)
        }
    }
    function progress(id) {
        if (!pending(id) || !records[id].ready) return
        var role = manager.sessionRole ? manager.sessionRole(id) : records[id].purpose
        if (role === "denied") { finish(id, "permission"); return }
        if (role === "pending" || !role) { stage(id, "grant"); return }
        if (role === "file") { stage(id, "files"); return }
        stage(id, "frame")
        if (records[id].frame) finish(id, "ok")
    }
    function phaseName(phase) {
        switch (phase) {
        case "verify": return qsTr("Verifying access")
        case "approval": return qsTr("Waiting for the other person")
        case "signal": return qsTr("Connecting to server")
        case "rtc": return qsTr("Connecting to device")
        case "grant": return qsTr("Waiting for permission")
        case "files": return qsTr("Opening file manager")
        default: return qsTr("Waiting for first frame")
        }
    }
    function serviceMessage(code) {
        switch (code) {
        case "RELAY_UNSUPPORTED": return qsTr("Update the desktop client to use relay-only connections.")
        case "TURN_UNAVAILABLE": return qsTr("No TURN relay configured. Check the server settings.")
        case "TURN_FAILED": return qsTr("Could not connect through TURN. Check the relay and network.")
        case "SERVICE_UNAVAILABLE": return qsTr("Service temporarily unavailable. Try again later.")
        case "PRESENCE_UNAVAILABLE": return qsTr("Device status unavailable. Try again later.")
        case "FORBIDDEN": return qsTr("Access denied. Check permissions and server settings.")
        default: return ""
        }
    }
    function summary(id) {
        var row = records[id]
        if (!row) return ""
        switch (row.result) {
        case "ok": return qsTr("Ready in %1 s").arg((row.total / 1000).toFixed(1))
        case "cancel": return qsTr("Cancelled")
        case "code": return qsTr("Check your password or invitation")
        case "declined": return qsTr("The request was declined")
        case "expired": return qsTr("The request expired")
        case "limited": return qsTr("Too many requests. Try again later.")
        case "secure": return qsTr("An encrypted server connection is required")
        case "unsupported": return qsTr("Update the server and remote device")
        case "untrusted": return qsTr("Trust expired or was revoked")
        case "disabled": return qsTr("This access method is disabled")
        case "network": return qsTr("Cannot reach the server")
        case "signalAuth": return qsTr("Signaling authentication failed. Please reconnect.")
        case "lanStartFailed": return qsTr("LAN verification succeeded, but the remote session could not start. Please reconnect.")
        case "RELAY_UNSUPPORTED":
        case "TURN_UNAVAILABLE":
        case "TURN_FAILED":
        case "SERVICE_UNAVAILABLE":
        case "PRESENCE_UNAVAILABLE":
        case "FORBIDDEN": return serviceMessage(row.result)
        case "scope": return qsTr("Account or server changed")
        case "offline": return qsTr("Device offline")
        case "permission": return qsTr("Permission unavailable")
        case "failed": return qsTr("%1 failed").arg(phaseName(row.phase))
        case "timeout": return qsTr("%1 timed out").arg(phaseName(row.phase))
        default: return qsTr("%1 · %2 s").arg(phaseName(row.phase)).arg(Math.max(0, Math.floor((now - row.start) / 1000)))
        }
    }
    function report(id) {
        var row = records[id]
        if (!row) return ""
        var lines = ["QuickDesk · " + summary(id)]
        if (Object.keys(row.marks).length) lines.push(qsTr("Elapsed since connection started"))
        for (var phase of Object.keys(row.marks))
            lines.push(phaseName(phase) + "   " + row.marks[phase] + " ms")
        if (row.route) lines.push(qsTr("Route · %1").arg(row.route))
        if (row.result === "timeout" || row.result === "failed") {
            lines.push(row.phase === "frame" ? qsTr("Check screen capture permissions on the remote device.")
                : row.phase === "verify" ? qsTr("Check the server and access code.")
                : qsTr("Check that the remote device is online and the network is reachable."))
        }
        if (row.result === "permission") lines.push(qsTr("Check invitation permissions and the host version."))
        return lines.join("\n")
    }
    property Timer clock: Timer {
        interval: 500
        repeat: true
        running: monitor.busy
        onTriggered: monitor.tick(Date.now())
    }
    property Connections listener: Connections {
        target: monitor.manager
        ignoreUnknownSignals: true
        function onConnectionPreparing(id) { monitor.stage(id, "signal") }
        function onSignalingStateChanged(id, state, retries, retryIn, error) {
            if (state === "connected" && monitor.records[id]?.phase === "signal") monitor.stage(id, "rtc")
        }
        function onConnectionStateChanged(id, state, info) {
            if (!monitor.pending(id)) return
            if (state === "connected") {
                monitor.update(id, {ready: true})
                monitor.progress(id)
            } else if (state === "failed" || state === "disconnected") monitor.finish(id, "failed")
        }
        function onConnectionRemoved(id) { monitor.finish(id, "failed") }
        function onSessionRoleChanged(id, role) { monitor.progress(id) }
        function onVideoFrameReady(id, frameIndex) {
            if (!monitor.pending(id) || frameIndex < 0) return
            monitor.update(id, {frame: true})
            monitor.progress(id)
        }
        function onRouteChanged(id, routeInfo) {
            var kind = String(routeInfo.routeType || "").toLowerCase()
            if (monitor.pending(id) && ["direct", "stun", "relay", "turn", "p2p", "relayed"].includes(kind))
                monitor.update(id, {route: kind})
        }
        function onErrorOccurred(id, code, message) {
            var category = ["INVALID_CODE", "INVITATION_EXPIRED", "INVITATION_REVOKED"].includes(code) ? "code"
                : code === "SESSION_CHANGED" ? "scope"
                : ["HOST_OFFLINE", "DEVICE_OFFLINE", "HOST_UNREACHABLE"].includes(code) ? "offline"
                : ["ROLE_UNSUPPORTED", "PERMISSION_DENIED"].includes(code) ? "permission" : "failed"
            var known = {REQUEST_DENIED:"declined", REQUEST_EXPIRED:"expired", REQUEST_BUSY:"limited",
                TOO_MANY_ATTEMPTS:"limited", RATE_LIMITED:"limited", SECURE_REQUIRED:"secure",
                TRUST_INVALID:"untrusted", ACCESS_UNSUPPORTED:"unsupported", AUTH_INVALID:"signalAuth",
                REQUESTS_DISABLED:"disabled", ACCESS_CODE_DISABLED:"disabled", NETWORK_ERROR:"network"}
            var result = monitor.serviceMessage(code) ? code
                : Object.prototype.hasOwnProperty.call(known, code) ? known[code] : category
            // A specific error may follow a generic failure. A reconnect can
            // also lose signaling authorization after a successful first frame.
            var previous = monitor.records[id]?.result
            if ((previous === "failed" && result !== "failed") ||
                    (previous === "ok" && result === "signalAuth")) {
                monitor.update(id, {result: result})
            } else {
                monitor.finish(id, result)
            }
        }
    }
}
