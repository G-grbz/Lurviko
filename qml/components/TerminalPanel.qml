import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Lurviko.App
import Lurviko.Backend

// Embedded terminal docked under the file views (F4): tabs, nested splits,
// search and settings. Shells keep running while the panel is hidden; the
// layout and directories can be restored after a restart.
Rectangle {
    id: panel
    objectName: "terminalPanel"

    property var lang
    property string location: ""          // local path of the active file view, "" elsewhere
    property string firstDirectory: ""    // first tab's folder when not restoring ("" = location)
    property var passthroughShortcuts: []
    readonly property bool tr: !!lang && lang.language === "tr"

    // tabs: [{ root: tree, active: TerminalView }], tree = { term } | { split: "h"|"v", a, b }
    property var tabs: []
    property int currentTab: 0
    property var activeTerminal: null
    readonly property bool hasSessions: tabs.length > 0
    readonly property bool terminalFocused: !!activeTerminal && activeTerminal.activeFocus
    property int splitCount: 1
    property int layoutRevision: 0        // bumps on every structural change of the tabs
    // Each tab's main terminal: the first one, which always stays the first
    // leaf of its split tree. Only it takes part in folder and tab sync;
    // splits opened next to it are free to wander.
    readonly property var primaryTerminal: {
        layoutRevision
        return primaryOf(tabs[currentTab])
    }
    // Distance that keeps a square terminal inside the rounded corners:
    // r * (1 - 1/sqrt(2)) plus the border.
    readonly property int cornerInset: Math.ceil(radius * 0.3) + 1
    property bool searchOpen: false
    // Programs running in the foreground of a shell. Follows each shell's
    // idle state, so it updates when a program starts or ends.
    readonly property var runningPrograms: {
        layoutRevision
        const terms = allTerminals()
        const names = []
        for (let i = 0; i < terms.length; ++i) {
            if (!terms[i].running || terms[i].shellIdle) continue
            const name = terms[i].foregroundProgram()
            if (name.length) names.push(name)
        }
        return names
    }
    readonly property bool busy: runningPrograms.length > 0

    signal closeRequested()               // the last shell is gone
    signal hideRequested()                // header button: put the panel away
    signal navigateRequested(string path)
    signal externalRequested(string path)
    signal toastRequested(string message)
    // Tab sync: the file view should show (or open) a tab for this folder.
    signal tabFolderRequested(string path)

    function t(trText, enText) { return tr ? trText : enText }

    component HeaderButton: GToolButton {
        property string iconName
        property string tip
        implicitWidth: 28; implicitHeight: 28
        quiet: !checked
        icon.source: AppTheme.icon(iconName)
        icon.width: 16; icon.height: 16
        Accessible.name: tip
        GToolTip { text: parent.tip }
    }

    // --- preferences --------------------------------------------------------------
    // Owned by BrowsePage so every panel instance reads the same, current
    // values: fontFamily, fontSize, backgroundOpacity, scheme, scrollback,
    // shell, syncMode, restoreSession, confirmClose and session.
    property var prefs

    readonly property var schemes: [
        { id: "auto", name: t("Lurviko teması", "Lurviko theme") },
        { id: "solarized-dark", name: "Solarized Dark", bg: "#002b36", fg: "#839496",
          ansi: ["#073642", "#dc322f", "#859900", "#b58900", "#268bd2", "#d33682", "#2aa198", "#eee8d5",
                 "#002b36", "#cb4b16", "#586e75", "#657b83", "#839496", "#6c71c4", "#93a1a1", "#fdf6e3"] },
        { id: "solarized-light", name: "Solarized Light", bg: "#fdf6e3", fg: "#657b83",
          ansi: ["#073642", "#dc322f", "#859900", "#b58900", "#268bd2", "#d33682", "#2aa198", "#eee8d5",
                 "#002b36", "#cb4b16", "#586e75", "#657b83", "#839496", "#6c71c4", "#93a1a1", "#fdf6e3"] },
        { id: "dracula", name: "Dracula", bg: "#282a36", fg: "#f8f8f2",
          ansi: ["#21222c", "#ff5555", "#50fa7b", "#f1fa8c", "#bd93f9", "#ff79c6", "#8be9fd", "#f8f8f2",
                 "#6272a4", "#ff6e6e", "#69ff94", "#ffffa5", "#d6acff", "#ff92df", "#a4ffff", "#ffffff"] },
        { id: "nord", name: "Nord", bg: "#2e3440", fg: "#d8dee9",
          ansi: ["#3b4252", "#bf616a", "#a3be8c", "#ebcb8b", "#81a1c1", "#b48ead", "#88c0d0", "#e5e9f0",
                 "#4c566a", "#bf616a", "#a3be8c", "#ebcb8b", "#81a1c1", "#b48ead", "#8fbcbb", "#eceff4"] },
        { id: "gruvbox-dark", name: "Gruvbox Dark", bg: "#282828", fg: "#ebdbb2",
          ansi: ["#282828", "#cc241d", "#98971a", "#d79921", "#458588", "#b16286", "#689d6a", "#a89984",
                 "#928374", "#fb4934", "#b8bb26", "#fabd2f", "#83a598", "#d3869b", "#8ec07c", "#ebdbb2"] }
    ]
    readonly property var scheme: {
        for (let i = 0; i < schemes.length; ++i)
            if (schemes[i].id === prefs.scheme) return schemes[i]
        return schemes[0]
    }
    readonly property color terminalBackground: scheme.bg ? scheme.bg : AppTheme.surfaceSunken
    readonly property color terminalForeground: scheme.fg ? scheme.fg : AppTheme.text

    // Shortcuts of the "terminal" group, handed to every TerminalView.
    readonly property var terminalShortcuts: {
        const bindings = KeyboardShortcuts.bindings
        const map = {}
        const catalog = KeyboardShortcuts.catalog
        for (let i = 0; i < catalog.length; ++i)
            if (catalog[i].scope === "terminal")
                map[catalog[i].id] = bindings[catalog[i].id] || []
        return map
    }
    function shortcutText(action) {
        const sequences = KeyboardShortcuts.bindings[action] || []
        return sequences.length ? KeyboardShortcuts.displaySequence(sequences[0]) : ""
    }
    function withShortcut(label, action) {
        const keys = shortcutText(action)
        return keys.length ? label + "  (" + keys + ")" : label
    }

    // --- terminal objects -----------------------------------------------------------
    // Parks terminals of hidden tabs and during re-layout. It has the size of
    // the visible area so parked shells start (and report their folder)
    // without waiting for their tab to be shown.
    Item {
        id: pool
        visible: false
        width: contentArea.width
        height: contentArea.height
    }

    Component {
        id: terminalComponent
        TerminalView {
            id: term
            objectName: "terminalView"
            visible: true
            passthroughShortcuts: panel.passthroughShortcuts
            actionShortcuts: panel.terminalShortcuts
            padding: 6
            backgroundColor: panel.terminalBackground
            foregroundColor: panel.terminalForeground
            cursorColor: AppTheme.accent
            selectionColor: Qt.rgba(AppTheme.accent.r, AppTheme.accent.g, AppTheme.accent.b, AppTheme.dark ? 0.42 : 0.30)
            backgroundOpacity: prefs.backgroundOpacity
            ansiPalette: panel.scheme.ansi ? panel.scheme.ansi : []
            scrollbackLines: prefs.scrollback
            shellProgram: prefs.shell
            font.family: prefs.fontFamily.length ? prefs.fontFamily : TerminalSupport.defaultMonospaceFamily
            font.pointSize: prefs.fontSize

            onActiveFocusChanged: {
                if (activeFocus) {
                    panel.setActive(term)
                } else if (keepFocus.running && panel.activeTerminal === term) {
                    Qt.callLater(panel.focusTerminal)
                }
            }
            onCurrentDirectoryChanged: panel.terminalDirectoryChanged(term)
            onFinished: panel.closeTerminal(term, true)
            onActionTriggered: function(action) { panel.runAction(action, term) }
            onContextMenuRequested: function(x, y) {
                panel.setActive(term)
                contextMenu.link = term.linkAt(x, y)
                contextMenu.popup(term, x, y)
            }
            onTitleChanged: panel.tabsChanged()
        }
    }

    function createTerminal(directory) {
        return terminalComponent.createObject(pool, {
            initialDirectory: directory || "",
            width: Math.max(200, contentArea.width - 2 * cornerInset),
            height: Math.max(80, contentArea.height - cornerInset)
        })
    }

    // --- tree helpers -----------------------------------------------------------------
    function leaves(tree, out) {
        if (!tree) return out
        if (tree.term) out.push(tree.term)
        else { leaves(tree.a, out); leaves(tree.b, out) }
        return out
    }
    function allTerminals() {
        const out = []
        for (let i = 0; i < tabs.length; ++i) leaves(tabs[i].root, out)
        return out
    }
    function primaryOf(tab) {
        return tab ? leaves(tab.root, [])[0] || null : null
    }
    function tabIndexOf(term) {
        for (let i = 0; i < tabs.length; ++i)
            if (leaves(tabs[i].root, []).indexOf(term) >= 0) return i
        return -1
    }
    function replaceLeaf(tree, term, replacement) {
        if (!tree) return tree
        if (tree.term) return tree.term === term ? replacement : tree
        return { split: tree.split, a: replaceLeaf(tree.a, term, replacement), b: replaceLeaf(tree.b, term, replacement) }
    }
    function removeLeaf(tree, term) {
        if (!tree) return null
        if (tree.term) return tree.term === term ? null : tree
        const a = removeLeaf(tree.a, term)
        const b = removeLeaf(tree.b, term)
        if (!a) return b
        if (!b) return a
        return { split: tree.split, a: a, b: b }
    }

    // Re-parents every terminal to the pool before the visible tree is
    // rebuilt, so no TerminalView is destroyed with its old host.
    function park(term) {
        // A re-attached item that still carries `focus` would reclaim the
        // keyboard from the terminal that should have it.
        term.focus = false
        term.anchors.fill = undefined
        term.parent = pool
    }

    function relayout() {
        const terms = allTerminals()
        for (let i = 0; i < terms.length; ++i) park(terms[i])
        ++layoutRevision
        contentNode.tree = null
        const tab = tabs[currentTab]
        panel.splitCount = tab ? leaves(tab.root, []).length : 0
        contentNode.tree = tab ? tab.root : null
        saveSession.restart()
    }

    function setActive(term) {
        const index = tabIndexOf(term)
        if (index < 0) return
        tabs[index].active = term
        if (index === currentTab) activeTerminal = term
    }

    function focusTerminal() {
        if (activeTerminal) activeTerminal.forceActiveFocus(Qt.ShortcutFocusReason)
    }

    // Opening the panel hands it the keyboard; a file view that finishes
    // loading a moment later must not take it back.
    function claimFocus() {
        keepFocus.restart()
        Qt.callLater(focusTerminal)
        focusRetry.restart()
    }
    // Popups and views hand focus back asynchronously; try once more.
    Timer {
        id: focusRetry
        interval: 120
        onTriggered: if (!panel.terminalFocused && panel.visible) panel.focusTerminal()
    }

    // --- tabs & splits -------------------------------------------------------------------
    function startDirectory() {
        if (location.length) return location
        return activeTerminal ? activeTerminal.currentDirectory : ""
    }

    function newTab(directory) {
        const term = createTerminal(directory !== undefined ? directory : startDirectory())
        const list = tabs.slice()
        list.push({ root: { term: term }, active: term })
        tabs = list
        selectTab(list.length - 1)
    }

    function selectTab(index) {
        if (index < 0 || index >= tabs.length) return
        currentTab = index
        activeTerminal = tabs[index].active
        relayout()
        Qt.callLater(focusTerminal)
        if (tabSyncActive && !syncingTabs) {
            const folder = terminalFolder(primaryOf(tabs[index]))
            if (folder.length) panel.tabFolderRequested(folder)
        }
    }

    function split(orientation) {
        if (!activeTerminal) return newTab()
        const term = createTerminal(activeTerminal.currentDirectory || startDirectory())
        const tab = tabs[currentTab]
        tab.root = replaceLeaf(tab.root, activeTerminal, { split: orientation, a: { term: activeTerminal }, b: { term: term } })
        tab.active = term
        activeTerminal = term
        relayout()
        Qt.callLater(focusTerminal)
    }

    function focusSibling(step) {
        const terms = leaves(tabs[currentTab] ? tabs[currentTab].root : null, [])
        if (terms.length < 2) return
        const index = terms.indexOf(activeTerminal)
        const next = terms[(index + step + terms.length) % terms.length]
        setActive(next)
        focusTerminal()
    }

    // Closes one terminal; asks first when a program is still running.
    function closeTerminal(term, force) {
        if (!term) return
        const program = force ? "" : term.foregroundProgram()
        if (program.length && prefs.confirmClose) {
            confirmDialog.ask(t("\"" + program + "\" hâlâ çalışıyor. Terminal kapatılsın mı?",
                                "\"" + program + "\" is still running. Close the terminal?"),
                              function() { panel.closeTerminal(term, true) })
            return
        }
        const index = tabIndexOf(term)
        if (index < 0) return
        const tab = tabs[index]
        const remaining = removeLeaf(tab.root, term)
        const list = tabs.slice()
        if (remaining) {
            tab.root = remaining
            if (tab.active === term) tab.active = leaves(remaining, [])[0]
        } else {
            list.splice(index, 1)
        }
        park(term)
        tabs = list
        if (!list.length) {
            activeTerminal = null
            currentTab = 0
            contentNode.tree = null
            term.destroy()
            saveSession.stop()
            prefs.session = ""        // the user ended the last shell on purpose
            panel.closeRequested()
            return
        }
        if (!remaining && index < currentTab)
            currentTab = currentTab - 1
        currentTab = Math.min(currentTab, list.length - 1)
        activeTerminal = tabs[currentTab].active
        relayout()
        term.destroy()
        claimFocus()
    }

    function foregroundPrograms(terms) {
        return terms.map(function(term) { return term.foregroundProgram() }).filter(function(name) { return name.length })
    }

    function closeTab(index) {
        const terms = leaves(tabs[index].root, [])
        const busy = foregroundPrograms(terms)
        const doClose = function() {
            for (let i = 0; i < terms.length; ++i) panel.closeTerminal(terms[i], true)
        }
        if (busy.length && prefs.confirmClose)
            confirmDialog.ask(t("Bu sekmede çalışan programlar var (" + busy.join(", ") + "). Sekme kapatılsın mı?",
                                "Programs are running in this tab (" + busy.join(", ") + "). Close the tab?"), doClose)
        else
            doClose()
    }

    function tabTitle(tab) {
        const term = primaryOf(tab)
        if (!term) return "Terminal"
        const dir = term.currentDirectory || term.initialDirectory
        if (!dir.length) return "Terminal"
        return dir === "/" ? "/" : dir.substring(dir.lastIndexOf("/") + 1)
    }

    // --- actions -----------------------------------------------------------------------------
    function runAction(action, term) {
        if (term) setActive(term)
        switch (action) {
        case "terminal_search": openSearch(); break
        case "terminal_new_tab": newTab(); break
        case "terminal_close": closeTerminal(activeTerminal, false); break
        case "terminal_next_tab": selectTab((currentTab + 1) % tabs.length); break
        case "terminal_previous_tab": selectTab((currentTab - 1 + tabs.length) % tabs.length); break
        case "terminal_split_right": split("h"); break
        case "terminal_split_down": split("v"); break
        case "terminal_focus_next": focusSibling(1); break
        case "terminal_focus_previous": focusSibling(-1); break
        case "terminal_zoom_in": prefs.fontSize = Math.min(32, prefs.fontSize + 1); break
        case "terminal_zoom_out": prefs.fontSize = Math.max(6, prefs.fontSize - 1); break
        case "terminal_zoom_reset": prefs.fontSize = 10; break
        case "terminal_clear": if (activeTerminal) activeTerminal.clearScrollback(); break
        case "terminal_external": openExternal(); break
        case "terminal_copy": if (activeTerminal) activeTerminal.copy(); break
        case "terminal_paste": if (activeTerminal) activeTerminal.paste(); break
        case "terminal_select_all": if (activeTerminal) activeTerminal.selectAll(); break
        }
    }

    function openExternal() {
        const dir = activeTerminal ? activeTerminal.currentDirectory : location
        if (dir.length) panel.externalRequested(dir)
    }

    function openSearch() {
        searchOpen = true
        searchField.forceActiveFocus()
        searchField.selectAll()
        if (searchField.text.length && activeTerminal) activeTerminal.search(searchField.text)
    }
    function closeSearch() {
        searchOpen = false
        if (activeTerminal) activeTerminal.clearSearch()
        focusTerminal()
    }

    // --- tab sync ----------------------------------------------------------------------------
    // Optional on top of folder sync: switching terminal tabs switches the
    // file view to the tab showing that folder (opening one if needed), and
    // in two-way mode switching file tabs selects or opens the matching
    // terminal tab.
    readonly property bool tabSyncAvailable: syncToView
    readonly property bool tabSyncActive: tabSyncAvailable && !!prefs && prefs.syncTabs
    property bool syncingTabs: false

    function terminalFolder(term) {
        return term ? (term.currentDirectory || term.initialDirectory) : ""
    }

    function showTerminalTabFor(location) {
        if (!tabSyncActive || prefs.syncMode !== "both" || !location.startsWith("/")) return
        if (terminalFolder(primaryTerminal) === location) return
        syncingTabs = true
        let found = -1
        for (let i = 0; i < tabs.length; ++i)
            if (terminalFolder(primaryOf(tabs[i])) === location) { found = i; break }
        if (found >= 0) selectTab(found)
        else newTab(location)
        syncingTabs = false
    }

    // --- shell change -------------------------------------------------------------------------
    // A new shell replaces every idle terminal right away, in its current
    // folder. Terminals running a program keep going; they switch on restart.
    function applyShell() {
        const terms = allTerminals()
        let busy = 0
        for (let i = 0; i < terms.length; ++i) {
            const term = terms[i]
            if (term.foregroundProgram().length) {
                ++busy
                continue
            }
            if (term.currentDirectory.length)
                term.initialDirectory = term.currentDirectory
            term.restart()
        }
        if (busy)
            panel.toastRequested(t(busy + " terminalde program çalıştığı için kabuk, yeniden başlatıldıklarında değişecek.",
                                   "The shell changes in " + busy + " busy terminal(s) when they are restarted."))
        Qt.callLater(focusTerminal)
    }
    Connections {
        target: panel.prefs
        // After the terminals' own shellProgram bindings have updated.
        function onShellChanged() { Qt.callLater(panel.applyShell) }
    }

    // --- directory sync ---------------------------------------------------------------------
    readonly property bool syncToTerminal: prefs.syncMode === "both" || prefs.syncMode === "toTerminal"
    readonly property bool syncToView: prefs.syncMode === "both" || prefs.syncMode === "toView"

    // View -> terminal. Deferred: the shell's new folder flows back to the
    // view, which must not happen while `location` itself is being updated.
    function syncLocationToTerminal() {
        const primary = primaryTerminal
        if (syncToTerminal && location.length && primary && primary.running)
            primary.changeDirectory(location)
    }
    onLocationChanged: Qt.callLater(syncLocationToTerminal)

    // Terminal -> view. The file view focuses itself when a navigation
    // finishes; a `cd` typed in the shell must not take the keyboard away.
    function terminalDirectoryChanged(term) {
        saveSession.restart()
        tabsChanged()
        if (!syncToView || term !== primaryTerminal) return
        const dir = term.currentDirectory
        if (!dir.length || dir === location) return
        if (term.activeFocus) keepFocus.restart()
        panel.navigateRequested(dir)
    }
    Timer { id: keepFocus; interval: 1500 }

    // --- session -----------------------------------------------------------------------------
    function serialize(tree) {
        if (!tree) return null
        if (tree.term) return { dir: tree.term.currentDirectory || tree.term.initialDirectory }
        return { split: tree.split, a: serialize(tree.a), b: serialize(tree.b) }
    }
    function deserialize(data) {
        if (!data) return null
        if (data.split) {
            const a = deserialize(data.a), b = deserialize(data.b)
            if (!a) return b
            if (!b) return a
            return { split: data.split, a: a, b: b }
        }
        return { term: createTerminal(data.dir || "") }
    }
    function saveSessionNow() {
        if (!prefs) return
        const data = { current: currentTab, tabs: tabs.map(function(tab) { return panel.serialize(tab.root) }) }
        prefs.session = tabs.length ? JSON.stringify(data) : ""
    }
    Timer {
        id: saveSession
        interval: 600
        onTriggered: panel.saveSessionNow()
    }
    Component.onDestruction: if (saveSession.running) saveSessionNow()

    function initialize() {
        if (tabs.length) return
        let restored = []
        let current = 0
        if (prefs.restoreSession && prefs.session.length) {
            try {
                const data = JSON.parse(prefs.session)
                for (let i = 0; i < (data.tabs || []).length; ++i) {
                    const root = deserialize(data.tabs[i])
                    if (root) restored.push({ root: root, active: leaves(root, [])[0] })
                }
                current = Math.max(0, Math.min(data.current || 0, restored.length - 1))
            } catch (error) {
                restored = []
            }
        }
        if (restored.length) {
            tabs = restored
            syncingTabs = true     // reopening the panel must not move the file view
            selectTab(current)
            syncingTabs = false
        } else {
            newTab(firstDirectory.length ? firstDirectory : location)
        }
    }

    // "Open in Terminal" from a context menu: reuse a terminal already in
    // that folder, otherwise open a new tab there.
    function openInDirectory(dir) {
        // A shell that has not started yet only knows its initial folder.
        const current = activeTerminal ? (activeTerminal.currentDirectory || activeTerminal.initialDirectory) : ""
        if (current === dir) {
            claimFocus()
            return
        }
        newTab(dir)
        claimFocus()
    }

    Component.onCompleted: initialize()

    color: AppTheme.surfaceSunken
    radius: 10
    border.color: terminalFocused ? AppTheme.accentBorder : AppTheme.border
    clip: true

    // --- UI ---------------------------------------------------------------------------------------
    ColumnLayout {
        anchors.fill: parent
        anchors.margins: 1
        spacing: 0

        RowLayout {
            Layout.fillWidth: true
            Layout.fillHeight: false
            Layout.preferredHeight: 32
            Layout.maximumHeight: 32
            Layout.leftMargin: 8
            Layout.rightMargin: 4
            spacing: 2

            Image {
                source: AppTheme.icon("menu-terminal.svg")
                sourceSize: Qt.size(16, 16)
                Layout.preferredWidth: 16
                Layout.preferredHeight: 16
                Layout.rightMargin: 4
                opacity: 0.8
            }

            // Tabs
            ListView {
                id: tabStrip
                objectName: "terminalTabStrip"
                Layout.fillWidth: true
                Layout.fillHeight: true
                orientation: ListView.Horizontal
                spacing: 3
                clip: true
                interactive: contentWidth > width
                model: panel.tabs.length
                currentIndex: panel.currentTab
                delegate: Rectangle {
                    id: tabChip
                    required property int index
                    readonly property bool current: index === panel.currentTab
                    height: 24
                    anchors.verticalCenter: parent ? parent.verticalCenter : undefined
                    // The close button always has its place, so hovering never
                    // changes the tab's width; it only fades in.
                    width: Math.min(220, tabLabel.implicitWidth + 38)
                    radius: 7
                    color: current ? AppTheme.surface : tabHover.hovered ? AppTheme.surfaceHover : AppTheme.surfaceHoverTransparent
                    border.color: current ? AppTheme.border : Qt.rgba(AppTheme.border.r, AppTheme.border.g, AppTheme.border.b, 0)
                    Behavior on color { ColorAnimation { duration: 140; easing.type: Easing.OutCubic } }
                    Behavior on border.color { ColorAnimation { duration: 140; easing.type: Easing.OutCubic } }
                    Behavior on width { NumberAnimation { duration: 140; easing.type: Easing.OutCubic } }
                    GText {
                        id: tabLabel
                        anchors.left: parent.left
                        anchors.leftMargin: 10
                        anchors.right: closeChip.left
                        anchors.rightMargin: 2
                        anchors.verticalCenter: parent.verticalCenter
                        text: { panel.layoutRevision; return panel.tabTitle(panel.tabs[tabChip.index]) }
                        elide: Text.ElideMiddle
                        baseColor: tabChip.current ? AppTheme.text : AppTheme.textMuted
                        basePixelSize: 11
                    }
                    GToolButton {
                        id: closeChip
                        objectName: "terminalTabCloseButton"
                        opacity: tabChip.current || tabHover.hovered ? 1 : 0
                        enabled: opacity > 0.5
                        Behavior on opacity { NumberAnimation { duration: 140; easing.type: Easing.OutCubic } }
                        anchors.right: parent.right
                        anchors.rightMargin: 3
                        anchors.verticalCenter: parent.verticalCenter
                        implicitWidth: 18; implicitHeight: 18
                        quiet: true
                        icon.source: AppTheme.icon("close-ui.svg")
                        icon.width: 9; icon.height: 9
                        onClicked: panel.closeTab(tabChip.index)
                        Accessible.name: panel.t("Sekmeyi kapat", "Close tab")
                    }
                    HoverHandler { id: tabHover }
                    TapHandler {
                        acceptedButtons: Qt.LeftButton | Qt.MiddleButton
                        onTapped: function(point, button) {
                            if (button === Qt.MiddleButton) panel.closeTab(tabChip.index)
                            else panel.selectTab(tabChip.index)
                        }
                    }
                    GToolTip {
                        visible: tabHover.hovered && !!panel.primaryOf(panel.tabs[tabChip.index])
                        text: visible ? panel.terminalFolder(panel.primaryOf(panel.tabs[tabChip.index])) : ""
                    }
                }
            }

            HeaderButton {
                objectName: "terminalNewTabButton"
                iconName: "terminal-tab-add.svg"
                tip: panel.withShortcut(panel.t("Yeni sekme", "New tab"), "terminal_new_tab")
                onClicked: panel.newTab()
            }
            Rectangle { Layout.preferredWidth: 1; Layout.preferredHeight: 16; Layout.leftMargin: 3; Layout.rightMargin: 3; color: AppTheme.border }
            HeaderButton {
                objectName: "terminalSplitRightButton"
                iconName: "terminal-split-right.svg"
                tip: panel.withShortcut(panel.t("Yan yana böl", "Split side by side"), "terminal_split_right")
                onClicked: panel.split("h")
            }
            HeaderButton {
                objectName: "terminalSplitDownButton"
                iconName: "terminal-split-down.svg"
                tip: panel.withShortcut(panel.t("Alt alta böl", "Split top and bottom"), "terminal_split_down")
                onClicked: panel.split("v")
            }
            HeaderButton {
                objectName: "terminalSearchButton"
                iconName: "search.svg"
                checkable: true
                checked: panel.searchOpen
                tip: panel.withShortcut(panel.t("Terminalde ara", "Find in terminal"), "terminal_search")
                onClicked: panel.searchOpen ? panel.closeSearch() : panel.openSearch()
            }
            HeaderButton {
                objectName: "terminalSyncButton"
                iconName: "terminal-sync.svg"
                checkable: true
                checked: prefs.syncMode !== "off"
                tip: panel.t("Klasör eşitleme: ", "Folder sync: ") + syncModeBox.displayText
                onClicked: {
                    checked = Qt.binding(function() { return prefs.syncMode !== "off" })
                    prefs.syncMode = prefs.syncMode === "off" ? "both" : "off"
                }
            }
            HeaderButton {
                objectName: "terminalExternalButton"
                iconName: "terminal-external.svg"
                tip: panel.withShortcut(panel.t("Harici terminalde aç", "Open in external terminal"), "terminal_external")
                onClicked: panel.openExternal()
            }
            HeaderButton {
                id: settingsButton
                objectName: "terminalSettingsButton"
                iconName: "settings.svg"
                checkable: true
                checked: settingsPopup.visible
                tip: panel.t("Terminal ayarları", "Terminal settings")
                onClicked: settingsPopup.visible ? settingsPopup.close() : settingsPopup.open()
            }
            HeaderButton {
                objectName: "terminalHideButton"
                iconName: "music-minimize.svg"
                tip: panel.withShortcut(panel.t("Simge durumuna küçült", "Minimize"), "terminal_panel")
                onClicked: panel.hideRequested()
            }
        }

        // Search bar
        Rectangle {
            Layout.fillWidth: true
            Layout.fillHeight: false
            Layout.preferredHeight: panel.searchOpen ? 36 : 0
            visible: panel.searchOpen
            color: "transparent"
            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: 8
                anchors.rightMargin: 6
                spacing: 4
                GTextField {
                    id: searchField
                    objectName: "terminalSearchField"
                    Layout.fillWidth: true
                    Layout.maximumWidth: 360
                    implicitHeight: 28
                    placeholderText: panel.t("Terminalde ara…", "Find in terminal…")
                    onTextChanged: if (panel.activeTerminal) panel.activeTerminal.search(text)
                    Keys.onReturnPressed: function(event) {
                        if (!panel.activeTerminal) return
                        if (event.modifiers & Qt.ShiftModifier) panel.activeTerminal.searchNewer()
                        else panel.activeTerminal.searchOlder()
                    }
                    Keys.onEnterPressed: function(event) { Keys.returnPressed(event) }
                    Keys.onEscapePressed: panel.closeSearch()
                }
                GText {
                    text: !panel.activeTerminal || !searchField.text.length ? ""
                          : panel.activeTerminal.searchMatchCount === 0 ? panel.t("Sonuç yok", "No matches")
                          : (panel.activeTerminal.searchMatchIndex + 1) + " / " + panel.activeTerminal.searchMatchCount
                    baseColor: panel.activeTerminal && searchField.text.length && panel.activeTerminal.searchMatchCount === 0
                               ? AppTheme.danger : AppTheme.textMuted
                    basePixelSize: 11
                    Layout.minimumWidth: 60
                }
                GToolButton {
                    implicitWidth: 26; implicitHeight: 26; quiet: true
                    icon.source: AppTheme.icon("up.svg"); icon.width: 13; icon.height: 13
                    onClicked: if (panel.activeTerminal) panel.activeTerminal.searchOlder()
                    GToolTip { text: panel.t("Önceki (yukarı) — Enter", "Previous (up) — Enter") }
                }
                GToolButton {
                    implicitWidth: 26; implicitHeight: 26; quiet: true
                    icon.source: AppTheme.icon("down.svg"); icon.width: 13; icon.height: 13
                    onClicked: if (panel.activeTerminal) panel.activeTerminal.searchNewer()
                    GToolTip { text: panel.t("Sonraki (aşağı) — Shift+Enter", "Next (down) — Shift+Enter") }
                }
                Item { Layout.fillWidth: true }
                GToolButton {
                    implicitWidth: 26; implicitHeight: 26; quiet: true
                    icon.source: AppTheme.icon("close-ui.svg"); icon.width: 11; icon.height: 11
                    onClicked: panel.closeSearch()
                    GToolTip { text: panel.t("Aramayı kapat — Esc", "Close search — Esc") }
                }
            }
        }

        Rectangle {
            Layout.fillWidth: true
            Layout.preferredHeight: 1
            color: AppTheme.border
        }

        Item {
            id: contentArea
            Layout.fillWidth: true
            Layout.fillHeight: true
            clip: true

            // The terminals are square; this rounded backdrop in the terminal
            // colour follows the panel's corners, and the terminals sit just
            // inside it so nothing crosses the border. Its top corners are
            // pushed above the clip so only the bottom ones are rounded.
            // Only a ring: the terminals paint their own (possibly
            // translucent) background inside it.
            Rectangle {
                anchors.fill: parent
                anchors.topMargin: -radius
                radius: Math.max(0, panel.radius - 1)
                color: "transparent"
                border.width: panel.cornerInset
                border.color: Qt.rgba(panel.terminalBackground.r, panel.terminalBackground.g, panel.terminalBackground.b,
                                      panel.prefs ? panel.prefs.backgroundOpacity : 1)
            }

            TerminalSplitNode {
                id: contentNode
                anchors.fill: parent
                anchors.leftMargin: panel.cornerInset
                anchors.bottomMargin: panel.cornerInset
                anchors.rightMargin: scrollBar.visible ? scrollBar.width + panel.cornerInset : panel.cornerInset
                panel: panel
            }

            ScrollBar {
                id: scrollBar
                anchors.top: parent.top
                anchors.bottom: parent.bottom
                anchors.bottomMargin: panel.cornerInset
                anchors.right: parent.right
                anchors.rightMargin: panel.cornerInset
                orientation: Qt.Vertical
                readonly property var term: panel.activeTerminal
                visible: panel.splitCount === 1 && !!term && term.scrollSize < 1
                size: term ? term.scrollSize : 1
                position: term ? term.scrollPosition * (1 - term.scrollSize) : 0
                onPositionChanged: {
                    if (pressed && term)
                        term.scrollTo(position / Math.max(0.0001, 1 - size))
                }
            }
        }
    }

    // --- settings ---------------------------------------------------------------------------------
    Popup {
        id: settingsPopup
        objectName: "terminalSettingsPopup"
        parent: settingsButton
        x: settingsButton.width - width
        y: -height - 8
        width: 340
        padding: 14
        focus: true
        closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutsideParent
        background: GPopupSurface { popup: settingsPopup }

        contentItem: GridLayout {
            columns: 2
            columnSpacing: 10
            rowSpacing: 8

            GText { Layout.columnSpan: 2; text: panel.t("Terminal ayarları", "Terminal settings"); baseBold: true; basePixelSize: 12; baseColor: AppTheme.text }

            GText { text: panel.t("Yazı tipi", "Font"); baseColor: AppTheme.textMuted; basePixelSize: 11 }
            GComboBox {
                Layout.fillWidth: true
                model: [panel.t("Sistem (", "System (") + TerminalSupport.defaultMonospaceFamily + ")"].concat(TerminalSupport.monospaceFamilies)
                currentIndex: Math.max(0, TerminalSupport.monospaceFamilies.indexOf(prefs.fontFamily) + 1)
                onActivated: function(index) { prefs.fontFamily = index === 0 ? "" : TerminalSupport.monospaceFamilies[index - 1] }
            }

            GText { text: panel.t("Boyut", "Size"); baseColor: AppTheme.textMuted; basePixelSize: 11 }
            GSpinBox {
                Layout.fillWidth: true
                from: 6; to: 32
                value: Math.round(prefs.fontSize)
                editable: true
                onValueModified: prefs.fontSize = value
            }

            GText { text: panel.t("Renk şeması", "Color scheme"); baseColor: AppTheme.textMuted; basePixelSize: 11 }
            GComboBox {
                Layout.fillWidth: true
                model: panel.schemes.map(function(scheme) { return scheme.name })
                currentIndex: Math.max(0, panel.schemes.indexOf(panel.scheme))
                onActivated: function(index) { prefs.scheme = panel.schemes[index].id }
            }

            GText { text: panel.t("Arka plan", "Background"); baseColor: AppTheme.textMuted; basePixelSize: 11 }
            RowLayout {
                Layout.fillWidth: true
                GSlider {
                    Layout.fillWidth: true
                    from: 0.3; to: 1.0; stepSize: 0.05
                    value: prefs.backgroundOpacity
                    onMoved: prefs.backgroundOpacity = value
                }
                GText { text: Math.round(prefs.backgroundOpacity * 100) + "%"; baseColor: AppTheme.textMuted; basePixelSize: 11; Layout.minimumWidth: 34 }
            }

            GText { text: panel.t("Geçmiş (satır)", "Scrollback (lines)"); baseColor: AppTheme.textMuted; basePixelSize: 11 }
            GSpinBox {
                Layout.fillWidth: true
                from: 1000; to: 200000; stepSize: 1000
                value: prefs.scrollback
                editable: true
                onValueModified: prefs.scrollback = value
            }

            GText { text: panel.t("Kabuk", "Shell"); baseColor: AppTheme.textMuted; basePixelSize: 11 }
            GComboBox {
                id: shellBox
                Layout.fillWidth: true
                readonly property var shells: TerminalSupport.shells
                model: [panel.t("Varsayılan (", "Default (") + TerminalSupport.defaultShell + ")"]
                       .concat(shells.map(function(shell) { return shell.name + "  " + shell.path }))
                currentIndex: {
                    for (let i = 0; i < shells.length; ++i)
                        if (shells[i].path === prefs.shell) return i + 1
                    return 0
                }
                onActivated: function(index) { prefs.shell = index === 0 ? "" : shells[index - 1].path }
            }
            GText {
                Layout.columnSpan: 2
                Layout.fillWidth: true
                text: panel.t("Boşta duran terminaller yeni kabukla hemen yeniden başlar; program çalışanlar yeniden başlatılınca geçer.",
                              "Idle terminals restart in the new shell right away; busy ones switch when restarted.")
                baseColor: AppTheme.textFaint; basePixelSize: 10; wrapMode: Text.WordWrap
            }

            GText { text: panel.t("Klasör eşitleme", "Folder sync"); baseColor: AppTheme.textMuted; basePixelSize: 11 }
            GComboBox {
                id: syncModeBox
                Layout.fillWidth: true
                readonly property var modes: ["both", "toTerminal", "toView", "off"]
                model: [panel.t("Çift yönlü", "Both ways"), panel.t("Dosya görünümü → terminal", "File view → terminal"),
                        panel.t("Terminal → dosya görünümü", "Terminal → file view"), panel.t("Kapalı", "Off")]
                currentIndex: Math.max(0, modes.indexOf(prefs.syncMode))
                onActivated: function(index) { prefs.syncMode = modes[index] }
            }

            GText {
                visible: panel.tabSyncAvailable
                text: panel.t("Sekmeleri de eşitle", "Sync tabs too")
                baseColor: AppTheme.textMuted; basePixelSize: 11
            }
            GSwitch {
                objectName: "terminalTabSyncSwitch"
                visible: panel.tabSyncAvailable
                checked: !!panel.prefs && panel.prefs.syncTabs
                onToggled: panel.prefs.syncTabs = checked
                GToolTip {
                    text: panel.prefs && panel.prefs.syncMode === "both"
                        ? panel.t("Terminal sekmesi değişince o klasörün dosya sekmesine geçilir (yoksa açılır); dosya sekmesi değişince de o klasörün terminal sekmesine.",
                                  "Switching terminal tabs shows that folder's file tab (opening one if needed), and switching file tabs shows that folder's terminal tab.")
                        : panel.t("Terminal sekmesi değişince o klasörün dosya sekmesine geçilir; yoksa yeni sekmede açılır.",
                                  "Switching terminal tabs shows that folder's file tab, opening a new one if needed.")
                }
            }

            GText { text: panel.t("Oturumu geri yükle", "Restore session"); baseColor: AppTheme.textMuted; basePixelSize: 11 }
            GSwitch {
                checked: prefs.restoreSession
                onToggled: prefs.restoreSession = checked
                GToolTip { text: panel.t("Sekmeleri, bölmeleri ve klasörlerini sonraki açılışta geri getir", "Bring back tabs, splits and their folders next time") }
            }

            GText { text: panel.t("Kapatırken sor", "Confirm close"); baseColor: AppTheme.textMuted; basePixelSize: 11 }
            GSwitch {
                checked: prefs.confirmClose
                onToggled: prefs.confirmClose = checked
                GToolTip { text: panel.t("Çalışan bir program varken terminal kapatılmadan önce sor", "Ask before closing a terminal that is running a program") }
            }
        }
    }

    // --- close confirmation --------------------------------------------------------------------------
    Popup {
        id: confirmDialog
        objectName: "terminalConfirmDialog"
        property var onAccept: null
        property string message: ""
        function ask(text, accept) {
            message = text
            onAccept = accept
            open()
        }
        anchors.centerIn: parent
        width: Math.min(420, panel.width - 40)
        padding: 16
        modal: true
        focus: true
        closePolicy: Popup.CloseOnEscape
        background: GPopupSurface { popup: confirmDialog }
        contentItem: ColumnLayout {
            spacing: 12
            GText {
                Layout.fillWidth: true
                text: confirmDialog.message
                wrapMode: Text.WordWrap
                baseColor: AppTheme.text
                basePixelSize: 12
            }
            RowLayout {
                Layout.alignment: Qt.AlignRight
                spacing: 8
                GButton {
                    text: panel.t("Vazgeç", "Cancel")
                    onClicked: { confirmDialog.close(); panel.claimFocus() }
                }
                GButton {
                    objectName: "terminalConfirmCloseButton"
                    text: panel.t("Kapat", "Close")
                    danger: true
                    onClicked: {
                        const accept = confirmDialog.onAccept
                        confirmDialog.close()
                        if (accept) accept()
                    }
                }
            }
        }
    }

    GMenu {
        id: contextMenu
        property string link: ""
        GMenuItem {
            text: panel.t("Bağlantıyı aç", "Open link")
            visible: contextMenu.link.length > 0
            height: visible ? implicitHeight : 0
            onTriggered: Qt.openUrlExternally(contextMenu.link)
        }
        GMenuItem {
            text: panel.t("Bağlantıyı kopyala", "Copy link")
            visible: contextMenu.link.length > 0
            height: visible ? implicitHeight : 0
            onTriggered: panel.activeTerminal.copyText(contextMenu.link)
        }
        GMenuSeparator { visible: contextMenu.link.length > 0; height: visible ? implicitHeight : 0 }
        GMenuItem {
            text: panel.withShortcut(panel.t("Kopyala", "Copy"), "terminal_copy")
            enabled: !!panel.activeTerminal && panel.activeTerminal.hasSelection
            onTriggered: panel.activeTerminal.copy()
        }
        GMenuItem {
            text: panel.withShortcut(panel.t("Yapıştır", "Paste"), "terminal_paste")
            onTriggered: panel.activeTerminal.paste()
        }
        GMenuItem {
            text: panel.withShortcut(panel.t("Tümünü seç", "Select all"), "terminal_select_all")
            onTriggered: panel.activeTerminal.selectAll()
        }
        GMenuItem {
            text: panel.withShortcut(panel.t("Ara…", "Find…"), "terminal_search")
            onTriggered: panel.openSearch()
        }
        GMenuSeparator {}
        GMenuItem {
            text: panel.withShortcut(panel.t("Yeni sekme", "New tab"), "terminal_new_tab")
            onTriggered: panel.newTab()
        }
        GMenuItem {
            text: panel.withShortcut(panel.t("Yan yana böl", "Split side by side"), "terminal_split_right")
            onTriggered: panel.split("h")
        }
        GMenuItem {
            text: panel.withShortcut(panel.t("Alt alta böl", "Split top and bottom"), "terminal_split_down")
            onTriggered: panel.split("v")
        }
        GMenuSeparator {}
        GMenuItem {
            text: panel.t("Bu klasörü dosya görünümünde aç", "Show this folder in the file view")
            enabled: !!panel.activeTerminal && panel.activeTerminal.currentDirectory.length > 0
            onTriggered: panel.navigateRequested(panel.activeTerminal.currentDirectory)
        }
        GMenuItem {
            text: panel.withShortcut(panel.t("Harici terminalde aç", "Open in external terminal"), "terminal_external")
            onTriggered: panel.openExternal()
        }
        GMenuItem {
            text: panel.withShortcut(panel.t("Kaydırma geçmişini temizle", "Clear scrollback"), "terminal_clear")
            onTriggered: panel.activeTerminal.clearScrollback()
        }
        GMenuSeparator {}
        GMenuItem {
            text: panel.withShortcut(panel.t("Terminali kapat", "Close terminal"), "terminal_close")
            onTriggered: panel.closeTerminal(panel.activeTerminal, false)
        }
    }
}
