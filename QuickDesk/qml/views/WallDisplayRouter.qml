// Screen choices on shared connections are local subscriptions. Never call
// selectDisplay on a control session: that would also redirect remote input.
import QtQuick

QtObject {
    id: router
    required property var manager
    required property var sources
    required property var owned
    required property var members
    required property var visibleIds
    required property var excluded
    property var requests: ({})
    property var aliases: ({})
    signal released(string alias)

    function available(id) {
        return !!id && !excluded.includes(id) && !!manager &&
            (owned[id] || (manager.wallDisplayAvailable && manager.wallDisplayAvailable(id)))
    }

    function source(id) {
        var actual = sources[id]
        var wanted = requests[id]
        if (!wanted || !actual) return actual || null
        var index = actual.displays.findIndex(row => row.mediaStreamId === wanted)
        return index < 0 ? actual : Object.assign({}, actual, {index: index})
    }

    function frameId(id) {
        return requests[id] ? (aliases[id] || "") : id
    }

    function release(id) {
        var alias = aliases[id]
        if (!alias) return
        var next = Object.assign({}, aliases)
        delete next[id]
        aliases = next
        released(alias)
        if (manager && manager.clearWallDisplay) manager.clearWallDisplay(id)
    }

    function forget(id) {
        release(id)
        if (!requests[id]) return
        var next = Object.assign({}, requests)
        delete next[id]
        requests = next
    }

    function reset() {
        for (var id of Object.keys(requests)) forget(id)
    }

    function select(id, index) {
        var actual = sources[id]
        if (!actual || !actual.displays[index] || !available(id)) return
        if (owned[id]) {
            forget(id)
            if (index !== actual.index) manager.selectDisplay(id, index)
            return
        }
        var stream = actual.displays[index].mediaStreamId
        if (index === actual.index) {
            forget(id)
        } else if (stream) {
            release(id)
            requests = Object.assign({}, requests, {[id]: stream})
            sync()
        }
    }

    function sync() {
        for (var id of Object.keys(requests)) {
            var actual = sources[id]
            if (!actual || !members.includes(id) || !available(id)) {
                forget(id)
                continue
            }
            var index = actual.displays.findIndex(d => d.mediaStreamId === requests[id])
            if (index < 0) {
                forget(id)
            } else if (owned[id]) {
                // The control window was closed. Its stream now belongs to
                // the wall and can use the normal, single-display selector.
                select(id, index)
            } else if (!visibleIds.includes(id)) {
                release(id)
            } else if (!aliases[id]) {
                var alias = manager.setWallDisplay(id, requests[id])
                if (alias) aliases = Object.assign({}, aliases, {[id]: alias})
                else forget(id)
            }
        }
    }

    onVisibleIdsChanged: Qt.callLater(sync)
    onSourcesChanged: Qt.callLater(sync)
    onOwnedChanged: Qt.callLater(sync)
    onMembersChanged: Qt.callLater(sync)
    onExcludedChanged: Qt.callLater(sync)
    property Connections changes: Connections {
        target: router.manager
        ignoreUnknownSignals: true
        function onConnectionRemoved(id) { router.forget(id) }
        function onConnectionStateChanged(id, state, info) {
            if (state !== "connected") router.forget(id)
        }
        function onWallDisplayAliasChanged(id, alias) {
            if (router.aliases[id] && !alias) {
                var old = router.aliases[id]
                var next = Object.assign({}, router.aliases)
                delete next[id]
                router.aliases = next
                router.released(old)
                // An asynchronous failure is not a request to subscribe
                // again. Explicit off-page releases removed the alias first.
                if (router.owned[id]) Qt.callLater(router.sync)
                else router.forget(id)
            }
        }
    }
}
