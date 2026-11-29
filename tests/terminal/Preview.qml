import QtQuick
import QtQuick.Controls
import Lurviko.Backend

Rectangle {
    id: root
    property bool light: false
    property string startDirectory: ""

    color: light ? "#F5F7FB" : "#0B101D"

    Rectangle {
        anchors.fill: parent
        anchors.margins: 12
        radius: 10
        color: terminal.backgroundColor
        border.color: root.light ? "#DDE3ED" : "#22304A"
        clip: true

        TerminalView {
            id: terminal
            objectName: "terminal"
            anchors.fill: parent
            anchors.margins: 1
            anchors.rightMargin: 10
            focus: true
            initialDirectory: root.startDirectory
            backgroundColor: root.light ? "#FFFFFF" : "#121C2D"
            foregroundColor: root.light ? "#1A2030" : "#F4F7FC"
            cursorColor: root.light ? "#6357E8" : "#8B7CF6"
            selectionColor: root.light ? "#556357E8" : "#668B7CF6"
            font.family: "monospace"
            font.pointSize: 10.5
        }

        ScrollBar {
            anchors.top: parent.top
            anchors.bottom: parent.bottom
            anchors.right: parent.right
            orientation: Qt.Vertical
            size: terminal.scrollSize
            position: terminal.scrollPosition * (1 - terminal.scrollSize)
            visible: terminal.scrollSize < 1
            policy: ScrollBar.AsNeeded
            onPositionChanged: if (pressed) terminal.scrollTo(position / Math.max(0.0001, 1 - size))
        }
    }
}
