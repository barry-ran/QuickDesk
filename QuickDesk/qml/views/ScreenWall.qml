// Copyright 2026 QuickDesk Authors
import QtQuick
import QtQuick.Controls
import QtQuick.Window
import QtQuick.Layouts

import QuickDesk 1.0

import "../component"
import "../util/WallLayout.js" as WallLayout

Window {
    id: wall
    readonly property var wallWindow: wall
    property var alertSound: () => {}
    width: 1000
    height: 660
    minimumWidth: 650
    minimumHeight: 450
    title: qsTr("Screen Wall · QuickDesk")
    color: Theme.background

    required property var clientManager
    required property var nameFor
    required property var openControl
    property var excludedSessions: []
    property var attempts: ({})
    property var failures: ({})
    property var displaySources: ({})
    property var connectDevice: function(id, code) {}
    property var cancelConnection: function(id) {}
    property var stoppableDevices: []
    property var stopGroup: function(ids) {}
    property int connectionRevision: 0
    readonly property var groupStatus: {
        // The manager's RTC query is not a notifying property.
        var revision = connectionRevision
        var result = {connected: 0, pending: 0, failed: 0, offline: 0, unknown: 0, credentials: 0, idle: 0, unavailable: 0}
        for (var id of slots) {
            if (!id) continue
            if (excludedSessions.includes(id)) { result.unavailable++; continue }
            var state = rtcState(id)
            if (state === RtcStatus.Connected) result.connected++
            else if (attempts[id] || queue.includes(id) || (state !== RtcStatus.Disconnected && state !== RtcStatus.Failed)) result.pending++
            else if (isPresenceUnknown(id)) result.unknown++
            else if (failures[id] === "credentials") result.credentials++
            else if (failures[id] === "failed" || state === RtcStatus.Failed) result.failed++
            else if (isKnownOffline(id)) result.offline++
            else result.idle++
        }
        return result
    }
    readonly property var retryDevices: {
        var revision = connectionRevision
        return slots.filter(function(id) {
            return canBatchConnect(id) && !isKnownOffline(id)
                && (failures[id] === "failed" || rtcState(id) === RtcStatus.Failed)
        })
    }
    property var checkedDevices: []
    required property var fileBatch
    property var inputGroup: null
    property string localDeviceId: ""
    property var prepareGroupControl: function(sourceId, selection) {}

    function groupInputTarget(id) {
        return id && id !== localDeviceId && !excludedSessions.includes(id) && !displayRouter.requests[id]
            && (!inputGroup || !inputGroup.roles || inputGroup.roles.eligible(id))
            && rtcState(id) === RtcStatus.Connected ? clientManager.groupInputTarget(id) : {}
    }

    function reviewGroupControl() {
        var selection = slots.filter(function(id) { return id && checkedDevices.includes(id) })
        inputGroup.stop()
        groupReview.selection = selection.map(function(id) {
            return {id: id, name: nameFor(id), geometry: groupInputTarget(id)}
        })
        groupReview.open()
    }
    onCheckedDevicesChanged: if (inputGroup) inputGroup.stop()
    onActiveGroupChanged: if (inputGroup) inputGroup.stop()
    onExcludedSessionsChanged: {
        if (inputGroup && inputGroup.targets.some(function(row) { return excludedSessions.includes(row.id) }))
            inputGroup.stop()
    }

    function uploadTargetFor(id) {
        if (excludedSessions.includes(id) || rtcState(id) !== RtcStatus.Connected) return ""
        if (fileBatch.roles && !fileBatch.roles.eligible(id) &&
                !fileBatch.roles.leases.some(row => row.id === id && fileBatch.roles.unchanged(row))) return ""
        return clientManager.fileUploadTarget(id)
    }

    function reviewFileTargets() {
        var targets = slots.filter(function(id) { return id && checkedDevices.includes(id) })
            .map(function(id) {
                var token = uploadTargetFor(id)
                var reason = !token ? (rtcState(id) !== RtcStatus.Connected
                    ? qsTr("Not connected") : qsTr("File transfer unavailable")) : ""
                return {id: id, name: nameFor(id), token: token, reason: reason}
            })
        if (targets.length && !fileBatch.activeCount) fileTransfer.review(targets)
    }
    property string inlineDevice: ""
    property string inlineToken: ""
    property bool inlineDenied: false
    readonly property bool inlineActive: inlineDevice !== ""
    readonly property bool mayTakeOver: {
        var revision = connectionRevision
        return zoomed && !!focusId && focusId !== localDeviceId && !!previewSessions[focusId]
            && !excludedSessions.includes(focusId) && rtcState(focusId) === RtcStatus.Connected
            && !streamPolicy.recovery[focusId] && !fileBatch.activeCount && !!clientManager.sessionToken
    }
    WallRoleGate {
        id: takeover
        manager: wall.clientManager
        ownsPreview: id => !!wall.previewSessions[id]
        onDenied: { wall.releaseInline(); wall.inlineDenied = true }
    }
    function startInline() {
        if (!mayTakeOver || inlineActive || takeover.pending) return
        if (inputGroup) inputGroup.stop()
        rotating = inlineDenied = false
        var id = focusId
        var token = clientManager.sessionToken(id)
        var display = JSON.stringify(displaySources[id])
        if (!token) return
        if (!takeover.request([id], "control", function() {
            if (!wall.active || !wall.mayTakeOver || id !== wall.focusId ||
                    wall.clientManager.sessionToken(id) !== token ||
                    JSON.stringify(wall.displaySources[id]) !== display) {
                takeover.release()
                return
            }
            wall.inlineToken = token
            wall.inlineDevice = id
            inlineView.setSource(Qt.resolvedUrl("../quickdeskcomponent/RemoteDesktopView.qml"),
                                 {deviceId:id, clientManager:wall.clientManager, inputEnabled:false})
        })) inlineDenied = true
    }
    function releaseInline() {
        if (inlineView.item) {
            if (inlineToken && clientManager.sessionToken(inlineDevice) === inlineToken)
                inlineView.item.relinquishInput()
            else inlineView.item.ownsInput = false
        }
        inlineView.source = ""
        inlineDevice = inlineToken = ""
        takeover.release()
    }
    function updateInlineFocus() {
        var view = inlineView.item
        if (!view || !inlineDevice) return
        if (!mayTakeOver || clientManager.sessionToken(inlineDevice) !== inlineToken ||
                clientManager.sessionRole(inlineDevice) !== "control") {
            releaseInline()
            return
        }
        view.inputEnabled = active && !dialogOpen && !immersive
        if (view.inputEnabled) view.forceActiveFocus()
    }
    onFocusIdChanged: {
        inlineDenied = false
        if (inlineActive || takeover.pending) releaseInline()
    }
    onMayTakeOverChanged: if (!mayTakeOver && (inlineActive || takeover.pending)) releaseInline()
    Connections {
        target: wall.clientManager
        ignoreUnknownSignals: true
        function onSessionRoleChanged(id, role) {
            wall.connectionRevision++
            if (wall.inlineDevice === id && role !== "control") wall.releaseInline()
        }
        function onConnectionListChanged() {
            if (wall.inlineActive && wall.clientManager.sessionToken(wall.inlineDevice) !== wall.inlineToken)
                wall.releaseInline()
        }
        function onDisplayListChanged(id, displays, index) {
            if (wall.inlineDevice === id && inlineView.item) wall.releaseInline()
        }
    }

    property int enlargedSlot: -1
    property string reorderingDevice: ""
    property int reorderGroup: -1
    property int reorderTarget: -1

    function moveReorderPointer(point) {
        reorderTarget = -1
        for (var i = 0; i < tileRepeater.count; i++) {
            var item = tileRepeater.itemAt(i)
            if (!item || !item.visible) continue
            var p = item.mapFromItem(wall.contentItem, point.x, point.y)
            if (p.x >= 0 && p.y >= 0 && p.x < item.width && p.y < item.height) {
                if (slots[item.slotIndex] !== reorderingDevice) reorderTarget = item.slotIndex
                return
            }
        }
    }

    function cancelReorder() {
        reorderingDevice = ""
        reorderGroup = -1
        reorderTarget = -1
    }

    function finishReorder(point) {
        if (!reorderingDevice) return
        moveReorderPointer(point)
        var from = slots.indexOf(reorderingDevice)
        var to = reorderTarget
        var sameGroup = reorderGroup === activeGroup && enlargedSlot < 0
        cancelReorder()
        if (sameGroup) swapSlots(from, to)
    }

    onEnlargedSlotChanged: {
        if (inlineActive || takeover.pending) releaseInline()
        if (enlargedSlot >= 0) {
            cancelReorder()
            viewport.contentY = 0
        } else {
            rotating = false
            if (scrolling && selectedSlot >= 0) reveal(selectedSlot)
        }
        resizeTimer.restart()
    }
    onSlotsChanged: {
        cancelReorder()
        if (preferences.pinned && !slots.includes(preferences.pinned))
            preferences = Object.assign({}, preferences, {pinned: ""})
        relayout()
    }
    property var deviceCatalog: []
    // Slots describe the whole group; page changes only change the tile slice.
    // Keep holes so moving or removing one device does not shift the others.
    property var slots: ["", "", "", ""]
    property var wallGroups: [{name: "", slots: ["", "", "", ""]}]
    property int activeGroup: 0
    readonly property string defaultGroupName: qsTr("Default Wall")
    property int selectedSlot: -1
    property var preferences: WallLayout.settings()
    property var previewSessions: ({})
    property var frameAspects: ({})
    property int pageIndex: 0
    property bool hideEmpty: false
    property bool immersiveNames: true
    property bool pauseOnError: true
    property int rotationSeconds: 10
    property string qualityPreset: "auto"
    property int previewFps: 0
    property int bandwidthMbps: 20
    property bool wasMaximized: false
    property bool chromeShown: false
    readonly property bool immersive: visibility === Window.FullScreen
    readonly property string pinnedDevice: members.includes(preferences.pinned) ? preferences.pinned : ""
    readonly property string focusId: zoomed ? slots[enlargedSlot] || "" : pinnedDevice
    readonly property bool fixedGrid: preferences.mode === "fixed"
    readonly property bool scrolling: preferences.mode === "free"
    readonly property int headerSize: immersive && !immersiveNames ? 8 : 40
    readonly property var orderedSlots: WallLayout.ordered(slots, fixedGrid)
    readonly property int pageStart: pageIndex * gridSize
    readonly property int pageCount: Math.max(1, Math.ceil(orderedSlots.length / gridSize))
    readonly property int freeSlot: findFreeSlot(slots, fixedGrid ? pageStart : 0)
    readonly property bool fitting: !fixedGrid || hideEmpty
    readonly property var pageDevices: orderedSlots.slice(pageStart, pageStart + gridSize).map(i => slots[i]).filter(Boolean)
    readonly property bool freezeLayout: !!reorderingDevice || marquee.active || !!(inputGroup && inputGroup.running)
    property int stableWidth: 976
    property int stableHeight: 554
    property int autoCapacity: 9
    readonly property int gridSize: fixedGrid ? preferences.rows * preferences.cols
        : scrolling ? Math.max(1, members.length) : autoCapacity
    property var grid: ({indices: [], cols: 1, rows: 1, stepX: 1, stepY: 1, lastStep: 1})
    readonly property int columnCount: grid.cols
    readonly property bool railVisible: zoomed && members.length > 1 && preferences.strip !== "none"
    readonly property bool railRight: preferences.strip === "right"
    property int selectionAnchor: -1
    property int moveSource: -1
    property bool rotating: false
    property int lastPageSize: 0
    signal gridEdited()

    function pageOf(slot) {
        return Math.max(0, Math.floor(orderedSlots.indexOf(slot) / gridSize))
    }
    function findFreeSlot(entries, start) {
        var limit = fixedGrid ? start + gridSize : entries.length + 1
        for (var i = start; i < limit; ++i)
            if (!entries[i]) return i
        return -1
    }
    function relayout() {
        if (freezeLayout) return
        var w = Math.max(1, stableWidth)
        var h = Math.max(1, stableHeight)
        var anchor = zoomed ? enlargedSlot : selectedSlot >= 0 ? selectedSlot : orderedSlots[pageIndex * lastPageSize]
        autoCapacity = WallLayout.capacity(w, h, orderedSlots.length, headerSize)
        if (lastPageSize !== gridSize && anchor !== undefined && anchor >= 0) pageIndex = pageOf(anchor)
        lastPageSize = gridSize
        pageIndex = Math.min(pageIndex, pageCount - 1)
        var count = fixedGrid ? gridSize : Math.min(gridSize, Math.max(0, orderedSlots.length - pageStart))
        grid = WallLayout.compute(w, Math.max(1, h - (pageCount > 1 && !immersive ? 40 : 0)), preferences,
                                  slots, orderedSlots, frameAspects, pageStart, count, fitting, headerSize)
    }
    function reveal(slot) {
        pageIndex = pageOf(slot)
        selectedSlot = slot
        relayout()
        if (scrolling) Qt.callLater(function() {
            var row = Math.floor(grid.indices.indexOf(slot) / grid.cols)
            var top = row * grid.stepY
            if (top < viewport.contentY || top + grid.stepY > viewport.contentY + viewport.height)
                viewport.contentY = Math.max(0, Math.min(top, viewport.contentHeight - viewport.height))
        })
    }
    function setPage(index) {
        if (freezeLayout) return
        var next = Math.max(0, Math.min(pageCount - 1, index))
        if (next === pageIndex) return
        cancelReorder()
        enlargedSlot = -1
        selectedSlot = -1
        pageIndex = next
        relayout()
    }
    function updatePreferences(patch) {
        if (freezeLayout) return
        var anchor = zoomed ? enlargedSlot : selectedSlot >= 0 ? selectedSlot : orderedSlots[pageStart]
        var keepScroll = scrolling && !zoomed && (!patch.mode || patch.mode === "free")
        var scrollRow = Math.floor(viewport.contentY / grid.stepY)
        var scrollAnchor = grid.indices[scrollRow * grid.cols]
        var offset = viewport.contentY / grid.stepY - scrollRow
        if (scrolling && !zoomed && !visibleTileSizes[slots[anchor]]) anchor = scrollAnchor
        preferences = WallLayout.settings(Object.assign({}, preferences, patch))
        if (patch.mode) {
            rotating = false
            hideEmpty = false
            if (!keepScroll) viewport.contentY = 0
        }
        relayout()
        if (keepScroll && scrollAnchor !== undefined) {
            var row = Math.floor(grid.indices.indexOf(scrollAnchor) / grid.cols)
            viewport.contentY = Math.max(0, Math.min((row + offset) * grid.stepY, viewport.contentHeight - viewport.height))
        } else if (anchor !== undefined && slots[anchor]) reveal(anchor)
        gridEdited()
    }
    function setGridSize(size) {
        var pair = WallLayout.presets.find(p => p[0]*p[1] === size)
        if (pair) updatePreferences({mode: "fixed", cols: pair[0], rows: pair[1]})
    }
    function zoomBy(pixels) {
        if (zoomed || freezeLayout) return
        var current = scrolling ? preferences.size : grid.stepX - 8
        updatePreferences({mode: "free", size: current + pixels})
    }
    function focusOn(id) {
        if (!containsDevice(id)) return
        enlargedSlot = slots.indexOf(id)
        reveal(enlargedSlot)
    }
    function togglePin() {
        rotating = false
        updatePreferences({pinned: pinnedDevice === focusId ? "" : focusId})
    }
    function noteAspect(id, aspect) {
        var display = displayRouter.source(id)
        var nativeSize = display?.displays?.[display.index]
        if (nativeSize && nativeSize.width > 0 && nativeSize.height > 0)
            aspect = nativeSize.width / nativeSize.height
        if (!id || !(aspect > 0) || Math.abs((frameAspects[id] || 0) - aspect) < 0.01) return
        frameAspects = Object.assign({}, frameAspects, {[id]: aspect})
        resizeTimer.restart()
    }
    function measure() {
        if (!zoomed && viewport.width > 0 && viewport.height > 0) {
            stableWidth = Math.round(viewport.width)
            stableHeight = Math.round(viewport.height) + (pager.visible ? 40 : 0)
        }
        relayout()
    }
    Timer { id: resizeTimer; interval: 125; onTriggered: wall.measure() }
    onPageCountChanged: {
        if (pageIndex >= pageCount) pageIndex = pageCount - 1
        if (pageCount < 2 && !zoomed) rotating = false
    }
    onFittingChanged: Qt.callLater(relayout)
    onOrderedSlotsChanged: Qt.callLater(relayout)
    onFreezeLayoutChanged: if (!freezeLayout) resizeTimer.restart()
    onImmersiveChanged: { if (immersive) releaseInline(); chromeShown = false; resizeTimer.restart() }
    onImmersiveNamesChanged: resizeTimer.restart()
    Component.onCompleted: {
        preferences = WallLayout.settings(wallGroups[activeGroup].layout)
        relayout()
        if (pinnedDevice) focusOn(pinnedDevice)
        resizeTimer.restart()
    }

    function trimSlots(entries) {
        while (entries.length > 4 && !entries[entries.length - 1]) entries.pop()
        return entries
    }
    signal slotsEdited(var entries)
    signal finished()
    objectName: "quickdeskScreenWall"

    function snapshotGroups() {
        var groups = wallGroups.slice()
        groups[activeGroup] = {name: groups[activeGroup].name, slots: slots.slice(), layout: preferences}
        return groups
    }

    function exportWallWorkspace() {
        return {active: activeGroup, groups: snapshotGroups(), rotationSeconds: rotationSeconds,
            immersiveNames: immersiveNames, pauseOnError: pauseOnError,
            qualityPreset: qualityPreset, previewFps: previewFps, bandwidthMbps: bandwidthMbps}
    }

    function selectGroup(index, groups) {
        releaseInline()
        cancelReorder()
        var next = groups || snapshotGroups()
        if (index < 0 || index >= next.length) return
        queue = []
        rotating = false
        displayRouter.reset()
        wallGroups = next
        activeGroup = index
        checkedDevices = []
        selectedSlot = -1
        enlargedSlot = -1
        pageIndex = 0
        preferences = WallLayout.settings(next[index].layout)
        selectionAnchor = -1
        hideEmpty = false
        viewport.contentY = 0
        slots = next[index].slots.slice()
        if (pinnedDevice) focusOn(pinnedDevice)
        slotsEdited(slots)
    }

    function validGroupName(value, ignoreIndex) {
        var name = value.trim().toLowerCase()
        return !!name && name !== defaultGroupName.toLowerCase()
            && !wallGroups.some(function(group, index) {
                return index !== ignoreIndex && group.name.toLowerCase() === name
            })
    }

    function showGroupEditor(mode) {
        groupEditor.mode = mode
        groupName.text = mode === "rename" ? wallGroups[activeGroup].name : ""
        groupEditor.open()
    }

    function editGroup(mode, value) {
        var name = value.trim()
        if (name.length > 32 || !validGroupName(name, mode === "rename" ? activeGroup : -1)) return false
        var next = snapshotGroups()
        if (mode === "rename") {
            if (!activeGroup) return false
            next[activeGroup] = {name: name, slots: slots.slice(), layout: preferences}
            wallGroups = next
            slotsEdited(slots)
            return true
        }
        if (next.length >= 24) return false
        next.push({name: name, slots: mode === "copy" ? slots.slice() : ["", "", "", ""],
                   layout: mode === "copy" ? preferences : WallLayout.settings()})
        selectGroup(next.length - 1, next)
        return true
    }

    function removeActiveGroup() {
        if (!activeGroup) return
        var groups = snapshotGroups()
        groups.splice(activeGroup, 1)
        selectGroup(0, groups)
    }

    // Freeze the batch by ID, but recheck eligibility before each dial.
    property var queue: []
    onAttemptsChanged: if (queue.length) Qt.callLater(drainQueue)
    function canBatchConnect(deviceId) {
        return canConnect(deviceId) && !isKnownOffline(deviceId) && !queue.includes(deviceId)
            && failures[deviceId] !== "credentials"
    }

    function connectBatch(devices) {
        queue = queue.concat(devices.filter(id => containsDevice(id) && canBatchConnect(id)))
        drainQueue()
    }

    function drainQueue() {
        while (visible && queue.length && Object.keys(attempts).length < 4) {
            var id = queue[0]
            queue = queue.slice(1)
            if (containsDevice(id) && canBatchConnect(id)) connectDevice(id, "")
        }
    }

    function rtcState(deviceId) {
        if (!clientManager || !(clientManager.connectedDeviceIds || []).includes(deviceId))
            return RtcStatus.Disconnected
        return clientManager.getConnectionRtcState(deviceId)
    }

    function isKnownOffline(deviceId) {
        return deviceCatalog.some(function(row) { return row.id === deviceId && row.offline === true })
    }

    function isPresenceUnknown(deviceId) {
        return deviceCatalog.some(row => row.id === deviceId && row.unknown === true)
    }

    function canConnect(deviceId) {
        var revision = connectionRevision
        if (!deviceId || attempts[deviceId] || excludedSessions.includes(deviceId) || isPresenceUnknown(deviceId)) {
            return false
        }
        var state = rtcState(deviceId)
        return state === RtcStatus.Disconnected || state === RtcStatus.Failed
    }

    Connections {
        target: wall.clientManager
        function onConnectionStateChanged(deviceId, state, hostInfo) { wall.connectionRevision++ }
        function onDisplayListChanged(deviceId, displays, activeDisplayIndex) { wall.connectionRevision++ }
        function onConnectionRemoved(deviceId) { wall.connectionRevision++ }
        function onConnectionListChanged() { wall.connectionRevision++ }
        function onHostCapabilitiesChanged() { wall.connectionRevision++ }
        function onFileTransferTasksChanged() { wall.connectionRevision++ }
    }

    function toggleChecked(deviceId) {
        checkedDevices = checkedDevices.includes(deviceId)
            ? checkedDevices.filter(function(id) { return id !== deviceId })
            : checkedDevices.concat([deviceId])
    }

    function containsDevice(deviceId) {
        return !!deviceId && slots.indexOf(deviceId) !== -1
    }

    function addDevice(deviceId, preferredSlot) {
        if (!deviceId) return false
        enlargedSlot = -1
        rotating = false
        var existing = slots.indexOf(deviceId)
        if (existing !== -1) {
            reveal(existing)
            return true
        }
        return addDevices([deviceId], preferredSlot)
    }

    function addDevices(devices, preferredSlot) {
        var entries = slots.slice()
        var seen = new Set(entries)
        var first = -1
        var start = fixedGrid ? pageStart : 0
        for (var id of devices) {
            if (!id || seen.has(id)) continue
            var index = first < 0 && preferredSlot >= start
                && preferredSlot < start + gridSize && !entries[preferredSlot]
                ? preferredSlot : findFreeSlot(entries, start)
            if (index < 0) {
                index = entries.length
                start = Math.floor(index / gridSize) * gridSize
            }
            while (entries.length <= index) entries.push("")
            entries[index] = id
            seen.add(id)
            if (first < 0) first = index
        }
        if (first < 0) return false
        enlargedSlot = -1
        rotating = false
        slots = entries
        reveal(first)
        slotsEdited(slots)
        return true
    }

    function replaceSlot(index, deviceId) {
        if (preferences.locked && slots[index]) return false
        if (index < 0 || index >= Math.max(slots.length, pageStart + gridSize)
                || (slots[index] || "") === deviceId) return false
        if (deviceId && containsDevice(deviceId)) return false
        var entries = slots.slice()
        var previous = entries[index]
        while (entries.length <= index) entries.push("")
        entries[index] = deviceId
        if (previous) queue = queue.filter(id => id !== previous)
        if (previous) checkedDevices = checkedDevices.filter(function(id) { return id !== previous })
        if (!deviceId && enlargedSlot === index) enlargedSlot = -1
        slots = trimSlots(entries)
        if (deviceId) reveal(index)
        else selectedSlot = -1
        slotsEdited(slots)
        return true
    }

    function swapSlots(first, second) {
        if (preferences.locked || first < 0 || first >= slots.length || second < 0 || second >= Math.max(slots.length, pageStart + gridSize)
                || first === second || !slots[first]) return
        var entries = slots.slice()
        while (entries.length <= second) entries.push("")
        entries[first] = entries[second]
        entries[second] = slots[first]
        selectedSlot = second
        if (enlargedSlot === first) enlargedSlot = second
        else if (enlargedSlot === second) enlargedSlot = first
        slots = trimSlots(entries)
        slotsEdited(slots)
    }

    function chooseDevice(index) {
        picker.locating = false
        picker.targetSlot = index
        picker.chosen = []
        search.text = ""
        picker.open()
    }

    onClosing: { releaseInline(); displayRouter.reset(); queue = []; rotating = false; cancelReorder(); if (inputGroup) inputGroup.stop(); finished() }
    onActiveChanged: {
        if (!active) { cancelReorder(); marquee.cancel() }
        updateInlineFocus()
    }

    readonly property var members: slots.filter(Boolean)
    readonly property int checkedHere: pageDevices.filter(id => checkedDevices.includes(id)).length
    readonly property int checkedElsewhere: checkedDevices.length - checkedHere
    readonly property var selectedPreviews: checkedDevices.filter(id => stoppableDevices.includes(id) || queue.includes(id))
    readonly property bool selecting: checkedDevices.length > 0
    readonly property bool zoomed: enlargedSlot >= 0
    readonly property bool narrow: width < 840
    readonly property bool dialogOpen: picker.visible || accessDialog.visible || groupEditor.visible
        || deleteGroup.visible || fileTransfer.visible || groupReview.visible || groupMenu.visible
        || groupSelector.popup.visible || gridSelector.popup.visible || deviceMenuOpen
        || options.visible || selectMenu.visible || moveDialog.visible || displayDialog.visible || handoff.visible || incidents.visible
    property bool deviceMenuOpen: false
    function selectWithModifiers(slot, modifiers) {
        var id = slots[slot]
        if (!id) return
        var ctrl = modifiers & Qt.ControlModifier
        if ((modifiers & Qt.ShiftModifier) && selectionAnchor >= 0 && slots[selectionAnchor]) {
            var range = slots.slice(Math.min(slot, selectionAnchor), Math.max(slot, selectionAnchor)+1).filter(Boolean)
            checkedDevices = ctrl ? checkedDevices.filter(item => !range.includes(item)).concat(range) : range
        } else {
            toggleChecked(id)
            selectionAnchor = slot
        }
        selectedSlot = slot
    }

    function selectMatching(mode) {
        checkedDevices = members.filter(function(id) {
            if (mode === "invert") return !checkedDevices.includes(id)
            if (mode === "online") return !excludedSessions.includes(id) && (rtcState(id) === RtcStatus.Connected
                || deviceCatalog.some(row => row.id === id && row.online === true))
            if (mode === "failed") return failures[id] === "failed" || rtcState(id) === RtcStatus.Failed
            return true
        })
        selectionAnchor = -1
    }

    QtObject {
        id: marquee
        property bool active: false
        property point origin
        property point cursor
        property var base: []
        property int modifiers: 0
        property bool cancelled: false
        function begin(p, mods) {
            cancelled = false
            origin = Qt.point(p.x, p.y + viewport.contentY)
            cursor = p
            base = wall.checkedDevices.slice()
            modifiers = mods
        }
        function move(p) {
            cursor = p
            var y = p.y + viewport.contentY
            if (!active && Math.hypot(p.x - origin.x, y - origin.y) < 6) return
            active = true
            var ids = WallLayout.intersecting(wall.grid, wall.slots, origin.x, origin.y, p.x, y)
            if (modifiers & Qt.ControlModifier)
                ids = base.filter(id => !ids.includes(id)).concat(ids.filter(id => !base.includes(id)))
            else if (modifiers & Qt.ShiftModifier) ids = base.filter(id => !ids.includes(id)).concat(ids)
            if (wall.checkedDevices.join(",") !== ids.join(",")) wall.checkedDevices = ids
        }
        function cancel() {
            cancelled = true
            if (active) wall.checkedDevices = base
            active = false
        }
    }
    Timer {
        interval: 35
        repeat: true
        running: marquee.active && wall.scrolling
        onTriggered: {
            var step = marquee.cursor.y < 24 ? -18 : marquee.cursor.y > viewport.height - 24 ? 18 : 0
            if (!step) return
            viewport.contentY = Math.max(0, Math.min(viewport.contentHeight - viewport.height, viewport.contentY + step))
            marquee.move(marquee.cursor)
        }
    }
    Shortcut {
        sequence: StandardKey.SelectAll
        enabled: !wall.dialogOpen && !wall.zoomed
        onActivated: wall.selectMatching("all")
    }
    Shortcut {
        sequences: ["Ctrl++", "Ctrl+="]
        enabled: !wall.dialogOpen && !wall.zoomed
        onActivated: wall.zoomBy(32)
    }
    Shortcut {
        sequence: "Ctrl+-"
        enabled: !wall.dialogOpen && !wall.zoomed
        onActivated: wall.zoomBy(-32)
    }
    Shortcut {
        sequence: "Ctrl+0"
        enabled: !wall.dialogOpen && !wall.zoomed
        onActivated: wall.updatePreferences({mode: "auto"})
    }
    readonly property var visibleTileSizes: {
        var sizes = {}
        if (visibility === Window.Minimized || !visible) return sizes
        if (zoomed) {
            sizes[focusId] = {width: viewport.width, height: viewport.height - headerSize}
            if (railVisible) {
                for (var i = 0; i < members.length; ++i) {
                    var offset = i * strip.step - (railRight ? strip.contentY - strip.originY : strip.contentX - strip.originX)
                    if (offset >= (railRight ? strip.height : strip.width)) break
                    if (offset + strip.step > 0 && members[i] !== focusId)
                        sizes[members[i]] = {width: railRight ? strip.width : strip.step, height: railRight ? strip.step : strip.height}
                }
            }
        } else {
            for (var j = 0; j < grid.indices.length; ++j) {
                var y = Math.floor(j / grid.cols) * grid.stepY - viewport.contentY
                var id = slots[grid.indices[j]]
                if (id && y < viewport.height && y + grid.stepY > 0)
                    sizes[id] = {width: WallLayout.columnStep(grid, j) - 16, height: grid.stepY - 8 - headerSize}
            }
        }
        return sizes
    }
    WallDisplayRouter {
        id: displayRouter
        manager: wall.clientManager
        sources: wall.displaySources
        owned: wall.previewSessions
        members: wall.members
        excluded: wall.excludedSessions
        visibleIds: Object.keys(wall.visibleTileSizes)
        onReleased: alias => streamPolicy.forget(alias)
    }
    WallStreamPolicy {
        id: streamPolicy
        clientManager: wall.clientManager
        sessions: {
            var entries = {}
            for (var id of Object.keys(wall.previewSessions))
                if (wall.containsDevice(id) && !wall.excludedSessions.includes(id)) entries[id] = wall.previewSessions[id]
            return entries
        }
        pixelRatio: wall.screen ? wall.screen.devicePixelRatio : 1
        tileSizes: wall.visibleTileSizes
        visibleDevices: Object.keys(wall.visibleTileSizes)
        focusedDevice: wall.zoomed ? wall.focusId : ""
        preset: wall.qualityPreset
        previewFps: wall.previewFps
        bandwidthMbps: wall.bandwidthMbps
    }

    function stopPreviews(ids) {
        var targets = ids.slice()
        queue = queue.filter(id => !targets.includes(id))
        stopGroup(targets)
    }

    function selectPage() {
        var other = checkedDevices.filter(id => !pageDevices.includes(id))
        checkedDevices = checkedHere === pageDevices.length ? other : other.concat(pageDevices)
    }

    function changeFocus(step) {
        if (!zoomed || !members.length) return
        var index = (members.indexOf(slots[enlargedSlot]) + step + members.length) % members.length
        var slot = slots.indexOf(members[index])
        focusOn(slots[slot])
    }

    function toggleFullScreen() {
        if (visibility === Window.FullScreen) {
            if (wasMaximized) showMaximized()
            else showNormal()
        } else {
            wasMaximized = visibility === Window.Maximized
            showFullScreen()
        }
    }

    function findDevice() {
        picker.locating = true
        search.text = ""
        picker.open()
    }

    // Rotation never dials a host. Stop before the operator can act on a moving target.
    onDialogOpenChanged: { if (dialogOpen) rotating = false; updateInlineFocus() }
    onSelectingChanged: if (selecting) rotating = false
    onReorderingDeviceChanged: if (reorderingDevice) rotating = false
    readonly property var issues: members.filter(function(id) {
        var revision = connectionRevision
        return failures[id] || rtcState(id) === RtcStatus.Failed || isKnownOffline(id)
                || ["stalled", "unresponsive"].includes(streamPolicy.health[id])
    })
    function askForCode(id) {
        if (containsDevice(id) && failures[id] === "credentials") {
            accessDialog.deviceId = id
            accessDialog.open()
        }
    }
    WallIncidents {
        id: incidents
        wall: wallWindow
        health: streamPolicy.health
        refresh: id => streamPolicy.refreshPreview(id)
    }
    property var previousIssues: []
    onIssuesChanged: {
        if (rotating && pauseOnError) {
            var id = issues.find(device => !previousIssues.includes(device))
            if (id) {
                rotating = false
                if (zoomed) focusOn(id)
                else reveal(slots.indexOf(id))
            }
        }
        previousIssues = issues
    }
    onGridSizeChanged: if (!zoomed) rotating = false
    Timer {
        interval: wall.rotationSeconds * 1000
        repeat: true
        running: wall.rotating && wall.visible && wall.visibility !== Window.Minimized
        onTriggered: {
            if (wall.zoomed) wall.changeFocus(1)
            else wall.setPage((wall.pageIndex + 1) % wall.pageCount)
        }
    }

    Shortcut {
        sequence: "Escape"
        enabled: !wall.dialogOpen && (marquee.active || !!wall.reorderingDevice || wall.zoomed || wall.selecting
                  || wall.rotating || wall.visibility === Window.FullScreen)
        onActivated: {
            if (wall.inlineActive || takeover.pending) wall.releaseInline()
            else if (marquee.active) marquee.cancel()
            else if (wall.reorderingDevice) wall.cancelReorder()
            else if (wall.zoomed) wall.enlargedSlot = -1
            else if (wall.selecting) wall.checkedDevices = []
            else if (wall.rotating) wall.rotating = false
            else wall.toggleFullScreen()
        }
    }
    Shortcut {
        sequence: "F11"
        enabled: !wall.dialogOpen
        onActivated: wall.toggleFullScreen()
    }
    Shortcut {
        sequence: StandardKey.Find
        enabled: !wall.dialogOpen && !wall.zoomed && wall.members.length > 0
        onActivated: wall.findDevice()
    }
    Shortcut {
        sequence: "PgUp"
        enabled: !wall.dialogOpen && !wall.reorderingDevice
        onActivated: { wall.rotating = false; wall.zoomed ? wall.changeFocus(-1) : wall.setPage(wall.pageIndex - 1) }
    }
    Shortcut {
        sequence: "PgDown"
        enabled: !wall.dialogOpen && !wall.reorderingDevice
        onActivated: { wall.rotating = false; wall.zoomed ? wall.changeFocus(1) : wall.setPage(wall.pageIndex + 1) }
    }

    component WallButton: QDButton {
        id: button
        property string hint: ""
        property bool pauseOnPress: true
        onPressedChanged: if (pressed && pauseOnPress) wall.rotating = false
        implicitWidth: Math.max(32, contentItem.implicitWidth + leftPadding + rightPadding)
        implicitHeight: 32
        leftPadding: wall.narrow ? 7 : 10
        rightPadding: leftPadding
        topPadding: 2
        bottomPadding: 2
        buttonType: QDButton.Type.Secondary
        Accessible.name: text || hint
        QDToolTip {
            visible: button.hovered && !!button.hint
            text: button.hint
        }
    }

    ColumnLayout {
        anchors.fill: parent
        anchors.margins: wall.immersive ? 0 : Theme.spacingMedium
        spacing: Theme.spacingSmall

        RowLayout {
            Layout.fillWidth: true
            spacing: 6
            visible: !wall.zoomed && !wall.immersive
            QDComboBox {
                id: groupSelector
                objectName: "quickdeskWallGroupSelector"
                Layout.preferredWidth: wall.narrow ? 136 : 184
                contentItem: QDText {
                    text: groupSelector.displayText
                    textFormat: Text.PlainText
                    verticalAlignment: Text.AlignVCenter
                    elide: Text.ElideMiddle
                }
                Layout.minimumWidth: 105
                Layout.preferredHeight: 34
                Accessible.name: qsTr("Wall Group")
                model: wall.wallGroups.map(group => group.name || wall.defaultGroupName)
                currentIndex: wall.activeGroup
                onActivated: function(index) {
                    if (index !== wall.activeGroup) wall.selectGroup(index)
                }
                QDToolTip {
                    visible: groupSelector.hovered && !groupSelector.popup.visible
                    text: groupSelector.currentText
                }
            }
            WallButton {
                objectName: "quickdeskWallGroups"
                text: wall.narrow ? "" : qsTr("Manage Groups")
                iconText: wall.narrow ? FluentIconGlyph.settingsGlyph : ""
                hint: qsTr("Manage Groups")
                onClicked: groupMenu.open()
                QDMenu {
                    id: groupMenu
                    keyboardNavigation: true
                    y: parent.height
                    width: 230
                    QDMenuItem {
                        text: qsTr("New Empty Group")
                        enabled: wall.wallGroups.length < 24
                        onTriggered: wall.showGroupEditor("new")
                    }
                    QDMenuItem {
                        text: qsTr("Save Current as Group")
                        enabled: wall.wallGroups.length < 24
                        onTriggered: wall.showGroupEditor("copy")
                    }
                    QDMenuItem {
                        text: qsTr("Rename Group")
                        enabled: wall.activeGroup > 0
                        onTriggered: wall.showGroupEditor("rename")
                    }
                    QDMenuItem {
                        text: qsTr("Delete Group")
                        enabled: wall.activeGroup > 0
                        onTriggered: deleteGroup.open()
                    }
                }
            }
            WallButton {
                objectName: "quickdeskWallFind"
                visible: wall.members.length > 0
                iconText: FluentIconGlyph.searchGlyph
                hint: qsTr("Find in group") + " (Ctrl+F)"
                onClicked: wall.findDevice()
            }
            Item { Layout.fillWidth: true }
            QDComboBox {
                id: gridSelector
                objectName: "quickdeskWallGridSelector"
                Accessible.name: qsTr("Grid")
                Layout.preferredWidth: wall.narrow ? 118 : 132
                Layout.minimumWidth: 118
                Layout.preferredHeight: 34
                model: [qsTr("Auto fit"), qsTr("Free zoom")]
                    .concat(WallLayout.presets.map(p => p[0] + " × " + p[1])).concat([qsTr("Custom…")])
                currentIndex: layoutIndex
                readonly property int layoutIndex: {
                    if (!wall.fixedGrid) return wall.scrolling ? 1 : 0
                    var index = WallLayout.presets.findIndex(p => p[0] === wall.preferences.cols && p[1] === wall.preferences.rows)
                    return index < 0 ? count - 1 : index + 2
                }
                contentItem: QDText {
                    text: wall.fixedGrid ? wall.preferences.cols + " × " + wall.preferences.rows : gridSelector.displayText
                    verticalAlignment: Text.AlignVCenter
                    horizontalAlignment: Text.AlignHCenter
                }
                onActivated: index => {
                    if (index < 2) wall.updatePreferences({mode: index ? "free" : "auto"})
                    else if (index === count - 1) {
                        currentIndex = Qt.binding(() => gridSelector.layoutIndex)
                        options.edit()
                    }
                    else {
                        var pair = WallLayout.presets[index-2]
                        wall.updatePreferences({mode: "fixed", cols: pair[0], rows: pair[1]})
                    }
                }
            }
            WallButton {
                objectName: "quickdeskWallOptions"
                iconText: FluentIconGlyph.equalizerGlyph
                hint: qsTr("Wall settings")
                onClicked: options.edit()
            }
            WallButton {
                visible: wall.members.length > 0
                text: wall.narrow ? "" : qsTr("Add Device")
                hint: qsTr("Add Device")
                iconText: FluentIconGlyph.addGlyph
                onClicked: wall.chooseDevice(wall.freeSlot)
            }
            WallButton {
                objectName: "quickdeskWallStart"
                readonly property var targets: (wall.selecting ? wall.checkedDevices : wall.members)
                    .filter(id => wall.canBatchConnect(id))
                visible: targets.length > 0
                text: wall.selecting ? qsTr("Connect Selected (%1)").arg(targets.length) : qsTr("Connect Group")
                hint: qsTr("Preview %1 devices. Offline devices and devices with unknown status are skipped.").arg(targets.length)
                buttonType: QDButton.Type.Primary
                onClicked: wall.connectBatch(targets)
            }
            WallButton {
                iconText: wall.visibility === Window.FullScreen ? FluentIconGlyph.backToWindowGlyph : FluentIconGlyph.fullScreenGlyph
                hint: qsTr("Toggle full screen") + " (F11)"
                onClicked: wall.toggleFullScreen()
            }
        }

        RowLayout {
            Layout.fillWidth: true
            visible: !wall.zoomed && wall.members.length > 0 && !wall.immersive
            Layout.preferredHeight: 32
            spacing: 6
            QDCheckBox {
                objectName: "quickdeskWallSelectPage"
                text: wall.narrow ? "" : qsTr("Select page")
                Accessible.name: qsTr("Select page")
                padding: 4
                checkable: false
                enabled: wall.pageDevices.length > 0
                checkState: !wall.checkedHere ? Qt.Unchecked
                    : wall.checkedHere === wall.pageDevices.length ? Qt.Checked : Qt.PartiallyChecked
                onPressed: wall.rotating = false
                onClicked: wall.selectPage()
                QDToolTip { visible: parent.hovered; text: qsTr("Select page") }
            }
            WallButton {
                objectName: "quickdeskWallSelectMore"
                iconText: FluentIconGlyph.chevronDownGlyph
                implicitWidth: 26
                hint: qsTr("Select devices")
                onClicked: selectMenu.open()
                QDMenu {
                    id: selectMenu
                    width: 240
                    y: parent.height
                    keyboardNavigation: true
                    QDMenuItem { text: qsTr("Select group") + "  Ctrl+A"; onTriggered: wall.selectMatching("all") }
                    QDMenuItem { text: qsTr("Invert selection"); onTriggered: wall.selectMatching("invert") }
                    QDMenuItem { text: qsTr("Select online"); onTriggered: wall.selectMatching("online") }
                    QDMenuItem { text: qsTr("Select failed"); onTriggered: wall.selectMatching("failed") }
                }
            }
            QDText {
                visible: !wall.selecting
                Layout.leftMargin: wall.narrow ? 0 : 8
                Layout.rightMargin: wall.narrow ? 0 : 4
                text: qsTr("%1 devices").arg(wall.members.length)
                font.weight: Font.DemiBold
            }
            QDText {
                id: summary
                objectName: "quickdeskWallGroupStatus"
                Layout.fillWidth: true
                Layout.minimumWidth: 0
                elide: Text.ElideRight
                color: wall.selecting ? Theme.text : Theme.textSecondary
                text: {
                    if (wall.selecting)
                        return qsTr("%1 devices selected").arg(wall.checkedDevices.length)
                            + (wall.checkedElsewhere ? qsTr(" · %1 on other pages").arg(wall.checkedElsewhere) : "")
                    var status = wall.groupStatus
                    var labels = []
                    if (status.connected) labels.push(qsTr("Connected: %1").arg(status.connected))
                    if (status.idle) labels.push(qsTr("Not connected: %1").arg(status.idle))
                    if (status.offline) labels.push(qsTr("Offline: %1").arg(status.offline))
                    if (status.unknown) {
                        labels.push(qsTr("Status unknown: %1").arg(status.unknown))
                    }
                    if (status.failed) labels.push(qsTr("Failed: %1").arg(status.failed))
                    if (status.pending) labels.push(qsTr("Connecting: %1").arg(status.pending))
                    if (status.credentials) labels.push(qsTr("Needs Code: %1").arg(status.credentials))
                    if (status.unavailable) labels.push(qsTr("Unavailable: %1").arg(status.unavailable))
                    return labels.join(" · ")
                }
                HoverHandler { id: summaryHover }
                QDToolTip { visible: summaryHover.hovered && summary.truncated; text: summary.text }
            }
            WallButton {
                visible: wall.selecting
                text: wall.narrow ? "" : qsTr("Clear selection")
                hint: qsTr("Clear selection")
                iconText: wall.narrow ? FluentIconGlyph.cancelGlyph : ""
                onClicked: wall.checkedDevices = []
            }
            WallButton {
                objectName: "quickdeskWallStopSelected"
                visible: wall.selectedPreviews.length > 0
                text: wall.narrow ? "" : hint
                hint: qsTr("Stop selected (%1)").arg(wall.selectedPreviews.length)
                iconText: wall.narrow ? FluentIconGlyph.stopGlyph : ""
                onClicked: wall.stopPreviews(wall.selectedPreviews)
            }
            WallButton {
                text: qsTr("Group Control")
                objectName: "quickdeskWallGroupControl"
                visible: wall.inputGroup !== null && wall.checkedDevices.length >= 2
                onClicked: wall.reviewGroupControl()
            }
            WallButton {
                text: qsTr("Send Files")
                visible: wall.selecting && !wall.fileBatch.activeCount
                onClicked: wall.reviewFileTargets()
            }
            WallButton {
                text: wall.narrow && wall.selecting ? "" : hint
                iconText: wall.narrow && wall.selecting ? FluentIconGlyph.folderGlyph : ""
                hint: wall.fileBatch.activeCount
                    ? qsTr("File Transfers (%1)").arg(wall.fileBatch.activeCount) : qsTr("File Transfers")
                visible: wall.fileBatch.rows.length > 0
                onClicked: fileTransfer.showTransfers()
            }
            WallButton {
                objectName: "quickdeskWallIncidentsButton"
                iconText: wall.issues.length ? FluentIconGlyph.warningGlyph : FluentIconGlyph.actionCenterNotificationGlyph
                visible: !wall.selecting
                hint: qsTr("Incidents")
                text: !wall.issues.length ? "" : wall.narrow ? String(wall.issues.length)
                    : qsTr("Incidents · %1").arg(wall.issues.length)
                onClicked: incidents.open()
            }
            WallButton {
                text: qsTr("Retry Failed")
                visible: !wall.selecting && wall.retryDevices.length > 0
                onClicked: wall.connectBatch(wall.retryDevices)
            }
            WallButton {
                text: qsTr("Stop Group Previews")
                visible: !wall.selecting && (wall.stoppableDevices.length > 0 || wall.queue.length > 0)
                hint: qsTr("Controls and file transfers stay connected")
                onClicked: wall.stopPreviews(wall.members)
            }
            WallButton {
                objectName: "quickdeskWallFit"
                visible: wall.fixedGrid && !wall.selecting && (wall.hideEmpty || wall.pageDevices.length < wall.gridSize)
                text: wall.narrow ? "" : hint
                hint: wall.hideEmpty ? qsTr("Show empty slots") : qsTr("Hide empty slots")
                iconText: wall.hideEmpty ? FluentIconGlyph.gridViewGlyph : FluentIconGlyph.fitPageGlyph
                onClicked: wall.hideEmpty = !wall.hideEmpty
            }
            QDText {
                visible: !wall.narrow && !wall.selecting && !wall.inlineActive
                text: qsTr("View only")
                color: Theme.textSecondary
                type: QDText.Type.Caption
            }
        }

        RowLayout {
            visible: wall.scrolling && !wall.zoomed && !wall.immersive
            Layout.fillWidth: true
            WallButton { text: "−"; onClicked: wall.zoomBy(-32) }
            QDSlider {
                objectName: "quickdeskWallZoom"
                from: 180
                to: 960
                stepSize: 4
                value: wall.preferences.size
                Layout.fillWidth: true
                onMoved: wall.updatePreferences({size: value})
            }
            WallButton { text: "+"; onClicked: wall.zoomBy(32) }
            QDText {
                text: Math.round(wall.grid.stepX - 16) + " × " + Math.round(wall.grid.stepY - 8 - wall.headerSize)
                color: Theme.textSecondary
            }
            WallButton { text: qsTr("Auto fit"); hint: "Ctrl+0"; onClicked: wall.updatePreferences({mode: "auto"}) }
        }

        RowLayout {
            Layout.fillWidth: true
            visible: wall.zoomed && !wall.immersive
            WallButton {
                text: qsTr("Back to Grid")
                onClicked: wall.enlargedSlot = -1
            }
            WallButton {
                objectName: "quickdeskWallTakeOver"
                visible: wall.mayTakeOver || wall.inlineActive
                text: wall.inlineActive ? qsTr("Release control") : takeover.pending ? qsTr("Requesting…") : qsTr("Take control")
                buttonType: wall.inlineActive ? QDButton.Type.Danger : QDButton.Type.Primary
                onClicked: wall.inlineActive || takeover.pending ? wall.releaseInline() : wall.startInline()
            }
            QDText {
                visible: !wall.narrow || wall.inlineDenied
                Layout.fillWidth: wall.inlineActive
                Layout.minimumWidth: 0
                elide: Text.ElideMiddle
                textFormat: Text.PlainText
                text: wall.inlineDenied ? qsTr("Control unavailable") : wall.inlineActive
                    ? wall.nameFor(wall.inlineDevice) : qsTr("View only")
                color: wall.inlineDenied ? Theme.error : Theme.textSecondary
            }
            WallButton {
                iconText: wall.pinnedDevice === wall.focusId ? FluentIconGlyph.unpinGlyph : FluentIconGlyph.pinGlyph
                hint: wall.pinnedDevice === wall.focusId ? qsTr("Unpin device") : qsTr("Pin device")
                onClicked: wall.togglePin()
            }
            WallButton {
                iconText: FluentIconGlyph.equalizerGlyph
                hint: qsTr("Wall settings")
                onClicked: options.edit()
            }
            Item { Layout.fillWidth: true }
            WallButton {
                objectName: "quickdeskWallFocusRotation"
                visible: !wall.inlineActive && wall.members.length > 1 && !wall.pinnedDevice && !wall.selecting
                pauseOnPress: false
                text: wall.narrow ? "" : hint
                iconText: wall.narrow ? FluentIconGlyph.slideshowGlyph : ""
                hint: wall.rotating ? qsTr("Pause rotation") : qsTr("Auto page · %1 s").arg(wall.rotationSeconds)
                onClicked: wall.rotating = !wall.rotating
            }
            WallButton {
                visible: wall.members.length > 1
                text: qsTr("Previous device")
                onClicked: wall.changeFocus(-1)
            }
            WallButton {
                visible: wall.members.length > 1
                text: qsTr("Next device")
                onClicked: wall.changeFocus(1)
            }
            WallButton {
                iconText: wall.visibility === Window.FullScreen ? FluentIconGlyph.backToWindowGlyph : FluentIconGlyph.fullScreenGlyph
                hint: qsTr("Toggle full screen") + " (F11)"
                onClicked: wall.toggleFullScreen()
            }
        }

        Rectangle {
            Layout.fillWidth: true
            Layout.fillHeight: true
            color: Theme.surface
            radius: Theme.radiusMedium
            visible: !wall.members.length
            ColumnLayout {
                anchors.centerIn: parent
                spacing: Theme.spacingMedium
                QDText {
                    Layout.alignment: Qt.AlignHCenter
                    text: FluentIconGlyph.gridViewGlyph
                    font.family: "Segoe Fluent Icons"
                    font.pixelSize: 36
                    color: Theme.textSecondary
                }
                QDText {
                    Layout.alignment: Qt.AlignHCenter
                    type: QDText.Type.Title
                    text: qsTr("No devices in this group")
                }
                QDText {
                    Layout.alignment: Qt.AlignHCenter
                    text: qsTr("Add devices first, then start previews when you are ready.")
                    color: Theme.textSecondary
                }
                WallButton {
                    Layout.alignment: Qt.AlignHCenter
                    text: qsTr("Add Device")
                    buttonType: QDButton.Type.Primary
                    iconText: FluentIconGlyph.addGlyph
                    onClicked: wall.chooseDevice(wall.freeSlot)
                }
            }
        }

        Item {
            id: canvas
            Layout.fillWidth: true
            Layout.fillHeight: true
            Layout.minimumHeight: 0
            Layout.minimumWidth: 0
            visible: wall.members.length > 0
            property real stripSize: !wall.railVisible ? 0
                : Math.round((wall.railRight ? width : height) * wall.preferences.ratio)
            Flickable {
                id: viewport
                objectName: "quickdeskWallViewport"
                width: canvas.width - (wall.railRight && wall.railVisible ? canvas.stripSize + 8 : 0)
                height: canvas.height - (!wall.railRight && wall.railVisible ? canvas.stripSize + 8 : 0)
                contentWidth: width
                contentHeight: wall.scrolling && !wall.zoomed ? Math.max(height, wall.grid.rows * wall.grid.stepY - 8) : height
                interactive: wall.scrolling && !wall.zoomed && !marquee.active && !wall.reorderingDevice
                clip: true
                boundsBehavior: Flickable.StopAtBounds
                ScrollBar.vertical: QDScrollBar {}
                onWidthChanged: resizeTimer.restart()
                onHeightChanged: resizeTimer.restart()
                WheelHandler {
                    acceptedModifiers: Qt.ControlModifier
                    enabled: !wall.zoomed
                    onWheel: function(event) {
                        wall.zoomBy(event.angleDelta.y > 0 ? 24 : -24)
                        event.accepted = true
                    }
                }
                // Free zoom uses a sliding set of delegates with a row of overscan.
                // The marquee tracks content coordinates across recycled rows.
                readonly property int rowStart: wall.scrolling && !wall.zoomed ? Math.max(0,
                    Math.floor(contentY / wall.grid.stepY) - 1) * wall.grid.cols : 0
                readonly property int limit: wall.scrolling && !wall.zoomed
                    ? Math.min(wall.grid.indices.length, rowStart + (Math.ceil(height / wall.grid.stepY) + 3) * wall.grid.cols)
                    : wall.grid.indices.length
                Repeater {
                    id: tileRepeater
                    model: wall.zoomed && wall.scrolling ? 1 : Math.max(0, viewport.limit - viewport.rowStart)
                    delegate: Rectangle {
                        id: tile
                        objectName: "quickdeskWallSlot-" + slotIndex
                        required property int index
                        readonly property int visualIndex: viewport.rowStart + index
                        readonly property int slotIndex: wall.zoomed && wall.scrolling ? wall.enlargedSlot
                            : wall.grid.indices[visualIndex] ?? -1
                        readonly property string deviceId: wall.slots[slotIndex] || ""
                        readonly property bool compact: width < 300
                        readonly property bool showHeader: !wall.immersive || wall.immersiveNames || tileHover.hovered
                        readonly property string roleName: wall.inputGroup && wall.inputGroup.roleFor
                            ? wall.inputGroup.roleFor(deviceId) : ""
                        readonly property real columnStep: WallLayout.columnStep(wall.grid, visualIndex)
                        x: wall.zoomed ? 0 : Math.round((visualIndex % wall.grid.cols) * columnStep)
                        y: wall.zoomed ? 0 : Math.round(Math.floor(visualIndex / wall.grid.cols) * wall.grid.stepY)
                        width: wall.zoomed ? viewport.width : Math.round(columnStep) - 8
                        height: wall.zoomed ? viewport.height : Math.round(wall.grid.stepY) - 8
                        readonly property bool queued: wall.queue.includes(deviceId)
                        readonly property bool canSwitchDisplay: controlAvailable && displayRouter.available(deviceId)
                            && (wall.displaySources[deviceId]?.count || 0) > 1 && !wall.excludedSessions.includes(deviceId)
                        readonly property bool showAction: connectAvailable && height >= 120
                            && (!wall.isKnownOffline(deviceId) || !!wall.failures[deviceId] || !!wall.attempts[deviceId])
                        readonly property bool controlAvailable: previewLoader.item && previewLoader.item.sessionState === "connected"
                            && !streamPolicy.recovery[deviceId]
                        readonly property bool connectAvailable: !!wall.attempts[deviceId] || wall.canConnect(deviceId)
                        readonly property string connectText: queued || wall.attempts[deviceId] ? qsTr("Cancel Connection")
                            : wall.failures[deviceId] === "credentials" ? qsTr("Enter Access Code")
                            : wall.failures[deviceId] ? qsTr("Retry") : qsTr("Connect")

                        function requestConnection() {
                            if (queued) wall.queue = wall.queue.filter(id => id !== deviceId)
                            else if (wall.attempts[deviceId]) wall.cancelConnection(deviceId)
                            else if (wall.failures[deviceId] === "credentials") {
                                accessDialog.deviceId = deviceId
                                accessDialog.open()
                            } else wall.connectDevice(deviceId, "")
                        }
                        visible: slotIndex >= 0 && (!wall.zoomed || wall.enlargedSlot === slotIndex)
                        radius: Theme.radiusSmall
                        color: deviceId || tileHover.hovered ? Theme.surface : Qt.tint(Theme.background, Qt.rgba(Theme.text.r, Theme.text.g, Theme.text.b, 0.018))
                        border.width: wall.checkedDevices.includes(tile.deviceId) ? 2 : 1
                        border.color: wall.reorderTarget === slotIndex || wall.selectedSlot === slotIndex || wall.checkedDevices.includes(tile.deviceId) ? Theme.primary : tileHover.hovered ? Theme.borderHover : Theme.border
                        clip: true

                        HoverHandler { id: tileHover }
                        QDText {
                            visible: !wall.immersive && !tile.deviceId && !tileHover.hovered && wall.reorderTarget !== tile.slotIndex
                            anchors.left: parent.left
                            anchors.top: parent.top
                            anchors.margins: 12
                            text: String(tile.slotIndex + 1).padStart(2, "0")
                            type: QDText.Type.Caption
                            color: Theme.textSecondary
                            opacity: 0.55
                        }
                        Button {
                            anchors.fill: parent
                            visible: !tile.deviceId && !wall.immersive
                            Accessible.name: qsTr("Add Device")
                            background: null
                            contentItem: QDText {
                                horizontalAlignment: Text.AlignHCenter
                                verticalAlignment: Text.AlignVCenter
                                color: Theme.textSecondary
                                opacity: tileHover.hovered || parent.visualFocus ? 1 : 0.35
                                text: tileHover.hovered || parent.visualFocus ? "+  " + qsTr("Add Device") : "+"
                                font.pixelSize: tileHover.hovered || parent.visualFocus ? 14 : 24
                            }
                            onPressed: wall.rotating = false
                            onClicked: wall.chooseDevice(tile.slotIndex)
                            HoverHandler { cursorShape: Qt.PointingHandCursor }
                        }

                        ColumnLayout {
                            anchors.fill: parent
                            anchors.margins: wall.immersive ? 1 : 4
                            visible: !!tile.deviceId
                            spacing: Theme.spacingXSmall

                            RowLayout {
                                Layout.fillWidth: true
                                visible: tile.showHeader && (tile.height >= 95 || tileHover.hovered)
                                QDCheckBox {
                                    objectName: "quickdeskWallSelect-" + tile.deviceId
                                    text: ""
                                    padding: 4
                                    spacing: 0
                                    visible: !wall.zoomed && !wall.immersive
                                    Accessible.name: qsTr("Select %1").arg(wall.nameFor(tile.deviceId))
                                    checkable: false
                                    checked: wall.checkedDevices.includes(tile.deviceId)
                                    onPressed: wall.rotating = false
                                    onClicked: wall.selectWithModifiers(tile.slotIndex, Qt.ControlModifier)
                                }
                                Item {
                                    Layout.fillWidth: true
                                    Layout.preferredHeight: tileName.implicitHeight
                                    QDText {
                                        id: tileName
                                        anchors.fill: parent
                                        text: tile.deviceId ? wall.nameFor(tile.deviceId) : ""
                                        textFormat: Text.PlainText
                                        elide: Text.ElideMiddle
                                        verticalAlignment: Text.AlignVCenter
                                        color: Theme.text
                                    }
                                    MouseArea {
                                        id: reorderGrip
                                        objectName: "quickdeskWallDrag-" + tile.deviceId
                                        anchors.fill: parent
                                        enabled: !!tile.deviceId && !wall.zoomed && !wall.preferences.locked && !wall.immersive
                                        hoverEnabled: true
                                        cursorShape: pressed ? Qt.ClosedHandCursor : Qt.OpenHandCursor
                                        preventStealing: true
                                        property point origin
                                        property string pressedDevice: ""
                                        property bool started: false
                                        QDToolTip {
                                            visible: reorderGrip.enabled && reorderGrip.containsMouse && !reorderGrip.pressed
                                            tipDelay: 600
                                            text: tileName.text + " · " + tile.deviceId + "\n" + qsTr("Drag to reorder")
                                        }
                                        function toWall(mouse) {
                                            return mapToItem(wall.contentItem, mouse.x, mouse.y)
                                        }
                                        onPressed: function(mouse) {
                                            wall.rotating = false
                                            origin = toWall(mouse)
                                            pressedDevice = tile.deviceId
                                            started = false
                                        }
                                        onPositionChanged: function(mouse) {
                                            if (!pressed || pressedDevice !== tile.deviceId) return
                                            var point = toWall(mouse)
                                            if (!started && Math.hypot(point.x - origin.x, point.y - origin.y) >= 8) {
                                                started = true
                                                wall.reorderingDevice = pressedDevice
                                                wall.reorderGroup = wall.activeGroup
                                            }
                                            if (wall.reorderingDevice === pressedDevice) wall.moveReorderPointer(point)
                                        }
                                        onReleased: function(mouse) {
                                            var point = toWall(mouse)
                                            if (started && wall.reorderingDevice === pressedDevice) wall.finishReorder(point)
                                            else if (!started && containsMouse) wall.selectedSlot = tile.slotIndex
                                        }
                                        onCanceled: wall.cancelReorder()
                                    }
                                }
                                QDText {
                                    visible: tile.roleName !== "" || wall.pinnedDevice === tile.deviceId
                                    text: tile.roleName === "source" ? qsTr("Source") : tile.roleName === "follower"
                                        ? qsTr("Follower") : FluentIconGlyph.pinGlyph
                                    font.family: tile.roleName ? Theme.fontFamily : "Segoe Fluent Icons"
                                    color: Theme.primary
                                    type: QDText.Type.Caption
                                }
                                Rectangle {
                                    width: 7
                                    height: 7
                                    radius: 4
                                    color: previewLoader.item && previewLoader.item.live ? Theme.success
                                        : wall.attempts[tile.deviceId] || tile.controlAvailable || tile.queued ? Theme.warning
                                        : wall.failures[tile.deviceId] ? Theme.error
                                        : wall.isKnownOffline(tile.deviceId) || wall.isPresenceUnknown(tile.deviceId) ? Theme.warning : Theme.textSecondary
                                }
                                WallButton {
                                    text: qsTr("Open Control")
                                    implicitHeight: 26
                                    visible: !tile.compact && tile.controlAvailable && !wall.immersive
                                    onClicked: wall.takeControl(tile.deviceId)
                                }
                                WallButton {
                                    visible: !wall.immersive
                                    objectName: "quickdeskWallActions-" + tile.deviceId
                                    iconText: FluentIconGlyph.moreGlyph
                                    implicitHeight: 28
                                    implicitWidth: 32
                                    Accessible.name: qsTr("Device Actions")
                                    onClicked: actionMenu.open()
                                    QDMenu {
                                        id: actionMenu
                                        keyboardNavigation: true
                                        onAboutToShow: wall.deviceMenuOpen = true
                                        onAboutToHide: wall.deviceMenuOpen = false
                                        width: 234
                                        x: parent.width - width
                                        y: {
                                            var at = parent.mapToItem(wall.contentItem, 0, 0).y
                                            return Math.max(-at, Math.min(parent.height, wall.height - at - implicitHeight))
                                        }
                                        QDMenuItem {
                                            text: qsTr("Open Control")
                                            visible: tile.controlAvailable
                                            onTriggered: wall.takeControl(tile.deviceId)
                                        }
                                        QDMenuItem {
                                            text: tile.connectText
                                            visible: tile.connectAvailable
                                            onTriggered: tile.requestConnection()
                                        }
                                        QDMenuItem {
                                            text: qsTr("Choose display")
                                            visible: tile.canSwitchDisplay
                                            onTriggered: displayDialog.choose(tile.deviceId)
                                        }
                                        QDMenuItem {
                                            text: qsTr("Refresh video")
                                            visible: !!wall.previewSessions[tile.deviceId] && streamPolicy.helperReady
                                            onTriggered: streamPolicy.refreshPreview(tile.deviceId)
                                        }
                                        QDMenuItem {
                                            text: qsTr("Stop preview")
                                            visible: wall.stoppableDevices.includes(tile.deviceId) && !wall.attempts[tile.deviceId]
                                            onTriggered: wall.stopPreviews([tile.deviceId])
                                        }
                                        QDMenuItem {
                                            text: qsTr("Move on Screen Wall")
                                            visible: !wall.zoomed && !wall.preferences.locked
                                            onTriggered: { wall.moveSource = tile.slotIndex; moveDialog.open() }
                                        }
                                        QDMenuItem {
                                            text: qsTr("Show source")
                                            visible: !!tile.roleName
                                            onTriggered: wall.inputGroup.showSource()
                                        }
                                        QDMenuItem {
                                            text: qsTr("Make Source")
                                            visible: tile.roleName === "follower"
                                            onTriggered: wall.inputGroup.switchSource(tile.deviceId)
                                        }
                                        QDMenuItem {
                                            text: qsTr("Remove from Screen Wall")
                                            visible: !wall.preferences.locked
                                            isDestructive: true
                                            onTriggered: wall.replaceSlot(tile.slotIndex, "")
                                        }
                                    }
                                }
                            }

                            // Create a fresh sink for a different device: never leave an
                            // old device's pixels under a new card label.
                            Loader {
                                id: previewLoader
                                Layout.fillWidth: true
                                Layout.fillHeight: true
                                property string boundDevice: tile.deviceId
                                sourceComponent: boundDevice ? passivePreview : null
                                onBoundDeviceChanged: {
                                    sourceComponent = null
                                    if (boundDevice) sourceComponent = passivePreview
                                }
                            }
                        }

                        Rectangle {
                            anchors.fill: parent
                            radius: tile.radius
                            color: "transparent"
                            border.width: 3
                            border.color: Theme.primary
                            visible: wall.reorderTarget === tile.slotIndex
                            z: 1
                        }

                        Component {
                            id: passivePreview
                            WallPreview {
                                deviceId: previewLoader.boundDevice
                                clientManager: wall.excludedSessions.includes(deviceId) ? null : wall.clientManager
                                knownOffline: wall.isKnownOffline(deviceId)
                                presenceUnknown: wall.isPresenceUnknown(deviceId)
                                actionHeight: tile.showAction && !wall.immersive ? 34 : 0
                                MouseArea {
                                    anchors.fill: parent
                                    preventStealing: true
                                    property bool cancelled: false
                                    property bool moved: false
                                    function mapped(mouse) { return mapToItem(viewport, mouse.x, mouse.y) }
                                    onPressed: mouse => {
                                        wall.rotating = false
                                        cancelled = moved = false
                                        if (!wall.zoomed && !wall.immersive) marquee.begin(mapped(mouse), mouse.modifiers)
                                    }
                                    onPositionChanged: mouse => {
                                        if (!pressed || wall.zoomed || wall.immersive || cancelled || marquee.cancelled) return
                                        marquee.move(mapped(mouse))
                                        moved = moved || marquee.active
                                    }
                                    onReleased: mouse => {
                                        marquee.active = false
                                        if (moved || cancelled || marquee.cancelled) return
                                        if (!wall.zoomed && !wall.immersive && (mouse.modifiers & (Qt.ControlModifier | Qt.ShiftModifier)))
                                            wall.selectWithModifiers(tile.slotIndex, mouse.modifiers)
                                        else wall.selectedSlot = tile.slotIndex
                                    }
                                    onDoubleClicked: mouse => {
                                        if (!(mouse.modifiers & (Qt.ControlModifier | Qt.ShiftModifier)))
                                            wall.enlargedSlot = wall.zoomed ? -1 : tile.slotIndex
                                    }
                                    onCanceled: { cancelled = true; marquee.cancel() }
                                }
                                WallButton {
                                    objectName: "quickdeskWallConnect-" + tile.deviceId
                                    text: tile.connectText
                                    visible: tile.showAction && !wall.immersive
                                    implicitHeight: 28
                                    anchors.horizontalCenter: parent.horizontalCenter
                                    y: (parent.height - parent.actionHeight) / 2 + 16 + parent.statusOffset
                                    onClicked: tile.requestConnection()
                                }
                                displaySource: wall.excludedSessions.includes(deviceId)
                                    ? null : displayRouter.source(deviceId)
                                frameDeviceId: displayRouter.frameId(deviceId)
                                statusOverride: wall.excludedSessions.includes(deviceId) ? "other-workspace"
                                    : tile.queued ? "queued" : wall.attempts[deviceId] || wall.failures[deviceId] || ""
                                previewActive: !wall.inlineActive && tile.visible && wall.visible && wall.visibility !== Window.Minimized
                                    && tile.y < viewport.contentY + viewport.height && tile.y + tile.height > viewport.contentY
                                focusedPreview: wall.zoomed
                                healthState: streamPolicy.health[deviceId] || ""
                                recoveryState: streamPolicy.recovery[deviceId] || ""
                                selectableDisplay: tile.canSwitchDisplay && !wall.immersive
                                onChooseDisplay: displayDialog.choose(tile.deviceId)
                                frameTimeFor: streamPolicy.frameTimeFor
                                previewFps: streamPolicy.adjustedFps(deviceId)
                                onFrameAspectChanged: wall.noteAspect(deviceId, frameAspect)
                                onDisplaySourceChanged: wall.noteAspect(deviceId, frameAspect)
                                Component.onCompleted: wall.noteAspect(deviceId, frameAspect)
                                interactionEnabled: false
                            }
                        }
                    }
                }
                Rectangle {
                    visible: marquee.active
                    x: Math.min(marquee.origin.x, marquee.cursor.x)
                    y: Math.min(marquee.origin.y, marquee.cursor.y + viewport.contentY)
                    width: Math.abs(marquee.origin.x - marquee.cursor.x)
                    height: Math.abs(marquee.origin.y - marquee.cursor.y - viewport.contentY)
                    color: Qt.rgba(Theme.primary.r, Theme.primary.g, Theme.primary.b, 0.15)
                    border.color: Theme.primary
                    z: 5
                }
            }

            // Drag a column gutter to set a common card size. Only commit on
            // release so a change in the number of columns can't steal the drag.
            Repeater {
                model: wall.zoomed ? 0 : Math.max(0, wall.grid.cols - 1)
                delegate: MouseArea {
                    required property int index
                    property real startX
                    property real targetWidth
                    x: Math.round(wall.grid.stepX * (index+1)) - 8
                    width: 8
                    height: wall.grid.stepX === wall.grid.lastStep ? canvas.height : (wall.grid.rows - 1)*wall.grid.stepY
                    cursorShape: Qt.SizeHorCursor
                    hoverEnabled: true
                    preventStealing: true
                    onPressed: mouse => {
                        wall.rotating = false
                        startX = mouse.x
                        targetWidth = wall.grid.stepX - 8
                    }
                    onPositionChanged: mouse => {
                        if (pressed) targetWidth = Math.round(Math.max(180, Math.min(960,
                            wall.grid.stepX - 8 + (mouse.x - startX) / (index+1))))
                    }
                    onReleased: mouse => {
                        if (Math.abs(mouse.x - startX) >= 3) wall.updatePreferences({mode: "free", size: targetWidth})
                    }
                    Rectangle {
                        width: 2
                        height: parent.height
                        x: 3 + (parent.pressed ? (parent.targetWidth - wall.grid.stepX + 8) * (parent.index+1) : 0)
                        color: Theme.primary
                        visible: parent.containsMouse || parent.pressed
                    }
                    QDToolTip { visible: parent.pressed; text: Math.round(parent.targetWidth) + " px" }
                }
            }
            Loader {
                id: inlineView
                objectName: "quickdeskWallInline"
                z: 9
                width: viewport.width
                height: viewport.height
                visible: wall.inlineActive
                onLoaded: wall.updateInlineFocus()
                onStatusChanged: if (status === Loader.Error) {
                    wall.releaseInline()
                    wall.inlineDenied = true
                }
                Connections {
                    target: inlineView.item
                    function onFilesDropped(urls) {
                        if (!wall.inlineActive || !inlineView.item.inputEnabled) return
                        for (var url of urls) wall.clientManager.startFileUpload(wall.inlineDevice, url)
                    }
                }
                Rectangle {
                    anchors.fill: parent
                    border.width: 2
                    border.color: Theme.primary
                    color: "transparent"
                    z: 1
                }
            }
            ListView {
                id: strip
                objectName: "quickdeskWallStrip"
                visible: wall.railVisible
                orientation: wall.railRight ? ListView.Vertical : ListView.Horizontal
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                width: wall.railRight ? canvas.stripSize : parent.width
                height: wall.railRight ? parent.height : canvas.stripSize
                readonly property int step: Math.max(92, Math.round(wall.railRight ? width * 9/16 + 34 : (height - 24)*16/9 + 8))
                clip: true
                boundsBehavior: Flickable.StopAtBounds
                model: visible ? wall.members : []
                currentIndex: wall.members.indexOf(wall.focusId)
                function showCurrent() {
                    if (!visible || currentIndex < 0 || dragging) return
                    forceLayout()
                    positionViewAtIndex(currentIndex, ListView.Contain)
                }
                onCurrentIndexChanged: Qt.callLater(showCurrent)
                onVisibleChanged: Qt.callLater(showCurrent)
                onStepChanged: Qt.callLater(showCurrent)
                onWidthChanged: Qt.callLater(showCurrent)
                onHeightChanged: Qt.callLater(showCurrent)
                onOrientationChanged: Qt.callLater(showCurrent)
                ScrollBar.vertical: QDScrollBar { policy: wall.railRight ? ScrollBar.AsNeeded : ScrollBar.AlwaysOff }
                ScrollBar.horizontal: QDScrollBar { policy: !wall.railRight ? ScrollBar.AsNeeded : ScrollBar.AlwaysOff }
                delegate: Item {
                    id: thumb
                    required property string modelData
                    required property int index
                    width: wall.railRight ? strip.width : strip.step
                    height: wall.railRight ? strip.step : strip.height
                    Rectangle {
                        anchors.fill: parent
                        anchors.rightMargin: wall.railRight ? 0 : 6
                        anchors.bottomMargin: wall.railRight ? 6 : 0
                        color: Theme.surface
                        border.width: 2
                        border.color: thumb.modelData === wall.focusId ? Theme.primary : Theme.border
                        radius: Theme.radiusSmall
                        Loader {
                            id: thumbLoader
                            anchors.fill: parent
                            anchors.margins: 3
                            anchors.bottomMargin: 24
                            property string boundDevice: thumb.modelData
                            onBoundDeviceChanged: { active = false; active = true }
                            sourceComponent: WallPreview {
                                deviceId: thumbLoader.boundDevice
                                frameDeviceId: displayRouter.frameId(deviceId)
                                clientManager: wall.excludedSessions.includes(deviceId) ? null : wall.clientManager
                                knownOffline: wall.isKnownOffline(deviceId)
                                presenceUnknown: wall.isPresenceUnknown(deviceId)
                                previewActive: strip.visible && wall.visible && wall.visibility !== Window.Minimized
                                    && thumb.x + thumb.width > strip.contentX && thumb.x < strip.contentX + strip.width
                                    && thumb.y + thumb.height > strip.contentY && thumb.y < strip.contentY + strip.height
                                statusOverride: wall.excludedSessions.includes(deviceId) ? "other-workspace"
                                    : wall.attempts[deviceId] || wall.failures[deviceId] || ""
                                previewFps: 2
                                healthState: streamPolicy.health[deviceId] || ""
                                recoveryState: streamPolicy.recovery[deviceId] || ""
                                frameTimeFor: streamPolicy.frameTimeFor
                                interactionEnabled: false
                            }
                        }
                        QDText {
                            anchors { left: parent.left; right: parent.right; bottom: parent.bottom; margins: 5 }
                            text: wall.nameFor(thumb.modelData)
                            type: QDText.Type.Caption
                            textFormat: Text.PlainText
                            elide: Text.ElideMiddle
                        }
                        MouseArea {
                            anchors.fill: parent
                            cursorShape: Qt.PointingHandCursor
                            onPressed: wall.rotating = false
                            onClicked: wall.focusOn(thumb.modelData)
                        }
                    }
                }
            }
            MouseArea {
                visible: wall.railVisible
                x: wall.railRight ? viewport.width : 0
                y: wall.railRight ? 0 : viewport.height
                width: wall.railRight ? 8 : canvas.width
                height: wall.railRight ? canvas.height : 8
                cursorShape: wall.railRight ? Qt.SizeHorCursor : Qt.SizeVerCursor
                preventStealing: true
                hoverEnabled: true
                onPositionChanged: mouse => {
                    if (!pressed) return
                    var p = mapToItem(canvas, mouse.x, mouse.y)
                    var ratio = 1 - (wall.railRight ? p.x / canvas.width : p.y / canvas.height)
                    wall.preferences = WallLayout.settings(Object.assign({}, wall.preferences, {ratio: ratio}))
                }
                onReleased: wall.gridEdited()
                Rectangle {
                    anchors.centerIn: parent
                    width: wall.railRight ? 3 : 42
                    height: wall.railRight ? 42 : 3
                    color: parent.containsMouse ? Theme.primary : Theme.borderHover
                    radius: 2
                }
            }
        }
        RowLayout {
            id: pager
            Layout.fillWidth: true
            visible: !wall.zoomed && wall.pageCount > 1 && !wall.immersive
            WallButton {
                objectName: "quickdeskWallRotate"
                pauseOnPress: false
                visible: !wall.selecting
                text: wall.rotating ? qsTr("Pause rotation") : qsTr("Auto page · %1 s").arg(wall.rotationSeconds)
                onClicked: wall.rotating = !wall.rotating
            }
            Item { Layout.fillWidth: true }
            WallButton {
                text: qsTr("Previous Page")
                enabled: wall.pageIndex > 0
                onClicked: { wall.rotating = false; wall.setPage(wall.pageIndex - 1) }
            }
            QDText {
                text: qsTr("Page %1 of %2").arg(wall.pageIndex + 1).arg(wall.pageCount)
                color: Theme.textSecondary
            }
            WallButton {
                text: qsTr("Next Page")
                enabled: wall.pageIndex + 1 < wall.pageCount
                onClicked: { wall.rotating = false; wall.setPage(wall.pageIndex + 1) }
            }
        }
    }

    // Full-screen controls are an overlay, so pointer motion never resizes the grid.
    HoverHandler {
        id: proximity
        parent: wall.contentItem
        enabled: wall.immersive
        onPointChanged: {
            if (point.position.y < 24) wall.chromeShown = true
            if (point.position.y > 80 && !wall.dialogOpen) wall.chromeShown = false
        }
    }
    Rectangle {
        id: chrome
        anchors { top: parent.top; horizontalCenter: parent.horizontalCenter; topMargin: 6 }
        visible: wall.immersive && wall.chromeShown
        width: controls.implicitWidth + 16
        height: 44
        z: 20
        color: Theme.surfaceVariant
        radius: Theme.radiusMedium
        RowLayout {
            id: controls
            anchors.centerIn: parent
            WallButton {
                visible: wall.zoomed
                text: qsTr("Back to Grid")
                onClicked: wall.enlargedSlot = -1
            }
            WallButton {
                visible: !wall.zoomed && wall.pageCount > 1
                iconText: FluentIconGlyph.chevronLeftGlyph
                hint: qsTr("Previous Page")
                onClicked: wall.setPage((wall.pageIndex + wall.pageCount - 1) % wall.pageCount)
            }
            QDText {
                visible: !wall.zoomed && wall.pageCount > 1
                text: qsTr("Page %1 of %2").arg(wall.pageIndex+1).arg(wall.pageCount)
            }
            WallButton {
                visible: !wall.zoomed && wall.pageCount > 1
                iconText: FluentIconGlyph.chevronRightGlyph
                hint: qsTr("Next Page")
                onClicked: wall.setPage((wall.pageIndex+1) % wall.pageCount)
            }
            WallButton {
                visible: !wall.selecting && (wall.zoomed ? !wall.pinnedDevice && wall.members.length > 1 : wall.pageCount > 1)
                pauseOnPress: false
                text: wall.rotating ? qsTr("Pause rotation") : qsTr("Auto page · %1 s").arg(wall.rotationSeconds)
                onClicked: wall.rotating = !wall.rotating
            }
            WallButton { iconText: FluentIconGlyph.settingsGlyph; hint: qsTr("Wall settings"); onClicked: options.edit() }
            WallButton { iconText: FluentIconGlyph.backToWindowGlyph; hint: "F11"; onClicked: wall.toggleFullScreen() }
        }
    }

    WorkspaceDialog {
        id: options
        objectName: "quickdeskWallPreferences"
        title: qsTr("Wall settings")
        dialogWidth: Math.min(530, wall.width - 32)
        dialogHeight: Math.min(540, wall.height - 20)
        property int columns: 2
        property int rows: 2
        function edit() {
            columns = wall.preferences.cols
            rows = wall.preferences.rows
            optionsViewport.contentY = 0
            open()
        }
        body: [Flickable {
            id: optionsViewport
            anchors.fill: parent
            clip: true
            contentHeight: optionColumn.implicitHeight
            boundsBehavior: Flickable.StopAtBounds
            ScrollBar.vertical: QDScrollBar {
                objectName: "quickdeskWallOptionsScroll"
                autoHide: false
            }
            ColumnLayout {
                id: optionColumn
                width: parent.width - 15
                spacing: 10
                RowLayout {
                    QDText { text: qsTr("Custom grid"); Layout.fillWidth: true }
                    QDComboBox {
                        Layout.preferredWidth: 85
                        Accessible.name: qsTr("Columns")
                        model: [1,2,3,4,5,6]
                        currentIndex: options.columns - 1
                        onActivated: index => options.columns = index + 1
                    }
                    QDText { text: "×" }
                    QDComboBox {
                        Layout.preferredWidth: 85
                        Accessible.name: qsTr("Rows")
                        model: [1,2,3,4,5,6]
                        currentIndex: options.rows - 1
                        onActivated: index => options.rows = index + 1
                    }
                    WallButton {
                        text: qsTr("Apply")
                        onClicked: wall.updatePreferences({mode: "fixed", cols: options.columns, rows: options.rows})
                    }
                }
                QDCheckBox {
                    text: qsTr("Lock device positions")
                    checked: wall.preferences.locked
                    checkable: false
                    onClicked: wall.updatePreferences({locked: !wall.preferences.locked})
                }
                RowLayout {
                    QDText { text: qsTr("Focus thumbnails"); Layout.fillWidth: true }
                    QDComboBox {
                        Layout.preferredWidth: 180
                        model: [qsTr("Right"), qsTr("Bottom"), qsTr("Hidden")]
                        currentIndex: ["right","bottom","none"].indexOf(wall.preferences.strip)
                        onActivated: index => wall.updatePreferences({strip: ["right","bottom","none"][index]})
                    }
                }
                RowLayout {
                    QDText { text: qsTr("Rotation interval"); Layout.fillWidth: true }
                    QDComboBox {
                        Layout.preferredWidth: 180
                        model: ["5 s", "10 s", "15 s", "30 s", "60 s"]
                        currentIndex: [5,10,15,30,60].indexOf(wall.rotationSeconds)
                        onActivated: index => wall.rotationSeconds = [5,10,15,30,60][index]
                    }
                }
                QDCheckBox {
                    text: qsTr("Pause rotation on new errors")
                    checked: wall.pauseOnError
                    checkable: false
                    onClicked: wall.pauseOnError = !wall.pauseOnError
                }
                QDCheckBox {
                    text: qsTr("Show names in full screen")
                    checked: wall.immersiveNames
                    checkable: false
                    onClicked: wall.immersiveNames = !wall.immersiveNames
                }
                RowLayout {
                    QDText { text: qsTr("Picture profile"); Layout.fillWidth: true }
                    QDComboBox {
                        objectName: "quickdeskWallProfile"
                        Layout.preferredWidth: 210
                        readonly property var profiles: ["auto","text","fluid","economy","fleet","custom"]
                        model: [qsTr("Automatic"),qsTr("Sharp text"),qsTr("Smooth motion"),qsTr("Data saver"),qsTr("Large fleet"),qsTr("Custom")]
                        currentIndex: profiles.indexOf(wall.qualityPreset)
                        onActivated: index => {
                            wall.qualityPreset = profiles[index]
                            if (wall.qualityPreset !== "custom") wall.previewFps = 0
                        }
                    }
                }
                RowLayout {
                    visible: wall.qualityPreset === "custom"
                    QDText { text: qsTr("Preview frame rate"); Layout.fillWidth: true }
                    QDComboBox {
                        Layout.preferredWidth: 180
                        model: [qsTr("Automatic"), "2 fps","5 fps","10 fps","15 fps","30 fps"]
                        currentIndex: [0,2,5,10,15,30].indexOf(wall.previewFps)
                        onActivated: index => wall.previewFps = [0,2,5,10,15,30][index]
                    }
                }
                RowLayout {
                    QDText { text: qsTr("Wall bandwidth target"); Layout.fillWidth: true }
                    QDComboBox {
                        Layout.preferredWidth: 180
                        model: [qsTr("Unlimited"),"2 Mbps","5 Mbps","10 Mbps","20 Mbps","50 Mbps"]
                        currentIndex: [0,2,5,10,20,50].indexOf(wall.bandwidthMbps)
                        onActivated: index => wall.bandwidthMbps = [0,2,5,10,20,50][index]
                    }
                }
                QDText {
                    Layout.fillWidth: true
                    wrapMode: Text.WordWrap
                    color: Theme.textSecondary
                    type: QDText.Type.Caption
                    text: qsTr("Video: %1 Mbps · Adaptive hosts: %2 / %3")
                        .arg(streamPolicy.measuredKbps < 0 ? "—" : (streamPolicy.measuredKbps * 1024 / 1000000).toFixed(2))
                        .arg(streamPolicy.compatibleCount).arg(Object.keys(streamPolicy.sessions).length)
                        + "\n" + (streamPolicy.helperReady
                            ? qsTr("The video budget excludes independent controls and network overhead.")
                            : qsTr("Update the local client for video pause and adaptive previews."))
                }
            }
        }]
        footer: [QDButton { text: qsTr("Done"); onClicked: options.close() }]
        onClosed: wall.gridEdited()
    }

    function takeControl(id) {
        if (rtcState(id) !== RtcStatus.Connected || excludedSessions.includes(id)) return
        var display = displayRouter.source(id)
        var current = displaySources[id]
        if (!display || display.index === current.index) {
            openControl(id)
            return
        }
        handoff.device = id
        handoff.target = display.displays[display.index].mediaStreamId
        handoff.monitor = display.index
        handoff.original = current.index
        handoff.snapshot = JSON.stringify(current)
        handoff.token = clientManager.sessionToken ? clientManager.sessionToken(id) : ""
        handoff.open()
    }

    WorkspaceDialog {
        id: handoff
        objectName: "quickdeskWallHandoff"
        title: qsTr("Choose the control display")
        dialogWidth: Math.min(wall.width - 36, 490)
        dialogHeight: 238
        property string device: ""
        property string target: ""
        property int monitor: -1
        property int original: -1
        property string snapshot: ""
        property string token: ""
        property bool waiting: false
        property bool failed: false
        readonly property var actual: wall.displaySources[device]
        function sameSession() {
            return !wall.clientManager.sessionToken ||
                (!!token && wall.clientManager.sessionToken(device) === token)
        }
        readonly property bool valid: !failed && !!actual && wall.containsDevice(device)
            && sameSession()
            && !wall.excludedSessions.includes(device) && !!target &&
            actual.displays.some(row => row.mediaStreamId === target) &&
            (waiting || snapshot === JSON.stringify(actual))
        function showOriginal() {
            if (!valid || waiting || !sameSession()) return
            var id = device
            close()
            wall.openControl(id)
        }
        function switchToPreview() {
            if (!valid || waiting || !sameSession()) return
            if (wall.inputGroup) wall.inputGroup.stop()
            waiting = true
            handoffTimeout.restart()
            wall.clientManager.selectDisplay(device, monitor)
        }
        onClosed: {
            handoffTimeout.stop()
            waiting = failed = false
            device = target = snapshot = token = ""
        }
        body: [QDText {
            anchors.fill: parent
            textFormat: Text.PlainText
            wrapMode: Text.WordWrap
            text: !handoff.valid || handoff.failed ? qsTr("Display unavailable. Check the monitor list and try again.")
                : handoff.waiting ? qsTr("Waiting for a fresh frame from the selected display…")
                : qsTr("%1 is controlled on display %2. You are viewing display %3. Which display should the control window use?")
                    .arg(wall.nameFor(handoff.device)).arg(handoff.original + 1).arg(handoff.monitor + 1)
        }]
        footer: [
            WallButton { text: qsTr("Cancel"); onClicked: handoff.close() },
            WallButton {
                text: qsTr("Keep display %1").arg(handoff.original + 1)
                visible: handoff.valid && !handoff.waiting
                onClicked: handoff.showOriginal()
            },
            WallButton {
                text: qsTr("Control display %1").arg(handoff.monitor + 1)
                buttonType: QDButton.Type.Primary
                visible: handoff.valid && !handoff.waiting
                onClicked: handoff.switchToPreview()
            }
        ]
    }
    Timer { id: handoffTimeout; interval: 8000; onTriggered: handoff.failed = true }
    Connections {
        target: wall.clientManager
        enabled: handoff.opened && !handoff.failed
        function onVideoFrameReady(id, index) {
            if (!handoff.waiting || id !== handoff.device || !handoff.valid ||
                    !handoff.sameSession() ||
                    handoff.actual.displays[handoff.actual.index]?.mediaStreamId !== handoff.target) return
            handoff.close()
            displayRouter.forget(id)
            wall.openControl(id)
        }
        function onConnectionRemoved(id) { if (id === handoff.device) handoff.failed = true }
        function onConnectionListChanged() { if (!handoff.sameSession()) handoff.failed = true }
        function onConnectionStateChanged(id, state, info) {
            if (id === handoff.device && state !== "connected") handoff.failed = true
        }
    }

    WorkspaceDialog {
        id: displayDialog
        objectName: "quickdeskWallDisplayDialog"
        title: qsTr("Choose display")
        dialogWidth: Math.min(420, wall.width - 40)
        dialogHeight: 246
        property string device: ""
        property var snapshot: null
        property int selected: -1
        property bool independent: false
        readonly property bool valid: !!snapshot && !!snapshot.displays
            && JSON.stringify(snapshot) === JSON.stringify(wall.displaySources[device])
            && wall.containsDevice(device) && displayRouter.available(device)
            && independent === !wall.previewSessions[device]
            && !wall.excludedSessions.includes(device) && wall.rtcState(device) === RtcStatus.Connected
        function choose(id) {
            device = id
            independent = !wall.previewSessions[id]
            snapshot = wall.displaySources[id]
            if (!valid) return
            selected = displayRouter.source(id).index
            open()
        }
        onClosed: { snapshot = null; device = "" }
        function applyDisplay() {
            if (valid && selected >= 0 && selected < snapshot.count && selected !== displayRouter.source(device).index) {
                if (wall.inputGroup && wall.inputGroup.roleFor(device)) wall.inputGroup.stop()
                displayRouter.select(device, selected)
            }
            close()
        }
        body: [ColumnLayout {
            anchors.fill: parent
            QDText {
                Layout.fillWidth: true
                textFormat: Text.PlainText
                elide: Text.ElideMiddle
                text: displayDialog.device ? wall.nameFor(displayDialog.device) : ""
            }
            QDComboBox {
                objectName: "quickdeskWallDisplaySelector"
                Layout.fillWidth: true
                Accessible.name: qsTr("Choose display")
                model: displayDialog.snapshot ? displayDialog.snapshot.displays.map(function(d, i) {
                    return (i + 1) + "  " + (d.displayName || "") + (d.width && d.height ? "   " + d.width + " × " + d.height : "")
                }) : []
                currentIndex: displayDialog.selected
                onActivated: index => displayDialog.selected = index
            }
            QDText {
                Layout.fillWidth: true
                wrapMode: Text.WordWrap
                type: QDText.Type.Caption
                color: Theme.textSecondary
                text: !displayDialog.valid ? qsTr("The session or display list changed. Reopen this menu.")
                        : displayDialog.independent ? qsTr("Only this preview changes. Group input requires the control display.")
                        : qsTr("Switching a group member ends group control.")
            }
        }]
        footer: [
            WallButton {
                text: qsTr("Follow control")
                visible: displayDialog.valid && !!displayRouter.requests[displayDialog.device]
                onClicked: {
                    displayRouter.forget(displayDialog.device)
                    displayDialog.close()
                }
            },
            WallButton { text: qsTr("Cancel"); onClicked: displayDialog.close() },
            WallButton {
                buttonType: QDButton.Type.Primary
                text: qsTr("Apply")
                enabled: displayDialog.valid && displayDialog.selected !== displayRouter.source(displayDialog.device)?.index
                onClicked: displayDialog.applyDisplay()
            }
        ]
    }

    WorkspaceDialog {
        id: moveDialog
        title: qsTr("Move on Screen Wall")
        dialogWidth: 350
        dialogHeight: 212
        body: [QDTextField {
            id: positionField
            anchors.fill: parent
            validator: IntValidator { bottom: 1; top: Math.max(wall.slots.length, wall.pageStart + wall.gridSize) }
            placeholderText: qsTr("Slot number")
            onAccepted: if (acceptableInput) moveDialog.accept()
        }]
        onOpened: { positionField.text = String(wall.moveSource + 1); positionField.selectAll(); positionField.forceActiveFocus() }
        onAccepted: {
            var next = Number(positionField.text) - 1
            wall.swapSlots(wall.moveSource, next)
            wall.reveal(next)
        }
        footer: [
            WallButton { text: qsTr("Cancel"); onClicked: moveDialog.close() },
            WallButton { text: qsTr("Move"); enabled: positionField.acceptableInput; onClicked: moveDialog.accept() }
        ]
    }

    WorkspaceDialog {
        id: groupReview
        objectName: "quickdeskWallGroupReview"
        dialogWidth: Math.min(wall.width - 32, 460)
        dialogHeight: Math.min(wall.height - 24, 410)
        title: qsTr("Group Control")
        onClosed: selection = []
        property var selection: []
        readonly property var reviewed: {
            var revision = wall.connectionRevision
            return selection.map(function(row) {
                var current = wall.groupInputTarget(row.id)
                if (!row.geometry.token || (wall.checkedDevices.includes(row.id)
                        && wall.inputGroup.matches(row) && current.token === row.geometry.token)) return row
                return Object.assign({}, row, {geometry: {}})
            })
        }
        readonly property var ready: reviewed.filter(function(row) { return !!row.geometry.token })
        body: [ColumnLayout {
            anchors.fill: parent
            QDText {
                Layout.fillWidth: true
                text: qsTr("Select the device you will operate. Only the listed ready devices will receive keyboard and mouse input.")
                wrapMode: Text.WordWrap
            }
            ListView {
                objectName: "quickdeskWallGroupTargets"
                Layout.fillWidth: true
                Layout.fillHeight: true
                clip: true
                ScrollBar.vertical: QDScrollBar {}
                model: groupReview.reviewed
                delegate: QDText {
                    width: ListView.view.width - Theme.spacingMedium
                    height: Math.max(26, implicitHeight)
                    required property var modelData
                    textFormat: Text.PlainText
                    elide: Text.ElideRight
                    text: modelData.geometry.token
                        ? qsTr("%1 · %2").arg(modelData.name).arg(modelData.id)
                        : qsTr("%1 · %2 (not ready)").arg(modelData.name).arg(modelData.id)
                }
            }
            QDComboBox {
                id: groupSource
                objectName: "quickdeskWallGroupSource"
                Layout.fillWidth: true
                model: groupReview.ready
                textRole: "name"
                valueRole: "id"
                enabled: count >= 2
            }
        }]
        footer: [
            QDButton {
                text: qsTr("Cancel")
                buttonType: QDButton.Type.Secondary
                onClicked: groupReview.close()
            },
            QDButton {
                text: qsTr("Continue to Control")
                objectName: "quickdeskWallGroupContinue"
                enabled: groupReview.ready.length >= 2 && !!groupSource.currentValue
                onClicked: {
                    var ready = groupReview.ready
                    var source = groupSource.currentValue
                    groupReview.close()
                    wall.prepareGroupControl(source, ready)
                }
            }
        ]
    }

    WallFileTransferDialog {
        id: fileTransfer
        batch: wall.fileBatch
        currentTargetFor: wall.uploadTargetFor
        connectionRevision: wall.connectionRevision
    }

    WorkspaceDialog {
        id: groupEditor
        dialogWidth: Math.min(wall.width - 32, 380)
        dialogHeight: 206
        property string mode: "new"
        title: mode === "rename" ? qsTr("Rename Group")
            : mode === "copy" ? qsTr("Save Current as Group") : qsTr("New Empty Group")
        onOpened: {
            groupName.forceActiveFocus()
            groupName.selectAll()
        }
        function submit() {
            if (wall.editGroup(mode, groupName.text)) close()
        }
        body: [QDTextField {
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            id: groupName
            objectName: "quickdeskWallGroupName"
            maximumLength: 32
            placeholderText: qsTr("Group name")
            Accessible.name: placeholderText
            error: text.trim().length > 0 && !wall.validGroupName(text, groupEditor.mode === "rename" ? wall.activeGroup : -1)
            QDToolTip {
                visible: groupName.error && groupName.activeFocus
                text: qsTr("Choose a unique group name.")
            }
            onAccepted: groupEditor.submit()
        }]
        footer: [
            QDButton {
                text: qsTr("Cancel")
                buttonType: QDButton.Type.Secondary
                onClicked: groupEditor.close()
            },
            QDButton {
                text: qsTr("Save Group")
                enabled: wall.validGroupName(groupName.text, groupEditor.mode === "rename" ? wall.activeGroup : -1)
                onClicked: groupEditor.submit()
            }
        ]
    }

    WorkspaceDialog {
        id: deleteGroup
        dialogWidth: Math.min(wall.width - 32, 380)
        dialogHeight: 216
        title: qsTr("Delete Group")
        body: [QDText {
            anchors.fill: parent
            color: Theme.text
            text: qsTr("Delete this wall layout? Your devices will not be removed.")
            wrapMode: Text.WordWrap
        }]
        footer: [
            QDButton {
                text: qsTr("Cancel")
                buttonType: QDButton.Type.Secondary
                onClicked: deleteGroup.close()
            },
            QDButton {
                text: qsTr("OK")
                onClicked: deleteGroup.accept()
            }
        ]
        onAccepted: wall.removeActiveGroup()
    }

    WorkspaceDialog {
        id: accessDialog
        title: qsTr("Enter Access Code")
        dialogWidth: Math.min(wall.width - 48, 420)
        dialogHeight: 238
        property string deviceId: ""
        onOpened: accessCode.forceActiveFocus()
        onClosed: {
            accessCode.clear()
            deviceId = ""
        }
        function submit() {
            var code = accessCode.text.trim()
            var id = deviceId
            if (!code || !wall.containsDevice(id) || !wall.canConnect(id)) return
            close()
            wall.connectDevice(id, code)
        }
        body: [ColumnLayout {
            anchors.fill: parent
            QDText {
                Layout.fillWidth: true
                color: Theme.text
                text: accessDialog.deviceId ? wall.nameFor(accessDialog.deviceId) : ""
                elide: Text.ElideRight
            }
            QDTextField {
                id: accessCode
                objectName: "quickdeskWallAccessCode"
                Layout.fillWidth: true
                placeholderText: qsTr("Access Code")
                Accessible.name: placeholderText
                echoMode: TextInput.Password
                onAccepted: accessDialog.submit()
            }
        }]
        footer: [
            QDButton {
                text: qsTr("Cancel")
                buttonType: QDButton.Type.Secondary
                onClicked: accessDialog.close()
            },
            QDButton {
                text: qsTr("Connect")
                enabled: !!accessCode.text.trim()
                onClicked: accessDialog.submit()
            }
        ]
    }

    WorkspaceDialog {
        id: picker
        property bool locating: false
        title: locating ? qsTr("Find in group") : qsTr("Add Device to Screen Wall")
        dialogWidth: Math.min(wall.width - 48, 480)
        dialogHeight: Math.min(wall.height - 24, 480)
        property int targetSlot: -1
        property var chosen: []
        readonly property var candidates: {
            var result = []
            var seen = new Set()
            var query = search.text.trim().toLowerCase()
            if (locating) return wall.members.map(id => ({id: id, name: wall.nameFor(id)}))
                .filter(row => (row.name + " " + row.id).toLowerCase().includes(query))
            var options = wall.deviceCatalog.concat(wall.clientManager
                ? (wall.clientManager.connectedDeviceIds || []).map(function(id) { return { id: id } }) : [])
            for (var row of options) {
                if (!row.id || seen.has(row.id) || wall.containsDevice(row.id) || wall.excludedSessions.includes(row.id)) continue
                seen.add(row.id)
                var name = row.name || wall.nameFor(row.id)
                if (!query || (name + " " + row.id).toLowerCase().includes(query))
                    result.push({ id: row.id, name: name })
            }
            return result
        }

        onOpened: search.forceActiveFocus()

        function toggleDevice(deviceId) {
            if (chosen.includes(deviceId))
                chosen = chosen.filter(function(id) { return id !== deviceId })
            else
                chosen = chosen.concat([deviceId])
        }

        function addSelection() {
            if (locating) {
                if (!candidates.length) return
                wall.addDevice(candidates[0].id, -1)
            } else wall.addDevices(chosen, targetSlot)
            picker.close()
        }

        body: [ColumnLayout {
            anchors.fill: parent
            spacing: Theme.spacingSmall
            QDTextField {
                id: search
                objectName: "quickdeskWallSearch"
                Layout.fillWidth: true
                placeholderText: qsTr("Search by name or device ID")
                onAccepted: if (picker.locating) picker.addSelection()
                Accessible.name: placeholderText
            }
            QDText {
                Layout.fillWidth: true
                visible: !picker.candidates.length
                text: search.text.trim() ? qsTr("No matching devices.") : qsTr("No other devices to add.")
                wrapMode: Text.WordWrap
            }
            ListView {
                Layout.fillWidth: true
                Layout.fillHeight: true
                clip: true
                ScrollBar.vertical: QDScrollBar {}
                model: picker.candidates
                delegate: QDCheckBox {
                    required property var modelData
                    width: ListView.view.width
                    height: 44
                    text: modelData.name === modelData.id ? modelData.name
                        : qsTr("%1 (%2)").arg(modelData.name).arg(modelData.id)
                    checkable: false
                    indicator.visible: !picker.locating
                    contentItem: QDText {
                        text: parent.text
                        textFormat: Text.PlainText
                        leftPadding: picker.locating ? 0 : 28
                        verticalAlignment: Text.AlignVCenter
                        elide: Text.ElideMiddle
                    }
                    checked: !picker.locating && picker.chosen.includes(modelData.id)
                    onClicked: {
                        if (picker.locating) {
                            wall.addDevice(modelData.id, -1)
                            picker.close()
                        } else picker.toggleDevice(modelData.id)
                    }
                }
            }
        }]
        footer: [
            QDButton {
                text: qsTr("Cancel")
                buttonType: QDButton.Type.Secondary
                onClicked: picker.close()
            },
            QDButton {
                visible: !picker.locating
                text: qsTr("Add Selected (%1)").arg(picker.chosen.length)
                enabled: picker.chosen.length > 0
                onClicked: picker.addSelection()
            }
        ]
    }
}
