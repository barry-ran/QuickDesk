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
        var result = {connected: 0, pending: 0, failed: 0, offline: 0, credentials: 0}
        for (var id of slots) {
            if (!id || excludedSessions.includes(id)) continue
            var state = rtcState(id)
            if (state === RtcStatus.Connected) result.connected++
            else if (attempts[id] || (state !== RtcStatus.Disconnected && state !== RtcStatus.Failed)) result.pending++
            else if (failures[id] === "credentials") result.credentials++
            else if (failures[id] === "failed" || state === RtcStatus.Failed) result.failed++
            else if (isKnownOffline(id)) result.offline++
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

    onEnlargedSlotChanged: if (enlargedSlot >= 0) cancelReorder()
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
    onPageCountChanged: if (pageIndex >= pageCount) setPage(pageCount - 1)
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

    function canBatchConnect(deviceId) {
        return canConnect(deviceId) && failures[deviceId] !== "credentials"
    }

    function connectBatch(devices) {
        // Recheck each entry after earlier attempts may have updated the UI.
        for (var id of devices.slice()) {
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
        picker.targetSlot = index
        picker.chosen = []
        search.text = ""
        picker.open()
    }

    onClosing: { cancelReorder(); if (inputGroup) inputGroup.stop(); finished() }
    onActiveChanged: if (!active) cancelReorder()

    Shortcut {
        sequence: "Escape"
        enabled: !!wall.reorderingDevice
        onActivated: wall.cancelReorder()
    }

    Shortcut {
        sequence: "Escape"
        enabled: wall.enlargedSlot >= 0 && !picker.visible && !accessDialog.visible && !groupEditor.visible && !deleteGroup.visible && !fileTransfer.visible
        onActivated: wall.enlargedSlot = -1
    }

    ColumnLayout {
        anchors.fill: parent
        anchors.margins: Theme.spacingLarge
        spacing: Theme.spacingMedium

        RowLayout {
            Layout.fillWidth: true
            QDText {
                text: qsTr("Screen Wall")
                color: Theme.text
                font.bold: true
                font.pixelSize: Theme.fontSizeLarge
            }
            QDText {
                text: qsTr("View only")
                color: Theme.textSecondary
            }
            Item { Layout.fillWidth: true }
            QDText {
                text: qsTr("%1 devices").arg(wall.slots.filter(Boolean).length)
                color: Theme.textSecondary
            }
            QDButton {
                text: qsTr("Back to Grid")
                visible: wall.enlargedSlot >= 0
                onClicked: wall.enlargedSlot = -1
            }
            QDButton {
                text: qsTr("Connect Selected (%1)").arg(wall.checkedDevices.length)
                visible: wall.enlargedSlot < 0
                enabled: wall.checkedDevices.some(wall.canBatchConnect)
                onClicked: wall.connectBatch(wall.checkedDevices)
            }
            QDButton {
                text: qsTr("Add Device")
                onClicked: wall.chooseDevice(wall.freeSlot)
            }
        }

        RowLayout {
            Layout.fillWidth: true
            visible: wall.enlargedSlot < 0

            QDText {
                text: qsTr("Wall Group")
                color: Theme.textSecondary
            }
            QDComboBox {
                id: groupSelector
                objectName: "quickdeskWallGroupSelector"
                Layout.preferredWidth: 190
                Accessible.name: qsTr("Wall Group")
                model: wall.wallGroups.map(function(group) { return group.name || wall.defaultGroupName })
                currentIndex: wall.activeGroup
                onActivated: function(index) {
                    if (index !== wall.activeGroup) wall.selectGroup(index)
                }
            }
            QDButton {
                text: qsTr("Manage Groups")
                buttonType: QDButton.Type.Secondary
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
            Item { Layout.fillWidth: true }
            QDButton {
                text: qsTr("Connect Group")
                enabled: wall.slots.some(wall.canBatchConnect)
                onClicked: wall.connectBatch(wall.slots)
            }
        }

        RowLayout {
            Layout.fillWidth: true
            visible: wall.enlargedSlot < 0

            QDText {
                objectName: "quickdeskWallGroupStatus"
                Layout.fillWidth: true
                wrapMode: Text.WordWrap
                color: Theme.textSecondary
                text: {
                    var status = wall.groupStatus
                    var labels = [qsTr("Connected: %1").arg(status.connected),
                                  qsTr("Offline: %1").arg(status.offline),
                                  qsTr("Failed: %1").arg(status.failed)]
                    if (status.pending) labels.push(qsTr("Connecting: %1").arg(status.pending))
                    if (status.credentials) labels.push(qsTr("Needs Code: %1").arg(status.credentials))
                    return labels.join(" · ")
                }
            }
            QDButton {
                text: qsTr("Retry Failed")
                buttonType: QDButton.Type.Secondary
                enabled: wall.retryDevices.length > 0
                onClicked: wall.connectBatch(wall.retryDevices)
            }
            QDButton {
                text: qsTr("Stop Group Previews")
                buttonType: QDButton.Type.Secondary
                enabled: wall.stoppableDevices.length > 0
                onClicked: wall.stopGroup(wall.slots.slice())
            }
        }

        RowLayout {
            Layout.fillWidth: true
            visible: wall.enlargedSlot < 0 && (wall.checkedDevices.length > 0 || wall.fileBatch.rows.length > 0)
            QDText {
                Layout.fillWidth: true
                color: Theme.textSecondary
                text: qsTr("%1 devices selected").arg(wall.checkedDevices.length)
                visible: wall.checkedDevices.length > 0
            }
            Item { Layout.fillWidth: true; visible: !wall.checkedDevices.length }
            QDButton {
                text: qsTr("Group Control")
                objectName: "quickdeskWallGroupControl"
                buttonType: QDButton.Type.Secondary
                visible: wall.inputGroup !== null && wall.checkedDevices.length >= 2
                onClicked: wall.reviewGroupControl()
            }
            QDButton {
                text: qsTr("Send Files")
                buttonType: QDButton.Type.Secondary
                enabled: !wall.fileBatch.activeCount
                visible: wall.checkedDevices.length > 0
                onClicked: wall.reviewFileTargets()
            }
            QDButton {
                text: wall.fileBatch.activeCount
                    ? qsTr("File Transfers (%1)").arg(wall.fileBatch.activeCount) : qsTr("File Transfers")
                buttonType: QDButton.Type.Secondary
                visible: wall.fileBatch.rows.length > 0
                onClicked: fileTransfer.showTransfers()
            }
        }

        RowLayout {
            Layout.fillWidth: true
            visible: wall.enlargedSlot < 0

            QDText {
                text: qsTr("Grid")
                color: Theme.textSecondary
            }
            QDComboBox {
                objectName: "quickdeskWallGridSelector"
                Accessible.name: qsTr("Grid")
                Layout.preferredWidth: 90
                model: ["2 × 2", "3 × 2", "3 × 3"]
                currentIndex: [4, 6, 9].indexOf(wall.gridSize)
                onActivated: function(index) { wall.setGridSize([4, 6, 9][index]) }
            }
            Item { Layout.fillWidth: true }
            QDButton {
                text: qsTr("Previous Page")
                buttonType: QDButton.Type.Secondary
                enabled: wall.pageIndex > 0
                onClicked: wall.setPage(wall.pageIndex - 1)
            }
            QDText {
                text: qsTr("Page %1 of %2").arg(wall.pageIndex + 1).arg(wall.pageCount)
                color: Theme.textSecondary
            }
            QDButton {
                text: qsTr("Next Page")
                buttonType: QDButton.Type.Secondary
                enabled: wall.pageIndex + 1 < wall.pageCount
                onClicked: wall.setPage(wall.pageIndex + 1)
            }
        }

        GridLayout {
            Layout.fillWidth: true
            Layout.fillHeight: true
            columns: wall.enlargedSlot >= 0 ? 1 : (wall.gridSize === 4 ? 2 : 3)
            rows: wall.enlargedSlot >= 0 ? 1 : (wall.gridSize === 9 ? 3 : 2)
            rowSpacing: Theme.spacingMedium
            columnSpacing: Theme.spacingMedium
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
                    readonly property bool compact: width < 250
                    readonly property bool controlAvailable: previewLoader.item && previewLoader.item.sessionState === "connected"
                    readonly property bool connectAvailable: !!wall.attempts[deviceId] || wall.canConnect(deviceId)
                    readonly property string connectText: wall.attempts[deviceId] ? qsTr("Cancel Connection")
                        : wall.failures[deviceId] === "credentials" ? qsTr("Enter Access Code")
                        : wall.failures[deviceId] ? qsTr("Retry") : qsTr("Connect")

                    function requestConnection() {
                        if (wall.attempts[deviceId]) wall.cancelConnection(deviceId)
                        else if (wall.failures[deviceId] === "credentials") {
                            accessDialog.deviceId = deviceId
                            accessDialog.open()
                        } else wall.connectDevice(deviceId, "")
                    }
                    visible: wall.enlargedSlot < 0 || wall.enlargedSlot === slotIndex
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    Layout.minimumWidth: 0
                    Layout.minimumHeight: 0
                    radius: Theme.radiusSmall
                    color: Theme.surface
                    border.width: 1
                    border.color: wall.reorderTarget === slotIndex || wall.selectedSlot === slotIndex ? Theme.primary : Theme.border
                    clip: true

                    QDButton {
                        anchors.centerIn: parent
                        visible: !tile.deviceId
                        text: qsTr("Add Device")
                        onClicked: wall.chooseDevice(tile.slotIndex)
                    }

                    ColumnLayout {
                        anchors.fill: parent
                        anchors.margins: Theme.spacingSmall
                        visible: !!tile.deviceId
                        spacing: Theme.spacingXSmall

                        RowLayout {
                            Layout.fillWidth: true
                            QDCheckBox {
                                objectName: "quickdeskWallSelect-" + tile.deviceId
                                text: ""
                                visible: wall.enlargedSlot < 0
                                Accessible.name: qsTr("Select %1").arg(wall.nameFor(tile.deviceId))
                                checkable: false
                                checked: wall.checkedDevices.includes(tile.deviceId)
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
                                    elide: Text.ElideRight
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
                                        text: qsTr("Drag to reorder")
                                    }
                                    function toWall(mouse) {
                                        return mapToItem(wall.contentItem, mouse.x, mouse.y)
                                    }
                                    onPressed: function(mouse) {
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
                            QDButton {
                                text: qsTr("Open Control")
                                buttonType: QDButton.Type.Secondary
                                visible: !tile.compact && tile.controlAvailable
                                enabled: visible
                                onClicked: wall.openControl(tile.deviceId)
                            }
                            QDButton {
                                objectName: "quickdeskWallConnect-" + tile.deviceId
                                text: tile.connectText
                                visible: !tile.compact && tile.connectAvailable
                                onClicked: tile.requestConnection()
                            }
                            QDButton {
                                objectName: "quickdeskWallActions-" + tile.deviceId
                                text: "⋯"
                                implicitWidth: 28
                                leftPadding: 4
                                rightPadding: 4
                                buttonType: QDButton.Type.Ghost
                                Accessible.name: qsTr("Device Actions")
                                onClicked: tile.compact ? actionMenu.open() : moveMenu.open()
                                QDMenu {
                                    id: actionMenu
                                    keyboardNavigation: true
                                    width: 214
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
                                        text: qsTr("Move on Screen Wall")
                                        onTriggered: Qt.callLater(function() { moveMenu.open() })
                                    }
                                    QDMenuItem {
                                        text: qsTr("Remove")
                                        onTriggered: wall.replaceSlot(tile.slotIndex, "")
                                    }
                                }
                                QDMenu {
                                    id: moveMenu
                                    keyboardNavigation: true
                                    width: 214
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
                            QDButton {
                                text: qsTr("Remove")
                                buttonType: QDButton.Type.Ghost
                                implicitWidth: contentItem.implicitWidth + leftPadding + rightPadding
                                Accessible.name: qsTr("Remove from Screen Wall")
                                visible: !tile.compact
                                onClicked: wall.replaceSlot(tile.slotIndex, "")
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
                            displaySource: wall.excludedSessions.includes(deviceId)
                                ? null : (wall.displaySources[deviceId] || null)
                            statusOverride: wall.excludedSessions.includes(deviceId) ? "other-workspace"
                                : wall.attempts[deviceId] || wall.failures[deviceId] || ""
                            previewActive: tile.visible && wall.visible && wall.visibility !== Window.Minimized
                            onSelected: wall.selectedSlot = tile.slotIndex
                            onOpenRequested: wall.enlargedSlot = tile.slotIndex
                        }
                    }
                }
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
        title: qsTr("Add Device to Screen Wall")
        dialogWidth: Math.min(wall.width - 48, 480)
        dialogHeight: Math.min(wall.height - 24, 480)
        property int targetSlot: -1
        property var chosen: []
        readonly property var candidates: {
            var result = []
            var seen = new Set()
            var query = search.text.trim().toLowerCase()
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
            wall.addDevices(chosen, targetSlot)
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
                    checked: picker.chosen.includes(modelData.id)
                    onClicked: picker.toggleDevice(modelData.id)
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
                text: qsTr("Add Selected (%1)").arg(picker.chosen.length)
                enabled: picker.chosen.length > 0
                onClicked: picker.addSelection()
            }
        ]
    }
}
