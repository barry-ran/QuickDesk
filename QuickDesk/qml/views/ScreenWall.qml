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

    function chooseDevice(index) {
        picker.targetSlot = index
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
            Label { text: "2 × 2"; color: Theme.textSecondary }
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
        standardButtons: Dialog.Cancel
        width: Math.min(wall.width - 48, 400)
        property int targetSlot: -1

        function selectDevice(deviceId) {
            // Adding an item refreshes candidates and can destroy its delegate.
            if (wall.addDevice(deviceId, picker.targetSlot))
                picker.close()
        }

        readonly property var candidates: wall.clientManager ? wall.clientManager.connectedDeviceIds.filter(function(id) {
            return !wall.containsDevice(id)
        }) : []

        contentItem: ColumnLayout {
            Label {
                Layout.fillWidth: true
                text: qsTr("Choose a device from your current remote sessions.")
                wrapMode: Text.WordWrap
            }
            Label {
                visible: !picker.candidates.length
                text: qsTr("No other remote sessions. Connect to a device first.")
                Layout.fillWidth: true
                wrapMode: Text.WordWrap
                color: Theme.textSecondary
            }
            ListView {
                Layout.fillWidth: true
                Layout.preferredHeight: Math.min(count, 5) * 38
                clip: true
                ScrollBar.vertical: ScrollBar {}
                model: picker.candidates
                delegate: ItemDelegate {
                    required property string modelData
                    width: ListView.view.width
                    height: 38
                    text: wall.nameFor(modelData)
                    onClicked: picker.selectDevice(modelData)
                }
            }
        }
    }
}
