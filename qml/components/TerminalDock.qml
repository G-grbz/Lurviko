import QtQuick
import QtCore
import Lurviko.App
import Lurviko.Backend

// Owner of the embedded terminal panel. A browser page borrows the panel
// while it shows it and hands it back when the page goes away, so shells and
// the programs running in them keep going on Discover and other pages.
Item {
    id: dock
    visible: false
    // A parked panel keeps a usable size; its shells do not resize.
    width: 900
    height: layoutSettings.panelHeight

    property var lang
    property var panel: null
    property var host: null                 // page currently showing the panel
    readonly property bool busy: !!panel && panel.busy
    readonly property var runningPrograms: panel ? panel.runningPrograms : []
    property alias panelHeight: layoutSettings.panelHeight
    property alias prefs: terminalPrefs

    Settings {
        id: layoutSettings
        category: "TerminalPanel"
        property int panelHeight: 260
    }

    // Terminal preferences and the saved session.
    Settings {
        id: terminalPrefs
        category: "Terminal"
        property string fontFamily: ""
        property real fontSize: 10
        property real backgroundOpacity: 1.0
        property string scheme: "auto"
        property int scrollback: 10000
        property string shell: ""
        property string syncMode: "both"      // off | both | toTerminal | toView
        property bool restoreSession: true
        property bool confirmClose: true
        property bool syncTabs: false         // only offered with both / toView folder sync
        property string session: ""
    }

    Component {
        id: panelComponent
        TerminalPanel {
            lang: dock.lang
            prefs: terminalPrefs
            // F4 and F11 keep working while the shell has the keyboard.
            passthroughShortcuts: (KeyboardShortcuts.bindings["terminal_panel"] || [])
                .concat(KeyboardShortcuts.bindings["fullscreen"] || [])
        }
    }

    // Programs running in the foreground of any shell, read right now.
    function foregroundPrograms() {
        return panel ? panel.foregroundPrograms(panel.allTerminals()) : []
    }

    function ensurePanel(firstDirectory, location) {
        if (!panel)
            panel = panelComponent.createObject(dock, {
                firstDirectory: firstDirectory || "", location: location || "",
                width: dock.width, height: dock.height
            })
        return panel
    }

    function attach(owner, slot) {
        if (!panel || !slot) return
        host = owner
        panel.parent = slot
        panel.anchors.fill = slot
    }

    function park() {
        if (!panel) return
        panel.anchors.fill = undefined
        panel.parent = dock
        panel.width = dock.width
        panel.height = dock.height
    }

    function detach(owner) {
        if (!panel || host !== owner) return
        host = null
        park()
    }

    // The last shell ended: the next panel starts fresh.
    function discard() {
        if (!panel) return
        const old = panel
        panel = null
        host = null
        old.destroy()
    }
}
