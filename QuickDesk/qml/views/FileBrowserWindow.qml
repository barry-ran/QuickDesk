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

    function submit(upload) {
        var source = upload ? localFiles : remoteFiles
        var destination = upload ? remoteFiles : localFiles
        if (!connectionToken || !canQueue || transferBusy || !source.selection.length
                || !source.ready || !destination.ready || !destination.canReceive) return
        submissionError = ""
        if (clientManager) {
            const result = Array.from(clientManager.startFileBrowserBatch(
                connectionToken, upload, source.selection.slice(), destination.directory) || [])
            if (!result.length) {
                submissionError = qsTr("Nothing was sent. Check the selected files and folder.")
                return
            }
            taskIds = result
        } else {
            batchRequested(connectionToken, upload, source.selection.slice(), destination.directory)
        }
        source.selection = []
    }

    // Clear selection and pending replies on close or connection generation change.
    onVisibleChanged: {
        if (visible && connectionToken) refreshBoth()
        else {
            awaitingInitialBrowse = false
            submissionError = ""
            localFiles.reset()
            remoteFiles.reset()
        }
    }
    onConnectionTokenChanged: {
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
            Layout.fillWidth: true
            Layout.fillHeight: true
            clip: true
            model: pane.filteredEntries
            ScrollBar.vertical: QDScrollBar {}
            delegate: RowLayout {
                id: row
                required property var modelData
                width: ListView.view.width - Theme.spacingMedium
                height: 40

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
            }
        }
    }

    ColumnLayout {
        anchors.fill: parent
        anchors.margins: Theme.spacingLarge
        spacing: Theme.spacingMedium

        QDText {
            Layout.fillWidth: true
            text: qsTr("Device: %1").arg(browser.deviceName)
            textFormat: Text.PlainText
            colorRole: QDText.ColorRole.Secondary
            elide: Text.ElideRight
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
