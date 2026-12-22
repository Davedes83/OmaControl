import QtQuick
import qs.Commons

// Label, value and a bar for how much of something is used.
Item {
  id: meter
  property var app
  property string label: ""
  property string value: ""
  property real fraction: 0
  property color tint: app.accent
  property string icon: ""
  implicitHeight: Style.space(32)
  height: implicitHeight

  AppIconView {
    id: pic
    visible: meter.icon !== ""
    app: meter.app
    name: meter.icon
    size: Style.space(20)
    anchors.verticalCenter: parent.verticalCenter
  }
  Text {
    id: valueText
    anchors.right: parent.right
    y: Style.space(4)
    textFormat: Text.PlainText
    text: meter.value
    color: meter.app.fg
    font.family: meter.app.contentFontFamily
    font.pixelSize: Style.font.caption
    font.bold: true
    font.features: { "tnum": 1 }
  }
  Text {
    x: pic.visible ? pic.width + Style.space(10) : 0
    y: Style.space(4)
    width: valueText.x - x - Style.space(8)
    elide: Text.ElideRight
    textFormat: Text.PlainText
    text: meter.label
    color: meter.app.fg
    font.family: meter.app.contentFontFamily
    font.pixelSize: Style.font.caption
  }
  Rectangle {
    x: pic.visible ? pic.width + Style.space(10) : 0
    y: Style.space(24)
    width: parent.width - x
    height: Style.space(4)
    radius: height / 2
    color: meter.app.softColor(meter.app.fg, 0.08)
    Rectangle {
      height: parent.height
      radius: height / 2
      width: meter.fraction > 0 ? Math.max(height, parent.width * Math.min(1, meter.fraction)) : 0
      color: meter.tint
      Behavior on width { NumberAnimation { duration: Style.duration(280); easing.type: Easing.OutCubic } }
    }
  }
}
