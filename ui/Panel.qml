import QtQuick
import qs.Commons

// A titled block on the Insights and Hardware pages. Children stack below the
// title; the height follows them. Given less height than that, the content
// scrolls inside the card.
Rectangle {
  id: panel
  property var app
  property string title: ""
  property string note: ""
  property real spacing: Style.space(8)
  default property alias content: body.children
  // Space for content at the current height.
  readonly property real room: height - view.y - Style.space(14)
  readonly property alias scrolls: view.interactive
  readonly property alias view: view
  radius: Style.cornerRadius
  color: app.softColor(app.fg, 0.03)
  border.width: 1
  border.color: app.softColor(app.fg, 0.08)
  implicitHeight: view.y + body.implicitHeight + Style.space(14)
  height: implicitHeight

  Text {
    id: heading
    visible: panel.title !== ""
    x: Style.space(14)
    y: Style.space(12)
    textFormat: Text.PlainText
    text: panel.title.toUpperCase()
    color: panel.app.dim2
    font.family: panel.app.contentFontFamily
    font.pixelSize: Style.font.caption
    font.bold: true
    font.letterSpacing: 1
  }
  Text {
    visible: panel.note !== ""
    anchors.right: parent.right
    anchors.rightMargin: Style.space(14)
    anchors.baseline: heading.baseline
    textFormat: Text.PlainText
    text: panel.note
    color: panel.app.dim2
    font.family: panel.app.contentFontFamily
    font.pixelSize: Style.font.caption
  }
  Flickable {
    id: view
    x: Style.space(14)
    y: panel.title !== "" ? heading.y + heading.implicitHeight + Style.space(10) : Style.space(14)
    width: panel.width - Style.space(28)
    // When scrolling, run to the card's edge so a cut-off row shows there is more.
    height: panel.height - y - (interactive ? 1 : Style.space(14))
    contentWidth: width
    contentHeight: body.implicitHeight + (interactive ? Style.space(14) : 0)
    interactive: body.implicitHeight > panel.room + 1
    clip: interactive
    boundsBehavior: Flickable.StopAtBounds
    onInteractiveChanged: if (!interactive) contentY = 0
    Column {
      id: body
      width: view.width
      spacing: panel.spacing
    }
  }
  Rectangle {
    visible: view.interactive
    anchors.right: parent.right
    anchors.rightMargin: Style.space(5)
    width: Style.space(4)
    radius: width / 2
    height: Math.max(Style.space(20), view.height * view.visibleArea.heightRatio)
    y: view.y + (view.height - height - Style.space(4)) * Math.min(1, view.contentY / Math.max(1, view.contentHeight - view.height))
    color: panel.app.softColor(panel.app.fg, view.moving ? 0.5 : 0.28)
  }
}
