// Only remember explicit media choices on a regular control connection.
// Do not derive defaults from wall throttling, UI bindings, or an invitation.
import QtQuick

QtObject {
    id: settings
    required property var manager
    required property string scope
    required property string serialized
    signal save(string json)
    signal changed(string deviceId)
    property var sessions: ({})
    readonly property var choices: ({
        audio: [false, true], fps: [5, 15, 30, 60], boost: [0, 1, 2],
        bitrate: [0, 2097152, 5242880, 10485760, 52428800, 104857600],
        priority: ["auto", "control", "transfer"]
    })
    function key(id) { return JSON.stringify([scope, id]) }
    function read() {
        try {
            var data = JSON.parse(serialized)
            if (data && typeof data === "object" && !Array.isArray(data)) return data
        } catch (_) {}
        return {}
    }
    function allowed(name, value) {
        return Object.keys(choices).includes(name) && choices[name].includes(value)
    }
    function options(id) {
        var result = {}
        if (!id || !sessions[id] || sessions[id].scope !== scope) return result
        var entry = read()[key(id)] || {}
        for (var name of Object.keys(choices))
            if (allowed(name, entry[name])) result[name] = entry[name]
        return result
    }
    function remember(id, name, value) {
        if (!allowed(name, value) || !sessions[id]?.ready || !current(id)) return
        var record = options(id)
        record[name] = value
        var data = read()
        data[key(id)] = record
        save(JSON.stringify(data))
        changed(id)
    }
    function current(id) {
        var session = sessions[id]
        return session && session.scope === scope && manager && manager.sessionToken
            && manager.sessionToken(id) === session.token && manager.sessionRole(id) === "control"
    }
    function start(id, origin) {
        if (!manager || !manager.sessionToken || origin !== scope) return
        var token = manager.sessionToken(id)
        if (!token || sessions[id]?.token === token) return
        sessions[id] = {token: token, scope: origin, ready: false}
        apply(id)
    }
    function apply(id) {
        if (!current(id) || sessions[id].ready) return
        sessions[id].ready = true
        var values = options(id)
        if (values.audio !== undefined) manager.setAudioEnabled(id, values.audio)
        if (values.fps) manager.setTargetFramerate(id, values.fps)
        if (manager.setBitrate) manager.setBitrate(id, values.bitrate ?? 0)
        if (values.boost !== undefined)
            manager.setFramerateBoost(id, values.boost !== 0, values.boost === 2 ? 15 : 30, values.boost === 2 ? 500 : 300)
        if (values.priority && manager.setTransferPriority) manager.setTransferPriority(id, values.priority)
        changed(id)
    }
    onScopeChanged: sessions = ({})
    property Connections listener: Connections {
        target: settings.manager
        ignoreUnknownSignals: true
        function onSessionRoleChanged(id, role) { if (role === "control") settings.apply(id) }
        function onConnectionRemoved(id) { delete settings.sessions[id] }
    }
}
