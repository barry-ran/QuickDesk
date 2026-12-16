// Copyright 2026 QuickDesk Authors
#include "FileTransferQueue.h"

#include <QDir>
#include <QFileInfo>
#include <QTimer>
#include <QUuid>
#include <algorithm>

namespace quickdesk {

FileTransferQueue::FileTransferQueue(QObject* parent) : QObject(parent) {}

bool FileTransferQueue::terminal(const QString& status)
{
    return status == "complete" || status == "error" || status == "cancelled" ||
           status == "disconnected";
}

QString FileTransferQueue::wireKey(const QString& connectionId, const QString& direction,
                                   const QString& transferId)
{
    return connectionId + QChar(0) + direction + QChar(0) + transferId;
}

void FileTransferQueue::beginSession(const QString& connectionId, const QString& deviceId)
{
    // A disconnected generation cannot be resurrected by a delayed connected event.
    if (!connectionId.isEmpty() && !m_retiredConnections.contains(connectionId))
        m_sessions.insert(connectionId, deviceId);
}

void FileTransferQueue::endSession(const QString& connectionId)
{
    if (connectionId.isEmpty()) return;
    m_sessions.remove(connectionId);
    m_downloadRoots.remove(connectionId);
    m_retiredConnections.insert(connectionId);
    m_blockedUploads.remove(connectionId);
    m_blockedSelected.remove(connectionId);
    bool updated = false;
    for (auto& task : m_tasks) {
        if (task.connectionId == connectionId && !terminal(task.status)) {
            task.status = "disconnected";
            task.error = tr("Connection closed. This transfer was not confirmed complete.");
            updated = true;
        }
    }
    if (updated) {
        emit changed();
        scheduleDispatch();
    }
}

void FileTransferQueue::reconcileSession(const QString& connectionId, const QString& deviceId,
                                         bool connected, bool terminated)
{
    // An initial Connecting snapshot is not the end of a session. Once active,
    // leaving Connected invalidates that generation, even if native reconnects.
    if (terminated || (!connected && m_sessions.contains(connectionId)))
        endSession(connectionId);
    else if (connected)
        beginSession(connectionId, deviceId);
}

bool FileTransferQueue::sessionActive(const QString& connectionId) const
{
    return m_sessions.contains(connectionId);
}

bool FileTransferQueue::acceptsTrackedUploads(const QString& connectionId) const
{
    return sessionActive(connectionId) && !m_blockedUploads.contains(connectionId) &&
           std::none_of(m_tasks.cbegin(), m_tasks.cend(), [&](const Task& task) {
               return task.connectionId == connectionId && task.direction == "upload" && task.remoteEntry.isEmpty() &&
                      task.status == "uncertain";
           });
}

void FileTransferQueue::clearCompleted()
{
    // changed() is synchronous and can be emitted while a method holds a task
    // index/reference. Prune only after that stack unwinds. Keep wire-ID
    // tombstones so late native events cannot bind to the next pending upload.
    QTimer::singleShot(0, this, [this] {
        const auto oldSize = m_tasks.size();
        m_tasks.erase(std::remove_if(m_tasks.begin(), m_tasks.end(),
            [](const Task& task) { return terminal(task.status); }), m_tasks.end());
        if (oldSize != m_tasks.size()) emit changed();
    });
}

void FileTransferQueue::endAllSessions()
{
    const auto ids = m_sessions.keys();
    for (const auto& id : ids) endSession(id);
}

bool FileTransferQueue::enqueueUpload(const QString& connectionId, const QUrl& url, QString* taskId)
{
    if (taskId) taskId->clear();
    if (!m_sessions.contains(connectionId)) return false;
    const QString deviceId = m_sessions.value(connectionId);
    const QFileInfo file(url.toLocalFile());
    const bool folder = m_folderUpload && file.isDir() && !file.isRoot()
        && !file.isSymLink() && !file.isJunction();
    if (!url.isLocalFile() || !file.exists() || (!file.isFile() && !folder) || !file.isReadable()) {
        emit notice(deviceId, file.isDir()
            ? tr("Folders are not supported. Select individual files to upload.")
            : tr("Select an existing, readable local file."));
        return false;
    }
    // Canonical paths deduplicate repeated paste/drop while a task is pending.
    const QString path = file.canonicalFilePath();
    int pending = 0;
    for (const auto& task : m_tasks) {
        if (task.connectionId == connectionId && task.direction == "upload" &&
            task.remoteEntry.isEmpty() && !terminal(task.status)) {
            ++pending;
            if (task.path == path) {
                if (taskId) *taskId = task.id;
                return true;
            }
        }
    }
    if (pending >= 256) {
        emit notice(deviceId, tr("The upload queue is full. Wait for pending files to finish."));
        return false;
    }
    Task task;
    task.id = QUuid::createUuid().toString(QUuid::WithoutBraces);
    task.connectionId = connectionId;
    task.deviceId = deviceId;
    task.folder = folder;
    task.filename = file.fileName() + (folder ? QStringLiteral(".zip") : QString());
    task.path = path;
    task.direction = "upload";
    task.status = "queued";
    if (taskId) *taskId = task.id;
    m_tasks.append(task);
    emit changed();
    pump(connectionId);
    return true;
}

bool FileTransferQueue::hasSelectedWork(const QString& connectionId) const
{
    return std::any_of(m_tasks.cbegin(), m_tasks.cend(), [&](const Task& task) {
        return task.connectionId == connectionId && !task.remoteEntry.isEmpty() &&
               !terminal(task.status) && task.status != "uncertain";
    });
}

bool FileTransferQueue::canQueueSelectedBatch(const QString& connectionId) const
{
    return sessionActive(connectionId) && !hasSelectedWork(connectionId) &&
           !m_blockedSelected.contains(connectionId);
}

QStringList FileTransferQueue::enqueueSelectedBatch(const QString& connectionId, bool upload,
                                                     const QList<SelectedFile>& files,
                                                     const QString& saveDir)
{
    if (!canQueueSelectedBatch(connectionId) || files.isEmpty() || files.size() > 256)
        return {};
    if (!upload) {
        const QFileInfo folder(saveDir);
        if (!folder.isAbsolute() || !folder.isDir() || !folder.isWritable() ||
            folder.isSymLink() || folder.isJunction())
            return {};
    }

    QList<Task> batch;
    QStringList ids;
    for (const auto& file : files) {
        if (file.filename.isEmpty() || file.remoteEntry.isEmpty()) return {};
        Task task;
        if (upload) {
            const QFileInfo local(file.localFile);
            task.folder = m_folderUpload && local.isDir() && !local.isRoot();
            if (!local.isAbsolute() || (!local.isFile() && !task.folder) || !local.isReadable() ||
                local.isJunction() || local.isSymLink())
                return {};
            task.path = local.absoluteFilePath();
        } else {
            task.saveRoot = saveDir;
        }
        task.id = QUuid::createUuid().toString(QUuid::WithoutBraces);
        task.connectionId = connectionId;
        task.deviceId = m_sessions.value(connectionId);
        task.filename = file.filename + (task.folder ? QStringLiteral(".zip") : QString());
        task.remoteEntry = file.remoteEntry;
        task.direction = upload ? "upload" : "download";
        task.status = "queued";
        ids.append(task.id);
        batch.append(std::move(task));
    }
    m_tasks.append(batch);
    emit changed();
    pumpSelected(connectionId);
    return ids;
}

bool FileTransferQueue::hasDispatchSlot() const
{
    int active = 0;
    for (const auto& task : m_tasks) {
        if (task.status == "uploading" || task.status == "downloading" || task.status == "cancelling") {
            if (++active >= 3) return false;
        }
    }
    return true;
}

void FileTransferQueue::scheduleDispatch()
{
    if (m_dispatchPending) return;
    m_dispatchPending = true;
    QTimer::singleShot(0, this, [this] {
        m_dispatchPending = false;
        // Snapshot IDs before synchronous callbacks can cancel or disconnect.
        QStringList interactive, uploads;
        for (const auto& task : m_tasks) {
            if (task.status != "queued") continue;
            auto& queue = task.remoteEntry.isEmpty() ? uploads : interactive;
            if (!queue.contains(task.connectionId)) queue.append(task.connectionId);
        }
        for (const auto& id : interactive) {
            if (!hasDispatchSlot()) return;
            pumpSelected(id);
        }
        for (const auto& id : uploads) {
            if (!hasDispatchSlot()) return;
            pump(id);
        }
    });
}

void FileTransferQueue::pumpSelected(const QString& connectionId)
{
    if (!hasDispatchSlot()) return;
    if (!sessionActive(connectionId) || m_blockedSelected.contains(connectionId)) return;
    for (const auto& task : m_tasks)
        if (task.connectionId == connectionId && !task.remoteEntry.isEmpty() &&
            !terminal(task.status) && task.status != "queued")
            return;

    for (int i = 0; i < m_tasks.size(); ++i) {
        auto& task = m_tasks[i];
        if (task.connectionId != connectionId || task.remoteEntry.isEmpty() || task.status != "queued")
            continue;
        const bool upload = task.direction == "upload";
        const QFileInfo local(upload ? task.path : task.saveRoot);
        if (local.isSymLink() || local.isJunction() ||
            (upload ? !local.isReadable() || (task.folder ? (!m_folderUpload || !local.isDir() || local.isRoot())
                                                          : !local.isFile()) : !local.isDir() || !local.isWritable())) {
            finish(i, "error", tr("The selected local file or folder is no longer available."));
            return;
        }
        const QString id = task.id;
        const QString source = task.folder ? task.path + "/" : task.path;
        task.status = upload ? "uploading" : "downloading";
        const QJsonObject command{{"type", upload ? "startFileUpload" : "startFileDownload"},
                                  {"connectionId", connectionId}, {"jobId", id},
                                  {upload ? "filePath" : "saveDir", upload ? source : task.saveRoot},
                                  {upload ? "destinationId" : "sourceId", task.remoteEntry}};
        emit changed();
        emit commandRequested(command);
        QTimer::singleShot(15000, this, [this, id] { selectedStartTimedOut(id); });
        return;
    }
}

void FileTransferQueue::pauseSelected(const QString& connectionId)
{
    m_blockedSelected.insert(connectionId);
    for (auto& task : m_tasks) {
        if (task.connectionId == connectionId && !task.remoteEntry.isEmpty() && task.status == "queued") {
            task.status = "cancelled";
            task.error = tr("Not started because the previous transfer could not be confirmed.");
        }
    }
}

void FileTransferQueue::selectedStartTimedOut(const QString& taskId)
{
    const int i = taskIndex(taskId);
    if (i < 0) return;
    auto& task = m_tasks[i];
    if (task.remoteEntry.isEmpty() || !task.transferId.isEmpty() ||
        (task.status != "uploading" && task.status != "downloading" && task.status != "cancelling"))
        return;
    task.status = "uncertain";
    scheduleDispatch();
    task.error = tr("Transfer start was not confirmed. Reconnect before sending again.");
    pauseSelected(task.connectionId);
    emit changed();
}

void FileTransferQueue::handleSelectedStart(const QJsonObject& message)
{
    const auto job = message.value("jobId").toString();
    const auto conn = message.value("connectionId").toString();
    const auto id = message.value("transferId").toString();
    const int i = taskIndex(job);
    if (i < 0 || !message.value("upload").isBool()) return;
    auto& task = m_tasks[i];
    const bool upload = message.value("upload").toBool();
    if (task.connectionId != conn || task.remoteEntry.isEmpty() ||
        (task.direction == "upload") != upload || !task.transferId.isEmpty())
        return;
    if (task.status == "uncertain") {
        if (!id.isEmpty()) {
            // A late start result cannot revive expired work. Prevent late
            // receipts from being mistaken for a legacy operation.
            const QString key = wireKey(conn, task.direction, id);
            if (m_retiredTransfers.contains(key)) return;
            m_retiredTransfers.insert(key);
            emit commandRequested({{"type", upload ? "cancelFileUpload" : "cancelFileDownload"},
                                   {"connectionId", conn}, {"transferId", id}});
        }
        return;
    }
    if (task.status != "uploading" && task.status != "downloading" && task.status != "cancelling")
        return;
    if (id.isEmpty()) {
        const bool cancelled = task.cancelRequested;
        finish(i, cancelled ? "cancelled" : "error",
               cancelled ? QString() : tr("The selected file transfer could not start."));
        return;
    }
    if (m_retiredTransfers.contains(wireKey(conn, task.direction, id))) return;
    for (const auto& other : m_tasks)
        if (other.connectionId == conn && other.direction == task.direction && other.transferId == id)
            return;
    task.transferId = id;
    emit changed();
    if (m_tasks[i].cancelRequested) sendCancel(i);
}

void FileTransferQueue::registerDownload(const QString& connectionId, const QString& saveDir)
{
    if (m_sessions.contains(connectionId))
        m_downloadRoots.insert(connectionId, QDir(saveDir).absolutePath());
}

int FileTransferQueue::taskIndex(const QString& taskId) const
{
    for (int i = 0; i < m_tasks.size(); ++i)
        if (m_tasks[i].id == taskId) return i;
    return -1;
}

void FileTransferQueue::pump(const QString& connectionId)
{
    if (!hasDispatchSlot()) return;
    if (!m_sessions.contains(connectionId) || m_blockedUploads.contains(connectionId)) return;
    for (const auto& task : m_tasks)
        if (task.connectionId == connectionId && task.direction == "upload" &&
            task.remoteEntry.isEmpty() && task.status != "queued" && !terminal(task.status)) return;
    for (int i = 0; i < m_tasks.size(); ++i) {
        if (m_tasks[i].connectionId != connectionId || m_tasks[i].status != "queued" ||
            !m_tasks[i].remoteEntry.isEmpty() || m_tasks[i].direction != "upload")
            continue;
        const QFileInfo file(m_tasks[i].path);
        const bool folder = m_tasks[i].folder;
        if (!file.exists() || !file.isReadable() || file.isSymLink() || file.isJunction()
            || (folder ? !m_folderUpload || !file.isDir() || file.isRoot() : !file.isFile())) {
            m_tasks[i].status = "error";
            m_tasks[i].error = tr("The local file is no longer available.");
            emit changed();
            continue;
        }
        m_tasks[i].status = "uploading";
        const QJsonObject command{{"type", "startFileUpload"},
                                  {"connectionId", connectionId},
                                  {"filePath", folder ? m_tasks[i].path + "/" : m_tasks[i].path}};
        emit changed();
        emit commandRequested(command);
        return;
    }
}

void FileTransferQueue::cancel(const QString& taskId)
{
    const int index = taskIndex(taskId);
    if (index < 0 || terminal(m_tasks[index].status) ||
        m_tasks[index].status == "cancelling" || m_tasks[index].status == "uncertain") return;
    if (m_tasks[index].status == "queued") {
        finish(index, "cancelled", m_tasks[index].remoteEntry.isEmpty()
            ? tr("Cancelled before upload started.") : QString());
        return;
    }
    m_tasks[index].cancelRequested = true;
    m_tasks[index].status = "cancelling";
    m_tasks[index].error = tr("Cancellation requested. Waiting for the remote transfer result.");
    emit changed();
    sendCancel(index);
    QTimer::singleShot(15000, this, [this, taskId] { cancellationTimedOut(taskId); });
}

void FileTransferQueue::cancelPausedUpload(const QString& taskId)
{
    const int index = taskIndex(taskId);
    if (index < 0) return;
    const auto& task = m_tasks[index];
    if (task.direction != "upload" || task.status != "queued" || !task.remoteEntry.isEmpty()
            || !sessionActive(task.connectionId) || acceptsTrackedUploads(task.connectionId)) return;
    finish(index, "cancelled", tr("Cancelled before upload started."));
}

void FileTransferQueue::sendCancel(int index)
{
    if (m_tasks[index].transferId.isEmpty() || m_tasks[index].cancelSent) return;
    m_tasks[index].cancelSent = true;
    emit commandRequested(QJsonObject{
        {"type", m_tasks[index].direction == "upload" ? "cancelFileUpload" : "cancelFileDownload"},
        {"connectionId", m_tasks[index].connectionId}, {"transferId", m_tasks[index].transferId}});
}

void FileTransferQueue::cancellationTimedOut(const QString& taskId)
{
    const int index = taskIndex(taskId);
    if (index < 0 || m_tasks[index].status != "cancelling") return;
    m_tasks[index].status = "uncertain";
    scheduleDispatch();
    m_tasks[index].error = tr("Cancellation was not confirmed. Reconnect to reset this session's "
                             "queue; the remote file may be incomplete.");
    if (!m_tasks[index].remoteEntry.isEmpty())
        pauseSelected(m_tasks[index].connectionId);
    emit changed();
}

void FileTransferQueue::finish(int index, const QString& status, const QString& error)
{
    if (terminal(m_tasks[index].status)) return;
    const QString connectionId = m_tasks[index].connectionId;
    if (!m_tasks[index].transferId.isEmpty())
        m_retiredTransfers.insert(wireKey(connectionId, m_tasks[index].direction,
                                         m_tasks[index].transferId));
    m_tasks[index].status = status;
    m_tasks[index].error = error;
    if (status == "complete") m_tasks[index].progress = 1;
    emit changed();
    // Defer dispatch until the current native message has unwound.
    scheduleDispatch();
}

void FileTransferQueue::handleMessage(const QJsonObject& message)
{
    const QString connectionId = message.value("connectionId").toString();
    if (!m_sessions.contains(connectionId)) return;
    const QString type = message.value("type").toString();
    if (type == "selectedFileStartResult") {
        handleSelectedStart(message);
        return;
    }
    const bool download = type.startsWith("fileDownload");
    if (type != "fileDownloadStarted" && type != "fileDownloadProgress" &&
        type != "fileDownloadComplete" && type != "fileDownloadError" &&
        type != "fileTransferProgress" && type != "fileTransferComplete" &&
        type != "fileTransferError") return;
    const QString direction = download ? "download" : "upload";
    const QString transferId = message.value("transferId").toString();
    const QString filename = message.value("filename").toString();
    if (!transferId.isEmpty() &&
        m_retiredTransfers.contains(wireKey(connectionId, direction, transferId))) return;

    if (!download && transferId.isEmpty()) {
        if (type.endsWith("Error") || type.endsWith("Complete")) {
            // Without an ID, even a terminal-looking message cannot prove
            // which dispatch finished. Preserve the slot instead of guessing.
            for (auto& task : m_tasks) {
                if (task.connectionId == connectionId && task.direction == "upload" &&
                    task.remoteEntry.isEmpty() && task.status != "queued" && !terminal(task.status)) {
                    task.status = "uncertain";
                    task.error = tr("A transfer result arrived without an identifier. "
                                    "Reconnect to reset this session's queue.");
                    m_blockedUploads.insert(connectionId);
                    scheduleDispatch();
                    emit changed();
                    return;
                }
            }
        }
        return;
    }

    int index = -1;
    for (int i = 0; i < m_tasks.size(); ++i) {
        const auto& task = m_tasks[i];
        if (task.connectionId == connectionId && task.direction == direction &&
            !terminal(task.status) && task.status != "queued" &&
            !transferId.isEmpty() && task.transferId == transferId) {
            index = i;
            break;
        }
    }
    if (download && type == "fileDownloadStarted" && index < 0) {
        if (transferId.isEmpty() || !m_downloadRoots.contains(connectionId)) return;
        Task task;
        task.id = QUuid::createUuid().toString(QUuid::WithoutBraces);
        task.connectionId = connectionId;
        task.deviceId = m_sessions.value(connectionId);
        task.transferId = transferId;
        task.filename = filename;
        task.direction = direction;
        task.status = "downloading";
        task.saveRoot = m_downloadRoots.value(connectionId);
        m_tasks.append(task);
        emit changed();
        return;
    }
    if (!download && index < 0) {
        // The sole dispatched upload may acquire its native ID from its first
        // progress OR terminal event (zero-byte/failed-open files need no progress).
        for (int i = 0; i < m_tasks.size(); ++i) {
            const auto& task = m_tasks[i];
            if (task.connectionId != connectionId || task.direction != "upload" ||
                !task.remoteEntry.isEmpty() || terminal(task.status) ||
                task.status == "queued" || !task.transferId.isEmpty())
                continue;
            if (!filename.isEmpty() && filename != task.filename) return;
            index = i;
            break;
        }
    }
    if (index < 0) {
        if (download && type == "fileDownloadError" && m_downloadRoots.contains(connectionId))
            emit notice(m_sessions.value(connectionId),
                        tr("Download could not start: %1").arg(message.value("errorMessage").toString()));
        return;
    }
    if (!transferId.isEmpty()) m_tasks[index].transferId = transferId;
    const bool cancelling = m_tasks[index].cancelRequested;
    if (type.endsWith("Complete")) {
        if (download) m_tasks[index].savePath = message.value("savePath").toString();
        // A completion that wins the cancellation race is still a completion.
        finish(index, "complete", cancelling ? tr("Completed before cancellation took effect.") : QString());
    } else if (type.endsWith("Error")) {
        QString error = message.value("errorMessage").toString();
        if (error.isEmpty()) error = tr("File transfer failed.");
        if (cancelling)
            error = tr("Transfer ended after a cancellation request: %1").arg(error);
        finish(index, "error", error);
    } else if (type.endsWith("Progress")) {
        const double total = message.value("totalBytes").toDouble();
        const double bytes = message.value(download ? "bytesReceived" : "bytesSent").toDouble();
        m_tasks[index].progress = total > 0 ? std::clamp(bytes / total, 0.0, 1.0) : 0;
        emit changed();
        if (cancelling) sendCancel(index);
    }
}

QVariantList FileTransferQueue::tasks() const
{
    QVariantList result;
    auto paused = m_blockedUploads;
    for (const auto& task : m_tasks) {
        if (task.direction == "upload" && task.remoteEntry.isEmpty() &&
            task.status == "uncertain") paused.insert(task.connectionId);
    }
    for (const auto& task : m_tasks) {
        result.append(QVariantMap{{"taskId", task.id}, {"transferId", task.transferId},
            {"deviceId", task.deviceId}, {"filename", task.filename}, {"direction", task.direction},
            {"progress", task.progress}, {"status", task.status}, {"errorMessage", task.error},
            {"savePath", task.savePath}, {"selected", !task.remoteEntry.isEmpty()},
            {"paused", task.direction == "upload" && task.remoteEntry.isEmpty()
                && task.status == "queued" && paused.contains(task.connectionId)}});
    }
    return result;
}

QString FileTransferQueue::completedDownloadPath(const QString& taskId) const
{
    const int index = taskIndex(taskId);
    if (index < 0) return {};
    const auto& task = m_tasks[index];
    if (task.direction != "download" || task.status != "complete") return {};
    const QFileInfo file(task.savePath);
    if (!file.exists() || !file.isFile() || !file.isReadable()) return {};
    const QString root = QFileInfo(task.saveRoot).canonicalFilePath();
    const QString path = file.canonicalFilePath();
    if (root.isEmpty() || path.isEmpty()) return {};
    const QString relative = QDir(root).relativeFilePath(path);
    if (relative == ".." || relative.startsWith("../") || QDir::isAbsolutePath(relative)) return {};
    return path;
}

} // namespace quickdesk
