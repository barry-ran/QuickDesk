// Copyright 2026 QuickDesk Authors
#include "FileTransferQueue.h"
#include "ClipboardFiles.h"
#include <QFile>
#include <QDir>
#include <QSignalSpy>
#include <QTemporaryDir>
#include <QtTest>

using namespace quickdesk;

class FileTransferTest : public QObject {
    Q_OBJECT
    QTemporaryDir dir;

    QString file(const QString& name, qint64 size = 1) {
        const QString path = dir.filePath(name);
        QDir().mkpath(QFileInfo(path).absolutePath());
        QFile f(path);
        if (!f.open(QIODevice::WriteOnly) || !f.resize(size)) return {};
        return path;
    }
    QVariantMap row(const FileTransferQueue& q, int i) { return q.tasks().at(i).toMap(); }
    QString id(const FileTransferQueue& q, int i) { return row(q, i).value("taskId").toString(); }
    QString status(const FileTransferQueue& q, int i) { return row(q, i).value("status").toString(); }
    QJsonObject event(const QString& type, const QString& conn, const QString& transfer,
                      const QString& filename = QString()) {
        return {{"type", type}, {"connectionId", conn}, {"transferId", transfer},
                {"filename", filename}, {"bytesSent", 5}, {"totalBytes", 10},
                {"errorMessage", "test error"}};
    }

private slots:
    void globalCapacityAndInteractiveDispatch() {
        FileTransferQueue q;
        QSignalSpy commands(&q, &FileTransferQueue::commandRequested);
        const auto source = file("shared.txt");
        for (const auto& id : {"a", "b", "c", "d", "browser"}) q.beginSession(id, id);
        for (const auto& id : {"a", "b", "c", "d"})
            QVERIFY(q.enqueueUpload(id, QUrl::fromLocalFile(source)));
        QCOMPARE(commands.count(), 3);
        QCOMPARE(status(q, 3), QString("queued"));
        QVERIFY(!q.enqueueSelectedBatch("browser", true, {{"shared.txt", source, "dest"}}, {}).isEmpty());
        q.endSession("b");
        QTRY_COMPARE(commands.count(), 4);
        QCOMPARE(commands.last().at(0).toJsonObject().value("connectionId").toString(), QString("browser"));
        q.handleMessage(event("fileTransferComplete", "a", "sent", "shared.txt"));
        QTRY_COMPARE(commands.count(), 5);
        QCOMPARE(commands.last().at(0).toJsonObject().value("connectionId").toString(), QString("d"));
    }

    void folderUploadRequiresHelperAndUsesIsolatedZipNames() {
        FileTransferQueue q;
        QSignalSpy commands(&q, &FileTransferQueue::commandRequested);
        q.beginSession("wall", "A");
        const QString folder = dir.filePath("folder source");
        QVERIFY(QDir().mkpath(folder + "/empty"));
        const auto url = QUrl::fromLocalFile(folder);
        QVERIFY(!q.enqueueUpload("wall", url));
        q.setFolderUploadAvailable(true);
        QString task;
        QVERIFY(q.enqueueUpload("wall", url, &task));
        QCOMPARE(row(q, 0).value("filename").toString(), QString("folder source.zip"));
        QCOMPARE(commands.first().at(0).toJsonObject().value("filePath").toString(),
                 QFileInfo(folder).canonicalFilePath() + "/");
        QVERIFY(!q.enqueueUpload("wall", QUrl::fromLocalFile(QDir::rootPath())));
        q.handleMessage(event("fileTransferComplete", "wall", "zip1", "folder source.zip"));
        QCOMPARE(status(q, 0), QString("complete"));
        const auto selected = q.enqueueSelectedBatch("wall", true,
            {{"folder source", folder, "authorized-directory"}}, {});
        QCOMPARE(selected.size(), 1);
        QCOMPARE(commands.last().at(0).toJsonObject().value("filePath").toString(),
                 QFileInfo(folder).absoluteFilePath() + "/");
        QCOMPARE(commands.last().at(0).toJsonObject().value("destinationId").toString(),
                 QString("authorized-directory"));
    }

    void selectedBatchCapturesTargetsAndCorrelatesExactReceipts() {
        FileTransferQueue q;
        QSignalSpy commands(&q, &FileTransferQueue::commandRequested);
        q.beginSession("conn", "device");
        const QString saveDir = QFileInfo(file("downloads/marker")).absolutePath();
        const auto ids = q.enqueueSelectedBatch("conn", false,
                                              {{"first", {}, "f1"}, {"second", {}, "f2"}}, saveDir);
        QCOMPARE(ids.size(), 2);
        QCOMPARE(commands.count(), 1);
        QCOMPARE(commands.at(0).at(0).toJsonObject().value("sourceId").toString(), "f1");
        QCOMPARE(commands.at(0).at(0).toJsonObject().value("saveDir").toString(), saveDir);
        QVERIFY(q.hasSelectedWork("conn"));
        QVERIFY(!q.canQueueSelectedBatch("conn"));
        const auto ack = [&](const QString& conn, const QString& job, const QString& id, bool upload) {
            return QJsonObject{{"type", "selectedFileStartResult"}, {"connectionId", conn},
                {"jobId", job}, {"transferId", id}, {"upload", upload}};
        };
        q.beginSession("other", "different");
        q.handleMessage(ack("other", ids[0], "42", false));
        q.handleMessage(ack("conn", ids[0], "42", true));
        q.handleMessage(event("fileDownloadComplete", "conn", "42"));
        QCOMPARE(status(q, 0), "downloading");
        q.handleMessage(ack("conn", ids[0], "42", false));
        q.handleMessage(event("fileDownloadStarted", "conn", "42", "first"));
        QCOMPARE(q.tasks().size(), 2);
        q.handleMessage(event("fileDownloadComplete", "conn", "42"));
        QCOMPARE(status(q, 0), "complete");
        QTRY_COMPARE(commands.count(), 2);
        QCOMPARE(commands.at(1).at(0).toJsonObject().value("sourceId").toString(), "f2");
        q.handleMessage(ack("conn", ids[1], "", false));
        QCOMPARE(status(q, 1), "error");
        QVERIFY(!q.hasSelectedWork("conn"));
        QVERIFY(q.canQueueSelectedBatch("conn"));
    }

    void selectedTimeoutDoesNotRetryOrConsumeLegacyReceipt() {
        FileTransferQueue q;
        QSignalSpy commands(&q, &FileTransferQueue::commandRequested);
        q.beginSession("conn", "device");
        const QString one = file("a/one");
        const QString two = file("a/two");
        const auto ids = q.enqueueSelectedBatch("conn", true,
                                               {{"one", one, "dir"}, {"two", two, "dir"}}, {});
        QCOMPARE(ids.size(), 2);
        QCOMPARE(commands.count(), 1);
        QCOMPARE(commands.at(0).at(0).toJsonObject().value("destinationId").toString(), "dir");
        q.selectedStartTimedOut(ids[0]);
        QCOMPARE(status(q, 0), "uncertain");
        QCOMPARE(status(q, 1), "cancelled");
        QVERIFY(!q.hasSelectedWork("conn"));
        QVERIFY(!q.canQueueSelectedBatch("conn"));
        QVERIFY(q.enqueueUpload("conn", QUrl::fromLocalFile(one))); // legacy remains available
        QCOMPARE(commands.count(), 2);
        const QJsonObject late{{"type", "selectedFileStartResult"}, {"connectionId", "conn"},
            {"jobId", ids[0]}, {"transferId", "late"}, {"upload", true}};
        q.handleMessage(late);
        q.handleMessage(late);
        QCOMPARE(commands.count(), 3);
        QCOMPARE(commands.at(2).at(0).toJsonObject().value("type").toString(), "cancelFileUpload");
        q.handleMessage(event("fileTransferComplete", "conn", "late", "one"));
        QCOMPARE(status(q, 2), "uploading");
        q.handleMessage(event("fileTransferComplete", "conn", "legacy", "one"));
        QCOMPARE(status(q, 2), "complete");
    }

    void initialConnectingSnapshotDoesNotRetireGeneration() {
        FileTransferQueue q;
        QSignalSpy commands(&q, &FileTransferQueue::commandRequested);
        q.reconcileSession("first", "device", false, false); // initial Connecting
        QVERIFY(!q.sessionActive("first"));
        q.reconcileSession("first", "device", true, false);
        QVERIFY(q.sessionActive("first"));
        QVERIFY(q.enqueueUpload("first", QUrl::fromLocalFile(file("initial-connect"))));
        QCOMPARE(commands.count(), 1);
        q.reconcileSession("first", "device", false, false); // active transport lost
        QVERIFY(!q.sessionActive("first"));
        q.reconcileSession("first", "device", true, false); // stale/native reconnect
        QVERIFY(!q.sessionActive("first"));
        QVERIFY(!q.enqueueUpload("first", QUrl::fromLocalFile(file("retired"))));
        q.reconcileSession("second", "device", true, false);
        QVERIFY(q.sessionActive("second"));
    }

    void clearHistoryDefersAndKeepsWireTombstones() {
        FileTransferQueue q;
        QSignalSpy commands(&q, &FileTransferQueue::commandRequested);
        q.beginSession("a", "A");
        q.enqueueUpload("a", QUrl::fromLocalFile(file("clear/one")));
        q.enqueueUpload("a", QUrl::fromLocalFile(file("clear/two")));
        bool requested = false;
        connect(&q, &FileTransferQueue::changed, &q, [&] {
            if (!requested && q.tasks().size() == 2 && status(q, 0) == "complete") {
                requested = true;
                q.clearCompleted();
                QCOMPARE(q.tasks().size(), 2); // no synchronous index invalidation
            }
        });
        q.handleMessage(event("fileTransferComplete", "a", "retired", "one"));
        QVERIFY(requested);
        QTRY_COMPARE(q.tasks().size(), 1);
        QTRY_COMPARE(commands.count(), 2);
        QCOMPARE(status(q, 0), QString("uploading"));
        q.handleMessage(event("fileTransferProgress", "a", "retired", "one"));
        q.handleMessage(event("fileTransferError", "a", "retired"));
        QCOMPARE(status(q, 0), QString("uploading"));
        QCOMPARE(row(q, 0).value("transferId").toString(), QString());
        q.handleMessage(event("fileTransferError", "a", ""));
        q.clearCompleted();
        QCoreApplication::processEvents();
        QCOMPARE(q.tasks().size(), 1); // uncertain work cannot be cleared
        QCOMPARE(status(q, 0), QString("uncertain"));
    }

    void sameNameAcrossSessionsAndPaths() {
        FileTransferQueue q;
        QSignalSpy commands(&q, &FileTransferQueue::commandRequested);
        q.beginSession("a1", "a");
        q.beginSession("b1", "b");
        QVERIFY(q.enqueueUpload("a1", QUrl::fromLocalFile(file("left/same.txt"))));
        QVERIFY(q.enqueueUpload("a1", QUrl::fromLocalFile(file("right/same.txt"))));
        QVERIFY(q.enqueueUpload("b1", QUrl::fromLocalFile(file("other/same.txt"))));
        QCOMPARE(commands.count(), 2);
        QCOMPARE(status(q, 1), QString("queued"));
        q.handleMessage(event("fileTransferProgress", "b1", "1", "same.txt"));
        QCOMPARE(row(q, 0).value("transferId").toString(), QString());
        QCOMPARE(row(q, 2).value("transferId").toString(), QString("1"));
        q.handleMessage(event("fileTransferComplete", "a1", "1", "same.txt"));
        QTRY_COMPARE(commands.count(), 3);
        QCOMPARE(status(q, 0), QString("complete"));
        QCOMPARE(status(q, 1), QString("uploading"));
        q.handleMessage(event("fileTransferError", "a1", "1"));
        q.handleMessage(event("fileTransferProgress", "a1", "1", "same.txt"));
        QCOMPARE(row(q, 1).value("transferId").toString(), QString());
        QCOMPARE(status(q, 0), QString("complete"));
        QCOMPARE(status(q, 2), QString("uploading"));
    }

    void pausedQueueDoesNotBlockAnotherSession() {
        FileTransferQueue q;
        QSignalSpy sends(&q, &FileTransferQueue::commandRequested);
        q.beginSession("a", "A");
        q.beginSession("b", "B");
        const QUrl first = QUrl::fromLocalFile(file("pause-first.txt"));
        const QUrl second = QUrl::fromLocalFile(file("pause-second.txt"));
        QVERIFY(q.enqueueUpload("a", first));
        QVERIFY(q.enqueueUpload("a", second));
        QVERIFY(q.enqueueUpload("b", first));
        QVERIFY(q.enqueueUpload("b", second));
        QCOMPARE(sends.count(), 2);
        q.handleMessage(event("fileTransferComplete", "a", ""));
        QCOMPARE(status(q, 0), QString("uncertain"));
        QVERIFY(row(q, 1).value("paused").toBool());
        QVERIFY(!row(q, 3).value("paused").toBool());
        q.cancelPausedUpload(id(q, 0));
        q.cancelPausedUpload(id(q, 2));
        q.cancelPausedUpload(id(q, 3));
        QCOMPARE(status(q, 0), QString("uncertain"));
        QCOMPARE(status(q, 2), QString("uploading"));
        QCOMPARE(status(q, 3), QString("queued"));
        q.cancelPausedUpload(id(q, 1));
        QCOMPARE(status(q, 1), QString("cancelled"));
        QVERIFY(!q.acceptsTrackedUploads("a"));
        q.handleMessage(event("fileTransferComplete", "b", "b1", "pause-first.txt"));
        QTRY_COMPARE(sends.count(), 3);
        QCOMPARE(status(q, 3), QString("uploading"));
        QVERIFY(!row(q, 1).value("paused").toBool());
    }

    void pendingCancelBindsThenWaitsForTerminal() {
        FileTransferQueue q;
        QSignalSpy commands(&q, &FileTransferQueue::commandRequested);
        q.beginSession("a", "device");
        q.enqueueUpload("a", QUrl::fromLocalFile(file("first")));
        q.enqueueUpload("a", QUrl::fromLocalFile(file("second")));
        q.cancel(id(q, 0));
        QCOMPARE(commands.count(), 1);
        QCOMPARE(status(q, 0), QString("cancelling"));
        q.handleMessage(event("fileTransferProgress", "a", "t", "first"));
        QCOMPARE(commands.count(), 2);
        QCOMPARE(commands.at(1).at(0).toJsonObject().value("type").toString(), QString("cancelFileUpload"));
        QCOMPARE(commands.at(1).at(0).toJsonObject().value("transferId").toString(), QString("t"));
        q.handleMessage(event("fileTransferProgress", "a", "t", "first"));
        QCOMPARE(commands.count(), 2); // cancellation is idempotent
        q.cancellationTimedOut(id(q, 0));
        QCOMPARE(status(q, 0), QString("uncertain"));
        QVERIFY(!q.acceptsTrackedUploads("a"));
        QCOMPARE(status(q, 1), QString("queued"));
        q.handleMessage(event("fileTransferError", "a", "t"));
        QTRY_COMPARE(commands.count(), 3);
        QCOMPARE(status(q, 0), QString("error"));
        QVERIFY(q.acceptsTrackedUploads("a"));
        q.handleMessage(event("fileTransferComplete", "a", "t", "first"));
        QCOMPARE(status(q, 0), QString("error"));
    }

    void queuedCancelNeverDispatchesAndCompletionCanWin() {
        FileTransferQueue q;
        QSignalSpy commands(&q, &FileTransferQueue::commandRequested);
        q.beginSession("a", "device");
        q.enqueueUpload("a", QUrl::fromLocalFile(file("race")));
        q.enqueueUpload("a", QUrl::fromLocalFile(file("queued")));
        q.cancel(id(q, 1));
        q.cancel(id(q, 0));
        q.handleMessage(event("fileTransferComplete", "a", "t", "race"));
        QCoreApplication::processEvents();
        QCOMPARE(commands.count(), 1);
        QCOMPARE(status(q, 0), QString("complete"));
        QCOMPARE(status(q, 1), QString("cancelled"));
    }

    void errorRoutingAndUnknownIdentifierPause() {
        FileTransferQueue q;
        QSignalSpy commands(&q, &FileTransferQueue::commandRequested);
        q.beginSession("a", "A"); q.beginSession("b", "B");
        q.enqueueUpload("a", QUrl::fromLocalFile(file("error-a")));
        q.enqueueUpload("a", QUrl::fromLocalFile(file("after-error")));
        q.enqueueUpload("b", QUrl::fromLocalFile(file("error-b")));
        q.handleMessage(event("fileTransferError", "b", "tb"));
        QCOMPARE(status(q, 0), QString("uploading"));
        QCOMPARE(status(q, 2), QString("error"));
        q.handleMessage(event("fileTransferError", "a", ""));
        QCoreApplication::processEvents();
        QCOMPARE(status(q, 0), QString("uncertain"));
        QCOMPARE(status(q, 1), QString("queued"));
        QCOMPARE(commands.count(), 2); // no unsafe reuse of an unidentified slot
    }

    void disconnectReconnectRejectsOldGeneration() {
        FileTransferQueue q;
        QSignalSpy commands(&q, &FileTransferQueue::commandRequested);
        const auto url = QUrl::fromLocalFile(file("reconnect"));
        q.beginSession("old", "device");
        q.enqueueUpload("old", url);
        q.endSession("old");
        q.beginSession("new", "device");
        q.enqueueUpload("new", url);
        q.beginSession("old", "device"); // delayed connected notification
        QVERIFY(!q.enqueueUpload("old", url));
        q.handleMessage(event("fileTransferComplete", "old", "t", "reconnect"));
        QCOMPARE(status(q, 0), QString("disconnected"));
        QCOMPARE(status(q, 1), QString("uploading"));
        q.handleMessage(event("fileTransferComplete", "new", "t", "reconnect"));
        QCOMPARE(status(q, 1), QString("complete"));
        QCOMPARE(commands.count(), 2);
    }

    void duplicatePasteAndInvalidFiles() {
        FileTransferQueue q;
        QSignalSpy commands(&q, &FileTransferQueue::commandRequested);
        QSignalSpy notices(&q, &FileTransferQueue::notice);
        const auto url = QUrl::fromLocalFile(file("dedup"));
        QVERIFY(!q.enqueueUpload("missing", url));
        q.beginSession("a", "A");
        QVERIFY(q.enqueueUpload("a", url));
        QVERIFY(q.enqueueUpload("a", url));
        QCOMPARE(q.tasks().size(), 1);
        QCOMPARE(commands.count(), 1);
        QVERIFY(!q.enqueueUpload("a", QUrl::fromLocalFile(dir.path())));
        QVERIFY(!q.enqueueUpload("a", QUrl("https://example.com/file")));
        QVERIFY(!q.enqueueUpload("a", QUrl::fromLocalFile(dir.filePath("does-not-exist"))));
        QCOMPARE(notices.count(), 3);
    }

    void trackedUploadReturnsStableQueueId() {
        FileTransferQueue q;
        QSignalSpy commands(&q, &FileTransferQueue::commandRequested);
        const auto url = QUrl::fromLocalFile(file("tracked.pdf"));
        q.beginSession("a", "A");
        q.beginSession("b", "B");
        QString a, duplicate, b, rejected = "stale";
        QVERIFY(q.enqueueUpload("a", url, &a));
        QVERIFY(q.enqueueUpload("a", url, &duplicate));
        QVERIFY(q.enqueueUpload("b", url, &b));
        QCOMPARE(a, id(q, 0));
        QCOMPARE(a, duplicate);
        QCOMPARE(b, id(q, 1));
        QVERIFY(a != b);
        QCOMPARE(commands.count(), 2);
        QVERIFY(!q.enqueueUpload("missing", url, &rejected));
        QVERIFY(rejected.isEmpty());
        q.handleMessage(event("fileTransferComplete", "a", "wire-a", "tracked.pdf"));
        QCOMPARE(status(q, 0), QString("complete"));
        QCOMPARE(status(q, 1), QString("uploading"));
    }

    void emptyAndLargeFilesAreOnlyPaths() {
        FileTransferQueue q;
        QSignalSpy commands(&q, &FileTransferQueue::commandRequested);
        q.beginSession("a", "A");
        const QString empty = file("empty", 0);
        q.enqueueUpload("a", QUrl::fromLocalFile(empty));
        q.handleMessage(event("fileTransferComplete", "a", "empty-id", "empty"));
        QCOMPARE(status(q, 0), QString("complete"));
        const QString large = file("large");
        q.enqueueUpload("a", QUrl::fromLocalFile(large));
        QTRY_COMPARE(commands.count(), 2);
        auto progress = event("fileTransferProgress", "a", "large-id", "large");
        progress.insert("bytesSent", double(qint64(1) << 32));
        progress.insert("totalBytes", double(qint64(1) << 33));
        q.handleMessage(progress);
        QCOMPARE(row(q, 1).value("progress").toDouble(), 0.5);
        const auto command = commands.last().at(0).toJsonObject();
        QCOMPARE(command.size(), 3); // command carries only a path, never contents
        QCOMPARE(command.value("filePath").toString(), QFileInfo(large).canonicalFilePath());
    }

    void clipboardOnlyAfterExplicitActionAndConfirmedDownload() {
        FileTransferQueue q;
        q.beginSession("a", "A");
        q.registerDownload("a", dir.path());
        const QString path = file("downloaded");
        QGuiApplication::clipboard()->setText("keep this");
        q.handleMessage(event("fileDownloadStarted", "a", "d", "downloaded"));
        QVERIFY(q.completedDownloadPath(id(q, 0)).isEmpty());
        auto done = event("fileDownloadComplete", "a", "d", "downloaded");
        done.insert("savePath", path);
        q.handleMessage(done);
        QCOMPARE(QGuiApplication::clipboard()->text(), QString("keep this"));
        q.endSession("a");
        const QString canonical = QFileInfo(path).canonicalFilePath();
        QCOMPARE(q.completedDownloadPath(id(q, 0)), canonical);
        QVERIFY(copyLocalFileToClipboard(q.completedDownloadPath(id(q, 0))));
        QCOMPARE(QGuiApplication::clipboard()->mimeData()->urls(), QList<QUrl>{QUrl::fromLocalFile(canonical)});
        QVERIFY(QFile::remove(path));
        QGuiApplication::clipboard()->setText("new clipboard");
        QVERIFY(q.completedDownloadPath(id(q, 0)).isEmpty());
        QVERIFY(!copyLocalFileToClipboard(path));
        QCOMPARE(QGuiApplication::clipboard()->text(), QString("new clipboard"));
    }

    void downloadFailureBeforeStartedIsVisible() {
        FileTransferQueue q;
        QSignalSpy notices(&q, &FileTransferQueue::notice);
        q.beginSession("a", "A");
        q.registerDownload("a", dir.path());
        q.handleMessage(event("fileDownloadError", "a", ""));
        QCOMPARE(notices.count(), 1);
        QCOMPARE(q.tasks().size(), 0);
    }

    void downloadCannotCopyOutsideRequestedDirectory() {
        FileTransferQueue q;
        q.beginSession("a", "A");
        const QString outside = file("outside/file");
        QDir().mkpath(dir.filePath("inside"));
        q.registerDownload("a", dir.filePath("inside"));
        q.handleMessage(event("fileDownloadStarted", "a", "d", "file"));
        auto done = event("fileDownloadComplete", "a", "d", "file");
        done.insert("savePath", outside);
        q.handleMessage(done);
        QVERIFY(q.completedDownloadPath(id(q, 0)).isEmpty());
    }
};
QTEST_MAIN(FileTransferTest)
#include "file_transfer_test.moc"
