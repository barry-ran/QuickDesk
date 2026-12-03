// Copyright 2026 QuickDesk Authors
#include "LocalFileBrowser.h"
#include <QCoreApplication>
#include <QDir>
#include <QFile>
#include <QTemporaryDir>
#include <cstdlib>

using quickdesk::listLocalFiles;

#define VERIFY(condition) do { \
    if (!(condition)) qFatal("%s:%d: %s", __FILE__, __LINE__, #condition); \
} while (false)

int main(int argc, char** argv)
{
    QCoreApplication app(argc, argv);
    const auto roots = listLocalFiles({});
    VERIFY(roots.view.value("ok").toBool());
    VERIFY(!roots.view.value("canReceive").toBool());
    VERIFY(!roots.view.value("canNavigateUp").toBool());
    VERIFY(!roots.directories.isEmpty());
    VERIFY(roots.files.isEmpty());

    QTemporaryDir temp;
    VERIFY(temp.isValid());
    VERIFY(QDir(temp.path()).mkdir("Folder"));
    QFile f(temp.filePath("报告.txt"));
    VERIFY(f.open(QIODevice::WriteOnly));
    VERIFY(f.write("test", 4) == 4);
    f.close();
#ifndef Q_OS_WIN
    VERIFY(f.link(temp.filePath("link")));
#endif

    const auto listing = listLocalFiles(temp.path());
    VERIFY(listing.view.value("ok").toBool());
    VERIFY(listing.view.value("canReceive").toBool());
    VERIFY(listing.view.value("canNavigateUp").toBool());
    VERIFY(listing.writeDirectory == temp.path());
    const auto rows = listing.view.value("entries").toList();
    VERIFY(rows.size() == 2);
    auto folder = rows.at(0).toMap();
    VERIFY(folder.value("directory").toBool());
    VERIFY(folder.value("name").toString() == "Folder");
    VERIFY(listing.directories.value(folder.value("id").toString()) == temp.filePath("Folder"));
    auto file = rows.at(1).toMap();
    VERIFY(!file.value("directory").toBool());
    VERIFY(file.value("name").toString() == "报告.txt");
    VERIFY(file.value("size").toString() == "4");
    VERIFY(listing.files.value(file.value("id").toString()) == f.fileName());
    VERIFY(!listing.directories.value(listing.view.value("parentDirectory").toString()).isEmpty());

    VERIFY(!listLocalFiles(QStringLiteral("not-absolute")).view.value("ok").toBool());
    VERIFY(!listLocalFiles(temp.filePath("missing")).view.value("ok").toBool());
    VERIFY(!listLocalFiles(f.fileName()).view.value("ok").toBool());
    VERIFY(listLocalFiles(temp.filePath("Folder")).view.value("entries").toList().isEmpty());

    for (int i = 0; i <= 1024; ++i) {
        QFile extra(temp.filePath(QStringLiteral("wide-%1").arg(i)));
        VERIFY(extra.open(QIODevice::WriteOnly));
    }
    const auto limited = listLocalFiles(temp.path());
    VERIFY(limited.view.value("entries").toList().size() == 1024);
    VERIFY(limited.view.value("truncated").toBool());
    return EXIT_SUCCESS;
}
