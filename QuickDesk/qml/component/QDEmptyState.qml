// Fluent Design EmptyState Component
import QtQuick
import QtQuick.Controls as Controls
import QtQuick.Layouts

Item {
    id: control
    
    // ============ Custom Properties ============
    
    property string iconSource: FluentIconGlyph.folderGlyph
    property color iconColor: Theme.textSecondary
    property string title: "暂无数据"
    property string description: ""
    property string actionText: ""
    property bool compact: false
    
    signal actionClicked()
    
    // ============ Size & Style ============
    
    implicitWidth: 400
    implicitHeight: content.implicitHeight
    
    // ============ Content ============
    
    ColumnLayout {
        id: content
        anchors.centerIn: parent
        width: Math.min(parent.width - Theme.spacingLarge * 2, 400)
        spacing: control.compact ? 10 : Theme.spacingLarge
        
        // Icon
        Rectangle {
            Layout.alignment: Qt.AlignHCenter
            width: control.compact ? 58 : 120
            height: width
            color: Qt.rgba(control.iconColor.r, control.iconColor.g, control.iconColor.b, 0.1)
            radius: width / 2
            
            Text {
                anchors.centerIn: parent
                text: control.iconSource
                font.family: "Segoe Fluent Icons"
                font.pixelSize: control.compact ? 25 : 48
                color: control.iconColor
            }
        }
        
        // Text Content
        ColumnLayout {
            Layout.fillWidth: true
            spacing: Theme.spacingSmall
            
            Text {
                text: control.title
                font.family: Theme.fontFamily
                font.pixelSize: control.compact ? Theme.fontSizeMedium : Theme.fontSizeLarge
                font.weight: Font.DemiBold
                color: Theme.text
                horizontalAlignment: Text.AlignHCenter
                wrapMode: Text.WordWrap
                Layout.fillWidth: true
            }
            
            Text {
                visible: control.description !== ""
                text: control.description
                font.family: Theme.fontFamily
                font.pixelSize: control.compact ? Theme.fontSizeSmall : Theme.fontSizeMedium
                color: Theme.textSecondary
                horizontalAlignment: Text.AlignHCenter
                wrapMode: Text.WordWrap
                Layout.fillWidth: true
            }
        }
        
        // Action Button
        QDButton {
            visible: control.actionText !== ""
            text: control.actionText
            buttonType: control.compact ? QDButton.Type.Secondary : QDButton.Type.Primary
            implicitHeight: control.compact ? 30 : Theme.buttonHeightMedium
            Layout.alignment: Qt.AlignHCenter
            onClicked: control.actionClicked()
        }
    }
}
