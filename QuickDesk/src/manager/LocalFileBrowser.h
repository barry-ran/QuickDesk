// Copyright 2026 QuickDesk Authors
#ifndef QUICKDESK_MANAGER_LOCALFILEBROWSER_H
#define QUICKDESK_MANAGER_LOCALFILEBROWSER_H

#include <QHash>
#include <QVariantMap>

namespace quickdesk {

struct LocalFileListing {
    QVariantMap view;
    QHash<QString, QString> directories;
    QHash<QString, QString> files;
    QString writeDirectory;
};

// An empty directory is the virtual root. All other paths are resolved from
// local listing tokens by the controller, never from a peer or displayed name.
LocalFileListing listLocalFiles(const QString& directory);

} // namespace quickdesk
#endif
