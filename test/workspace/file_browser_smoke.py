"""Exercise dual-pane selection and session binding with a fake backend."""
from pathlib import Path

from PySide6.QtCore import QPointF, Qt, QUrl
from PySide6.QtGui import QGuiApplication
from PySide6.QtQml import QQmlComponent, QQmlEngine
from PySide6.QtQuick import QQuickWindow  # Register the Window wrapper
from PySide6.QtTest import QTest

from screen_wall_smoke import (
    check, children_by_name, click_text, clickable_text_item, visible_text_item,
)


def listing(folder, entries, parent="", writable=True, **kwargs):
    return dict(ok=True, directory=folder, displayPath=folder,
                parentDirectory=parent, entries=entries, canReceive=writable, **kwargs)


def entry(name, token, folder=False):
    return dict(name=name, id=token, directory=folder)


if __name__ == "__main__":
    app = QGuiApplication([])
    engine = QQmlEngine()
    component = QQmlComponent(engine)
    path = Path(__file__).resolve().parents[2] / "QuickDesk/qml/views/FileBrowserWindow.qml"
    component.loadUrl(QUrl.fromLocalFile(str(path)))
    browser = component.createWithInitialProperties(dict(connectionToken="conn-1", deviceName="Test PC"))
    check(browser is not None, component.errorString())
    requests, batches = [], []
    browser.directoryRequested.connect(lambda *args: requests.append(args))
    def on_batch(session, upload, files, destination):
        batches.append((session, upload, files.toVariant() if hasattr(files, "toVariant") else files,
                        destination))
    browser.batchRequested.connect(on_batch)
    browser.resize(680, 440)
    browser.show()
    QTest.qWait(140)
    check(len(requests) == 2, "opening requests both roots and no transfer")
    local = next(req for req in requests if not req[1])
    remote = next(req for req in requests if req[1])
    browser.directoryResult(*local[:3], listing("local-1", [
        entry("Local Folder", "local-child", True), entry("Local α.txt", "file-1"),
        entry("Local β.txt", "file-2")
    ]))
    browser.directoryResult("old-connection", True, remote[2],
                            listing("stale", [entry("Stale data", "bad")]))
    QTest.qWait(80)
    check(visible_text_item(browser, "Stale data") is None, "ignore another connection's reply")
    browser.directoryResult(*remote[:3], listing("remote-1", [
        entry("Remote Folder", "remote-child", True), entry("Remote.txt", "file-3")
    ]))
    QTest.qWait(80)
    click_text(browser, "Remote Folder")
    child = requests[-1]
    check(child[:2] == ("conn-1", True) and child[3] == "remote-child",
          "navigation sends the directory ID, not display text")
    click_text(browser, "Local α.txt")
    check(not clickable_text_item(browser, "Send to Remote (1)").isEnabled(),
          "cannot send while the destination directory is changing")
    browser.directoryResult(*remote[:3], listing("remote-1", [entry("Old listing", "bad")]))
    browser.directoryResult(*child[:3], listing("remote-child", [entry("Nested.txt", "file-4")],
                                                canNavigateUp=True, truncated=True))
    QTest.qWait(80)
    check(visible_text_item(browser, "Old listing") is None, "ignore an out-of-order listing")
    check(visible_text_item(browser, "Only part of this folder is shown.") is not None,
          "a bounded result does not look like the complete folder")
    click_text(browser, "Local β.txt")
    click_text(browser, "Send to Remote (2)")
    check(batches[-1] == ("conn-1", True, ["file-1", "file-2"], "remote-child"),
          "multi-select upload retains the chosen destination")
    click_text(browser, "Nested.txt")
    click_text(browser, "Send to This Computer (1)")
    check(batches[-1] == ("conn-1", False, ["file-4"], "local-1"),
          "download uses the local destination and opposite direction")
    up = children_by_name(browser, "remoteFileBrowserUp")[0]
    check(up.isEnabled(), "a drive can return to the virtual roots list")
    center = up.mapToScene(QPointF(up.width() / 2, up.height() / 2)).toPoint()
    QTest.mouseClick(browser, Qt.LeftButton, Qt.NoModifier, center)
    QTest.qWait(80)
    roots = requests[-1]
    check(roots[:2] == ("conn-1", True) and roots[3] == "",
          "returning to drives requests the virtual root")
    browser.directoryResult(*roots[:3], listing("remote-roots", [
        entry("Drive", "drive-id", True)
    ], writable=False))
    QTest.qWait(80)
    check(not up.isEnabled(), "the roots list has no parent")
    check(visible_text_item(browser, "Only part of this folder is shown.") is None,
          "a fresh untruncated listing clears the notice")
    browser.setProperty("connectionToken", "conn-2")
    QTest.qWait(80)
    browser.directoryResult(*child[:3], listing("remote-child", [entry("Old session file", "bad")]))
    check(visible_text_item(browser, "Old session file") is None and len(batches) == 2,
          "switching connection clears selection and rejects late replies")
    local = next(req for req in requests if req[0] == "conn-2" and not req[1])
    remote = next(req for req in requests if req[0] == "conn-2" and req[1])
    browser.directoryResult(*local[:3], listing("local-2", [
        entry("Project", "folder-id", True), entry("Local item", "file-id")]))
    browser.directoryResult(*remote[:3], listing("remote-2", [
        entry("Reports", "remote-folder-id", True), entry("Remote item", "other-id")]))
    QTest.qWait(100)
    def select_folder(token):
        return children_by_name(browser, "folderSelect-" + token)[0]
    check(not select_folder("folder-id").isVisible(), "legacy managers retain folder navigation only")
    browser.setProperty("folderUpload", True)
    browser.setProperty("folderDownload", True)
    QTest.qWait(80)

    def click_folder(token):
        item = select_folder(token)
        check(item.isVisible(), "capable non-root folder must be selectable")
        p = item.mapToScene(QPointF(item.width()/2, item.height()/2)).toPoint()
        QTest.mouseClick(browser, Qt.LeftButton, Qt.NoModifier, p)
        QTest.qWait(80)

    def drag(label, destination, cancel=False):
        source = clickable_text_item(browser, label)
        pane = children_by_name(browser, destination + "TransferDestination")[0]
        start = source.mapToScene(QPointF(source.width()/2, source.height()/2)).toPoint()
        end = pane.mapToScene(QPointF(pane.width()/2, pane.height()/2)).toPoint()
        QTest.mousePress(browser, Qt.LeftButton, Qt.NoModifier, start)
        QTest.mouseMove(browser, (start+end)/2, 30)
        QTest.mouseMove(browser, end, 30)
        check(browser.property("dropReady"), "dropping over the writable pane is highlighted")
        if cancel:
            QTest.keyClick(browser, Qt.Key_Escape)
        QTest.mouseRelease(browser, Qt.LeftButton, Qt.NoModifier, end)
        QTest.qWait(100)

    click_folder("folder-id")
    click_text(browser, "Local item")
    drag("Local item", "remote", cancel=True)
    check(len(batches) == 2, "cancelled drag sends nothing")
    drag("Local item", "remote")
    check(batches[-1] == ("conn-2", True, ["folder-id", "file-id"], "remote-2"),
          "drag sends selection by opaque IDs to current remote directory")
    click_folder("remote-folder-id")
    drag("Reports", "local")
    check(batches[-1] == ("conn-2", False, ["remote-folder-id"], "local-2"),
          "folder drag in reverse does not navigate or send a path")
    browser.close()
    print("PASS: dual-pane navigation, selected destinations, multi-selection and stale-session guards")
