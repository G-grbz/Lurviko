import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Lurviko.App

Item {
    id: view
    objectName: "millerColumnsView"
    required property var browser
    required property var navigation
    property int columnItemsRevision: 0
    readonly property var currentListView: {
        // itemAt() is not a notifyable property. Switching into columns can
        // evaluate this before Repeater has created its first delegate.
        const revision = columnItemsRevision
        const column = columns.itemAt(navigation.activeColumn)
        return column ? column.listView : null
    }
    readonly property var selectedItem: {
        const revision = browser.selectionRevision
        return view.visible && browser.selectedCount === 1
                ? browser.directory.itemAt(browser.directory.indexOfUrl(browser.selectedUrl)) : ({})
    }
    readonly property bool previewVisible: view.visible && !!selectedItem.itemUrl && !selectedItem.isDir
    function positionIndex(index) {
        if (currentListView) currentListView.positionViewAtIndex(index, ListView.Contain)
    }
    function revealColumn(columnIndex) {
        const item = columns.itemAt(columnIndex === undefined ? navigation.activeColumn : columnIndex)
        if (!item) return
        horizontal.contentX = Math.max(0, Math.min(Math.max(0, horizontal.contentWidth - horizontal.width),
            item.x + item.width > horizontal.contentX + horizontal.width
                ? item.x + item.width - horizontal.width : Math.min(item.x, horizontal.contentX)))
    }
    function dropOn(drop, destination) {
        let urls = drop.source && drop.source.dragUrls ? drop.source.dragUrls : browser.droppedLocalUrls(drop)
        if (urls.length) {
            browser.dropUrls(urls, destination, (drop.modifiers & Qt.ControlModifier) !== 0)
            drop.acceptProposedAction()
        } else if (browser.extractArkDrop(drop, destination)) drop.acceptProposedAction()
    }
    function archiveDropDestinationAt(point, foldersOnly) {
        const local = horizontal.mapFromItem(view, point.x, point.y)
        if (local.x < 0 || local.y < 0 || local.x >= horizontal.width || local.y >= horizontal.height)
            return foldersOnly ? "" : browser.directory.location
        for (let i = 0; i < columns.count; ++i) {
            const column = columns.itemAt(i)
            if (!column) continue
            const inColumn = column.mapFromItem(view, point.x, point.y)
            if (inColumn.x >= 0 && inColumn.x < column.width && inColumn.y >= 0 && inColumn.y < column.height)
                return browser.folderDropDestination(column.listView, view, point.x, point.y, foldersOnly ? "" : column.columnLocation)
        }
        return foldersOnly ? "" : browser.directory.location
    }
    // Timer callbacks are tied to this Item's lifetime. Qt.callLater closures
    // could fire after tab teardown and invoke revealColumn on an invalid QML context.
    property int pendingRevealColumn: -1
    Timer {
        id: revealAfterNavigation
        interval: 0
        repeat: false
        onTriggered: {
            if (view.visible)
                view.revealColumn(view.pendingRevealColumn < 0 ? navigation.activeColumn
                                                               : view.pendingRevealColumn)
        }
    }
    onVisibleChanged: {
        if (visible) revealAfterNavigation.restart()
    }
    Connections {
        target: navigation
        function onActiveDirectoryChanged() {
            view.pendingRevealColumn = -1
            revealAfterNavigation.restart()
        }
        function onCountChanged() {
            view.pendingRevealColumn = navigation.count - 1
            revealAfterNavigation.restart()
        }
    }
    Flickable {
        id: horizontal
        anchors.fill: parent
        anchors.bottomMargin: 12
        contentWidth: columnRow.implicitWidth
        contentHeight: height
        flickableDirection: Flickable.HorizontalFlick
        boundsBehavior: Flickable.StopAtBounds
        clip: true
        onContentXChanged: browser.refreshArchiveDropTarget()
        Row {
            id: columnRow
            height: horizontal.height
            spacing: 0
            Repeater {
                id: columns
                model: view.visible ? view.navigation : null
                onItemAdded: function(index, item) { view.columnItemsRevision++ }
                onItemRemoved: function(index, item) { view.columnItemsRevision++ }
                delegate: Rectangle {
                    id: column
                    required property int index
                    required property var columnDirectory
                    required property string columnLocation
                    required property string columnSelection
                    required property int columnWidth
                    // BrowserPane owns monitoringEnabled on the shared source
                    // directory. A hidden StackLayout page must not overwrite
                    // its root.visible binding, or Grid/List silently stop
                    // receiving external file changes until F5.
                    //
                    // Only apply viewport-based monitoring to extra Miller
                    // column models while the columns page is visible. When
                    // the page disappears, restore the previous value: the
                    // active model may continue to be used by Grid/List.
                    Binding {
                        target: column.columnDirectory
                        property: "monitoringEnabled"
                        when: view.visible && column.columnDirectory !== view.navigation.sourceDirectory
                        restoreMode: Binding.RestoreBindingOrValue
                        value: column.x + column.width > horizontal.contentX
                               && column.x < horizontal.contentX + horizontal.width
                    }
                    property alias listView: entries
                    width: columnWidth
                    height: columnRow.height
                    color: AppTheme.surface
                    border.color: AppTheme.border
                    Rectangle {
                        height: 2; width: parent.width
                        color: view.navigation.activeColumn === column.index ? AppTheme.accent : "transparent"
                    }
                    GText {
                        id: heading
                        x: 14; y: 10; width: parent.width - 34; height: 30
                        text: decodeURIComponent(column.columnLocation.replace(/\/$/, "").split("/").pop() || "/")
                        baseColor: AppTheme.text
                        basePixelSize: 13
                        baseFontWeight: Font.DemiBold
                        elide: Text.ElideMiddle
                    }
                    MouseArea {
                        anchors.fill: entries
                        acceptedButtons: Qt.LeftButton | Qt.RightButton
                        onPressed: function(mouse) {
                            view.browser.activateMillerColumn(column.index)
                            if (mouse.button === Qt.RightButton) view.browser.openBackgroundContextAt(this, mouse)
                            else view.browser.clearSelection()
                        }
                    }
                    DropArea {
                        anchors.fill: entries
                        onDropped: function(drop) {
                            view.browser.activateMillerColumn(column.index)
                            view.dropOn(drop, column.columnLocation)
                        }
                    }
                    ListView {
                        id: entries
                        objectName: "millerColumnList"
                        anchors { top: heading.bottom; topMargin: 6; bottom: parent.bottom; bottomMargin: 8; left: parent.left; leftMargin: 6; right: parent.right; rightMargin: 14 }
                        model: column.columnDirectory
                        clip: true
                        reuseItems: !rowGuard.rowsChanging
                        RowRecycleGuard { id: rowGuard; view: entries }
                        cacheBuffer: 160
                        boundsBehavior: Flickable.StopAtBounds
                        onContentYChanged: {
                            if (column.index === navigation.activeColumn) browser.scheduleTabScrollSnapshot()
                            browser.refreshArchiveDropTarget()
                        }
                        delegate: Rectangle {
                            id: entry
                            required property int index
                            required property string name
                            required property string itemUrl
                            required property string localPath
                            required property bool isDir
                            required property string suffix
                            required property string mimeType
                            required property string systemIconName
                            required property bool hidden
                            required property string gitStatus
                            property var dragUrls: []
                            readonly property bool chosen: column.index === navigation.activeColumn && browser.isSelected(itemUrl)
                            width: entries.width
                            height: Math.round(Math.max(36, Math.min(64, 18 + browser.activeIconSize * 0.2)))
                            radius: 7
                            opacity: hidden ? AppTheme.hiddenItemOpacity : 1
                            color: browser.dropTargetUrl === itemUrl ? AppTheme.dropTargetSurface
                                  : chosen || column.columnSelection === itemUrl ? AppTheme.accentSoft
                                  : pointer.containsMouse ? AppTheme.surfaceHover : "transparent"
                            border.color: browser.dropTargetUrl === itemUrl ? AppTheme.dropTargetColor
                                        : chosen ? AppTheme.accentBorder : "transparent"
                            Drag.dragType: Drag.Automatic
                            Drag.source: entry
                            Drag.supportedActions: Qt.MoveAction | Qt.CopyAction
                            Drag.proposedAction: Qt.MoveAction
                            Drag.mimeData: ({ "text/uri-list": dragUrls.join("\r\n") })
                            Drag.imageSource: artwork.source
                            CrispIcon {
                                id: artwork
                                x: 8; anchors.verticalCenter: parent.verticalCenter
                                width: Math.min(36, entry.height - 12); height: width
                                retainWhileLoading: false
                                source: browser.iconForItem(entry.isDir, entry.suffix, entry.systemIconName, entry.name, entry.itemUrl, entry.mimeType)
                            }
                            GText {
                                objectName: "columnFileName"
                                typographyRole: "body"
                                anchors { left: artwork.right; leftMargin: 9; right: parent.right; rightMargin: 22; verticalCenter: parent.verticalCenter }
                                visible: !editor.visible
                                text: entry.name; baseColor: AppTheme.text
                                basePixelSize: 13; elide: Text.ElideMiddle
                            }
                            GitStatusBadge {
                                anchors { right: artwork.right; bottom: artwork.bottom }
                                status: entry.gitStatus
                                language: browser.lang.language
                            }
                            SharedFolderBadge {
                                anchors { left: artwork.left; bottom: artwork.bottom; leftMargin: -3; bottomMargin: -3 }
                                size: 15
                                folder: entry.isDir
                                path: entry.localPath
                                language: browser.lang.language
                            }
                            DropTargetBadge {
                                anchors { left: artwork.left; top: artwork.top }
                                width: 18; height: 18; radius: 6
                                visible: entry.isDir && browser.dropTargetUrl === entry.itemUrl
                            }
                            GText {
                                anchors { right: parent.right; rightMargin: 8; verticalCenter: parent.verticalCenter }
                                text: entry.isDir ? "›" : ""; baseColor: AppTheme.textMuted; basePixelSize: 20
                            }
                            GTextField {
                                id: editor
                                keepArrowKeys: true
                                anchors { left: artwork.right; leftMargin: 5; right: parent.right; rightMargin: 6; verticalCenter: parent.verticalCenter }
                                height: entry.height - 4
                                visible: column.index === navigation.activeColumn && browser.inlineRenameUrl === entry.itemUrl
                                onVisibleChanged: if (visible) Qt.callLater(function() { browser.prepareInlineRenameEditor(editor, entry.name, entry.isDir) })
                                onAccepted: browser.commitInlineRename(entry.itemUrl, text)
                                onActiveFocusChanged: if (!activeFocus && visible) Qt.callLater(function() {
                                    if (browser.inlineRenameUrl === entry.itemUrl) browser.commitInlineRename(entry.itemUrl, editor.text)
                                })
                                Keys.onEscapePressed: function(event) { browser.cancelInlineRename(); event.accepted = true }
                                Keys.onTabPressed: function(event) { browser.commitInlineRenameAndAdvance(entry.itemUrl, text, false); event.accepted = true }
                                Keys.onBacktabPressed: function(event) { browser.commitInlineRenameAndAdvance(entry.itemUrl, text, true); event.accepted = true }
                            }
                            MouseArea {
                                id: pointer
                                anchors.fill: parent
                                enabled: !editor.visible
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                acceptedButtons: Qt.LeftButton | Qt.RightButton | Qt.MiddleButton
                                onPressed: function(mouse) {
                                    if (mouse.button === Qt.MiddleButton) {
                                        if (entry.isDir) browser.requestNewTab(entry.itemUrl)
                                        return
                                    }
                                    browser.activateMillerColumn(column.index)
                                    const preserve = browser.isSelected(entry.itemUrl)
                                        && (mouse.button === Qt.RightButton || (browser.selectedCount > 1 && mouse.modifiers === Qt.NoModifier))
                                    if (!preserve) browser.selectIndex(entry.index, mouse.button === Qt.RightButton ? Qt.NoModifier : mouse.modifiers)
                                    else browser.setPrimaryFromItem(column.columnDirectory.itemAt(entry.index), entry.index)
                                    if (mouse.button === Qt.RightButton) browser.openItemContextAt(pointer, mouse)
                                    else browser.forceActiveFocus()
                                }
                                onClicked: function(mouse) {
                                    if (mouse.button === Qt.LeftButton && mouse.modifiers === Qt.NoModifier && browser.selectedCount > 1)
                                        browser.selectIndex(entry.index, Qt.NoModifier)
                                    if (mouse.button === Qt.LeftButton && mouse.modifiers === Qt.NoModifier && !entry.isDir && AppTheme.singleClickOpen)
                                        browser.openItem(entry.itemUrl, false, entry.name, entry.mimeType)
                                }
                                onDoubleClicked: function(mouse) {
                                    if (mouse.button === Qt.LeftButton && (entry.isDir || !AppTheme.singleClickOpen))
                                        browser.openItem(entry.itemUrl, entry.isDir, entry.name, entry.mimeType)
                                }
                            }
                            DragHandler {
                                id: drag
                                target: null
                                enabled: !editor.visible
                                acceptedButtons: Qt.LeftButton
                                onActiveChanged: {
                                    if (active) {
                                        browser.activateMillerColumn(column.index)
                                        if (!browser.isSelected(entry.itemUrl)) browser.selectIndex(entry.index, Qt.NoModifier)
                                        entry.dragUrls = browser.dragUrlsFor(entry.itemUrl)
                                    }
                                    entry.Drag.active = active
                                    if (!active) entry.dragUrls = []
                                }
                            }
                            DropArea {
                                anchors.fill: parent
                                enabled: entry.isDir
                                onEntered: browser.dropTargetUrl = entry.itemUrl
                                onExited: browser.resetDropTarget(entry.itemUrl)
                                onDropped: function(drop) {
                                    browser.resetDropTarget(entry.itemUrl)
                                    view.dropOn(drop, entry.itemUrl)
                                }
                            }
                        }
                        GPopupWheelScroll { anchors.fill: parent; view: entries }
                        ScrollBar.vertical: ScrollBar {
                            parent: column
                            anchors { right: parent.right; rightMargin: 3; top: heading.bottom; bottom: parent.bottom; bottomMargin: 8 }
                            width: 7
                            policy: ScrollBar.AsNeeded
                            contentItem: Rectangle { implicitWidth: 5; radius: 3; color: AppTheme.textMuted; opacity: parent.active ? 0.7 : 0 }
                            background: Item {}
                        }
                    }
                    GBusyIndicator { anchors.centerIn: entries; running: column.columnDirectory.loading && column.columnDirectory.count === 0; visible: running }
                    GText {
                        anchors.centerIn: entries; width: entries.width - 20
                        visible: !column.columnDirectory.loading && column.columnDirectory.count === 0
                        text: column.columnDirectory.errorString.length ? browser.lang.localizeMessage(column.columnDirectory.errorString)
                              : (browser.lang.language === "tr" ? "Klasör boş" : "Folder is empty")
                        baseColor: column.columnDirectory.errorString.length ? AppTheme.danger : AppTheme.textMuted
                        wrapMode: Text.Wrap; horizontalAlignment: Text.AlignHCenter; basePixelSize: 12
                    }
                    MouseArea {
                        anchors { top: parent.top; bottom: parent.bottom; right: parent.right }
                        width: 7
                        cursorShape: Qt.SizeHorCursor
                        property real startX: 0
                        property real startWidth: 0
                        onPressed: function(mouse) { startX = mapToGlobal(mouse.x, mouse.y).x; startWidth = column.width }
                        onPositionChanged: function(mouse) {
                            if (pressed) navigation.setColumnWidth(column.index, Math.round(startWidth + mapToGlobal(mouse.x, mouse.y).x - startX))
                        }
                        onReleased: navigation.setColumnWidth(column.index, column.width, true)
                    }
                }
            }
            Rectangle {
                id: preview
                objectName: "millerFilePreview"
                visible: view.previewVisible
                width: visible ? 300 : 0
                height: columnRow.height
                color: AppTheme.surface
                border.color: AppTheme.border
                ColumnLayout {
                    anchors { fill: parent; margins: 20 }
                    spacing: 16
                    Item { Layout.fillHeight: true; Layout.maximumHeight: 50 }
                    Item {
                        Layout.fillWidth: true; Layout.preferredHeight: 230
                        CrispIcon {
                            anchors.centerIn: parent; width: 100; height: 100
                            visible: !thumbnail.displayReady
                            source: view.previewVisible ? browser.iconForItem(false, browser.selectedSuffix, browser.selectedSystemIconName,
                                    browser.selectedName, browser.selectedUrl, browser.selectedMimeType) : ""
                        }
                        DeferredThumbnail {
                            id: thumbnail
                            anchors.fill: parent
                            candidateSource: view.previewVisible ? browser.thumbSource(browser.selectedLocalPath, browser.selectedSuffix,
                                               browser.selectedModified, browser.selectedSize, view.selectedItem.previewRevision,
                                               browser.selectedMimeType) : ""
                            fileIdentity: browser.selectedUrl
                            fileSuffix: browser.selectedSuffix
                            fileModified: browser.selectedModified
                            fileSize: browser.selectedSize
                            sourceSize.width: 512; sourceSize.height: 512
                            fillMode: Image.PreserveAspectFit
                            asynchronous: true
                            visible: displayReady
                        }
                    }
                    GText {
                        Layout.fillWidth: true
                        text: browser.selectedName; baseColor: AppTheme.text; basePixelSize: 16; baseFontWeight: Font.DemiBold
                        wrapMode: Text.Wrap; maximumLineCount: 4; elide: Text.ElideRight
                    }
                    GText {
                        Layout.fillWidth: true
                        text: browser.directory.formatBytes(browser.selectedSize) + "\n" + browser.selectedMimeType
                        baseColor: AppTheme.textMuted; basePixelSize: 12; wrapMode: Text.Wrap
                    }
                    GButton { text: browser.lang.language === "tr" ? "Aç" : "Open"; onClicked: browser.openSelected() }
                    Item { Layout.fillHeight: true }
                }
            }
        }
        ScrollBar.horizontal: ScrollBar {
            parent: view
            anchors { left: parent.left; right: parent.right; bottom: parent.bottom }
            height: 9
            policy: ScrollBar.AsNeeded
            contentItem: Rectangle { implicitHeight: 5; radius: 3; color: AppTheme.textMuted; opacity: parent.active ? 0.75 : 0 }
            background: Item {}
        }
    }
}
