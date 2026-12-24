import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import QtQml.Models
import Lurviko.App

Item {
    id: root
    required property var files
    required property var lang
    required property int cardSize
    required property int selectionRevision
    property var isSelected: function(url) { return false }
    property bool selectionEnabled: false
    property var groupSelected: null
    signal toggleItems(var items)
    function groupItems(key) {
        for (const group of groups) if (group.key === key) return group.items
        return []
    }
    property string inlineRenameUrl: ""
    property bool dateAscending: false
    property bool singleClickOpen: false
    property int wheelStep: AppTheme.wheelScrollStep

    signal itemPressed(int modelIndex, int modifiers)
    signal itemActivated(int modelIndex)
    signal contextRequested(var sourceItem, int modelIndex, real x, real y)
    signal renameCommit(string itemUrl, string value, bool backwards, bool advance)
    signal renameCancel()
    signal renamePrepare(var editor, string itemName, bool itemIsDir)
    signal zoomRequested(int delta)
    // Date basis of the groups ("modified", "created" or "added"); the
    // timeline asks the host to change it, which regroups the files.
    property string timelineBasis: "modified"
    property bool timelineEnabled: true
    signal timelineBasisRequested(string basis)
    property var timelineGroups: []
    property string currentGroupKey: ""

    property var groups: []
    property double wheelBurstLastMs: 0
    property int wheelBurstCount: 0
    property int wheelBurstDirection: 0
    property var rows: []
    property var modelRows: ({})
    property bool groupsDirty: true
    property int layoutColumns: 1
    property string resizeAnchorKey: ""
    property string resizeAnchorUrl: ""
    property real resizeAnchorOffset: 0
    property bool resizeAnchorPending: false

    readonly property real scaleFactor: Math.max(0.70, Math.min(2.15, cardSize / 168.0))
    readonly property real textScale: Math.max(0.96, Math.min(1.16, 1.0 + (scaleFactor - 1.0) * 0.10))
    readonly property real desiredCardWidth: Math.max(104, cardSize)
    readonly property real cellGap: Math.max(6, Math.round(8 * scaleFactor))
    readonly property int calculatedColumns: Math.max(1, Math.floor(galleryList.width / desiredCardWidth))
    readonly property real rowCardWidth: Math.max(1, (galleryList.width - (layoutColumns - 1) * cellGap) / layoutColumns)
    readonly property real rowCardHeight: Math.round(Math.max(58, Math.round(cardSize * 0.68)) + 62
        + AppTheme.fileLabelExtraHeight(Math.max(12, Math.min(15, Math.round(12 * textScale))),
                                        Math.max(9, Math.min(11, Math.round(10 * textScale)))))

    function dateKey(ms) {
        const d = new Date(Number(ms || 0))
        if (isNaN(d.getTime())) return "0000-00-00"
        const m = d.getMonth() + 1
        const day = d.getDate()
        return d.getFullYear() + "-" + (m < 10 ? "0" : "") + m + "-" + (day < 10 ? "0" : "") + day
    }

    function sameDay(a, b) {
        return a.getFullYear() === b.getFullYear()
                && a.getMonth() === b.getMonth()
                && a.getDate() === b.getDate()
    }

    function dateTitle(ms) {
        const d = new Date(Number(ms || 0))
        if (isNaN(d.getTime()))
            return lang.language === "tr" ? "Tarih bilinmiyor" : "Unknown date"
        const now = new Date()
        const yesterday = new Date(now)
        yesterday.setDate(now.getDate() - 1)
        if (sameDay(d, now))
            return lang.language === "tr" ? "Bugün" : "Today"
        if (sameDay(d, yesterday))
            return lang.language === "tr" ? "Dün" : "Yesterday"
        const dd = String(d.getDate()).padStart(2, "0")
        const mm = String(d.getMonth() + 1).padStart(2, "0")
        return dd + "." + mm + "." + d.getFullYear()
    }

    function rebuildGroups() {
        const source = files || []
        const byKey = ({})
        const result = []
        // Files cluster on few days: reuse the day key for any time inside the
        // last day seen instead of building a Date for each of 20k+ items.
        let dayStart = 0
        let dayEnd = -1
        let dayKey = ""
        for (let i = 0; i < source.length; ++i) {
            const item = source[i]
            const ms = Number(item.groupDateMs || item.modifiedMs || 0)
            if (!(ms >= dayStart && ms < dayEnd)) {
                const d = new Date(ms)
                dayKey = dateKey(ms)
                if (isNaN(d.getTime())) {
                    dayStart = 0; dayEnd = -1
                } else {
                    dayStart = new Date(d.getFullYear(), d.getMonth(), d.getDate()).getTime()
                    dayEnd = new Date(d.getFullYear(), d.getMonth(), d.getDate() + 1).getTime()
                }
            }
            const key = dayKey
            if (byKey[key] === undefined) {
                byKey[key] = result.length
                result.push({ key: key, dateMs: ms, title: dateTitle(ms), items: [], bytes: 0 })
            }
            const group = result[byKey[key]]
            group.items.push(item)
            group.bytes += Math.max(0, Number(item.size || 0))
        }
        result.sort(function(a, b) {
            const av = Number(a.dateMs || 0)
            const bv = Number(b.dateMs || 0)
            return root.dateAscending ? av - bv : bv - av
        })
        groups = result
    }

    function normalizedWheelDelta(event) {
        const angleY = event.angleDelta.y
        const pixelY = event.pixelDelta.y
        const mousePixelOnly = angleY === 0 && pixelY !== 0
                               && (event.phase === Qt.NoScrollPhase
                                   || (event.device && event.device.type === PointerDevice.Mouse))
        if (angleY !== 0 || mousePixelOnly) {
            const now = Date.now()
            const direction = (angleY !== 0 ? angleY : pixelY) > 0 ? 1 : -1
            const gap = wheelBurstLastMs > 0 ? now - wheelBurstLastMs : 9999
            if (direction !== wheelBurstDirection || gap > 300)
                wheelBurstCount = 0
            else
                wheelBurstCount = Math.min(5, wheelBurstCount + 1)
            wheelBurstLastMs = now
            wheelBurstDirection = direction
            const rawFraction = angleY !== 0 ? Math.abs(angleY) / 120.0 : Math.abs(pixelY) / 30.0
            const stepFraction = Math.max(0.125, Math.min(2.0, rawFraction))
            const acceleration = 1.0 + wheelBurstCount * 0.08
            return direction * root.wheelStep * stepFraction * acceleration
        }
        if (pixelY !== 0) {
            wheelBurstCount = 0
            wheelBurstDirection = 0
            wheelBurstLastMs = 0
            return pixelY * 2.0
        }
        return 0
    }

    function scrollFromWheel(event) {
        const view = galleryList
        const delta = normalizedWheelDelta(event)
        if (delta === 0)
            return
        const top = Number(view.originY || 0)
        const bottom = top + Math.max(0, view.contentHeight - view.height)
        const continuing = wheelScrollAnimation.running && wheelScrollAnimation.target === view
        const previousTarget = continuing ? wheelScrollAnimation.to : view.contentY
        const sameDirection = !continuing || Math.sign(previousTarget - view.contentY) === -Math.sign(delta)
        const base = sameDirection ? previousTarget : view.contentY
        const rowExtent = root.rowCardHeight
        const limit = Math.max(root.wheelStep, view.height * 1.8, rowExtent * 6)
        const destination = Math.max(top, Math.min(bottom,
                                Math.max(view.contentY - limit,
                                         Math.min(view.contentY + limit, base - delta))))
        wheelScrollAnimation.stop()
        if (Math.abs(destination - view.contentY) < 0.5)
            return
        wheelScrollAnimation.target = view
        wheelScrollAnimation.from = view.contentY
        wheelScrollAnimation.to = destination
        wheelScrollAnimation.duration = Math.min(400, Math.max(220,
                                        Math.abs(destination - view.contentY) * 0.55))
        wheelScrollAnimation.start()
    }

    NumberAnimation {
        id: wheelScrollAnimation
        objectName: "categoryGroupedWheelAnimation"
        property: "contentY"
        easing.type: Easing.OutCubic
    }


    function rebuildRows() {
        const result = []
        const itemRows = ({})
        // Header offsets in the content, for the timeline's mark positions.
        const headerOffsets = []
        let offset = 0
        for (let g = 0; g < groups.length; ++g) {
            const group = groups[g]
            headerOffsets.push(offset)
            offset += 58 + (result.length > 0 ? Math.max(0, 12 - cellGap) : 0) + cellGap
            result.push({ kind: "header", key: group.key, title: group.title, count: group.items.length })
            for (let start = 0; start < group.items.length; start += layoutColumns) {
                const items = group.items.slice(start, start + layoutColumns)
                for (let i = 0; i < items.length; ++i) itemRows[items[i].modelIndex] = result.length
                result.push({ kind: "cards", key: group.key, items: items })
                offset += rowCardHeight + cellGap
            }
        }
        const total = Math.max(1, offset)
        const marks = []
        for (let g = 0; g < groups.length; ++g)
            marks.push({ key: groups[g].key, dateMs: groups[g].dateMs, count: groups[g].items.length,
                         bytes: groups[g].bytes, position: headerOffsets[g] / total })
        timelineGroups = marks
        rows = result
        modelRows = itemRows
        currentGroupTimer.restart()
        // One insert for all new rows: thousands of single appends each made
        // the ListView process a separate insertion.
        if (rowModel.count < result.length) {
            const added = []
            for (let i = rowModel.count; i < result.length; ++i) added.push({ rowIndex: i })
            rowModel.append(added)
        }
        if (rowModel.count > result.length) rowModel.remove(result.length, rowModel.count - result.length)
    }

    function prepareForResize() {
        if (resizeAnchorPending) return
        wheelScrollAnimation.stop()
        galleryList.cancelFlick()
        galleryList.forceLayout()
        let index = galleryList.indexAt(2, galleryList.contentY + 2)
        if (index < 0) index = galleryList.indexAt(2, galleryList.contentY + Math.min(24, galleryList.height / 2))
        if (index < 0 || index >= rows.length) return
        const row = rows[index]
        const item = galleryList.itemAtIndex(index)
        resizeAnchorKey = row.key
        resizeAnchorUrl = row.kind === "cards" ? String(row.items[0].itemUrl || "") : ""
        resizeAnchorOffset = item ? galleryList.contentY - item.y : 0
        resizeAnchorPending = true
    }

    function restoreResizeAnchor() {
        let index = -1
        for (let i = 0; i < rows.length; ++i) {
            const row = rows[i]
            if (!resizeAnchorUrl && row.kind === "header" && row.key === resizeAnchorKey) index = i
            if (resizeAnchorUrl && row.kind === "cards") {
                for (let j = 0; j < row.items.length; ++j)
                    if (String(row.items[j].itemUrl || "") === resizeAnchorUrl) index = i
            }
            if (index >= 0) break
        }
        if (index < 0) return
        galleryList.positionViewAtIndex(index, ListView.Beginning)
        galleryList.forceLayout()
        const item = galleryList.itemAtIndex(index)
        if (item) {
            const top = galleryList.originY
            const bottom = top + Math.max(0, galleryList.contentHeight - galleryList.height)
            galleryList.contentY = Math.max(top, Math.min(bottom, item.y + resizeAnchorOffset))
        }
    }

    // Timeline: jump to a date group without filtering anything.
    function scrollToGroup(key) {
        rowRebuildTimer.stop()
        updateRows()
        for (let i = 0; i < rows.length; ++i) {
            if (rows[i].kind === "header" && rows[i].key === key) {
                wheelScrollAnimation.stop()
                galleryList.cancelFlick()
                galleryList.positionViewAtIndex(i, ListView.Beginning)
                currentGroupKey = key
                return
            }
        }
    }

    function updateCurrentGroup() {
        let index = galleryList.indexAt(4, galleryList.contentY + 4)
        if (index < 0)
            index = galleryList.indexAt(4, galleryList.contentY + Math.min(40, galleryList.height / 2))
        const row = index >= 0 && index < rows.length ? rows[index] : (rows.length ? rows[0] : null)
        currentGroupKey = row ? String(row.key) : ""
    }

    function positionModelIndex(index, mode) {
        rowRebuildTimer.stop()
        updateRows()
        const row = modelRows[index]
        if (row !== undefined) galleryList.positionViewAtIndex(row, mode)
    }

    function updateRows() {
        const columnsChanged = layoutColumns !== calculatedColumns
        layoutColumns = calculatedColumns
        if (groupsDirty) rebuildGroups()
        if (groupsDirty || columnsChanged) rebuildRows()
        groupsDirty = false
        galleryList.forceLayout()
        if (resizeAnchorPending) restoreResizeAnchor()
        resizeAnchorPending = false
    }

    onFilesChanged: { groupsDirty = true; rowRebuildTimer.restart() }
    onDateAscendingChanged: { groupsDirty = true; rowRebuildTimer.restart() }
    onCalculatedColumnsChanged: rowRebuildTimer.restart()
    onCardSizeChanged: rowRebuildTimer.restart()
    onVisibleChanged: if (!visible) wheelScrollAnimation.stop()
    Component.onCompleted: rowRebuildTimer.restart()

    ListModel { id: rowModel }
    Timer { id: rowRebuildTimer; interval: 0; onTriggered: root.updateRows() }
    Timer { id: currentGroupTimer; interval: 60; onTriggered: root.updateCurrentGroup() }

    ListView {
        id: galleryList
        objectName: "categoryGroupedList"
        anchors.fill: parent
        // Cards, scrollbar, then the timeline panel.
        anchors.rightMargin: timeline.visible ? timeline.gutterWidth + 8 + 12 : 12
        clip: true
        spacing: root.cellGap
        model: rowModel
        cacheBuffer: Math.max(0, Math.min(400, height * 0.5))
        reuseItems: true
        boundsBehavior: Flickable.StopAtBounds
        onDraggingChanged: if (dragging) wheelScrollAnimation.stop()
        onContentYChanged: currentGroupTimer.restart()

        WheelHandler {
            target: null
            blocking: true
            acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
            acceptedModifiers: Qt.ControlModifier
            onWheel: function(event) {
                const dy = event.angleDelta.y !== 0 ? event.angleDelta.y : event.pixelDelta.y
                if (dy !== 0) root.zoomRequested(dy > 0 ? 8 : -8)
                event.accepted = true
            }
        }
        WheelHandler {
            target: null
            blocking: true
            acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
            acceptedModifiers: Qt.NoModifier
            onWheel: function(event) { root.scrollFromWheel(event); event.accepted = true }
        }

        delegate: Item {
            id: rowDelegate
            required property int rowIndex
            readonly property var rowData: root.rows[rowIndex] || null
            width: galleryList.width
            height: !rowData ? 0 : (rowData.kind === "header" ? 58 + (rowIndex > 0 ? Math.max(0, 12 - root.cellGap) : 0) : root.rowCardHeight)
            CategoryDateHeader {
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                anchors.bottomMargin: 6
                visible: rowDelegate.rowData !== null && rowDelegate.rowData.kind === "header"
                title: rowDelegate.rowData && rowDelegate.rowData.kind === "header" ? rowDelegate.rowData.title : ""
                count: rowDelegate.rowData && rowDelegate.rowData.kind === "header" ? Number(rowDelegate.rowData.count || 0) : 0
                lang: root.lang
                textScale: root.textScale
                selectionEnabled: root.selectionEnabled
                allSelected: {
                    const revision = root.selectionRevision
                    const row = rowDelegate.rowData
                    return row && row.kind === "header" && typeof root.groupSelected === "function"
                           ? !!root.groupSelected(root.groupItems(row.key)) : false
                }
                onToggleSelection: {
                    const row = rowDelegate.rowData
                    if (row && row.kind === "header") root.toggleItems(root.groupItems(row.key))
                }
            }
            Row {
                width: parent.width
                height: parent.height
                spacing: root.cellGap
                Repeater {
                    model: rowDelegate.rowData && rowDelegate.rowData.kind === "cards" ? rowDelegate.rowData.items : []
                    delegate: Item {
                        id: cell
                        objectName: "categoryGroupedCard"
                        required property var modelData
                        opacity: AppTheme.itemIsHidden(modelData.name, modelData.itemUrl, modelData.hidden)
                            ? AppTheme.hiddenItemOpacity : 1.0
                        readonly property bool selected: {
                            const revision = root.selectionRevision
                            return root.isSelected ? root.isSelected(String(modelData.itemUrl || "")) : false
                        }
                        readonly property real iconExtent: Math.max(58, Math.round(root.cardSize * 0.68))
                        width: root.rowCardWidth
                        height: root.rowCardHeight

                        Rectangle {
                            anchors.fill: parent
                            anchors.leftMargin: 7
                            anchors.rightMargin: 7
                            anchors.topMargin: 3
                            anchors.bottomMargin: 7
                            radius: 12
                            visible: cell.selected
                            color: AppTheme.accentSoft
                            border.width: 1
                            border.color: AppTheme.accent
                        }

                        GCheckBox {
                            objectName: "categoryItemSelectionCheck"
                            width: 30; height: 30
                            visible: root.selectionEnabled
                            anchors { top: parent.top; left: parent.left; margins: 5 }
                            z: 5
                            checked: parent.selected
                            onClicked: function() { root.toggleItems([this.parent.modelData]) }
                        }

                        ColumnLayout {
                            z: root.inlineRenameUrl === String(cell.modelData.itemUrl || "") ? 1 : 0
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.top: parent.top
                            anchors.leftMargin: 7
                            anchors.rightMargin: 7
                            anchors.topMargin: 7
                            height: implicitHeight
                            spacing: 4

                            Item {
                                Layout.alignment: Qt.AlignHCenter
                                Layout.preferredWidth: Math.min(cell.iconExtent, Math.max(36, cell.width - 20))
                                Layout.preferredHeight: Layout.preferredWidth

                                CrispIcon {
                                    retainWhileLoading: false
                                    anchors.fill: parent
                                    source: AppTheme.systemIconAtSize(String(cell.modelData.iconSource || ""), width)
                                    visible: !cell.modelData.thumbnailSource || preview.status !== Image.Ready
                                }

                                // These categories contain documents, audio,
                                // archives and apps. They need no video-settle
                                // timers; a stable image size shares the cache
                                // across resizing and row reuse.
                                Image {
                                    id: preview
                                    anchors.fill: parent
                                    sourceSize.width: 512
                                    sourceSize.height: 512
                                    source: String(cell.modelData.thumbnailSource || "")
                                    asynchronous: true
                                    cache: true
                                    fillMode: Image.PreserveAspectFit
                                    visible: source.toString().length > 0 && status === Image.Ready
                                }
                            }

                            Item {
                                Layout.fillWidth: true
                                Layout.preferredHeight: root.inlineRenameUrl === String(cell.modelData.itemUrl || "") ? 26
                                    : Math.max(22, groupedNameLabel.implicitHeight)

                                GText {
                                    id: groupedNameLabel
                                    typographyRole: "body"
                                    anchors.fill: parent
                                    visible: root.inlineRenameUrl !== String(cell.modelData.itemUrl || "")
                                    text: String(cell.modelData.name || "")
                                    horizontalAlignment: Text.AlignHCenter
                                    verticalAlignment: Text.AlignVCenter
                                    wrapMode: Text.Wrap
                                    maximumLineCount: AppTheme.fileTitleLines
                                    elide: Text.ElideRight
                                    baseColor: AppTheme.text
                                    basePixelSize: Math.max(12, Math.min(15, Math.round(12 * root.textScale)))
                                    baseBold: !!cell.modelData.isDir
                                }

                                GTextField {
                                    id: renameField
                                    objectName: "categoryGroupedRenameField"
                                    keepArrowKeys: true
                                    text: String(cell.modelData.name || "")
                                    anchors.fill: parent
                                    visible: root.inlineRenameUrl === String(cell.modelData.itemUrl || "")
                                    selectByMouse: true
                                    HoverHandler { cursorShape: Qt.IBeamCursor }
                                    // Centred text that overflows scrolls out of view while deleting.
                                    horizontalAlignment: contentWidth > width - leftPadding - rightPadding
                                                         ? TextInput.AlignLeft : TextInput.AlignHCenter
                                    basePixelSize: Math.max(12, Math.min(15, Math.round(12 * root.textScale)))
                                    leftPadding: 7
                                    rightPadding: 7
                                    topPadding: 1
                                    bottomPadding: 1
                                    function prepareEditor() {
                                        if (!visible)
                                            return
                                        root.renamePrepare(renameField, String(cell.modelData.name || ""), !!cell.modelData.isDir)
                                        if (!activeFocus) {
                                            forceActiveFocus()
                                            selectAll()
                                        }
                                    }
                                    onVisibleChanged: {
                                        if (visible)
                                            Qt.callLater(renameField.prepareEditor)
                                    }
                                    Component.onCompleted: {
                                        if (visible)
                                            Qt.callLater(renameField.prepareEditor)
                                    }
                                    onAccepted: root.renameCommit(String(cell.modelData.itemUrl || ""), text, false, false)
                                    Keys.onPressed: function(event) {
                                        if (event.key === Qt.Key_Tab || event.key === Qt.Key_Backtab) {
                                            root.renameCommit(String(cell.modelData.itemUrl || ""), text,
                                                              event.key === Qt.Key_Backtab || (event.modifiers & Qt.ShiftModifier), true)
                                            event.accepted = true
                                        } else if (event.key === Qt.Key_Escape) {
                                            root.renameCancel()
                                            event.accepted = true
                                        }
                                    }
                                    background: Rectangle {
                                        radius: 7
                                        color: AppTheme.surface
                                        border.width: 2
                                        border.color: AppTheme.accent
                                    }
                                }
                            }

                            GText {
                                Layout.fillWidth: true
                                text: String(cell.modelData.metaText || "")
                                horizontalAlignment: Text.AlignHCenter
                                wrapMode: Text.Wrap
                                maximumLineCount: AppTheme.fileSubtitleLines
                                elide: Text.ElideRight
                                baseColor: AppTheme.textFaint
                                basePixelSize: Math.max(9, Math.min(11, Math.round(10 * root.textScale)))
                            }
                        }

                        MouseArea {
                            id: cellMouse
                            anchors.fill: parent
                            enabled: root.inlineRenameUrl !== String(cell.modelData.itemUrl || "")
                            hoverEnabled: true
                            acceptedButtons: Qt.LeftButton | Qt.RightButton

                            function isContentHit(mouseX) {
                                const hitWidth = Math.min(cell.width - 10, Math.max(84, cell.iconExtent + 42))
                                const leftEdge = (cell.width - hitWidth) / 2
                                return mouseX >= leftEdge && mouseX <= leftEdge + hitWidth
                            }

                            cursorShape: isContentHit(mouseX) ? Qt.PointingHandCursor : Qt.ArrowCursor

                            onPressed: function(mouse) {
                                if (!isContentHit(mouse.x)) {
                                    mouse.accepted = false
                                    return
                                }
                                if (mouse.button === Qt.RightButton) {
                                    root.contextRequested(cellMouse, Number(cell.modelData.modelIndex), mouse.x, mouse.y)
                                } else {
                                    root.itemPressed(Number(cell.modelData.modelIndex), mouse.modifiers)
                                }
                            }
                            onClicked: function(mouse) {
                                if (root.singleClickOpen && mouse.button === Qt.LeftButton
                                        && !(mouse.modifiers & (Qt.ControlModifier | Qt.ShiftModifier)) && isContentHit(mouse.x))
                                    root.itemActivated(Number(cell.modelData.modelIndex))
                            }
                            onDoubleClicked: function(mouse) {
                                if (!root.singleClickOpen && mouse.button === Qt.LeftButton && isContentHit(mouse.x))
                                    root.itemActivated(Number(cell.modelData.modelIndex))
                            }
                        }
                    }
                }
            }
        }
        ScrollBar.vertical: ScrollBar {
            id: scrollBar
            parent: root
            anchors.top: parent.top
            anchors.bottom: parent.bottom
            anchors.right: parent.right
            anchors.rightMargin: timeline.visible ? timeline.gutterWidth + 8 : 0
            width: 10
            policy: ScrollBar.AsNeeded
            active: pressed || hovered || galleryList.moving || wheelScrollAnimation.running
            onPressedChanged: if (pressed) wheelScrollAnimation.stop()
            contentItem: Rectangle {
                implicitWidth: 6
                radius: 3
                color: scrollBar.pressed ? AppTheme.accent : AppTheme.textMuted
                opacity: scrollBar.active ? 0.82 : 0.0
                Behavior on opacity { NumberAnimation { duration: 180 } }
            }
            background: Item {}
        }
    }

    // Timeline panel right of the scrollbar.
    CategoryTimeline {
        id: timeline
        anchors.top: galleryList.top
        anchors.bottom: galleryList.bottom
        anchors.right: parent.right
        z: 4
        hostWidth: root.width
        visible: root.timelineEnabled && AppTheme.categoryTimelineVisible && periods.length > 1
        groups: root.timelineEnabled ? root.timelineGroups : []
        currentKey: root.currentGroupKey
        basis: root.timelineBasis
        lang: root.lang
        onPeriodActivated: function(groupKey) { root.scrollToGroup(groupKey) }
        onBasisRequested: function(value) { root.timelineBasisRequested(value) }
    }
}
