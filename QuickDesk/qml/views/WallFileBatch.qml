// Copyright 2026 QuickDesk Authors
import QtQuick

QtObject {
    id: batch
    required property var clientManager
    property var rows: []
    property var ownsPreview: id => false
    property WallRoleGate roles: WallRoleGate {
        manager: batch.clientManager
        ownsPreview: batch.ownsPreview
        onDenied: batch.authorizationFailed()
    }
    signal authorizationFailed()
    function authorize(ids, action) {
        if (activeCount || roles.pending) return
        if (!roles.request(ids, "preview-file", function() {
            action()
            if (!batch.activeCount) roles.release()
        })) authorizationFailed()
    }
    onActiveCountChanged: if (!activeCount && !roles.pending) roles.release()
    property ListModel viewRows: ListModel {}

    onRowsChanged: {
        // Progress events update existing rows without resetting scroll/focus.
        while (viewRows.count > rows.length) viewRows.remove(viewRows.count - 1)
        rows.forEach(function(row, index) {
            if (index < viewRows.count) viewRows.set(index, row)
            else viewRows.append(row)
        })
    }
    readonly property int activeCount: rows.filter(function(row) {
        return !row.paused && ["queued", "uploading", "cancelling"].includes(row.status)
    }).length
    readonly property int pausedCount: rows.filter(function(row) { return row.paused }).length
    readonly property int completeCount: rows.filter(function(row) { return row.status === "complete" }).length

    property Connections taskUpdates: Connections {
        target: batch.clientManager
        function onFileTransferTasksChanged() { batch.refresh() }
    }

    function refresh() {
        if (!rows.length) return
        var tasks = new Map()
        for (var task of clientManager.fileTransferTasks || []) tasks.set(task.taskId, task)
        var changed = false
        var updated = rows.map(function(row) {
            var task = tasks.get(row.taskId)
            if (!task || (row.status === task.status && row.progress === task.progress
                    && row.error === task.errorMessage && row.paused === !!task.paused)) return row
            changed = true
            return Object.assign({}, row, {status: task.status, progress: task.progress, error: task.errorMessage,
                                          paused: !!task.paused})
        })
        if (changed) rows = updated
    }

    function canRetry(row) {
        // An ambiguous result is not a failure and must not trigger a duplicate.
        return ["error", "not-queued", "cancelled", "target-changed"].includes(row.status)
    }

    function dispatch(row, token) {
        var taskId = clientManager.startTrackedFileUpload(row.deviceId, row.url, token)
        return Object.assign({}, row, {taskId: taskId, progress: 0, error: "", paused: false,
                                      status: taskId ? "queued" : "not-queued"})
    }

    function start(targets, files, currentTargetFor) {
        if (activeCount || !targets.length || !files.length) return
        // Keep unresolved rows visible, but do not let a frozen queue block
        // a separately confirmed send to other, healthy sessions.
        var next = rows.filter(function(row) { return row.paused || row.status === "uncertain" })
        for (var target of targets) {
            for (var file of files) {
                var row = {deviceId: target.id, name: target.name, url: file.url, filename: file.name,
                           taskId: "", status: "target-changed", progress: 0, error: "", paused: false}
                if (currentTargetFor(target.id) === target.token)
                    row = dispatch(row, target.token)
                next.push(row)
            }
        }
        rows = next
        refresh()
    }

    function retryDevice(deviceId, token) {
        if (!token) return
        rows = rows.map(function(row) {
            return row.deviceId === deviceId && canRetry(row) ? dispatch(row, token) : row
        })
        refresh()
    }
}
