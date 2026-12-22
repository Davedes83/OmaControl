import QtQuick
import QtQuick.Window
import qs.Commons

// An app's icon by name, or its first letter when it has none.
Item {
  id: view
  property var app
  property string name: ""
  property real size: Style.space(20)
  width: size
  height: size
  readonly property string src: view.name ? view.app.iconFor(view.name, "", "") : ""
  Image {
    id: img
    anchors.fill: parent
    source: view.src
    visible: view.src !== "" && status === Image.Ready
    asynchronous: true
    mipmap: true
    fillMode: Image.PreserveAspectFit
    sourceSize.width: Math.round(view.size * Screen.devicePixelRatio)
    sourceSize.height: Math.round(view.size * Screen.devicePixelRatio)
  }
  Rectangle {
    anchors.fill: parent
    visible: !img.visible
    radius: width * 0.28
    color: view.app.softColor(view.app.fg, 0.08)
    Text {
      anchors.centerIn: parent
      textFormat: Text.PlainText
      text: view.name.charAt(0).toUpperCase()
      color: view.app.dim1
      font.family: view.app.contentFontFamily
      font.pixelSize: Math.round(view.size * 0.5)
      font.bold: true
    }
  }
}
