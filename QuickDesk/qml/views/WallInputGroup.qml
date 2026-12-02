// Copyright 2026 QuickDesk Authors
import QtQuick

QtObject {
    id: group
    required property var manager
    property string sourceId: ""
    property var targets: []
    property var controlWindow: null
    property bool running: false
    property var heldButtons: ({})

    function matches(target) {
        if (!manager) return false
        var now = manager.groupInputTarget(target.id)
        var old = target.geometry
        return now.token === old.token && now.width === old.width && now.height === old.height
            && now.x === old.x && now.y === old.y && now.display === old.display
    }

    function valid() {
        return targets.length > 1 && targets.every(matches)
    }

    function prepare(window, source, selection) {
        stop()
        controlWindow = window
        sourceId = source
        targets = selection.slice()
        if (!valid()) stop()
    }

    function begin(window, view) {
        if (running || window !== controlWindow || !view || view.deviceId !== sourceId
                || !window.active || !view.hasVideo) return
        if (!valid()) { stop(); return }
        // Clear ordinary input before sharing new presses. Old releases must
        // not be delivered to a follower that never received the press.
        view.releaseRemoteInput()
        var g = targets.find(function(target) { return target.id === sourceId }).geometry
        view.remoteDipWidth = g.width
        view.remoteDipHeight = g.height
        view.remoteOffsetX = g.x
        view.remoteOffsetY = g.y
        view.forceActiveFocus()
        if (view.activeFocus && window.active) running = true
    }

    function stop() {
        var wasRunning = running
        var previous = targets
        running = false
        heldButtons = ({})
        targets = []
        sourceId = ""
        controlWindow = null
        if (wasRunning && manager) {
            for (var target of previous)
                manager.releaseGroupInput(target.id, target.geometry.token)
        }
    }

    function forward(window, id, type, event) {
        if (!running || window !== controlWindow || id !== sourceId) return
        if (!valid()) { stop(); return }
        if (type === "release") {
            if (!heldButtons[event.button]) return
            delete heldButtons[event.button]
        } else if (type === "press") {
            if (!event.button) return
            heldButtons[event.button] = true
        }
        for (var target of targets) {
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
        function onConnectionStateChanged(id, _state, _info) { recheck(id) }
        function onConnectionRemoved(id) { recheck(id) }
        function onDisplayListChanged(id, _list, _index) { recheck(id) }
        function recheck(id) {
            if (group.targets.some(function(target) { return target.id === id }) && !group.valid())
                group.stop()
        }
    }
}
