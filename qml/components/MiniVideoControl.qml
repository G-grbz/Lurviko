import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import QtQuick.Window
import Lurviko.App

// Sidebar button and card of the video that plays while the user browses.
// Same behaviour as the mini music player next to it.
GButton {
    id: control
    required property var lang
    // The browsing VideoViewer, or null when no video is open.
    property var player: null
    // Item the card is placed against: the sidebar, or the rail's controls.
    required property Item panel
    property bool rail: false
    readonly property bool turkish: lang.language === "tr"
    readonly property bool available: player !== null && player.visible
    readonly property string mode: available ? player.presentation : ""
    readonly property alias card: card
    // See the mini music player: the popup overlay can swallow the first
    // click aimed at the opener, so a missing onClicked is made up for once.
    property int nativeClicks: 0
    property int clicksAtPress: 0

    function toggleCard() {
        if (card.interactionOpen) { card.close(); return }
        card.x = rail ? panel.width + 4 : (panel.width - card.width) / 2
        card.y = rail ? Math.min(0, panel.height - card.height) : Math.max(8, panel.height - card.height - 48)
        card.open()
    }
    function formatTime(ms) {
        const total = Math.max(0, Math.floor(Number(ms || 0) / 1000))
        const hours = Math.floor(total / 3600)
        const minutes = Math.floor(total / 60) % 60
        const seconds = String(total % 60).padStart(2, "0")
        return hours > 0 ? hours + ":" + String(minutes).padStart(2, "0") + ":" + seconds : minutes + ":" + seconds
    }

    visible: available
    onAvailableChanged: if (!available) card.close()
    implicitWidth: visible ? 32 : 0
    implicitHeight: 32
    Accessible.name: turkish ? "Video oynatıcı" : "Video player"
    onClicked: { nativeClicks += 1; toggleCard() }
    GToolTip { text: control.Accessible.name }
    background: Rectangle {
        radius: 9
        color: control.available && control.player.playing ? AppTheme.accentSoft
               : (control.hovered ? AppTheme.surfaceHover : AppTheme.surfaceHoverTransparent)
        border.color: AppTheme.accentBorder
    }
    contentItem: Item {
        CrispIcon {
            anchors.centerIn: parent
            width: 16; height: 16
            source: AppTheme.icon("video-mini.svg", AppTheme.text)
        }
        Rectangle {
            visible: control.available && control.player.playing
            width: 6; height: 6; radius: 3
            anchors.right: parent.right
            anchors.top: parent.top
            color: AppTheme.accent
        }
    }

    GPopupDismissHandler {
        popup: card
        opener: control
        watchOpenerClicks: true
        onOpenerPressObserved: control.clicksAtPress = control.nativeClicks
        onOpenerClickReleased: {
            const before = control.clicksAtPress
            Qt.callLater(function() {
                if (control.visible && control.enabled && control.nativeClicks === before) control.toggleCard()
            })
        }
    }

    component CardButton: GToolButton {
        property string iconName: ""
        property string label: ""
        implicitWidth: 30
        implicitHeight: 28
        icon.source: AppTheme.icon(iconName)
        Accessible.name: label
        background: Rectangle {
            radius: 8
            color: parent.hovered ? AppTheme.surfaceHover : AppTheme.surfaceHoverTransparent
            Behavior on color { ColorAnimation { duration: 110 } }
        }
        GToolTip { text: parent.label }
    }
    component CardSlider: GSlider {
        id: slider
        Layout.fillWidth: true
        Layout.preferredHeight: 18
        background: Rectangle {
            x: slider.leftPadding
            y: slider.topPadding + slider.availableHeight / 2 - height / 2
            width: slider.availableWidth
            height: 3
            radius: 2
            color: AppTheme.surfaceHover
            Rectangle { width: slider.visualPosition * parent.width; height: parent.height; radius: 2; color: AppTheme.accent }
        }
        handle: Rectangle {
            x: slider.leftPadding + slider.visualPosition * (slider.availableWidth - width)
            y: slider.topPadding + slider.availableHeight / 2 - height / 2
            implicitWidth: 10; implicitHeight: 10; radius: 5
            color: slider.pressed ? AppTheme.accent : AppTheme.surface
            border.width: 1
            border.color: AppTheme.accentBorder
        }
    }

    Popup {
        id: card
        objectName: "sidebarMiniVideoPopup"
        property bool interactionOpen: false
        onAboutToShow: interactionOpen = true
        onAboutToHide: interactionOpen = false
        parent: control.panel
        popupType: Popup.Item
        modal: false
        dim: false
        focus: true
        closePolicy: Popup.CloseOnEscape
        width: Math.max(218, control.rail ? 218 : control.panel.width - 20)
        padding: 10
        background: GPopupSurface { popup: card; customColor: AppTheme.surface; radius: 14 }
        contentItem: ColumnLayout {
            spacing: 7
            RowLayout {
                Layout.fillWidth: true
                spacing: 8
                Rectangle {
                    Layout.preferredWidth: 64
                    Layout.preferredHeight: 40
                    radius: 8
                    color: AppTheme.surfaceRaised
                    border.color: AppTheme.border
                    clip: true
                    Image {
                        id: art
                        anchors.fill: parent
                        source: card.visible && control.available ? control.player.currentArtwork : ""
                        sourceSize: Qt.size(AppTheme.previewResolution(width, Screen.devicePixelRatio), AppTheme.previewResolution(height, Screen.devicePixelRatio))
                        fillMode: Image.PreserveAspectCrop
                        asynchronous: true
                        visible: status === Image.Ready
                    }
                    CrispIcon {
                        anchors.centerIn: parent
                        width: 22; height: 22
                        source: AppTheme.icon("video-mini.svg", AppTheme.text)
                        visible: art.status !== Image.Ready
                    }
                }
                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: 2
                    GText {
                        objectName: "miniVideoTitle"
                        Layout.fillWidth: true
                        text: control.available ? control.player.currentTitle : ""
                        baseColor: AppTheme.text
                        basePixelSize: 10
                        baseFontWeight: Font.DemiBold
                        elide: Text.ElideMiddle
                    }
                    GText {
                        Layout.fillWidth: true
                        text: control.available && control.player.files.length
                              ? (control.player.currentIndex + 1) + " / " + control.player.files.length : ""
                        baseColor: AppTheme.textMuted
                        basePixelSize: 8
                    }
                }
            }
            RowLayout {
                Layout.fillWidth: true
                spacing: 6
                GText { text: control.formatTime(control.available ? control.player.position : 0); baseColor: AppTheme.textMuted; basePixelSize: 8 }
                CardSlider {
                    id: seek
                    from: 0
                    to: Math.max(1, control.available ? control.player.duration : 1)
                    onMoved: if (control.available) control.player.seekTo(value)
                    Binding { target: seek; property: "value"; value: control.available ? control.player.position : 0; when: !seek.pressed }
                }
                GText { text: control.formatTime(control.available ? control.player.duration : 0); baseColor: AppTheme.textMuted; basePixelSize: 8 }
            }
            RowLayout {
                Layout.fillWidth: true
                spacing: 3
                CardButton { iconName: "viewer-prev.svg"; label: control.turkish ? "Önceki video" : "Previous video"; onClicked: if (control.available) control.player.previousVideo() }
                CardButton {
                    objectName: "miniVideoPlayButton"
                    implicitWidth: 34; implicitHeight: 30
                    iconName: control.available && control.player.playing ? "viewer-pause.svg" : "viewer-play.svg"
                    label: control.available && control.player.playing ? (control.turkish ? "Duraklat" : "Pause") : (control.turkish ? "Oynat" : "Play")
                    onClicked: if (control.available) control.player.togglePlayback()
                }
                CardButton { iconName: "viewer-next.svg"; label: control.turkish ? "Sonraki video" : "Next video"; onClicked: if (control.available) control.player.nextVideo() }
                CardButton {
                    iconName: control.available && (control.player.muted || control.player.volume <= 0.001) ? "viewer-volume-muted.svg" : "viewer-volume.svg"
                    label: control.turkish ? "Sesi aç / kapat" : "Mute / unmute"
                    onClicked: if (control.available) control.player.toggleMute()
                }
                CardSlider {
                    id: volume
                    from: 0; to: 1
                    onMoved: if (control.available) control.player.setVolume(value)
                    Binding { target: volume; property: "value"; value: control.available ? control.player.volume : 0; when: !volume.pressed }
                }
            }
            Rectangle { Layout.fillWidth: true; Layout.preferredHeight: 1; color: AppTheme.border; opacity: 0.58 }
            RowLayout {
                Layout.fillWidth: true
                spacing: 3
                CardButton { objectName: "miniVideoFullButton"; visible: control.mode !== "full"; iconName: "video-expand.svg"; label: control.turkish ? "Tam görünüme dön" : "Return to the full view"; onClicked: { control.player.setPresentation("full"); card.close() } }
                CardButton { objectName: "miniVideoSplitButton"; visible: control.mode !== "split" && control.available && control.player.splitSlot !== null; iconName: "video-split.svg"; label: control.turkish ? "Bölünmüş görünümde oynat" : "Play in split view"; onClicked: { control.player.setPresentation("split"); card.close() } }
                CardButton { objectName: "miniVideoPipButton"; visible: control.mode !== "pip"; iconName: "video-pip.svg"; label: control.turkish ? "Resim içinde resim" : "Picture in picture"; onClicked: { control.player.setPresentation("pip"); card.close() } }
                CardButton { objectName: "miniVideoWindowButton"; visible: control.mode !== "window"; iconName: "video-window.svg"; label: control.turkish ? "Ayrı pencerede aç" : "Open in separate window"; onClicked: { control.player.setPresentation("window"); card.close() } }
                CardButton { objectName: "miniVideoMinimizeButton"; visible: control.mode !== "mini"; iconName: "music-minimize.svg"; label: control.turkish ? "Simge durumuna küçült (video duraklar)" : "Minimize (pauses the video)"; onClicked: { control.player.setPresentation("mini"); card.close() } }
                Item { Layout.fillWidth: true }
                CardButton { objectName: "miniVideoCloseButton"; iconName: "close-ui.svg"; label: control.turkish ? "Videoyu kapat" : "Close video"; onClicked: { card.close(); control.player.close() } }
            }
        }
    }
}
