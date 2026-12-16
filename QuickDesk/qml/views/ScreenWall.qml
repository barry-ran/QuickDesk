// Copyright 2026 QuickDesk Authors
import QtQuick
import QtQuick.Controls
import QtQuick.Window
import QtQuick.Layouts
import QtQml.Models

import QuickDesk 1.0

import "../component"

Window {
    id: wall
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
        var result = {connected: 0, pending: 0, failed: 0, offline: 0, credentials: 0, idle: 0, unavailable: 0}
        for (var id of slots) {
            if (!id) continue
            if (excludedSessions.includes(id)) { result.unavailable++; continue }
            var state = rtcState(id)
            if (state === RtcStatus.Connected) result.connected++
            else if (attempts[id] || queue.includes(id) || (state !== RtcStatus.Disconnected && state !== RtcStatus.Failed)) result.pending++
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
        return id && id !== localDeviceId && !excludedSessions.includes(id)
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

    onEnlargedSlotChanged: if (enlargedSlot >= 0) { rotating = false; cancelReorder() }
    onSlotsChanged: if (reorderingDevice) cancelReorder()
    property var deviceCatalog: []
    // Slots describe the whole group; page changes only change the tile slice.
    // Keep holes so moving or removing one device does not shift the others.
    property var slots: ["", "", "", ""]
    property var wallGroups: [{name: "", slots: ["", "", "", ""]}]
    property int activeGroup: 0
    readonly property string defaultGroupName: qsTr("Default Wall")
    property int selectedSlot: -1
    property int gridSize: 4
    property int pageIndex: 0
    readonly property int pageStart: pageIndex * gridSize
    readonly property int pageCount: Math.max(1, Math.ceil(slots.length / gridSize))
    readonly property int freeSlot: findFreeSlot(slots, pageStart)
    onPageCountChanged: {
        if (pageIndex >= pageCount) setPage(pageCount - 1)
        if (pageCount < 2) rotating = false
    }
    signal gridEdited()

    function findFreeSlot(entries, start) {
        for (var i = start; i < start + gridSize; ++i)
            if (!entries[i]) return i
        return -1
    }

    function setPage(index) {
        var next = Math.max(0, Math.min(pageCount - 1, index))
        if (next === pageIndex) return
        cancelReorder()
        enlargedSlot = -1
        selectedSlot = -1
        pageIndex = next
    }

    function setGridSize(size) {
        if (size === gridSize || ![4, 6, 9].includes(size)) return
        var anchor = selectedSlot >= pageStart && selectedSlot < pageStart + gridSize
            && slots[selectedSlot] ? selectedSlot : pageStart
        cancelReorder()
        enlargedSlot = -1
        gridSize = size
        setPage(Math.floor(anchor / size))
        if (slots[anchor]) selectedSlot = anchor
        gridEdited()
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
        groups[activeGroup] = {name: groups[activeGroup].name, slots: slots.slice()}
        return groups
    }

    function exportWallWorkspace() {
        return {active: activeGroup, groups: snapshotGroups(), gridSize: gridSize}
    }

    function selectGroup(index, groups) {
        cancelReorder()
        var next = groups || snapshotGroups()
        if (index < 0 || index >= next.length) return
        queue = []
        rotating = false
        wallGroups = next
        activeGroup = index
        checkedDevices = []
        selectedSlot = -1
        enlargedSlot = -1
        pageIndex = 0
        slots = next[index].slots.slice()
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
            next[activeGroup] = {name: name, slots: slots.slice()}
            wallGroups = next
            slotsEdited(slots)
            return true
        }
        if (next.length >= 24) return false
        next.push({name: name, slots: mode === "copy" ? slots.slice() : ["", "", "", ""]})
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

    function canConnect(deviceId) {
        var revision = connectionRevision
        if (!deviceId || attempts[deviceId] || excludedSessions.includes(deviceId)) return false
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
            setPage(Math.floor(existing / gridSize))
            selectedSlot = existing
            return true
        }
        return addDevices([deviceId], preferredSlot)
    }

    function addDevices(devices, preferredSlot) {
        var entries = slots.slice()
        var seen = new Set(entries)
        var first = -1
        var start = pageStart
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
        setPage(Math.floor(first / gridSize))
        selectedSlot = first
        slotsEdited(slots)
        return true
    }

    function replaceSlot(index, deviceId) {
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
        if (deviceId) setPage(Math.floor(index / gridSize))
        selectedSlot = index >= pageStart && index < pageStart + gridSize ? index : -1
        slotsEdited(slots)
        return true
    }

    function swapSlots(first, second) {
        if (first < 0 || first >= slots.length || second < 0 || second >= Math.max(slots.length, pageStart + gridSize)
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

    onClosing: { queue = []; rotating = false; cancelReorder(); if (inputGroup) inputGroup.stop(); finished() }
    onActiveChanged: if (!active) cancelReorder()

    readonly property var members: slots.filter(Boolean)
    readonly property var pageDevices: slots.slice(pageStart, pageStart + gridSize).filter(Boolean)
    readonly property int checkedHere: pageDevices.filter(id => checkedDevices.includes(id)).length
    readonly property int checkedElsewhere: checkedDevices.length - checkedHere
    readonly property var selectedPreviews: checkedDevices.filter(id => stoppableDevices.includes(id) || queue.includes(id))
    readonly property bool selecting: checkedDevices.length > 0
    readonly property bool zoomed: enlargedSlot >= 0
    readonly property bool narrow: width < 840
    readonly property bool dialogOpen: picker.visible || accessDialog.visible || groupEditor.visible
        || deleteGroup.visible || fileTransfer.visible || groupReview.visible || groupMenu.visible
        || groupSelector.popup.visible || gridSelector.popup.visible || deviceMenuOpen
    property bool deviceMenuOpen: false
    property bool rotating: false
    property bool hideEmpty: false
    readonly property bool fitting: hideEmpty && pageDevices.length > 0
    readonly property int tileCount: fitting ? pageDevices.length : gridSize
    readonly property int columnCount: zoomed || tileCount === 1 ? 1 : tileCount <= 4 ? 2 : 3
    property bool wasMaximized: false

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
        pageIndex = Math.floor(slot / gridSize)
        selectedSlot = slot
        enlargedSlot = slot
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
    onDialogOpenChanged: if (dialogOpen) rotating = false
    onSelectingChanged: if (selecting) rotating = false
    onReorderingDeviceChanged: if (reorderingDevice) rotating = false
    onGridSizeChanged: rotating = false
    Timer {
        interval: 10000
        repeat: true
        running: wall.rotating && wall.visible && wall.visibility !== Window.Minimized
        onTriggered: wall.setPage((wall.pageIndex + 1) % wall.pageCount)
    }

    Shortcut {
        sequence: "Escape"
        enabled: !wall.dialogOpen && (!!wall.reorderingDevice || wall.zoomed || wall.selecting
                  || wall.rotating || wall.visibility === Window.FullScreen)
        onActivated: {
            if (wall.reorderingDevice) wall.cancelReorder()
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
        anchors.margins: Theme.spacingMedium
        spacing: Theme.spacingSmall

        RowLayout {
            Layout.fillWidth: true
            spacing: 6
            visible: !wall.zoomed
            QDComboBox {
                id: groupSelector
                objectName: "quickdeskWallGroupSelector"
                Layout.preferredWidth: wall.narrow ? 138 : 196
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
                Layout.preferredWidth: 108
                Layout.minimumWidth: 100
                Layout.preferredHeight: 34
                model: ["2 × 2", "3 × 2", "3 × 3"]
                // The combo already reserves the arrow in its right padding.
                contentItem: QDText {
                    text: gridSelector.displayText
                    verticalAlignment: Text.AlignVCenter
                    horizontalAlignment: Text.AlignHCenter
                }
                currentIndex: [4, 6, 9].indexOf(wall.gridSize)
                onActivated: function(index) {
                    wall.hideEmpty = false
                    wall.setGridSize([4, 6, 9][index])
                }
            }
            WallButton {
                visible: wall.members.length > 0
                text: wall.narrow && wall.selecting ? "" : qsTr("Add Device")
                hint: qsTr("Add Device")
                iconText: wall.narrow && !wall.selecting ? "" : FluentIconGlyph.addGlyph
                onClicked: wall.chooseDevice(wall.freeSlot)
            }
            WallButton {
                objectName: "quickdeskWallStart"
                readonly property var targets: (wall.selecting ? wall.checkedDevices : wall.members)
                    .filter(id => wall.canBatchConnect(id))
                visible: targets.length > 0
                text: wall.selecting ? qsTr("Connect Selected (%1)").arg(targets.length) : qsTr("Connect Group")
                hint: qsTr("Preview %1 devices. Offline devices are skipped.").arg(targets.length)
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
            visible: !wall.zoomed && wall.members.length > 0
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
            QDText {
                visible: !wall.selecting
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
                visible: !wall.selecting && (wall.hideEmpty || wall.pageDevices.length < wall.gridSize)
                text: wall.narrow ? "" : hint
                hint: wall.hideEmpty ? qsTr("Show empty slots") : qsTr("Hide empty slots")
                iconText: wall.hideEmpty ? FluentIconGlyph.gridViewGlyph : FluentIconGlyph.fitPageGlyph
                onClicked: wall.hideEmpty = !wall.hideEmpty
            }
            QDText {
                visible: !wall.narrow && !wall.selecting
                text: qsTr("View only")
                color: Theme.textSecondary
                type: QDText.Type.Caption
            }
        }

        RowLayout {
            Layout.fillWidth: true
            visible: wall.zoomed
            WallButton {
                text: qsTr("Back to Grid")
                onClicked: wall.enlargedSlot = -1
            }
            QDText { text: qsTr("View only"); color: Theme.textSecondary }
            Item { Layout.fillWidth: true }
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

        GridLayout {
            visible: wall.members.length > 0
            Layout.fillWidth: true
            Layout.fillHeight: true
            columns: wall.columnCount
            rows: wall.zoomed ? 1 : Math.ceil(wall.tileCount / columns)
            rowSpacing: Theme.spacingSmall
            columnSpacing: Theme.spacingSmall
            uniformCellWidths: true
            uniformCellHeights: true

            Repeater {
                id: tileRepeater
                model: wall.gridSize
                delegate: Rectangle {
                    id: tile
                    objectName: "quickdeskWallSlot-" + slotIndex
                    required property int index
                    readonly property int slotIndex: wall.pageStart + index
                    readonly property string deviceId: wall.slots[slotIndex] || ""
                    readonly property bool compact: width < 300
                    readonly property bool queued: wall.queue.includes(deviceId)
                    readonly property bool showAction: connectAvailable && height >= 120
                        && (!wall.isKnownOffline(deviceId) || !!wall.failures[deviceId] || !!wall.attempts[deviceId])
                    readonly property bool controlAvailable: previewLoader.item && previewLoader.item.sessionState === "connected"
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
                    visible: wall.zoomed ? wall.enlargedSlot === slotIndex : !wall.fitting || !!deviceId
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    Layout.minimumWidth: 0
                    Layout.minimumHeight: 0
                    radius: Theme.radiusSmall
                    color: deviceId || tileHover.hovered ? Theme.surface : Qt.tint(Theme.background, Qt.rgba(Theme.text.r, Theme.text.g, Theme.text.b, 0.018))
                    border.width: wall.checkedDevices.includes(tile.deviceId) ? 2 : 1
                    border.color: wall.reorderTarget === slotIndex || wall.selectedSlot === slotIndex || wall.checkedDevices.includes(tile.deviceId) ? Theme.primary : tileHover.hovered ? Theme.borderHover : Theme.border
                    clip: true

                    HoverHandler { id: tileHover }
                    QDText {
                        visible: !tile.deviceId && !tileHover.hovered && wall.reorderTarget !== tile.slotIndex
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
                        visible: !tile.deviceId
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
                        anchors.margins: 4
                        visible: !!tile.deviceId
                        spacing: Theme.spacingXSmall

                        RowLayout {
                            Layout.fillWidth: true
                            QDCheckBox {
                                objectName: "quickdeskWallSelect-" + tile.deviceId
                                text: ""
                                padding: 4
                                spacing: 0
                                visible: wall.enlargedSlot < 0
                                Accessible.name: qsTr("Select %1").arg(wall.nameFor(tile.deviceId))
                                checkable: false
                                checked: wall.checkedDevices.includes(tile.deviceId)
                                onPressed: wall.rotating = false
                                onClicked: wall.toggleChecked(tile.deviceId)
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
                                    enabled: !!tile.deviceId && wall.enlargedSlot < 0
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
                            Rectangle {
                                width: 7
                                height: 7
                                radius: 4
                                color: previewLoader.item && previewLoader.item.live ? Theme.success
                                    : wall.attempts[tile.deviceId] || tile.controlAvailable || tile.queued ? Theme.warning
                                    : wall.failures[tile.deviceId] ? Theme.error : Theme.textSecondary
                            }
                            WallButton {
                                text: qsTr("Open Control")
                                implicitHeight: 26
                                visible: !tile.compact && tile.controlAvailable
                                onClicked: wall.openControl(tile.deviceId)
                            }
                            WallButton {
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
                                        onTriggered: wall.openControl(tile.deviceId)
                                    }
                                    QDMenuItem {
                                        text: tile.connectText
                                        visible: tile.connectAvailable
                                        onTriggered: tile.requestConnection()
                                    }
                                    QDMenuItem {
                                        text: qsTr("Stop preview")
                                        visible: tile.controlAvailable && wall.stoppableDevices.includes(tile.deviceId)
                                        onTriggered: wall.stopPreviews([tile.deviceId])
                                    }
                                    QDMenuItem {
                                        text: qsTr("Move on Screen Wall")
                                        visible: !wall.zoomed
                                        onTriggered: Qt.callLater(function() { moveMenu.open() })
                                    }
                                    QDMenuItem {
                                        text: qsTr("Remove from Screen Wall")
                                        isDestructive: true
                                        onTriggered: wall.replaceSlot(tile.slotIndex, "")
                                    }
                                }
                                QDMenu {
                                    id: moveMenu
                                    keyboardNavigation: true
                                    onAboutToShow: wall.deviceMenuOpen = true
                                    onAboutToHide: wall.deviceMenuOpen = false
                                    width: 234
                                    x: parent.width - width
                                    y: {
                                        var at = parent.mapToItem(wall.contentItem, 0, 0).y
                                        return Math.max(-at, Math.min(parent.height, wall.height - at - implicitHeight))
                                    }

                                    property var slotActions: []
                                    menuItems: slotActions
                                }
                                Instantiator {
                                    model: wall.gridSize
                                    delegate: QDMenuItem {
                                        required property int index
                                        enabled: wall.pageStart + index !== tile.slotIndex
                                        text: qsTr("Move to slot %1").arg(wall.pageStart + index + 1)
                                        onTriggered: wall.swapSlots(tile.slotIndex, wall.pageStart + index)
                                    }
                                    onObjectAdded: function(index, object) {
                                        var actions = moveMenu.slotActions.slice()
                                        actions.splice(index, 0, object)
                                        moveMenu.slotActions = actions
                                    }
                                    onObjectRemoved: function(index, object) {
                                        moveMenu.slotActions = moveMenu.slotActions.filter(function(action) {
                                            return action !== object
                                        })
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
                            actionHeight: tile.showAction ? 34 : 0
                            WallButton {
                                objectName: "quickdeskWallConnect-" + tile.deviceId
                                text: tile.connectText
                                visible: tile.showAction
                                implicitHeight: 28
                                anchors.horizontalCenter: parent.horizontalCenter
                                y: (parent.height - parent.actionHeight) / 2 + 16
                                onClicked: tile.requestConnection()
                            }
                            displaySource: wall.excludedSessions.includes(deviceId)
                                ? null : (wall.displaySources[deviceId] || null)
                            statusOverride: wall.excludedSessions.includes(deviceId) ? "other-workspace"
                                : tile.queued ? "queued" : wall.attempts[deviceId] || wall.failures[deviceId] || ""
                            previewActive: tile.visible && wall.visible && wall.visibility !== Window.Minimized
                            onPreviewPressed: wall.rotating = false
                            onSelected: {
                                wall.rotating = false
                                wall.selectedSlot = tile.slotIndex
                            }
                            onOpenRequested: wall.enlargedSlot = tile.slotIndex
                        }
                    }
                }
            }
        }

        RowLayout {
            Layout.fillWidth: true
            visible: !wall.zoomed && wall.pageCount > 1
            WallButton {
                objectName: "quickdeskWallRotate"
                pauseOnPress: false
                visible: !wall.selecting
                text: wall.rotating ? qsTr("Pause rotation") : qsTr("Auto page · 10 s")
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
