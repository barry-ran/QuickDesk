// Copyright 2026 QuickDesk Authors
#include "LocalFileBrowser.h"

#include <QDir>
#include <QDirIterator>
#include <QFileInfo>
#include <QUuid>
#include <algorithm>

namespace quickdesk {
namespace {
constexpr qsizetype kListingLimit = 1024;

QString token()
{
    return QUuid::createUuid().toString(QUuid::WithoutBraces);
}
} // namespace

LocalFileListing listLocalFiles(const QString& directory)
{
    const bool rootList = directory.isEmpty();
    LocalFileListing result;
    result.view = {{"ok", false}};

    const QFileInfo selected(directory);
    if (!rootList && (!selected.isAbsolute() || !selected.isDir() ||
                     !selected.isReadable() || selected.isSymLink() ||
                     selected.isJunction() || selected.canonicalFilePath().isEmpty()))
        return result;

    QVariantList rows;
    bool truncated = false;
    const auto append = [&](const QFileInfo& file, bool root) {
        if (file.isSymLink() || file.isJunction()) return;
        const bool folder = root || file.isDir();
        if (!folder && !file.isFile()) return;
        if (rows.size() == kListingLimit) {
            truncated = true;
            return;
        }
        const QString id = token();
        const auto path = file.absoluteFilePath();
        (folder ? result.directories : result.files).insert(id, path);
        rows.append(QVariantMap{{"id", id}, {"name", root ? path : file.fileName()},
                                {"directory", folder},
                                {"size", folder ? QString() : QString::number(file.size())}});
    };

    if (rootList) {
        for (const QFileInfo& root : QDir::drives()) append(root, true);
    } else {
        QDirIterator it(directory, QDir::Dirs | QDir::Files | QDir::Hidden |
                                  QDir::NoDotAndDotDot | QDir::NoSymLinks);
        while (!truncated && it.hasNext()) {
            it.next();
            append(it.fileInfo(), false);
        }
    }
    std::sort(rows.begin(), rows.end(), [](const QVariant& a, const QVariant& b) {
        const QVariantMap left = a.toMap();
        const QVariantMap right = b.toMap();
        const bool leftDir = left.value("directory").toBool();
        const bool rightDir = right.value("directory").toBool();
        if (leftDir != rightDir) return leftDir;
        return left.value("name").toString().compare(right.value("name").toString(),
                                                     Qt::CaseInsensitive) < 0;
    });

    QString up;
    QString folderId = QStringLiteral("local-roots");
    if (!rootList) {
        folderId = token();
        result.directories.insert(folderId, directory);
        QDir parent(directory);
        if (!parent.isRoot() && parent.cdUp()) {
            up = token();
            result.directories.insert(up, parent.absolutePath());
        }
        if (selected.isWritable())
            result.writeDirectory = directory;
    }

    result.view = {{"ok", true}, {"directory", folderId}, {"parentDirectory", up},
                   {"canNavigateUp", !rootList},
                   {"canReceive", !result.writeDirectory.isEmpty()},
                   {"displayPath", directory}, {"entries", rows}, {"truncated", truncated}};
    return result;
}
} // namespace quickdesk
