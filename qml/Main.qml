import QtQuick
import QtQuick.Shapes
import Lurviko.App
import QtQuick.Controls
import QtQuick.Layouts
import QtQuick.Window
import QtCore
import Lurviko.Backend
import "components"
import "pages"

ApplicationWindow {
    id: root
    width: Math.min(1280, Screen.width * 0.78)
    height: Math.min(820, Screen.height * 0.78)
    minimumWidth: Math.min(900, Screen.width * 0.65)
    minimumHeight: Math.min(600, Screen.height * 0.65)
    visible: true
    title: "Lurviko"
    UpdateChecker { id: appUpdates }
    Timer { interval: 2500; running: true; onTriggered: appUpdates.checkForUpdates() }
    // Translucent clear colors are not premultiplied on all RHI backends.
    // Paint the native background through the scene graph, as an ordinary
    // rectangle, so KWin receives correct premultiplied pixels.
    color: AppTheme.useQtTheme ? "transparent" : AppTheme.background
    background: Rectangle {
        objectName: "desktopWindowBackdrop"
        visible: AppTheme.useQtTheme
        color: AppTheme.background
    }
    palette.window: AppTheme.background
    palette.windowText: AppTheme.text
    palette.base: AppTheme.surface
    palette.alternateBase: AppTheme.surfaceRaised
    palette.text: AppTheme.text
    palette.button: AppTheme.surfaceRaised
    palette.buttonText: AppTheme.text
    palette.highlight: AppTheme.accent
    palette.highlightedText: AppTheme.highlightedText
    palette.placeholderText: AppTheme.textFaint
    property string launchLocation: ""
    property real homeClockY: -1  // window y of the Home clock (see HomePage.clockAnchorY)
    DesktopWindowEffects {
        window: root
        enabled: AppTheme.translucentWindow
    }
    property bool fileManagerActivation: false
    property bool waitingForExternalLocation: fileManagerActivation && launchLocation.length === 0
    property bool windowStateReady: false
    property string lastExternalRevealKey: ""
    property double lastExternalRevealTime: 0
    property bool tabCloseApproved: false
    property bool terminalCloseApproved: false

    Settings {
        id: windowSettings
        category: "Window"
        // -1 means a pre-v0.5.13 settings file that only had fullScreen.
        property int windowMode: -1
        property real videoSplitRatio: 0.45
        property bool fullScreen: false
    }

    // Single live source of truth for cloud visibility and external targets.
    // Home/Discover and every BrowserPane receive this same object, so a toggle
    // immediately updates both the cards and the right-click Share menu.
    Settings {
        id: cloudIntegrationPreferences
        category: "cloudIntegrations"
        property bool showGoogle: true
        property bool showOneDrive: true
        property bool showDropbox: false
        property bool showNextcloud: false
        property bool showOwnCloud: false
        property bool showMega: false
        property bool showPCloud: false
        property bool showWebDav: false
        property string cloudOrder: "google,onedrive,dropbox,nextcloud,owncloud,mega,pcloud,webdav"
        property string dropboxLocation: ""
        property string nextcloudLocation: ""
        property string ownCloudLocation: ""
        property string megaLocation: ""
        property string pCloudLocation: ""
        property string webDavLocation: ""
        property string googleCustomName: ""
        property string googleCustomIcon: ""
        property string oneDriveCustomName: ""
        property string oneDriveCustomIcon: ""
        property string dropboxCustomName: ""
        property string dropboxCustomIcon: ""
        property string nextcloudCustomName: ""
        property string nextcloudCustomIcon: ""
        property string ownCloudCustomName: ""
        property string ownCloudCustomIcon: ""
        property string megaCustomName: ""
        property string megaCustomIcon: ""
        property string pCloudCustomName: ""
        property string pCloudCustomIcon: ""
        property string webDavCustomName: ""
        property string webDavCustomIcon: ""
    }

    StorageModel { id: storageModel }
    FavoritesModel { id: favoritesModel }
    QuickAccessModel { id: quickAccessModel }
    ContentIndexModel { id: contentIndexModel }
    LanguageManager { id: lang }
    CloudAuthManager { id: cloudAuth }
    AdminEditManager { id: adminEditor }
    GoogleDriveManager { id: googleDrive; accessToken: cloudAuth.googleAccessToken }
    OneDriveManager { id: oneDrive; accessToken: cloudAuth.oneDriveAccessToken }
    PrivateVaultManager { id: privateVault }

    property var appLang: lang
    property var appStorage: storageModel
    property var appFavorites: favoritesModel
    property var appQuickAccess: quickAccessModel
    property var appContentIndex: contentIndexModel
    property var appAdminEditor: adminEditor
    property var appCloudIntegrationPreferences: cloudIntegrationPreferences

    Shortcut {
        objectName: "quitApplicationShortcut"
        sequences: KeyboardShortcuts.bindings["quit"]
        enabled: !KeyboardShortcuts.editorOpen
        context: Qt.ApplicationShortcut
        onActivated: root.close()
    }
    property int modeBeforeFullScreen: Window.Windowed
    // Media viewers temporarily own F11 while open so the application-level
    // shortcut does not fight the viewer-specific fullscreen lifecycle.
    property bool mediaViewerConsumesF11: false
    // One authoritative keyboard target for video playback.  Keeping this on
    // the top-level ApplicationWindow avoids Shortcut ambiguity with the file
    // browser and also works while the dedicated fullscreen window is active.
    property var activeVideoViewer: null
    readonly property bool videoOwnsKeyboard: activeVideoViewer !== null && activeVideoViewer.capturesKeyboard

    // The one player for videos opened while browsing. It lives here, not in a
    // page, so changing folder, closing a tab or going to Discover does not
    // end the video. Created on first use and released when it closes.
    readonly property var videoPlayer: browsingVideoLoader.item
    // The gallery or DLNA page the video came from; null once it is gone.
    property QtObject videoMetadataOwner: null

    function openVideo(files, index, metadataOwner) {
        browsingVideoLoader.active = true
        const viewer = browsingVideoLoader.item
        if (!viewer) return false
        root.videoMetadataOwner = metadataOwner || null
        // Folder videos never search TMDB; only the media pages do.
        viewer.metadataManager = metadataOwner ? viewer.ownMetadata : null
        viewer.metadataForItem = metadataOwner ? root.videoMetadataFor : null
        viewer.openFiles(files, index)
        return true
    }
    function focusCurrentPage() {
        const page = stack.currentItem
        const target = page && page.activePane ? page.activePane : page
        if (target) target.forceActiveFocus()
    }
    function videoMetadataFor(item) {
        if (!item) return null
        const owner = root.videoMetadataOwner
        if (owner && typeof owner.viewerMetadataFor === "function") return owner.viewerMetadataFor(item)
        const metadata = root.videoPlayer ? root.videoPlayer.ownMetadata : null
        const path = String(item.path || "")
        return metadata && path.length && !path.startsWith("dlna://")
            ? metadata.cachedLookup(path, String(metadata.preferredLanguage || "tr")) : null
    }
    Loader {
        id: browsingVideoLoader
        active: false
        sourceComponent: VideoViewer {
            objectName: "browsingVideoViewer"
            // The page's own manager goes with the page. Created per video
            // session, so it reads the current TMDB token and language.
            readonly property TmdbMetadataManager ownMetadata: TmdbMetadataManager { }
            lang: root.appLang
            hostWindow: root
            browseAlong: true
            splitSlot: videoSplitSlot.hasRoom ? videoSplitArea : null
            onBrowseRequested: function(location) { root.browse(location) }
            onClosed: Qt.callLater(function() {
                // Another video may have been opened in the same moment.
                if (browsingVideoLoader.item && !browsingVideoLoader.item.visible)
                    browsingVideoLoader.active = false
            })
        }
    }

    function videoPlayerAction(action) {
        const target = root.activeVideoViewer
        if (!target || !target.visible || typeof target.handleGlobalAction !== "function")
            return
        target.handleGlobalAction(action)
    }

    function toggleFullScreen() {
        if (root.visibility === Window.FullScreen) {
            root.visibility = root.modeBeforeFullScreen === Window.Maximized
                              ? Window.Maximized : Window.Windowed
        } else {
            root.modeBeforeFullScreen = root.visibility === Window.Maximized
                                        ? Window.Maximized : Window.Windowed
            root.visibility = Window.FullScreen
        }
    }

    Shortcut {
        sequences: KeyboardShortcuts.bindings["fullscreen"]
        context: Qt.ApplicationShortcut
        enabled: !KeyboardShortcuts.editorOpen && !root.mediaViewerConsumesF11 && !root.videoOwnsKeyboard
        onActivated: root.toggleFullScreen()
    }

    Shortcut { sequences: KeyboardShortcuts.bindings["video_close"]; context: Qt.ApplicationShortcut; enabled: !KeyboardShortcuts.editorOpen && root.videoOwnsKeyboard && !root.activeVideoViewer.hostFullScreen; onActivated: root.videoPlayerAction("escape") }
    Shortcut { sequences: KeyboardShortcuts.bindings["video_play"]; context: Qt.ApplicationShortcut; enabled: !KeyboardShortcuts.editorOpen && root.videoOwnsKeyboard; onActivated: root.videoPlayerAction("toggle") }
    Shortcut { sequences: KeyboardShortcuts.bindings["video_back"]; context: Qt.ApplicationShortcut; enabled: !KeyboardShortcuts.editorOpen && root.videoOwnsKeyboard; onActivated: root.videoPlayerAction("left") }
    Shortcut { sequences: KeyboardShortcuts.bindings["video_forward"]; context: Qt.ApplicationShortcut; enabled: !KeyboardShortcuts.editorOpen && root.videoOwnsKeyboard; onActivated: root.videoPlayerAction("right") }
    Shortcut { sequences: KeyboardShortcuts.bindings["video_volume_up"]; context: Qt.ApplicationShortcut; enabled: !KeyboardShortcuts.editorOpen && root.videoOwnsKeyboard; onActivated: root.videoPlayerAction("up") }
    Shortcut { sequences: KeyboardShortcuts.bindings["video_volume_down"]; context: Qt.ApplicationShortcut; enabled: !KeyboardShortcuts.editorOpen && root.videoOwnsKeyboard; onActivated: root.videoPlayerAction("down") }
    Shortcut { sequences: KeyboardShortcuts.bindings["video_mute"]; context: Qt.ApplicationShortcut; enabled: !KeyboardShortcuts.editorOpen && root.videoOwnsKeyboard; onActivated: root.videoPlayerAction("mute") }
    Shortcut { sequences: KeyboardShortcuts.bindings["fullscreen"]; context: Qt.ApplicationShortcut; enabled: !KeyboardShortcuts.editorOpen && root.videoOwnsKeyboard; onActivated: root.videoPlayerAction("fullscreen") }
    property var appCloudAuth: cloudAuth
    property var appGoogleDrive: googleDrive
    property var appOneDrive: oneDrive
    property var appPrivateVault: privateVault

    Connections {
        target: privateVault
        function onAboutToLock() {
            // The vault page may no longer be on the StackView when the user
            // locks from Discover. Stop any Lurviko-owned media that is still
            // reading a decrypted runtime file before PrivateVaultManager
            // removes that runtime directory.
            if (root.activeVideoViewer && root.activeVideoViewer.currentItem) {
                const videoUrl = String(root.activeVideoViewer.currentItem.url || "")
                if (privateVault.isRuntimeUrl(videoUrl))
                    root.activeVideoViewer.close()
            }
            if (globalMusicPlayer && globalMusicPlayer.currentUrl
                    && privateVault.isRuntimeUrl(String(globalMusicPlayer.currentUrl)))
                globalMusicPlayer.closePlayer()
        }
    }
    readonly property bool browsingFiles: stack.currentItem
        && typeof stack.currentItem.currentTabLocation === "function"
    // One window-wide pipeline for normal FileOperations and vault transfers.
    // BrowserPane owns the jobs; OperationPresentation owns all visual state.
    // The normal operation card moved unmodified in spirit to OperationToastLayer.
    property bool vaultTransferWasActive: false
    property int vaultJobSerial: 0
    property bool vaultCompletionVisible: false
    property bool vaultCompletionSuccess: true
    property string vaultCompletionMessage: ""
    property string vaultTransferLastFile: ""
    property double vaultTransferLastBytesDone: 0
    property double vaultTransferLastBytesTotal: 0
    property int vaultTransferLastFilesDone: 0
    property int vaultTransferLastFilesTotal: 0

    readonly property var notificationSources: {
        const page = stack.currentItem
        return page && page.notificationSources !== undefined ? page.notificationSources : []
    }
    // App-wide owner of copy/move/delete jobs whose browser page went away
    // (going to Discover destroys it). Listed last so page indices stay put.
    FileOperations {
        id: appOperations
        objectName: "appOperations"
        adoptsOrphanedOperations: true
        kioProgressEnabled: AppTheme.kioProgressEnabled
    }
    readonly property var allOperationSources: root.notificationSources.concat([appOperations])
    // Set when the window was closed while jobs were still running: the
    // process stays (window hidden, progress in Plasma) and quits when done.
    property bool quitWhenOperationsFinish: false
    Timer {
        interval: 1000
        repeat: true
        running: root.quitWhenOperationsFinish
        onTriggered: if (appOperations.activeOperationCountAll() === 0) Qt.quit()
    }
    onVisibleChanged: {
        if (visible && root.quitWhenOperationsFinish) {
            // Reopened from the launcher before the jobs ended.
            root.quitWhenOperationsFinish = false
            appOperations.setKeepRunningAfterLastWindow(false)
        }
    }
    readonly property var combinedOperations: {
        const combined = []
        // Native KIO progress owns the ordinary file-job notifications if enabled.
        if (!AppTheme.kioProgressEnabled) {
            for (let index = 0; index < root.allOperationSources.length; ++index) {
                const source = root.allOperationSources[index]
                if (!source) continue
                for (const op of source.operations) {
                    combined.push(Object.assign({}, op, {
                        id: "file:" + index + ":" + op.id,
                        sourceId: op.id,
                        sourceIndex: index
                    }))
                }
            }
        }
        // Cloud uploads/downloads are normal file transfers too: use the
        // same card instead of maintaining a second globalDriveTransferCard.
        const clouds = [{key: "google", manager: googleDrive}, {key: "onedrive", manager: oneDrive}]
        for (const entry of clouds) {
            const cloud = entry.manager
            if (!cloud.transferActive) continue
            combined.push({
                id: "cloud:" + entry.key,
                kind: "cloud",
                title: cloud.transferLabel || (entry.key === "google" ? "Google Drive" : "OneDrive"),
                detail: cloud.transferDetail || "",
                phaseLabel: cloud.transferDetail || "",
                finished: false,
                success: true,
                controllable: false,
                canCancel: false,
                canPause: false,
                processedBytes: cloud.transferDone,
                totalBytes: cloud.transferTotal,
                processedItems: 0,
                totalItems: 0,
                percent: cloud.transferTotal > 0 ? cloud.transferPercent : -1,
                paused: false,
                speed: 0
            })
        }
        if (root.vaultTransferWasActive || root.vaultCompletionVisible) {
            const active = root.vaultTransferWasActive
            const total = Number(root.vaultTransferLastBytesTotal)
            const done = Number(root.vaultTransferLastBytesDone)
            const percent = total > 0 ? Math.min(100, Math.round(100 * done / total)) : -1
            combined.push({
                id: "vault:" + root.vaultJobSerial,
                kind: "vault",
                finished: !active,
                success: root.vaultCompletionSuccess,
                controllable: false,
                canCancel: false,
                canPause: false,
                detail: !active && !root.vaultCompletionSuccess ? root.vaultCompletionMessage
                    : root.vaultTransferLastFile || root.vaultCompletionMessage,
                phaseLabel: active ? privateVault.transferPhase : "",
                processedItems: root.vaultTransferLastFilesDone,
                totalItems: root.vaultTransferLastFilesTotal,
                processedBytes: root.vaultTransferLastBytesDone,
                totalBytes: root.vaultTransferLastBytesTotal,
                percent: active ? percent : 100,
                paused: false,
                speed: 0
            })
        }
        return combined
    }
    OperationPresentation {
        id: unifiedOperationPresentation
        objectName: "unifiedOperationPresentation"
        operations: root.combinedOperations
        // FileOperations is filtered above when native KIO handles it. The
        // vault still uses the ordinary custom progress card.
        nativeProgress: false
        autoHide: AppTheme.operationAutoHide
        showOnCompletion: AppTheme.operationShowOnCompletion
        hideDelayMs: AppTheme.operationAutoHideSeconds * 1000
        hovered: operationToastLayer.cardsHovered
    }
    Connections {
        target: privateVault
        function onTransferProgressChanged() {
            if (!privateVault.transferActive) return
            if (!root.vaultTransferWasActive) {
                root.vaultJobSerial++
                root.vaultTransferLastFile = ""
                root.vaultTransferLastBytesDone = 0
                root.vaultTransferLastBytesTotal = 0
                root.vaultTransferLastFilesDone = 0
                root.vaultTransferLastFilesTotal = 0
                root.vaultCompletionVisible = false
                root.vaultTransferWasActive = true
            }
            if (privateVault.transferCurrentFile.length)
                root.vaultTransferLastFile = privateVault.transferCurrentFile
            root.vaultTransferLastBytesDone = privateVault.transferBytesDone
            root.vaultTransferLastBytesTotal = privateVault.transferBytesTotal
            root.vaultTransferLastFilesDone = privateVault.transferFilesDone
            root.vaultTransferLastFilesTotal = privateVault.transferFilesTotal
        }
        function onTransferFinished(success, message) {
            // Capture final metrics before clearing active state: the same ID
            // transitions from active to finished in the shared presentation.
            root.vaultTransferLastBytesDone = Math.max(root.vaultTransferLastBytesDone, privateVault.transferBytesDone)
            root.vaultTransferLastBytesTotal = Math.max(root.vaultTransferLastBytesTotal, privateVault.transferBytesTotal)
            root.vaultTransferLastFilesDone = Math.max(root.vaultTransferLastFilesDone, privateVault.transferFilesDone)
            root.vaultTransferLastFilesTotal = Math.max(root.vaultTransferLastFilesTotal, privateVault.transferFilesTotal)
            root.vaultCompletionMessage = lang.localizeMessage(message)
            root.vaultCompletionSuccess = success
            root.vaultCompletionVisible = true
            root.vaultTransferWasActive = false
        }
    }
    property string homeForwardLocation: launchLocation
    // Empty means the Discover/home page; otherwise this mirrors the visible browser pane.
    property string sidebarLocation: launchLocation
    // One playback engine, two expanded presentations. Neither creates audio.
    property bool musicExpanded: false
    property bool musicDetached: false
    property int embeddedMusicSideTab: 0
    property int detachedMusicSideTab: 0
    property bool embeddedMusicRemainingTime: false
    property bool detachedMusicRemainingTime: false

    function openExpandedMusic() {
        if (!globalMusicPlayer.opened)
            return
        // Keep the expanded view in the Music workspace, not on top of files.
        if (sidebarLocation !== "category:/music")
            browse("category:/music")
        globalMusicPlayer.restorePanel()
        globalMusicPlayer.queueOpen = false
        musicDetached = false
        musicExpanded = true
    }

    function openDetachedMusic() {
        if (!globalMusicPlayer.opened)
            return
        globalMusicPlayer.restorePanel()
        musicExpanded = false
        musicDetached = true
        if (musicDetachedWindow.visibility === Window.Minimized)
            musicDetachedWindow.visibility = musicDetachedWindow.restoreVisibility
        musicDetachedWindow.raise()
        musicDetachedWindow.requestActivate()
    }

    function openNormalMusic() {
        musicExpanded = false
        musicDetached = false
        globalMusicPlayer.restorePanel()
    }

    function minimizeExpandedMusic() {
        if (!globalMusicPlayer.opened)
            return
        globalMusicPlayer.minimize()
        musicExpanded = false
        musicDetached = false
        root.show()
        root.raise()
        root.requestActivate()
    }

    function attachDetachedMusic() {
        if (!globalMusicPlayer.opened)
            return
        // Do not clear detached mode before navigation: it suppresses the
        // ordinary background-playback policy during this visual handoff.
        if (sidebarLocation !== "category:/music")
            browse("category:/music")
        musicExpanded = true
        musicDetached = false
        root.show()
        root.raise()
        root.requestActivate()
    }

    onSidebarLocationChanged: {
        if (musicExpanded && sidebarLocation !== "category:/music")
            musicExpanded = false
        // A detached player stays active while browsing (it is an independent
        // music workspace); closing the window only closes its presentation.
        if (musicDetached || !globalMusicPlayer.opened)
            return
        if (sidebarLocation === "category:/music") {
            globalMusicPlayer.restorePanel()
        } else if (globalMusicPlayer.backgroundPlayback) {
            globalMusicPlayer.minimize()
        } else {
            globalMusicPlayer.closePlayer()
        }
    }

    Component.onCompleted: {
        const savedMode = windowSettings.windowMode
        if (savedMode === Window.FullScreen || (savedMode < 0 && windowSettings.fullScreen)) {
            root.modeBeforeFullScreen = Window.Windowed
            root.visibility = Window.FullScreen
        } else if (savedMode === Window.Maximized) {
            root.visibility = Window.Maximized
        } else {
            root.visibility = Window.Windowed
        }
        windowStateReady = true
        // Explicit file-manager/command-line requests take precedence over a
        // saved session. Restoration runs before the first visible frame.
        if (!launchLocation.length && !fileManagerActivation) {
            const session = BrowserSession.load()
            if (session) {
                homeForwardLocation = session.locations[session.activeIndex]
                stack.replace(browseComponent, {
                    initialLocation: homeForwardLocation, initialSession: session
                }, StackView.Immediate)
            }
        }
    }

    onVisibilityChanged: function(newVisibility) {
        if (!windowStateReady)
            return
        // Hidden/Minimized are temporary states and must not replace the
        // user's normal startup mode. Use the declared signal parameter so
        // Qt does not rely on deprecated context-parameter injection.
        if (newVisibility === Window.FullScreen ||
                newVisibility === Window.Maximized ||
                newVisibility === Window.Windowed) {
            windowSettings.windowMode = newVisibility
            windowSettings.fullScreen = newVisibility === Window.FullScreen
        }
    }

    onClosing: function(close) {
        const current = stack.currentItem
        const tabCount = current && current.tabs !== undefined ? current.tabs.length : 0
        if (!tabCloseApproved && BrowserSession.warnOnMultipleTabs && tabCount > 1) {
            close.accepted = false
            if (!closeTabsPopup.visible) closeTabsPopup.open()
            return
        }
        // Quitting ends every shell of the embedded terminal.
        if (!terminalCloseApproved && appTerminalDock.prefs.confirmClose) {
            const programs = appTerminalDock.foregroundPrograms()
            if (programs.length) {
                close.accepted = false
                closeTerminalsPopup.programs = programs
                if (!closeTerminalsPopup.visible) closeTerminalsPopup.open()
                return
            }
        }
        tabCloseApproved = false
        terminalCloseApproved = false
        BrowserSession.save(current && typeof current.sessionSnapshot === "function"
            ? current.sessionSnapshot() : null)
        // Persist the stable mode before Plasma/Qt starts hiding the window.
        // This avoids a close transition accidentally replacing Maximized or
        // FullScreen with Windowed.
        if (visibility === Window.FullScreen ||
                visibility === Window.Maximized ||
                visibility === Window.Windowed) {
            windowSettings.windowMode = visibility
            windowSettings.fullScreen = visibility === Window.FullScreen
        }

        // Do not keep a hidden single-instance process alive after the main
        // window is closed. A future launch restores the opted-in session,
        // or starts from Discover when that preference is disabled.
        // Exception: copy/move/delete jobs run inside this process and would
        // be cut off. Hide the window, show them in the desktop's progress
        // notifications, and quit when they are done.
        if (appOperations.activeOperationCountAll() > 0) {
            appOperations.setKeepRunningAfterLastWindow(true)
            appOperations.handOverAllToSystemProgress()
            if (root.activeVideoViewer) root.activeVideoViewer.close()
            root.quitWhenOperationsFinish = true
            close.accepted = true
            return
        }
        close.accepted = true
        Qt.callLater(function() { Qt.quit() })
    }

    function resolveTerminalClose(accepted) {
        // Approve first: closing the popup clears an unapproved tab choice.
        if (accepted) terminalCloseApproved = true
        closeTerminalsPopup.close()
        if (accepted) root.close()
    }

    function resolveTabClose(accepted) {
        if (rememberTabCloseChoice.checked)
            BrowserSession.setWarnOnMultipleTabs(false)
        closeTabsPopup.close()
        if (accepted) {
            tabCloseApproved = true
            root.close()
        }
    }

    GModalPopup {
        id: closeTabsPopup
        objectName: "closeTabsPopup"
        parent: Overlay.overlay
        anchors.centerIn: parent
        width: Math.min(460, root.width - 48)
        height: closeTabsContent.implicitHeight + topPadding + bottomPadding
        closePolicy: Popup.CloseOnEscape
        onOpened: rememberTabCloseChoice.checked = false
        background: GModalSurface { sourceItem: mainShell }
        contentItem: ColumnLayout {
            id: closeTabsContent
            spacing: 14
            GText {
                Layout.fillWidth: true
                text: lang.t("close_tabs_title")
                typographyRole: "subtitle"
                basePixelSize: 18
                baseBold: true
                baseColor: AppTheme.text
                wrapMode: Text.WordWrap
            }
            GText {
                Layout.fillWidth: true
                text: lang.t("close_tabs_message").arg(stack.currentItem && stack.currentItem.tabs !== undefined
                    ? stack.currentItem.tabs.length : 0)
                basePixelSize: 13
                baseColor: AppTheme.textMuted
                wrapMode: Text.WordWrap
            }
            GCheckBox {
                id: rememberTabCloseChoice
                objectName: "rememberTabCloseChoice"
                text: lang.t("dont_ask_again")
                tristate: false
            }
            GText {
                Layout.fillWidth: true
                text: lang.t("tab_warning_preferences_hint")
                basePixelSize: 11
                baseColor: AppTheme.textMuted
                wrapMode: Text.WordWrap
            }
            RowLayout {
                Layout.alignment: Qt.AlignRight
                spacing: 8
                GModalButton {
                    objectName: "closeTabsNoButton"
                    text: lang.t("confirm_no")
                    onClicked: root.resolveTabClose(false)
                }
                GModalButton {
                    objectName: "closeTabsYesButton"
                    text: lang.t("confirm_yes")
                    primary: true
                    onClicked: root.resolveTabClose(true)
                }
            }
        }
    }

    GModalPopup {
        id: closeTerminalsPopup
        objectName: "closeTerminalsPopup"
        property var programs: []
        parent: Overlay.overlay
        anchors.centerIn: parent
        width: Math.min(460, root.width - 48)
        height: closeTerminalsContent.implicitHeight + topPadding + bottomPadding
        closePolicy: Popup.CloseOnEscape
        onClosed: if (!root.terminalCloseApproved) root.tabCloseApproved = false
        background: GModalSurface { sourceItem: mainShell }
        contentItem: ColumnLayout {
            id: closeTerminalsContent
            spacing: 14
            GText {
                Layout.fillWidth: true
                text: lang.language === "tr" ? "Terminalde çalışan iş var" : "A program is running in the terminal"
                typographyRole: "subtitle"
                basePixelSize: 18
                baseBold: true
                baseColor: AppTheme.text
                wrapMode: Text.WordWrap
            }
            GText {
                Layout.fillWidth: true
                text: lang.language === "tr"
                    ? "\"" + closeTerminalsPopup.programs.join(", ") + "\" hâlâ çalışıyor. Lurviko kapatılırsa sonlandırılacak. Yine de kapatılsın mı?"
                    : "\"" + closeTerminalsPopup.programs.join(", ") + "\" is still running and will be stopped if Lurviko quits. Quit anyway?"
                basePixelSize: 13
                baseColor: AppTheme.textMuted
                wrapMode: Text.WordWrap
            }
            RowLayout {
                Layout.alignment: Qt.AlignRight
                spacing: 8
                GModalButton {
                    objectName: "closeTerminalsNoButton"
                    text: lang.t("confirm_no")
                    onClicked: root.resolveTerminalClose(false)
                }
                GModalButton {
                    objectName: "closeTerminalsYesButton"
                    text: lang.language === "tr" ? "Kapat" : "Quit"
                    primary: true
                    onClicked: root.resolveTerminalClose(true)
                }
            }
        }
    }

    // Shells live here so they outlive the browser page (Discover destroys it).
    TerminalDock {
        id: appTerminalDock
        objectName: "terminalDock"
        lang: root.appLang
    }

    // The terminal badge: back to the files, with the panel open.
    function restoreTerminal() {
        const page = stack.currentItem
        if (root.browsingFiles && typeof page.showTerminalPanel === "function") {
            page.showTerminalPanel()
            return
        }
        const term = appTerminalDock.panel ? appTerminalDock.panel.activeTerminal : null
        const directory = term ? (term.currentDirectory || term.initialDirectory) : ""
        const target = directory.length ? directory : root.homeForwardLocation
        if (!target.length) return
        root.browse(target)
        Qt.callLater(function() {
            const browser = stack.currentItem
            if (browser && typeof browser.showTerminalPanel === "function")
                browser.showTerminalPanel()
        })
    }

    function pushBrowser(location) {
        // The shared header changes the workspace's available height. Settle
        // that layout in one frame instead of resizing an outgoing home page
        // while it is still visible in a slide transition.
        const current = stack.currentItem
        const operation = current && current.headerHeight !== undefined
            ? StackView.PushTransition : StackView.Immediate
        stack.push(browseComponent, { initialLocation: location }, operation)
    }

    function popPage(target) {
        const current = stack.currentItem
        const sameChrome = !!(current && current.headerHeight !== undefined)
            === !!(target && target.headerHeight !== undefined)
        stack.pop(target, sameChrome ? StackView.PopTransition : StackView.Immediate)
    }

    function browse(location) {
        if (!location || location.length === 0)
            return
        sidebarLocation = location
        quickAccessModel.setLastLocation(location)
        const current = stack.currentItem
        if (current && typeof current.navigateCurrentTab === "function") {
            current.navigateCurrentTab(location)
            return
        }
        homeForwardLocation = location
        pushBrowser(location)
    }

    function openInNewTab(location) {
        if (!location || location.length === 0)
            return
        sidebarLocation = location
        quickAccessModel.setLastLocation(location)
        const current = stack.currentItem
        if (current && typeof current.addTab === "function") {
            current.addTab(location)
            return
        }
        homeForwardLocation = location
        pushBrowser(location)
    }

    function handleExternalOpen(location) {
        if (!location || location.length === 0)
            return
        sidebarLocation = location
        if (waitingForExternalLocation) {
            waitingForExternalLocation = false
            homeForwardLocation = location
            stack.replace(browseComponent, { initialLocation: location }, StackView.Immediate)
            return
        }
        const current = stack.currentItem
        if (current && typeof current.currentTabLocation === "function"
                && current.currentTabLocation() === location) {
            current.navigateCurrentTab(location)
            return
        }
        // Plasma/file-association requests must never replace the user's
        // current tab. They arrive as new tabs in the already-running window.
        openInNewTab(location)
    }

    function handleInitialExternalReveal(location, itemUrl) {
        if (!location || !location.length || !itemUrl || !itemUrl.length)
            return
        sidebarLocation = location
        const current = stack.currentItem
        if (current && current.activePane) {
            current.activePane.revealExternalItem(location, itemUrl)
            return
        }
        Qt.callLater(function() {
            const page = stack.currentItem
            if (page && page.activePane)
                page.activePane.revealExternalItem(location, itemUrl)
        })
    }

    function handleExternalReveal(location, itemUrl) {
        if (!location || !location.length || !itemUrl || !itemUrl.length)
            return
        sidebarLocation = location
        const revealKey = location + "|" + itemUrl
        const now = Date.now()
        // File dialogs and KIO can repeat the same request while a cold
        // process is still becoming visible. Treat those clicks as one open.
        if (revealKey === lastExternalRevealKey && now - lastExternalRevealTime < 1800)
            return
        lastExternalRevealKey = revealKey
        lastExternalRevealTime = now
        if (waitingForExternalLocation) {
            waitingForExternalLocation = false
            homeForwardLocation = location
            stack.replace(browseComponent, { initialLocation: location }, StackView.Immediate)
            Qt.callLater(function() {
                const startupPage = stack.currentItem
                if (startupPage && startupPage.activePane)
                    startupPage.activePane.revealExternalItem(location, itemUrl)
            })
            return
        }
        const current = stack.currentItem
        if (current && typeof current.revealInNewTab === "function") {
            current.revealInNewTab(location, itemUrl)
            return
        }
        pushBrowser(location)
        Qt.callLater(function() {
            const browsePage = stack.currentItem
            if (browsePage && browsePage.activePane)
                browsePage.activePane.revealExternalItem(location, itemUrl)
        })
    }

    function searchHome(query) {
        const q = (query || "").trim()
        if (!q.length)
            return
        const home = StandardPaths.writableLocation(StandardPaths.HomeLocation)
        const current = stack.currentItem
        if (current && current.activePane && typeof current.activePane.startSearch === "function") {
            current.activePane.startSearch(q, true)
            return
        }
        pushBrowser(home)
        Qt.callLater(function() {
            const page = stack.currentItem
            if (page && page.activePane && typeof page.activePane.startSearch === "function")
                page.activePane.startSearch(q, true)
        })
    }

    function openContentCategory(key, title, iconName) {
        if (!key || !key.length)
            return
        if (key === "private") {
            sidebarLocation = "private:/"
            homeForwardLocation = ""
            stack.push(privateVaultComponent)
            return
        }
        const location = "category:/" + key
        sidebarLocation = location
        homeForwardLocation = location
        pushBrowser(location)
    }

    function showHome() {
        sidebarLocation = ""
        const current = stack.currentItem
        if (current && typeof current.currentTabLocation === "function") {
            const location = current.currentTabLocation()
            if (location && location.length)
                homeForwardLocation = location
        }
        waitingForExternalLocation = false
        if (stack.depth > 1)
            popPage(stack.get(0))
        else if (current && typeof current.currentTabLocation === "function")
            stack.replace(homeComponent, StackView.Immediate)
    }

    function homeForward() {
        if (homeForwardLocation.length)
            browse(homeForwardLocation)
    }

    // One background continues from navigation through the sidebar and files.
    // Qt translucency is painted once; embedded panels stay transparent.
    Rectangle {
        id: unifiedBrowserSurface
        objectName: "unifiedBrowserSurface"
        visible: browserChromeHost.visible
        x: AppTheme.sidebarAutoHide ? 0 : mainShell.x
        y: mainShell.y + (stack.currentItem && stack.currentItem.tabStripHeight !== undefined
            ? stack.currentItem.tabStripHeight : 0)
        width: mainShell.width + (AppTheme.sidebarAutoHide ? mainShell.x : 0)
        height: Math.max(0, mainShell.y + mainShell.height - y)
        topLeftRadius: AppTheme.sidebarAutoHide ? 0 : 12
        topRightRadius: 12
        bottomLeftRadius: AppTheme.sidebarAutoHide ? 0 : AppTheme.panelRadius
        bottomRightRadius: AppTheme.panelRadius
        color: stack.currentItem && stack.currentItem.navigationColor !== undefined
            ? stack.currentItem.navigationColor : AppTheme.workspace
    }

    ColumnLayout {
        id: mainShell
        anchors.fill: parent
        anchors.margins: AppTheme.shellMargin
        anchors.topMargin: browserChromeHost.visible ? 4 : AppTheme.shellMargin
        spacing: 0
        Item {
            id: browserChromeHost
            objectName: "browserChromeHost"
            Layout.fillWidth: true
            Layout.preferredHeight: stack.currentItem && stack.currentItem.headerHeight !== undefined
                ? stack.currentItem.headerHeight : 0
            visible: stack.currentItem && stack.currentItem.headerHeight !== undefined
        }
        RowLayout {
            id: shellLayout
            Layout.fillWidth: true
            Layout.fillHeight: true
            Layout.leftMargin: AppTheme.sidebarAutoHide ? -AppTheme.shellMargin : 0
            // Pages without a path bar (Discover) let the workspace rise into the
            // navigation row; the sidebar column stays below its buttons.
            // A narrow sidebar (icon rail, auto-hide) would leave content under the buttons.
            readonly property real chromeOverlap: browserChromeHost.visible && stack.currentItem
                && stack.currentItem.chromeOverlap !== undefined
                && shellLayout.x + workspaceShell.x >= stack.currentItem.chromeButtonsExtent
                ? stack.currentItem.chromeOverlap : 0
            Layout.topMargin: -chromeOverlap
            spacing: browserChromeHost.visible ? 0 : 4

            SidebarShell {
                id: appSidebar
                unifiedSurface: browserChromeHost.visible
                discoverAlignY: root.homeClockY
                Layout.topMargin: shellLayout.chromeOverlap
                Layout.preferredWidth: implicitWidth
                Layout.minimumWidth: implicitWidth
                Layout.maximumWidth: implicitWidth
                Layout.fillHeight: true
                lang: lang
                favoritesModel: favoritesModel
                storageModel: storageModel
                musicPlayer: globalMusicPlayer
                videoPlayer: root.videoPlayer
                // Read the location from the panel that is actually on screen.
                // A freshly constructed BrowserPane starts at Home for one frame;
                // keeping a separate cached value made that transient path stick.
                currentLocation: {
                    const currentPage = stack ? stack.currentItem : null
                    return currentPage && currentPage.visibleLocation !== undefined
                            ? currentPage.visibleLocation : ""
                }
                onHomeRequested: root.showHome()
                onLocationRequested: function(location) { root.browse(location) }
                onLocationNewTabRequested: function(location) { root.openInNewTab(location) }
                onFolderIconChanged: function(path) {
                    const current = stack.currentItem
                    if (current && current.activePane && typeof current.activePane.refreshDirectory === "function")
                        current.activePane.refreshDirectory()
                }
            }

            Rectangle {
                id: workspaceShell
                objectName: "workspaceShell"
                Layout.fillWidth: true
                Layout.fillHeight: true
                radius: browserChromeHost.visible ? 0 : AppTheme.panelRadius
                color: browserChromeHost.visible ? "transparent" : AppTheme.workspace
                border.color: AppTheme.border
                border.width: browserChromeHost.visible ? 0 : 1
                clip: true

                StackView {
                    id: stack
                    objectName: "pageStack"
                    anchors.fill: parent
                    anchors.margins: browserChromeHost.visible ? 0 : 1
                    clip: true
                    initialItem: root.launchLocation.length > 0
                                 ? browseComponent
                                 : (root.waitingForExternalLocation ? externalWaitComponent : homeComponent)
    
                    pushEnter: Transition {
                        ParallelAnimation {
                            NumberAnimation { property: "opacity"; from: 0; to: 1; duration: 170 }
                            NumberAnimation { property: "x"; from: 20; to: 0; duration: 170; easing.type: Easing.OutCubic }
                        }
                    }
                    pushExit: Transition { NumberAnimation { property: "opacity"; from: 1; to: 0.88; duration: 120 } }
                    popEnter: Transition { NumberAnimation { property: "opacity"; from: 0.88; to: 1; duration: 140 } }
                    popExit: Transition {
                        ParallelAnimation {
                            NumberAnimation { property: "opacity"; from: 1; to: 0; duration: 150 }
                            NumberAnimation { property: "x"; from: 0; to: 20; duration: 150 }
                        }
                    }
                }

                Loader {
                    id: embeddedMusicLoader
                    z: 400
                    anchors.fill: parent
                    anchors.margins: 1
                    active: root.musicExpanded && root.sidebarLocation === "category:/music"
                            && globalMusicPlayer.opened
                    sourceComponent: MusicExpandedView {
                        width: embeddedMusicLoader.width
                        height: embeddedMusicLoader.height
                        player: globalMusicPlayer
                        lang: root.appLang
                        backdropSource: stack
                        sideTab: root.embeddedMusicSideTab
                        showRemainingTime: root.embeddedMusicRemainingTime
                        onSideTabChanged: root.embeddedMusicSideTab = sideTab
                        onShowRemainingTimeChanged: root.embeddedMusicRemainingTime = showRemainingTime
                        onCloseRequested: root.musicExpanded = false
                        onMinimizeRequested: root.minimizeExpandedMusic()
                        onDetachRequested: root.openDetachedMusic()
                        onAttachRequested: root.openExpandedMusic()
                    }
                }
            }

            // Second half of the workspace while a video plays in split view.
            // It is outside the page stack, so every page keeps the video.
            Item {
                id: videoSplitSlot
                objectName: "videoSplitSlot"
                readonly property real available: Math.max(0, shellLayout.width - appSidebar.width)
                readonly property int smallestVideo: 280
                // Two file panes need more than one; pages say what they need.
                readonly property real smallestPage: stack.currentItem && stack.currentItem.minimumPageWidth !== undefined
                    ? stack.currentItem.minimumPageWidth : 590
                readonly property bool hasRoom: available - smallestPage >= smallestVideo
                visible: root.videoPlayer !== null && root.videoPlayer.visible
                         && root.videoPlayer.presentation === "split" && hasRoom
                Layout.fillHeight: true
                Layout.topMargin: shellLayout.chromeOverlap
                Layout.preferredWidth: Math.round(Math.max(smallestVideo, Math.min(available - smallestPage,
                                                  available * windowSettings.videoSplitRatio)))
                Layout.minimumWidth: Layout.preferredWidth
                Layout.maximumWidth: Layout.preferredWidth

                Item {
                    id: videoSplitArea
                    anchors.fill: parent
                    anchors.leftMargin: 10
                    anchors.rightMargin: 8
                    anchors.topMargin: 8
                    anchors.bottomMargin: 8
                }
                MouseArea {
                    id: videoSplitHandle
                    objectName: "videoSplitHandle"
                    width: 10
                    height: parent.height
                    hoverEnabled: true
                    preventStealing: true
                    cursorShape: Qt.SplitHCursor
                    onPositionChanged: function(mouse) {
                        if (!pressed || videoSplitSlot.available <= 0) return
                        const right = videoSplitSlot.x + videoSplitSlot.width
                        const left = mapToItem(shellLayout, mouse.x, 0).x - width / 2
                        windowSettings.videoSplitRatio = Math.max(0.2, Math.min(0.75,
                            (right - left) / videoSplitSlot.available))
                    }
                    Rectangle {
                        anchors.centerIn: parent
                        width: 3
                        height: 42
                        radius: 2
                        color: videoSplitHandle.pressed || videoSplitHandle.containsMouse
                               ? AppTheme.accent : AppTheme.borderStrong
                    }
                }
            }
        }
    }

    // The selected tab and the page border form a single, continuous path.
    // Two separately antialiased strokes used to leave gaps at the tab feet,
    // particularly at fractional DPI and after dynamically adding a tab.
    // This Shape owns the selected outline; FluidTabSurface only paints its
    // fill while joined. Unselected/standalone tabs retain their own outline.
    Shape {
        id: activePageOutline
        objectName: "activePageOutline"
        z: 60
        x: unifiedBrowserSurface.x
        y: mainShell.y
        width: unifiedBrowserSurface.width
        height: mainShell.height
        visible: browserChromeHost.visible && activeTab !== null && width > 0 && height > 0
        preferredRendererType: Shape.CurveRenderer
        antialiasing: true

        readonly property real inset: 0.65
        readonly property real topLeftCorner: AppTheme.sidebarAutoHide ? 0 : 12
        readonly property real bottomLeftCorner: AppTheme.sidebarAutoHide ? 0 : AppTheme.panelRadius
        readonly property real topRightCorner: 12
        readonly property real bottomRightCorner: AppTheme.panelRadius
        readonly property Item activeTab: stack.currentItem
                && stack.currentItem.activeTabSurface !== undefined
                ? stack.currentItem.activeTabSurface : null
        // Reading this forces reevaluation during horizontal tab scrolling.
        readonly property real tabScrollPosition: stack.currentItem
                && stack.currentItem.activeTabScrollPosition !== undefined
                ? stack.currentItem.activeTabScrollPosition : 0
        // Position of the tab viewport in its page, which shifts when the tab
        // strip's scroll arrows show or hide.
        readonly property real tabStripOffset: stack.currentItem
                && stack.currentItem.activeTabStripOffset !== undefined
                ? stack.currentItem.activeTabStripOffset : 0
        readonly property point tabOrigin: {
            if (!activeTab) return Qt.point(0, 0)
            // mapToItem() alone does not register ancestor position changes as
            // QML binding dependencies. In compact mode the shared outline's
            // left edge moves to x=0 while the header/tab strip stays inset.
            // Read the outline's actual x/y explicitly so its geometry updates
            // on collapse, expand and restored compact startup without a tab click.
            const scroll = tabScrollPosition
            const stripOffset = tabStripOffset
            // Nor does it track the tab's own slot: a new tab's delegate is
            // created at x=0 and placed by its Row one polish later. Without
            // this read the outline stayed on the first tab after "switch to
            // newly opened tab" until the strip happened to scroll.
            const slot = activeTab.parent
            const placement = slot ? slot.x + slot.y : 0
            const scenePosition = activeTab.mapToItem(root.contentItem, 0, 0)
            return Qt.point(scenePosition.x - activePageOutline.x + scroll * 0 + placement * 0 + stripOffset * 0,
                            scenePosition.y - activePageOutline.y)
        }
        readonly property real tabLeft: tabOrigin.x
        readonly property real tabRight: tabLeft + (activeTab ? activeTab.width : 0)
        readonly property real tabTop: tabOrigin.y
        // The join line uses the EXACT bottom of the tab, not a rounded or
        // independently inset page-top coordinate.
        readonly property real tabBaseline: tabTop + (activeTab ? activeTab.base : 0)
        readonly property real footWidth: activeTab ? activeTab.footWidth : 0
        readonly property real lowerRadius: activeTab ? activeTab.lowerRadius : 0
        readonly property real tangentRun: activeTab ? activeTab.tangentRun : 0
        readonly property real tangentRise: activeTab ? activeTab.tangentRise : 0
        readonly property real wing: activeTab ? activeTab.wing : 0
        readonly property real sideInset: activeTab ? activeTab.sideInset : 0
        readonly property real corner: activeTab ? activeTab.corner : 0
        readonly property real capTop: activeTab ? activeTab.capTop : 0
        readonly property color strokeColor: activeTab
                ? activeTab.outlineColor : AppTheme.activeTabOutline
        readonly property real lineWidth: activeTab && activeTab.administrator ? 0.8 : 1

        ShapePath {
            strokeColor: activePageOutline.strokeColor
            strokeWidth: activePageOutline.lineWidth
            fillColor: "transparent"
            // Left tab foot -> the entire selected tab contour -> right foot.
            startX: activePageOutline.tabLeft
            startY: activePageOutline.tabBaseline
            PathCubic {
                x: activePageOutline.tabLeft + activePageOutline.wing - activePageOutline.sideInset
                y: activePageOutline.tabBaseline - activePageOutline.lowerRadius
                control1X: activePageOutline.tabLeft + activePageOutline.footWidth / 2
                control1Y: activePageOutline.tabBaseline
                control2X: activePageOutline.tabLeft + activePageOutline.footWidth - activePageOutline.tangentRun
                control2Y: activePageOutline.tabBaseline - activePageOutline.lowerRadius + activePageOutline.tangentRise
            }
            PathLine {
                x: activePageOutline.tabLeft + activePageOutline.wing
                y: activePageOutline.tabTop + activePageOutline.capTop + activePageOutline.corner
            }
            PathCubic {
                x: activePageOutline.tabLeft + activePageOutline.wing + activePageOutline.corner
                y: activePageOutline.tabTop + activePageOutline.capTop
                control1X: activePageOutline.tabLeft + activePageOutline.wing + activePageOutline.tangentRun
                control1Y: activePageOutline.tabTop + activePageOutline.capTop
                           + activePageOutline.corner - activePageOutline.tangentRise
                control2X: activePageOutline.tabLeft + activePageOutline.wing + activePageOutline.corner / 2
                control2Y: activePageOutline.tabTop + activePageOutline.capTop
            }
            PathLine {
                x: activePageOutline.tabRight - activePageOutline.wing - activePageOutline.corner
                y: activePageOutline.tabTop + activePageOutline.capTop
            }
            PathCubic {
                x: activePageOutline.tabRight - activePageOutline.wing
                y: activePageOutline.tabTop + activePageOutline.capTop + activePageOutline.corner
                control1X: activePageOutline.tabRight - activePageOutline.wing - activePageOutline.corner / 2
                control1Y: activePageOutline.tabTop + activePageOutline.capTop
                control2X: activePageOutline.tabRight - activePageOutline.wing - activePageOutline.tangentRun
                control2Y: activePageOutline.tabTop + activePageOutline.capTop
                           + activePageOutline.corner - activePageOutline.tangentRise
            }
            PathLine {
                x: activePageOutline.tabRight - activePageOutline.wing + activePageOutline.sideInset
                y: activePageOutline.tabBaseline - activePageOutline.lowerRadius
            }
            PathCubic {
                x: activePageOutline.tabRight
                y: activePageOutline.tabBaseline
                control1X: activePageOutline.tabRight - activePageOutline.footWidth + activePageOutline.tangentRun
                control1Y: activePageOutline.tabBaseline - activePageOutline.lowerRadius + activePageOutline.tangentRise
                control2X: activePageOutline.tabRight - activePageOutline.footWidth / 2
                control2Y: activePageOutline.tabBaseline
            }
            // Continue around the entire page without starting a second path.
            PathLine {
                x: activePageOutline.width - activePageOutline.topRightCorner - activePageOutline.inset
                y: activePageOutline.tabBaseline
            }
            PathQuad {
                x: activePageOutline.width - activePageOutline.inset
                y: activePageOutline.tabBaseline + activePageOutline.topRightCorner
                controlX: activePageOutline.width - activePageOutline.inset
                controlY: activePageOutline.tabBaseline
            }
            PathLine {
                x: activePageOutline.width - activePageOutline.inset
                y: activePageOutline.height - activePageOutline.bottomRightCorner - activePageOutline.inset
            }
            PathQuad {
                x: activePageOutline.width - activePageOutline.bottomRightCorner - activePageOutline.inset
                y: activePageOutline.height - activePageOutline.inset
                controlX: activePageOutline.width - activePageOutline.inset
                controlY: activePageOutline.height - activePageOutline.inset
            }
            PathLine {
                x: activePageOutline.bottomLeftCorner + activePageOutline.inset
                y: activePageOutline.height - activePageOutline.inset
            }
            PathQuad {
                x: activePageOutline.inset
                y: activePageOutline.height - activePageOutline.bottomLeftCorner - activePageOutline.inset
                controlX: activePageOutline.inset
                controlY: activePageOutline.height - activePageOutline.inset
            }
            PathLine {
                x: activePageOutline.inset
                y: activePageOutline.tabBaseline + activePageOutline.topLeftCorner
            }
            PathQuad {
                x: activePageOutline.topLeftCorner + activePageOutline.inset
                y: activePageOutline.tabBaseline
                controlX: activePageOutline.inset
                controlY: activePageOutline.tabBaseline
            }
            PathLine {
                x: activePageOutline.tabLeft
                y: activePageOutline.tabBaseline
            }
        }
    }

    // Native top-level Window; closing it does NOT destroy the shared player.
    Window {
        id: musicDetachedWindow
        // An independent taskbar window, not a transient child of the browser.
        transientParent: null
        flags: Qt.Window
        property int restoreVisibility: Window.Windowed
        onVisibilityChanged: {
            if (visibility === Window.Windowed || visibility === Window.Maximized
                    || visibility === Window.FullScreen)
                restoreVisibility = visibility
        }
        title: "Lurviko — " + (globalMusicPlayer.currentTitle || "Music")
        width: 1140
        height: 770
        minimumWidth: 780
        minimumHeight: 540
        visible: root.musicDetached && globalMusicPlayer.opened
        color: AppTheme.useQtTheme ? "transparent" : AppTheme.workspace
        Rectangle {
            objectName: "detachedDesktopBackdrop"
            anchors.fill: parent
            visible: AppTheme.useQtTheme
            color: AppTheme.background
        }
        DesktopWindowEffects {
            window: musicDetachedWindow
            enabled: AppTheme.translucentWindow
        }
        onClosing: function(close) {
            root.musicDetached = false
        }
        Loader {
            id: detachedMusicLoader
            anchors.fill: parent
            active: root.musicDetached && globalMusicPlayer.opened
            sourceComponent: MusicExpandedView {
                width: detachedMusicLoader.width
                height: detachedMusicLoader.height
                player: globalMusicPlayer
                lang: root.appLang
                detached: true
                sideTab: root.detachedMusicSideTab
                showRemainingTime: root.detachedMusicRemainingTime
                onSideTabChanged: root.detachedMusicSideTab = sideTab
                onShowRemainingTimeChanged: root.detachedMusicRemainingTime = showRemainingTime
                onCloseRequested: root.musicDetached = false
                onMinimizeRequested: root.minimizeExpandedMusic()
                onDetachRequested: root.openDetachedMusic()
                onAttachRequested: root.attachDetachedMusic()
            }
        }
    }

    readonly property var activeMusicDockHost: {
        const page = stack.currentItem
        const pane = page && page.activePane ? page.activePane : null
        if (!pane || !pane.musicDockHost || !pane.musicDockHost.visible)
            return null
        return pane.musicDockHost
    }

    readonly property var activeMusicPlayerArea: {
        const page = stack.currentItem
        const pane = page && page.activePane ? page.activePane : null
        return pane && pane.musicPlayerArea ? pane.musicPlayerArea : null
    }

    MusicPlayer {
        id: globalMusicPlayer
        contentIndexSource: root.appContentIndex
        z: 12000
        embeddedMode: root.activeMusicDockHost !== null && root.activeMusicDockHost.embeddedPlayer
        expandedPresentation: root.musicExpanded && root.sidebarLocation === "category:/music"
        onRequestNormal: root.openNormalMusic()
        onRequestExpanded: root.openExpandedMusic()
        onRequestDetached: root.openDetachedMusic()
        onRequestClose: {
            root.musicExpanded = false
            root.musicDetached = false
        }
        x: {
            const host = root.activeMusicDockHost || root.activeMusicPlayerArea
            if (!host)
                return shellLayout.x + workspaceShell.x + workspaceShell.border.width
            // Explicit reads keep this binding live across pane/layout changes.
            const revision = host.x + host.y + host.width + host.height
                             + (stack.currentItem ? stack.currentItem.x : 0)
            return host.mapToItem(root.contentItem, 0, 0).x
        }
        y: {
            const host = root.activeMusicDockHost
            if (!host)
                return root.height - implicitHeight - 14
            const revision = host.x + host.y + host.width + host.height
                             + (stack.currentItem ? stack.currentItem.y : 0)
            return host.mapToItem(root.contentItem, 0, 0).y
        }
        width: {
            const host = root.activeMusicDockHost || root.activeMusicPlayerArea
            return host ? host.width : Math.max(1, root.width - x - AppTheme.shellMargin
                                                   - (videoSplitSlot.visible ? videoSplitSlot.width : 0))
        }
        height: implicitHeight
        lang: root.appLang
    }

    MediaSession {
        id: mprisController
        musicPlayer: globalMusicPlayer
        videoPlayer: root.activeVideoViewer
    }

    Connections {
        target: mprisController
        function onRaiseRequested() {
            root.show()
            root.raise()
            root.requestActivate()
        }
        function onQuitRequested() { root.close() }
    }

    Connections {
        target: googleDrive
        function onOperationFinished(success, message) {
            globalToastLabel.text = lang.localizeMessage(message)
            globalToast.open()
        }
    }

    Connections {
        target: oneDrive
        function onOperationFinished(success, message) {
            globalToastLabel.text = lang.localizeMessage(message)
            globalToast.open()
        }
    }

    Connections {
        target: storageModel
        function onMountOperationFinished(success, mountedNow, detail) {
            var base = success
                    ? (mountedNow ? lang.t("disk_mounted") : lang.t("disk_unmounted"))
                    : (mountedNow ? lang.t("mount_failed") : lang.t("unmount_failed"))
            globalToastLabel.text = (!success && detail && detail.length) ? base + " · " + detail : base
            globalToast.open()
        }
    }

    // Disk images: udisks events already refresh StorageModel, so reuse them
    // to keep the mounted-image list in sync with mounts done elsewhere.
    Connections {
        target: storageModel
        function onTotalsChanged() { DiskImages.refresh() }
    }

    Connections {
        target: DiskImages
        function onOperationStarted(mounting, imageName) {
            globalToastLabel.text = (mounting ? lang.t("image_mounting") : lang.t("image_unmounting"))
                                    + " " + imageName
            globalToastTimer.interval = 2800
            globalToast.open()
            globalToastTimer.restart()
        }
        function onOperationFinished(success, mountedNow, imageName, detail, mountPoint) {
            var base = success
                    ? (mountedNow ? lang.t("image_mounted") : lang.t("image_unmounted"))
                    : (mountedNow ? lang.t("image_mount_failed") : lang.t("image_unmount_failed"))
            var text = base + " · " + imageName
            if (!success && detail && detail.length)
                text += "\n" + (detail.length > 110 ? detail.substring(0, 107) + "…" : detail)
            globalToastLabel.text = text
            // Failures carry a reason; give it more time on screen.
            globalToastTimer.interval = success ? 2800 : 6000
            globalToast.open()
            globalToastTimer.restart()
        }
    }

    Popup {
        id: globalToast
        objectName: "globalToast"
        x: root.width - width - 26
        y: root.height - height - 26
        width: Math.min(380, Math.max(190, globalToastLabel.implicitWidth + 42))
        height: globalToastLabel.text.length > 70 ? 84 : 54
        z: 11000
        closePolicy: Popup.NoAutoClose
        background: GPopupSurface { popup: globalToast; radius: 18; border.color: AppTheme.accentBorder }
        contentItem: GText {
        typographyRole: "menu"
            id: globalToastLabel
            baseColor: AppTheme.text
            basePixelSize: 12
            horizontalAlignment: Text.AlignHCenter
            verticalAlignment: Text.AlignVCenter
            wrapMode: Text.WordWrap
        }
        onOpened: globalToastTimer.restart()
    }
    Timer { id: globalToastTimer; interval: 2800; onTriggered: { globalToast.close(); interval = 2800 } }

    Timer {
        interval: 6000
        running: root.waitingForExternalLocation
        repeat: false
        onTriggered: {
            if (!root.waitingForExternalLocation)
                return
            root.waitingForExternalLocation = false
            stack.replace(homeComponent)
        }
    }

    // One canonical renderer and one auto-hide/completion state for every job.
    // The cards were lifted out of BrowserPane, not recreated as vault UI.
    OperationToastLayer {
        id: operationToastLayer
        objectName: "unifiedOperationToastLayer"
        // ApplicationWindow's popup overlay is guaranteed to render above
        // the workspace/StackView. A high z on contentItem alone is not:
        // modal/overlay stacking can otherwise hide the transfer cards while
        // the separate status-bar compact indicator remains functional.
        parent: Overlay.overlay
        // A video playing in the corner must not cover the transfer cards.
        z: root.videoPlayer && root.videoPlayer.overWorkspace ? 1 : 0
        anchors.fill: parent
        lang: root.appLang
        presentation: unifiedOperationPresentation
        operationSources: root.allOperationSources
        backdropSource: stack
        bottomMargin: root.browsingFiles ? 60 : 26
        onVaultDismissed: root.vaultCompletionVisible = false
    }

    // BrowserPane has its own status-bar badge. Home and Private Vault show
    // exactly the same badge here when the shared card is minimized.
    GToolButton {
        id: unifiedOperationCompactBadge
        objectName: "unifiedOperationCompactBadge"
        z: 30001
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        anchors.rightMargin: 26
        anchors.bottomMargin: 16
        // Browser pages show the same shared presentation in their status bar,
        // jobs adopted from a closed page included; a second badge here
        // duplicated it after returning from Discover to a folder.
        visible: unifiedOperationPresentation.activeCount > 0 && !root.browsingFiles
        implicitWidth: Math.max(48, implicitContentWidth + leftPadding + rightPadding); implicitHeight: 24
        leftPadding: 6; rightPadding: 6; topPadding: 2; bottomPadding: 2
        text: unifiedOperationPresentation.compactLabel
        basePixelSize: 10
        icon.width: 13; icon.height: 13
        icon.source: AppTheme.icon(unifiedOperationPresentation.minimized ? "paste-queue.svg" : "music-minimize.svg")
        primary: unifiedOperationPresentation.minimized
        onClicked: unifiedOperationPresentation.toggle()
        GToolTip {
            text: root.appLang.t(unifiedOperationPresentation.minimized ? "operation_restore" : "operation_minimize")
        }
    }

    // Discover and the vault show the minimized terminal next to the job badge.
    GToolButton {
        id: terminalCompactBadge
        objectName: "terminalCompactBadge"
        z: 30001
        anchors.right: unifiedOperationCompactBadge.visible ? unifiedOperationCompactBadge.left : parent.right
        anchors.bottom: parent.bottom
        anchors.rightMargin: unifiedOperationCompactBadge.visible ? 6 : 26
        anchors.bottomMargin: 16
        visible: appTerminalDock.busy && !root.browsingFiles
        implicitWidth: Math.max(48, implicitContentWidth + leftPadding + rightPadding); implicitHeight: 24
        leftPadding: 6; rightPadding: 6; topPadding: 2; bottomPadding: 2
        text: appTerminalDock.runningPrograms.join(", ")
        basePixelSize: 10
        icon.width: 13; icon.height: 13
        icon.source: AppTheme.icon("menu-terminal.svg")
        primary: true
        onClicked: root.restoreTerminal()
        GToolTip { text: lang.language === "tr" ? "Terminali göster" : "Show the terminal" }
    }

    Component {
        id: homeComponent
        HomePage {
            headerHost: browserChromeHost
            // Remember where the Home clock sits; the icon-only rail keeps its
            // Discover button on that line on every page.
            onClockAnchorYChanged: if (clockAnchorY >= 0) root.homeClockY = clockAnchorY
            updateChecker: appUpdates
            operationPresentation: unifiedOperationPresentation
            storageModel: root.appStorage
            favoritesModel: root.appFavorites
            quickAccessModel: root.appQuickAccess
            contentIndexModel: root.appContentIndex
            lang: root.appLang
            cloudAuth: root.appCloudAuth
            cloudIntegrationPreferences: root.appCloudIntegrationPreferences
            onWatermarkEditorRequested: appSidebar.openWatermarkEditor()
            privateVault: root.appPrivateVault
            onBrowseRequested: function(location) { root.browse(location) }
            onBrowseNewTabRequested: function(location) { root.openInNewTab(location) }
            onBackNavigationRequested: { }
            onForwardNavigationRequested: root.homeForward()
            onSearchRequested: function(query) { root.searchHome(query) }
            onCategoryRequested: function(key, title, iconName) { root.openContentCategory(key, title, iconName) }
        }
    }

    Component {
        id: privateVaultComponent
        PrivateVaultPage {
            headerHost: browserChromeHost
            lang: root.appLang
            vault: root.appPrivateVault
            musicPlayer: globalMusicPlayer
            onBrowseNewTabRequested: function(location) { root.openInNewTab(location) }
            onCloseRequested: {
                root.sidebarLocation = ""
                if (stack.depth > 1)
                    root.popPage(stack.get(stack.depth - 2))
                else
                    stack.replace(homeComponent)
            }
        }
    }

    Component {
        id: externalWaitComponent
        Rectangle {
            color: AppTheme.workspace
            radius: Math.max(0, AppTheme.panelRadius - 1)
            antialiasing: true
            Column {
                anchors.centerIn: parent
                spacing: 14
                GBusyIndicator {
                    anchors.horizontalCenter: parent.horizontalCenter
                    running: true
                    width: 42
                    height: 42
                }
                GText {
                    anchors.horizontalCenter: parent.horizontalCenter
                    text: root.appLang.language === "tr"
                          ? "Dizin isteği bekleniyor…"
                          : "Waiting for folder request…"
                    baseColor: AppTheme.text
                    basePixelSize: 14
                    baseFontWeight: Font.DemiBold
                }
            }
        }
    }

    Component {
        id: browseComponent
        BrowsePage {
            headerHost: browserChromeHost
            operationPresentation: unifiedOperationPresentation
            terminalDock: appTerminalDock
            initialLocation: root.homeForwardLocation
            privateVault: root.appPrivateVault
            lang: root.appLang
            contentIndexModel: root.appContentIndex
            musicPlayer: globalMusicPlayer
            favoritesModel: root.appFavorites
            quickAccessModel: root.appQuickAccess
            adminEditor: root.appAdminEditor
            cloudAuth: root.appCloudAuth
            cloudIntegrationPreferences: root.appCloudIntegrationPreferences
            googleDrive: root.appGoogleDrive
            oneDrive: root.appOneDrive
            onBackRequested: function(lastLocation) {
                if (lastLocation && lastLocation.length)
                    root.homeForwardLocation = lastLocation
                // A window that was opened directly on a folder starts with
                // BrowsePage as StackView depth 1. Popping that only page used
                // to tear down the browser (and all of its tabs) and bounce to
                // Discover. Only return to Discover when there is an actual
                // page underneath this BrowsePage.
                if (stack.depth > 1) {
                    root.sidebarLocation = ""
                    root.popPage(stack.get(stack.depth - 2))
                }
            }
            onWatermarkEditorRequested: appSidebar.openWatermarkEditor()
            onSidebarLocationChanged: function(location) { root.sidebarLocation = location }
        }
    }
}
