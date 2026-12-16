// Elevate only an explicitly reviewed, immutable set of preview sessions.
// Releasing an old lease must never downgrade a new connection or a tab.
import QtQuick

QtObject {
    id: gate
    required property var manager
    property var ownsPreview: id => true
    // All participants must still be authorized when the last grant arrives.
    // Only the leases obtained by the wall may be returned to preview.
    property var participants: []
    property var leases: []
    property var ready: null
    property string wanted: ""
    property bool requesting: false
    readonly property bool pending: !!ready
    signal denied()
    property Timer timeout: Timer { interval: 8000; onTriggered: gate.reject() }

    function eligible(id) {
        if (!manager || !id) return false
        if (!manager.requestSessionRole) return true
        return !!manager.sessionToken(id) &&
            manager.sessionRole(id) === (ownsPreview(id) ? "preview" : "control")
    }

    function unchanged(row) {
        return manager && manager.sessionToken(row.id) === row.token &&
            !!ownsPreview(row.id) === row.owned
    }

    function permitted() {
        if (!manager) return false
        if (!manager.requestSessionRole) return true
        return participants.length > 0 && participants.every(row => unchanged(row) &&
            manager.sessionRole(row.id) === (row.owned ? wanted : "control"))
    }

    function request(ids, role, action) {
        if (!manager || !ids.length || pending || participants.length) return false
        if (!manager.requestSessionRole) { action(); return true }
        var targets = []
        for (var id of ids) {
            if (!eligible(id)) return false
            targets.push({id: id, token: manager.sessionToken(id), owned: !!ownsPreview(id)})
        }
        participants = targets
        wanted = role
        ready = action
        requesting = true
        for (var row of targets) {
            if (!row.owned) continue
            if (!unchanged(row)) {
                requesting = false
                reject()
                return false
            }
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
        for (var row of participants) {
            var role = manager.sessionRole(row.id)
            if (!unchanged(row) || (!row.owned && role !== "control") ||
                    (row.owned && role !== wanted && role !== "pending" && role !== "preview")) {
                reject()
                return
            }
            if (row.owned && role !== wanted) waiting = true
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
        participants = []
        for (var row of old) {
            if (manager && ownsPreview(row.id) && manager.sessionToken(row.id) === row.token)
                manager.requestSessionRole(row.id, "preview")
        }
    }
    property Connections roleEvents: Connections {
        target: gate.manager
        ignoreUnknownSignals: true
        function onSessionRoleChanged(deviceId, role) { gate.check() }
        function onConnectionStateChanged(deviceId, state, info) { gate.check() }
        function onConnectionListChanged() { gate.check() }
        function onConnectionRemoved(deviceId) { gate.check() }
    }
}
