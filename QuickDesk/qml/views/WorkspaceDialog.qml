// Copyright 2026 QuickDesk Authors
import QtQuick
import QtQuick.Controls as Controls
import "../component"

// Keep Qt's modal focus/shortcut handling while using the shared QD panel,
// typography and caller-provided translated buttons.
Controls.Popup {
    id: dialog
    parent: Controls.Overlay.overlay
    width: parent ? parent.width : 0
    height: parent ? parent.height : 0
    padding: 0
    modal: true
    dim: false
    focus: true
    background: null
    closePolicy: Controls.Popup.CloseOnEscape

    property alias title: panel.title
    property alias body: panel.content
    property alias footer: panel.footer
    property alias dialogWidth: panel.dialogWidth
    property alias dialogHeight: panel.dialogHeight
    property alias closeOnOverlay: panel.closeOnOverlay

    signal accepted()
    function accept() {
        close()
        accepted()
    }

    onAboutToShow: panel.show()
    onAboutToHide: panel.showing = false

    contentItem: QDDialog {
        id: panel
        closeOnOverlay: false
        onClosed: dialog.close()
    }
}
