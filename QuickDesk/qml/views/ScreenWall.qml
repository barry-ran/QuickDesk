// Copyright 2026 QuickDesk Authors
import QtQuick
import QtQuick.Controls
import QtQuick.Window
import QtQuick.Layouts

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
                if (slots[i] !== reorderingDevice) reorderTarget = i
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
    property var slots: ["", "", "", ""]
    property var wallGroups: [{name: "", slots: ["", "", "", ""]}]
    property int activeGroup: 0
    readonly property string defaultGroupName: qsTr("Default Wall")
    property int selectedSlot: -1
    readonly property int freeSlot: slots.indexOf("")
    signal slotsEdited(var entries)
    signal finished()
    objectName: "quickdeskScreenWall"

    function snapshotGroups() {
        var groups = wallGroups.slice()
        groups[activeGroup] = {name: groups[activeGroup].name, slots: slots.slice()}
        return groups
    }

    function exportWallWorkspace() {
        return {active: activeGroup, groups: snapshotGroups()}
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
            selectedSlot = existing
            return true
        }
        var index = preferredSlot >= 0 && !slots[preferredSlot] ? preferredSlot : freeSlot
        if (index < 0 || index >= slots.length) return false
        return replaceSlot(index, deviceId)
    }

    function replaceSlot(index, deviceId) {
        if (index < 0 || index >= slots.length || slots[index] === deviceId) return false
        if (deviceId && containsDevice(deviceId)) return false
        var entries = slots.slice()
        var previous = entries[index]
        entries[index] = deviceId
        if (previous) checkedDevices = checkedDevices.filter(function(id) { return id !== previous })
        if (!deviceId && enlargedSlot === index) enlargedSlot = -1
        selectedSlot = index
        slots = entries
        slotsEdited(entries)
        return true
    }

    function swapSlots(first, second) {
        if (first < 0 || first >= slots.length || second < 0 || second >= slots.length
                || first === second || !slots[first]) return
        var entries = slots.slice()
        entries[first] = entries[second]
        entries[second] = slots[first]
        selectedSlot = second
        if (enlargedSlot === first) enlargedSlot = second
        else if (enlargedSlot === second) enlargedSlot = first
        slots = entries
        slotsEdited(entries)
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
            Label {
                text: qsTr("Screen Wall")
                color: Theme.text
                font.bold: true
                font.pixelSize: Theme.fontSizeLarge
            }
            Label {
                text: qsTr("View only")
                color: Theme.textSecondary
            }
            Item { Layout.fillWidth: true }
            Label {
                text: qsTr("%1 / %2 devices").arg(wall.slots.filter(Boolean).length).arg(wall.slots.length)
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
                enabled: wall.freeSlot >= 0
                onClicked: wall.chooseDevice(wall.freeSlot)
            }
        }

        RowLayout {
            Layout.fillWidth: true
            visible: wall.enlargedSlot < 0

            Label {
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
                Menu {
                    id: groupMenu
                    MenuItem {
                        text: qsTr("New Empty Group")
                        enabled: wall.wallGroups.length < 24
                        onTriggered: wall.showGroupEditor("new")
                    }
                    MenuItem {
                        text: qsTr("Save Current as Group")
                        enabled: wall.wallGroups.length < 24
                        onTriggered: wall.showGroupEditor("copy")
                    }
                    MenuItem {
                        text: qsTr("Rename Group")
                        enabled: wall.activeGroup > 0
                        onTriggered: wall.showGroupEditor("rename")
                    }
                    MenuItem {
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

            Label {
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
            Label {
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

        GridLayout {
            Layout.fillWidth: true
            Layout.fillHeight: true
            columns: wall.enlargedSlot < 0 ? 2 : 1
            rows: wall.enlargedSlot < 0 ? 2 : 1
            rowSpacing: Theme.spacingMedium
            columnSpacing: Theme.spacingMedium
            uniformCellWidths: true
            uniformCellHeights: true

            Repeater {
                id: tileRepeater
                model: 4
                delegate: Rectangle {
                    id: tile
                    objectName: "quickdeskWallSlot-" + index
                    required property int index
                    readonly property string deviceId: wall.slots[index] || ""
                    visible: wall.enlargedSlot < 0 || wall.enlargedSlot === index
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    Layout.minimumWidth: 0
                    Layout.minimumHeight: 0
                    radius: Theme.radiusSmall
                    color: Theme.surface
                    border.width: 1
                    border.color: wall.reorderTarget === index || wall.selectedSlot === index ? Theme.primary : Theme.border
                    clip: true

                    QDButton {
                        anchors.centerIn: parent
                        visible: !tile.deviceId
                        text: qsTr("Add Device")
                        onClicked: wall.chooseDevice(tile.index)
                    }

                    ColumnLayout {
                        anchors.fill: parent
                        anchors.margins: Theme.spacingSmall
                        visible: !!tile.deviceId
                        spacing: Theme.spacingXSmall

                        RowLayout {
                            Layout.fillWidth: true
                            CheckBox {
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
                                Label {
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
                                    ToolTip.visible: enabled && containsMouse && !pressed
                                    ToolTip.delay: 600
                                    ToolTip.text: qsTr("Drag to reorder")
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
                                        else if (!started && containsMouse) wall.selectedSlot = tile.index
                                    }
                                    onCanceled: wall.cancelReorder()
                                }
                            }
                            QDButton {
                                text: qsTr("Open Control")
                                buttonType: QDButton.Type.Secondary
                                visible: previewLoader.item && previewLoader.item.sessionState === "connected"
                                enabled: visible
                                onClicked: wall.openControl(tile.deviceId)
                            }
                            QDButton {
                                objectName: "quickdeskWallConnect-" + tile.deviceId
                                text: wall.attempts[tile.deviceId] ? qsTr("Cancel Connection")
                                    : wall.failures[tile.deviceId] === "credentials" ? qsTr("Enter Access Code")
                                    : wall.failures[tile.deviceId] ? qsTr("Retry") : qsTr("Connect")
                                visible: !!wall.attempts[tile.deviceId] || wall.canConnect(tile.deviceId)
                                onClicked: {
                                    if (wall.attempts[tile.deviceId]) wall.cancelConnection(tile.deviceId)
                                    else if (wall.failures[tile.deviceId] === "credentials") {
                                        accessDialog.deviceId = tile.deviceId
                                        accessDialog.open()
                                    } else wall.connectDevice(tile.deviceId, "")
                                }
                            }
                            QDButton {
                                text: "⋯"
                                implicitWidth: 28
                                leftPadding: 4
                                rightPadding: 4
                                buttonType: QDButton.Type.Ghost
                                Accessible.name: qsTr("Move on Screen Wall")
                                onClicked: moveMenu.open()
                                Menu {
                                    id: moveMenu
                                    Repeater {
                                        model: wall.slots.length
                                        MenuItem {
                                            required property int index
                                            enabled: index !== tile.index
                                            text: qsTr("Move to slot %1").arg(index + 1)
                                            onTriggered: wall.swapSlots(tile.index, index)
                                        }
                                    }
                                }
                            }
                            QDButton {
                                text: qsTr("Remove")
                                buttonType: QDButton.Type.Ghost
                                implicitWidth: contentItem.implicitWidth + leftPadding + rightPadding
                                Accessible.name: qsTr("Remove from Screen Wall")
                                onClicked: wall.replaceSlot(tile.index, "")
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
                        visible: wall.reorderTarget === tile.index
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
                            onSelected: wall.selectedSlot = tile.index
                            onOpenRequested: wall.enlargedSlot = tile.index
                        }
                    }
                }
            }
        }
    }

    Dialog {
        id: groupReview
        objectName: "quickdeskWallGroupReview"
        anchors.centerIn: parent
        width: 460
        modal: true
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
        contentItem: ColumnLayout {
            Label {
                Layout.fillWidth: true
                text: qsTr("Select the device you will operate. Only the listed ready devices will receive keyboard and mouse input.")
                wrapMode: Text.WordWrap
            }
            Repeater {
                model: groupReview.reviewed
                delegate: Label {
                    Layout.fillWidth: true
                    required property var modelData
                    textFormat: Text.PlainText
                    elide: Text.ElideRight
                    text: modelData.geometry.token
                        ? qsTr("%1 · %2").arg(modelData.name).arg(modelData.id)
                        : qsTr("%1 · %2 (not ready)").arg(modelData.name).arg(modelData.id)
                }
            }
            ComboBox {
                id: groupSource
                objectName: "quickdeskWallGroupSource"
                Layout.fillWidth: true
                model: groupReview.ready
                textRole: "name"
                valueRole: "id"
                enabled: count >= 2
            }
        }
        footer: DialogButtonBox {
            Button {
                text: qsTr("Cancel")
                DialogButtonBox.buttonRole: DialogButtonBox.RejectRole
            }
            Button {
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
            onRejected: groupReview.reject()
        }
    }

    WallFileTransferDialog {
        id: fileTransfer
        batch: wall.fileBatch
        currentTargetFor: wall.uploadTargetFor
        connectionRevision: wall.connectionRevision
    }

    Dialog {
        id: groupEditor
        anchors.centerIn: parent
        modal: true
        width: 380
        property string mode: "new"
        title: mode === "rename" ? qsTr("Rename Group")
            : mode === "copy" ? qsTr("Save Current as Group") : qsTr("New Empty Group")
        palette.window: Theme.surface
        palette.windowText: Theme.text
        onOpened: {
            groupName.forceActiveFocus()
            groupName.selectAll()
        }
        function submit() {
            if (wall.editGroup(mode, groupName.text)) close()
        }
        contentItem: QDTextField {
            id: groupName
            objectName: "quickdeskWallGroupName"
            maximumLength: 32
            placeholderText: qsTr("Group name")
            Accessible.name: placeholderText
            error: text.trim().length > 0 && !wall.validGroupName(text, groupEditor.mode === "rename" ? wall.activeGroup : -1)
            ToolTip.visible: error && activeFocus
            ToolTip.text: qsTr("Choose a unique group name.")
            onAccepted: groupEditor.submit()
        }
        footer: DialogButtonBox {
            QDButton {
                text: qsTr("Cancel")
                buttonType: QDButton.Type.Secondary
                DialogButtonBox.buttonRole: DialogButtonBox.RejectRole
            }
            QDButton {
                text: qsTr("Save Group")
                enabled: wall.validGroupName(groupName.text, groupEditor.mode === "rename" ? wall.activeGroup : -1)
                DialogButtonBox.buttonRole: DialogButtonBox.ActionRole
                onClicked: groupEditor.submit()
            }
        }
    }

    Dialog {
        id: deleteGroup
        anchors.centerIn: parent
        modal: true
        width: 380
        title: qsTr("Delete Group")
        palette.window: Theme.surface
        palette.windowText: Theme.text
        standardButtons: Dialog.Ok | Dialog.Cancel
        contentItem: Label {
            color: Theme.text
            text: qsTr("Delete this wall layout? Your devices will not be removed.")
            wrapMode: Text.WordWrap
        }
        onAccepted: wall.removeActiveGroup()
    }

    Dialog {
        id: accessDialog
        anchors.centerIn: parent
        modal: true
        title: qsTr("Enter Access Code")
        width: Math.min(wall.width - 48, 420)
        property string deviceId: ""
        palette.window: Theme.surface
        palette.windowText: Theme.text
        background: Rectangle {
            color: Theme.surface
            radius: Theme.radiusMedium
            border.color: Theme.border
        }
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
        contentItem: ColumnLayout {
            Label {
                Layout.fillWidth: true
                color: Theme.text
                text: accessDialog.deviceId ? wall.nameFor(accessDialog.deviceId) : ""
                elide: Text.ElideRight
            }
            QDTextField {
                id: accessCode
                objectName: "quickdeskWallAccessCode"
                Layout.fillWidth: true
                placeholderText: qsTr("Access code")
                Accessible.name: placeholderText
                echoMode: TextInput.Password
                onAccepted: accessDialog.submit()
            }
        }
        footer: DialogButtonBox {
            QDButton {
                text: qsTr("Cancel")
                buttonType: QDButton.Type.Secondary
                DialogButtonBox.buttonRole: DialogButtonBox.RejectRole
            }
            QDButton {
                text: qsTr("Connect")
                enabled: !!accessCode.text.trim()
                DialogButtonBox.buttonRole: DialogButtonBox.ActionRole
                onClicked: accessDialog.submit()
            }
        }
    }

    Dialog {
        id: picker
        anchors.centerIn: parent
        modal: true
        title: qsTr("Add Device to Screen Wall")
        width: Math.min(wall.width - 48, 480)
        palette.window: Theme.surface
        palette.windowText: Theme.text
        palette.base: Theme.background
        palette.text: Theme.text
        palette.buttonText: Theme.text
        palette.highlight: Theme.primary
        palette.highlightedText: Theme.textOnPrimary
        background: Rectangle {
            color: Theme.surface
            radius: Theme.radiusMedium
            border.color: Theme.border
        }
        property int targetSlot: -1
        property var chosen: []
        readonly property int capacity: wall.slots.filter(function(id) { return !id }).length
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
            else if (chosen.length < capacity)
                chosen = chosen.concat([deviceId])
        }

        function addSelection() {
            var selected = chosen.slice()
            for (var i = 0; i < selected.length; ++i)
                wall.addDevice(selected[i], i === 0 ? targetSlot : -1)
            picker.close()
        }

        contentItem: ColumnLayout {
            spacing: Theme.spacingSmall
            QDTextField {
                id: search
                objectName: "quickdeskWallSearch"
                Layout.fillWidth: true
                placeholderText: qsTr("Search by name or device ID")
                Accessible.name: placeholderText
            }
            Label {
                Layout.fillWidth: true
                visible: !picker.candidates.length
                text: search.text.trim() ? qsTr("No matching devices.") : qsTr("No other devices to add.")
                wrapMode: Text.WordWrap
            }
            ListView {
                Layout.fillWidth: true
                Layout.preferredHeight: Math.min(count, 6) * 44
                clip: true
                ScrollBar.vertical: ScrollBar {}
                model: picker.candidates
                delegate: CheckDelegate {
                    required property var modelData
                    width: ListView.view.width
                    height: 44
                    text: modelData.name === modelData.id ? modelData.name : modelData.name + " (" + modelData.id + ")"
                    checkable: false
                    checked: picker.chosen.includes(modelData.id)
                    enabled: checked || picker.chosen.length < picker.capacity
                    onClicked: picker.toggleDevice(modelData.id)
                }
            }
        }
        footer: DialogButtonBox {
            QDButton {
                text: qsTr("Cancel")
                buttonType: QDButton.Type.Secondary
                DialogButtonBox.buttonRole: DialogButtonBox.RejectRole
            }
            QDButton {
                text: qsTr("Add Selected (%1)").arg(picker.chosen.length)
                enabled: picker.chosen.length > 0
                DialogButtonBox.buttonRole: DialogButtonBox.ActionRole
                onClicked: picker.addSelection()
            }
        }
    }
}
