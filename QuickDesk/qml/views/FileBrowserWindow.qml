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
    title: qsTr("File Transfers")
    color: Theme.background

    // The controller owns authorization, filesystem handles and actual jobs.
    // The view never builds a remote path from displayed text.
    required property string connectionToken
    property string deviceName: ""
    property var jobs: []
    property int requestSequence: 0
    signal directoryRequested(string session, bool remote, int request, string directory)
    signal batchRequested(string session, bool upload, var files, string destination)

    function refreshBoth() {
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
        if (!connectionToken || !source.selection.length || !source.ready
                || !destination.ready || !destination.canReceive) return
        batchRequested(connectionToken, upload, source.selection.slice(), destination.directory)
        source.selection = []
    }

    // Clear selection and pending replies on close or connection generation change.
    onVisibleChanged: {
        if (visible && connectionToken) refreshBoth()
        else {
            localFiles.reset()
            remoteFiles.reset()
        }
    }
    onConnectionTokenChanged: {
        if (!localFiles || !remoteFiles) return
        localFiles.reset()
        remoteFiles.reset()
        if (visible && connectionToken) refreshBoth()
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
            if (!browser.connectionToken) return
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
                enabled: pane.ready && pane.canNavigateUp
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
        RowLayout {
            Layout.fillWidth: true
            QDButton {
                text: qsTr("Send to Remote (%1)").arg(localFiles.selection.length)
                enabled: !!browser.connectionToken && localFiles.ready && !!localFiles.selection.length
                    && remoteFiles.ready && remoteFiles.canReceive
                onClicked: browser.submit(true)
            }
            QDButton {
                text: qsTr("Send to This Computer (%1)").arg(remoteFiles.selection.length)
                enabled: !!browser.connectionToken && remoteFiles.ready && !!remoteFiles.selection.length
                    && localFiles.ready && localFiles.canReceive
                onClicked: browser.submit(false)
            }
            Item { Layout.fillWidth: true }
        }
        ListView {
            id: jobs
            Layout.fillWidth: true
            Layout.preferredHeight: Math.min(count, 3) * 44
            visible: count > 0
            model: browser.jobs
            clip: true
            ScrollBar.vertical: QDScrollBar {}
            delegate: ColumnLayout {
                required property var modelData
                width: jobs.width - Theme.spacingMedium
                height: 44
                QDText {
                    Layout.fillWidth: true
                    text: modelData.filename
                    textFormat: Text.PlainText
                    elide: Text.ElideMiddle
                }
                QDProgressBar {
                    Layout.fillWidth: true
                    value: modelData.progress
                }
            }
        }
    }
}
