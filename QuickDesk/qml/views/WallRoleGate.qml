// Elevate only an explicitly reviewed, immutable set of preview sessions.
// Releasing an old lease must never downgrade a new connection or a tab.
import QtQuick

QtObject {
    id: gate
    required property var manager
    property var ownsPreview: id => true
    property var leases: []
    property var ready: null
    property string wanted: ""
    property bool requesting: false
    readonly property bool pending: !!ready
    signal denied()
    property Timer timeout: Timer { interval: 8000; onTriggered: gate.reject() }

    function request(ids, role, action) {
        if (!manager || pending || leases.length) return false
        if (!manager.requestSessionRole) { action(); return true }
        var targets = []
        for (var id of ids) {
            var current = manager.sessionRole(id)
            var token = manager.sessionToken(id)
            if (!token) return false
            if (current === "control" && !ownsPreview(id)) continue
            if (current !== "preview" || !ownsPreview(id)) return false
            targets.push({id: id, token: token})
        }
        if (!targets.length) { action(); return true }
        wanted = role
        ready = action
        requesting = true
        for (var row of targets) {
            leases = leases.concat([row])
            if (!manager.requestSessionRole(row.id, role)) {
                requesting = false
                reject()
                return false
            }
        }
        requesting = false
        timeout.start()
        check()
        return true
    }
    function check() {
        if (requesting || !pending) return
        var waiting = false
        for (var row of leases) {
            var role = manager.sessionRole(row.id)
            if (manager.sessionToken(row.id) !== row.token || !ownsPreview(row.id) || role === "denied") {
                reject()
                return
            }
            if (role !== wanted) waiting = true
        }
        if (waiting) return
        timeout.stop()
        var action = ready
        ready = null
        action()
    }
    function reject() {
        release()
        denied()
    }
    function release() {
        timeout.stop()
        ready = null
        var old = leases
        leases = []
        for (var row of old) {
            if (manager && ownsPreview(row.id) && manager.sessionToken(row.id) === row.token)
                manager.requestSessionRole(row.id, "preview")
        }
    }
    property Connections roleEvents: Connections {
        target: gate.manager
        ignoreUnknownSignals: true
        function onSessionRoleChanged(deviceId, role) { gate.check() }
        function onConnectionRemoved(deviceId) { gate.check() }
    }
}
