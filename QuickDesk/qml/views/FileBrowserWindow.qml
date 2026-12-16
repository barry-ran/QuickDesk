// Copyright 2026 QuickDesk Authors
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "../component"

Window {
    id: browser
    width: 900
    height: 620
    minimumWidth: 680
    minimumHeight: 440
    objectName: "quickdeskFileBrowserWindow"
    title: qsTr("File Manager")
    color: Theme.background

    // The controller owns authorization, filesystem handles and actual jobs.
    // The view never builds a remote path from displayed text.
    required property string connectionToken
    property string deviceName: ""
    property var clientManager: null
    property var taskIds: []
    readonly property var trackedJobs: clientManager ? (clientManager.fileTransferTasks || []) : []
    property var jobs: trackedJobs.filter(job => taskIds.includes(job.taskId))
    property int requestSequence: 0
    property string submissionError: ""
    property int availabilityRevision: 0
    property bool folderUpload: {
        var revision = availabilityRevision
        return !!clientManager && typeof clientManager.supportsFolderUpload === "function"
            && clientManager.supportsFolderUpload()
    }
    property bool folderDownload: {
        var revision = availabilityRevision
        return !!clientManager && typeof clientManager.supportsFolderDownload === "function"
            && !!browser["targetDeviceId"] && clientManager.supportsFolderDownload(browser["targetDeviceId"])
    }
    property var moving: null
    property bool dropReady: false
    function cancelDrag() {
        moving = null
        dropReady = false
    }
    function beginDrag(source, id) {
        var destination = source.remote ? localFiles : remoteFiles
        if (!connectionToken || !canQueue || transferBusy || !source.ready
                || !destination.ready || !destination.canReceive) return
        moving = {token: connectionToken, upload: !source.remote,
                  from: source.request, to: destination.request,
                  ids: source.selection.includes(id) ? source.selection.slice() : [id]}
    }
    function moveDrag(point) {
        if (!moving) return
        var target = moving.upload ? remoteFiles : localFiles
        dropReady = target.containsDrop(point)
    }
    function endDrag(point) {
        if (!moving) return
        moveDrag(point)
        var drag = moving
        var accepted = dropReady
        cancelDrag()
        var source = drag.upload ? localFiles : remoteFiles
        var destination = drag.upload ? remoteFiles : localFiles
        if (accepted && drag.token === connectionToken && source.request === drag.from
                && destination.request === drag.to) submit(drag.upload, drag.ids)
    }
    Shortcut {
        sequence: "Escape"
        enabled: !!browser.moving
        onActivated: browser.cancelDrag()
    }
    onActiveChanged: if (!active) cancelDrag()
    property bool awaitingInitialBrowse: false
    readonly property bool transferBusy: {
        const changes = trackedJobs
        return !!clientManager && !!connectionToken && clientManager.fileBrowserBusy(connectionToken)
    }
    readonly property bool canQueue: {
        const changes = trackedJobs
        return !clientManager || (!!connectionToken && clientManager.fileBrowserCanStart(connectionToken))
    }
    onTransferBusyChanged: {
        if (transferBusy) cancelDrag()
        if (!transferBusy && awaitingInitialBrowse && visible && connectionToken)
            refreshBoth()
    }
    signal directoryRequested(string session, bool remote, int request, string directory)
    signal batchRequested(string session, bool upload, var files, string destination)

    function refreshBoth() {
        awaitingInitialBrowse = transferBusy
        if (awaitingInitialBrowse) return
        localFiles.load("")
        remoteFiles.load("")
    }

    function directoryResult(session, remote, request, listing) {
        if (!visible || !connectionToken || session !== connectionToken) return
        var pane = remote ? remoteFiles : localFiles
        if (!pane.loading || request !== pane.request) return
        pane.stopWaiting()
        if (!listing || listing.ok !== true || !listing.directory) {
            pane.failed = true
            return
        }
        pane.directory = listing.directory
        pane.parentDirectory = listing.parentDirectory || ""
        pane.canNavigateUp = listing.canNavigateUp === true || !!pane.parentDirectory
        pane.truncated = listing.truncated === true
        pane.displayPath = listing.displayPath || ""
        pane.entries = listing.entries && Number.isInteger(listing.entries.length)
            ? Array.from(listing.entries).filter(row => row && typeof row.name === "string"
                && typeof row.id === "string" && !!row.id) : []
        pane.canReceive = listing.canReceive === true
    }

    function submit(upload, dragged) {
        var source = upload ? localFiles : remoteFiles
        var destination = upload ? remoteFiles : localFiles
        var ids = dragged || source.selection
        if (!connectionToken || !canQueue || transferBusy || !ids.length
                || !source.ready || !destination.ready || !destination.canReceive) return
        submissionError = ""
        if (clientManager) {
            const result = Array.from(clientManager.startFileBrowserBatch(
                connectionToken, upload, ids.slice(), destination.directory) || [])
            if (!result.length) {
                submissionError = qsTr("Nothing was sent. Check the selected files and folder.")
                return
            }
            taskIds = result
        } else {
            batchRequested(connectionToken, upload, ids.slice(), destination.directory)
        }
        source.selection = source.selection.filter(id => !ids.includes(id))
    }

    // Clear selection and pending replies on close or connection generation change.
    onVisibleChanged: {
        cancelDrag()
        if (visible && connectionToken) refreshBoth()
        else {
            awaitingInitialBrowse = false
            submissionError = ""
            localFiles.reset()
            remoteFiles.reset()
        }
    }
    onConnectionTokenChanged: {
        cancelDrag()
        if (!localFiles || !remoteFiles) return
        taskIds = []
        submissionError = ""
        awaitingInitialBrowse = false
        localFiles.reset()
        remoteFiles.reset()
        if (visible && connectionToken) refreshBoth()
    }

    onDirectoryRequested: function(session, remote, request, directory) {
        if (!clientManager) return
        if (remote) clientManager.listRemoteFileBrowserDirectory(session, request, directory)
        else clientManager.listLocalFileBrowserDirectory(session, request, directory)
    }

    Connections {
        target: browser.clientManager
        ignoreUnknownSignals: true
        function onFileBrowserAvailabilityChanged() { browser.availabilityRevision++ }
        function onRemoteFileBrowserDirectory(target, request, listing) {
            browser.directoryResult(target, true, request, listing)
        }
        function onLocalFileBrowserDirectory(target, request, listing) {
            browser.directoryResult(target, false, request, listing)
        }
    }

    component FilePane: ColumnLayout {
        id: pane
        required property bool remote
        property string directory: ""
        property string parentDirectory: ""
        property bool canNavigateUp: false
        property bool truncated: false
        property string displayPath: ""
        property var entries: []
        property var selection: []
        property bool canReceive: false
        property bool loading: false
        property bool failed: false
        property int request: 0
        property string requestedDirectory: ""
        readonly property bool ready: !!directory && !loading && !failed
        readonly property bool allowFolders: ready && directory !== "local-roots"
            && directory !== "remote-roots" && (remote ? browser.folderDownload : browser.folderUpload)
        onAllowFoldersChanged: {
            if (allowFolders || !selection.length) return
            browser.cancelDrag()
            selection = selection.filter(id => entries.some(row => row.id === id && !row.directory))
        }
        function containsDrop(point) {
            var p = files.mapFromItem(browser.contentItem, point.x, point.y)
            return p.x >= 0 && p.x < files.width && p.y >= 0 && p.y < files.height
        }
        readonly property var filteredEntries: {
            var query = filter.text.trim().toLowerCase()
            return !query ? entries : entries.filter(row => row.name.toLowerCase().includes(query))
        }

        Timer {
            id: deadline
            interval: 12000
            onTriggered: {
                pane.loading = false
                pane.failed = true
            }
        }

        function stopWaiting() {
            deadline.stop()
            loading = false
        }

        function reset() {
            directory = ""
            parentDirectory = ""
            canNavigateUp = false
            truncated = false
            displayPath = ""
            entries = []
            selection = []
            canReceive = false
            stopWaiting()
            failed = false
            filter.clear()
        }

        function load(next) {
            if (!browser.connectionToken || browser.transferBusy) return
            browser.cancelDrag()
            browser.submissionError = ""
            requestedDirectory = next
            selection = []
            entries = []
            failed = false
            loading = true
            filter.clear()
            request = ++browser.requestSequence
            deadline.restart()
            browser.directoryRequested(browser.connectionToken, remote, request, next)
        }

        function toggle(file) {
            if (!ready || !file) return
            if (selection.length >= 256 && !selection.includes(file)) {
                browser.submissionError = qsTr("Select up to 256 files at a time.")
                return
            }
            browser.submissionError = ""
            selection = selection.includes(file)
                ? selection.filter(id => id !== file) : selection.concat([file])
        }

        QDText {
            type: QDText.Type.Subtitle
            text: pane.remote ? qsTr("Remote Computer") : qsTr("This Computer")
        }
        RowLayout {
            Layout.fillWidth: true
            QDButton {
                objectName: pane.remote ? "remoteFileBrowserUp" : "localFileBrowserUp"
                text: qsTr("Up One Level")
                buttonType: QDButton.Type.Secondary
                enabled: !browser.transferBusy && pane.ready && pane.canNavigateUp
                onClicked: pane.load(pane.parentDirectory)
            }
            QDText {
                Layout.fillWidth: true
                text: pane.displayPath
                textFormat: Text.PlainText
                elide: Text.ElideMiddle
            }
        }
        QDTextField {
            id: filter
            Layout.fillWidth: true
            placeholderText: qsTr("Filter by Name")
            Accessible.name: placeholderText
            enabled: pane.ready
        }
        QDText {
            Layout.fillWidth: true
            visible: pane.ready && pane.truncated
            wrapMode: Text.WordWrap
            text: qsTr("Only part of this folder is shown.")
        }
        QDText {
            Layout.fillWidth: true
            visible: !pane.ready || !files.count
            wrapMode: Text.WordWrap
            text: pane.loading ? qsTr("Loading…") : pane.failed ? qsTr("Could Not Open Folder")
                : pane.ready ? qsTr("No Matching Files") : qsTr("File Browser Unavailable")
        }
        QDButton {
            text: qsTr("Retry")
            visible: pane.failed
            enabled: !browser.transferBusy
            onClicked: pane.load(pane.requestedDirectory)
        }
        ListView {
            id: files
            objectName: pane.remote ? "remoteTransferDestination" : "localTransferDestination"
            Layout.fillWidth: true
            Layout.fillHeight: true
            clip: true
            model: pane.filteredEntries
            ScrollBar.vertical: QDScrollBar {}
            Rectangle {
                parent: files
                anchors.fill: parent
                z: 10
                visible: !!browser.moving && browser.moving.upload === pane.remote
                color: Qt.rgba(Theme.primary.r, Theme.primary.g, Theme.primary.b, browser.dropReady ? 0.2 : 0.06)
                border.color: Theme.primary
                border.width: browser.dropReady ? 2 : 1
                radius: Theme.radiusSmall
                Rectangle {
                    anchors.centerIn: parent
                    width: dropLabel.implicitWidth + 24
                    height: dropLabel.implicitHeight + 16
                    radius: Theme.radiusMedium
                    color: Theme.surface
                    QDText {
                        id: dropLabel
                        anchors.centerIn: parent
                        text: qsTr("Drop %1 items here").arg(browser.moving ? browser.moving.ids.length : 0)
                    }
                }
            }
            delegate: RowLayout {
                id: row
                required property var modelData
                width: ListView.view.width - Theme.spacingMedium
                height: 40
                readonly property bool selectable: modelData.directory !== true || pane.allowFolders

                QDCheckBox {
                    objectName: "folderSelect-" + row.modelData.id
                    visible: row.modelData.directory === true && pane.allowFolders
                    checkable: false
                    checked: pane.selection.includes(row.modelData.id)
                    enabled: !browser.transferBusy
                    padding: 4
                    spacing: 0
                    Accessible.name: qsTr("Select folder %1 as ZIP").arg(row.modelData.name)
                    onClicked: pane.toggle(row.modelData.id)
                    QDToolTip { visible: parent.hovered; text: parent.Accessible.name }
                }

                QDButton {
                    id: folderButton
                    visible: row.modelData.directory === true
                    enabled: !browser.transferBusy
                    text: row.modelData.name
                    Layout.fillWidth: true
                    buttonType: QDButton.Type.Secondary
                    contentItem: QDText {
                        text: folderButton.text
                        textFormat: Text.PlainText
                        elide: Text.ElideMiddle
                        verticalAlignment: Text.AlignVCenter
                    }
                    onClicked: pane.load(row.modelData.id)
                }
                QDCheckBox {
                    id: fileCheck
                    visible: row.modelData.directory !== true
                    Layout.fillWidth: true
                    text: row.modelData.name
                    checkable: false
                    enabled: !browser.transferBusy
                    checked: pane.selection.includes(row.modelData.id)
                    contentItem: QDText {
                        leftPadding: fileCheck.indicator.width + fileCheck.spacing
                        text: fileCheck.text
                        textFormat: Text.PlainText
                        elide: Text.ElideMiddle
                        verticalAlignment: Text.AlignVCenter
                    }
                    onClicked: pane.toggle(row.modelData.id)
                }
                QDText {
                    visible: row.selectable
                    text: FluentIconGlyph.gripperBarVerticalGlyph
                    font.family: "Segoe Fluent Icons"
                    color: Theme.textSecondary
                    horizontalAlignment: Text.AlignHCenter
                    verticalAlignment: Text.AlignVCenter
                    Layout.preferredWidth: 28
                    Layout.fillHeight: true
                    HoverHandler { id: gripHover }
                    QDToolTip {
                        visible: gripHover.hovered && !browser.moving
                        text: qsTr("Drag to transfer")
                    }
                }
                // A plain click keeps the original button/checkbox behavior.
                // Once grabbed, the gesture carries only the original opaque
                // IDs and may end only in the other pane's current directory.
                DragHandler {
                    id: fileDrag
                    objectName: "fileDrag-" + row.modelData.id
                    enabled: row.selectable && !browser.transferBusy && browser.canQueue
                    target: null
                    acceptedButtons: Qt.LeftButton
                    onActiveChanged: {
                        if (active) {
                            browser.beginDrag(pane, row.modelData.id)
                            browser.moveDrag(centroid.scenePosition)
                        } else if (browser.moving) browser.endDrag(centroid.scenePosition)
                    }
                    onCentroidChanged: if (active) browser.moveDrag(centroid.scenePosition)
                    onCanceled: browser.cancelDrag()
                }
                HoverHandler {
                    enabled: row.selectable
                    cursorShape: fileDrag.active ? Qt.ClosedHandCursor : Qt.OpenHandCursor
                }
            }
        }
    }

    ColumnLayout {
        anchors.fill: parent
        anchors.margins: Theme.spacingLarge
        spacing: Theme.spacingMedium

        RowLayout {
            Layout.fillWidth: true
            QDText {
                Layout.fillWidth: true
                Layout.minimumWidth: 0
                text: qsTr("Device: %1").arg(browser.deviceName)
                textFormat: Text.PlainText
                elide: Text.ElideRight
            }
            QDText {
                type: QDText.Type.Caption
                text: browser.folderUpload || browser.folderDownload
                    ? qsTr("Drag selected items to the other pane. Folders are sent as ZIP archives.")
                    : qsTr("Drag selected items to the other pane.")
                color: Theme.textSecondary
            }
        }
        RowLayout {
            Layout.fillWidth: true
            Layout.fillHeight: true
            spacing: Theme.spacingLarge
            FilePane {
                id: localFiles
                remote: false
                Layout.fillWidth: true
                Layout.fillHeight: true
                Layout.preferredWidth: 1
            }
            FilePane {
                id: remoteFiles
                remote: true
                Layout.fillWidth: true
                Layout.fillHeight: true
                Layout.preferredWidth: 1
            }
        }
        QDText {
            Layout.fillWidth: true
            visible: browser.transferBusy || !!browser.submissionError ||
                (!!browser.connectionToken && !browser.canQueue && !browser.transferBusy)
            wrapMode: Text.WordWrap
            text: browser.submissionError || (browser.transferBusy
                ? qsTr("Folder navigation is paused while files are transferring.")
                : qsTr("Reconnect before starting another transfer."))
        }
        RowLayout {
            Layout.fillWidth: true
            QDButton {
                text: qsTr("Send to Remote (%1)").arg(localFiles.selection.length)
                enabled: !!browser.connectionToken && browser.canQueue && !browser.transferBusy && localFiles.ready && !!localFiles.selection.length
                    && remoteFiles.ready && remoteFiles.canReceive
                onClicked: browser.submit(true)
            }
            QDButton {
                text: qsTr("Send to This Computer (%1)").arg(remoteFiles.selection.length)
                enabled: !!browser.connectionToken && browser.canQueue && !browser.transferBusy && remoteFiles.ready && !!remoteFiles.selection.length
                    && localFiles.ready && localFiles.canReceive
                onClicked: browser.submit(false)
            }
            Item { Layout.fillWidth: true }
        }
        ListView {
            id: jobs
            Layout.fillWidth: true
            Layout.preferredHeight: Math.min(count, 3) * 65
            visible: count > 0
            model: browser.jobs
            clip: true
            ScrollBar.vertical: QDScrollBar {}
            delegate: ColumnLayout {
                id: jobRow
                required property var modelData
                readonly property string status: modelData.status || ""
                readonly property bool inProgress: status === "uploading" || status === "downloading"
                width: jobs.width - Theme.spacingMedium
                height: 65
                RowLayout {
                    Layout.fillWidth: true
                    QDText {
                        Layout.fillWidth: true
                        text: jobRow.modelData.filename
                        textFormat: Text.PlainText
                        elide: Text.ElideMiddle
                    }
                    QDText {
                        text: jobRow.status === "queued" ? qsTr("Queued")
                            : jobRow.status === "cancelling" ? qsTr("Cancelling")
                            : jobRow.status === "complete" ? qsTr("Complete")
                            : jobRow.status === "cancelled" ? qsTr("Cancelled")
                            : jobRow.status === "disconnected" ? qsTr("Disconnected")
                            : jobRow.status === "error" ? qsTr("Failed")
                            : jobRow.status === "uncertain" ? qsTr("Unconfirmed")
                            : jobRow.inProgress ? Math.round(jobRow.modelData.progress * 100) + "%" : ""
                    }
                    QDButton {
                        visible: !!browser.clientManager && (jobRow.inProgress || jobRow.status === "queued")
                        text: qsTr("Cancel")
                        buttonType: QDButton.Type.Secondary
                        onClicked: browser.clientManager.cancelFileTask(jobRow.modelData.taskId)
                    }
                }
                QDProgressBar {
                    visible: jobRow.inProgress
                    Layout.fillWidth: true
                    value: jobRow.modelData.progress
                }
                QDText {
                    visible: !!jobRow.modelData.errorMessage
                    Layout.fillWidth: true
                    text: jobRow.modelData.errorMessage || ""
                    textFormat: Text.PlainText
                    elide: Text.ElideRight
                }
            }
        }
    }
}
