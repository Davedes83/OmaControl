import QtQuick
import qs.Commons
import qs.Commons as Commons

// Shown once on a new install: the three choices that matter, all of which can
// be changed later in Settings.
Item {
  id: setup
  property var app
  property var catalog: []
  Rectangle {
    anchors.fill: parent
    color: Commons.Color.menu.scrim
    MouseArea { anchors.fill: parent; hoverEnabled: true }
  }
  component T: Text {
    textFormat: Text.PlainText
    color: setup.app.dim1
    font.family: setup.app.contentFontFamily
    font.pixelSize: Style.font.caption
    wrapMode: Text.WordWrap
    width: parent ? parent.width : 0
  }
  component Choice: Rectangle {
    id: choice
    property string label: ""
    property bool on: false
    signal chosen()
    width: cText.implicitWidth + Style.space(24)
    height: Style.space(30)
    radius: height / 2
    color: on ? setup.app.softColor(setup.app.accent, 0.18) : cMa.containsMouse ? setup.app.softColor(setup.app.fg, 0.08) : setup.app.softColor(setup.app.fg, 0.035)
    border.width: 1
    border.color: on ? setup.app.softColor(setup.app.accent, 0.6) : setup.app.softColor(setup.app.fg, 0.1)
    Text { id: cText; anchors.centerIn: parent; text: choice.label; color: choice.on ? setup.app.fg : setup.app.dim1; font.family: setup.app.contentFontFamily; font.pixelSize: Style.font.caption; font.bold: choice.on }
    MouseArea { id: cMa; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: choice.chosen() }
  }
  Rectangle {
    anchors.centerIn: parent
    width: Style.space(560)
    height: col.implicitHeight + Style.space(48)
    radius: Style.cornerRadius + Style.space(4)
    color: setup.app.surface
    border.width: 1
    border.color: setup.app.softColor(setup.app.fg, 0.14)
    Column {
      id: col
      x: Style.space(24)
      y: Style.space(24)
      width: parent.width - Style.space(48)
      spacing: Style.space(12)
      T { text: setup.app.tr("setup.title"); color: setup.app.fg; font.pixelSize: Style.font.title; font.bold: true }
      T { text: setup.app.tr("setup.intro"); font.pixelSize: Style.font.body }

      T { text: setup.app.tr("setup.bar"); color: setup.app.fg; font.bold: true; font.pixelSize: Style.font.body }
      Flow {
        width: parent.width
        spacing: Style.space(8)
        Repeater {
          model: setup.catalog.filter(function(c) { return ["cpu", "cputemp", "gpu", "gputemp", "ram", "rampct", "down", "up", "batt"].indexOf(c.id) >= 0 })
          delegate: Choice { label: modelData.label; on: setup.app.isBarPref(modelData.id); onChosen: setup.app.toggleBarPref(modelData.id) }
        }
      }
      T { text: setup.app.tr("setup.click"); color: setup.app.fg; font.bold: true; font.pixelSize: Style.font.body }
      Row {
        spacing: Style.space(8)
        Repeater {
          model: ["card", "window"]
          delegate: Choice { label: setup.app.tr("settings.click." + modelData); on: setup.app.barPrefs.barClick === modelData; onChosen: setup.app.setBarClick(modelData) }
        }
      }
      T { text: setup.app.tr("setup.alerts"); color: setup.app.fg; font.bold: true; font.pixelSize: Style.font.body }
      Row {
        spacing: Style.space(8)
        Repeater {
          model: ["mild", "medium", "severe"]
          delegate: Choice { label: setup.app.tr("setup.alerts." + modelData); on: setup.app.alertProfile === modelData; onChosen: setup.app.setAlertProfile(modelData) }
        }
      }
      T { text: setup.app.tr("setup.later"); color: setup.app.dim2 }
      Rectangle {
        width: doneText.implicitWidth + Style.space(40)
        height: Style.space(36)
        radius: height / 2
        color: doneMa.containsMouse ? Qt.lighter(setup.app.accent, 1.12) : setup.app.accent
        Text { id: doneText; anchors.centerIn: parent; text: setup.app.tr("setup.done"); color: setup.app.onAccent; font.family: setup.app.contentFontFamily; font.pixelSize: Style.font.body; font.bold: true }
        MouseArea { id: doneMa; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: setup.app.finishSetup() }
      }
    }
  }
}
