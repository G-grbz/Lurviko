import QtQuick
import QtQuick.Controls
import Lurviko.App

TextField {
    id: control
    font: AppTheme.menuTypography.fontFor(basePixelSize, baseBold ? Font.Bold : baseFontWeight,
        baseItalic, baseUnderline, baseOverline, baseStrikeout, false,
        baseFontFamily, baseLetterSpacing, baseCapitalization)
    property string baseFontFamily: ""
    property real baseLetterSpacing: 0
    property int baseCapitalization: Font.MixedCase
    property bool baseBold: false
    property int baseFontWeight: Font.Normal
    property bool baseItalic: false
    property bool baseUnderline: false
    property bool baseOverline: false
    property bool baseStrikeout: false
    property real basePixelSize: AppTheme.fontSizeControl
    // Media players can supply a fixed palette; ordinary controls follow AppTheme.
    property var colorTheme: AppTheme
    // For an editor inside an item view (inline rename). A text field leaves
    // the arrow keys it has no use for unaccepted: Right at the end of the
    // text, Left at its start, Up and Down always. The view around the field
    // then moved to a neighbouring item, which ended the edit. With this set,
    // those keys stay in the field, and Up/Down jump to the start/end of the
    // text. Handling them after the field itself means only keys it did not
    // use arrive here, whatever the text direction or modifiers.
    property bool keepArrowKeys: false

    Keys.priority: control.keepArrowKeys ? Keys.AfterItem : Keys.BeforeItem
    Keys.onPressed: function(event) {
        if (!control.keepArrowKeys)
            return
        if (event.key === Qt.Key_Up || event.key === Qt.Key_Down) {
            const target = event.key === Qt.Key_Up ? 0 : control.length
            if (event.modifiers & Qt.ShiftModifier) {
                control.moveCursorSelection(target, TextInput.SelectCharacters)
            } else {
                control.deselect()
                control.cursorPosition = target
            }
            event.accepted = true
        } else if (event.key === Qt.Key_Left || event.key === Qt.Key_Right) {
            event.accepted = true
        }
    }

    implicitHeight: Math.max(AppTheme.controlHeight, font.pixelSize + 18)
    leftPadding: 12
    rightPadding: 12
    topPadding: 0
    bottomPadding: 0

    color: enabled ? (control.colorTheme === AppTheme ? AppTheme.typographyColor("menu", AppTheme.text) : control.colorTheme.text) : control.colorTheme.textFaint
    placeholderTextColor: control.colorTheme.textFaint
    selectionColor: control.colorTheme.selection
    selectedTextColor: control.colorTheme.highlightedText !== undefined ? control.colorTheme.highlightedText : "white"
    selectByMouse: true
    verticalAlignment: TextInput.AlignVCenter

    HoverHandler {
        cursorShape: control.enabled ? Qt.IBeamCursor : Qt.ArrowCursor
    }

    background: Rectangle {
        radius: AppTheme.fieldRadius
        color: {
            if (!control.enabled)
                return control.colorTheme.surfaceSunken
            if (control.activeFocus)
                return control.colorTheme.surfaceRaised
            return control.hovered ? control.colorTheme.surfaceHover : control.colorTheme.surfaceRaised
        }
        border.width: control.activeFocus ? 2 : 1
        border.color: control.activeFocus ? control.colorTheme.accent
                                             : (control.hovered ? control.colorTheme.borderStrong : control.colorTheme.border)

        Behavior on color {
            ColorAnimation { duration: AppTheme.motionFast }
        }
        Behavior on border.color {
            ColorAnimation { duration: AppTheme.motionFast }
        }
    }
}
