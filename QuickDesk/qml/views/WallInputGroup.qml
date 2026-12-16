// Copyright 2026 QuickDesk Authors
import QtQuick
import QtQuick.Window

QtObject {
    id: group
    required property var manager
    property var openSource: null
    property var ownsPreview: id => false
    property WallRoleGate roles: WallRoleGate {
        manager: group.manager
        ownsPreview: group.ownsPreview
        onDenied: { group.invalidated(); group.stop() }
    }
    property string sourceId: ""
    property var targets: []
    property var controlWindow: null
    property bool running: false
    property bool paused: false
    property var heldButtons: ({})
    property var activeView: null
    readonly property var source: targets.find(row => row.id === sourceId) || null
    signal invalidated()

    function roleFor(id) {
        if (!id || !targets.some(row => row.id === id)) return ""
        return sourceId === id ? "source" : "follower"
    }

    function matches(target) {
        if (!manager || !target.geometry || !target.geometry.token) return false
        var now = manager.groupInputTarget(target.id)
        var old = target.geometry
        return now.token === old.token && now.width === old.width && now.height === old.height
            && now.x === old.x && now.y === old.y && now.display === old.display
            && now.mediaStreamId === old.mediaStreamId
    }

    function valid() {
        return targets.length > 1 && !!source && targets.every(matches)
    }

    function recheck() {
        if (valid()) return true
        invalidated()
        stop()
        return false
    }

    function prepare(window, source, selection) {
        stop()
        controlWindow = window
        sourceId = source
        targets = selection.slice()
        recheck()
    }

    // Routing can activate an existing tab, open a new window, or synchronously
    // invalidate the reviewed group. Never arm input as part of the switch.
    function switchSource(id) {
        if (!openSource || !roleFor(id) || !recheck()) return false
        pause()
        var selection = targets
        var next = openSource(id)
        if (!next || selection !== targets || !recheck()) return false
        sourceId = id
        controlWindow = next
        return true
    }

    function showSource() {
        return switchSource(sourceId)
    }

    function begin(window, view) {
        if (running || roles.pending || !recheck()) return
        var reviewed = targets
        var started = roles.request(reviewed.map(row => row.id), "control", function() {
            if (reviewed === targets && window && view) startReviewed(window, view)
            if (!running) roles.release()
        })
        if (!started && targets.length) { invalidated(); stop() }
    }

    function startReviewed(window, view) {
        if (running || window !== controlWindow || !view || view.deviceId !== sourceId
                || window.activeDeviceId !== sourceId || !window.active
                || window.visibility === Window.FullScreen || !view.hasVideo
                || !view.ownsInput || !view.inputEnabled || view.localControlActive) return
        if (!roles.permitted() || !recheck()) return
        // Clear ordinary input before sharing new presses. Old releases must
        // not be delivered to a follower that never received the press.
        view.releaseRemoteInput()
        var g = source.geometry
        view.remoteDipWidth = g.width
        view.remoteDipHeight = g.height
        view.remoteOffsetX = g.x
        view.remoteOffsetY = g.y
        view.forceActiveFocus()
        if (view.activeFocus && window.active && window === controlWindow && view.deviceId === sourceId
                && roles.permitted() && recheck()) {
            activeView = view
            paused = false
            running = true
        }
    }

    function pause() {
        if (roles.pending) roles.release()
        if (!running) return
        running = false
        paused = true
        heldButtons = ({})
        // Forget ordinary key-up events too. Release by reviewed token only:
        // the source itself may already have a new connection under the same ID.
        if (activeView) {
            activeView.forwardedKeys = ({})
            activeView.forwardedButtons = ({})
            activeView.filePasteKeyHeld = false
            activeView = null
        }
        if (manager) {
            for (var target of targets)
                manager.releaseGroupInput(target.id, target.geometry.token)
        }
        roles.release()
    }

    function stop() {
        pause()
        roles.release()
        paused = false
        targets = []
        sourceId = ""
        controlWindow = null
    }

    function forward(window, id, type, event) {
        if (!running || window !== controlWindow || id !== sourceId) return
        if (!roles.permitted()) { pause(); return }
        if (!recheck()) return
        if (type === "release") {
            if (!heldButtons[event.button]) return
            delete heldButtons[event.button]
        } else if (type === "press") {
            if (!event.button) return
            heldButtons[event.button] = true
        }
        for (var target of targets) {
            if (!running) return
            if (target.id === id) continue
            if (type === "keyPress") manager.sendKeyPress(target.id, event.code, event.locks)
            else if (type === "keyRelease") manager.sendKeyRelease(target.id, event.code, event.locks)
            else {
                var g = target.geometry
                var x = g.x + Math.min(g.width - 1, Math.floor(event.u * g.width))
                var y = g.y + Math.min(g.height - 1, Math.floor(event.v * g.height))
                if (type === "move") manager.sendMouseMove(target.id, x, y)
                else if (type === "press") manager.sendMousePress(target.id, x, y, event.button)
                else if (type === "release") manager.sendMouseRelease(target.id, x, y, event.button)
                else if (type === "wheel") manager.sendMouseWheel(target.id, x, y, event.dx, event.dy)
            }
        }
    }

    property Connections changes: Connections {
        target: group.manager
        ignoreUnknownSignals: true
        function onSessionRoleChanged(id, role) {
            if (group.running && group.roleFor(id) && !group.roles.permitted()) group.pause()
        }
        function onConnectionListChanged() {
            if (group.running && !group.roles.permitted()) group.pause()
        }
        function onConnectionStateChanged(id, _state, _info) { recheck(id) }
        function onConnectionRemoved(id) { recheck(id) }
        function onDisplayListChanged(id, _list, _index) { recheck(id) }
        function recheck(id) {
            if (group.roleFor(id)) group.recheck()
        }
    }
}
