// Copyright 2026 QuickDesk Authors
import QtQuick
import QtQuick.Controls
import QtQuick.Dialogs as Native
import QtQuick.Layouts

import "../component"

WorkspaceDialog {
    id: dialog
    objectName: "quickdeskWallFileTransfer"
    dialogWidth: Math.min(width - 32, 570)
    dialogHeight: Math.min(height - 24, 500)
    title: reviewing ? qsTr("Send Files to Selected Devices") : qsTr("Wall File Transfers")
    required property var batch
    required property var currentTargetFor
    required property int connectionRevision
    property bool reviewing: false
    property bool denied: false
    Connections {
        target: dialog.batch
        function onAuthorizationFailed() { dialog.denied = true }
    }
    property var targets: []
    property var files: []
    readonly property int maxFiles: 20
    readonly property bool foldersAvailable: {
        var revision = connectionRevision
        return reviewing && !!batch && !!batch.clientManager
            && typeof batch.clientManager.supportsFolderUpload === "function"
            && batch.clientManager.supportsFolderUpload()
    }
    readonly property var reviewedTargets: {
        var revision = connectionRevision
        return targets.map(function(target) {
            if (!target.token || currentTargetFor(target.id) === target.token) return target
            return Object.assign({}, target, {token: "", reason: qsTr("Connection changed")})
        })
    }
    readonly property int readyCount: reviewedTargets.filter(function(target) { return !!target.token }).length

    function review(selection) {
        denied = false
        targets = selection
        files = []
        reviewing = true
        open()
    }

    function loadFiles(urls) {
        files = []
        appendFiles(urls, false)
    }

    function appendFiles(urls, folder) {
        if (!reviewing || batch.roles.pending || (folder && !foldersAvailable)) return
        var next = files.slice()
        for (var url of urls) {
            var raw = url.toString()
            if (folder && raw.endsWith("/") && raw.length > 11) raw = raw.slice(0, -1)
            if (!raw || next.some(row => row.url === raw)) continue
            var name = raw.substring(raw.lastIndexOf("/") + 1)
            try { name = decodeURIComponent(name) } catch (_) {}
            next.push({url: raw, name: folder ? name + ".zip" : name, folder: folder})
        }
        files = next
    }

    function submit() {
        if (!reviewing || batch.activeCount || !files.length || files.length > maxFiles) return
        var ready = targets.filter(function(target) {
            return !!target.token && currentTargetFor(target.id) === target.token
        })
        if (!ready.length) return
        var chosen = files.slice()
        denied = false
        batch.authorize(ready.map(row => row.id), function() {
            if (!dialog.opened || !dialog.reviewing) return
            batch.start(ready, chosen, currentTargetFor)
            files = []
            targets = []
            reviewing = false
        })
    }

    function rowStatus(row) {
        switch (row.status) {
        case "complete": return qsTr("Sent")
        case "queued": return row.paused ? qsTr("Paused: previous delivery not confirmed") : qsTr("Queued")
        case "uploading": return qsTr("Sending %1%").arg(Math.floor(row.progress * 100))
        case "cancelling": return qsTr("Cancelling")
        case "cancelled": return qsTr("Cancelled")
        case "uncertain":
        case "disconnected": return qsTr("Delivery not confirmed")
        case "target-changed": return qsTr("Connection changed; not sent")
        case "not-queued": return qsTr("Could not queue; check the file and connection")
        default: return qsTr("Failed")
        }
    }

    function showTransfers() {
        reviewing = false
        open()
    }

    onClosed: {
        if (batch.roles.pending) batch.roles.release()
        chooser.close()
        folderChooser.close()
        files = []
        targets = []
    }

    Native.FileDialog {
        id: chooser
        title: qsTr("Select Files to Upload")
        fileMode: Native.FileDialog.OpenFiles
        onAccepted: if (dialog.opened) dialog.appendFiles(selectedFiles, false)
    }
    Native.FolderDialog {
        id: folderChooser
        title: qsTr("Choose Folder…")
        onAccepted: if (dialog.opened) dialog.appendFiles([selectedFolder], true)
    }

    body: [ColumnLayout {
        QDText {
            Layout.fillWidth: true
            wrapMode: Text.WordWrap
            visible: dialog.denied || dialog.batch.roles.pending
            color: Theme.textSecondary
            text: dialog.denied ? qsTr("File transfer permission was not granted.") : qsTr("Waiting for file transfer permission…")
        }
        anchors.fill: parent
        spacing: Theme.spacingSmall
        QDText {
            Layout.fillWidth: true
            visible: dialog.reviewing
            text: qsTr("Only selected devices that are ready to receive files will be included.")
            wrapMode: Text.WordWrap
        }
        ListView {
            objectName: "quickdeskWallFileTargets"
            Layout.fillWidth: true
            Layout.fillHeight: true
            visible: dialog.reviewing
            clip: true
            ScrollBar.vertical: QDScrollBar {}
            model: dialog.reviewing ? dialog.reviewedTargets : []
            delegate: QDText {
                required property var modelData
                width: ListView.view.width - Theme.spacingMedium
                height: Math.max(26, implicitHeight)
                text: !modelData.token
                    ? qsTr("%1 · %2 · Skipped (%3)").arg(modelData.name).arg(modelData.id).arg(modelData.reason)
                    : qsTr("%1 · %2").arg(modelData.name).arg(modelData.id)
                textFormat: Text.PlainText
                wrapMode: Text.WrapAnywhere
                color: modelData.token ? Theme.text : Theme.textSecondary
            }
        }
        RowLayout {
            Layout.fillWidth: true
            visible: dialog.reviewing
            enabled: !dialog.batch.roles.pending
            QDButton {
                buttonType: QDButton.Type.Secondary
                text: qsTr("Choose Files…")
                onClicked: chooser.open()
            }
            QDButton {
                visible: dialog.foldersAvailable
                buttonType: QDButton.Type.Secondary
                text: qsTr("Choose Folder…")
                onClicked: folderChooser.open()
            }
            QDText {
                Layout.fillWidth: true
                Layout.minimumWidth: 0
                visible: dialog.foldersAvailable
                type: QDText.Type.Caption
                wrapMode: Text.WordWrap
                color: Theme.textSecondary
                text: qsTr("Folders are sent as ZIP archives.")
            }
        }
        QDText {
            visible: dialog.reviewing && dialog.files.length > dialog.maxFiles
            text: qsTr("Select up to %1 files per batch.").arg(dialog.maxFiles)
        }
        ListView {
            Layout.fillWidth: true
            Layout.preferredHeight: Math.min(count, 3) * 26
            visible: dialog.reviewing && count > 0
            clip: true
            ScrollBar.vertical: QDScrollBar {}
            model: dialog.reviewing ? dialog.files : []
            delegate: RowLayout {
                required property var modelData
                required property int index
                width: ListView.view.width - 16
                height: 26
                QDText {
                    Layout.fillWidth: true
                    Layout.minimumWidth: 0
                    text: modelData.name
                    textFormat: Text.PlainText
                    elide: Text.ElideMiddle
                }
                QDButton {
                    objectName: "quickdeskWallRemoveFile-" + index
                    enabled: !dialog.batch.roles.pending
                    buttonType: QDButton.Type.Ghost
                    implicitWidth: 26
                    implicitHeight: 24
                    padding: 2
                    iconText: FluentIconGlyph.cancelGlyph
                    Accessible.name: qsTr("Remove %1").arg(modelData.name)
                    onClicked: dialog.files = dialog.files.filter(row => row.url !== modelData.url)
                }
            }
        }
        QDText {
            Layout.fillWidth: true
            visible: !dialog.reviewing
            text: qsTr("%1 of %2 deliveries sent · %3 pending").arg(dialog.batch.completeCount)
                .arg(dialog.batch.rows.length).arg(dialog.batch.activeCount)
        }
        QDText {
            Layout.fillWidth: true
            visible: !dialog.reviewing && dialog.batch.pausedCount > 0
            text: qsTr("%1 waiting in paused queues. You can still send to other devices.").arg(dialog.batch.pausedCount)
            wrapMode: Text.WordWrap
        }
        ListView {
            Layout.fillWidth: true
            Layout.fillHeight: true
            visible: !dialog.reviewing
            clip: true
            ScrollBar.vertical: QDScrollBar {}
            model: dialog.batch.viewRows
            delegate: RowLayout {
                required property var model
                readonly property var modelData: model
                required property int index
                readonly property string retryToken: {
                    var revision = dialog.connectionRevision
                    return dialog.currentTargetFor(modelData.deviceId)
                }
                width: ListView.view.width - 16
                height: 72
                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: 0
                    QDText {
                        Layout.fillWidth: true
                        text: qsTr("%1 · %2 · %3").arg(modelData.name).arg(modelData.deviceId).arg(modelData.filename)
                        textFormat: Text.PlainText
                        elide: Text.ElideMiddle
                    }
                    QDText {
                        Layout.fillWidth: true
                        text: dialog.rowStatus(modelData)
                        color: Theme.textSecondary
                    }
                    QDText {
                        Layout.fillWidth: true
                        visible: !!modelData.error
                        text: modelData.error
                        textFormat: Text.PlainText
                        elide: Text.ElideRight
                        id: errorDetail
                        QDToolTip {
                            visible: detailHover.hovered && errorDetail.truncated
                            text: errorDetail.text
                        }
                        HoverHandler { id: detailHover }
                    }
                }
                QDButton {
                    visible: !!modelData.paused
                    text: qsTr("Cancel Queued File")
                    buttonType: QDButton.Type.Secondary
                    onClicked: dialog.batch.clientManager.cancelPausedFileUpload(modelData.taskId)
                }
                QDButton {
                    visible: dialog.batch.canRetry(modelData) && dialog.batch.rows.findIndex(function(row) {
                        return row.deviceId === modelData.deviceId && dialog.batch.canRetry(row)
                    }) === index
                    enabled: !!retryToken
                    text: qsTr("Retry Failed for Device")
                    buttonType: QDButton.Type.Secondary
                    onClicked: {
                        var id = modelData.deviceId
                        var token = dialog.currentTargetFor(id)
                        dialog.batch.authorize([id], function() {
                            if (token && token === dialog.currentTargetFor(id)) dialog.batch.retryDevice(id, token)
                        })
                    }
                }
            }
        }
    }]
    footer: [
        QDButton {
            text: dialog.reviewing ? qsTr("Cancel") : qsTr("Close")
            buttonType: QDButton.Type.Secondary
            onClicked: dialog.close()
        },
        QDButton {
            visible: dialog.reviewing
            enabled: dialog.files.length > 0 && dialog.files.length <= dialog.maxFiles
                && dialog.readyCount > 0 && !dialog.batch.activeCount && !dialog.batch.roles.pending
            text: dialog.readyCount === 1 ? qsTr("Send to 1 Device") : qsTr("Send to %1 Devices").arg(dialog.readyCount)
            onClicked: dialog.submit()
        }
    ]
}
