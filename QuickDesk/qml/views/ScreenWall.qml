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
    property var deviceCatalog: []
    property var slots: ["", "", "", ""]
    property int selectedSlot: -1
    readonly property int freeSlot: slots.indexOf("")
    signal slotsEdited(var entries)
    signal finished()
    objectName: "quickdeskScreenWall"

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
        entries[index] = deviceId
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
        slots = entries
        slotsEdited(entries)
    }

    function chooseDevice(index) {
        picker.targetSlot = index
        picker.chosen = []
        search.text = ""
        picker.open()
    }

    onClosing: finished()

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
                text: qsTr("Add Device")
                enabled: wall.freeSlot >= 0
                onClicked: wall.chooseDevice(wall.freeSlot)
            }
        }

        GridLayout {
            Layout.fillWidth: true
            Layout.fillHeight: true
            columns: 2
            rows: 2
            rowSpacing: Theme.spacingMedium
            columnSpacing: Theme.spacingMedium
            uniformCellWidths: true
            uniformCellHeights: true

            Repeater {
                model: 4
                delegate: Rectangle {
                    id: tile
                    required property int index
                    readonly property string deviceId: wall.slots[index] || ""
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    Layout.minimumWidth: 0
                    Layout.minimumHeight: 0
                    radius: Theme.radiusSmall
                    color: Theme.surface
                    border.width: 1
                    border.color: wall.selectedSlot === index ? Theme.primary : Theme.border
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
                            Label {
                                Layout.fillWidth: true
                                text: tile.deviceId ? wall.nameFor(tile.deviceId) : ""
                                elide: Text.ElideRight
                                color: Theme.text
                            }
                            QDButton {
                                text: qsTr("Open Control")
                                buttonType: QDButton.Type.Secondary
                                enabled: previewLoader.item && previewLoader.item.sessionExists
                                onClicked: wall.openControl(tile.deviceId)
                            }
                            QDButton {
                                text: "⋯"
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

                    Component {
                        id: passivePreview
                        WallPreview {
                            deviceId: previewLoader.boundDevice
                            clientManager: wall.clientManager
                            previewActive: wall.visible && wall.visibility !== Window.Minimized
                            onSelected: wall.selectedSlot = tile.index
                            onOpenRequested: wall.openControl(deviceId)
                        }
                    }
                }
            }
        }
    }

    Dialog {
        id: picker
        anchors.centerIn: parent
        modal: true
        title: qsTr("Add Device to Screen Wall")
        width: Math.min(wall.width - 48, 480)
        property int targetSlot: -1
        property var chosen: []
        readonly property int capacity: wall.slots.filter(function(id) { return !id }).length
        readonly property var candidates: {
            var result = []
            var seen = new Set()
            var query = search.text.trim().toLowerCase()
            var options = wall.deviceCatalog.concat(wall.clientManager
                ? wall.clientManager.connectedDeviceIds.map(function(id) { return { id: id } }) : [])
            for (var row of options) {
                if (!row.id || seen.has(row.id) || wall.containsDevice(row.id)) continue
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
            TextField {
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
