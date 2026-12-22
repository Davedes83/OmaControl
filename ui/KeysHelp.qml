import QtQuick
import qs.Commons
import qs.Commons as Commons

Item {
  id: help
  property var app
  Rectangle {
    anchors.fill: parent
    color: Commons.Color.menu.scrim
    MouseArea { anchors.fill: parent; onClicked: help.app.helpOpen = false }
  }
  Rectangle {
    anchors.centerIn: parent
    width: Style.space(420)
    height: col.implicitHeight + Style.space(40)
    radius: Style.cornerRadius + Style.space(4)
    color: help.app.surface
    border.width: 1
    border.color: help.app.softColor(help.app.fg, 0.14)
    MouseArea { anchors.fill: parent }
    Column {
      id: col
      x: Style.space(20)
      y: Style.space(20)
      width: parent.width - Style.space(40)
      spacing: Style.space(10)
      Text {
        text: help.app.tr("keys.title")
        color: help.app.fg
        font.family: help.app.contentFontFamily
        font.pixelSize: Style.font.subtitle
        font.bold: true
      }
      Repeater {
        model: [["1 – 7", "keys.tabs"], ["/", "keys.search"], ["↑ ↓", "keys.move"], ["→ ←", "keys.expand"],
                ["Enter", "keys.open"], ["Esc", "keys.back"], ["?", "keys.help"]]
        delegate: Item {
          width: col.width
          height: Style.space(26)
          Rectangle {
            width: Style.space(70)
            height: parent.height
            radius: Style.space(6)
            color: help.app.softColor(help.app.fg, 0.07)
            border.width: 1
            border.color: help.app.softColor(help.app.fg, 0.14)
            Text { anchors.centerIn: parent; text: modelData[0]; color: help.app.fg; font.family: help.app.contentFontFamily; font.pixelSize: Style.font.caption; font.bold: true }
          }
          Text {
            x: Style.space(86)
            width: parent.width - x
            anchors.verticalCenter: parent.verticalCenter
            elide: Text.ElideRight
            text: help.app.tr(modelData[1])
            color: help.app.dim1
            font.family: help.app.contentFontFamily
            font.pixelSize: Style.font.body
          }
        }
      }
    }
  }
}
