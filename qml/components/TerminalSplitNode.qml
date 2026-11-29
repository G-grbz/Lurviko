import QtQuick
import QtQuick.Controls
import Lurviko.App

// One node of a terminal tab's split tree: either a leaf that hosts a live
// TerminalView ({ term }) or a split ({ split: "h" | "v", a, b }).
// TerminalViews are owned by TerminalPanel and only re-parented here, so
// rebuilding the tree never stops a running shell.
Item {
    id: node

    property var tree: null
    property var panel: null

    function attach() {
        if (tree && tree.term) {
            tree.term.parent = leafHost
            tree.term.anchors.fill = leafHost
        }
    }

    onTreeChanged: attach()
    Component.onCompleted: attach()

    Item {
        id: leafHost
        anchors.fill: parent
        visible: !!node.tree && !!node.tree.term

        // Dims every split except the one with the keyboard.
        Rectangle {
            anchors.fill: parent
            z: 10
            color: AppTheme.dark ? "#000000" : "#FFFFFF"
            opacity: 0.18
            visible: !!node.panel && node.panel.splitCount > 1 && !!node.tree && !!node.tree.term
                     && node.panel.activeTerminal !== node.tree.term
            enabled: false
        }

        HoverHandler { id: leafHover }

        // Marks the main terminal of a split tab, the only one that follows
        // and moves the file view: a thin accent line along its top edge,
        // and an explanatory badge next to the close button on hover.
        readonly property bool isPrimary: !!node.panel && node.panel.splitCount > 1 && !!node.tree && !!node.tree.term
                                          && node.panel.primaryTerminal === node.tree.term
                                          && !!node.panel.prefs && node.panel.prefs.syncMode !== "off"
        Rectangle {
            objectName: "terminalPrimaryMarker"
            z: 20
            anchors.top: parent.top
            anchors.left: parent.left
            anchors.right: parent.right
            height: 2
            color: AppTheme.accent
            opacity: 0.55
            visible: leafHost.isPrimary
        }
        Image {
            objectName: "terminalSyncBadge"
            z: 20
            anchors.top: parent.top
            anchors.right: parent.right
            anchors.topMargin: 8
            anchors.rightMargin: 30
            width: 13; height: 13
            sourceSize: Qt.size(13, 13)
            source: AppTheme.icon("terminal-sync.svg", AppTheme.accent)
            visible: leafHost.isPrimary
            opacity: leafHover.hovered ? 0.9 : 0
            Behavior on opacity { NumberAnimation { duration: 140; easing.type: Easing.OutCubic } }
            HoverHandler { id: badgeHover }
            GToolTip {
                visible: badgeHover.hovered && parent.opacity > 0.5
                text: node.panel ? node.panel.t("Klasör eşitleme bu ana terminalde; diğer bölmeler bağımsız.",
                                                "Folder sync follows this main terminal; other splits are independent.") : ""
            }
        }

        // Closes this split. Shown while the pointer is over the split, and
        // faintly on the active one so it is always discoverable.
        GToolButton {
            objectName: "terminalSplitCloseButton"
            readonly property bool isActive: !!node.panel && !!node.tree && node.panel.activeTerminal === node.tree.term
            z: 20
            anchors.top: parent.top
            anchors.right: parent.right
            anchors.margins: 4
            implicitWidth: 22; implicitHeight: 22
            visible: !!node.panel && node.panel.splitCount > 1 && !!node.tree && !!node.tree.term
            opacity: leafHover.hovered || hovered ? 1 : isActive ? 0.45 : 0
            enabled: opacity > 0.3
            Behavior on opacity { NumberAnimation { duration: 140; easing.type: Easing.OutCubic } }
            icon.source: AppTheme.icon("close-ui.svg")
            icon.width: 11; icon.height: 11
            onClicked: node.panel.closeTerminal(node.tree.term, false)
            Accessible.name: node.panel ? node.panel.t("Bölmeyi kapat", "Close split") : ""
            GToolTip {
                text: node.panel ? node.panel.withShortcut(node.panel.t("Bölmeyi kapat", "Close split"), "terminal_close") : ""
            }
        }
    }

    Loader {
        anchors.fill: parent
        active: !!node.tree && !node.tree.term
        sourceComponent: SplitView {
            id: split
            orientation: node.tree && node.tree.split === "v" ? Qt.Vertical : Qt.Horizontal

            handle: Item {
                id: grip
                implicitWidth: 6
                implicitHeight: 6
                Rectangle {
                    anchors.centerIn: parent
                    width: split.orientation === Qt.Horizontal ? 1 : parent.width
                    height: split.orientation === Qt.Horizontal ? parent.height : 1
                    color: grip.SplitHandle.hovered || grip.SplitHandle.pressed ? AppTheme.accent : AppTheme.border
                }
                HoverHandler {
                    cursorShape: split.orientation === Qt.Horizontal ? Qt.SplitHCursor : Qt.SplitVCursor
                }
            }

            Loader {
                SplitView.preferredWidth: split.width / 2
                SplitView.preferredHeight: split.height / 2
                SplitView.minimumWidth: 80
                SplitView.minimumHeight: 48
                Component.onCompleted: setSource(Qt.resolvedUrl("TerminalSplitNode.qml"),
                                                  { tree: node.tree.a, panel: node.panel })
            }
            Loader {
                SplitView.fillWidth: true
                SplitView.fillHeight: true
                SplitView.minimumWidth: 80
                SplitView.minimumHeight: 48
                Component.onCompleted: setSource(Qt.resolvedUrl("TerminalSplitNode.qml"),
                                                  { tree: node.tree.b, panel: node.panel })
            }
        }
    }
}
