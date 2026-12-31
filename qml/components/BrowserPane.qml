import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import QtQuick.Dialogs
import QtQml.Models
import QtCore
import Lurviko.Backend
import Lurviko.App

Rectangle {
    id: root
    property string initialLocation: ""
    property bool unifiedSurface: false
    property Item navigationHost: null
    // Split view: each pane shows its own navigation row (and address field)
    // inside the pane instead of sharing the page header.
    property bool splitNavigation: false
    readonly property real navigationControlHeight: root.navigationHost || root.splitNavigation
        ? Math.max(30, AppTheme.typographySize("menu", 11) + 10) : 38
    property bool navigationVisible: true
    property Item categoryToolsHost: null
    property bool categoryToolsVisible: true
    readonly property real categoryToolsWidth: categorySelectionTools.implicitWidth
    readonly property bool categorySelectionAvailable: isCategoryLocation
        && !(categoryKey === "videos" && dlnaViewActive)
    readonly property bool canPasteHere: !isCategoryLocation && !isTrashLocation
        && !root.isCloudUrl(directory.location) && fileOps.canPaste

    property alias currentLocation: millerNavigation.location
    readonly property var directory: millerNavigation.activeDirectory || baseDirectory
    property string viewMode: paneSettings.viewMode
    property bool updatingViewMode: false
    property bool viewModeReady: false
    // Miller columns list each level with its own unfiltered model.
    readonly property bool columnsMode: viewMode === "columns" && !isCategoryLocation && !directory.searchActive
                                        && !pickerMode
    property var lastHandledDirectory: null
    property string lastHandledLocation: ""
    readonly property int itemCount: directory.count
    property bool gridMode: true
    property int iconSize: 168
    // Category views have their own zoom level. Changing a category must not
    // silently resize ordinary directories (and vice versa).
    readonly property int categoryIconSize: AppTheme.categoryIconSize
    readonly property int musicIconSize: AppTheme.musicIconSize
    readonly property var hostWindow: ApplicationWindow.window
    readonly property var systemDirectoryIconSizes: iconPicker.availableSystemIconSizes("folder", 256)
    property alias showHiddenFiles: baseDirectory.showHidden
    property alias hiddenPlacement: baseDirectory.hiddenPlacement
    property alias folderPreviewsEnabled: paneSettings.folderPreviewsEnabled
    required property var lang
    property var contentIndexModel: null
    property var musicPlayer: null
    readonly property var musicDockHost: root.categoryKey === "music"
                                         ? musicDockHostItem : directoryMusicDockHost
    property alias musicPlayerArea: viewStack
    property var quickAccessModel: null
    required property var favoritesModel
    required property var adminEditor
    required property var cloudAuth
    required property var cloudIntegrationPreferences
    required property var googleDrive
    required property var oneDrive
    property var privateVault: null
    property var operationPresentation: null
    // File chooser (xdg-desktop-portal, FileChooserWindow.qml): activating a
    // file chooses it instead of opening it; folders still navigate. The
    // filters only hide non-matching files; folders always stay listed.
    property bool pickerMode: false
    property var pickerNameFilters: []
    property var pickerMimeFilters: []
    property bool pickerDirectoriesOnly: false
    signal pickerActivated(var urls)
    readonly property var effectivePresentation: operationPresentation || standaloneOperationPresentation
    property alias fileOperations: fileOps
    property bool vaultRemovePending: false
    property string vaultRemoveOriginLocation: ""
    Connections {
        target: root.privateVault
        function onTransferFinished(success, message) {
            if (!root.vaultRemovePending)
                return
            const origin = root.vaultRemoveOriginLocation
            root.vaultRemovePending = false
            root.vaultRemoveOriginLocation = ""
            // The import call is asynchronous. Refresh the original directory
            // only AFTER the encrypted commit / optional deletion is finished.
            if (root.currentLocation === origin) {
                if (success)
                    root.clearSelection()
                directory.refresh()
            }
        }
    }
    signal locationChangedByUser(string location)
    signal requestToast(string message)
    // Lets the owning BrowsePage recover toolbar clicks swallowed by a
    // nested Popup.Item overlay after the context menu is dismissed.
    signal menuOutsideClickReleased(var globalPosition, var sourcePopup)
    readonly property var directoryMenuPopup: backgroundContextMenu
    // Allow BrowsePage to treat the Recent Locations dropdown as a peer of
    // the toolbar menus when an existing Popup.Item intercepts the first click.
    readonly property var recentLocationsPopup: recentLocationsMenu
    readonly property var recentLocationsOpener: recentLocationsButton
    property bool gitDialogRequested: false
    function updateGitContext() {
        if (!AppTheme.gitEnabled) {
            // This releases repository subscriptions and clears old context;
            // GitOperations already cancels stale background reads on setContext.
            if (!paneGit.busy) paneGit.setContext("")
            if (!contextGit.busy) contextGit.setContext("")
            if (gitDialog.visible && !gitDialog.working) gitDialog.close()
            return
        }
        if (!paneGit.busy && !(gitDialog.visible && gitDialog.controller === paneGit))
            paneGit.setContext(root.visible && root.navigationVisible ? root.currentLocation : "")
    }
    function openGitAction(action, source) {
        if (!AppTheme.gitEnabled) return
        // Let the complete submenu chain dismiss before giving the modal focus.
        root.gitDialogRequested = true
        Qt.callLater(function() { gitDialog.show(source, action); root.gitDialogRequested = false })
    }
    function releaseGitMenuContext() {
        Qt.callLater(function() {
            if (!root.gitDialogRequested && !gitDialog.visible && !contextGit.busy
                    && !itemContextMenu.visible && !backgroundContextMenu.visible)
                contextGit.setContext("")
        })
    }
    function gitOperationFinished(operation, success, message) {
        root.requestToast(message.replace(/</g, "‹").replace(/>/g, "›"))
        root.updateGitContext()
        root.releaseGitMenuContext()
    }
    GitOperations {
        id: paneGit
        objectName: "paneGitOperations"
        onOperationFinished: function(operation, success, message) { root.gitOperationFinished(operation, success, message) }
        onRepositoryMutated: function(repository, commonDirectory, paths) { fileOps.notifyGitChanges(repository, commonDirectory, paths) }
    }
    GitOperations {
        id: contextGit
        objectName: "contextGitOperations"
        onOperationFinished: function(operation, success, message) { root.gitOperationFinished(operation, success, message) }
        onRepositoryMutated: function(repository, commonDirectory, paths) { fileOps.notifyGitChanges(repository, commonDirectory, paths) }
    }
    Connections {
        target: root
        function onCurrentLocationChanged() { root.updateGitContext() }
        function onVisibleChanged() { root.updateGitContext() }
        function onNavigationVisibleChanged() { root.updateGitContext() }
    }
    Connections {
        target: AppTheme
        function onGitEnabledChanged() { root.updateGitContext() }
    }
    GitDialog {
        id: gitDialog
        lang: root.lang
        onClosed: { root.updateGitContext(); if (!contextGit.busy) contextGit.setContext("") }
    }
    signal requestNewTab(string location)
    // Open Lurviko's embedded terminal panel in a local folder.
    signal requestEmbeddedTerminal(string path)
    // Embedded terminal put away while a program runs in it: the status bar
    // shows a badge that brings it back.
    property bool terminalMinimized: false
    property var terminalPrograms: []
    signal terminalRestoreRequested()
    signal requestRevealInNewTab(string location, string itemUrl)
    signal viewportScrollChanged(string location, real offset)
    signal navigationAboutToStart(string location, var viewState)
    signal externalRevealResolved(string location, string itemUrl, real offset)
    signal backNavigationRequested()
    signal forwardNavigationRequested()
    property bool backNavigationEnabled: true
    property bool forwardNavigationEnabled: true

    property string dropTargetUrl: ""
    property bool archiveDragActive: false
    property point archiveDragPoint: Qt.point(0, 0)

    property string selectedUrl: ""
    property string selectedLocalPath: ""
    property string selectedName: ""
    property bool selectedIsDir: false
    property var selectedSize: 0
    // Transfers pause previews, folder counts and refreshes only for a folder
    // on a disk they contend on (rotational or unknown). Copying 43k files
    // on NVMe no longer freezes previews everywhere for the whole transfer.
    readonly property bool transferIoBusy: {
        const revision = fileOps.ioScopeRevision
        return fileOps.ioBusy && fileOps.ioBusyAt(String(baseDirectory.location || ""))
    }
    property var selectedModified: null
    property string selectedMimeType: ""
    property string selectedSuffix: ""
    property string selectedSystemIconName: ""
    property string selectedLinkType: ""
    property string selectedLinkTarget: ""
    property string pendingHardLinkRevealSource: ""
    property bool pendingHardLinkRevealNewTab: false
    // Server link target being checked: { info, newTab, origin }.
    property var pendingRemoteTarget: null
    property var selectedUrls: []
    property var selectedLookup: ({})
    property int selectionRevision: 0
    property int primaryIndex: -1
    property int selectionAnchorIndex: -1
    property bool rubberSelecting: false
    property string rubberView: ""
    property real rubberStartX: 0
    property real rubberStartY: 0
    property real rubberCurrentX: 0
    property real rubberCurrentY: 0
    property int rubberModifiers: Qt.NoModifier
    property var rubberBaseSelection: []
    property var rubberPreviewSelection: []
    property real rubberPointerViewportY: 0
    property bool scrollRestorePending: false
    property real scrollRestoreY: 0
    property bool scrollRestoreGridMode: true
    // History and tab restoration are separate from directory refreshes.
    property real pendingTabScrollOffset: -1
    property string pendingTabScrollLocation: ""
    property int pendingTabScrollAttempts: 0
    property var pendingNavigationSelection: null
    property string pendingNavigationPrimaryUrl: ""
    // Folder that was just left for one of its parents; selected there.
    property string pendingReturnUrl: ""
    // Fresh navigation starts at the top; Back/Forward restores its saved view.
    property string pendingNavigationTopLocation: ""
    property bool pendingResultSelection: false
    property bool pendingResultAwaitRefresh: false
    property string pendingResultMode: ""
    property string pendingResultLocation: ""
    property var pendingResultNames: []
    property var pendingRenameSourceUrls: []
    property var pendingRenameResultUrls: []
    property var pendingResultBeforeUrls: []
    property bool pendingResultRevealSingle: false
    property var pendingResultBeforeSignatures: ({})
    property bool pendingResultKeepUntilMatch: false
    property string pendingExternalRevealUrl: ""
    property string pendingExternalRevealLocation: ""
    property int pendingExternalRevealAttempts: 0
    property bool pendingExternalRevealRefreshRequested: false
    property bool pendingExternalRevealCenter: true
    property bool searchVisible: false
    property bool searchEverywhere: false
    property bool restoringSearchState: false
    property var locationCompletions: []
    property int locationCompletionIndex: 0
    property bool locationCompletionExplicit: false
    property bool locationCompletionCycling: false
    property var locationCompletionCycleItems: []
    property string locationCompletionBaseText: ""
    property bool locationEditMode: false
    readonly property bool directoryMenuVisible: backgroundContextMenu.visible
    readonly property bool directoryMenuShowing: backgroundContextMenu.interactionOpen
    property var directoryMenuOpener: null
    GPopupDismissHandler {
        popup: recentLocationsMenu
        opener: recentLocationsButton
        onOutsideClickReleased: function(globalPosition) {
            root.menuOutsideClickReleased(globalPosition, recentLocationsMenu)
        }
    }
    // On Qt < 6.12, only the top popup auto-closes on an outside press.
    // Dismiss the selected-file menu on release as a complete chain, while
    // treating clicks inside its child menus as inside the menu family.
    GPopupDismissHandler {
        popup: itemContextMenu
        relatedPopups: [copyActionsMenu, openWithMenu, applicationServiceMenu,
                        compressMenu, shareMenu, fileActionsMenu, itemGitMenu]
    }
    GPopupDismissHandler {
        popup: backgroundContextMenu
        opener: root.directoryMenuOpener
        relatedPopups: [newItemMenu, sortMenu]
        onOutsideClickReleased: function(globalPosition) {
            root.menuOutsideClickReleased(globalPosition, backgroundContextMenu)
        }
    }
    readonly property var breadcrumbItems: root.buildBreadcrumbItems(directory.displayLocation)
    readonly property int selectedCount: selectedUrls.length
    property string actionMode: "copy"
    property string drivePickerAction: "copy"
    property string pendingArchiveUrl: ""
    property string pendingArchiveConflictSource: ""
    property string pendingArchiveConflictDestination: ""
    property bool pendingArchiveConflictSubfolder: false
    property var pendingArchiveConflicts: []
    property var pendingContextMenu: null
    property real pendingContextX: 0
    property real pendingContextY: 0
    property bool submenuActivationReady: false
    property bool contextShiftDelete: false
    property int thumbnailRevision: 0
    property bool loadingOverlayReady: false
    property string inlineRenameUrl: ""
    property string inlineRenameOriginalName: ""
    property var inlineRenameEditor: null
    readonly property bool renameConfirmationOpen: hiddenRenameDialog.visible
    onInlineRenameUrlChanged: {
        if (hiddenRenameDialog.actionType === "rename" && hiddenRenameDialog.targetUrl.length
            && inlineRenameUrl !== hiddenRenameDialog.targetUrl)
            hiddenRenameDialog.close()
    }
    property string typeAheadBuffer: ""
    // Consecutive wheel events share a destination so a fast spin builds
    // speed instead of restarting from the current visible position.
    property double wheelBurstLastMs: 0
    property int wheelBurstCount: 0
    property int wheelBurstDirection: 0
    property bool userLocationSignalsReady: false
    property var textEditTarget: null
    property string breadcrumbContextLocation: ""
    onGridModeChanged: {
        if (viewModeReady) wheelScrollAnimation.stop()
        if (viewModeReady && !updatingViewMode) root.viewMode = gridMode ? "grid" : "list"
    }
    onViewModeChanged: {
        root.resetDropTarget()
        root.cancelRubberSelection()
        updatingViewMode = true
        gridMode = viewMode === "grid"
        updatingViewMode = false
        if (viewModeReady) paneSettings.viewMode = viewMode
    }
    onSelectionRevisionChanged: Qt.callLater(root.syncMillerSelection)
    readonly property bool selectedIsGoogleDrive: selectedUrl.startsWith("gdrive://")
    readonly property bool selectedIsOneDrive: selectedUrl.startsWith("onedrive://")
    readonly property bool selectedIsCloud: selectedIsGoogleDrive || selectedIsOneDrive
    readonly property bool isCategoryLocation: directory.location.startsWith("category:/")
    readonly property string categoryKey: root.isCategoryLocation
                                          ? directory.location.substring("category:/".length) : ""
    readonly property bool mediaGalleryCategory: root.categoryKey === "images" || root.categoryKey === "videos"
    // Media categories always show artwork: the preview size limits are for
    // browsing folders and do not apply to covers in Images, Music and Videos.
    readonly property bool mediaCategoryPreviews: root.mediaGalleryCategory || root.categoryKey === "music"
    readonly property bool groupedCategory: root.isCategoryLocation && !root.mediaGalleryCategory
    // sftp:// without a server: the connection start page instead of KIO's
    // "no hostname specified" error.
    readonly property bool sftpRoot: ["sftp:", "sftp:/", "sftp://", "sftp:///"].indexOf(String(root.currentLocation).toLowerCase()) >= 0
    readonly property bool categorySingleClickOpen: {
        if (AppTheme.singleClickOpen)
            return true
        const revision = root.contentIndexModel ? root.contentIndexModel.categoryInteractionRevision : 0
        return revision >= 0 && root.contentIndexModel && root.categoryKey.length > 0
                ? !!root.contentIndexModel.categorySingleClickOpen(root.categoryKey) : false
    }
    property int categoryViewRevision: 0
    property var groupedCategoryFiles: []
    // Date the category groups and the timeline follow. It is the category
    // sort: modified ("date", the default), created, or added.
    readonly property string categoryDateBasis: directory.sortMode === "created" ? "created"
                                                : (directory.sortMode === "added" ? "added" : "modified")
    readonly property bool categoryDateSort: directory.sortMode === "date" || directory.sortMode === "created"
                                             || directory.sortMode === "added"
    function setCategoryDateBasis(basis) {
        directory.sortMode = basis === "created" ? "created" : (basis === "added" ? "added" : "date")
    }
    function categoryGroupDate(entry, basis) {
        if (basis === "created") return Number(entry.createdMs || entry.modifiedMs || 0)
        if (basis === "added") return Number(entry.addedMs || entry.modifiedMs || 0)
        return Number(entry.modifiedMs || 0)
    }
    property int musicLibraryTab: 0
    property string musicLibraryFilter: ""
    property string musicGenreFilter: ""
    property string musicYearFilter: ""
    onMusicGenreFilterChanged: musicGenreCombo.syncSelection()
    onMusicYearFilterChanged: musicYearCombo.syncSelection()
    // Reading libraryManager.tracks converts the whole native list to JS.
    // Reuse the music view's copy instead of converting it a second time.
    readonly property var musicLibraryTracks: root.visible && root.categoryKey === "music"
                                              ? (musicLibraryView.allTracks || []) : []
    readonly property var musicTabLabels: lang.language === "tr"
                                          ? ["Parçalar", "Albümler", "Sanatçılar", "Favoriler", "Çalma listeleri", "Son dinlenenler", "En çok dinlenenler", "İstatistikler"]
                                          : ["Tracks", "Albums", "Artists", "Favorites", "Playlists", "Recently played", "Most played", "Statistics"]
    readonly property var musicGenreOptions: musicLibraryView.genreOptions
    function selectMusicGenre(value) {
        root.musicGenreFilter = String(value || "")
        // Genre browsing lists the whole collection, rather than only the
        // recently played/favorite tracks from a previously selected tab.
        if (root.musicGenreFilter.length) root.musicLibraryTab = 0
    }
    readonly property var musicYearOptions: {
        const values = ({})
        const tracks = root.musicLibraryTracks || []
        for (let i = 0; i < tracks.length; ++i) {
            const value = String(tracks[i].year || "").trim()
            if (value.length) values[value] = true
        }
        const years = Object.keys(values).sort(function(a, b) { return Number(b) - Number(a) })
        const result = [lang.language === "tr" ? "Tüm yıllar" : "All years"]
        return result.concat(years)
    }
    readonly property int activeIconSize: root.categoryKey === "music" ? root.musicIconSize
                                         : (root.isCategoryLocation ? root.categoryIconSize : root.iconSize)
    readonly property real categoryTextScale: Math.max(0.94, Math.min(1.18,
                                                     1.0 + ((root.categoryIconSize / 168.0) - 1.0) * 0.12))
    property var mediaGalleryFiles: []
    property bool dlnaViewActive: false
    // DlnaMediaView has navigation below category:/videos that DirectoryModel
    // cannot see. Keep a live navigator reference so toolbar/mouse Back,
    // Forward and Up operate on that virtual hierarchy first.
    property var activeDlnaNavigator: null
    property bool dlnaSourceForwardAvailable: false
    readonly property bool effectiveBackNavigationEnabled:
        (root.categoryKey === "videos" && root.dlnaViewActive)
        || (root.categoryKey === "music" && !!musicLibraryView.groupSelection) || root.backNavigationEnabled
    readonly property bool effectiveForwardNavigationEnabled:
        root.categoryKey === "videos" && root.dlnaViewActive
        ? (!!root.activeDlnaNavigator && root.activeDlnaNavigator.canNavigateForward)
        : ((root.categoryKey === "videos" && root.dlnaSourceForwardAvailable)
           || root.forwardNavigationEnabled)
    readonly property bool localSearchMode: root.isCategoryLocation || (root.categoryKey === "videos" && root.dlnaViewActive)
    property double mediaGalleryBytes: 0
    property double mediaGalleryHomeBytes: 0
    readonly property real mediaGalleryStorageShare: mediaGalleryHomeBytes > 0
                                                    ? Math.min(1.0, mediaGalleryBytes / mediaGalleryHomeBytes) : 0
    readonly property bool currentLocationIsLocal: directory.location.startsWith("/") || directory.location.startsWith("file://")
    // admin:/// is the same local filesystem: the footer size uses the shared
    // size index for it too. Local-only actions keep using currentLocationIsLocal.
    readonly property bool currentLocationHasLocalSize: currentLocationIsLocal || directory.location.startsWith("admin:")
    // Removable drives (udisks mounts below /run/media) are not sized in the
    // footer: opening a USB folder must not walk the whole drive in the
    // background. Properties still sizes exactly what the user selected.
    // Without this setting nothing here asks for a size and the status bar
    // shows none; Properties measures the chosen folder on its own.
    readonly property bool currentLocationHasFooterSize: FolderSizes.enabled && currentLocationHasLocalSize
            && !(normalizedLocalPath(directory.location) + "/").startsWith("/run/media/")
    readonly property bool selectedCanCreateLink: selectedCount === 1
                                                 && selectedUrl.startsWith("file://")
                                                 && selectedLocalPath.startsWith("/")
    readonly property bool isTrashLocation: directory.location.startsWith("trash:")
    readonly property string homeLocation: StandardPaths.writableLocation(StandardPaths.HomeLocation)
    readonly property bool currentLocationIsHome: root.normalizedLocalPath(directory.location) === root.normalizedLocalPath(root.homeLocation)
    // Cheap check for toolbar buttons: looks at the primary item only. The
    // whole selection is examined when it is sent (localUploadSelectionUrls).
    readonly property bool canShareSelection: selectedCount > 0 && selectedLocalPath.length > 0
                                              && !selectedIsCloud && !isTrashLocation && !selectedUrl.startsWith("admin:")
    readonly property bool selectedIsArchive: selectedCount === 1 && !selectedIsDir && selectedLocalPath.length > 0
                                              && isArchive(selectedName, selectedMimeType)
    // Disk images (ISO, IMG, SquashFS, qcow2, ...): "Mount" when detached,
    // "Unmount" when attached. Only local files can be attached.
    readonly property bool selectedCanMountImage: selectedCount === 1 && !selectedIsDir
                                                  && selectedLocalPath.length > 0
                                                  && DiskImages.canMount(selectedLocalPath)
    readonly property bool selectedImageMounted: (DiskImages.mountedPaths,
                                                  selectedCanMountImage && DiskImages.isMounted(selectedLocalPath))
    readonly property bool selectedImageBusy: (DiskImages.busyPaths,
                                               selectedCanMountImage && DiskImages.isBusy(selectedLocalPath))
    readonly property bool renameShortcutAllowed: !locationEditMode && !locationField.activeFocus
                                                  && !searchInput.activeFocus
                                                  && !renameInput.activeFocus
                                                  && !newFolderInput.activeFocus
                                                  && !newFileInput.activeFocus
                                                  && !renameDialog.opened
                                                  && !hiddenRenameDialog.visible
    readonly property bool fileShortcutsAllowed: root.renameShortcutAllowed
                                                && inlineRenameUrl.length === 0
                                                && (!root.hostWindow
                                                    || !root.hostWindow.activeVideoViewer
                                                    || !root.hostWindow.activeVideoViewer.capturesKeyboard)

    focus: true
    color: unifiedSurface ? "transparent" : AppTheme.viewBackground
    radius: unifiedSurface ? 0 : 16
    border.width: unifiedSurface ? 0 : 1
    border.color: AppTheme.border

    function normalizedLocalPath(value) {
        let path = String(value || "")
        if (path.startsWith("file://")) {
            path = path.substring(7)
            try { path = decodeURIComponent(path) } catch (e) {}
        }
        while (path.length > 1 && path.endsWith("/"))
            path = path.substring(0, path.length - 1)
        return path
    }

    function openFilelightPopover(sourceItem) {
        if (filelightPopup.visible) {
            filelightPopup.close()
            return
        }
        if (!sourceItem || !root.currentLocationIsLocal)
            return
        const point = sourceItem.mapToItem(root, 0, 0)
        filelightPopup.x = Math.max(8, Math.min(root.width - filelightPopup.width - 8,
                                               point.x + sourceItem.width - filelightPopup.width))
        filelightPopup.y = Math.max(8, point.y - filelightPopup.height - 8)
        filelightPopup.open()
    }

    function dismissLocationCompletion() {
        locationCompletions = []
        locationCompletionIndex = 0
    }

    function scheduleTabScrollSnapshot() {
        // While a tab viewport is being restored, GridView/ListView can emit
        // transient contentY=0 changes as delegates are rebuilt. Never persist
        // those temporary values over the tab's real saved offset.
        if (!root.visible || directory.loading || directory.searchActive || root.isCategoryLocation
                || root.pendingTabScrollOffset >= 0)
            return
        tabScrollSnapshotTimer.restart()
    }

    Timer {
        id: tabScrollSnapshotTimer
        interval: 90
        repeat: false
        onTriggered: {
            if (!root.visible || directory.loading || root.pendingTabScrollOffset >= 0
                    || root.pendingNavigationTopLocation.length || root.scrollRestorePending)
                return
            const offset = root.tabScrollOffset()
            if (offset >= 0)
                root.viewportScrollChanged(directory.location, offset)
        }
    }

    Keys.onPressed: function(event) {
        if (!root.fileShortcutsAllowed || directory.loading)
            return
        const blockedModifiers = event.modifiers & (Qt.ControlModifier | Qt.AltModifier | Qt.MetaModifier)
        if (blockedModifiers !== 0)
            return
        if (event.text && event.text.length > 0 && event.text !== " ") {
            if (root.typeAheadSelect(event.text))
                event.accepted = true
        }
    }

    Timer {
        id: typeAheadReset
        interval: 950
        repeat: false
        onTriggered: root.typeAheadBuffer = ""
    }

    Timer {
        id: loadingOverlayDelay
        interval: 160
        repeat: false
        onTriggered: root.loadingOverlayReady = directory.loading && directory.count === 0
    }

    Settings {
        id: paneSettings
        category: "BrowserView"
        property string viewMode: "grid"
        property int iconSize: 168
        property int systemIconSize: 128
        property bool folderPreviewsEnabled: true
    }

    function normalizedShareDavLocation(value) {
        var raw = String(value || "").trim()
        if (!raw.length)
            return ""
        if (raw.startsWith("https://"))
            return "webdavs://" + raw.substring(8)
        if (raw.startsWith("http://"))
            return "webdav://" + raw.substring(7)
        if (raw.indexOf("://") < 0)
            return "webdavs://" + raw
        return raw
    }

    function cloudShareLocation(provider) {
        if (provider === "dropbox") return String(cloudIntegrationPreferences.dropboxLocation || "").trim()
        if (provider === "nextcloud") return root.normalizedShareDavLocation(cloudIntegrationPreferences.nextcloudLocation)
        if (provider === "owncloud") return root.normalizedShareDavLocation(cloudIntegrationPreferences.ownCloudLocation)
        if (provider === "mega") return String(cloudIntegrationPreferences.megaLocation || "").trim()
        if (provider === "pcloud") return String(cloudIntegrationPreferences.pCloudLocation || "").trim()
        if (provider === "webdav") return root.normalizedShareDavLocation(cloudIntegrationPreferences.webDavLocation)
        return ""
    }

    function cloudShareTargetAvailable(provider) {
        // Explicit bool: a missing optional preference must not propagate
        // `undefined` into MenuItem.visible or the menu's hasCloudTarget.
        if (provider === "google")
            return !!cloudIntegrationPreferences.showGoogle && !!root.cloudAuth
                   && String(root.cloudAuth.googleAccessToken || "").length > 0
        if (provider === "onedrive")
            return !!cloudIntegrationPreferences.showOneDrive && !!root.cloudAuth
                   && String(root.cloudAuth.oneDriveAccessToken || "").length > 0
        if (provider === "dropbox")
            return !!cloudIntegrationPreferences.showDropbox && root.cloudShareLocation(provider).length > 0
        if (provider === "nextcloud")
            return !!cloudIntegrationPreferences.showNextcloud && root.cloudShareLocation(provider).length > 0
        if (provider === "owncloud")
            return !!cloudIntegrationPreferences.showOwnCloud && root.cloudShareLocation(provider).length > 0
        if (provider === "mega")
            return !!cloudIntegrationPreferences.showMega && root.cloudShareLocation(provider).length > 0
        if (provider === "pcloud")
            return !!cloudIntegrationPreferences.showPCloud && root.cloudShareLocation(provider).length > 0
        if (provider === "webdav")
            return !!cloudIntegrationPreferences.showWebDav && root.cloudShareLocation(provider).length > 0
        return false
    }

    function sendSelectionToConfiguredCloud(provider, urls) {
        var destination = root.cloudShareLocation(provider)
        if (!destination.length || !urls || urls.length === 0)
            return
        fileOps.copyMany(urls, destination)
    }

    Connections {
        target: directory
        function onModelReset() { root.thumbnailRevision += 1 }
    }

    // QML Settings persists immediately. Writing it for every slider pixel
    // stalls the render loop, so keep visual updates live and persist once the
    // drag has briefly settled.
    onIconSizeChanged: directoryIconSizeSaveTimer.restart()

    Timer {
        id: directoryIconSizeSaveTimer
        interval: 180
        repeat: false
        onTriggered: {
            if (AppTheme.useSystemIcons)
                paneSettings.systemIconSize = root.iconSize
            else
                paneSettings.iconSize = root.iconSize
        }
    }


    function directorySystemIconMinimum() {
        const values = systemDirectoryIconSizes
        return values && values.length > 0 ? Number(values[0]) : 16
    }

    function directorySystemIconMaximum() {
        const values = systemDirectoryIconSizes
        return values && values.length > 0 ? Number(values[values.length - 1]) : 256
    }

    function applyDirectoryIconModeSize() {
        if (AppTheme.useSystemIcons)
            root.iconSize = Math.max(directorySystemIconMinimum(), Math.min(directorySystemIconMaximum(), paneSettings.systemIconSize))
        else
            root.iconSize = Math.max(104, Math.min(360, paneSettings.iconSize))
    }

    Connections {
        target: AppTheme
        function onUseSystemIconsChanged() {
            root.applyDirectoryIconModeSize()
            root.scheduleGroupedCategoryReload()
        }
        function onUseColoredFolderIconsChanged() { root.scheduleGroupedCategoryReload() }
    }

    function pointInsideItem(item, x, y) {
        if (!item || !item.visible)
            return false
        const p = item.mapToItem(root, 0, 0)
        return x >= p.x && x <= p.x + item.width && y >= p.y && y <= p.y + item.height
    }

    function dismissTextFocus() {
        if (locationField.activeFocus || searchInput.activeFocus || inlineRenameUrl.length > 0)
            root.forceActiveFocus()
    }

    function openTextEditContext(editor, item, x, y) {
        if (!editor || !item)
            return
        closeContextMenus()
        textEditContextMenu.close()
        textEditTarget = editor
        const bounds = root.navigationHost && editor === locationField && root.hostWindow
                     ? root.hostWindow.contentItem : root
        textEditContextMenu.positioningBounds = bounds
        const p = item.mapToItem(bounds, x, y)
        const target = bounds.mapToItem(textEditContextMenu.parent,
            Math.max(8, Math.min(bounds.width - textEditContextMenu.implicitWidth - 8, p.x)),
            Math.max(8, Math.min(bounds.height - textEditContextMenu.implicitHeight - 8, p.y)))
        textEditContextMenu.x = target.x
        textEditContextMenu.y = target.y
        textEditContextMenu.open()
    }


    function reloadMediaGallery() {
        if (!root.mediaGalleryCategory) {
            root.mediaGalleryFiles = []
            root.mediaGalleryBytes = 0
            root.mediaGalleryHomeBytes = 0
            return
        }

        // The directory model is the authoritative snapshot for category:/... .
        // Rebuild from it every time the category load finishes so leaving and
        // re-entering Images/Videos cannot leave the separate gallery cache empty.
        // One native call for all rows instead of itemAt() per row.
        const entries = directory.categoryEntries("")
        const basis = root.categoryDateBasis
        const items = []
        let totalBytes = 0
        for (let row = 0; row < entries.length; ++row) {
            const entry = entries[row]
            const localPath = String(entry.localPath || "")
            if (!localPath.length || entry.isDir)
                continue
            const modifiedMs = Number(entry.modifiedMs || 0)
            const itemSize = Number(entry.size || 0)
            totalBytes += Math.max(0, itemSize)
            items.push({
                path: localPath,
                url: String(entry.itemUrl || ""),
                name: String(entry.name || ""),
                parentPath: localPath.lastIndexOf("/") > 0
                            ? localPath.substring(0, localPath.lastIndexOf("/")) : "/",
                suffix: String(entry.suffix || "").toLowerCase(),
                hidden: !!entry.hidden,
                size: itemSize,
                modifiedMs: modifiedMs,
                groupDateMs: root.categoryGroupDate(entry, basis),
                modelIndex: Number(entry.modelIndex)
            })
        }
        root.mediaGalleryFiles = items
        root.mediaGalleryBytes = totalBytes
        root.mediaGalleryHomeBytes = Number(directory.storageTotalBytes || 0)
    }

    function scheduleMediaGalleryReload() {
        if (root.mediaGalleryCategory)
            mediaGalleryReloadTimer.restart()
    }

    Timer {
        id: mediaGalleryReloadTimer
        interval: 0
        repeat: false
        // Location changes set loading synchronously. Waiting for the finished
        // snapshot prevents briefly rebuilding the gallery from the category
        // that is being left.
        onTriggered: {
            if (root.mediaGalleryCategory && !directory.loading)
                root.reloadMediaGallery()
        }
    }

    function galleryFilesForView() {
        const source = root.mediaGalleryFiles || []
        if (!root.searchVisible || !searchInput.text.trim().length)
            return source
        const query = searchInput.text.trim().toLowerCase()
        const filtered = []
        for (let i = 0; i < source.length; ++i) {
            const item = source[i]
            if (String(item.name || "").toLowerCase().indexOf(query) >= 0)
                filtered.push(item)
        }
        return filtered
    }

    function categoryGroupedFilesForView(ignoreSearch) {
        if (!root.groupedCategory || !root.visible || directory.loading)
            return []
        const query = !ignoreSearch && root.searchVisible ? searchInput.text.trim() : ""
        // One native call for all rows; per-row itemAt() and JS Date parsing
        // took seconds for a 22k-file category. Rows are copied into plain JS
        // objects: a native list stored in a var property is converted again
        // on every read.
        const entries = directory.categoryEntries(query)
        const basis = root.categoryDateBasis
        const folderText = lang.language === "tr" ? "Klasör" : "Folder"
        const result = new Array(entries.length)
        // A file's icon depends on its extension(s) and system icon name only
        // (the last two extensions cover .tar.gz style archives).
        const fileIcons = ({})
        for (let i = 0; i < entries.length; ++i) {
            const entry = entries[i]
            const isDir = !!entry.isDir
            const name = String(entry.name || "")
            const suffix = String(entry.suffix || "")
            const mimeType = String(entry.mimeType || "")
            const localPath = String(entry.localPath || "")
            const size = Number(entry.size || 0)
            const modifiedMs = Number(entry.modifiedMs || 0)
            const createdMs = Number(entry.createdMs || 0)
            const addedMs = Number(entry.addedMs || 0)
            const systemIconName = String(entry.systemIconName || "")
            result[i] = {
                modelIndex: Number(entry.modelIndex),
                name: name,
                itemUrl: String(entry.itemUrl || ""),
                localPath: localPath,
                isDir: isDir,
                size: size,
                suffix: suffix,
                mimeType: mimeType,
                systemIconName: systemIconName,
                modifiedMs: modifiedMs,
                createdMs: createdMs,
                addedMs: addedMs,
                groupDateMs: root.categoryGroupDate(entry, basis),
                iconSource: isDir ? root.iconForItem(true, suffix, systemIconName, name)
                                  : root.cachedFileIcon(fileIcons, suffix, systemIconName, name),
                hidden: !!entry.hidden,
                thumbnailSource: !isDir ? root.thumbSource(localPath, suffix, modifiedMs, size,
                                                           String(entry.previewRevision || ""), mimeType) : "",
                metaText: isDir ? folderText : directory.formatBytes(size)
            }
        }
        return result
    }

    function scheduleGroupedCategoryReload() {
        if (root.groupedCategory && root.visible) groupedCategoryReloadTimer.restart()
        else root.groupedCategoryFiles = []
    }
    onCategoryViewRevisionChanged: root.scheduleGroupedCategoryReload()
    onGroupedCategoryChanged: root.scheduleGroupedCategoryReload()
    onVisibleChanged: {
        if (!visible) root.cancelRubberSelection()
        root.scheduleGroupedCategoryReload()
    }
    Connections {
        target: root.hostWindow
        function onActiveChanged() {
            if (!root.hostWindow || !root.hostWindow.active) root.cancelRubberSelection()
        }
    }
    Timer {
        id: groupedCategoryReloadTimer
        interval: 0
        onTriggered: {
            if (directory.loading)
                return
            const files = root.categoryGroupedFilesForView(false)
            root.groupedCategoryFiles = files
            if (root.categoryKey === "music" && root.musicPlayer && root.musicPlayer.libraryManager) {
                // Without an active search both lists are identical; building
                // the 3,000+ row list twice cost ~120 ms per reload.
                const searching = root.searchVisible && searchInput.text.trim().length > 0
                root.musicPlayer.libraryManager.setItems(searching ? root.categoryGroupedFilesForView(true) : files)
            }
        }
    }

    function galleryFormatBytes(bytes) {
        const n = Number(bytes || 0)
        if (n < 1024) return n + " B"
        if (n < 1024 * 1024) return (n / 1024).toFixed(1) + " KiB"
        if (n < 1024 * 1024 * 1024) return (n / (1024 * 1024)).toFixed(1) + " MiB"
        if (n < 1024 * 1024 * 1024 * 1024) return (n / (1024 * 1024 * 1024)).toFixed(1) + " GiB"
        return (n / (1024 * 1024 * 1024 * 1024)).toFixed(2) + " TiB"
    }

    onCategoryKeyChanged: {
        root.dlnaSourceForwardAvailable = false
        if (root.categoryKey !== "videos")
            root.dlnaViewActive = false
        if (root.musicPlayer && root.musicPlayer.opened) {
            if (root.categoryKey === "music")
                root.musicPlayer.restorePanel()
            else if (root.musicPlayer.backgroundPlayback)
                root.musicPlayer.minimize()
            else
                root.musicPlayer.closePlayer()
        }
        root.groupedCategoryFiles = []
        root.scheduleGroupedCategoryReload()
        if (!root.mediaGalleryCategory)
            root.reloadMediaGallery()
        else
            root.scheduleMediaGalleryReload()
    }
    onContentIndexModelChanged: root.scheduleMediaGalleryReload()

    Connections {
        target: directory
        function onCountChanged() {
            root.categoryViewRevision += 1
            root.scheduleMediaGalleryReload()
        }
        function onDataChanged() { root.categoryViewRevision += 1 }
        function onModelReset() { root.categoryViewRevision += 1 }
        function onSortModeChanged() {
            root.categoryViewRevision += 1
            if (root.mediaGalleryCategory) root.scheduleMediaGalleryReload()
        }
        function onSortAscendingChanged() {
            root.categoryViewRevision += 1
            if (root.mediaGalleryCategory) root.scheduleMediaGalleryReload()
        }
        function onLoadingChanged() {
            if (!directory.loading) root.categoryViewRevision += 1
            if (root.mediaGalleryCategory && !directory.loading)
                root.scheduleMediaGalleryReload()
        }
        function onRefreshCompleted() {
            root.categoryViewRevision += 1
            root.scheduleMediaGalleryReload()
        }
    }

    function recentLocationDisplay(location) {
        const value = String(location || "")
        if (value.indexOf("file://") === 0) {
            try {
                return decodeURIComponent(value.replace(/^file:\/\//, ""))
            } catch (error) {
                return value.replace(/^file:\/\//, "")
            }
        }
        return value
    }

    function openRecentLocationsMenu() {
        root.dismissLocationCompletion()
        if (recentLocationsMenu.interactionOpen) {
            recentLocationsMenu.requestClose()
            return
        }
        if (!root.quickAccessModel)
            return
        root.quickAccessModel.pruneRecentLocations()
        Qt.callLater(function() {
            root.positionMenu(recentLocationsMenu, recentLocationsButton,
                recentLocationsButton.width - recentLocationsMenu.implicitWidth,
                recentLocationsButton.height + 6)
            recentLocationsMenu.requestOpen()
        })
    }

    function buildBreadcrumbItems(displayLocation) {
        if (root.isCategoryLocation) {
            const key = directory.location.substring("category:/".length)
            const title = root.contentIndexModel
                          ? root.contentIndexModel.titleForCategory(key, lang.language) : key
            return [{ "label": lang.language === "tr" ? "Kategoriler" : "Categories", "location": "" },
                    { "label": title, "location": directory.location }]
        }
        const raw = String(displayLocation || "")
        if (!raw.length)
            return []

        const items = []
        if (raw.startsWith("/")) {
            items.push({ "label": "/", "location": "/" })
            const parts = raw.split("/").filter(function(part) { return part.length > 0 })
            let current = ""
            for (let i = 0; i < parts.length; ++i) {
                current += "/" + parts[i]
                items.push({ "label": parts[i], "location": current + "/" })
            }
            return items
        }

        const schemeIndex = raw.indexOf("://")
        if (schemeIndex >= 0) {
            const prefix = raw.substring(0, schemeIndex + 3)
            const rest = raw.substring(schemeIndex + 3)
            const parts = rest.split("/").filter(function(part) { return part.length > 0 })
            if (parts.length === 0)
                return [{ "label": raw, "location": directory.location }]
            // "admin:///cache/x" has an EMPTY authority: "cache" is a folder.
            // Gluing it to the prefix ("admin://cache/") turned it into a host,
            // so KIO opened a new worker for that "host" and its
            // authentication failed (local password server error).
            if (rest.startsWith("/")) {
                let path = prefix
                items.push({ "label": prefix + "/", "location": prefix + "/" })
                for (let i = 0; i < parts.length; ++i) {
                    path += "/" + parts[i]
                    items.push({ "label": parts[i], "location": path + "/" })
                }
                return items
            }
            let current = prefix + parts[0]
            items.push({ "label": current, "location": current })
            for (let i = 1; i < parts.length; ++i) {
                current += "/" + parts[i]
                items.push({ "label": parts[i], "location": current + "/" })
            }
            return items
        }

        return [{ "label": raw, "location": directory.location }]
    }

    function editableLocationText(value) {
        let text = String(value || "")
        // Native local directory paths are most useful with the trailing slash:
        // completion immediately starts in that directory instead of requiring
        // a preliminary Tab press. Keep virtual/scheme locations untouched.
        if (text.length > 1 && text.startsWith("/") && !text.endsWith("/"))
            text += "/"
        return text
    }

    function enterLocationEdit(selectEverything) {
        locationEditMode = true
        locationField.text = root.editableLocationText(directory.displayLocation)
        Qt.callLater(function() {
            locationField.forceActiveFocus()
            if (selectEverything)
                locationField.selectAll()
            else
                locationField.cursorPosition = locationField.text.length
        })
    }

    function resetLocationCompletionCycle() {
        locationCompletionExplicit = false
        locationCompletionCycling = false
        locationCompletionCycleItems = []
        locationCompletionBaseText = ""
    }

    function leaveLocationEdit() {
        locationCompletions = []
        locationCompletionIndex = 0
        resetLocationCompletionCycle()
        locationEditMode = false
    }

    function updateLocationCompletions() {
        if (!locationField.activeFocus) {
            locationCompletions = []
            locationCompletionIndex = 0
            resetLocationCompletionCycle()
            return
        }
        const matches = directory.pathCompletions(locationField.text)
        locationCompletions = matches
        if (!matches || matches.length === 0) {
            locationCompletionIndex = 0
            return
        }
        locationCompletionIndex = Math.max(0, Math.min(locationCompletionIndex, matches.length - 1))
    }

    function beginLocationCompletionCycle(backwards) {
        if (!locationCompletions || locationCompletions.length === 0)
            return false
        locationCompletionCycling = true
        locationCompletionExplicit = true
        locationCompletionBaseText = locationField.text
        locationCompletionCycleItems = locationCompletions.slice ? locationCompletions.slice(0) : locationCompletions
        locationCompletionIndex = backwards ? locationCompletionCycleItems.length - 1 : 0
        return applyLocationCompletionCycleItem()
    }

    function applyLocationCompletionCycleItem() {
        if (!locationCompletionCycleItems || locationCompletionCycleItems.length === 0)
            return false
        const count = locationCompletionCycleItems.length
        locationCompletionIndex = ((locationCompletionIndex % count) + count) % count
        const candidate = locationCompletionCycleItems[locationCompletionIndex]
        if (!candidate || !candidate.value)
            return false
        // Tab/arrow navigation is a real selection: mirror it into the address
        // field.  Do NOT recompute completions here, otherwise the next Tab
        // would enter the selected directory instead of cycling its siblings.
        locationField.text = candidate.value
        locationField.cursorPosition = locationField.text.length
        locationField.forceActiveFocus()
        locationCompletions = locationCompletionCycleItems
        locationCompletionExplicit = true
        return true
    }

    function cycleLocationCompletion(step) {
        if (!locationCompletionCycling)
            return beginLocationCompletionCycle(step < 0)
        if (!locationCompletionCycleItems || locationCompletionCycleItems.length === 0)
            return false
        locationCompletionIndex += step
        return applyLocationCompletionCycleItem()
    }

    function acceptLocationCompletion() {
        if (!locationCompletions || locationCompletions.length === 0)
            return false
        const index = Math.max(0, Math.min(locationCompletionIndex, locationCompletions.length - 1))
        const candidate = locationCompletions[index]
        if (!candidate || !candidate.value)
            return false
        locationField.text = candidate.value
        locationField.cursorPosition = locationField.text.length
        locationField.forceActiveFocus()
        locationCompletionExplicit = true
        return true
    }

    NumberAnimation {
        id: wheelScrollAnimation
        property: "contentY"
        easing.type: Easing.OutCubic
    }

    function normalizedWheelDelta(event, view, rowExtent) {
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

            const perNotch = AppTheme.wheelScrollStep
            const rawFraction = angleY !== 0 ? Math.abs(angleY) / 120.0
                                             : Math.abs(pixelY) / 30.0
            const stepFraction = Math.max(0.125, Math.min(2.0, rawFraction))
            const acceleration = 1.0 + wheelBurstCount * 0.08
            return direction * perNotch * stepFraction * acceleration
        }

        if (pixelY !== 0) {
            wheelBurstCount = 0
            wheelBurstDirection = 0
            wheelBurstLastMs = 0
            return pixelY * 2.0
        }

        return 0
    }

    function scrollViewFromWheel(view, event, rowExtent, activityTimer) {
        const delta = normalizedWheelDelta(event, view, rowExtent)
        if (delta === 0)
            return
        const top = view.originY
        const bottom = top + Math.max(0, view.contentHeight - view.height)
        const continuing = wheelScrollAnimation.running && wheelScrollAnimation.target === view
        const previousTarget = continuing ? wheelScrollAnimation.to : view.contentY
        const sameDirection = !continuing || Math.sign(previousTarget - view.contentY) === -Math.sign(delta)
        const base = sameDirection ? previousTarget : view.contentY
        const limit = Math.max(AppTheme.wheelScrollStep, view.height * 1.8, rowExtent * 6)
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
                                        160 + Math.abs(destination - view.contentY) / 4))
        wheelScrollAnimation.start()
        if (activityTimer)
            activityTimer.restart()
    }

    function formatTransferBytes(value) {
        const bytes = Math.max(0, Number(value || 0))
        if (bytes < 1024) return Math.round(bytes) + " B"
        if (bytes < 1024 * 1024) return (bytes / 1024).toFixed(1) + " KiB"
        if (bytes < 1024 * 1024 * 1024) return (bytes / (1024 * 1024)).toFixed(1) + " MiB"
        return (bytes / (1024 * 1024 * 1024)).toFixed(2) + " GiB"
    }

    function formatRemaining(seconds) {
        const value = Math.max(0, Math.ceil(Number(seconds || 0)))
        if (value < 60)
            return value + " " + (lang.language === "tr" ? "sn" : "sec")
        if (value < 3600)
            return Math.floor(value / 60) + " " + (lang.language === "tr" ? "dk" : "min")
                   + " " + (value % 60) + " " + (lang.language === "tr" ? "sn" : "sec")
        return Math.floor(value / 3600) + " " + (lang.language === "tr" ? "sa" : "hr")
               + " " + Math.floor((value % 3600) / 60) + " " + (lang.language === "tr" ? "dk" : "min")
    }

    function transferPercent(operation) {
        const reported = Number(operation.percent === undefined ? -1 : operation.percent)
        if (reported >= 0)
            return Math.max(0, Math.min(100, reported))
        const total = Number(operation.totalBytes || 0)
        return total > 0 ? Math.max(0, Math.min(100, Number(operation.processedBytes || 0) * 100 / total)) : -1
    }

    function transferMetrics(operation) {
        const parts = []
        const processedItems = Number(operation.processedItems || 0)
        const totalItems = Number(operation.totalItems || 0)
        if (totalItems > 0 && processedItems <= totalItems)
            parts.push(processedItems + " / " + totalItems + " " + (lang.language === "tr" ? "öğe" : "items"))
        else if (processedItems > 0)
            parts.push(processedItems + " " + (lang.language === "tr" ? "öğe işlendi" : "items processed"))

        const processedBytes = Number(operation.processedBytes || 0)
        const totalBytes = Number(operation.totalBytes || 0)
        if (totalBytes > 0)
            parts.push(formatTransferBytes(processedBytes) + " / " + formatTransferBytes(totalBytes))
        else if (processedBytes > 0)
            parts.push(formatTransferBytes(processedBytes))
        if (parts.length)
            return parts.join("  ·  ")
        if (operation.kind === "extract")
            return lang.language === "tr" ? "Arşiv içeriği çıkarılıyor…" : "Extracting archive contents…"
        if (operation.kind === "clipboard")
            return lang.language === "tr" ? "Dosya listesi panoya hazırlanıyor…" : "Preparing file list for clipboard…"
        return lang.language === "tr" ? "İşlem hazırlanıyor…" : "Preparing operation…"
    }

    function transferRemaining(operation) {
        if (operation.paused)
            return lang.language === "tr" ? "Duraklatıldı" : "Paused"
        if (operation.kind === "clipboard")
            return lang.language === "tr" ? "Dosya listesi hazırlanıyor" : "Preparing file list"
        if (operation.kind === "trash" && Number(operation.speed || 0) <= 0)
            return lang.language === "tr" ? "Dosya ve klasörler çöpe taşınmak için hazırlanıyor…" : "Preparing files and folders for Trash…"
        const speed = Number(operation.speed || 0)
        const remainingBytes = Number(operation.totalBytes || 0) - Number(operation.processedBytes || 0)
        if (speed <= 0 || remainingBytes <= 0)
            return lang.language === "tr" ? "Kalan süre hesaplanıyor" : "Calculating remaining time"
        return (lang.language === "tr" ? "Kalan " : "Remaining ") + formatRemaining(remainingBytes / speed)
    }

    function folderItemCountText(count) {
        if (count < 0)
            return lang.t("folder")
        if (lang.language === "tr")
            return count + " öğe"
        return count + (count === 1 ? " item" : " items")
    }

    function folderPreviewSource(localPath) {
        if (!localPath)
            return ""
        return "image://gfilethumb/" + encodeURIComponent(localPath) + "|folder-" + thumbnailRevision
    }

    function isArchive(name, mimeType) {
        const lowerName = (name || "").toLowerCase()
        const archiveSuffixes = [
            ".zip", ".rar", ".7z", ".tar", ".tar.gz", ".tgz", ".tar.bz2",
            ".tbz2", ".tbz", ".tar.xz", ".txz", ".tar.zst", ".tzst", ".gz", ".bz2", ".xz", ".zst",
            ".zstd", ".gzip", ".lz", ".lzma", ".lzo", ".lz4", ".z", ".br", ".cpio", ".ar", ".deb", ".rpm", ".cab"
        ]
        for (let i = 0; i < archiveSuffixes.length; ++i) {
            if (lowerName.endsWith(archiveSuffixes[i]))
                return true
        }
        const mime = (mimeType || "").toLowerCase()
        return mime.indexOf("zip") >= 0 || mime.indexOf("rar") >= 0
                || mime.indexOf("7z") >= 0 || mime.indexOf("tar") >= 0
                || mime.indexOf("archive") >= 0 || mime.indexOf("compressed") >= 0
    }

    function isAppImage(name, mimeType) {
        return (name || "").toLowerCase().endsWith(".appimage")
                || (mimeType || "").toLowerCase().indexOf("appimage") >= 0
    }

    function cachedFileIcon(cache, suffix, systemIconName, itemName) {
        const parts = itemName.toLowerCase().split(".")
        const key = systemIconName + "|" + suffix + "|" + (parts.length > 2 ? parts[parts.length - 2] : "")
        let icon = cache[key]
        if (icon === undefined) {
            icon = root.iconForItem(false, suffix, systemIconName, itemName)
            cache[key] = icon
        }
        return icon
    }

    function iconForItem(isDir, suffix, systemIconName, itemName, identity, mimeType) {
        const local = isDir ? AppTheme.localIconSource(systemIconName) : ""
        if (local.length)
            return local
        // Theme-name folder overrides remain specific to system-icon mode.
        // Explicit image files above are user artwork in either mode.
        if (AppTheme.useSystemIcons)
            return AppTheme.systemIcon(isDir
                                       ? AppTheme.folderSystemIcon(itemName, systemIconName)
                                       : (systemIconName || "text-x-generic"))
        if (isDir) return AppTheme.bundledFolderIcon(itemName, identity)
        const s = String(suffix || "").toLowerCase()
        const mime = String(mimeType || "").toLowerCase()
        if (["png", "jpg", "jpeg", "webp", "bmp", "gif", "svg", "svgz"].indexOf(s) >= 0) return AppTheme.icon("image.svg")
        if (root.isVideoFile(s, mime)) return AppTheme.icon("file-video.svg")
        if (root.isAudioFile(s, mime)) return AppTheme.icon("file-audio.svg")
        if (root.isArchive(itemName || ("item." + s), mimeType)) return AppTheme.icon("file-archive.svg")
        if (s === "pdf") return AppTheme.icon("pdf.svg")
        return AppTheme.icon("file.svg")
    }

    readonly property var videoFileSuffixes: [
        "mp4", "m4v", "mkv", "webm", "avi", "mov", "qt", "wmv", "asf", "flv", "f4v", "mpeg", "mpg", "mpe",
        "m2v", "m1v", "mpv", "mts", "m2ts", "vob", "ogv", "3gp", "3g2", "divx", "xvid", "rm", "rmvb",
        "mxf", "dv", "y4m", "ivf", "h264", "h265", "hevc", "264", "265", "av1", "nut", "dvr-ms", "wtv", "amv"
    ]
    readonly property var audioFileSuffixes: [
        "mp3", "mp2", "flac", "wav", "wave", "m4a", "m4b", "m4r", "aac", "ogg", "oga", "opus", "spx",
        "wma", "alac", "aiff", "aif", "aifc", "ape", "wv", "mka", "mpc", "ac3", "eac3", "dts", "thd",
        "amr", "awb", "au", "snd", "mid", "midi", "kar", "caf", "dsf", "dff", "tta", "ra", "weba", "tak",
        "gsm", "voc", "8svx", "w64", "rf64"
    ]

    function isVideoFile(suffix, mime) {
        if (mime.indexOf("video/") === 0) return true
        // ".ts" is also TypeScript and Qt Linguist; trust it as video only
        // when no text/application type says otherwise.
        if (suffix === "ts")
            return mime.length === 0 || mime.indexOf("video/") === 0
        return root.videoFileSuffixes.indexOf(suffix) >= 0
    }

    function isAudioFile(suffix, mime) {
        // Playlists carry audio/* types but are text files, not audio.
        if (mime.indexOf("audio/") === 0 && mime.indexOf("mpegurl") < 0 && mime.indexOf("scpls") < 0)
            return true
        return root.audioFileSuffixes.indexOf(suffix) >= 0
    }

    function linkBadgeText(type) {
        if (type === "symlink") return "SYMLINK"
        if (type === "hardlink") return "HARDLINK"
        if (type === "shortcut") return lang.language === "tr" ? "KISAYOL" : "SHORTCUT"
        return ""
    }

    function linkTypeText(type) {
        if (type === "symlink") return lang.language === "tr" ? "Sembolik bağlantı (symlink)" : "Symbolic link (symlink)"
        if (type === "hardlink") return lang.language === "tr" ? "Sabit bağlantı (hardlink)" : "Hard link"
        if (type === "shortcut") return lang.language === "tr" ? "Kısayol (.desktop Link)" : "Shortcut (.desktop Link)"
        return ""
    }

    function thumbSource(localPath, suffix, modified, size, previewRevision, mimeType) {
        // Dolphin-style policy: global switch, per-type switches and separate
        // size limits for the system disk and other mounts. Reading revision
        // re-evaluates every binding that calls this when a setting changes.
        if (!localPath || PreviewSettings.revision < 0
                || !PreviewSettings.allows(localPath, String(suffix || ""), String(mimeType || ""), Number(size || 0),
                                           root.mediaCategoryPreviews))
            return ""
        // previewRevision already identifies this file's content (mtime/size,
        // or the settled identity of a video). The pane-wide revision must not
        // be part of that URL: category views reset their model on every
        // change, and bumping it re-decoded every preview in the view each
        // time a single download grew or a new file appeared.
        if (previewRevision)
            return "image://gfilethumb/" + encodeURIComponent(localPath) + "|r-" + previewRevision
        let stamp = thumbnailRevision
        if (modified) {
            if (modified.getTime)
                stamp += "-" + modified.getTime()
            else
                stamp += "-" + String(modified)
        }
        stamp += "-" + String(size || 0)
        // The revision makes the QML Image source change after an in-place
        // overwrite/replacement. ThumbnailProvider strips it before opening the
        // real file path.
        return "image://gfilethumb/" + encodeURIComponent(localPath) + "|" + stamp
    }

    function isCloudUrl(url) {
        return url && (url.startsWith("gdrive://") || url.startsWith("onedrive://"))
    }

    function administratorUrlForSelection() {
        if (root.selectedCount !== 1 || !root.selectedIsDir || root.selectedLocalPath.length === 0)
            return ""
        if (root.selectedUrl.startsWith("admin:"))
            return root.selectedUrl
        var path = root.selectedLocalPath
        if (!path.startsWith("/"))
            path = "/" + path
        // admin:// + an absolute POSIX path intentionally yields admin:///...
        // which is the canonical kio-admin form. KIO/Polkit will reuse an
        // existing authorization grant or prompt when one is required.
        return "admin://" + path
    }


    function administratorUrlForCurrentLocation() {
        if (root.isCloudUrl(directory.location) || directory.remote || directory.location.startsWith("admin:"))
            return ""
        var path = directory.displayLocation
        if (!path || !path.startsWith("/"))
            return ""
        return "admin://" + path
    }

    function cloudManagerFor(url) {
        if (url && url.startsWith("onedrive://"))
            return root.oneDrive
        return root.googleDrive
    }

    function currentCloudManager() {
        return directory.location.startsWith("onedrive://") ? root.oneDrive : root.googleDrive
    }

    function openLocationInput(input) {
        const info = fileOps.inspectPath(input)
        if (info && info.exists && !info.isDir) {
            root.locationCompletions = []
            if (root.pickerMode)
                root.pickerActivated([info.url])
            else
                openWithModel.openDefault(info.url, info.mimeType || "")
            // The address bar represents the current directory, not the file
            // that was just launched. Restore it after accepting a file path.
            locationField.text = directory.displayLocation
            root.forceActiveFocus()
            return true
        }
        root.navigateTo(input)
        return false
    }

    function selectedModelIndex() {
        if (!selectedUrl || !selectedUrl.length)
            return -1
        for (let i = 0; i < directory.count; ++i) {
            const item = directory.itemAt(i)
            if (item && item.itemUrl === selectedUrl)
                return i
        }
        return -1
    }

    function findTypeAheadIndex(prefix, startIndex) {
        if (!prefix || !prefix.length || directory.count <= 0)
            return -1
        const folded = prefix.toLowerCase()
        const start = Math.max(0, Number(startIndex || 0)) % directory.count
        for (let step = 0; step < directory.count; ++step) {
            const i = (start + step) % directory.count
            const item = directory.itemAt(i)
            if (item && item.name && item.name.toLowerCase().startsWith(folded))
                return i
        }
        return -1
    }

    function typeAheadSelect(text) {
        if (!text || !text.length || text === " ")
            return false
        const typed = text.toLowerCase()
        const previous = String(typeAheadBuffer || "")
        // Repeating the same single key cycles through every item beginning
        // with that key (F, F, F...), like pressing Tab through matches.
        if (typeAheadReset.running && previous.length === 1
                && previous.toLowerCase() === typed) {
            const current = selectedModelIndex()
            const index = findTypeAheadIndex(text, current >= 0 ? current + 1 : 0)
            typeAheadBuffer = text
            typeAheadReset.restart()
            if (index < 0)
                return false
            selectIndex(index, Qt.NoModifier)
            focusResultIndex(index)
            return true
        }

        let candidate = typeAheadReset.running ? previous + text : text
        let index = findTypeAheadIndex(candidate, 0)
        // If the accumulated prefix no longer matches, immediately start a new
        // prefix with the latest character instead of making the user wait for
        // the timeout.
        if (index < 0 && candidate.length > text.length) {
            candidate = text
            index = findTypeAheadIndex(candidate, 0)
        }
        typeAheadBuffer = candidate
        typeAheadReset.restart()
        if (index < 0)
            return false
        selectIndex(index, Qt.NoModifier)
        focusResultIndex(index)
        return true
    }

    function setActiveIconSize(value) {
        if (root.categoryKey === "music") {
            const nextSize = Math.max(104, Math.min(360, Math.round(value)))
            if (nextSize !== root.musicIconSize) {
                musicLibraryView.prepareForResize()
                AppTheme.musicIconSize = nextSize
            }
            return
        }
        if (root.isCategoryLocation) {
            const nextSize = Math.max(104, Math.min(360, Math.round(value)))
            if (nextSize === root.categoryIconSize)
                return
            if (root.mediaGalleryCategory && mediaGalleryLoader.item)
                mediaGalleryLoader.item.prepareForResize()
            else if (root.groupedCategory)
                groupedCategoryView.prepareForResize()
            AppTheme.categoryIconSize = nextSize
            return
        }
        if (AppTheme.useSystemIcons) {
            root.iconSize = Math.max(directorySystemIconMinimum(),
                                     Math.min(directorySystemIconMaximum(), Math.round(value)))
            return
        }
        root.iconSize = Math.max(104, Math.min(360, Math.round(value)))
    }

    function adjustIconSize(delta) {
        root.setActiveIconSize(root.activeIconSize + delta)
    }

    // Context-menu terminal: Lurviko's own panel by default, the user's
    // terminal application while Shift is held (or in builds without it).
    readonly property bool externalTerminalMode: fileOps.shiftPressed || !TerminalSupport.available
    function terminalMenuText() {
        return root.externalTerminalMode
            ? (lang.language === "tr" ? "Harici terminalde aç" : "Open in External Terminal")
            : (lang.language === "tr" ? "Terminalde aç" : "Open in Terminal")
    }
    function openTerminalFromMenu(location) {
        const external = root.externalTerminalMode
        root.closeContextMenus()
        if (external)
            fileOps.openTerminal(location)
        else
            root.requestEmbeddedTerminal(location)
    }

    function openTerminalHere() {
        fileOps.openTerminal(root.isCategoryLocation
                             ? StandardPaths.writableLocation(StandardPaths.HomeLocation)
                             : directory.location)
    }

    function isSelected(url) {
        // Touch the revision so delegates re-evaluate after selection changes.
        const revision = selectionRevision
        if (rubberSelecting)
            return rubberPreviewSelection.indexOf(url) >= 0
        return selectedLookup[url] === true
    }

    function tabScrollOffset() {
        if (directory.searchActive || root.isCategoryLocation)
            return -1
        const view = root.directoryView()
        return Math.max(0, view.contentY - view.originY)
    }

    function prepareTabScrollRestore(location, offset) {
        const numeric = Number(offset)
        pendingTabScrollLocation = String(location || "")
        pendingTabScrollOffset = Number.isFinite(numeric) && numeric >= 0 ? numeric : 0
        pendingTabScrollAttempts = 0
        pendingNavigationSelection = null
        pendingNavigationPrimaryUrl = ""
        pendingReturnUrl = ""
        tabScrollSnapshotTimer.stop()
        tabScrollRestoreRetry.stop()
        // A tab switch is not navigation inside the tab; do not let the normal
        // navigation-to-top path win the race while its model is loading.
        pendingNavigationTopLocation = ""
    }

    function navigationViewState() {
        return { "viewScrollY": directory.loading || pendingTabScrollOffset >= 0 ? -1 : tabScrollOffset(), "selectedUrls": selectedUrls.slice(),
                 "selectedUrl": selectedUrl }
    }

    function prepareNavigationViewRestore(location, state) {
        prepareTabScrollRestore(location, state ? state.viewScrollY : 0)
        pendingNavigationSelection = state && state.selectedUrls ? state.selectedUrls.slice() : []
        pendingNavigationPrimaryUrl = state ? String(state.selectedUrl || "") : ""
        rememberReturnFolder(location)
    }

    // Call before leaving the current folder for `location`.
    function rememberReturnFolder(location) {
        // In a file dialog a selected folder would be the answer instead of
        // the folder that is open.
        pendingReturnUrl = root.pickerMode ? "" : directory.childTowards(location)
    }

    function selectReturnFolder() {
        if (!pendingReturnUrl.length || directory.loading)
            return
        const index = directory.indexOfUrl(pendingReturnUrl)
        pendingReturnUrl = ""
        if (index < 0)
            return
        const url = directory.itemAt(index).itemUrl
        setSelectedUrls([url], index, index)
        if (root.columnsMode) {
            root.focusResultIndex(index)
            return
        }
        // Keep the viewport when the folder is visible in it.
        const view = root.directoryView()
        const before = view.contentY
        view.positionViewAtIndex(index, root.gridMode ? GridView.Contain : ListView.Contain)
        if (Math.abs(view.contentY - before) > 1)
            root.focusResultIndex(index)
    }

    function restorePendingTabScroll() {
        if (pendingTabScrollOffset < 0 || directory.loading)
            return
        if (pendingTabScrollLocation.length && !root.locationsEquivalent(pendingTabScrollLocation, directory.location))
            return
        const offset = pendingTabScrollOffset
        const location = pendingTabScrollLocation
        pendingNavigationTopLocation = ""
        Qt.callLater(function() {
            if (directory.loading || directory.searchActive || root.isCategoryLocation
                    || root.pendingTabScrollLocation !== location || !root.locationsEquivalent(directory.location, location)
                    || root.pendingTabScrollOffset !== offset)
                return
            wheelScrollAnimation.stop()
            const view = root.directoryView()
            view.cancelFlick()
            view.forceLayout()
            const bottom = Math.max(0, view.contentHeight - view.height)
            view.contentY = view.originY + Math.min(bottom, offset)

            // Large directories can report a temporary contentHeight while the
            // Grid/List view is still laying out recycled delegates. Do not
            // consume the saved tab offset at that transient zero/short height.
            if (bottom + 2 < offset && root.pendingTabScrollAttempts < 10) {
                ++root.pendingTabScrollAttempts
                tabScrollRestoreRetry.restart()
                return
            }

            root.pendingTabScrollOffset = -1
            root.pendingTabScrollLocation = ""
            root.pendingTabScrollAttempts = 0
            if (root.pendingNavigationSelection !== null) {
                const urls = root.pendingNavigationSelection.filter(function(url) { return directory.indexOfUrl(url) >= 0 })
                const primary = directory.indexOfUrl(root.pendingNavigationPrimaryUrl)
                root.setSelectedUrls(urls, primary, primary)
                root.pendingNavigationSelection = null
                root.pendingNavigationPrimaryUrl = ""
            }
            root.selectReturnFolder()
        })
    }

    Timer {
        id: tabScrollRestoreRetry
        interval: 55
        repeat: false
        onTriggered: root.restorePendingTabScroll()
    }

    function rememberScrollPosition() {
        // A second refresh can arrive while the first model reset is waiting to
        // restore the view.  Never replace the real saved position with the
        // temporary origin (usually 0) from that reset.
        if (scrollRestorePending || pendingTabScrollOffset >= 0)
            return
        scrollRestoreGridMode = gridMode
        scrollRestoreY = root.directoryView().contentY
        scrollRestorePending = true
    }

    function restoreScrollPosition() {
        if (!scrollRestorePending)
            return
        wheelScrollAnimation.stop()
        const view = root.columnsMode ? root.directoryView() : (scrollRestoreGridMode ? grid : listView)
        const bottom = view.originY + Math.max(0, view.contentHeight - view.height)
        view.contentY = Math.max(view.originY, Math.min(bottom, scrollRestoreY))
        scrollRestorePending = false
    }

    function refreshPreservingScroll() {
        rememberScrollPosition()
        directory.refresh()
        Qt.callLater(root.restoreScrollPosition)
    }

    function resetNavigationViewToTop() {
        const location = directory.location
        if (!pendingNavigationTopLocation.length || pendingNavigationTopLocation !== location || directory.loading)
            return
        pendingNavigationTopLocation = ""
        wheelScrollAnimation.stop()
        const view = root.directoryView()
        view.contentY = view.originY
        clearSelection()
        focusDirectoryView()
        if (pendingReturnUrl.length)
            Qt.callLater(root.selectReturnFolder)
    }

    function setPrimaryFromItem(item, index) {
        if (!item || !item.itemUrl) {
            selectedUrl = ""
            selectedLocalPath = ""
            selectedName = ""
            selectedIsDir = false
            selectedSize = 0
            selectedModified = null
            selectedMimeType = ""
            selectedSuffix = ""
            selectedSystemIconName = ""
            selectedLinkType = ""
            selectedLinkTarget = ""
            primaryIndex = -1
            serviceMenuModel.clear()
            return
        }
        selectedUrl = item.itemUrl
        selectedLocalPath = item.localPath || ""
        selectedName = item.name || ""
        selectedIsDir = !!item.isDir
        selectedSize = item.size || 0
        selectedModified = item.modified || null
        selectedMimeType = item.mimeType || ""
        selectedSuffix = item.suffix || ""
        selectedSystemIconName = item.systemIconName || ""
        selectedLinkType = item.linkType || ""
        selectedLinkTarget = item.linkTarget || ""
        primaryIndex = index
        // KDE service actions are resolved for the whole selection; do that
        // when the item menu opens (showContextMenu), not on every click.
        if (itemContextMenu.visible)
            root.updateServiceMenuContext()
        else
            serviceMenuModel.clear()
    }

    function buildSelectionLookup(urls) {
        const lookup = ({})
        for (let i = 0; i < urls.length; ++i)
            lookup[urls[i]] = true
        return lookup
    }

    function setSelectedUrls(urls, primary, anchor) {
        const nextUrls = urls.slice()
        // A cancelled pointer grab must never leave the temporary rectangle
        // preview masking a later click, keyboard selection or external reveal.
        root.cancelRubberSelection()
        selectedLookup = buildSelectionLookup(nextUrls)
        selectedUrls = nextUrls
        selectionRevision++
        selectionAnchorIndex = anchor === undefined ? selectionAnchorIndex : anchor
        if (selectedUrls.length === 0) {
            setPrimaryFromItem(null, -1)
            return
        }
        let nextIndex = primary
        if (nextIndex === undefined || nextIndex < 0)
            nextIndex = directory.indexOfUrl(selectedUrls[selectedUrls.length - 1])
        const item = directory.itemAt(nextIndex)
        if (item && item.itemUrl && selectedLookup[item.itemUrl] === true)
            setPrimaryFromItem(item, nextIndex)
        else {
            const fallbackIndex = directory.indexOfUrl(selectedUrls[selectedUrls.length - 1])
            setPrimaryFromItem(directory.itemAt(fallbackIndex), fallbackIndex)
        }
    }

    function selectIndex(index, modifiers) {
        dismissTextFocus()
        const item = directory.itemAt(index)
        if (!item || !item.itemUrl)
            return
        const ctrl = (modifiers & Qt.ControlModifier) !== 0
        const shift = (modifiers & Qt.ShiftModifier) !== 0

        if (shift) {
            const anchor = selectionAnchorIndex >= 0 ? selectionAnchorIndex
                                                    : (primaryIndex >= 0 ? primaryIndex : index)
            // Plain objects, not Set: QML's Set does a linear search per
            // lookup, which made large selections quadratic (seconds at 20k).
            const next = ctrl ? selectedUrls.slice() : []
            const seen = ctrl ? Object.assign({}, selectedLookup) : ({})
            const first = Math.min(anchor, index)
            const last = Math.max(anchor, index)
            for (let i = first; i <= last; ++i) {
                const row = directory.itemAt(i)
                if (row && row.itemUrl && seen[row.itemUrl] !== true) {
                    seen[row.itemUrl] = true
                    next.push(row.itemUrl)
                }
            }
            setSelectedUrls(next, index, anchor)
            revealIndex(index)
            return
        }

        if (ctrl) {
            let next = selectedUrls.slice()
            const pos = next.indexOf(item.itemUrl)
            if (pos >= 0)
                next.splice(pos, 1)
            else
                next.push(item.itemUrl)
            setSelectedUrls(next, pos >= 0 ? -1 : index, index)
            revealIndex(index)
            return
        }

        setSelectedUrls([item.itemUrl], index, index)
        revealIndex(index)
    }

    function reconcileSelection() {
        if (!selectedUrls.length)
            return
        // One model pass; a per-URL indexOfUrl() lookup was quadratic and
        // froze the window when tens of thousands of results were selected
        // while a search was still adding rows.
        const next = directory.presentUrls(selectedUrls)
        if (next.length !== selectedUrls.length) {
            const primary = selectedUrl.length ? directory.indexOfUrl(selectedUrl) : -1
            setSelectedUrls(next, primary, primary >= 0 ? primary : -1)
        } else if (selectedUrl.length) {
            primaryIndex = directory.indexOfUrl(selectedUrl)
        }
    }

    function selectAll() {
        const next = directory.allItemUrls()
        setSelectedUrls(next, next.length ? 0 : -1, next.length ? 0 : -1)
    }

    // Category selections always contain real file URLs, never category:/ paths.
    function categorySelectionUrls() {
        const items = root.categoryKey === "music" ? musicLibraryView.selectionTracks()
                    : root.mediaGalleryCategory ? root.galleryFilesForView() : root.groupedCategoryFiles
        return categoryItemUrls(items)
    }
    function categoryItemUrls(items) {
        const found = []
        const seen = ({})
        const source = items || []
        for (let i = 0; i < source.length; ++i) {
            const url = String(source[i].itemUrl || source[i].url || "")
            if (url.length && seen[url] !== true) {
                seen[url] = true
                found.push(url)
            }
        }
        return found
    }
    // Date-group headers ask this on every selection change. Groups of
    // copied files can hold thousands of items, so rule out the common case
    // (fewer selected than in the group) before collecting their URLs.
    function categoryGroupSelected(items) {
        const revision = root.selectionRevision
        if (!items || !items.length || root.selectedCount < items.length)
            return false
        const lookup = root.selectedLookup
        for (let i = 0; i < items.length; ++i) {
            const url = String(items[i].itemUrl || items[i].url || "")
            if (url.length && lookup[url] !== true)
                return false
        }
        return true
    }
    function categoryUrlsSelected(urls) {
        const revision = root.selectionRevision
        if (!urls.length || root.selectedCount < urls.length)
            return false
        const lookup = root.selectedLookup
        for (let i = 0; i < urls.length; ++i)
            if (lookup[urls[i]] !== true) return false
        return true
    }
    function toggleCategoryUrls(urls) {
        if (!urls.length) return
        let next
        if (categoryUrlsSelected(urls)) {
            const drop = ({})
            for (let i = 0; i < urls.length; ++i) drop[urls[i]] = true
            next = root.selectedUrls.filter(function(url) { return drop[url] !== true })
        } else {
            const lookup = root.selectedLookup
            const present = directory.presentUrls(urls)
            next = root.selectedUrls.slice()
            const added = ({})
            for (let i = 0; i < present.length; ++i) {
                const url = present[i]
                if (lookup[url] !== true && added[url] !== true) {
                    added[url] = true
                    next.push(url)
                }
            }
        }
        setSelectedUrls(next, -1, -1)
    }
    function categoryContextForUrls(urls, source, x, y) {
        urls = directory.presentUrls(urls)
        if (!urls.length) return
        if (!categoryUrlsSelected(urls)) setSelectedUrls(urls, -1, -1)
        if (root.selectedCount) root.showContextMenu(itemContextMenu, source, x, y)
    }
    function openCategorySettings() {
        if (root.mediaGalleryCategory) {
            if (mediaGalleryLoader.item) mediaGalleryLoader.item.openSettings()
        } else if (root.isCategoryLocation) categorySettingsPopup.open()
    }

    function openCategoryActions(source) {
        if (root.selectedCount) root.showContextMenu(itemContextMenu, source, 0, source.height)
    }

    function togglePrimarySelection() {
        if (primaryIndex < 0) {
            if (directory.count > 0)
                selectIndex(0, Qt.NoModifier)
            return
        }
        selectIndex(primaryIndex, Qt.ControlModifier)
    }

    function clearSelection() {
        root.cancelRubberSelection()
        selectedLookup = ({})
        selectedUrls = []
        selectionRevision++
        selectionAnchorIndex = -1
        primaryIndex = -1
        selectedUrl = ""
        selectedLocalPath = ""
        selectedName = ""
        selectedIsDir = false
        selectedSize = 0
        selectedModified = null
        selectedMimeType = ""
        selectedSuffix = ""
        selectedSystemIconName = ""
        serviceMenuModel.clear()
    }

    function selectedLocalOrRemoteUrls() {
        return selectedUrls.slice()
    }

    function dragUrlsFor(itemUrl) {
        if (root.isSelected(itemUrl) && root.selectedUrls.length > 1)
            return root.selectedUrlsInViewOrder()
        return itemUrl && itemUrl.length ? [itemUrl] : []
    }

    function dragMimeDataFor(itemUrl) {
        return ({ "text/uri-list": root.dragUrlsFor(itemUrl).join("\r\n") })
    }

    function dragPreviewEntries(itemUrl, preparedUrls) {
        const urls = preparedUrls && preparedUrls.length ? preparedUrls : root.dragUrlsFor(itemUrl)
        const ordered = []
        if (itemUrl && urls.indexOf(itemUrl) >= 0)
            ordered.push(itemUrl)
        for (let i = 0; i < urls.length; ++i) {
            if (urls[i] !== itemUrl)
                ordered.push(urls[i])
        }

        const preview = []
        for (let i = 0; i < ordered.length && preview.length < 3; ++i) {
            const index = directory.indexOfUrl(ordered[i])
            const item = index >= 0 ? directory.itemAt(index) : null
            if (!item)
                continue
            preview.push({
                "name": item.name || "",
                "iconSource": root.iconForItem(item.isDir, item.suffix, item.systemIconName, item.name)
            })
        }
        return preview
    }

    function dropUrls(sourceUrls, destination, copyMode) {
        if (!sourceUrls || sourceUrls.length === 0 || !destination)
            return

        const filtered = []
        for (let i = 0; i < sourceUrls.length; ++i) {
            const url = String(sourceUrls[i] || "")
            if (!url.length || url === destination)
                continue
            // Dropping an item back onto the background of the directory it
            // already belongs to is a cancelled drag, not a copy/move.
            if (fileOps.isSourceAlreadyInDestination(url, destination))
                continue
            filtered.push(url)
        }
        if (filtered.length === 0)
            return

        const destinationIsCloud = root.isCloudUrl(destination)
        if (destinationIsCloud) {
            const destinationManager = root.cloudManagerFor(destination)
            for (let i = 0; i < filtered.length; ++i) {
                const sourceUrl = filtered[i]
                const sourceIsCloud = root.isCloudUrl(sourceUrl)
                if (sourceIsCloud) {
                    if ((sourceUrl.startsWith("gdrive://") && destination.startsWith("gdrive://"))
                            || (sourceUrl.startsWith("onedrive://") && destination.startsWith("onedrive://"))) {
                        if (copyMode)
                            destinationManager.copyItem(sourceUrl, destination)
                        else
                            destinationManager.moveItem(sourceUrl, destination)
                    } else {
                        root.requestToast(lang.language === "tr" ? "Bulut sağlayıcıları arasında doğrudan sürükle-bırak henüz desteklenmiyor." : "Direct drag and drop between cloud providers is not supported yet.")
                        return
                    }
                } else {
                    destinationManager.uploadFile(sourceUrl, destination)
                }
            }
            return
        }

        for (let i = 0; i < filtered.length; ++i) {
            if (root.isCloudUrl(filtered[i])) {
                // Preserve the existing cloud-to-local limitation instead of
                // partially moving a mixed selection.
                root.dropUrl(filtered[i], destination, copyMode)
                return
            }
        }

        root.armResultSelectionForUrls(filtered, destination)
        if (copyMode)
            fileOps.copyMany(filtered, destination)
        else
            fileOps.moveMany(filtered, destination)
    }

    function selectedUrlsInViewOrder() {
        if (!selectedUrls.length)
            return []
        const items = selectedItemsInViewOrder()
        const ordered = []
        for (let index = 0; index < items.length; ++index)
            ordered.push(items[index].itemUrl)
        return ordered.length === selectedUrls.length ? ordered : selectedUrls.slice()
    }

    // One lookup per selection state: the item menu asks for this from
    // several checks (open with, compress, share, folders) as it opens.
    // Mutated in place (no change notification): the item menu's bindings
    // read it while they are evaluated, so assigning a new value formed a
    // binding loop.
    readonly property var selectedItemsCache: ({ key: "", items: [] })
    // Set while the item context menu is shown. Its submenus' selection-wide
    // checks bind to this rather than to the menu's own visible property,
    // which depends on their size and formed a binding loop.
    property bool itemMenuLive: false
    function selectedItemsInViewOrder() {
        if (!selectedUrls.length)
            return []
        // Keep bindings aware of arriving rows, but marshal only selected
        // items into JavaScript instead of rebuilding every result's map.
        const count = directory.count
        if (count <= 0)
            return []
        const key = selectionRevision + "|" + count + "|" + directory.location
        const cache = selectedItemsCache
        if (cache.key === key)
            return cache.items
        const items = directory.selectionEntries(selectedUrls)
        cache.key = key
        cache.items = items
        return items
    }

    // KFileItemListProperties inspects every selected item synchronously.
    readonly property int serviceMenuSelectionLimit: 2000
    function updateServiceMenuContext() {
        if (root.selectedCount <= 0 || root.selectedCount > root.serviceMenuSelectionLimit) {
            serviceMenuModel.clear()
            return
        }

        const items = root.selectedItemsInViewOrder()
        if (items.length !== root.selectedCount) {
            serviceMenuModel.clear()
            return
        }

        // Preserve the old single-folder behavior, but allow KDE service
        // actions to evaluate a real multi-selection.  KFileItemActions then
        // exposes only actions that are applicable to the selection as a whole.
        if (items.length === 1 && items[0].isDir) {
            serviceMenuModel.clear()
            return
        }

        const urls = []
        const mimeTypes = []
        for (let i = 0; i < items.length; ++i) {
            const url = String(items[i].itemUrl || "")
            if (!url.length || root.isCloudUrl(url) || url.startsWith("admin:")) {
                serviceMenuModel.clear()
                return
            }
            urls.push(url)
            mimeTypes.push(String(items[i].mimeType || ""))
        }
        serviceMenuModel.setContexts(urls, mimeTypes)
    }

    function compressionSelectionUrls() {
        const items = root.selectedItemsInViewOrder()
        if (!items.length || items.length !== root.selectedCount)
            return []
        const urls = []
        for (let i = 0; i < items.length; ++i) {
            const url = String(items[i].itemUrl || "")
            const localPath = String(items[i].localPath || "")
            if (!url.length || !localPath.length || root.isCloudUrl(url) || url.startsWith("admin:"))
                return []
            urls.push(url)
        }
        return urls
    }

    function openWithSelectionUrls() {
        if (root.selectedCount === 1 && root.selectedIsDir)
            return []
        // Resolve directly from the selected URL set rather than relying on the
        // delegate/view ordering. This keeps Open With available even when the
        // selection was created by rubber-band, Ctrl/Shift selection or after a
        // model refresh.
        const urls = []
        const source = selectedUrls && selectedUrls.length ? selectedUrls : (selectedUrl.length ? [selectedUrl] : [])
        // Resolve all rows in one model pass (not one linear lookup per URL).
        const folders = ({})
        const rows = source === selectedUrls ? selectedItemsInViewOrder() : directory.itemsForUrls(source)
        for (let i = 0; i < rows.length; ++i) {
            if (rows[i] && rows[i].isDir)
                folders[String(rows[i].itemUrl)] = true
        }
        for (let i = 0; i < source.length; ++i) {
            const url = source[i]
            // A just-refreshed selection can temporarily outlive the matching
            // model row. Do not disable Open With solely because the row is
            // momentarily unavailable; the selected URL is still authoritative.
            if (folders[String(url)] === true || root.isCloudUrl(url) || String(url).startsWith("admin:"))
                return []
            urls.push(url)
        }
        return urls
    }

    function canOpenSelectionWithSameApp() {
        const urls = openWithSelectionUrls()
        return urls.length > 0
    }

    function selectedFolderUrls() {
        const items = root.selectedItemsInViewOrder()
        if (!items.length || items.length !== root.selectedCount)
            return []
        const urls = []
        for (let i = 0; i < items.length; ++i) {
            if (!items[i].isDir)
                return []
            urls.push(String(items[i].itemUrl))
        }
        return urls
    }

    function localUploadSelectionUrls() {
        const items = selectedItemsInViewOrder()
        const urls = []
        for (let i = 0; i < items.length; ++i) {
            const item = items[i]
            if (!item || root.isCloudUrl(item.itemUrl) || String(item.itemUrl).startsWith("admin:")
                    || !item.localPath || !item.localPath.length)
                return []
            urls.push(item.itemUrl)
        }
        return urls
    }

    function sendSelectionToPrivateVault(removeOriginals) {
        if (!root.privateVault || !root.privateVault.unlocked || root.privateVault.busy)
            return
        const urls = root.localUploadSelectionUrls()
        if (!urls.length || urls.length !== root.selectedCount)
            return
        // The application-level vault transfer card receives progress and
        // completion/error signals. Avoid showing a second overlapping toast.
        const started = root.privateVault.importToReceived(urls, !!removeOriginals)
        if (started && removeOriginals) {
            root.vaultRemoveOriginLocation = root.currentLocation
            root.vaultRemovePending = true
        }
    }

    function shareSelectionContainsDirectory() {
        const items = selectedItemsInViewOrder()
        for (let i = 0; i < items.length; ++i) {
            if (items[i] && items[i].isDir)
                return true
        }
        return false
    }

    // Number of files (not folders) behind the current Open With context.
    property int openWithFileCount: 0

    function prepareOpenWithSelection() {
        const urls = openWithSelectionUrls()
        root.openWithFileCount = urls.length
        // A previous context menu may still be exiting after a right click on
        // another file. Derive the application from the *new* primary file and
        // its known MIME type before showing any menu, not from last menu state.
        if (urls.length === 1)
            openWithModel.setContext(String(urls[0]), root.selectedMimeType || "")
        else
            openWithModel.setContextMany(urls)
    }

    function visibleUrlsSnapshot() {
        const urls = []
        for (let index = 0; index < directory.count; ++index) {
            const item = directory.itemAt(index)
            if (item && item.itemUrl)
                urls.push(item.itemUrl)
        }
        return urls
    }

    function visibleItemSignatureSnapshot() {
        const signatures = ({})
        for (let index = 0; index < directory.count; ++index) {
            const item = directory.itemAt(index)
            if (!item || !item.itemUrl)
                continue
            let modified = ""
            if (item.modified) {
                if (item.modified.getTime)
                    modified = String(item.modified.getTime())
                else
                    modified = String(item.modified)
            }
            signatures[item.itemUrl] = String(item.size || 0) + "|" + modified
        }
        return signatures
    }

    function resultNameFromUrl(url) {
        if (!url || !url.length)
            return ""
        let clean = String(url)
        const query = clean.indexOf("?")
        if (query >= 0)
            clean = clean.substring(0, query)
        while (clean.length > 1 && clean.endsWith("/"))
            clean = clean.substring(0, clean.length - 1)
        const slash = clean.lastIndexOf("/")
        const encoded = slash >= 0 ? clean.substring(slash + 1) : clean
        try { return decodeURIComponent(encoded) } catch (e) { return encoded }
    }

    function clearPendingResultSelection() {
        pendingResultSelection = false
        pendingResultAwaitRefresh = false
        pendingResultMode = ""
        pendingResultLocation = ""
        pendingResultNames = []
        pendingRenameSourceUrls = []
        pendingRenameResultUrls = []
        pendingResultBeforeUrls = []
        pendingResultRevealSingle = false
        pendingResultBeforeSignatures = ({})
        pendingResultKeepUntilMatch = false
        pendingResultTimeout.stop()
    }

    function armResultSelectionForUrls(sourceUrls, destinationLocation) {
        if (destinationLocation !== directory.location) {
            clearPendingResultSelection()
            return
        }
        const names = []
        for (let i = 0; i < sourceUrls.length; ++i) {
            const name = resultNameFromUrl(sourceUrls[i])
            if (name.length && names.indexOf(name) < 0)
                names.push(name)
        }
        pendingResultSelection = names.length > 0
        pendingResultAwaitRefresh = false
        pendingResultMode = "names"
        pendingResultLocation = destinationLocation
        pendingResultNames = names
        pendingResultBeforeUrls = []
        pendingResultBeforeSignatures = ({})
        pendingResultKeepUntilMatch = false
        pendingResultRevealSingle = true
    }

    function armResultSelectionForNames(names, destinationLocation) {
        if (destinationLocation !== directory.location) {
            clearPendingResultSelection()
            return
        }
        const uniqueNames = []
        for (let i = 0; i < names.length; ++i) {
            const name = String(names[i] || "").trim()
            if (name.length && uniqueNames.indexOf(name) < 0)
                uniqueNames.push(name)
        }
        pendingResultSelection = uniqueNames.length > 0
        pendingResultAwaitRefresh = false
        pendingResultMode = "names"
        pendingResultLocation = destinationLocation
        pendingResultNames = uniqueNames
        pendingResultBeforeUrls = []
        pendingResultBeforeSignatures = ({})
        pendingResultKeepUntilMatch = true
        pendingResultRevealSingle = true
        if (pendingResultSelection)
            pendingResultTimeout.restart()
    }

    function armResultSelectionForNewItems(destinationLocation, revealIfSingle) {
        if (destinationLocation !== directory.location) {
            clearPendingResultSelection()
            return
        }
        pendingResultSelection = true
        pendingResultAwaitRefresh = false
        pendingResultMode = "newItems"
        pendingResultLocation = destinationLocation
        pendingResultNames = []
        pendingResultBeforeUrls = visibleUrlsSnapshot()
        pendingResultBeforeSignatures = ({})
        pendingResultKeepUntilMatch = false
        pendingResultRevealSingle = revealIfSingle === undefined ? true : !!revealIfSingle
    }

    function armResultSelectionForChangedItems(destinationLocation) {
        if (destinationLocation !== directory.location) {
            clearPendingResultSelection()
            return
        }
        pendingResultSelection = true
        pendingResultAwaitRefresh = false
        pendingResultMode = "changedItems"
        pendingResultLocation = destinationLocation
        pendingResultNames = []
        pendingResultBeforeUrls = []
        pendingResultBeforeSignatures = visibleItemSignatureSnapshot()
        pendingResultKeepUntilMatch = true
        pendingResultRevealSingle = true
        pendingResultTimeout.restart()
    }

    function armResultSelectionForRename(sourceUrls, knownResultUrls) {
        clearPendingResultSelection()
        pendingResultSelection = sourceUrls.length > 0
        pendingResultMode = "rename"
        pendingResultLocation = directory.location
        pendingRenameSourceUrls = sourceUrls.slice()
        pendingRenameResultUrls = knownResultUrls ? knownResultUrls.slice() : []
        pendingResultKeepUntilMatch = true
        pendingResultRevealSingle = true
        pendingResultTimeout.restart()
    }

    function finalizePendingResultSelection() {
        if (!pendingResultSelection || !pendingResultAwaitRefresh || directory.loading)
            return
        if (pendingResultLocation !== directory.location) {
            clearPendingResultSelection()
            return
        }

        const matches = []
        let primary = -1
        for (let index = 0; index < directory.count; ++index) {
            const item = directory.itemAt(index)
            if (!item || !item.itemUrl)
                continue
            let include = false
            if (pendingResultMode === "newItems")
                include = pendingResultBeforeUrls.indexOf(item.itemUrl) < 0
            else if (pendingResultMode === "names")
                include = pendingResultNames.indexOf(item.name) >= 0
            else if (pendingResultMode === "rename")
                include = pendingRenameResultUrls.indexOf(String(item.itemUrl)) >= 0
            else if (pendingResultMode === "changedItems") {
                let modified = ""
                if (item.modified) {
                    if (item.modified.getTime)
                        modified = String(item.modified.getTime())
                    else
                        modified = String(item.modified)
                }
                const signature = String(item.size || 0) + "|" + modified
                include = pendingResultBeforeSignatures[item.itemUrl] === undefined
                       || pendingResultBeforeSignatures[item.itemUrl] !== signature
            }
            if (include) {
                matches.push(item.itemUrl)
                if (primary < 0)
                    primary = index
            }
        }

        if (!matches.length && pendingResultKeepUntilMatch)
            return

        const revealResult = pendingResultRevealSingle && matches.length > 0
        if (matches.length)
            setSelectedUrls(matches, primary, primary)
        clearPendingResultSelection()
        if (revealResult && primary >= 0) {
            const primaryUrl = matches[0]
            Qt.callLater(function() {
                // Scrolling could recycle the row that is being renamed.
                if (root.inlineRenameUrl.length)
                    return
                if (!root.keyboardInUse())
                    root.focusDirectoryView()
                root.focusResultIndex(directory.indexOfUrl(primaryUrl))
            })
        }
    }

    function copySelection() {
        if (selectedUrls.length)
            fileOps.copyToClipboard(selectedLocalOrRemoteUrls(), false)
    }

    function cutSelection() {
        if (selectedUrls.length)
            fileOps.copyToClipboard(selectedLocalOrRemoteUrls(), true)
    }

    function pasteHere() {
        if (root.isCategoryLocation)
            return
        if (!root.isCloudUrl(directory.location) && fileOps.canPaste) {
            // Do not infer pasted results from destination mtime/size changes.
            // A moved source directory can change its own mtime while its
            // children are removed, and an overwrite may keep an identical
            // size/timestamp.  FileOperations emits the exact top-level target
            // URLs that KIO actually completed; Skip/Skip All items are absent.
            root.clearPendingResultSelection()
            fileOps.pasteFromClipboard(directory.location)
        }
    }

    function pasteIntoSelection() {
        if (selectedCount === 1 && selectedIsDir && !selectedIsCloud && fileOps.canPaste)
            fileOps.pasteFromClipboard(selectedUrl)
    }

    function duplicateSelection() {
        if (!selectedUrls.length)
            return
        if (root.isCategoryLocation) {
            // Each copy stays beside its own source; category:/ is not a destination.
            for (const url of selectedLocalOrRemoteUrls()) fileOps.duplicateItem(url)
            return
        }
        if (root.isCloudUrl(directory.location)) {
            const manager = root.currentCloudManager()
            for (let i = 0; i < selectedUrls.length; ++i)
                manager.copyItem(selectedUrls[i], directory.location)
        } else if (selectedUrls.length === 1) {
            root.armResultSelectionForNewItems(directory.location)
            fileOps.duplicateItem(selectedUrls[0])
        } else {
            root.armResultSelectionForNewItems(directory.location)
            fileOps.duplicateMany(selectedLocalOrRemoteUrls(), directory.location)
        }
    }

    function undoLastOperation() {
        if (!fileOps.undoLastOperation())
            root.requestToast(lang.language === "tr" ? "Geri alınacak işlem yok." : "There is no operation to undo.")
    }

    function renameSelection() {
        if (selectedCount < 1 || !selectedUrl.length)
            return
        // A closing popup restores the previously focused item when its exit
        // animation ends, which would take focus straight back from the inline
        // editor (on slow machines the editor is already up by then). Whatever
        // starts the rename - menu entry, shortcut or script - wait until the
        // item menu is fully closed; its onClosed handler calls us again.
        if (itemContextMenu.visible) {
            itemContextMenu.pendingRenameSelection = JSON.stringify(root.selectedUrls)
            itemContextMenu.dismiss()
            return
        }
        if (selectedCount > 1 && root.isCloudUrl(directory.location)) {
            root.requestToast(lang.language === "tr"
                              ? "Bulut öğeleri yalnızca tek tek yeniden adlandırılabilir."
                              : "Cloud items can only be renamed one at a time.")
            return
        }
        if (selectedCount === 1 && !(root.mediaGalleryCategory || root.categoryKey === "music")) {
            beginInlineRename()
            return
        }
        // Media/music cards have no inline filename editor; reuse the existing
        // single-file dialog rather than starting an invisible rename session.
        renameDialog.batchMode = selectedCount > 1
        renameDialog.targetUrls = selectedUrlsInViewOrder()
        renameDialog.errorText = ""
        renameInput.text = renameDialog.batchMode
                         ? (lang.language === "tr" ? "Yeni ad ###" : "New name ###")
                         : selectedName
        batchRenameStart.value = 1
        renameDialog.open()
        // Not after the opening animation: that lost the first typed keys.
        renameInput.forceActiveFocus()
        // Keep the extension outside the selection, like Dolphin.
        // Dotfiles such as .bashrc have no filename extension here.
        const dot = renameDialog.batchMode || root.selectedIsDir ? -1 : renameInput.text.lastIndexOf(".")
        if (dot > 0)
            renameInput.select(0, dot)
        else
            renameInput.selectAll()
    }

    function beginInlineRename() {
        if (selectedCount !== 1 || !selectedUrl.length)
            return
        closeContextMenus()

        // Starting rename on another item must never be blocked by a stale
        // inline editor. Treat the unfinished editor like an explicit cancel;
        // its deferred focus-loss callback sees a different URL and becomes a
        // harmless no-op. This also keeps F2/right-click rename deterministic.
        if (inlineRenameUrl.length && inlineRenameUrl !== selectedUrl) {
            inlineRenameUrl = ""
            inlineRenameOriginalName = ""
            inlineRenameEditor = null
        }

        inlineRenameOriginalName = selectedName
        inlineRenameUrl = selectedUrl
    }

    function prepareInlineRenameEditor(editor, itemName, itemIsDir) {
        if (!editor || !editor.visible)
            return
        inlineRenameEditor = editor
        editor.text = itemName
        editor.forceActiveFocus()
        const dot = itemIsDir ? -1 : itemName.lastIndexOf(".")
        if (dot > 0)
            editor.select(0, dot)
        else
            editor.selectAll()
    }

    function cancelInlineRename() {
        if (!inlineRenameUrl.length)
            return
        inlineRenameUrl = ""
        inlineRenameOriginalName = ""
        inlineRenameEditor = null
        root.forceActiveFocus()
    }

    function needsHiddenNameConfirmation(name, originalName) {
        return !AppTheme.skipHiddenNameConfirmation && name.startsWith(".")
               && name !== "." && name !== ".." && !String(originalName || "").startsWith(".")
    }

    function requestHiddenNameConfirmation(actionType, name, targetUrl) {
        hiddenRenameDialog.actionType = actionType
        hiddenRenameDialog.targetUrl = targetUrl
        hiddenRenameDialog.newName = name
        hiddenRenameDialog.open()
    }

    function commitInlineRename(itemUrl, value, allowHidden, advancing) {
        if (!inlineRenameUrl.length || inlineRenameUrl !== itemUrl)
            return true
        // Opening a modal moves focus out of the inline field. Its deferred
        // focus-loss callback must not submit the rename a second time.
        if (hiddenRenameDialog.actionType === "rename" && hiddenRenameDialog.targetUrl.length && !allowHidden)
            return false
        const newName = value.trim()
        if (!newName.length) {
            root.requestToast(lang.language === "tr" ? "Ad boş bırakılamaz." : "Name cannot be empty.")
            return false
        }
        if (newName === inlineRenameOriginalName) {
            cancelInlineRename()
            return true
        }

        if (!allowHidden && needsHiddenNameConfirmation(newName, inlineRenameOriginalName)) {
            requestHiddenNameConfirmation("rename", newName, itemUrl)
            return false
        }

        const targetUrl = inlineRenameUrl
        const originalName = inlineRenameOriginalName
        inlineRenameUrl = ""
        inlineRenameOriginalName = ""
        // Hidden entries cannot be selected in a view that excludes them.
        // Tab/Shift+Tab keeps focus on the next editor instead of the result.
        if (!advancing && (!newName.startsWith(".") || root.showHiddenFiles || root.isCategoryLocation))
            armResultSelectionForRename([targetUrl], root.isCloudUrl(targetUrl) ? [targetUrl] : [])
        if (targetUrl.startsWith("gdrive://")) {
            directory.googleRenameItem(targetUrl, newName)
            root.forceActiveFocus()
            return true
        }
        if (targetUrl.startsWith("onedrive://")) {
            directory.oneDriveRenameItem(targetUrl, newName)
            root.forceActiveFocus()
            return true
        }
        if (fileOps.renameItem(targetUrl, newName)) {
            root.forceActiveFocus()
            return true
        }

        inlineRenameOriginalName = originalName
        inlineRenameUrl = targetUrl
        clearPendingResultSelection()
        root.requestToast(lang.localizeMessage(fileOps.lastError))
        return false
    }

    // File-manager style sequential rename: Tab commits the current editor and
    // immediately opens the next visible row/card in rename mode.  Capture the
    // neighbour URL before committing because a successful rename may change
    // the current row's sort position.
    function commitInlineRenameAndAdvance(itemUrl, value, backwards) {
        const currentIndex = directory.indexOfUrl(itemUrl)
        let nextUrl = ""
        if (currentIndex >= 0) {
            const nextIndex = backwards ? currentIndex - 1 : currentIndex + 1
            if (nextIndex >= 0 && nextIndex < directory.count) {
                const nextItem = directory.itemAt(nextIndex)
                if (nextItem && nextItem.itemUrl)
                    nextUrl = nextItem.itemUrl
            }
        }

        if (!commitInlineRename(itemUrl, value, false, true))
            return false

        if (!nextUrl.length)
            return true

        // The rename can cause a lightweight model update. Resolve the saved
        // neighbour by URL after the current key event has fully unwound.
        Qt.callLater(function() {
            const nextIndex = directory.indexOfUrl(nextUrl)
            if (nextIndex < 0)
                return
            root.selectIndex(nextIndex, Qt.NoModifier)
            Qt.callLater(function() {
                if (root.selectedCount === 1 && root.selectedUrl === nextUrl)
                    root.beginInlineRename()
            })
        })
        return true
    }

    function batchRenamePreviewName(url, position) {
        const itemIndex = directory.indexOfUrl(url)
        const item = itemIndex >= 0 ? directory.itemAt(itemIndex) : null
        const originalName = item ? item.name : decodeURIComponent(url.substring(url.lastIndexOf("/") + 1))
        const isDirectory = item ? item.isDir : false
        let extension = ""
        if (!isDirectory) {
            const dot = originalName.lastIndexOf(".")
            if (dot > 0)
                extension = originalName.substring(dot)
        }
        let pattern = renameInput.text.trim()
        const numberValue = batchRenameStart.value + position
        const match = pattern.match(/#+/)
        if (match) {
            let numberText = String(numberValue)
            while (numberText.length < match[0].length)
                numberText = "0" + numberText
            pattern = pattern.replace(match[0], numberText)
        } else {
            pattern += numberValue
        }
        return pattern + extension
    }

    function batchRenamePreviewText() {
        const urls = renameDialog.targetUrls || []
        const count = Math.min(urls.length, 3)
        const rows = []
        for (let index = 0; index < count; ++index)
            rows.push(batchRenamePreviewName(urls[index], index))
        if (urls.length > count)
            rows.push(lang.language === "tr" ? "… ve " + (urls.length - count) + " öğe daha" : "… and " + (urls.length - count) + " more")
        return rows.join("\n")
    }

    function commitRename(allowHidden) {
        const newName = renameInput.text.trim()
        if (!newName.length) {
            renameDialog.errorText = lang.language === "tr" ? "Ad boş bırakılamaz." : "Name cannot be empty."
            return false
        }

        if (renameDialog.batchMode) {
            if (!allowHidden && renameDialog.targetUrls.some(function(url) {
                const itemIndex = directory.indexOfUrl(url)
                const item = itemIndex >= 0 ? directory.itemAt(itemIndex) : null
                const oldName = item ? item.name : decodeURIComponent(url.substring(url.lastIndexOf("/") + 1))
                return root.needsHiddenNameConfirmation(newName, oldName)
            })) {
                requestHiddenNameConfirmation("batch_rename", newName, directory.location)
                return false
            }
            if (!newName.startsWith(".") || root.showHiddenFiles || root.isCategoryLocation)
                armResultSelectionForRename(renameDialog.targetUrls)
            if (fileOps.batchRename(renameDialog.targetUrls, newName, batchRenameStart.value))
                renameDialog.close()
            else {
                renameDialog.errorText = lang.localizeMessage(fileOps.lastError)
                clearPendingResultSelection()
                return false
            }
            return true
        }

        armResultSelectionForRename([root.selectedUrl], root.selectedIsCloud ? [root.selectedUrl] : [])
        if (root.selectedIsGoogleDrive) {
            directory.googleRenameItem(root.selectedUrl, newName)
            renameDialog.close()
        } else if (root.selectedIsOneDrive) {
            directory.oneDriveRenameItem(root.selectedUrl, newName)
            renameDialog.close()
        } else if (fileOps.renameItem(root.selectedUrl, newName)) {
            renameDialog.close()
        } else {
            renameDialog.errorText = lang.localizeMessage(fileOps.lastError)
            clearPendingResultSelection()
            return false
        }
        return true
    }

    function openSelected() {
        if (!selectedUrls.length)
            return
        if (root.pickerMode) {
            const chosen = selectedItemsInViewOrder()
            const files = chosen.filter(function(item) { return item && !item.isDir })
                                .map(function(item) { return String(item.itemUrl) })
            if (files.length)
                root.pickerActivated(files)
            else if (chosen.length === 1 && chosen[0])
                root.navigateTo(String(chosen[0].itemUrl))
            return
        }

        const items = selectedItemsInViewOrder()
        if (items.length <= 1) {
            if (selectedUrl.length)
                openItem(selectedUrl, selectedIsDir, selectedName, selectedMimeType)
            return
        }

        const ordinaryUrls = []
        // Media handled by Lurviko's viewers (Settings → Operations), by kind,
        // in view order.
        const internal = ({ image: [], video: [], audio: [] })
        const visualOrder = []
        for (let i = 0; i < items.length; ++i) {
            const item = items[i]
            if (!item || !item.itemUrl)
                continue
            const kind = !item.isDir && String(item.itemUrl).startsWith("file:")
                ? root.internalMediaKind(item.name || "", item.mimeType || "") : ""
            if (kind.length && (kind !== "audio" || root.musicPlayer)) {
                internal[kind].push(item)
                if (kind !== "audio" && visualOrder.indexOf(kind) < 0) visualOrder.push(kind)
            } else if (item.isDir) {
                root.requestNewTab(item.itemUrl)
            } else if (root.isCloudUrl(item.itemUrl)) {
                root.cloudManagerFor(item.itemUrl).downloadAndOpen(item.itemUrl, item.name || "", item.mimeType || "")
            } else if (root.isAppImage(item.name || "", item.mimeType || "")) {
                fileOps.runExecutable(item.itemUrl)
            } else if (String(item.itemUrl).startsWith("admin://")) {
                root.adminEditor.openUrl(item.itemUrl)
            } else {
                ordinaryUrls.push(item.itemUrl)
            }
        }
        // One full-window viewer at a time: the kind selected first opens in
        // Lurviko, any other visual kind keeps its default application.
        for (let k = 0; k < visualOrder.length; ++k) {
            const group = internal[visualOrder[k]]
            const urls = group.map(function(item) { return String(item.itemUrl) })
            if (k > 0 || !root.openMediaInternally(urls[0], group[0].name || "", group[0].mimeType || "", urls))
                for (const url of urls) ordinaryUrls.push(url)
        }
        if (internal.audio.length) {
            const songs = internal.audio
            root.openMediaInternally(String(songs[0].itemUrl), songs[0].name || "", songs[0].mimeType || "",
                                     songs.map(function(item) { return String(item.itemUrl) }))
        }
        if (ordinaryUrls.length > 0)
            openWithModel.openDefaults(ordinaryUrls)
    }

    function trashSelection() {
        if (!selectedUrls.length)
            return
        if (directory.location.startsWith("gdrive://")) {
            for (let i = 0; i < selectedUrls.length; ++i)
                directory.googleTrashItem(selectedUrls[i])
        } else if (directory.location.startsWith("onedrive://")) {
            for (let i = 0; i < selectedUrls.length; ++i)
                directory.oneDriveTrashItem(selectedUrls[i])
        } else if (selectedUrls.length === 1) {
            fileOps.trashItem(selectedUrls[0])
        } else {
            fileOps.trashMany(selectedLocalOrRemoteUrls())
        }
    }

    function performPermanentDelete() {
        if (!selectedUrls.length)
            return
        if (directory.location.startsWith("gdrive://")) {
            for (let i = 0; i < selectedUrls.length; ++i)
                directory.googleDeleteItem(selectedUrls[i])
        } else if (directory.location.startsWith("onedrive://")) {
            for (let i = 0; i < selectedUrls.length; ++i)
                directory.oneDriveDeleteItem(selectedUrls[i])
        } else if (selectedUrls.length === 1) {
            fileOps.removeItem(selectedUrls[0])
        } else {
            fileOps.removeMany(selectedUrls)
        }
    }

    function deleteSelection() {
        if (!selectedUrls.length)
            return
        if (AppTheme.skipPermanentDeleteConfirmation) {
            performPermanentDelete()
            return
        }
        confirmDeleteDialog.open()
    }

    function showPropertiesForSelection() {
        if (selectedCount > 0 && selectedUrl.length)
            openPropertiesForSelection()
    }

    function prepareLinkDialog(dialog, nameInput, targetInput, fromSelection) {
        if (fromSelection) {
            if (!root.selectedCanCreateLink)
                return
            const info = fileOps.navigationTarget(root.selectedUrl, root.selectedLocalPath)
            if (!info.parentLocation || !info.localPath)
                return
            // Search and category results may belong to another local folder.
            dialog.destinationLocation = root.locationsEquivalent(info.parentLocation, directory.location)
                                         ? directory.location : String(info.parentLocation)
            targetInput.text = String(info.localPath)
        } else {
            if (!root.currentLocationIsLocal)
                return
            dialog.destinationLocation = directory.location
            targetInput.text = ""
        }
        nameInput.text = ""
        dialog.open()
        Qt.callLater(function() { nameInput.forceActiveFocus() })
    }

    function showNewSymlinkDialog(fromSelection) {
        prepareLinkDialog(newSymlinkDialog, newSymlinkNameInput, newSymlinkTargetInput, fromSelection)
    }

    function showNewHardlinkDialog(fromSelection) {
        if (fromSelection && (root.selectedIsDir || root.selectedLinkType === "symlink"))
            return
        prepareLinkDialog(newHardlinkDialog, newHardlinkNameInput, newHardlinkTargetInput, fromSelection)
    }

    function showNewFolderDialog() {
        if (root.isCategoryLocation)
            return
        newFolderInput.text = lang.t("new_folder")
        newFolderDialog.open()
        newFolderInput.forceActiveFocus()
        newFolderInput.selectAll()
    }

    function showNewFileDialog() {
        if (root.isCloudUrl(directory.location) || root.isCategoryLocation)
            return
        newFileInput.text = lang.language === "tr" ? "Yeni Dosya.txt" : "New File.txt"
        newFileDialog.open()
        newFileInput.forceActiveFocus()
        newFileInput.selectAll()
    }

    function toggleLocationFavorite() {
        const location = directory.location
        const turkish = lang.language === "tr"
        if (favoritesModel.contains(location)) {
            favoritesModel.removeFavorite(location)
            root.requestToast(turkish ? "Favorilerden çıkarıldı." : "Removed from Favorites.")
        } else {
            favoritesModel.addFavorite(location)
            root.requestToast(turkish ? "Favorilere eklendi." : "Added to Favorites.")
        }
    }

    function focusLocationField() {
        enterLocationEdit(true)
    }

    function toggleHiddenFiles() {
        directory.showHidden = !directory.showHidden
    }

    function searchState() {
        const view = root.directoryView()
        return {
            "searchVisible": searchVisible,
            "searchQuery": searchInput.text || "",
            "searchEverywhere": searchEverywhere,
            "searchSessionId": directory.searchSessionId || "",
            "searchScrollY": directory.searchActive ? Math.max(0, view.contentY - view.originY) : -1
        }
    }

    function detachSearchStateForTabSwitch() {
        // Merely switching tabs must never start a search. A typed query is
        // preserved as draft text until the user explicitly presses Enter or
        // one of the search buttons.
        wheelScrollAnimation.stop()
        const view = root.directoryView()
        view.cancelFlick()
        var state = searchState()
        if (directory.searchActive)
            state.searchSessionId = directory.detachSearchSession()

        restoringSearchState = true
        searchVisible = false
        searchEverywhere = false
        searchInput.text = ""
        restoringSearchState = false
        return state
    }

    function restoreSearchState(state, sessionOnly) {
        const visible = !!(state && state.searchVisible)
        const query = state && state.searchQuery !== undefined ? String(state.searchQuery) : ""
        const everywhere = !!(state && state.searchEverywhere)
        const sessionId = state && state.searchSessionId !== undefined ? String(state.searchSessionId) : ""

        restoringSearchState = true
        searchVisible = visible
        searchEverywhere = everywhere
        searchInput.text = query
        if (!visible || !query.trim().length) {
            restoringSearchState = false
            if (!sessionOnly && directory.searchActive)
                directory.clearSearch()
            return false
        }

        // A tab owns a C++ search session. Reattaching restores the exact
        // accumulated rows immediately; an unfinished scan keeps feeding that
        // same session instead of restarting from zero.
        if (sessionId.length) millerNavigation.prepareSearch()
        if (sessionId.length && baseDirectory.restoreSearchSession(sessionId)) {
            restoringSearchState = false
            pendingNavigationTopLocation = ""
            scrollRestorePending = false
            const offset = state.searchScrollY !== undefined ? Number(state.searchScrollY) : -1
            if (Number.isFinite(offset) && offset >= 0) {
                // A model reset discards the view's scroll position. Restore
                // after its rows and the search toolbar have been laid out,
                // even when this session is still streaming results.
                Qt.callLater(function() {
                    if (!directory.searchActive || directory.searchSessionId !== sessionId)
                        return
                    wheelScrollAnimation.stop()
                    const view = root.directoryView()
                    view.cancelFlick()
                    view.forceLayout()
                    const bottom = Math.max(0, view.contentHeight - view.height)
                    view.contentY = view.originY + Math.min(bottom, offset)
                })
            }
            return true
        }
        restoringSearchState = false

        // If the session no longer exists, keep the query as draft text only.
        // Search execution is exclusively user-triggered (Enter / From Here /
        // Everywhere / KFind); restoring a tab must never launch it implicitly.
        return false
    }

    function releaseSearchSession(sessionId) {
        if (sessionId && String(sessionId).length)
            baseDirectory.releaseSearchSession(String(sessionId))
    }

    function showSearch() {
        searchVisible = true
        Qt.callLater(function() {
            searchInput.forceActiveFocus()
            searchInput.selectAll()
        })
    }

    function startSearch(query, everywhere) {
        searchVisible = true
        searchEverywhere = !!everywhere
        searchInput.text = query || ""
        Qt.callLater(function() {
            runBuiltInSearch()
            searchInput.forceActiveFocus()
            searchInput.selectAll()
        })
    }

    function closeSearch() {
        // Restore the directory model before clearing the TextField. Without
        // this guard, onTextChanged calls cancelSearchForInput(), empties the
        // model, and clearSearch() then sees no active search to restore.
        if (directory.searchActive || (directory.searchSessionId && directory.searchSessionId.length))
            directory.clearSearch()
        restoringSearchState = true
        searchInput.text = ""
        restoringSearchState = false
        searchVisible = false
        searchEverywhere = false
        if (root.groupedCategory)
            root.scheduleGroupedCategoryReload()
        clearSelection()
    }

    function dismissSearchForNavigation() {
        if (!searchVisible && !directory.searchActive)
            return false
        closeSearch()
        focusDirectoryView()
        return true
    }

    function runBuiltInSearch() {
        if (!searchVisible)
            return
        const query = searchInput.text.trim()
        // category:/ and DLNA are virtual views, not KIO protocols. Their
        // search is an in-memory filter over the already loaded catalogue.
        if (root.localSearchMode) {
            if (root.groupedCategory)
                root.scheduleGroupedCategoryReload()
            return
        }
        if (!query.length) {
            directory.clearSearch()
            return
        }
        millerNavigation.prepareSearch()
        directory.search(query, searchEverywhere)
    }

    function openKFindHere() {
        if (root.localSearchMode)
            return
        fileOps.openKFind(directory.location)
    }

    function searchParentLabel(itemUrl, localPath) {
        let value = localPath && localPath.length ? localPath : itemUrl
        if (!value || !value.length)
            return ""
        if (value.startsWith("file://"))
            value = decodeURIComponent(value.substring(7))
        const slash = value.lastIndexOf("/")
        if (slash <= 0)
            return value
        return value.substring(0, slash)
    }

    function refreshDirectory() {
        if (localSambaSharesPanel.active) localSambaSharesPanel.refresh()
        directoryProperties.verifyCachedStats(directory.location)
        if (root.isCategoryLocation && root.contentIndexModel)
            root.contentIndexModel.refreshCategory(root.categoryKey)
        else
            directory.refresh()
    }

    function navigateUp() {
        root.handleUpNavigation()
    }

    function resetIconSize() {
        root.setActiveIconSize(168)
    }


    function handleDirectoryLocationChanged(model) {
        root.resetDropTarget()
        // A NOTIFY handler can run before bindings to activeDirectory have
        // updated. Use the new model directly for tab/history notifications.
        const directory = model || root.directory
        if (!viewModeReady || !directory || (lastHandledDirectory === directory && lastHandledLocation === directory.location)) return
        lastHandledDirectory = directory
        lastHandledLocation = directory.location

            tabScrollSnapshotTimer.stop()
            wheelScrollAnimation.stop()
            root.inlineRenameUrl = ""
            root.inlineRenameOriginalName = ""
            root.scrollRestorePending = false
            root.clearPendingResultSelection()
            root.clearSelection()
            if (root.pendingTabScrollOffset >= 0
                    || root.restoringSearchState || (root.pendingExternalRevealUrl.length
                    && root.pendingExternalRevealLocation === directory.location))
                root.pendingNavigationTopLocation = ""
            else
                root.pendingNavigationTopLocation = directory.location
            if (root.userLocationSignalsReady) {
                root.locationChangedByUser(directory.location)
                // Only real post-startup navigation restores keyboard focus.
                // Initial application construction stays completely untouched.
                Qt.callLater(root.focusDirectoryView)
            }
            if (root.pendingExternalRevealUrl.length)
                Qt.callLater(root.finalizeExternalReveal)
    }
    function directoryView() {
        return root.columnsMode ? (millerView.currentListView || listView) : (root.gridMode ? grid : listView)
    }
    function syncMillerSelection() {
        if (!root.columnsMode || root.selectedCount !== 1 || directory.loading) return
        const item = directory.itemAt(directory.indexOfUrl(root.selectedUrl))
        if (item && item.itemUrl) millerNavigation.selectUrl(millerNavigation.activeColumn, item.itemUrl, !!item.isDir)
    }
    function activateMillerColumn(column) {
        if (column === millerNavigation.activeColumn) return
        root.navigationAboutToStart(directory.location, root.navigationViewState())
        millerNavigation.activateColumn(column)
    }
    function selectMillerItem(column, row, modifiers) {
        activateMillerColumn(column)
        root.selectIndex(row, modifiers)
    }

    function setGridView() {
        root.viewMode = "grid"
    }

    function setListView() {
        root.viewMode = "list"
    }

    function revealIndex(index) {
        if (index < 0)
            return
        if (root.columnsMode)
            millerView.positionIndex(index)
        else if (root.groupedCategory)
            groupedCategoryView.positionModelIndex(index, ListView.Contain)
        else if (gridMode)
            grid.positionViewAtIndex(index, GridView.Contain)
        else
            listView.positionViewAtIndex(index, ListView.Contain)
    }

    function focusResultIndex(index) {
        if (index < 0)
            return
        if (root.columnsMode)
            millerView.positionIndex(index)
        else if (root.groupedCategory)
            groupedCategoryView.positionModelIndex(index, ListView.Center)
        else if (gridMode)
            grid.positionViewAtIndex(index, GridView.Center)
        else
            listView.positionViewAtIndex(index, ListView.Center)
    }

    function moveSelection(direction, extend) {
        if (root.columnsMode && (direction === "left" || direction === "right")) {
            const next = millerNavigation.activeColumn + (direction === "left" ? -1 : 1)
            if (next >= 0 && next < millerNavigation.count) {
                activateMillerColumn(next)
                const remembered = millerNavigation.selectedUrl(next)
                const row = directory.indexOfUrl(remembered)
                if (!directory.loading && directory.count) root.selectIndex(Math.max(0, row), Qt.NoModifier)
            }
            return
        }
        if (directory.count <= 0)
            return
        let columns = root.groupedCategory ? groupedCategoryView.layoutColumns : grid.columnCount
        let step = 0
        if (direction === "left") step = -1
        else if (direction === "right") step = 1
        else if (direction === "up") step = !root.columnsMode && (root.groupedCategory || gridMode) ? -columns : -1
        else if (direction === "down") step = !root.columnsMode && (root.groupedCategory || gridMode) ? columns : 1
        let current = primaryIndex >= 0 ? primaryIndex : 0
        let next = Math.max(0, Math.min(directory.count - 1, current + step))
        selectIndex(next, extend ? Qt.ShiftModifier : Qt.NoModifier)
    }

    function selectEdge(last, extend) {
        if (directory.count <= 0)
            return
        selectIndex(last ? directory.count - 1 : 0, extend ? Qt.ShiftModifier : Qt.NoModifier)
    }

    function cancelCurrentAction() {
        closeContextMenus()
        if (inlineRenameUrl.length) {
            cancelInlineRename()
            return
        }
        if (searchVisible) {
            closeSearch()
            return
        }
        clearSelection()
    }

    function selectItem(url, localPath, name, isDir, size, modified, mimeType, suffix, systemIconName, index, modifiers) {
        root.forceActiveFocus()
        if (index === undefined || index < 0) {
            index = directory.indexOfUrl(url)
        }
        selectIndex(index, modifiers === undefined ? Qt.NoModifier : modifiers)
    }

    // True while the user types in a field or has a dialog or menu open.
    function keyboardInUse() {
        if (inlineRenameUrl.length || locationField.activeFocus || searchInput.activeFocus)
            return true
        const overlay = root.Overlay.overlay
        for (let item = root.Window.activeFocusItem; item; item = item.parent) {
            if (item === overlay)
                return true
        }
        return false
    }

    function focusDirectoryView() {
        // Keep printable-key type-ahead ready after navigation, but do not
        // enqueue focus work while a directory is still being constructed or
        // restored at application startup.
        typeAheadBuffer = ""
        typeAheadReset.stop()
        if (root.visible)
            root.forceActiveFocus()
    }

    function revealExternalItem(location, itemUrl, centerItem) {
        if (!location || !location.length || !itemUrl || !itemUrl.length)
            return
        const centerTarget = centerItem === undefined ? true : !!centerItem
        // Reveal against the directory's full model: the target need not match
        // the query. Keep the open search field and its text as a draft so Enter
        // can run it again. Selection-only tab restoration retains its session.
        if (centerTarget && directory.searchActive)
            directory.clearSearch()
        pendingExternalRevealLocation = location
        pendingExternalRevealUrl = itemUrl
        pendingExternalRevealAttempts = 0
        pendingExternalRevealRefreshRequested = false
        pendingExternalRevealCenter = centerTarget
        // External reveal owns the final scroll/selection for this navigation.
        // Suppress the normal "fresh folder at top" positioning while the
        // requested item is being revealed.
        pendingNavigationTopLocation = ""
        if (!locationsEquivalent(directory.location, location))
            navigateTo(location)
        // navigateTo() can decide that two differently written URLs point to
        // the same folder and therefore emit no location/loading signal. Always
        // schedule a reveal attempt so a trailing slash or encoded character
        // can never strand the requested file without a selection.
        Qt.callLater(root.finalizeExternalReveal)
    }

    function restoreTabRevealSelection(location, itemUrl) {
        // A tab restore must bring back the selected/revealed item without
        // re-centering it. The tab's saved viewport is restored separately.
        revealExternalItem(location, itemUrl, false)
    }

    function comparableLocation(value) {
        let normalized = String(value || "").trim()
        if (normalized.startsWith("file://")) {
            try { normalized = decodeURIComponent(normalized.substring(7)) }
            catch (e) { normalized = normalized.substring(7) }
        }
        while (normalized.length > 1 && normalized.endsWith("/"))
            normalized = normalized.substring(0, normalized.length - 1)
        return normalized
    }

    function sizeLocation(location) {
        const value = String(location || "")
        if (!value.startsWith("admin:"))
            return value
        const path = value.replace(/^admin:(\/\/)?/, "")
        return path.length ? path : "/"
    }

    function locationsEquivalent(first, second) {
        return comparableLocation(first) === comparableLocation(second)
    }

    function revealNavigationTarget(info, newTab) {
        if (!info || !info.parentLocation || !info.itemUrl) {
            root.requestToast(lang.language === "tr" ? "Hedef konumu çözümlenemedi." : "The target location could not be resolved.")
            return
        }
        if (info.exists === false) {
            root.requestToast(lang.language === "tr" ? "Hedef bulunamadı." : "Target not found.")
            return
        }
        if (newTab)
            root.requestRevealInNewTab(String(info.parentLocation), String(info.itemUrl))
        else
            root.revealExternalItem(String(info.parentLocation), String(info.itemUrl))
    }

    // Where the selected item's target is resolved from. Anything reached from
    // an administrator view (also its search results) stays in that view.
    function selectedTargetBase() {
        if (root.selectedUrl.startsWith("admin:"))
            return root.selectedUrl
        if (directory.location.startsWith("admin:"))
            return directory.location
        // On a server (sftp://host/...) targets are paths of that server.
        if (!root.selectedLocalPath.length && /^[a-z][a-z0-9+.-]*:\/\/[^\/]/i.test(root.selectedUrl))
            return root.selectedUrl
        return root.selectedLocalPath
    }

    function openSelectedContainingFolder(newTab) {
        if (root.selectedCount !== 1 || !root.selectedUrl.length)
            return
        const info = fileOps.navigationTarget(root.selectedUrl, root.selectedTargetBase())
        root.revealNavigationTarget(info, newTab)
    }

    function showSelectedLinkTarget(newTab) {
        if (root.selectedCount !== 1 || !root.selectedLinkType.length)
            return
        if (root.selectedLinkType === "hardlink") {
            root.pendingHardLinkRevealSource = root.selectedUrl
            root.pendingHardLinkRevealNewTab = newTab
            root.requestToast(lang.language === "tr" ? "Hardlink eşi aranıyor…" : "Finding hard-link peer…")
            fileOps.findHardLinkPeer(root.selectedUrl)
            return
        }
        if (!root.selectedLinkTarget.length) {
            root.requestToast(lang.language === "tr" ? "Bağlantı hedefi bulunamadı." : "Link target is unavailable.")
            return
        }
        const info = fileOps.navigationTarget(root.selectedLinkTarget, root.selectedTargetBase())
        if (info && info.remote) {
            // The answer takes a moment; it counts only while this folder is open.
            root.pendingRemoteTarget = { info: info, newTab: newTab, origin: directory.location }
            fileOps.checkRemoteTarget(info.itemUrl)
            return
        }
        root.revealNavigationTarget(info, newTab)
    }

    function finalizeExternalReveal() {
        if (!pendingExternalRevealUrl.length || directory.loading)
            return
        if (!locationsEquivalent(pendingExternalRevealLocation, directory.location)) {
            pendingExternalRevealUrl = ""
            pendingExternalRevealLocation = ""
            pendingExternalRevealAttempts = 0
            pendingExternalRevealRefreshRequested = false
            pendingExternalRevealCenter = true
            return
        }
        const index = directory.indexOfUrl(pendingExternalRevealUrl)
        if (index < 0) {
            // "Show in folder" often arrives immediately after a browser has
            // completed a download.  The directory watcher/model can be one
            // event-loop turn behind, so refresh once and keep the reveal alive
            // briefly instead of silently dropping the requested item.
            if (!pendingExternalRevealRefreshRequested || pendingExternalRevealAttempts % 10 === 9) {
                pendingExternalRevealRefreshRequested = true
                directory.refresh()
            }
            if (pendingExternalRevealAttempts < 100) {
                ++pendingExternalRevealAttempts
                externalRevealRetry.restart()
                return
            }
            pendingExternalRevealUrl = ""
            pendingExternalRevealLocation = ""
            pendingExternalRevealAttempts = 0
            pendingExternalRevealRefreshRequested = false
            pendingExternalRevealCenter = true
            return
        }
        const revealUrl = pendingExternalRevealUrl
        const revealLocation = pendingExternalRevealLocation
        const centerItem = pendingExternalRevealCenter
        pendingExternalRevealUrl = ""
        pendingExternalRevealLocation = ""
        pendingExternalRevealAttempts = 0
        pendingExternalRevealRefreshRequested = false
        pendingExternalRevealCenter = true
        setSelectedUrls([revealUrl], index, index)
        Qt.callLater(function() {
            if (centerItem)
                root.focusResultIndex(index)
            root.forceActiveFocus()
            Qt.callLater(function() {
                if (centerItem) {
                    // Initial reveal: persist the viewport produced by centering
                    // the target. A tab-restore reveal (centerItem == false) is
                    // selection-only and must never overwrite the tab's saved
                    // scroll offset with the temporary top-of-view value.
                    const offset = root.tabScrollOffset()
                    if (offset >= 0)
                        root.externalRevealResolved(revealLocation, revealUrl, offset)
                } else if (root.pendingTabScrollOffset >= 0) {
                    // Restore selection first, then the saved viewport. This
                    // avoids a Grid/List model/layout reset winning after the
                    // scroll restoration and snapping the tab back to the top.
                    root.restorePendingTabScroll()
                }
            })
        })
    }

    Timer {
        id: externalRevealRetry
        interval: 60
        repeat: false
        onTriggered: root.finalizeExternalReveal()
    }

    function selectVideoSource(remote, fromHistory) {
        const nextRemote = !!remote
        if (root.dlnaViewActive === nextRemote)
            return
        root.dlnaViewActive = nextRemote
        if (!fromHistory)
            root.dlnaSourceForwardAvailable = false
        if (nextRemote && !dlnaMedia.selectedServerId)
            dlnaMedia.discover()
        root.focusDirectoryView()
    }

    function handleBackNavigation() {
        if (root.dismissSearchForNavigation())
            return
        if (root.closeMusicGroup()) return
        if (root.categoryKey === "videos" && root.dlnaViewActive) {
            if (root.activeDlnaNavigator && root.activeDlnaNavigator.canNavigateBack) {
                root.activeDlnaNavigator.navigateBack()
                return
            }
            // category:/videos is the parent of the remote catalogue. Do not
            // leak Back to BrowsePage here or it would jump to Discover.
            root.dlnaViewActive = false
            root.dlnaSourceForwardAvailable = true
            root.focusDirectoryView()
            return
        }
        root.backNavigationRequested()
    }

    function handleForwardNavigation() {
        if (root.categoryKey === "videos" && root.dlnaViewActive) {
            if (root.activeDlnaNavigator && root.activeDlnaNavigator.canNavigateForward)
                root.activeDlnaNavigator.navigateForward()
            // Never leak a remote-catalogue Forward action into the outer
            // filesystem/tab history. The two histories are intentionally
            // isolated.
            return
        }
        if (root.categoryKey === "videos" && root.dlnaSourceForwardAvailable) {
            root.selectVideoSource(true, true)
            root.dlnaSourceForwardAvailable = false
            return
        }
        root.forwardNavigationRequested()
    }

    function handleUpNavigation() {
        if (root.dismissSearchForNavigation())
            return
        if (root.closeMusicGroup()) return
        if (root.categoryKey === "videos" && root.dlnaViewActive) {
            if (root.activeDlnaNavigator && root.activeDlnaNavigator.navigateUp())
                return
            // At a DLNA section root, Up means the parent video source, not
            // the user's physical home directory.
            root.dlnaViewActive = false
            root.dlnaSourceForwardAvailable = true
            root.focusDirectoryView()
            return
        }
        if (root.isCategoryLocation) {
            // category:/... is virtual; DirectoryModel.parentLocation points
            // at a filesystem path. Return through navigation history instead.
            root.backNavigationRequested()
            return
        }
        root.navigateTo(directory.parentLocation)
    }

    function closeMusicGroup() {
        if (root.categoryKey !== "music" || !musicLibraryView.groupSelection) return false
        musicLibraryView.closeGroup()
        return true
    }

    function navigateTo(location) {
        if (!location || !location.length)
            return
        if (location === directory.location) {
            focusDirectoryView()
            return
        }
        tabScrollSnapshotTimer.stop()
        root.navigationAboutToStart(directory.location, root.navigationViewState())
        pendingTabScrollOffset = -1
        pendingTabScrollLocation = ""
        pendingNavigationSelection = null
        pendingNavigationPrimaryUrl = ""
        tabScrollRestoreRetry.stop()
        rememberReturnFolder(location)
        if (pendingExternalRevealUrl.length)
            pendingReturnUrl = ""
        const keepSearchInput = pendingExternalRevealUrl.length > 0
                                && locationsEquivalent(pendingExternalRevealLocation, location)
        if (searchVisible && !keepSearchInput) {
            searchVisible = false
            searchInput.text = ""
            searchEverywhere = false
        }
        // Focus is restored from directory.onLocationChanged. Doing it here
        // used to queue focus changes before the model finished switching and
        // could make application startup / restored tabs noticeably slower.
        millerNavigation.location = location
    }

    // Which of Lurviko's viewers handles a file, if its switch is on.
    function internalMediaKind(name, mimeType) {
        const dot = String(name || "").lastIndexOf(".")
        const suffix = dot >= 0 ? String(name).substring(dot + 1).toLowerCase() : ""
        const kind = PreviewSettings.previewKind(suffix, String(mimeType || ""))
        if ((kind === "images" || kind === "svg") && AppTheme.openImagesInternally) return "image"
        if (kind === "video" && AppTheme.openVideosInternally) return "video"
        if (kind === "audio" && AppTheme.openMusicInternally) return "audio"
        return ""
    }

    // Opens a local media file in Lurviko's viewer together with the other
    // files of the same kind in this view, in view order. Returns false when
    // the default application should be used instead.
    // For the Open menu entry: the viewer kind shared by every selected file,
    // "mixed" when only some open in Lurviko, "" when none do.
    function selectionInternalKind() {
        const items = root.selectedItemsInViewOrder()
        let kind = null
        let some = false
        for (let i = 0; i < items.length; ++i) {
            const item = items[i]
            const k = item && !item.isDir && String(item.itemUrl).startsWith("file:")
                ? root.internalMediaKind(item.name || "", item.mimeType || "") : ""
            if (k.length) some = true
            if (kind === null) kind = k
            else if (kind !== k) kind = "mixed"
        }
        return !some ? "" : (kind || "mixed")
    }

    // onlyUrls (optional): open just these files, e.g. a multi-selection.
    function openMediaInternally(url, name, mimeType, onlyUrls) {
        if (!String(url).startsWith("file:"))
            return false
        const kind = root.internalMediaKind(name, mimeType)
        if (!kind.length)
            return false
        if (kind === "audio" && !root.musicPlayer)
            return false
        const entries = directory.categoryEntries("")
        const only = onlyUrls ? root.buildSelectionLookup(onlyUrls) : null
        const files = []
        let index = -1
        for (let i = 0; i < entries.length; ++i) {
            const entry = entries[i]
            if (only && only[entry.itemUrl] !== true)
                continue
            if (entry.isDir || root.internalMediaKind(entry.name, entry.mimeType) !== kind)
                continue
            if (entry.itemUrl === url)
                index = files.length
            files.push(root.internalMediaItem(entry))
        }
        if (index < 0) {
            // Not listed in this view (e.g. opened from a path field): open alone.
            const path = decodeURIComponent(String(url).replace(/^file:\/\//, ""))
            files.push(root.internalMediaItem({ name: name, itemUrl: url, localPath: path, size: 0,
                                                modifiedMs: 0, suffix: "", mimeType: mimeType || "",
                                                previewRevision: "" }))
            index = files.length - 1
        }
        if (kind === "audio") {
            root.musicPlayer.openUrl(url, String(name || ""), files[index].thumbnailSource, files)
            return true
        }
        // The main window's player goes on while folders change. Windows without
        // one (file dialogs) use the pane's own viewer.
        if (kind === "video" && root.hostWindow && typeof root.hostWindow.openVideo === "function")
            return root.hostWindow.openVideo(files, index, null)
        const loader = kind === "image" ? internalPhotoLoader : internalVideoLoader
        loader.active = true
        if (!loader.item)
            return false
        loader.item.files = files
        loader.item.openAt(index)
        return true
    }

    function internalMediaItem(entry) {
        const path = String(entry.localPath || "")
        const size = Number(entry.size || 0)
        const suffix = String(entry.suffix || "")
        const mimeType = String(entry.mimeType || "")
        // Covers and frames ignore the preview size limits, as in the media
        // categories; the global and per-type preview switches still apply.
        const thumbnailSource = path.length && PreviewSettings.allows(path, suffix, mimeType, size, true)
                ? "image://gfilethumb/" + encodeURIComponent(path) + "|" + String(entry.previewRevision || "")
                : ""
        return {
            name: String(entry.name || ""),
            path: path,
            url: String(entry.itemUrl || ""),
            itemUrl: String(entry.itemUrl || ""),
            size: size,
            modifiedMs: Number(entry.modifiedMs || 0),
            parentPath: path.substring(0, Math.max(1, path.lastIndexOf("/"))),
            thumbnailSource: thumbnailSource
        }
    }

    function openItem(url, isDir, name, mimeType) {
        if (root.pickerMode && !isDir) {
            root.pickerActivated([url])
        } else if (isDir) {
            root.navigateTo(url)
        } else if (root.isCloudUrl(url)) {
            root.cloudManagerFor(url).downloadAndOpen(url, name || root.selectedName, mimeType || root.selectedMimeType)
        } else if (root.isAppImage(name || root.selectedName, mimeType || root.selectedMimeType)) {
            fileOps.runExecutable(url)
        } else if (url.startsWith("admin://")) {
            root.adminEditor.openUrl(url)
        } else if (root.openMediaInternally(url, name || root.selectedName, mimeType || root.selectedMimeType)) {
            // Opened in Lurviko's own viewer (Settings → Operations).
        } else {
            // Use the same KDE MIME association path as “Birlikte Aç”.
            // This makes application/json and other text formats honor their
            // configured default application on double click.
            openWithModel.openDefault(url, mimeType || root.selectedMimeType)
        }
    }

    function beginRubberSelection(viewName, x, y, modifiers) {
        dismissTextFocus()
        root.cancelRubberSelection()
        const base = ((modifiers & (Qt.ControlModifier | Qt.ShiftModifier)) !== 0)
                   ? selectedUrls.slice() : []
        if ((modifiers & (Qt.ControlModifier | Qt.ShiftModifier)) === 0)
            clearSelection()
        rubberView = viewName
        rubberStartX = x
        rubberStartY = y
        rubberCurrentX = x
        rubberCurrentY = y
        const view = viewName === "grid" ? grid : listView
        rubberPointerViewportY = y - view.contentY
        rubberModifiers = modifiers
        rubberBaseSelection = base
        rubberPreviewSelection = rubberBaseSelection.slice()
        rubberSelecting = true
        selectionRevision++
    }

    function cancelRubberSelection() {
        if (!rubberSelecting)
            return
        rubberSelecting = false
        rubberView = ""
        rubberBaseSelection = []
        rubberPreviewSelection = []
        rubberModifiers = Qt.NoModifier
        rubberPointerViewportY = 0
        selectionRevision++
    }

    function rectIntersects(ax, ay, aw, ah, bx, by, bw, bh) {
        return ax < bx + bw && ax + aw > bx && ay < by + bh && ay + ah > by
    }

    function rubberSelectionForRect(viewName) {
        const x = Math.min(rubberStartX, rubberCurrentX)
        const y = Math.min(rubberStartY, rubberCurrentY)
        const w = Math.abs(rubberCurrentX - rubberStartX)
        const h = Math.abs(rubberCurrentY - rubberStartY)
        let next = rubberBaseSelection.slice()
        const ctrl = (rubberModifiers & Qt.ControlModifier) !== 0
        const additive = (rubberModifiers & Qt.ShiftModifier) !== 0

        if (w < 3 && h < 3)
            return (ctrl || additive) ? next : []

        if (viewName === "grid") {
            const columns = grid.columnCount
            for (let i = 0; i < directory.count; ++i) {
                const col = i % columns
                const row = Math.floor(i / columns)
                const hit = rectIntersects(x, y, w, h,
                                           col * grid.cellWidth, row * grid.cellHeight,
                                           grid.cellWidth, grid.cellHeight)
                if (!hit)
                    continue
                const item = directory.itemAt(i)
                if (!item || !item.itemUrl)
                    continue
                const pos = next.indexOf(item.itemUrl)
                if (ctrl && rubberBaseSelection.indexOf(item.itemUrl) >= 0) {
                    if (pos >= 0) next.splice(pos, 1)
                } else if (pos < 0) {
                    next.push(item.itemUrl)
                }
            }
        } else {
            const rowHeight = Math.round(48 + (root.activeIconSize - 118) * 0.13)
            const stride = rowHeight + listView.spacing
            for (let i = 0; i < directory.count; ++i) {
                const hit = rectIntersects(x, y, w, h,
                                           0, i * stride,
                                           listView.width, rowHeight)
                if (!hit)
                    continue
                const item = directory.itemAt(i)
                if (!item || !item.itemUrl)
                    continue
                const pos = next.indexOf(item.itemUrl)
                if (ctrl && rubberBaseSelection.indexOf(item.itemUrl) >= 0) {
                    if (pos >= 0) next.splice(pos, 1)
                } else if (pos < 0) {
                    next.push(item.itemUrl)
                }
            }
        }
        return next
    }

    function updateRubberSelection(x, y) {
        if (!rubberSelecting)
            return
        rubberCurrentX = x
        rubberCurrentY = y
        const view = rubberView === "grid" ? grid : listView
        rubberPointerViewportY = y - view.contentY
        rubberPreviewSelection = rubberSelectionForRect(rubberView)
        selectionRevision++
    }

    function autoScrollRubberSelection() {
        if (!rubberSelecting)
            return
        const view = rubberView === "grid" ? grid : listView
        if (!view || view.height <= 0 || view.contentHeight <= view.height)
            return

        const edge = 54
        let delta = 0
        if (rubberPointerViewportY < edge) {
            delta = -Math.min(30, Math.max(4, (edge - rubberPointerViewportY) * 0.55))
        } else if (rubberPointerViewportY > view.height - edge) {
            delta = Math.min(30, Math.max(4, (rubberPointerViewportY - (view.height - edge)) * 0.55))
        }
        if (delta === 0)
            return

        const oldY = view.contentY
        const minY = view.originY
        const maxY = Math.max(minY, view.originY + view.contentHeight - view.height)
        view.contentY = Math.max(minY, Math.min(maxY, oldY + delta))
        const moved = view.contentY - oldY
        if (Math.abs(moved) < 0.01)
            return

        // The pointer stays at the same viewport position while the content
        // moves underneath it, so advance the content-space end point too.
        rubberCurrentY += moved
        rubberPreviewSelection = rubberSelectionForRect(rubberView)
        selectionRevision++
    }

    function finishRubberSelection(viewName) {
        if (!rubberSelecting || rubberView !== viewName)
            return
        const next = rubberSelectionForRect(viewName)
        const primary = next.length ? directory.indexOfUrl(next[next.length - 1]) : -1
        setSelectedUrls(next, primary, primary)
    }

    function menuPoint(menu, item, x, y) {
        let bounds = root
        // Header items can live above/beside the pane. Constrain those menus
        // to the window, rather than clamping them into the file viewport.
        for (let ancestor = item; ancestor; ancestor = ancestor.parent) {
            if (((ancestor === navigationBar && root.navigationHost)
                    || (ancestor === categorySelectionTools && root.categoryToolsHost)) && root.hostWindow) {
                bounds = root.hostWindow.contentItem
                break
            }
        }
        menu.positioningBounds = bounds
        const point = item.mapToItem(bounds, x, y)
        return bounds.mapToItem(menu.parent,
            Math.max(8, Math.min(bounds.width - menu.implicitWidth - 8, point.x)),
            Math.max(8, Math.min(bounds.height - menu.implicitHeight - 8, point.y)))
    }

    function positionMenu(menu, item, x, y) {
        const point = menuPoint(menu, item, x, y)
        menu.x = point.x
        menu.y = point.y
    }

    function shortcutSuffix(action) {
        const keys = KeyboardShortcuts.bindings[action] || []
        return keys.length ? "    " + keys.map(function(key) { return KeyboardShortcuts.displaySequence(key) }).join(" / ") : ""
    }

    function closeContextMenus() {
        breadcrumbContextMenu.close()
        copyActionsMenu.close()
        applicationServiceMenu.close()
        compressMenu.close()
        shareMenu.close()
        fileActionsMenu.close()
        openWithMenu.close()
        sortMenu.close()
        newItemMenu.close()
        itemContextMenu.close()
        backgroundContextMenu.requestClose()
        textEditContextMenu.close()
    }

    function showContextMenu(menu, item, x, y) {
        contextReopenTimer.stop()
        pendingContextMenu = null
        if (menu === itemContextMenu)
            root.prepareOpenWithSelection()
        if (menu === backgroundContextMenu) {
            directoryMenuOpener = null
        }
        const point = menuPoint(menu, item, x, y)
        const targetX = point.x
        const targetY = point.y
        const hadOpenMenu = itemContextMenu.visible || backgroundContextMenu.visible
                            || breadcrumbContextMenu.visible || applicationServiceMenu.visible || compressMenu.visible
                            || shareMenu.visible || fileActionsMenu.visible || openWithMenu.visible || sortMenu.visible
                            || newItemMenu.visible || copyActionsMenu.visible
        closeContextMenus()
        if (hadOpenMenu) {
            pendingContextMenu = menu
            pendingContextX = targetX
            pendingContextY = targetY
            contextReopenTimer.restart()
        } else {
            menu.x = targetX
            menu.y = targetY
            menu.open()
        }
    }

    function closeDirectoryMenu() {
        contextReopenTimer.stop()
        pendingContextMenu = null
        if (backgroundContextMenu.visible)
            backgroundContextMenu.requestClose()
    }

    function openDirectoryMenu(button) {
        root.dismissLocationCompletion()
        if (backgroundContextMenu.interactionOpen) {
            backgroundContextMenu.requestClose()
            return
        }
        dismissTextFocus()
        clearSelection()
        contextReopenTimer.stop()
        pendingContextMenu = null
        closeContextMenus()
        directoryMenuOpener = button || null
        const point = button
            ? button.parent.mapToItem(backgroundContextMenu.parent,
                button.x + button.width - backgroundContextMenu.implicitWidth, button.y + button.height + 6)
            : root.mapToItem(backgroundContextMenu.parent, Math.max(8, root.width - backgroundContextMenu.implicitWidth - 20), 56)
        backgroundContextMenu.x = point.x
        backgroundContextMenu.y = point.y
        backgroundContextMenu.requestOpen()
    }

    function openItemContextAt(item, mouse) {
        dismissTextFocus()
        showContextMenu(itemContextMenu, item, mouse.x, mouse.y)
    }

    function openBackgroundContextAt(item, mouse) {
        dismissTextFocus()
        clearSelection()
        showContextMenu(backgroundContextMenu, item, mouse.x, mouse.y)
    }

    Timer {
        id: contextReopenTimer
        interval: 70
        repeat: false
        onTriggered: {
            if (!root.pendingContextMenu)
                return
            // The exit transition can outlast the nominal 70 ms delay under
            // compositor load. Reopen only after the old menu is actually gone.
            if (itemContextMenu.visible || backgroundContextMenu.visible
                    || openWithMenu.visible || applicationServiceMenu.visible
                    || copyActionsMenu.visible || compressMenu.visible
                    || shareMenu.visible || fileActionsMenu.visible || itemGitMenu.visible
                    || newItemMenu.visible || sortMenu.visible) {
                contextReopenTimer.restart()
                return
            }
            if (root.pendingContextMenu === itemContextMenu)
                root.prepareOpenWithSelection()
            root.pendingContextMenu.x = root.pendingContextX
            root.pendingContextMenu.y = root.pendingContextY
            root.pendingContextMenu.open()
            root.pendingContextMenu = null
        }
    }

    Timer {
        id: submenuArmTimer
        interval: 180
        repeat: false
        onTriggered: root.submenuActivationReady = itemContextMenu.opened
    }

    function dropUrl(sourceUrl, destination, copyMode) {
        if (!sourceUrl || !destination || sourceUrl === destination
                || fileOps.isSourceAlreadyInDestination(sourceUrl, destination))
            return

        const destinationIsCloud = root.isCloudUrl(destination)
        const sourceIsCloud = root.isCloudUrl(sourceUrl)
        if (destinationIsCloud) {
            const destinationManager = root.cloudManagerFor(destination)
            if (sourceIsCloud) {
                if ((sourceUrl.startsWith("gdrive://") && destination.startsWith("gdrive://"))
                        || (sourceUrl.startsWith("onedrive://") && destination.startsWith("onedrive://"))) {
                    if (copyMode)
                        destinationManager.copyItem(sourceUrl, destination)
                    else
                        destinationManager.moveItem(sourceUrl, destination)
                } else {
                    root.requestToast(lang.language === "tr" ? "Bulut sağlayıcıları arasında doğrudan sürükle-bırak henüz desteklenmiyor." : "Direct drag and drop between cloud providers is not supported yet.")
                }
            } else {
                destinationManager.uploadFile(sourceUrl, destination)
            }
            return
        }

        if (!sourceIsCloud) {
            root.armResultSelectionForUrls([sourceUrl], destination)
            if (copyMode)
                fileOps.copyItem(sourceUrl, destination)
            else
                fileOps.moveItem(sourceUrl, destination)
        }
    }

    function droppedLocalUrls(drop) {
        var raw = ""
        try { raw = drop.getDataAsString("text/uri-list") } catch (e) { raw = "" }
        if (!raw || !raw.length)
            return []
        return raw.split(/\r?\n/).filter(function(line) {
            return line.length > 0 && line[0] !== "#"
        })
    }

    function resetDropTarget(url) {
        if (!url || dropTargetUrl === url) dropTargetUrl = ""
        if (!url) archiveDragActive = false
    }
    function refreshArchiveDropTarget() {
        if (!archiveDragActive) return
        dropTargetUrl = root.columnsMode
                ? millerView.archiveDropDestinationAt(millerView.mapFromItem(root, archiveDragPoint.x, archiveDragPoint.y), true)
                : root.folderDropDestination(root.gridMode ? grid : listView, root,
                                             archiveDragPoint.x, archiveDragPoint.y, "")
    }
    function trackArchiveDrop(drag) {
        archiveDragActive = true
        archiveDragPoint = Qt.point(drag.x, drag.y)
        refreshArchiveDropTarget()
    }

    function folderDropDestination(view, source, x, y, fallback) {
        if (!view || !view.visible) return fallback
        const local = view.mapFromItem(source, x, y)
        if (local.x < 0 || local.y < 0 || local.x >= view.width || local.y >= view.height)
            return fallback
        const content = view.contentItem.mapFromItem(source, x, y)
        const index = view.indexAt(content.x, content.y)
        const entry = index >= 0 ? view.itemAtIndex(index) : null
        if (!entry || !entry.isDir) return fallback
        const point = entry.mapFromItem(source, x, y)
        // List rows deliberately leave an empty strip at the right. Grid/list
        // indexAt can return a cell even outside the delegate's actual bounds.
        return point.x >= 0 && point.y >= 0 && point.x < entry.width && point.y < entry.height
                ? entry.itemUrl : fallback
    }

    function archiveDropDestinationAt(x, y) {
        if (root.columnsMode)
            return millerView.archiveDropDestinationAt(millerView.mapFromItem(root, x, y))
        return root.folderDropDestination(root.gridMode ? grid : listView, root, x, y, directory.location)
    }

    function extractArkDrop(drop, destination) {
        if (!destination || root.isCloudUrl(destination))
            return false
        var service = ""
        var objectPath = ""
        try {
            service = drop.getDataAsString("application/x-kde-ark-dndextract-service").trim()
            objectPath = drop.getDataAsString("application/x-kde-ark-dndextract-path").trim()
        } catch (e) {
            return false
        }
        if (!service.length || !objectPath.length)
            return false
        fileOps.extractArkDrag(service, objectPath, destination)
        return true
    }

    function openWithDialogForSelection() {
        const urls = openWithSelectionUrls()
        if (!urls.length)
            return
        openWithModel.setContextMany(urls)
        openWithPopup.open()
    }

    function openPropertiesForSelection() {
        if (!selectedUrls.length) return
        propertiesDialog.selectionUrls = selectedUrls.slice()
        propertiesDialog.open()
    }

    DlnaMediaManager {
        id: dlnaMedia
    }

    DirectoryModel {
        gitEnabled: AppTheme.gitEnabled
        monitoringEnabled: root.visible
        id: baseDirectory
        heavyIoBusy: root.transferIoBusy
        transferActive: fileOps.ioBusy
        folderPreviewsEnabled: root.columnsMode ? false : root.folderPreviewsEnabled
        contentIndexSource: root.contentIndexModel
        googleAccessToken: root.googleDrive ? String(root.googleDrive.accessToken || "") : ""
        oneDriveAccessToken: root.oneDrive ? String(root.oneDrive.accessToken || "") : ""
        nameFilters: root.pickerNameFilters
        mimeFilters: root.pickerMimeFilters
        directoriesOnly: root.pickerDirectoriesOnly
    }

    MillerNavigationModel {
        id: millerNavigation
        objectName: "millerNavigation"
        sourceDirectory: baseDirectory
        enabled: root.viewMode === "columns"
        onActiveDirectoryChanged: {
            const model = millerNavigation.activeDirectory
            root.handleDirectoryLocationChanged(model)
            // Cached columns do not emit another loading/refresh signal.
            // Keep their viewport and finish any saved tab restoration here.
            if (model && !model.loading && root.columnsMode) {
                root.pendingNavigationTopLocation = ""
                if (root.pendingReturnUrl.length && root.pendingTabScrollOffset < 0)
                    Qt.callLater(root.selectReturnFolder)
            }
            if (root.pendingTabScrollOffset >= 0) Qt.callLater(root.restorePendingTabScroll)
        }
    }

    Connections {
        target: directory
        function onGoogleOperationFinished(success, message) {
            if (root.pendingResultSelection) {
                root.pendingResultAwaitRefresh = success
                if (!success)
                    root.clearPendingResultSelection()
            }
            root.requestToast(message)
        }
        function onOneDriveOperationFinished(success, message) {
            if (root.pendingResultSelection) {
                root.pendingResultAwaitRefresh = success
                if (!success)
                    root.clearPendingResultSelection()
            }
            root.requestToast(message)
        }
    }

    DirectoryModel {
        id: driveFolderPickerModel
        gitEnabled: false
        googleAccessToken: root.googleDrive ? String(root.googleDrive.accessToken || "") : ""
        oneDriveAccessToken: root.oneDrive ? String(root.oneDrive.accessToken || "") : ""
        location: "gdrive://root"
    }

    FileOperations {
        id: fileOps
        kioProgressEnabled: AppTheme.kioProgressEnabled
        onIoBusyChanged: {
            // DeferredThumbnail keeps already-decoded previews on screen while
            // I/O is busy and resumes pending requests afterwards. Do not bump
            // a global revision here: that would force every visible preview to
            // disappear/reload after each transfer.
        }
        onTransferItemsFinished: function(destinationLocation, resultUrls) {
            directoryProperties.invalidateCachedStats(destinationLocation)
            if (destinationLocation === directory.location
                    && !root.pendingResultSelection && resultUrls.length > 0)
                root.armResultSelectionForUrls(resultUrls, destinationLocation)
        }
        onArchiveDropItemsChanged: function(destinationLocation, resultUrls, firstChange) {
            directoryProperties.invalidateCachedStats(destinationLocation)
            const currentDestination = root.locationsEquivalent(destinationLocation, directory.location)
            const destinationRow = directory.indexOfUrl(destinationLocation)
            if (firstChange && resultUrls.length && (currentDestination || destinationRow >= 0)) {
                // Explicit result URLs also match a merged folder whose own
                // mtime/size did not change, unlike the old signature guess.
                root.armResultSelectionForUrls(currentDestination ? resultUrls : [destinationLocation], directory.location)
                root.pendingResultAwaitRefresh = true
            }
            if (currentDestination || destinationRow >= 0)
                directory.requestRefresh()
            if (firstChange)
                root.requestToast(lang.language === "tr" ? "Arşiv içeriği eklendi." : "Archive contents added.")
        }
        onItemsRenamed: function(sourceUrls, resultUrls) {
            if (!root.pendingResultSelection || root.pendingResultMode !== "rename"
                || root.pendingResultLocation !== directory.location || !sourceUrls.length)
                return
            for (let i = 0; i < sourceUrls.length; ++i) {
                if (root.pendingRenameSourceUrls.indexOf(String(sourceUrls[i])) < 0)
                    return
            }
            if (!resultUrls.length) {
                root.clearPendingResultSelection()
                return
            }
            root.pendingRenameResultUrls = resultUrls.slice()
        }
        onOperationFinished: function(success, message, refreshNeeded, externallyPresented) {
            if (!success)
                root.clearPendingResultSelection()
            if (refreshNeeded) {
                directoryProperties.invalidateCachedStats(directory.location)
                if (root.pendingResultSelection)
                    root.pendingResultAwaitRefresh = true
                directory.requestRefresh()
            } else if (root.pendingResultSelection && !refreshNeeded && !root.pendingResultKeepUntilMatch) {
                root.clearPendingResultSelection()
            }
            if (!externallyPresented)
                root.requestToast(message)
        }
        onHardLinkPeerResolved: function(sourceUrl, peerUrl, error) {
            if (sourceUrl !== root.pendingHardLinkRevealSource)
                return
            const newTab = root.pendingHardLinkRevealNewTab
            root.pendingHardLinkRevealSource = ""
            root.pendingHardLinkRevealNewTab = false
            if (!peerUrl || !peerUrl.length) {
                // The search runs as the user, also from an administrator view.
                if (String(sourceUrl).startsWith("admin:"))
                    root.requestToast(lang.language === "tr" ? "Hardlink eşi, okuma izniniz olan klasörlerde bulunamadı."
                                                             : "No hard-link peer was found in the folders you can read.")
                else
                    root.requestToast(lang.language === "tr" ? "Hardlink eşi bulunamadı." : "No hard-link peer was found.")
                return
            }
            const info = fileOps.navigationTarget(peerUrl, "")
            root.revealNavigationTarget(info, newTab)
        }
        onRemoteTargetChecked: function(itemUrl, exists) {
            const pending = root.pendingRemoteTarget
            if (!pending || pending.info.itemUrl !== itemUrl)
                return
            root.pendingRemoteTarget = null
            if (pending.origin === directory.location)
                root.revealNavigationTarget(Object.assign({}, pending.info, { exists: exists }), pending.newTab)
        }
        onArchiveOverwriteConfirmationRequired: function(sourceUrl, destinationLocation, createSubfolder, conflicts) {
            root.pendingArchiveConflictSource = sourceUrl
            root.pendingArchiveConflictDestination = destinationLocation
            root.pendingArchiveConflictSubfolder = createSubfolder
            root.pendingArchiveConflicts = conflicts
            archiveOverwriteDialog.open()
        }
    }

    OpenWithModel {
        id: openWithModel
        objectName: "openWithModel"
        onError: function(message) { root.requestToast(message) }
    }

    ServiceMenuModel {
        id: serviceMenuModel
        onError: function(message) { root.requestToast(message) }
    }

    IconPickerManager { id: iconPicker }

    // Share this one recursive calculation with Properties instead of scanning
    // the same folder a second time when all children are selected.
    FilePropertiesManager {
        id: directoryProperties
        objectName: "directorySizeProperties"
        backgroundStats: true
        Component.onCompleted: root.scheduleDirectorySize()
        onCalculatingChanged: {
            if (!calculating && root.directorySizeNeedsRefresh)
                Qt.callLater(root.scheduleDirectorySize)
        }
    }
    property bool directorySizeNeedsRefresh: true
    // "excluded", "denied" and "error" are final answers just like a ready
    // total. Treating them as "not ready yet" re-requested the same folder
    // after every finished job: an endless worker loop that kept the CPU and
    // GPU busy while such a folder (e.g. a USB drive) was open. "unavailable"
    // is not final: a folder not indexed yet reports it before its first scan.
    readonly property bool directorySizeSettled: !directoryProperties.calculating
            && (directoryProperties.statsReady
                || ["excluded", "denied", "error"].indexOf(directoryProperties.statsState) >= 0)
    function scheduleDirectorySize(changed) {
        if (changed) directorySizeNeedsRefresh = true
        // A picker runs in its own process; it must not write the shared
        // directory-size database the browser window owns.
        if (!root.visible || !root.currentLocationHasFooterSize || directory.searchActive || root.pickerMode) {
            directorySizeTimer.stop()
            if (directoryProperties.calculating || directoryProperties.statsReady) directoryProperties.cancelInspection()
            return
        }
        // Restore existing shared results immediately. A worker remains needed
        // only while another visible consumer still requests its directory.
        if (directoryProperties.calculating) return
        if ((!root.directorySizeSettled
                || !root.locationsEquivalent(directoryProperties.path, root.sizeLocation(directory.location)))
                && directoryProperties.restoreCachedStats(directory.location)) {
            directorySizeNeedsRefresh = directoryProperties.calculating
            directorySizeTimer.stop()
            return
        }
        if (!directorySizeNeedsRefresh && root.directorySizeSettled
                && root.locationsEquivalent(directoryProperties.path, root.sizeLocation(directory.location))) return
        directorySizeTimer.restart()
    }
    Timer {
        id: directorySizeTimer
        interval: 350
        onTriggered: {
            if (root.transferIoBusy) { directorySizeTimer.restart(); return }
            if (root.visible && root.currentLocationHasFooterSize && !directory.searchActive && !directory.loading
                    && !root.pickerMode) {
                root.directorySizeNeedsRefresh = false
                directoryProperties.inspectCached(directory.location)
            }
        }
    }
    Connections {
        target: root
        function onCurrentLocationChanged() {
            root.directorySizeNeedsRefresh = true
            directoryProperties.cancelInspection()
            root.scheduleDirectorySize()
        }
        function onVisibleChanged() { root.scheduleDirectorySize() }
    }
    Connections {
        target: FolderSizes
        function onEnabledChanged() {
            directoryProperties.cancelInspection()
            root.scheduleDirectorySize(true)
        }
    }
    Connections {
        target: directory
        function onLoadingChanged() { if (!directory.loading) root.scheduleDirectorySize() }
        // A list refresh is not, by itself, a reason to recheck every subtree.
        // DirectorySizeIndex observes actual filesystem mutations separately.
        function onRefreshCompleted() { root.scheduleDirectorySize() }
        function onSearchChanged() { root.scheduleDirectorySize(true) }
    }

    FilePropertiesManager {
        id: fileProperties
        statsSource: directoryProperties
        onPermissionsChanged: propertiesDialog.resetAccessDraft()
        onPermissionsApplied: root.directory.requestRefresh()
        onAccessFinished: function(success, cancelled, changed, failed) {
            const message = cancelled
                    ? (lang.language === "tr" ? "İşlem iptal edildi. Güncellenen: " : "Cancelled. Updated: ") + changed
                    : failed > 0
                      ? (lang.language === "tr" ? "Güncellenen: " : "Updated: ") + changed
                        + (lang.language === "tr" ? " · Başarısız: " : " · Failed: ") + failed
                      : (lang.language === "tr" ? "Erişim ayarları güncellendi: " : "Access settings updated: ") + changed
            root.requestToast(message + (fileProperties.accessSkipped > 0 ? fileProperties.accessSkippedSummary() : ""))
        }
        onFolderIconChanged: function(path, iconName) {
            root.directory.requestRefresh()
            root.requestToast(lang.language === "tr" ? "Klasör ikonu değiştirildi." : "Folder icon changed.")
        }
        onError: function(message) { root.requestToast(message) }
    }

    Component.onCompleted: {
        root.updatingViewMode = true
        root.gridMode = root.viewMode === "grid"
        root.updatingViewMode = false
        root.viewModeReady = true
        root.applyDirectoryIconModeSize()
        root.reloadMediaGallery()
        if (root.initialLocation.length)
            millerNavigation.location = root.initialLocation
        root.handleDirectoryLocationChanged()
        // InitialLocation is construction state, not user navigation. Suppress
        // the first location signal so a Home -> disk transition does not
        // accidentally create a phantom history entry that consumes Back once.
        Qt.callLater(function() { root.userLocationSignalsReady = true })
        root.updateGitContext()
    }

    Component.onDestruction: {
        // Do not lose the last slider value if the page is closed during the
        // short persistence debounce.
        if (directoryIconSizeSaveTimer.running) {
            if (AppTheme.useSystemIcons)
                paneSettings.systemIconSize = root.iconSize
            else
                paneSettings.iconSize = root.iconSize
        }
    }

    Connections {
        target: directory
        function onRefreshCompleted() {
            if (root.pendingResultSelection && root.pendingResultAwaitRefresh)
                Qt.callLater(root.finalizePendingResultSelection)
            // Local refreshes are incremental and intentionally do not toggle
            // DirectoryModel.loading. A freshly downloaded file can therefore
            // appear only on refreshCompleted; retry the pending FileManager1
            // ShowItems reveal here as well as on loadingChanged.
            if (root.pendingExternalRevealUrl.length)
                Qt.callLater(root.finalizeExternalReveal)
            if (root.pendingTabScrollOffset >= 0)
                root.restorePendingTabScroll()
            else if (root.pendingNavigationTopLocation === directory.location)
                root.resetNavigationViewToTop()
        }
        function onLocationChanged() { root.handleDirectoryLocationChanged() }

        function onRefreshAboutToStart(preserveView) {
            if (preserveView)
                root.rememberScrollPosition()
            else
                root.scrollRestorePending = false
        }
        function onLoadingChanged() {
            if (directory.loading && directory.count === 0) {
                root.loadingOverlayReady = false
                loadingOverlayDelay.restart()
            } else {
                loadingOverlayDelay.stop()
                root.loadingOverlayReady = false
            }
            if (!directory.loading && root.scrollRestorePending)
                Qt.callLater(root.restoreScrollPosition)
            if (!directory.loading && root.pendingTabScrollOffset >= 0)
                root.restorePendingTabScroll()
            if (!directory.loading && root.pendingResultSelection && root.pendingResultAwaitRefresh)
                Qt.callLater(root.finalizePendingResultSelection)
            if (!directory.loading && root.pendingExternalRevealUrl.length)
                Qt.callLater(root.finalizeExternalReveal)
            if (!directory.loading && root.pendingNavigationTopLocation === directory.location)
                root.resetNavigationViewToTop()
        }
        function onCountChanged() { Qt.callLater(root.reconcileSelection) }
        // Rows renamed or refreshed in place keep the count; drop the cached
        // selection entries so menu checks see their current state.
        function onDataChanged() { root.selectedItemsCache.key = "" }
        function onModelReset() { root.selectedItemsCache.key = "" }
    }

    Connections {
        target: root.googleDrive
        // Test stand-ins may omit the optional refreshRequested signal.
        ignoreUnknownSignals: true
        function onRefreshRequested() { if (directory.location.startsWith("gdrive://")) directory.refresh() }
    }
    Connections {
        target: root.oneDrive
        ignoreUnknownSignals: true
        function onRefreshRequested() { if (directory.location.startsWith("onedrive://")) directory.refresh() }
    }

    DropArea {
        anchors.fill: parent
        onDropped: function(drop) {
            if (root.isCategoryLocation)
                return
            const copyMode = (drop.modifiers & Qt.ControlModifier) !== 0
            if (drop.source && drop.source.dragUrls && drop.source.dragUrls.length > 0) {
                root.dropUrls(drop.source.dragUrls, directory.location, copyMode)
                drop.acceptProposedAction()
                return
            }
            if (drop.source && drop.source.dragUrl) {
                root.dropUrl(drop.source.dragUrl, directory.location, copyMode)
                drop.acceptProposedAction()
                return
            }
            if (root.extractArkDrop(drop, directory.location)) {
                drop.acceptProposedAction()
                return
            }
            if (root.isCloudUrl(directory.location)) {
                const urls = root.droppedLocalUrls(drop)
                if (urls.length > 0) {
                    root.currentCloudManager().uploadPaths(urls, directory.location)
                    drop.acceptProposedAction()
                }
                return
            }
            const urls = root.droppedLocalUrls(drop)
            if (urls.length > 0) {
                root.dropUrls(urls, directory.location, true)
                drop.acceptProposedAction()
            }
        }
    }

    Timer {
        id: pendingResultTimeout
        interval: 30000
        repeat: false
        onTriggered: root.clearPendingResultSelection()
    }

    Timer {
        id: rubberAutoScrollTimer
        interval: 16
        repeat: true
        running: root.rubberSelecting
        onTriggered: root.autoScrollRubberSelection()
    }

    // A tap anywhere outside the two persistent text editors releases their
    // keyboard focus. PointerHandlers observe the tap without replacing the
    // existing MouseAreas used by cards, menus and toolbar controls.
    TapHandler {
        acceptedButtons: Qt.LeftButton | Qt.RightButton
        gesturePolicy: TapHandler.ReleaseWithinBounds
        onTapped: function(eventPoint, button) {
            const p = eventPoint.position
            if (!root.pointInsideItem(locationField, p.x, p.y)
                    && !root.pointInsideItem(searchInput, p.x, p.y))
                root.dismissTextFocus()
        }
    }

    // The handler above only covers this pane. The tab strip, command bar and
    // sidebar lie outside it, so an open address field watches the whole window.
    // On top, because the scrolling areas keep presses from items below them;
    // the handler only observes, so the press still reaches its target.
    Item {
        parent: root.hostWindow ? root.hostWindow.contentItem : root
        anchors.fill: parent
        z: 100000
        visible: root.locationEditMode && root.visible
        PointHandler {
            acceptedButtons: Qt.LeftButton | Qt.RightButton | Qt.MiddleButton
            onActiveChanged: {
                if (!active || !locationField.activeFocus || textEditContextMenu.visible)
                    return
                const p = locationBar.mapFromItem(parent, point.position.x, point.position.y)
                const bottom = locationCompletionPopup.visible
                    ? locationCompletionPopup.y + locationCompletionPopup.height : locationBar.height
                if (p.x < 0 || p.x > locationBar.width || p.y < 0 || p.y > bottom)
                    root.forceActiveFocus()
            }
        }
    }

    // Ark does not expose dragged archive entries as regular URLs. It sends
    // a D-Bus service and object path, so keep a top-level receiver above the
    // file delegates. Resolve the folder under the pointer before asking Ark
    // to extract; this receiver otherwise hides the delegates' own DropAreas.
    DropArea {
        id: arkDropArea
        anchors.fill: parent
        z: 20000
        keys: ["application/x-kde-ark-dndextract-service",
               "application/x-kde-ark-dndextract-path"]
        onEntered: function(drag) {
            drag.accepted = !root.isCloudUrl(directory.location) && !root.isCategoryLocation
            if (drag.accepted) root.trackArchiveDrop(drag)
        }
        onPositionChanged: function(drag) { if (containsDrag) root.trackArchiveDrop(drag) }
        onExited: root.resetDropTarget()
        onDropped: function(drop) {
            const point = arkDropArea.mapToItem(root, drop.x, drop.y)
            root.resetDropTarget()
            if (root.extractArkDrop(drop, root.archiveDropDestinationAt(point.x, point.y)))
                drop.acceptProposedAction()
        }
    }

    // Listen for dedicated mouse Back/Forward buttons without covering the
    // entire pane with a MouseArea.  The old full-screen MouseArea won the
    // cursor hit-test and prevented item/card hover cursors from appearing.
    TapHandler {
        id: navigationMouseButtons
        acceptedButtons: Qt.BackButton | Qt.ForwardButton
        gesturePolicy: TapHandler.ReleaseWithinBounds
        onTapped: function(eventPoint, button) {
            if (button === Qt.BackButton)
                root.handleBackNavigation()
            else if (button === Qt.ForwardButton)
                root.handleForwardNavigation()
        }
    }

    ColumnLayout {
        id: browserContent
        anchors.fill: parent
        anchors.margins: 8
        // 4 px less at the bottom so the status bar lines up with the
        // sidebar footer (12 px sidebar margin vs page 8 + pane 8 px).
        anchors.bottomMargin: 4
        spacing: 6

        // Fixed first slot for an in-pane navigation row. Reparenting the row
        // straight into this ColumnLayout would append it below the content.
        Item {
            id: inlineNavigationSlot
            objectName: "paneInlineNavigationSlot"
            // Not navigationBar.visible: the row's effective visibility depends
            // on this slot, which would lock both hidden after reparenting.
            visible: !root.navigationHost && (root.navigationVisible || root.splitNavigation)
            Layout.fillWidth: true
            Layout.preferredHeight: visible ? navigationBar.implicitHeight : 0
        }

        RowLayout {
            id: navigationBar
            objectName: "paneNavigationBar"
            parent: root.navigationHost || inlineNavigationSlot
            anchors.fill: parent
            anchors.leftMargin: root.navigationHost ? 12 : 0
            anchors.rightMargin: root.navigationHost ? 12 : 0
            anchors.topMargin: root.navigationHost ? 4 : 0
            anchors.bottomMargin: root.navigationHost ? 4 : 0
            visible: root.navigationVisible || root.splitNavigation
            spacing: 6
            // Narrow panes (a small file chooser, a split half) drop optional
            // controls one by one; Back/Forward/Up, the address field and
            // search always stay. Ctrl+wheel still zooms without the slider.
            readonly property bool showZoom: width >= (root.splitNavigation ? 560 : 640)
            readonly property bool showGit: width >= 560
            readonly property bool showRecent: width >= 440
            readonly property bool showNewFolder: width >= 520

            GButton {
                HoverHandler { cursorShape: Qt.PointingHandCursor }
                text: ""
                display: AbstractButton.IconOnly
                icon.source: AppTheme.icon("nav-back.svg")
                icon.width: 16; icon.height: 16
                enabled: root.effectiveBackNavigationEnabled
                implicitWidth: 32
                implicitHeight: root.navigationControlHeight
                topPadding: 4; bottomPadding: 4
                onClicked: root.handleBackNavigation()
                background: Rectangle { radius: 9; color: parent.hovered ? AppTheme.surfaceHover : AppTheme.surface; border.color: AppTheme.border; opacity: parent.enabled ? 1 : 0.48 }
            }

            GButton {
                HoverHandler { cursorShape: Qt.PointingHandCursor }
                text: ""
                display: AbstractButton.IconOnly
                icon.source: AppTheme.icon("nav-forward.svg")
                icon.width: 16; icon.height: 16
                enabled: root.effectiveForwardNavigationEnabled
                implicitWidth: 32
                implicitHeight: root.navigationControlHeight
                topPadding: 4; bottomPadding: 4
                onClicked: root.handleForwardNavigation()
                background: Rectangle { radius: 9; color: parent.hovered ? AppTheme.surfaceHover : AppTheme.surface; border.color: AppTheme.border; opacity: parent.enabled ? 1 : 0.48 }
            }

            GButton {
                HoverHandler { cursorShape: Qt.PointingHandCursor }
                text: ""
                display: AbstractButton.IconOnly
                icon.source: AppTheme.icon("nav-up.svg")
                icon.width: 16; icon.height: 16
                implicitWidth: 32
                implicitHeight: root.navigationControlHeight
                topPadding: 4; bottomPadding: 4
                onClicked: root.handleUpNavigation()
                background: Rectangle { radius: 10; color: parent.hovered ? AppTheme.surfaceHover : AppTheme.surface; border.color: AppTheme.border }
            }

            GButton {
                id: recentLocationsButton
                objectName: "recentLocationsButton"
                visible: navigationBar.showRecent
                HoverHandler { cursorShape: Qt.PointingHandCursor }
                implicitWidth: 32
                implicitHeight: root.navigationControlHeight
                topPadding: 4; bottomPadding: 4
                enabled: root.quickAccessModel !== null
                onClicked: root.openRecentLocationsMenu()
                GToolTip {
                    text: lang.language === "tr" ? "Son Konumlar" : "Recent Locations"
                }
                contentItem: CrispIcon {
                    anchors.centerIn: parent
                    width: 16
                    height: 16
                    source: AppTheme.icon("history.svg")
                    opacity: recentLocationsButton.enabled ? 0.92 : 0.42
                }
                background: Rectangle {
                    radius: 10
                    color: recentLocationsButton.hovered ? AppTheme.surfaceHover : AppTheme.surface
                    border.color: recentLocationsButton.hovered ? AppTheme.accentBorder : AppTheme.border
                }
            }

            Rectangle {
                id: locationBar
                objectName: "locationBar"
                // Space taken by the buttons at the left end of the field.
                readonly property real leadingWidth: locationFavoriteButton.visible
                    ? locationFavoriteButton.x + locationFavoriteButton.width
                    : locationRefreshDivider.x + locationRefreshDivider.width
                Layout.fillWidth: true
                Layout.minimumWidth: 120
                Layout.preferredHeight: root.navigationControlHeight
                radius: 10
                color: AppTheme.surface
                // In split view the active pane's address field is marked.
                border.color: root.locationEditMode && locationField.activeFocus ? AppTheme.accent
                            : root.splitNavigation && root.navigationVisible ? AppTheme.accentBorder : AppTheme.border
                clip: true

                MouseArea {
                    anchors.fill: parent
                    z: 0
                    acceptedButtons: Qt.LeftButton
                    hoverEnabled: true
                    cursorShape: Qt.IBeamCursor
                    onClicked: root.enterLocationEdit(false)
                }

                // Refresh lives inside the address field, at its far left.
                GToolButton {
                    id: locationRefreshButton
                    objectName: "browserRefreshButton"
                    z: 3
                    anchors.left: parent.left
                    anchors.leftMargin: 3
                    anchors.verticalCenter: parent.verticalCenter
                    implicitWidth: 28
                    implicitHeight: Math.max(20, locationBar.height - 6)
                    topPadding: 2; bottomPadding: 2
                    icon.source: AppTheme.useSystemIcons ? AppTheme.systemIcon("view-refresh") : AppTheme.icon("refresh.svg")
                    icon.width: 16; icon.height: 16
                    Accessible.name: lang.t("refresh")
                    onClicked: root.refreshDirectory()
                    HoverHandler { cursorShape: Qt.PointingHandCursor }
                    background: Rectangle {
                        radius: 7
                        color: locationRefreshButton.pressed ? AppTheme.surfacePressed
                             : locationRefreshButton.hovered ? AppTheme.surfaceHover : "transparent"
                    }
                    GToolTip { text: lang.t("refresh") + root.shortcutSuffix("refresh") }
                }
                Rectangle {
                    id: locationRefreshDivider
                    z: 3
                    anchors.left: locationRefreshButton.right
                    anchors.leftMargin: 3
                    anchors.verticalCenter: parent.verticalCenter
                    width: 1
                    height: Math.max(10, locationBar.height - 16)
                    color: AppTheme.border
                }

                // Adds the open folder to Favorites, or takes it out again.
                GToolButton {
                    id: locationFavoriteButton
                    objectName: "browserFavoriteButton"
                    // contains() is a plain call; count makes it re-evaluate.
                    readonly property bool favorite: root.favoritesModel.count > 0
                                                     && root.favoritesModel.contains(directory.location)
                    visible: directory.location.length > 0 && !root.isCategoryLocation && !root.isTrashLocation
                    z: 3
                    anchors.left: locationRefreshDivider.right
                    anchors.leftMargin: 3
                    anchors.verticalCenter: parent.verticalCenter
                    implicitWidth: 28
                    implicitHeight: Math.max(20, locationBar.height - 6)
                    topPadding: 2; bottomPadding: 2
                    readonly property color starColor: favorite ? AppTheme.accent : AppTheme.text
                    icon.source: "image://bundledicon/favorite-symbolic.svg|" + encodeURIComponent(String(starColor))
                    icon.color: starColor
                    icon.width: 16; icon.height: 16
                    Accessible.name: favorite ? lang.t("remove_favorite") : lang.t("add_favorite")
                    onClicked: root.toggleLocationFavorite()
                    HoverHandler { cursorShape: Qt.PointingHandCursor }
                    background: Rectangle {
                        radius: 7
                        color: locationFavoriteButton.pressed ? AppTheme.surfacePressed
                             : locationFavoriteButton.hovered ? AppTheme.surfaceHover : "transparent"
                    }
                    GToolTip { text: locationFavoriteButton.Accessible.name }
                }

                Flickable {
                    id: breadcrumbFlick
                    anchors.fill: parent
                    anchors.leftMargin: locationBar.leadingWidth + (locationFavoriteButton.visible ? 0 : 5)
                    anchors.rightMargin: 7
                    visible: !root.locationEditMode
                    z: 1
                    clip: true
                    contentWidth: Math.max(width, breadcrumbRow.implicitWidth)
                    contentHeight: height
                    boundsBehavior: Flickable.StopAtBounds
                    interactive: breadcrumbRow.implicitWidth > width

                    MouseArea {
                        width: breadcrumbFlick.contentWidth
                        height: breadcrumbFlick.height
                        z: 0
                        acceptedButtons: Qt.LeftButton
                        cursorShape: Qt.IBeamCursor
                        onClicked: root.enterLocationEdit(false)
                    }

                    Row {
                        id: breadcrumbRow
                        z: 1
                        height: parent.height
                        spacing: 2

                        Repeater {
                            model: root.breadcrumbItems
                            delegate: Row {
                                required property int index
                                required property var modelData
                                height: breadcrumbRow.height
                                spacing: 2

                                GText {
                                    visible: index > 0
                                    anchors.verticalCenter: parent.verticalCenter
                                    text: "›"
                                    baseColor: AppTheme.textFaint
                                    basePixelSize: 14
                                }

                                Rectangle {
                                    id: crumbChip
                                    height: Math.min(24, locationBar.height - 4)
                                    width: Math.max(28, crumbLabel.implicitWidth + 16)
                                    anchors.verticalCenter: parent.verticalCenter
                                    radius: 7
                                    color: crumbMouse.containsMouse ? AppTheme.surfaceHover : "transparent"
                                    border.width: index === root.breadcrumbItems.length - 1 ? 1 : 0
                                    border.color: index === root.breadcrumbItems.length - 1 ? AppTheme.accentBorder : "transparent"

                                    GText {
                                        id: crumbLabel
                                        anchors.centerIn: parent
                                        text: modelData.label
                                        baseColor: index === root.breadcrumbItems.length - 1 ? AppTheme.text : AppTheme.textMuted
                                        basePixelSize: 11
                                        baseFontWeight: index === root.breadcrumbItems.length - 1 ? Font.DemiBold : Font.Medium
                                    }

                                    MouseArea {
                                        id: crumbMouse
                                        anchors.fill: parent
                                        hoverEnabled: true
                                        acceptedButtons: Qt.LeftButton | Qt.MiddleButton | Qt.RightButton
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: function(mouse) {
                                            if (mouse.button === Qt.RightButton) {
                                                if (modelData.location.length) {
                                                    root.breadcrumbContextLocation = modelData.location
                                                    root.showContextMenu(breadcrumbContextMenu, crumbMouse, mouse.x, mouse.y)
                                                }
                                            } else if (mouse.button === Qt.MiddleButton) {
                                                if (modelData.location.length)
                                                    root.requestNewTab(modelData.location)
                                            } else if (root.isCategoryLocation && index === 0) {
                                                root.handleBackNavigation()
                                            } else {
                                                root.navigateTo(modelData.location)
                                            }
                                            mouse.accepted = true
                                        }
                                    }
                                }
                            }
                        }
                    }

                    onContentWidthChanged: contentX = Math.max(0, contentWidth - width)
                    onWidthChanged: contentX = Math.max(0, contentWidth - width)
                }

                GTextField {
                    id: locationField
                    objectName: "browserLocationField"
                    persistentSelection: true
                    anchors.fill: parent
                    anchors.leftMargin: locationBar.leadingWidth
                    visible: root.locationEditMode
                    z: 2
                    text: directory.displayLocation
                    color: AppTheme.text
                    selectByMouse: true
                    basePixelSize: 11
                    leftPadding: 10
                    rightPadding: 10
                    background: Item {}
                    onAccepted: {
                        // Enter always opens exactly what is visible in the address field.
                        // Tab/up/down already copy an explicitly selected completion into it.
                        const target = text
                        root.locationCompletions = []
                        root.openLocationInput(target)
                        root.leaveLocationEdit()
                        root.forceActiveFocus()
                    }
                    onTextEdited: {
                        // Real typing starts a fresh completion session. Programmatic text
                        // changes made by Tab do not emit textEdited, so sibling cycling is
                        // preserved until the user types again.
                        root.locationCompletionIndex = 0
                        root.resetLocationCompletionCycle()
                        root.updateLocationCompletions()
                    }
                    onActiveFocusChanged: {
                        if (activeFocus)
                            root.updateLocationCompletions()
                        else if (root.locationEditMode && root.textEditTarget !== locationField)
                            root.leaveLocationEdit()
                    }
                    Keys.onPressed: function(event) {
                        if (event.key === Qt.Key_Down && root.locationCompletions.length > 0) {
                            root.cycleLocationCompletion(1)
                            event.accepted = true
                        } else if (event.key === Qt.Key_Up && root.locationCompletions.length > 0) {
                            root.cycleLocationCompletion(-1)
                            event.accepted = true
                        } else if ((event.key === Qt.Key_Tab || event.key === Qt.Key_Backtab)
                                   && root.locationCompletions.length > 0) {
                            const backwards = event.key === Qt.Key_Backtab
                                              || (event.modifiers & Qt.ShiftModifier) !== 0
                            root.cycleLocationCompletion(backwards ? -1 : 1)
                            event.accepted = true
                        } else if (event.key === Qt.Key_Escape) {
                            root.leaveLocationEdit()
                            root.forceActiveFocus()
                            event.accepted = true
                        }
                    }
                    Connections {
                        target: directory
                        function onLocationChanged() {
                            if (!locationField.activeFocus)
                                locationField.text = root.editableLocationText(directory.displayLocation)
                        }
                    }

                    MouseArea {
                        anchors.fill: parent
                        z: 100
                        acceptedButtons: Qt.RightButton
                        hoverEnabled: true
                        cursorShape: Qt.IBeamCursor
                        preventStealing: true
                        onPressed: function(mouse) {
                            locationField.forceActiveFocus()
                            root.openTextEditContext(locationField, locationField, mouse.x, mouse.y)
                            mouse.accepted = true
                        }
                    }
                }
            }

            GButton {
                id: gitIndicator
                objectName: "gitRepositoryIndicator"
                visible: AppTheme.gitEnabled && paneGit.available && navigationBar.showGit
                Layout.preferredWidth: Math.min(185, implicitWidth)
                implicitHeight: root.navigationControlHeight
                readonly property string summary: {
                    const info = paneGit.info
                    let value = String(info.branch || "Git")
                    if (info.detached) value += " · HEAD"
                    else if (!info.upstream) value += lang.language === "tr" ? " · upstream yok" : " · no upstream"
                    else if (info.countsKnown) value += info.ahead === 0 && info.behind === 0 ? " ✓" : " ↑" + info.ahead + " ↓" + info.behind
                    else value += " · ?"
                    if (info.dirtyKnown && info.dirty) value += " *"
                    if (paneGit.busy) value += " …"
                    return value
                }
                text: summary
                onClicked: root.openGitAction("info", paneGit)
                GToolTip { text: (gitIndicator.summary + "\n" + String(paneGit.info.upstream || "") + "\n" + String(paneGit.info.root || "")).replace(/</g, "‹").replace(/>/g, "›") }
                contentItem: GText { text: gitIndicator.summary; textFormat: Text.PlainText; basePixelSize: 11; baseColor: AppTheme.text; elide: Text.ElideMiddle; verticalAlignment: Text.AlignVCenter }
            }

            GButton {
                id: searchButton
                HoverHandler { cursorShape: Qt.PointingHandCursor }
                text: ""
                implicitWidth: 32
                implicitHeight: root.navigationControlHeight
                topPadding: 4; bottomPadding: 4
                GToolTip {
                    text: (lang.language === "tr" ? "Ara" : "Search") + root.shortcutSuffix("find")
                }
                onClicked: root.searchVisible ? root.closeSearch() : root.showSearch()
                contentItem: CrispIcon {
                    anchors.centerIn: parent
                    width: 16
                    height: 16
                    source: AppTheme.icon("search.svg")
                    opacity: root.searchVisible ? 1.0 : 0.90
                }
                background: Rectangle {
                    radius: 10
                    color: root.searchVisible ? AppTheme.accentSoft : (searchButton.hovered ? AppTheme.surfaceHover : AppTheme.surface)
                    border.color: root.searchVisible ? AppTheme.accent : AppTheme.border
                }
            }

            Rectangle {
                objectName: "iconSizeControl"
                visible: navigationBar.showZoom
                Layout.preferredWidth: root.splitNavigation ? 150 : 210
                Layout.preferredHeight: root.navigationControlHeight
                radius: 10
                color: AppTheme.surface
                border.color: AppTheme.border
                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: 7
                    anchors.rightMargin: 7
                    spacing: 5
                    GToolButton {
                        HoverHandler { cursorShape: Qt.PointingHandCursor }
                        text: "−"
                        implicitWidth: 26
                        implicitHeight: 24
                        onClicked: root.adjustIconSize(-8)
                        background: Rectangle { radius: 7; color: parent.hovered ? AppTheme.surfaceHover : "transparent" }
                    }
                    GSlider {
                        id: iconSizeSlider
                        objectName: "iconSizeSlider"
                        Layout.fillWidth: true
                        from: root.isCategoryLocation ? 104
                              : (AppTheme.useSystemIcons ? root.directorySystemIconMinimum() : 104)
                        to: root.isCategoryLocation ? 360
                            : (AppTheme.useSystemIcons ? root.directorySystemIconMaximum() : 360)
                        stepSize: root.isCategoryLocation ? 1 : (AppTheme.useSystemIcons ? 1 : 4)
                        // Navigation changes the range as well as the size. Qt
                        // can clamp value before the new range arrives; include
                        // both bounds so the binding restores the actual size.
                        value: Math.max(from, Math.min(to, root.activeIconSize))
                        onMoved: root.setActiveIconSize(value)
                        onPressedChanged: {
                            if (root.mediaGalleryCategory && mediaGalleryLoader.item) {
                                if (pressed)
                                    mediaGalleryLoader.item.beginResizeGesture()
                                else
                                    mediaGalleryLoader.item.endResizeGesture()
                            }
                        }
                        background: Rectangle {
                            x: iconSizeSlider.leftPadding
                            y: iconSizeSlider.topPadding + iconSizeSlider.availableHeight / 2 - height / 2
                            width: iconSizeSlider.availableWidth
                            height: 4
                            radius: 2
                            color: AppTheme.borderStrong
                            Rectangle {
                                width: iconSizeSlider.visualPosition * parent.width
                                height: parent.height
                                radius: 2
                                color: AppTheme.accent
                            }
                        }
                        handle: Rectangle {
                            x: iconSizeSlider.leftPadding + iconSizeSlider.visualPosition
                               * (iconSizeSlider.availableWidth - width)
                            y: iconSizeSlider.topPadding + iconSizeSlider.availableHeight / 2 - height / 2
                            width: 14
                            height: 14
                            radius: 7
                            color: iconSizeSlider.pressed ? AppTheme.accent : AppTheme.surface
                            border.color: AppTheme.accent
                            border.width: 2
                        }
                    }
                    GToolButton {
                        HoverHandler { cursorShape: Qt.PointingHandCursor }
                        text: ""
                        display: AbstractButton.IconOnly
                        icon.source: AppTheme.icon("plus.svg")
                        icon.width: 16; icon.height: 16
                        implicitWidth: 30
                        implicitHeight: 24
                        onClicked: root.adjustIconSize(8)
                        background: Rectangle { radius: 7; color: parent.hovered ? AppTheme.surfaceHover : "transparent" }
                    }
                }
            }

            GButton {
                HoverHandler { cursorShape: Qt.PointingHandCursor }
                visible: root.isCloudUrl(directory.location)
                text: "⇧"
                implicitWidth: 38
                implicitHeight: root.navigationControlHeight
                topPadding: 4; bottomPadding: 4
                GToolTip {
                    text: lang.language === "tr" ? "Dosya yükle" : "Upload file"
                }
                onClicked: cloudUploadDialog.open()
                background: Rectangle { radius: 10; color: parent.hovered ? AppTheme.surfaceHover : AppTheme.surface; border.color: AppTheme.border }
            }

            GButton {
                id: emptyTrashButton
                HoverHandler { cursorShape: Qt.PointingHandCursor }
                visible: root.isTrashLocation
                implicitHeight: root.navigationControlHeight
                topPadding: 4; bottomPadding: 4
                implicitWidth: emptyTrashContent.implicitWidth + 24
                onClicked: confirmEmptyTrashDialog.open()
                GToolTip {
                    text: lang.language === "tr" ? "Çöpü Boşalt" : "Empty Trash"
                }
                contentItem: RowLayout {
                    id: emptyTrashContent
                    spacing: 7
                    CrispIcon {
                        Layout.preferredWidth: 18
                        Layout.preferredHeight: 18
                        source: AppTheme.icon("trashfull.svg")
                    }
                    GText {
                        text: lang.language === "tr" ? "Çöpü Boşalt" : "Empty Trash"
                        baseColor: AppTheme.text
                        basePixelSize: 11
                        baseFontWeight: Font.Medium
                    }
                }
                background: Rectangle {
                    radius: 10
                    color: emptyTrashButton.hovered ? AppTheme.surfaceHover : AppTheme.surface
                    border.color: emptyTrashButton.hovered ? AppTheme.danger : AppTheme.border
                }
            }

            GButton {
                HoverHandler { cursorShape: Qt.PointingHandCursor }
                // A file chooser has its own "New folder" in the command bar.
                visible: !root.navigationHost && !root.splitNavigation && !root.isCategoryLocation && !root.isTrashLocation
                         && !root.pickerMode && navigationBar.showNewFolder
                text: ""
                display: AbstractButton.IconOnly
                icon.source: AppTheme.icon("plus.svg")
                icon.width: 16; icon.height: 16
                enabled: visible
                implicitWidth: 38
                implicitHeight: root.navigationControlHeight
                topPadding: 4; bottomPadding: 4
                GToolTip {
                    text: lang.t("new_folder")
                }
                onClicked: {
                    root.showNewFolderDialog()
                }
                background: Rectangle { radius: 10; color: parent.hovered ? AppTheme.surfaceHover : AppTheme.surface; border.color: AppTheme.border }
            }
        }

        GMenu {
            id: recentLocationsMenu
            parent: root
            closePolicy: Popup.CloseOnEscape
            implicitWidth: 430
            maximumPopupHeight: 440

            GMenuItem {
                enabled: false
                text: lang.language === "tr" ? "Son 10 Konum" : "Last 10 Locations"
            }

            Instantiator {
                model: root.quickAccessModel ? root.quickAccessModel.recentLocations : []
                delegate: GMenuItem {
                    required property int index
                    required property var modelData
                    text: (index + 1) + ".  " + String(modelData.title || "")
                          + "   ·   " + root.recentLocationDisplay(modelData.location)

                    onMiddleClicked: {
                        const targetLocation = String(modelData.location || "")
                        recentLocationsMenu.close()
                        if (targetLocation.length > 0)
                            root.requestNewTab(targetLocation)
                    }

                    onTriggered: {
                        const targetLocation = String(modelData.location || "")
                        recentLocationsMenu.close()
                        if (targetLocation.length > 0)
                            root.navigateTo(targetLocation)
                    }
                }
                onObjectAdded: function(index, object) { recentLocationsMenu.insertItem(index + 1, object) }
                onObjectRemoved: function(index, object) { recentLocationsMenu.removeItem(object) }
            }

            GMenuItem {
                visible: !root.quickAccessModel || root.quickAccessModel.recentLocations.length === 0
                enabled: false
                text: lang.language === "tr" ? "Henüz son konum yok" : "No recent locations yet"
            }
        }

        Popup {
            id: locationCompletionPopup
            objectName: "locationCompletionPopup"
            // A mapToItem() binding is not re-evaluated when the toolbar layout
            // moves the field, which left the list at the window's left edge.
            parent: locationBar
            x: 0
            y: locationBar.height + 4
            width: locationBar.width
            height: Math.min(230, Math.max(0, locationCompletionList.contentHeight) + 8)
            visible: root.visible && root.navigationVisible && locationField.activeFocus
                     && !textEditContextMenu.visible && root.locationCompletions.length > 0
            modal: false
            focus: false
            closePolicy: Popup.NoAutoClose
            padding: 4
            z: 12000
            background: Rectangle {
                radius: 10
                color: AppTheme.surface
                border.color: AppTheme.borderStrong
            }
            contentItem: ListView {
                id: locationCompletionList
                clip: true
                model: root.locationCompletions
                currentIndex: root.locationCompletionIndex
                boundsBehavior: Flickable.StopAtBounds
                ScrollBar.vertical: ScrollBar { policy: locationCompletionList.contentHeight > locationCompletionList.height ? ScrollBar.AsNeeded : ScrollBar.AlwaysOff }
                onCurrentIndexChanged: positionViewAtIndex(currentIndex, ListView.Contain)
                delegate: Rectangle {
                    required property int index
                    required property var modelData
                    width: locationCompletionList.width
                    height: 34
                    radius: 7
                    color: index === root.locationCompletionIndex ? AppTheme.accentSoft : (completionMouse.containsMouse ? AppTheme.surfaceHover : "transparent")
                    GText {
                        anchors.fill: parent
                        anchors.leftMargin: 10
                        anchors.rightMargin: 10
                        verticalAlignment: Text.AlignVCenter
                        text: modelData.label || modelData.value
                        baseColor: AppTheme.text
                        elide: Text.ElideMiddle
                        basePixelSize: 11
                    }
                    MouseArea {
                        id: completionMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onEntered: {
                            if (!root.locationCompletionCycling)
                                root.locationCompletionIndex = index
                        }
                        onClicked: {
                            root.locationCompletionIndex = index
                            root.locationCompletionCycling = false
                            root.acceptLocationCompletion()
                        }
                    }
                }
            }
        }

        Rectangle {
            visible: root.searchVisible
            Layout.fillWidth: true
            Layout.preferredHeight: visible ? 50 : 0
            radius: 12
            color: AppTheme.surface
            border.color: searchInput.activeFocus ? AppTheme.accentBorder : AppTheme.border

            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: 10
                anchors.rightMargin: 8
                spacing: 7

                GText {
                    text: "⌕"
                    baseColor: AppTheme.textMuted
                    basePixelSize: 18
                }

                GTextField {
                    id: searchInput
                    objectName: "browserSearchField"
                    persistentSelection: true
                    Layout.fillWidth: true
                    Layout.preferredHeight: 34
                    placeholderText: root.localSearchMode
                                     ? (lang.language === "tr" ? "Bu medya kataloğunda ara…" : "Search this media catalogue…")
                                     : (lang.language === "tr"
                                        ? "Dosya veya klasör adı ara…  (.mp3, *.jpg, rapor*2026)"
                                        : "Search file or folder names…  (.mp3, *.jpg, report*2026)")
                    color: AppTheme.text
                    selectByMouse: true
                    basePixelSize: 11
                    onTextChanged: {
                        if (root.restoringSearchState)
                            return

                        // Typing only edits the draft query. It must never start
                        // recursive I/O on its own. If a previous query is still
                        // active, changing the text explicitly cancels it and
                        // restores the underlying directory; the replacement
                        // query waits for Enter or a search button.
                        const query = text.trim()
                        if (root.localSearchMode) {
                            if (root.groupedCategory)
                                root.scheduleGroupedCategoryReload()
                            return
                        }
                        if (directory.searchActive && directory.searchQuery !== query)
                            directory.clearSearch()
                    }
                    onAccepted: root.runBuiltInSearch()
                    background: Rectangle {
                        radius: 9
                        color: AppTheme.surfaceRaised
                        border.color: searchInput.activeFocus ? AppTheme.accent : AppTheme.border
                    }
                    MouseArea {
                        anchors.fill: parent
                        z: 100
                        acceptedButtons: Qt.RightButton
                        hoverEnabled: true
                        cursorShape: Qt.IBeamCursor
                        preventStealing: true
                        onPressed: function(mouse) {
                            searchInput.forceActiveFocus()
                            root.openTextEditContext(searchInput, searchInput, mouse.x, mouse.y)
                            mouse.accepted = true
                        }
                    }
                }

                GButton {
                    HoverHandler { cursorShape: Qt.PointingHandCursor }
                    id: fromHereButton
                    visible: !root.localSearchMode
                    text: lang.language === "tr" ? "Buradan" : "From Here"
                    implicitHeight: 32
                    onClicked: {
                        root.searchEverywhere = false
                        root.runBuiltInSearch()
                    }
                    background: Rectangle {
                        radius: 9
                        color: !root.searchEverywhere ? AppTheme.accentSoft : (parent.hovered ? AppTheme.surfaceHover : "transparent")
                        border.color: !root.searchEverywhere ? AppTheme.accent : AppTheme.border
                    }
                }

                GButton {
                    HoverHandler { cursorShape: Qt.PointingHandCursor }
                    id: everywhereButton
                    visible: !root.localSearchMode
                    text: lang.language === "tr" ? "Her Yerde" : "Everywhere"
                    implicitHeight: 32
                    onClicked: {
                        root.searchEverywhere = true
                        root.runBuiltInSearch()
                    }
                    background: Rectangle {
                        radius: 9
                        color: root.searchEverywhere ? AppTheme.accentSoft : (parent.hovered ? AppTheme.surfaceHover : "transparent")
                        border.color: root.searchEverywhere ? AppTheme.accent : AppTheme.border
                    }
                }

                GButton {
                    HoverHandler { cursorShape: Qt.PointingHandCursor }
                    visible: !root.localSearchMode
                    text: lang.language === "tr" ? "K Bul" : "KFind"
                    implicitHeight: 32
                    GToolTip {
                        text: lang.language === "tr"
                                  ? "Gelişmiş K Bul'u bu dizinde aç (Ctrl+Shift+F)"
                                  : "Open advanced KFind in this folder (Ctrl+Shift+F)"
                    }
                    onClicked: root.openKFindHere()
                    background: Rectangle {
                        radius: 9
                        color: parent.hovered ? AppTheme.surfaceHover : "transparent"
                        border.color: AppTheme.border
                    }
                }

                GText {
                    visible: directory.searchActive || (root.localSearchMode && searchInput.text.trim().length > 0)
                    text: root.localSearchMode
                          ? ((root.categoryKey === "videos" && root.dlnaViewActive
                              ? (dlnaMedia && dlnaMedia.displayEntries ? dlnaMedia.displayEntries.length : 0)
                              : (root.mediaGalleryCategory ? root.galleryFilesForView().length : root.groupedCategoryFiles.length))
                             + " " + (lang.language === "tr" ? "sonuç" : "results"))
                          : (directory.loading
                             ? ((lang.language === "tr" ? "Aranıyor…" : "Searching…")
                                + (directory.count > 0 ? " · " + directory.count + " " + (lang.language === "tr" ? "sonuç" : "results") : ""))
                             : directory.count + " " + (lang.language === "tr" ? "sonuç" : "results"))
                    baseColor: AppTheme.textMuted
                    basePixelSize: 10
                }

                GToolButton {
                    HoverHandler { cursorShape: Qt.PointingHandCursor }
                    text: ""
                    display: AbstractButton.IconOnly
                    icon.source: AppTheme.icon("close-ui.svg")
                    icon.width: 16; icon.height: 16
                    implicitWidth: 32
                    implicitHeight: 32
                    onClicked: root.closeSearch()
                    background: Rectangle { radius: 8; color: parent.hovered ? AppTheme.surfaceHover : "transparent" }
                }
            }
        }


        Rectangle {
            visible: directory.errorString.length > 0 && !root.sftpRoot
            Layout.fillWidth: true
            Layout.preferredHeight: visible ? 38 : 0
            radius: 10
            color: AppTheme.surfaceRaised
            GText {
                anchors.fill: parent
                anchors.margins: 10
                text: lang.localizeMessage(directory.errorString)
                baseColor: AppTheme.danger
                elide: Text.ElideRight
                basePixelSize: 11
            }
        }

        RowLayout {
            id: categorySelectionTools
            objectName: "categorySelectionToolbar"
            parent: root.categoryToolsHost || browserContent
            anchors.fill: root.categoryToolsHost ? parent : null
            visible: root.isCategoryLocation && root.categoryToolsVisible
            Layout.fillWidth: true
            Layout.preferredHeight: visible ? 32 : 0
            spacing: 6
            readonly property real controlHeight: root.categoryToolsHost ? root.categoryToolsHost.height : 30
            GButton {
                objectName: "categorySelectAll"
                visible: root.categorySelectionAvailable
                // Collecting every URL in scope cost seconds for large
                // categories whenever the list changed. Use the item count for
                // the cheap states and gather URLs only when they can matter.
                readonly property int scopeCount: root.categoryKey === "music"
                    ? (musicLibraryView.viewItems ? musicLibraryView.viewItems.length : 0)
                    : root.mediaGalleryCategory ? root.galleryFilesForView().length
                    : root.groupedCategoryFiles.length
                readonly property bool allSelected: {
                    const revision = root.selectionRevision
                    if (!visible || scopeCount === 0 || root.selectedCount < scopeCount)
                        return false
                    return root.categoryUrlsSelected(root.categorySelectionUrls())
                }
                text: lang.t(allSelected ? "deselect_all" : "select_all")
                enabled: scopeCount > 0
                implicitHeight: categorySelectionTools.controlHeight
                topPadding: 3; bottomPadding: 3
                onClicked: root.toggleCategoryUrls(root.categorySelectionUrls())
            }
            GText {
                visible: root.categorySelectionAvailable
                text: root.selectedCount + (lang.language === "tr" ? " öğe seçili" : " selected")
                baseColor: AppTheme.textMuted
                basePixelSize: 11
            }
            GButton {
                objectName: "categorySelectionActions"
                visible: root.categorySelectionAvailable
                text: lang.language === "tr" ? "Eylemler" : "Actions"
                implicitHeight: categorySelectionTools.controlHeight
                topPadding: 3; bottomPadding: 3
                enabled: root.selectedCount > 0
                onClicked: root.openCategoryActions(this)
            }
            GToolButton {
                objectName: "categorySettingsButton"
                implicitWidth: 30; implicitHeight: categorySelectionTools.controlHeight
                icon.source: AppTheme.icon("settings.svg")
                icon.width: 16; icon.height: 16
                Accessible.name: lang.language === "tr" ? "Kategori ayarları" : "Category settings"
                GToolTip { text: parent.Accessible.name }
                onClicked: root.openCategorySettings()
            }
        }

        LocalSambaShares {
            id: localSambaSharesPanel
            Layout.fillWidth: true
            Layout.preferredHeight: visible ? implicitHeight : 0
            visible: root.visible && ["smb:", "smb:/", "smb://", "smb:///"].indexOf(String(root.currentLocation).toLowerCase()) >= 0
            active: visible
            lang: root.lang
            onOpenShare: function(url) { root.openLocationInput(url) }
        }

        SftpConnections {
            id: sftpConnections
            Layout.fillWidth: true
            Layout.fillHeight: visible
            Layout.preferredHeight: visible ? -1 : 0
            visible: root.visible && root.sftpRoot && !root.pickerMode
            active: visible
            lang: root.lang
            recentLocations: root.quickAccessModel ? root.quickAccessModel.recentLocations : []
            textEditMenu: propertiesTextEditMenu
            onOpenLocation: function(url) { root.navigateTo(url) }
            onRemoveRecentRequested: function(locations) {
                if (root.quickAccessModel) root.quickAccessModel.removeRecentLocations(locations)
            }
        }

        StackLayout {
            id: viewStack
            visible: !sftpConnections.visible
            Layout.fillWidth: true
            Layout.fillHeight: true
            currentIndex: root.mediaGalleryCategory ? 2 : (root.groupedCategory ? 3 : (root.columnsMode ? 4 : (root.gridMode ? 0 : 1)))

            Item {
                id: gridPage

                GridView {
                    id: grid
                    objectName: "fileGridView"
                    anchors.fill: parent
                    anchors.leftMargin: 4
                    // Reserve a real gutter for the overlay scrollbar so the
                    // rightmost selection/rename editor never sits underneath it.
                    anchors.rightMargin: 14
                    clip: true
                    // StackLayout keeps hidden pages alive. Only the active
                    // view may create file delegates or request previews.
                    model: root.visible && !root.isCategoryLocation && !root.columnsMode && root.gridMode ? directory : null
                    reuseItems: !gridRowGuard.rowsChanging
                    RowRecycleGuard { id: gridRowGuard; view: grid }
                    cacheBuffer: Math.max(cellHeight, Math.min(height * 0.45, cellHeight * 2))

                    // The slider controls the icon itself, not a fixed card width.
                    // Columns consume the full viewport so there is no random right-side gap
                    // when the requested icon size does not divide the available width evenly.
                    // Match spacing by the rendered icon size in both modes.
                    // Bundled icons have a different slider scale; using that
                    // raw value as the cell width made their gaps grow with zoom.
                    property real requestedCellWidth: Math.max(72, iconExtent + 34)
                    // Pick the closest column count. floor() dropped a whole
                    // column slightly too early and left a conspicuous empty
                    // strip at a few slider values, especially with fractional
                    // desktop scaling.
                    property int columnCount: Math.max(1, Math.round(Math.max(1, width) / requestedCellWidth))
                    property real iconExtent: AppTheme.useSystemIcons
                                                   ? Math.min(256, root.activeIconSize)
                                                   : Math.max(58, Math.round(root.activeIconSize * 0.68))
                    // Text must follow the *visual* icon extent, not the raw slider value.
                    // Bundled icons use a larger logical slider range than system-theme icons
                    // to reach the same on-screen size; using activeIconSize here made folder/file
                    // names look larger in bundled-icon mode.  One shared visual metric keeps
                    // both icon modes typographically identical.
                    property int itemNameFontPixels: Math.max(12, Math.min(15, Math.round(iconExtent / 15 + 2)))
                    // GridView internally calculates its own column count from
                    // cellWidth. A fractional division can evaluate just below
                    // the intended integer (6.999999...), dropping the final
                    // column and leaving one full cell empty on the right.
                    cellWidth: width > 0 ? Math.max(1, Math.floor(width / columnCount)) : requestedCellWidth
                    // Icon + name + metadata need a little vertical breathing
                    // room.  The old +52 was already tight in normal mode and
                    // overflowed as soon as the F2 editor grew by a few pixels.
                    cellHeight: Math.round(iconExtent + 68 + AppTheme.fileLabelExtraHeight(itemNameFontPixels, 10))
                    boundsBehavior: Flickable.StopAtBounds
                    onContentYChanged: { root.scheduleTabScrollSnapshot(); root.refreshArchiveDropTarget() }

                    WheelHandler {
                        target: null
                        blocking: true
                        acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
                        acceptedModifiers: Qt.ControlModifier
                        onWheel: function(event) {
                            const dy = event.angleDelta.y !== 0 ? event.angleDelta.y : event.pixelDelta.y
                            if (dy !== 0)
                                root.adjustIconSize(dy > 0 ? 8 : -8)
                            event.accepted = true
                        }
                    }

                    WheelHandler {
                        target: null
                        blocking: true
                        acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
                        acceptedModifiers: Qt.NoModifier
                        onWheel: function(event) {
                            root.scrollViewFromWheel(grid, event, grid.cellHeight, gridScrollActivity)
                            event.accepted = true
                        }
                    }

                MouseArea {
                    id: gridBackgroundMouse
                    objectName: "gridBackgroundMouse"
                    parent: grid.contentItem
                    width: grid.width
                    height: Math.max(grid.height, grid.contentHeight)
                    z: -10
                    acceptedButtons: Qt.LeftButton | Qt.RightButton
                    preventStealing: true
                    cursorShape: Qt.ArrowCursor
                    onEnabledChanged: if (!enabled && root.rubberView === "grid") root.cancelRubberSelection()
                    onVisibleChanged: if (!visible && root.rubberView === "grid") root.cancelRubberSelection()
                    onPressed: function(mouse) {
                        if (mouse.button === Qt.RightButton) {
                            root.openBackgroundContextAt(gridBackgroundMouse, mouse)
                            return
                        }
                        root.beginRubberSelection("grid", mouse.x, mouse.y, mouse.modifiers)
                    }
                    onPositionChanged: function(mouse) {
                        if (root.rubberSelecting && (mouse.buttons & Qt.LeftButton))
                            root.updateRubberSelection(mouse.x, mouse.y)
                    }
                    onReleased: function(mouse) {
                        if (mouse.button === Qt.LeftButton)
                            root.finishRubberSelection("grid")
                    }
                    onCanceled: if (root.rubberView === "grid") root.cancelRubberSelection()
                }

                Rectangle {
                    parent: grid.contentItem
                    visible: root.rubberSelecting && root.rubberView === "grid"
                    z: 1000
                    x: Math.min(root.rubberStartX, root.rubberCurrentX)
                    y: Math.min(root.rubberStartY, root.rubberCurrentY)
                    width: Math.abs(root.rubberCurrentX - root.rubberStartX)
                    height: Math.abs(root.rubberCurrentY - root.rubberStartY)
                    radius: 4
                    color: Qt.rgba(AppTheme.accent.r, AppTheme.accent.g, AppTheme.accent.b, 0.14)
                    border.color: AppTheme.accent
                    border.width: 1
                }

                delegate: Item {
                    id: gridDelegate
                    required property int index
                    required property string name
                    required property string itemUrl
                    required property string localPath
                    required property bool isDir
                    required property var size
                    required property var modified
                    required property string previewRevision
                    required property string suffix
                    required property string mimeType
                    required property string systemIconName
                    required property bool hidden
                    required property string videoInfo
                    required property string gitStatus
                    required property int childCount
                    required property var folderPreviewPaths
                    required property string linkType
                    required property string linkTarget
                    property string dragUrl: itemUrl
                    property var dragUrls: []
                    width: grid.cellWidth
                    height: grid.cellHeight

                    // Expensive ffprobe work is requested only for delegates
                    // that the view actually creates near the viewport.
                    Component.onCompleted: directory.requestVideoMetadata(index)
                    GridView.onReused: directory.requestVideoMetadata(index)
                    Connections {
                        target: directory
                        function onLoadingChanged() {
                            if (!directory.loading)
                                directory.requestVideoMetadata(gridDelegate.index)
                        }
                    }

                    Drag.dragType: Drag.Automatic
                    Drag.source: gridDelegate
                    Drag.supportedActions: Qt.MoveAction | Qt.CopyAction
                    Drag.proposedAction: Qt.MoveAction
                    Drag.mimeData: ({ "text/uri-list": dragUrls.join("\r\n") })

                    Item {
                        id: card
                        anchors.fill: parent
                        objectName: "gridFileCard"
                        opacity: fileOps.clipboardCut && fileOps.isCutUrl(itemUrl) ? 0.46
                            : hidden ? AppTheme.hiddenItemOpacity : 1.0
                        Behavior on opacity { NumberAnimation { duration: 120 } }

                        // No permanent tile/card background: the icon and labels own the space.
                        // A lightweight highlight appears only for selection/hover feedback.
                        Rectangle {
                            objectName: "gridItemHighlight"
                            anchors.fill: parent
                            anchors.leftMargin: 7
                            anchors.rightMargin: 7
                            anchors.topMargin: 3
                            anchors.bottomMargin: 7
                            radius: 12
                            readonly property bool contentHovered: itemMouse.containsMouse
                                                                   && itemMouse.isContentHit(itemMouse.mouseX)
                            visible: root.dropTargetUrl === itemUrl || root.isSelected(itemUrl) || contentHovered
                            color: root.dropTargetUrl === itemUrl ? AppTheme.dropTargetSurface
                                  : root.isSelected(itemUrl) ? AppTheme.accentSoft : AppTheme.surfaceHover
                            border.width: 1
                            border.color: root.dropTargetUrl === itemUrl ? AppTheme.dropTargetColor
                                          : root.isSelected(itemUrl) ? AppTheme.accent : AppTheme.accentBorder
                            opacity: visible ? 1.0 : 0.0
                            Behavior on opacity { NumberAnimation { duration: 90 } }
                            Behavior on color { ColorAnimation { duration: 100 } }
                            Behavior on border.color { ColorAnimation { duration: 100 } }
                        }

                        DropArea {
                            anchors.fill: parent
                            enabled: isDir
                            onEntered: root.dropTargetUrl = itemUrl
                            onExited: root.resetDropTarget(itemUrl)
                            onDropped: function(drop) {
                                root.resetDropTarget(itemUrl)
                                if (drop.source && drop.source.dragUrls && drop.source.dragUrls.length > 0) {
                                    const copyMode = (drop.modifiers & Qt.ControlModifier) !== 0
                                    root.dropUrls(drop.source.dragUrls, itemUrl, copyMode)
                                    drop.acceptProposedAction()
                                    return
                                }
                                if (drop.source && drop.source.dragUrl && drop.source.dragUrl !== itemUrl) {
                                    const copyMode = (drop.modifiers & Qt.ControlModifier) !== 0
                                    root.dropUrl(drop.source.dragUrl, itemUrl, copyMode)
                                    drop.acceptProposedAction()
                                    return
                                }
                                if (root.extractArkDrop(drop, itemUrl)) {
                                    drop.acceptProposedAction()
                                    return
                                }
                                if (root.isCloudUrl(itemUrl)) {
                                    const urls = root.droppedLocalUrls(drop)
                                    if (urls.length > 0) {
                                        root.cloudManagerFor(itemUrl).uploadPaths(urls, itemUrl)
                                        drop.acceptProposedAction()
                                    }
                                    return
                                }
                                const urls = root.droppedLocalUrls(drop)
                                if (urls.length > 0) {
                                    root.dropUrls(urls, itemUrl, true)
                                    drop.acceptProposedAction()
                                }
                            }
                        }

                        ColumnLayout {
                            // The card's selection MouseArea is a sibling of this
                            // layout. Raising only its nested TextField leaves
                            // the card's hand cursor above the rename editor.
                            z: root.inlineRenameUrl === itemUrl ? 1 : 0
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
                                Layout.preferredWidth: Math.min(grid.iconExtent, Math.max(36, grid.cellWidth - 20))
                                Layout.preferredHeight: Math.min(grid.iconExtent, Math.max(36, grid.cellWidth - 20))
                                DropTargetBadge {
                                    anchors { left: parent.left; top: parent.top }
                                    visible: isDir && root.dropTargetUrl === itemUrl
                                }
                                CrispIcon {
                                    objectName: "gridFileIcon"
                                    anchors.fill: parent
                                    source: AppTheme.useSystemIcons
                                            ? AppTheme.systemIconAtSize(root.iconForItem(isDir, suffix, systemIconName, name, itemUrl, mimeType), Math.round(parent.width))
                                            : root.iconForItem(isDir, suffix, systemIconName, name, itemUrl, mimeType)
                                    retainWhileLoading: false
                                    visible: isDir || !gridPreview.displayReady
                                }
                                GitStatusBadge {
                                    anchors { left: parent.left; bottom: parent.bottom }
                                    z: 90
                                    status: gridDelegate.gitStatus
                                    language: root.lang.language
                                }
                                SharedFolderBadge {
                                    // On the folder artwork's lower right corner;
                                    // a link badge takes that corner for links.
                                    anchors.right: parent.right
                                    anchors.rightMargin: parent.width * 0.04
                                    y: linkType.length > 0 ? parent.height * 0.12
                                                           : parent.height * 0.86 - height
                                    z: 90
                                    size: Math.max(18, Math.min(28, parent.width * 0.24))
                                    folder: isDir
                                    path: localPath
                                    language: root.lang.language
                                }
                                DeferredThumbnail {
                                    id: gridPreview
                                    anchors.fill: parent
                                    // Qt already scales sourceSize by the screen's pixel ratio,
                                    // so the item size requests a preview at the exact physical
                                    // size. A larger request was decoded, cached and uploaded at
                                    // up to twice the shown size for every delegate a scroll
                                    // recycled, and needed mipmaps to scale it back down.
                                    sourceSize.width: Math.max(160, Math.ceil(parent.width * 1.75))
                                    sourceSize.height: Math.max(160, Math.ceil(parent.height * 1.75))
                                    candidateSource: !isDir ? root.thumbSource(localPath, suffix, modified, size, previewRevision, mimeType) : ""
                                    paused: root.transferIoBusy
                                    fileIdentity: localPath
                                    fileSuffix: suffix
                                    fileModified: modified
                                    fileSize: size
                                    visible: !isDir && displayReady
                                }

                                Rectangle {
                                    visible: linkType.length > 0
                                    z: 80
                                    anchors.right: parent.right
                                    anchors.bottom: parent.bottom
                                    anchors.rightMargin: 1
                                    anchors.bottomMargin: 1
                                    width: Math.max(38, gridLinkBadgeText.implicitWidth + 12)
                                    height: 20
                                    radius: 7
                                    color: AppTheme.surfaceRaised
                                    border.width: 1
                                    border.color: AppTheme.accent
                                    GText {
                                        id: gridLinkBadgeText
                                        anchors.centerIn: parent
                                        text: root.linkBadgeText(linkType)
                                        baseColor: AppTheme.accent
                                        basePixelSize: 8
                                        baseBold: true
                                        baseLetterSpacing: 0.3
                                    }
                                }

                                Item {
                                    id: folderPreviewScatter
                                    visible: isDir && root.folderPreviewsEnabled && folderPreviewPaths.length > 0
                                    anchors.fill: parent

                                    Repeater {
                                        model: Math.min(4, folderPreviewPaths.length)

                                        delegate: Item {
                                            required property int index
                                            readonly property int previewCount: Math.min(4, folderPreviewPaths.length)
                                            readonly property real cardWidth: folderPreviewScatter.width * (previewCount === 1 ? 0.50 : 0.36)
                                            readonly property real cardHeight: folderPreviewScatter.height * (previewCount === 1 ? 0.44 : 0.31)

                                            width: cardWidth
                                            height: cardHeight
                                            x: {
                                                if (previewCount === 1)
                                                    return folderPreviewScatter.width * 0.22
                                                if (previewCount === 2)
                                                    return index === 0 ? folderPreviewScatter.width * 0.13 : folderPreviewScatter.width * 0.49
                                                if (previewCount === 3) {
                                                    if (index === 0) return folderPreviewScatter.width * 0.10
                                                    if (index === 1) return folderPreviewScatter.width * 0.50
                                                    return folderPreviewScatter.width * 0.29
                                                }
                                                return (index % 2 === 0)
                                                       ? folderPreviewScatter.width * 0.10
                                                       : folderPreviewScatter.width * 0.51
                                            }
                                            y: {
                                                if (previewCount === 1)
                                                    return folderPreviewScatter.height * 0.34
                                                if (previewCount === 2)
                                                    return index === 0 ? folderPreviewScatter.height * 0.34 : folderPreviewScatter.height * 0.43
                                                if (previewCount === 3) {
                                                    if (index === 0) return folderPreviewScatter.height * 0.31
                                                    if (index === 1) return folderPreviewScatter.height * 0.34
                                                    return folderPreviewScatter.height * 0.54
                                                }
                                                return index < 2
                                                       ? folderPreviewScatter.height * (index === 0 ? 0.30 : 0.34)
                                                       : folderPreviewScatter.height * (index === 2 ? 0.55 : 0.51)
                                            }
                                            rotation: {
                                                if (previewCount === 1) return -2
                                                const angles = [-8, 7, 5, -6]
                                                return angles[index]
                                            }
                                            z: index + 2
                                            transformOrigin: Item.Center

                                            // One shader draws the shadow, the rounded mask and the
                                            // aspect crop. Two offscreen layers per card (a blurred
                                            // shadow and a mask) made folder grids CPU-bound to scroll.
                                            DeferredThumbnail {
                                                id: previewImage
                                                anchors.fill: parent
                                                // Software rendering has no shader effects: show
                                                // the plain thumbnail there instead.
                                                visible: GraphicsInfo.api === GraphicsInfo.Software
                                                sourceSize.width: Math.max(192, Math.ceil(width * 2.4))
                                                sourceSize.height: Math.max(192, Math.ceil(height * 2.4))
                                                candidateSource: root.folderPreviewSource(folderPreviewPaths[index])
                                                paused: root.transferIoBusy
                                                fileIdentity: folderPreviewPaths[index]
                                                fillMode: Image.PreserveAspectCrop
                                                smooth: true
                                                mipmap: true
                                            }

                                            ShaderEffect {
                                                readonly property real padding: 12
                                                visible: GraphicsInfo.api !== GraphicsInfo.Software
                                                x: -padding
                                                y: -padding
                                                width: parent.width + padding * 2
                                                height: parent.height + padding * 2
                                                property var source: previewImage
                                                property size itemSize: Qt.size(width, height)
                                                property size cardSize: Qt.size(parent.width, parent.height)
                                                property size sourceImageSize: Qt.size(previewImage.implicitWidth, previewImage.implicitHeight)
                                                property real cornerRadius: Math.max(4, Math.min(parent.width, parent.height) * 0.12)
                                                property real shadowOffset: 3
                                                property real shadowSoftness: 6
                                                property real shadowAlpha: 0.12
                                                property real hasImage: previewImage.status === Image.Ready ? 1 : 0
                                                fragmentShader: "qrc:/qt/qml/Lurviko/App/qml/shaders/roundedthumb.frag.qsb"
                                            }
                                        }
                                    }
                                }
                            }

                            Item {
                                Layout.fillWidth: true
                                Layout.leftMargin: 10
                                Layout.rightMargin: 10
                                Layout.preferredHeight: root.inlineRenameUrl === itemUrl ? 26 : Math.max(22, gridNameLabel.implicitHeight)

                                GText {
                                    id: gridNameLabel
                                    objectName: "gridFileName"
                                    typographyRole: "body"
                                    anchors.fill: parent
                                    visible: root.inlineRenameUrl !== itemUrl
                                    text: name
                                    horizontalAlignment: Text.AlignHCenter
                                    verticalAlignment: Text.AlignVCenter
                                    wrapMode: Text.Wrap
                                    maximumLineCount: AppTheme.fileTitleLines
                                    elide: Text.ElideRight
                                    baseColor: AppTheme.text
                                    basePixelSize: grid.itemNameFontPixels
                                    baseBold: isDir
                                }

                                GTextField {
                                    id: gridRenameInput
                                    objectName: "gridRenameInput"
                                    keepArrowKeys: true
                                    anchors.fill: parent
                                    visible: root.inlineRenameUrl === itemUrl
                                    z: 20
                                    selectByMouse: true
                                    HoverHandler { cursorShape: Qt.IBeamCursor }
                                    MouseArea {
                                        anchors.fill: parent
                                        z: 1000
                                        acceptedButtons: Qt.NoButton
                                        hoverEnabled: true
                                        cursorShape: Qt.IBeamCursor
                                    }
                                    // Centred text that overflows scrolls out of view while deleting.
                                    horizontalAlignment: contentWidth > width - leftPadding - rightPadding
                                                         ? TextInput.AlignLeft : TextInput.AlignHCenter
                                    basePixelSize: grid.itemNameFontPixels
                                    leftPadding: 7
                                    rightPadding: 7
                                    topPadding: 1
                                    bottomPadding: 1
                                    onVisibleChanged: {
                                        if (visible)
                                            Qt.callLater(function() {
                                                root.prepareInlineRenameEditor(gridRenameInput, name, isDir)
                                            })
                                    }
                                    Component.onCompleted: {
                                        if (visible)
                                            Qt.callLater(function() {
                                                root.prepareInlineRenameEditor(gridRenameInput, name, isDir)
                                            })
                                    }
                                    onAccepted: root.commitInlineRename(itemUrl, text)
                                    onActiveFocusChanged: {
                                        if (!activeFocus && visible)
                                            Qt.callLater(function() {
                                                if (root.inlineRenameUrl === itemUrl)
                                                    root.commitInlineRename(itemUrl, gridRenameInput.text)
                                            })
                                    }
                                    Keys.onPressed: function(event) {
                                        if (event.key === Qt.Key_Escape) {
                                            root.cancelInlineRename()
                                            event.accepted = true
                                        }
                                    }
                                    Keys.onTabPressed: function(event) {
                                        root.commitInlineRenameAndAdvance(itemUrl, text, false)
                                        event.accepted = true
                                    }
                                    Keys.onBacktabPressed: function(event) {
                                        root.commitInlineRenameAndAdvance(itemUrl, text, true)
                                        event.accepted = true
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
                                Layout.leftMargin: 10
                                Layout.rightMargin: 10
                                text: directory.searchActive
                                      ? root.searchParentLabel(itemUrl, localPath)
                                      : (isDir ? root.folderItemCountText(childCount)
                                               : directory.formatBytes(size)
                                                 + (videoInfo.length ? " · " + videoInfo : ""))
                                horizontalAlignment: Text.AlignHCenter
                                wrapMode: Text.Wrap
                                maximumLineCount: AppTheme.fileSubtitleLines
                                elide: Text.ElideRight
                                baseColor: AppTheme.textFaint
                                basePixelSize: 10
                            }
                        }

                        MouseArea {
                            id: itemMouse
                            anchors.fill: parent
                            enabled: !renameDialog.visible && root.inlineRenameUrl !== itemUrl
                            hoverEnabled: true
                            acceptedButtons: Qt.LeftButton | Qt.RightButton | Qt.MiddleButton
                            cursorShape: isContentHit(mouseX) ? Qt.PointingHandCursor : Qt.ArrowCursor
                            property bool backgroundGesture: false
                            property bool preserveSelectionOnPress: false
                            property bool dragStartedFromSelection: false

                            function isContentHit(mouseX) {
                                const hitWidth = Math.min(grid.cellWidth - 10, Math.max(84, grid.iconExtent + 42))
                                const leftEdge = (grid.cellWidth - hitWidth) / 2
                                return mouseX >= leftEdge && mouseX <= leftEdge + hitWidth
                            }

                            onPressed: function(mouse) {
                                if (mouse.button === Qt.MiddleButton) {
                                    if (isDir)
                                        root.requestNewTab(itemUrl)
                                    mouse.accepted = true
                                    return
                                }

                                // The grid cell itself fills the complete column, but only the
                                // centered icon/label area is an item hit target.  Clicking its
                                // side padding behaves like real directory background: a simple
                                // click clears Ctrl+A selection, while dragging still starts the
                                // normal rubber-band selection.
                                if ((mouse.button === Qt.LeftButton || mouse.button === Qt.RightButton)
                                        && !isContentHit(mouse.x)) {
                                    if (mouse.button === Qt.RightButton) {
                                        root.openBackgroundContextAt(itemMouse, mouse)
                                        return
                                    }
                                    backgroundGesture = true
                                    const p = itemMouse.mapToItem(grid.contentItem, mouse.x, mouse.y)
                                    root.beginRubberSelection("grid", p.x, p.y, mouse.modifiers)
                                    mouse.accepted = true
                                    return
                                }

                                backgroundGesture = false
                                preserveSelectionOnPress = false
                                dragStartedFromSelection = false
                                if (mouse.button === Qt.RightButton) {
                                    if (!root.isSelected(itemUrl))
                                        root.selectIndex(index, Qt.NoModifier)
                                    else
                                        root.setPrimaryFromItem(directory.itemAt(index), index)
                                    root.openItemContextAt(itemMouse, mouse)
                                    return
                                }
                                const plainLeftPress = mouse.button === Qt.LeftButton
                                                       && (mouse.modifiers & (Qt.ControlModifier | Qt.ShiftModifier)) === 0
                                preserveSelectionOnPress = plainLeftPress && root.selectedCount > 1 && root.isSelected(itemUrl)
                                if (preserveSelectionOnPress)
                                    root.setPrimaryFromItem(directory.itemAt(index), index)
                                else
                                    root.selectItem(itemUrl, localPath, name, isDir, size, modified, mimeType, suffix, systemIconName, index, mouse.modifiers)
                            }
                            onPositionChanged: function(mouse) {
                                if (backgroundGesture && root.rubberSelecting && (mouse.buttons & Qt.LeftButton)) {
                                    const p = itemMouse.mapToItem(grid.contentItem, mouse.x, mouse.y)
                                    root.updateRubberSelection(p.x, p.y)
                                }
                            }
                            onReleased: function(mouse) {
                                if (preserveSelectionOnPress && mouse.button === Qt.LeftButton) {
                                    if (!dragStartedFromSelection)
                                        root.selectIndex(index, Qt.NoModifier)
                                    preserveSelectionOnPress = false
                                    dragStartedFromSelection = false
                                }
                                if (backgroundGesture && mouse.button === Qt.LeftButton) {
                                    const p = itemMouse.mapToItem(grid.contentItem, mouse.x, mouse.y)
                                    root.updateRubberSelection(p.x, p.y)
                                    root.finishRubberSelection("grid")
                                    backgroundGesture = false
                                    mouse.accepted = true
                                }
                            }
                            onCanceled: {
                                backgroundGesture = false
                                if (root.rubberSelecting && root.rubberView === "grid")
                                    root.cancelRubberSelection()
                            }
                            onClicked: function(mouse) {
                                if (!AppTheme.singleClickOpen || mouse.button !== Qt.LeftButton
                                        || (mouse.modifiers & (Qt.ControlModifier | Qt.ShiftModifier)) !== 0
                                        || !isContentHit(mouse.x))
                                    return
                                root.openItem(itemUrl, isDir, name, mimeType)
                            }
                            onDoubleClicked: function(mouse) {
                                if (!AppTheme.singleClickOpen && mouse.button === Qt.LeftButton && isContentHit(mouse.x))
                                    root.openItem(itemUrl, isDir, name, mimeType)
                            }
                        }

                        DragPreview {
                            id: gridDragPreview
                            parent: root
                            x: -10000
                            y: -10000
                            itemCount: gridDelegate.dragUrls.length
                            primaryName: gridDelegate.name
                            turkish: lang.language === "tr"
                            entries: []
                        }

                        DragHandler {
                            id: dragHandler
                            target: null
                            enabled: !renameDialog.visible && root.inlineRenameUrl !== itemUrl
                            acceptedButtons: Qt.LeftButton
                            onActiveChanged: {
                                if (active) {
                                    if (itemMouse.preserveSelectionOnPress)
                                        itemMouse.dragStartedFromSelection = true
                                    gridDelegate.dragUrls = root.dragUrlsFor(gridDelegate.itemUrl)
                                    gridDragPreview.itemCount = gridDelegate.dragUrls.length
                                    gridDragPreview.primaryName = gridDelegate.name
                                    gridDragPreview.entries = root.dragPreviewEntries(gridDelegate.itemUrl, gridDelegate.dragUrls)
                                    gridDragPreview.visible = true
                                    gridDragPreview.grabToImage(function(result) {
                                        if (!dragHandler.active) {
                                            gridDragPreview.visible = false
                                            return
                                        }
                                        gridDelegate.Drag.imageSource = result.url
                                        gridDelegate.Drag.hotSpot = Qt.point(28, 28)
                                        gridDelegate.Drag.active = true
                                        gridDragPreview.visible = false
                                    })
                                } else {
                                    gridDelegate.Drag.active = false
                                    gridDelegate.dragUrls = []
                                    gridDragPreview.entries = []
                                    gridDragPreview.visible = false
                                }
                            }
                        }
                    }
                    }
                }

                Timer { id: gridScrollActivity; interval: 850 }

                ScrollBar {
                    id: gridScrollBar
                    anchors.top: parent.top
                    anchors.bottom: parent.bottom
                    anchors.right: parent.right
                    width: 10
                    orientation: Qt.Vertical
                    size: grid.visibleArea.heightRatio
                    visible: size < 0.999
                    active: visible && (pressed || hovered || grid.moving || grid.flicking
                                        || gridScrollActivity.running)
                    policy: ScrollBar.AsNeeded
                    onPressedChanged: if (pressed) wheelScrollAnimation.stop()
                    onPositionChanged: {
                        if (pressed)
                            grid.contentY = grid.originY + position * Math.max(0, grid.contentHeight - grid.height)
                    }
                    contentItem: Rectangle {
                        implicitWidth: 6
                        radius: 3
                        color: gridScrollBar.pressed ? AppTheme.accent : AppTheme.textMuted
                        opacity: gridScrollBar.active ? 0.82 : 0.0
                        Behavior on opacity { NumberAnimation { duration: 180 } }
                    }
                    background: Item {}
                }
                Binding {
                    target: gridScrollBar
                    property: "position"
                    value: grid.visibleArea.yPosition
                    when: !gridScrollBar.pressed
                    restoreMode: Binding.RestoreBinding
                }
            }

            Item {
                id: listPage

                ListView {
                    id: listView
                    objectName: "fileListView"
                    anchors.fill: parent
                    reuseItems: !listRowGuard.rowsChanging
                    RowRecycleGuard { id: listRowGuard; view: listView }
                    cacheBuffer: Math.max(120, Math.min(height * 0.35, 320))
                    anchors.rightMargin: 14
                    clip: true
                    model: root.visible && !root.isCategoryLocation && !root.columnsMode && !root.gridMode ? directory : null
                    spacing: 5
                    boundsBehavior: Flickable.StopAtBounds
                    onContentYChanged: { root.scheduleTabScrollSnapshot(); root.refreshArchiveDropTarget() }

                    WheelHandler {
                        target: null
                        blocking: true
                        acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
                        acceptedModifiers: Qt.ControlModifier
                        onWheel: function(event) {
                            const dy = event.angleDelta.y !== 0 ? event.angleDelta.y : event.pixelDelta.y
                            if (dy !== 0)
                                root.adjustIconSize(dy > 0 ? 8 : -8)
                            event.accepted = true
                        }
                    }

                    WheelHandler {
                        target: null
                        blocking: true
                        acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
                        acceptedModifiers: Qt.NoModifier
                        onWheel: function(event) {
                            const rowExtent = Math.max(44, Math.round(48 + (root.activeIconSize - 118) * 0.13))
                            root.scrollViewFromWheel(listView, event, rowExtent, listScrollActivity)
                            event.accepted = true
                        }
                    }

                MouseArea {
                    id: listBackgroundMouse
                    objectName: "listBackgroundMouse"
                    parent: listView.contentItem
                    width: listView.width
                    height: Math.max(listView.height, listView.contentHeight)
                    z: -10
                    acceptedButtons: Qt.LeftButton | Qt.RightButton
                    preventStealing: true
                    onEnabledChanged: if (!enabled && root.rubberView === "list") root.cancelRubberSelection()
                    onVisibleChanged: if (!visible && root.rubberView === "list") root.cancelRubberSelection()
                    onPressed: function(mouse) {
                        if (mouse.button === Qt.RightButton) {
                            root.openBackgroundContextAt(listBackgroundMouse, mouse)
                            return
                        }
                        root.beginRubberSelection("list", mouse.x, mouse.y, mouse.modifiers)
                    }
                    onPositionChanged: function(mouse) {
                        if (root.rubberSelecting && (mouse.buttons & Qt.LeftButton))
                            root.updateRubberSelection(mouse.x, mouse.y)
                    }
                    onReleased: function(mouse) {
                        if (mouse.button === Qt.LeftButton)
                            root.finishRubberSelection("list")
                    }
                    onCanceled: if (root.rubberView === "list") root.cancelRubberSelection()
                }

                Rectangle {
                    parent: listView.contentItem
                    visible: root.rubberSelecting && root.rubberView === "list"
                    z: 1000
                    x: Math.min(root.rubberStartX, root.rubberCurrentX)
                    y: Math.min(root.rubberStartY, root.rubberCurrentY)
                    width: Math.abs(root.rubberCurrentX - root.rubberStartX)
                    height: Math.abs(root.rubberCurrentY - root.rubberStartY)
                    radius: 4
                    color: Qt.rgba(AppTheme.accent.r, AppTheme.accent.g, AppTheme.accent.b, 0.14)
                    border.color: AppTheme.accent
                    border.width: 1
                }

                delegate: Item {
                    id: listDelegate
                    required property int index
                    required property string name
                    required property string itemUrl
                    required property string localPath
                    required property bool isDir
                    required property var size
                    required property var modified
                    required property string previewRevision
                    required property string suffix
                    required property string mimeType
                    required property string systemIconName
                    required property bool hidden
                    required property string videoInfo
                    required property string gitStatus
                    required property int childCount
                    required property var folderPreviewPaths
                    required property string linkType
                    required property string linkTarget
                    property string dragUrl: itemUrl
                    property var dragUrls: []
                    // Keep a small real background strip on the right even when every
                    // visible row is occupied. This gives the mouse an always-available place
                    // to clear a full selection or open the directory context menu.
                    width: Math.max(0, listView.width - 26)
                    height: (AppTheme.useSystemIcons ? Math.max(42, root.activeIconSize + 20) : Math.round(48 + (root.activeIconSize - 118) * 0.13))
                            + AppTheme.fileLabelExtraHeight(13, 10)

                    Component.onCompleted: directory.requestVideoMetadata(index)
                    ListView.onReused: directory.requestVideoMetadata(index)
                    Connections {
                        target: directory
                        function onLoadingChanged() {
                            if (!directory.loading)
                                directory.requestVideoMetadata(listDelegate.index)
                        }
                    }

                    Drag.dragType: Drag.Automatic
                    Drag.source: listDelegate
                    Drag.supportedActions: Qt.MoveAction | Qt.CopyAction
                    Drag.proposedAction: Qt.MoveAction
                    Drag.mimeData: ({ "text/uri-list": dragUrls.join("\r\n") })

                    Rectangle {
                        id: rowCard
                        anchors.fill: parent
                        objectName: "listFileCard"
                        opacity: fileOps.clipboardCut && fileOps.isCutUrl(itemUrl) ? 0.46
                            : hidden ? AppTheme.hiddenItemOpacity : 1.0
                        Behavior on opacity { NumberAnimation { duration: 120 } }
                        radius: 12
                        color: root.dropTargetUrl === itemUrl ? AppTheme.dropTargetSurface
                              : root.isSelected(itemUrl) ? AppTheme.accentSoft
                              : (listMouse.containsMouse ? AppTheme.surfaceHover : AppTheme.surface)
                        border.color: root.dropTargetUrl === itemUrl ? AppTheme.dropTargetColor
                                    : root.isSelected(itemUrl) ? AppTheme.accent
                                    : (listMouse.containsMouse ? AppTheme.accentBorder : AppTheme.border)
                        Behavior on color { ColorAnimation { duration: 100 } }
                        Behavior on border.color { ColorAnimation { duration: 100 } }

                        DropArea {
                            anchors.fill: parent
                            enabled: isDir
                            onEntered: root.dropTargetUrl = itemUrl
                            onExited: root.resetDropTarget(itemUrl)
                            onDropped: function(drop) {
                                root.resetDropTarget(itemUrl)
                                if (drop.source && drop.source.dragUrls && drop.source.dragUrls.length > 0) {
                                    const copyMode = (drop.modifiers & Qt.ControlModifier) !== 0
                                    root.dropUrls(drop.source.dragUrls, itemUrl, copyMode)
                                    drop.acceptProposedAction()
                                    return
                                }
                                if (drop.source && drop.source.dragUrl && drop.source.dragUrl !== itemUrl) {
                                    const copyMode = (drop.modifiers & Qt.ControlModifier) !== 0
                                    root.dropUrl(drop.source.dragUrl, itemUrl, copyMode)
                                    drop.acceptProposedAction()
                                    return
                                }
                                if (root.extractArkDrop(drop, itemUrl)) {
                                    drop.acceptProposedAction()
                                    return
                                }
                                if (root.isCloudUrl(itemUrl)) {
                                    const urls = root.droppedLocalUrls(drop)
                                    if (urls.length > 0) {
                                        root.cloudManagerFor(itemUrl).uploadPaths(urls, itemUrl)
                                        drop.acceptProposedAction()
                                    }
                                    return
                                }
                                const urls = root.droppedLocalUrls(drop)
                                if (urls.length > 0) {
                                    root.dropUrls(urls, itemUrl, true)
                                    drop.acceptProposedAction()
                                }
                            }
                        }

                        RowLayout {
                            z: root.inlineRenameUrl === itemUrl ? 1 : 0
                            anchors.fill: parent
                            anchors.margins: 10
                            spacing: 12
                            Item {
                                width: AppTheme.useSystemIcons
                                       ? Math.min(256, root.activeIconSize)
                                       : Math.max(24, Math.min(38, root.activeIconSize * 0.18))
                                height: width
                                DropTargetBadge {
                                    anchors { left: parent.left; top: parent.top }
                                    visible: isDir && root.dropTargetUrl === itemUrl
                                }
                                CrispIcon {
                                    objectName: "listFileIcon"
                                    anchors.fill: parent
                                    source: AppTheme.useSystemIcons
                                            ? AppTheme.systemIconAtSize(root.iconForItem(isDir, suffix, systemIconName, name, itemUrl, mimeType), Math.round(parent.width))
                                            : root.iconForItem(isDir, suffix, systemIconName, name, itemUrl, mimeType)
                                    retainWhileLoading: false
                                    visible: !listPreview.displayReady
                                }
                                GitStatusBadge {
                                    anchors { right: parent.right; bottom: parent.bottom }
                                    z: 90
                                    status: gitStatus
                                    language: root.lang.language
                                }
                                SharedFolderBadge {
                                    anchors { left: parent.left; bottom: parent.bottom; leftMargin: -3; bottomMargin: -3 }
                                    z: 90
                                    size: 16
                                    folder: isDir
                                    path: localPath
                                    language: root.lang.language
                                }
                                DeferredThumbnail {
                                    id: listPreview
                                    anchors.fill: parent
                                    candidateSource: !isDir ? root.thumbSource(localPath, suffix, modified, size, previewRevision, mimeType) : ""
                                    paused: root.transferIoBusy
                                    fileIdentity: localPath
                                    fileSuffix: suffix
                                    fileModified: modified
                                    fileSize: size
                                    visible: displayReady
                                    sourceSize.width: 96
                                    sourceSize.height: 96
                                }
                            }
                            Rectangle {
                                visible: linkType.length > 0
                                Layout.preferredWidth: visible ? Math.max(48, listLinkBadgeText.implicitWidth + 14) : 0
                                Layout.preferredHeight: 22
                                Layout.alignment: Qt.AlignVCenter
                                radius: 7
                                color: AppTheme.surfaceRaised
                                border.width: 1
                                border.color: AppTheme.accent
                                GText {
                                    id: listLinkBadgeText
                                    anchors.centerIn: parent
                                    text: root.linkBadgeText(linkType)
                                    baseColor: AppTheme.accent
                                    basePixelSize: 8
                                    baseBold: true
                                }
                            }
                            Item {
                                Layout.fillWidth: true
                                Layout.fillHeight: true
                                GText {
                                    objectName: "listFileName"
                                    typographyRole: "body"
                                    anchors.fill: parent
                                    visible: root.inlineRenameUrl !== itemUrl
                                    text: name
                                    baseColor: AppTheme.text
                                    basePixelSize: 13
                                    baseBold: isDir
                                    wrapMode: Text.Wrap
                                    maximumLineCount: AppTheme.fileTitleLines
                                    elide: Text.ElideRight
                                    verticalAlignment: Text.AlignVCenter
                                }
                                GTextField {
                                    id: listRenameInput
                                    objectName: "listRenameInput"
                                    keepArrowKeys: true
                                    anchors.left: parent.left
                                    anchors.right: parent.right
                                    anchors.verticalCenter: parent.verticalCenter
                                    height: 32
                                    visible: root.inlineRenameUrl === itemUrl
                                    z: 20
                                    selectByMouse: true
                                    HoverHandler { cursorShape: Qt.IBeamCursor }
                                    MouseArea {
                                        anchors.fill: parent
                                        z: 1000
                                        acceptedButtons: Qt.NoButton
                                        hoverEnabled: true
                                        cursorShape: Qt.IBeamCursor
                                    }
                                    basePixelSize: 13
                                    leftPadding: 8
                                    rightPadding: 8
                                    topPadding: 3
                                    bottomPadding: 3
                                    onVisibleChanged: {
                                        if (visible)
                                            Qt.callLater(function() {
                                                root.prepareInlineRenameEditor(listRenameInput, name, isDir)
                                            })
                                    }
                                    Component.onCompleted: {
                                        if (visible)
                                            Qt.callLater(function() {
                                                root.prepareInlineRenameEditor(listRenameInput, name, isDir)
                                            })
                                    }
                                    onAccepted: root.commitInlineRename(itemUrl, text)
                                    onActiveFocusChanged: {
                                        if (!activeFocus && visible)
                                            Qt.callLater(function() {
                                                if (root.inlineRenameUrl === itemUrl)
                                                    root.commitInlineRename(itemUrl, listRenameInput.text)
                                            })
                                    }
                                    Keys.onPressed: function(event) {
                                        if (event.key === Qt.Key_Escape) {
                                            root.cancelInlineRename()
                                            event.accepted = true
                                        }
                                    }
                                    Keys.onTabPressed: function(event) {
                                        root.commitInlineRenameAndAdvance(itemUrl, text, false)
                                        event.accepted = true
                                    }
                                    Keys.onBacktabPressed: function(event) {
                                        root.commitInlineRenameAndAdvance(itemUrl, text, true)
                                        event.accepted = true
                                    }
                                    background: Rectangle {
                                        radius: 8
                                        color: AppTheme.surface
                                        border.width: 2
                                        border.color: AppTheme.accent
                                    }
                                }
                            }
                            GText {
                                text: directory.searchActive ? root.searchParentLabel(itemUrl, localPath) : (isDir ? root.folderItemCountText(childCount) : suffix.toUpperCase())
                                baseColor: AppTheme.textMuted
                                basePixelSize: 10
                                Layout.preferredWidth: directory.searchActive ? 250 : 75
                                wrapMode: Text.Wrap
                                maximumLineCount: AppTheme.fileSubtitleLines
                                elide: Text.ElideRight
                                horizontalAlignment: Text.AlignRight
                            }
                            GText {
                                visible: !directory.searchActive
                                text: isDir ? "—" : directory.formatBytes(size)
                                      + (videoInfo.length ? " · " + videoInfo : "")
                                baseColor: AppTheme.textMuted
                                basePixelSize: 10
                                Layout.preferredWidth: visible ? (videoInfo.length ? 210 : 85) : 0
                                wrapMode: Text.Wrap
                                maximumLineCount: AppTheme.fileSubtitleLines
                                elide: Text.ElideRight
                                horizontalAlignment: Text.AlignRight
                            }
                        }

                        MouseArea {
                            id: listMouse
                            anchors.fill: parent
                            enabled: !renameDialog.visible && root.inlineRenameUrl !== itemUrl
                            hoverEnabled: true
                            acceptedButtons: Qt.LeftButton | Qt.RightButton | Qt.MiddleButton
                            cursorShape: Qt.PointingHandCursor
                            property bool preserveSelectionOnPress: false
                            property bool dragStartedFromSelection: false
                            onPressed: function(mouse) {
                                if (mouse.button === Qt.MiddleButton) {
                                    if (isDir)
                                        root.requestNewTab(itemUrl)
                                    mouse.accepted = true
                                    return
                                }
                                preserveSelectionOnPress = false
                                dragStartedFromSelection = false
                                if (mouse.button === Qt.RightButton) {
                                    if (!root.isSelected(itemUrl))
                                        root.selectIndex(index, Qt.NoModifier)
                                    else
                                        root.setPrimaryFromItem(directory.itemAt(index), index)
                                    root.openItemContextAt(listMouse, mouse)
                                    return
                                }
                                const plainLeftPress = mouse.button === Qt.LeftButton
                                                       && (mouse.modifiers & (Qt.ControlModifier | Qt.ShiftModifier)) === 0
                                preserveSelectionOnPress = plainLeftPress && root.selectedCount > 1 && root.isSelected(itemUrl)
                                if (preserveSelectionOnPress)
                                    root.setPrimaryFromItem(directory.itemAt(index), index)
                                else
                                    root.selectItem(itemUrl, localPath, name, isDir, size, modified, mimeType, suffix, systemIconName, index, mouse.modifiers)
                            }
                            onReleased: function(mouse) {
                                if (preserveSelectionOnPress && mouse.button === Qt.LeftButton) {
                                    if (!dragStartedFromSelection)
                                        root.selectIndex(index, Qt.NoModifier)
                                    preserveSelectionOnPress = false
                                    dragStartedFromSelection = false
                                }
                            }
                            onClicked: function(mouse) {
                                if (!AppTheme.singleClickOpen || mouse.button !== Qt.LeftButton
                                        || (mouse.modifiers & (Qt.ControlModifier | Qt.ShiftModifier)) !== 0)
                                    return
                                root.openItem(itemUrl, isDir, name, mimeType)
                            }
                            onDoubleClicked: function(mouse) {
                                if (!AppTheme.singleClickOpen && mouse.button === Qt.LeftButton)
                                    root.openItem(itemUrl, isDir, name, mimeType)
                            }
                        }

                        DragPreview {
                            id: listDragPreview
                            parent: root
                            x: -10000
                            y: -10000
                            itemCount: listDelegate.dragUrls.length
                            primaryName: listDelegate.name
                            turkish: lang.language === "tr"
                            entries: []
                        }

                        DragHandler {
                            id: listDrag
                            target: null
                            enabled: !renameDialog.visible && root.inlineRenameUrl !== itemUrl
                            acceptedButtons: Qt.LeftButton
                            onActiveChanged: {
                                if (active) {
                                    if (listMouse.preserveSelectionOnPress)
                                        listMouse.dragStartedFromSelection = true
                                    listDelegate.dragUrls = root.dragUrlsFor(listDelegate.itemUrl)
                                    listDragPreview.itemCount = listDelegate.dragUrls.length
                                    listDragPreview.primaryName = listDelegate.name
                                    listDragPreview.entries = root.dragPreviewEntries(listDelegate.itemUrl, listDelegate.dragUrls)
                                    listDragPreview.visible = true
                                    listDragPreview.grabToImage(function(result) {
                                        if (!listDrag.active) {
                                            listDragPreview.visible = false
                                            return
                                        }
                                        listDelegate.Drag.imageSource = result.url
                                        listDelegate.Drag.hotSpot = Qt.point(28, 28)
                                        listDelegate.Drag.active = true
                                        listDragPreview.visible = false
                                    })
                                } else {
                                    listDelegate.Drag.active = false
                                    listDelegate.dragUrls = []
                                    listDragPreview.entries = []
                                    listDragPreview.visible = false
                                }
                            }
                        }
                    }
                    }
                }

                Timer { id: listScrollActivity; interval: 850 }

                ScrollBar {
                    id: listScrollBar
                    anchors.top: parent.top
                    anchors.bottom: parent.bottom
                    anchors.right: parent.right
                    width: 10
                    orientation: Qt.Vertical
                    size: listView.visibleArea.heightRatio
                    visible: size < 0.999
                    active: visible && (pressed || hovered || listView.moving || listView.flicking
                                        || listScrollActivity.running)
                    policy: ScrollBar.AsNeeded
                    onPressedChanged: if (pressed) wheelScrollAnimation.stop()
                    onPositionChanged: {
                        if (pressed)
                            listView.contentY = listView.originY + position * Math.max(0, listView.contentHeight - listView.height)
                    }
                    contentItem: Rectangle {
                        implicitWidth: 6
                        radius: 3
                        color: listScrollBar.pressed ? AppTheme.accent : AppTheme.textMuted
                        opacity: listScrollBar.active ? 0.82 : 0.0
                        Behavior on opacity { NumberAnimation { duration: 180 } }
                    }
                    background: Item {}
                }
                Binding {
                    target: listScrollBar
                    property: "position"
                    value: listView.visibleArea.yPosition
                    when: !listScrollBar.pressed
                    restoreMode: Binding.RestoreBinding
                }
            }

            Item {
                id: mediaGalleryPage

                Loader {
                    id: mediaGalleryLoader
                    anchors.fill: parent
                    active: root.visible && root.mediaGalleryCategory
                    sourceComponent: Component {
                        ColumnLayout {
                            function openSettings() { mediaGalleryView.openSettings() }
                            function prepareForResize() {
                                if (!root.dlnaViewActive)
                                    mediaGalleryView.prepareForResize()
                            }
                            function beginResizeGesture() {
                                if (!root.dlnaViewActive)
                                    mediaGalleryView.beginResizeGesture()
                            }
                            function endResizeGesture() {
                                if (!root.dlnaViewActive)
                                    mediaGalleryView.endResizeGesture()
                            }
                            anchors.fill: parent
                            spacing: 12

                            Rectangle {
                                id: mediaSourceHeader
                                Layout.fillWidth: true
                                Layout.preferredHeight: 56
                                // Match Music: the category title belongs to the workspace,
                                // not to a second rounded panel inside it.
                                radius: 0
                                color: "transparent"
                                border.width: 0

                                RowLayout {
                                    anchors.fill: parent
                                    anchors.leftMargin: 14
                                    anchors.rightMargin: 14
                                    spacing: 12

                                    Rectangle {
                                        Layout.preferredWidth: 42
                                        Layout.preferredHeight: 42
                                        radius: 12
                                        color: AppTheme.accentSoft
                                        border.color: AppTheme.accentBorder
                                        CrispIcon {
                                            anchors.centerIn: parent
                                            width: Math.round(Math.min(29, 23 * root.categoryTextScale))
                                            height: width
                                            source: root.categoryKey === "videos"
                                                    ? AppTheme.customIcon("video.svg")
                                                    : AppTheme.customIcon("image.svg")
                                        }
                                    }

                                    ColumnLayout {
                                        Layout.fillWidth: true
                                        Layout.minimumWidth: 90
                                        Layout.alignment: Qt.AlignLeft | Qt.AlignVCenter
                                        spacing: 2
                                        GText {
                                            Layout.fillWidth: true
                                            horizontalAlignment: Text.AlignLeft
                                            text: root.categoryKey === "videos" && root.dlnaViewActive
                                                  ? (dlnaMedia.selectedServerName.length
                                                     ? dlnaMedia.selectedServerName
                                                     : (lang.language === "tr" ? "DLNA medya sunucusu" : "DLNA media server"))
                                                  : (root.contentIndexModel
                                                     ? root.contentIndexModel.titleForCategory(root.categoryKey, lang.language)
                                                     : root.categoryKey)
                                            baseColor: AppTheme.text
                                            basePixelSize: Math.round(16 * root.categoryTextScale)
                                            baseFontWeight: Font.DemiBold
                                            elide: Text.ElideRight
                                        }
                                        GText {
                                            Layout.fillWidth: true
                                            horizontalAlignment: Text.AlignLeft
                                            text: root.categoryKey === "videos" && root.dlnaViewActive
                                                  ? (dlnaMedia.selectedServerId
                                                     ? ((dlnaMedia.selectedProvider || "DLNA") + " · "
                                                        + (lang.language === "tr" ? "yerel ağ medya kataloğu" : "local network media catalog"))
                                                     : (dlnaMedia.discovering
                                                        ? (lang.language === "tr" ? "Sunucular aranıyor…" : "Searching for servers…")
                                                        : (lang.language === "tr" ? "GiG, Jellyfin veya Emby seç" : "Choose GiG, Jellyfin, or Emby")))
                                                  : (root.galleryFilesForView().length + " "
                                                     + (lang.language === "tr" ? "medya öğesi" : "media items"))
                                            baseColor: AppTheme.textMuted
                                            basePixelSize: Math.round(9 * root.categoryTextScale)
                                            elide: Text.ElideRight
                                        }
                                    }

                                    Rectangle {
                                        visible: root.categoryKey === "videos"
                                        Layout.preferredWidth: Math.min(250, Math.max(210, mediaSourceHeader.width * 0.20))
                                        Layout.preferredHeight: 40
                                        radius: 12
                                        color: AppTheme.surfaceRaised
                                        border.color: AppTheme.border

                                        RowLayout {
                                            anchors.fill: parent
                                            anchors.margins: 3
                                            spacing: 3

                                            GToolButton {
                                                id: localMediaTab
                                                Layout.fillWidth: true
                                                Layout.fillHeight: true
                                                onClicked: root.selectVideoSource(false, false)
                                                background: Rectangle {
                                                    radius: 9
                                                    color: !root.dlnaViewActive
                                                           ? AppTheme.accentSoft
                                                           : (localMediaTab.hovered ? AppTheme.surfaceHover : "transparent")
                                                    border.width: !root.dlnaViewActive ? 1 : 0
                                                    border.color: AppTheme.accentBorder
                                                }
                                                contentItem: GText {
        typographyRole: "menu"
                                                    text: lang.language === "tr" ? "Bu Bilgisayar" : "This Computer"
                                                    baseColor: !root.dlnaViewActive ? AppTheme.accent : AppTheme.text
                                                    basePixelSize: 10
                                                    baseFontWeight: !root.dlnaViewActive ? Font.DemiBold : Font.Medium
                                                    horizontalAlignment: Text.AlignHCenter
                                                    verticalAlignment: Text.AlignVCenter
                                                }
                                            }

                                            GToolButton {
                                                id: dlnaMediaTab
                                                Layout.fillWidth: true
                                                Layout.fillHeight: true
                                                onClicked: {
                                                    root.selectVideoSource(true, false)
                                                }
                                                background: Rectangle {
                                                    radius: 9
                                                    color: root.dlnaViewActive
                                                           ? AppTheme.accentSoft
                                                           : (dlnaMediaTab.hovered ? AppTheme.surfaceHover : "transparent")
                                                    border.width: root.dlnaViewActive ? 1 : 0
                                                    border.color: AppTheme.accentBorder
                                                }
                                                contentItem: Column {
                                                    spacing: 0
                                                    GText {
                                                        width: parent.width
                                                        text: dlnaMedia.selectedServerName.length
                                                              ? dlnaMedia.selectedServerName
                                                              : (lang.language === "tr" ? "Medya Sunucusu" : "Media Server")
                                                        baseColor: root.dlnaViewActive ? AppTheme.accent : AppTheme.text
                                                        basePixelSize: 10
                                                        baseFontWeight: root.dlnaViewActive ? Font.DemiBold : Font.Medium
                                                        horizontalAlignment: Text.AlignHCenter
                                                        elide: Text.ElideRight
                                                    }
                                                    GText {
                                                        width: parent.width
                                                        visible: dlnaMedia.selectedProvider.length > 0
                                                        text: dlnaMedia.selectedProvider
                                                        baseColor: AppTheme.textMuted
                                                        basePixelSize: 7
                                                        horizontalAlignment: Text.AlignHCenter
                                                    }
                                                }
                                            }
                                        }
                                    }

                                    Rectangle {
                                        visible: !(root.categoryKey === "videos" && root.dlnaViewActive)
                                                 && mediaSourceHeader.width >= 980
                                        Layout.preferredWidth: 240
                                        Layout.preferredHeight: 50
                                        radius: 11
                                        color: AppTheme.surfaceRaised
                                        border.color: AppTheme.border

                                        Column {
                                            anchors.fill: parent
                                            anchors.margins: 8
                                            spacing: 5
                                            Row {
                                                width: parent.width
                                                GText {
                                                    width: parent.width * 0.58
                                                    text: lang.language === "tr" ? "Kategori boyutu" : "Category size"
                                                    baseColor: AppTheme.textMuted
                                                    basePixelSize: Math.round(9 * root.categoryTextScale)
                                                }
                                                GText {
                                                    width: parent.width * 0.42
                                                    text: root.galleryFormatBytes(root.mediaGalleryBytes)
                                                    baseColor: AppTheme.text
                                                    basePixelSize: Math.round(9 * root.categoryTextScale)
                                                    baseFontWeight: Font.DemiBold
                                                    horizontalAlignment: Text.AlignRight
                                                }
                                            }
                                            Rectangle {
                                                width: parent.width
                                                height: 7
                                                radius: 4
                                                color: AppTheme.surfaceHover
                                                clip: true
                                                Rectangle {
                                                    width: Math.max(root.mediaGalleryBytes > 0 ? 5 : 0,
                                                                    parent.width * root.mediaGalleryStorageShare)
                                                    height: parent.height
                                                    radius: parent.radius
                                                    color: AppTheme.accent
                                                }
                                            }
                                        }
                                    }

                                    Rectangle {
                                        visible: root.categoryKey === "videos" && root.dlnaViewActive
                                                 && mediaSourceHeader.width >= 850
                                        Layout.preferredWidth: 150
                                        Layout.preferredHeight: 42
                                        radius: 11
                                        color: AppTheme.surfaceRaised
                                        border.color: AppTheme.border
                                        RowLayout {
                                            anchors.fill: parent
                                            anchors.margins: 8
                                            spacing: 8
                                            Rectangle {
                                                Layout.preferredWidth: 28
                                                Layout.preferredHeight: 28
                                                radius: 9
                                                color: AppTheme.accentSoft
                                                GText {
                                                    anchors.centerIn: parent
                                                    text: (dlnaMedia.selectedProvider || "D").substring(0, 1)
                                                    baseColor: AppTheme.accent
                                                    basePixelSize: 12
                                                    baseFontWeight: Font.Bold
                                                }
                                            }
                                            ColumnLayout {
                                                Layout.fillWidth: true
                                                spacing: 0
                                                GText {
                                                    Layout.fillWidth: true
                                                    text: dlnaMedia.selectedProvider || "DLNA"
                                                    baseColor: AppTheme.text
                                                    basePixelSize: 9
                                                    baseFontWeight: Font.DemiBold
                                                    elide: Text.ElideRight
                                                }
                                                GText {
                                                    Layout.fillWidth: true
                                                    text: dlnaMedia.loading
                                                          ? (lang.language === "tr" ? "Yükleniyor…" : "Loading…")
                                                          : (lang.language === "tr" ? "Doğrudan oynat" : "Direct play")
                                                    baseColor: AppTheme.textMuted
                                                    basePixelSize: 7
                                                    elide: Text.ElideRight
                                                }
                                            }
                                        }
                                    }

                                }


                            }

                            MediaGalleryView {
                                id: mediaGalleryView
                                objectName: "mediaGalleryView"
                                Layout.fillWidth: true
                                Layout.fillHeight: true
                                visible: !root.dlnaViewActive || root.categoryKey !== "videos"
                                files: root.galleryFilesForView()
                                lang: root.lang
                                categoryKey: root.categoryKey
                                categoryIcon: root.categoryKey === "videos" ? "video.svg" : "image.svg"
                                gallerySize: root.categoryIconSize
                                contentIndexModel: root.contentIndexModel
                                hostWindow: root.hostWindow
                                selectionRevision: root.selectionRevision
                                isSelected: function(url) { return root.isSelected(url) }
                                selectionEnabled: true
                                groupSelected: function(items) { return root.categoryGroupSelected(items) }
                                onToggleItems: function(items) { root.toggleCategoryUrls(root.categoryItemUrls(items)) }
                                contextHandler: function(item, source, x, y) {
                                    root.categoryContextForUrls([String(item.url || item.itemUrl)], source, x, y)
                                }
                                onItemPressed: function(modelIndex, modifiers) { root.selectIndex(modelIndex, modifiers) }
                                onBrowseRequested: function(location) {
                                    if (location && location.length)
                                        root.navigateTo(location)
                                }
                                onRevealRequested: function(location, itemUrl) { root.revealExternalItem(location, itemUrl) }
                                onZoomRequested: function(delta) { root.adjustIconSize(delta) }
                                dateAscending: root.categoryDateSort ? directory.sortAscending : false
                                timelineBasis: root.categoryDateBasis
                                timelineEnabled: !root.dlnaViewActive
                                onTimelineBasisRequested: function(basis) { root.setCategoryDateBasis(basis) }
                            }

                            DlnaMediaView {
                                id: dlnaMediaView
                                singleClickOpen: root.categorySingleClickOpen
                                gallerySize: root.categoryIconSize
                                Layout.fillWidth: true
                                Layout.fillHeight: true
                                visible: root.categoryKey === "videos" && root.dlnaViewActive
                                manager: dlnaMedia
                                lang: root.lang
                                hostWindow: root.hostWindow
                                searchText: root.searchVisible ? searchInput.text : ""
                                sortMode: directory.sortMode
                                sortAscending: directory.sortAscending
                                Component.onCompleted: root.activeDlnaNavigator = dlnaMediaView
                                Component.onDestruction: {
                                    if (root.activeDlnaNavigator === dlnaMediaView)
                                        root.activeDlnaNavigator = null
                                }
                            }
                        }
                    }
                }
            }

            Item {
                id: groupedCategoryPage

                Rectangle {
                    id: musicCategoryHeader
                    objectName: "musicCategoryHeader"
                    visible: root.groupedCategory
                    anchors.top: parent.top
                    anchors.left: parent.left
                    anchors.right: parent.right
                    height: visible ? (root.categoryKey === "music" ? 44 + musicTabs.implicitHeight + 58 : 44) : 0
                    // All Discover categories use the same integrated,
                    // borderless header treatment as the Music library.
                    radius: 0
                    color: "transparent"
                    border.width: 0

                    RowLayout {
                        id: categoryHeaderTopRow
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.top: parent.top
                        anchors.topMargin: 6
                        anchors.leftMargin: 14
                        anchors.rightMargin: 14
                        height: 38
                        spacing: 10
                        Rectangle {
                            Layout.preferredWidth: 34
                            Layout.preferredHeight: 34
                            radius: 9
                            color: AppTheme.accentSoft
                            border.color: AppTheme.accentBorder
                            CrispIcon {
                                anchors.centerIn: parent
                                width: 22
                                height: 22
                                source: AppTheme.discoveryIcon(AppTheme.categoryDefaultIcon(root.categoryKey),
                                                               AppTheme.categoryDefaultIcon(root.categoryKey))
                            }
                        }
                        ColumnLayout {
                            Layout.fillWidth: true
                            Layout.alignment: Qt.AlignLeft | Qt.AlignVCenter
                            spacing: 1
                            GText {
                                Layout.fillWidth: true
                                horizontalAlignment: Text.AlignLeft
                                text: root.contentIndexModel
                                      ? root.contentIndexModel.titleForCategory(root.categoryKey, lang.language)
                                      : root.categoryKey
                                elide: Text.ElideRight
                                baseColor: AppTheme.text
                                basePixelSize: 12
                                baseFontWeight: Font.DemiBold
                            }
                            GText {
                                Layout.fillWidth: true
                                horizontalAlignment: Text.AlignLeft
                                text: root.categoryKey === "music"
                                      ? ((root.musicLibraryTracks || []).length
                                         + (lang.language === "tr" ? " parça" : " tracks"))
                                      : (root.categoryKey === "recent"
                                         ? (lang.language === "tr"
                                            ? "Kaynağı doğrulanan indirmeler · Yerel kopyalar hariç"
                                            : "Verified downloads · Local copies excluded")
                                         : (lang.language === "tr"
                                            ? "Bu kategori yalnızca seçtiğin dizinleri ve kuralları indeksler"
                                            : "This category indexes only its selected folders and rules"))
                                baseColor: AppTheme.textMuted
                                basePixelSize: 8
                                elide: Text.ElideRight
                            }
                        }
                    }



                    Flow {
                        id: musicTabs
                        objectName: "musicTabs"
                        visible: root.categoryKey === "music"
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.top: categoryHeaderTopRow.bottom
                        anchors.topMargin: 4
                        anchors.leftMargin: 10
                        anchors.rightMargin: 10
                        spacing: 6
                        Repeater {
                            model: root.musicTabLabels
                            delegate: GButton {
                                required property string modelData
                                required property int index
                                height: 30
                                width: Math.max(70, tabLabel.implicitWidth + 20)
                                padding: 0
                                checked: root.musicLibraryTab === index
                                onClicked: root.musicLibraryTab = index
                                background: Rectangle {
                                    radius: 8
                                    color: parent.checked ? AppTheme.accentSoft
                                                          : (parent.hovered ? AppTheme.surfaceHover : "transparent")
                                    border.width: 0
                                }
                                contentItem: GText {
        typographyRole: "menu"
                                    id: tabLabel
                                    text: modelData
                                    baseColor: parent.checked ? AppTheme.accent : AppTheme.textMuted
                                    basePixelSize: 10
                                    baseFontWeight: parent.checked ? Font.DemiBold : Font.Medium
                                    horizontalAlignment: Text.AlignHCenter
                                    verticalAlignment: Text.AlignVCenter
                                }
                            }
                        }
                    }

                    RowLayout {
                        visible: root.categoryKey === "music"
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.bottom: parent.bottom
                        anchors.bottomMargin: 8
                        anchors.leftMargin: 10
                        anchors.rightMargin: 10
                        height: 36
                        spacing: 8

                        GTextField {
                            id: musicFilterField
                            Layout.fillWidth: true
                            Layout.minimumWidth: 90
                            Layout.preferredHeight: 32
                            placeholderText: lang.language === "tr" ? "Müzikte filtrele…" : "Filter music…"
                            text: root.musicLibraryFilter
                            onTextChanged: root.musicLibraryFilter = text
                        }
                        GComboBox {
                            id: musicGenreCombo
                            objectName: "musicGenreCombo"
                            Layout.preferredWidth: 180
                            Layout.minimumWidth: 110
                            Layout.preferredHeight: 32
                            model: root.musicGenreOptions
                            textRole: "text"
                            valueRole: "value"
                            function syncSelection() {
                                if (!musicLibraryView || typeof musicLibraryView.genreKey !== "function") return
                                const key = musicLibraryView.genreKey(root.musicGenreFilter)
                                for (let i = 0; i < root.musicGenreOptions.length; ++i)
                                    if (musicLibraryView.genreKey(root.musicGenreOptions[i].value) === key) {
                                        currentIndex = i
                                        return
                                    }
                                currentIndex = 0
                            }
                            Timer {
                                id: genreSelectionSync
                                interval: 0
                                repeat: false
                                onTriggered: musicGenreCombo.syncSelection()
                            }
                            onModelChanged: genreSelectionSync.restart()
                            onActivated: root.selectMusicGenre(currentValue)
                        }
                        GComboBox {
                            id: musicYearCombo
                            Layout.preferredWidth: 92
                            Layout.preferredHeight: 32
                            model: root.musicYearOptions
                            function syncSelection() { currentIndex = Math.max(0, root.musicYearOptions.indexOf(root.musicYearFilter)) }
                            Timer {
                                id: yearSelectionSync
                                interval: 0
                                repeat: false
                                onTriggered: musicYearCombo.syncSelection()
                            }
                            onModelChanged: yearSelectionSync.restart()
                            onActivated: root.musicYearFilter = currentIndex <= 0 ? "" : currentText
                        }
                    }
                    Rectangle {
                        visible: root.categoryKey === "music"
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.bottom: parent.bottom
                        height: 1
                        color: AppTheme.border
                        opacity: 0.58
                    }
                }

                CategoryGroupedView {
                    id: groupedCategoryView
                    visible: root.categoryKey !== "music"
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.bottom: musicDockHostItem.visible ? musicDockHostItem.top : parent.bottom
                    anchors.bottomMargin: 0
                    anchors.top: musicCategoryHeader.visible ? musicCategoryHeader.bottom : parent.top
                    anchors.topMargin: musicCategoryHeader.visible ? 10 : 0
                    files: root.groupedCategory && root.visible ? root.groupedCategoryFiles : []
                    lang: root.lang
                    cardSize: root.categoryIconSize
                    selectionRevision: root.selectionRevision
                    isSelected: function(url) { return root.isSelected(url) }
                    selectionEnabled: true
                    groupSelected: function(items) { return root.categoryGroupSelected(items) }
                    onToggleItems: function(items) { root.toggleCategoryUrls(root.categoryItemUrls(items)) }
                    inlineRenameUrl: root.inlineRenameUrl
                    onRenamePrepare: function(editor, itemName, itemIsDir) {
                        root.prepareInlineRenameEditor(editor, itemName, itemIsDir)
                    }
                    dateAscending: root.categoryDateSort ? directory.sortAscending : false
                    timelineBasis: root.categoryDateBasis
                    onTimelineBasisRequested: function(basis) { root.setCategoryDateBasis(basis) }
                    wheelStep: AppTheme.wheelScrollStep
                    singleClickOpen: root.categorySingleClickOpen
                    onZoomRequested: function(delta) { root.adjustIconSize(delta) }
                    onItemPressed: function(modelIndex, modifiers) {
                        root.selectIndex(modelIndex, modifiers)
                    }
                    onItemActivated: function(modelIndex) {
                        const item = directory.itemAt(modelIndex)
                        if (!item)
                            return
                        if (root.categoryKey === "music" && !item.isDir) {
                            let artwork = ""
                            for (let i = 0; i < root.groupedCategoryFiles.length; ++i) {
                                const entry = root.groupedCategoryFiles[i]
                                if (Number(entry.modelIndex) === Number(modelIndex)) {
                                    artwork = String(entry.thumbnailSource || "")
                                    break
                                }
                            }
                            if (root.musicPlayer)
                                root.musicPlayer.openUrl(String(item.itemUrl || ""), String(item.name || ""),
                                                         artwork, root.groupedCategoryFiles)
                            return
                        }
                        root.openItem(String(item.itemUrl || ""), !!item.isDir,
                                      String(item.name || ""), String(item.mimeType || ""))
                    }
                    onContextRequested: function(sourceItem, modelIndex, x, y) {
                        const item = directory.itemAt(modelIndex)
                        if (item) root.categoryContextForUrls([String(item.itemUrl)], sourceItem, x, y)
                    }
                    onRenameCommit: function(itemUrl, value, backwards, advance) {
                        if (advance)
                            root.commitInlineRenameAndAdvance(itemUrl, value, backwards)
                        else
                            root.commitInlineRename(itemUrl, value)
                    }
                    onRenameCancel: root.cancelInlineRename()
                }


                MusicLibraryView {
                    id: musicLibraryView
                    objectName: "musicLibraryView"
                    visible: root.categoryKey === "music"
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.bottom: musicDockHostItem.visible ? musicDockHostItem.top : parent.bottom
                    anchors.top: musicCategoryHeader.visible ? musicCategoryHeader.bottom : parent.top
                    anchors.topMargin: musicCategoryHeader.visible ? 10 : 0
                    lang: root.lang
                    manager: root.musicPlayer ? root.musicPlayer.libraryManager : null
                    player: root.musicPlayer
                    selectionEnabled: true
                    selectionRevision: root.selectionRevision
                    // Nothing selected (the usual case while scrolling): skip
                    // building the URL list of every album/artist card.
                    itemsSelected: function(items) {
                        const revision = root.selectionRevision
                        return root.selectedCount > 0 && root.categoryUrlsSelected(root.categoryItemUrls(items))
                    }
                    onToggleItems: function(items) { root.toggleCategoryUrls(root.categoryItemUrls(items)) }
                    contextHandler: function(items, source, x, y) {
                        root.categoryContextForUrls(root.categoryItemUrls(items), source, x, y)
                    }
                    tabIndex: root.musicLibraryTab
                    query: ((root.searchVisible ? searchInput.text : "") + " " + root.musicLibraryFilter).trim()
                    genreFilter: root.musicGenreFilter
                    yearFilter: root.musicYearFilter
                    cardSize: root.musicIconSize
                    wheelStep: AppTheme.wheelScrollStep
                    sortMode: directory.sortMode
                    sortAscending: directory.sortAscending
                    onRevealRequested: function(itemUrl) {
                        root.revealNavigationTarget(fileOps.navigationTarget(itemUrl, ""), false)
                    }
                }


                // Visual docking slot for the global music player. The audio/player
                // object still lives in Main.qml so playback survives navigation,
                // but while the Music category is visible its bar is positioned
                // exactly over this slot. This makes the player part of the page
                // instead of a floating card and eliminates the dead gap above it.
                Item {
                    id: musicDockHostItem
                    readonly property bool embeddedPlayer: true
                    visible: root.categoryKey === "music"
                             && root.musicPlayer
                             && root.musicPlayer.visible
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.bottom: parent.bottom
                    height: visible && root.musicPlayer ? root.musicPlayer.implicitHeight : 0
                }

            }
            MillerColumnsView {
                id: millerView
                browser: root
                navigation: millerNavigation
            }
        }

        Item {
            id: directoryMusicDockHost
            readonly property bool embeddedPlayer: false
            visible: root.categoryKey !== "music" && root.musicPlayer && root.musicPlayer.visible
            Layout.fillWidth: true
            Layout.preferredHeight: visible ? root.musicPlayer.implicitHeight : 0
        }

        Rectangle {
            id: paneStatusBar
            objectName: "paneStatusBar"
            // Also shown for search results: the selected name, multi-selection
            // count and sizes are just as useful there.
            visible: true
            Layout.fillWidth: true
            // Same height as the sidebar footer controls.
            Layout.preferredHeight: visible ? 32 : 0
            color: "transparent"

            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: 10
                anchors.rightMargin: 10
                spacing: 18

                Rectangle {
                    visible: root.selectedCount > 0 && directory.storageTotalBytes > 0
                             && !(root.categoryKey === "videos" && root.dlnaViewActive)
                    Layout.preferredWidth: 1
                    Layout.preferredHeight: 14
                    color: AppTheme.border
                }

                GText {
                    Layout.fillWidth: true
                    text: root.categoryKey === "videos" && root.dlnaViewActive
                          ? ""
                          : (root.selectedCount === 1
                          ? root.selectedName
                          : (root.selectedCount > 1
                             ? (lang.language === "tr" ? root.selectedCount + " öğe seçildi" : root.selectedCount + " items selected")
                             : ""))
                    baseColor: AppTheme.text
                    basePixelSize: 10
                    baseFontWeight: Font.Medium
                    elide: Text.ElideMiddle
                    GToolTip {
                        visible: statusNameHover.hovered && root.selectedCount === 1
                                 && !(root.categoryKey === "videos" && root.dlnaViewActive)
                        // Search results come from many folders: show where.
                        text: directory.searchActive && root.selectedLocalPath.length
                              ? root.selectedLocalPath : root.selectedName
                        delay: 400
                    }
                    HoverHandler { id: statusNameHover }
                }

                GText {
                    objectName: "statusSelectionSize"
                    // Several items: total size of the selected files in one
                    // model pass ("≥" when folders, whose contents are not
                    // counted here, are part of the selection).
                    readonly property var summary: {
                        const revision = root.selectionRevision
                        return root.selectedCount > 1 ? directory.selectionSummary(root.selectedUrls) : null
                    }
                    visible: !(root.categoryKey === "videos" && root.dlnaViewActive)
                             && ((root.selectedCount === 1 && !root.selectedIsDir)
                                 || (summary !== null && summary.files > 0))
                    text: root.selectedCount === 1
                          ? directory.formatBytes(root.selectedSize)
                          : summary ? (summary.dirs > 0 ? "≥ " : "") + directory.formatBytes(summary.bytes) : ""
                    baseColor: AppTheme.textMuted
                    basePixelSize: 10
                }

                Rectangle {
                    visible: root.selectedCount > 0 && directory.storageTotalBytes > 0
                             && !(root.categoryKey === "videos" && root.dlnaViewActive)
                    Layout.preferredWidth: 1
                    Layout.preferredHeight: 14
                    color: AppTheme.border
                }

                Rectangle {
                    id: storageUsageButton
                    visible: directory.storageTotalBytes > 0 && root.currentLocationIsLocal
                             && !(root.categoryKey === "videos" && root.dlnaViewActive)
                    Layout.preferredWidth: storageUsageText.implicitWidth + 14
                    Layout.preferredHeight: 24
                    radius: 8
                    color: storageUsageMouse.containsMouse || filelightPopup.opened ? AppTheme.surfaceHover : "transparent"
                    border.width: storageUsageMouse.containsMouse || filelightPopup.opened ? 1 : 0
                    border.color: AppTheme.accentBorder
                    Behavior on color { ColorAnimation { duration: 100 } }

                    GText {
                        id: storageUsageText
                        anchors.centerIn: parent
                        text: (lang.language === "tr" ? "Toplam " : "Total ")
                              + directory.formatBytes(directory.storageTotalBytes)
                              + (lang.language === "tr" ? " / Boş " : " / Free ")
                              + directory.formatBytes(directory.storageAvailableBytes)
                        baseColor: storageUsageMouse.containsMouse ? AppTheme.text : AppTheme.textMuted
                        basePixelSize: 10
                        baseFontWeight: storageUsageMouse.containsMouse ? Font.Medium : Font.Normal
                    }

                    MouseArea {
                        id: storageUsageMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: root.openFilelightPopover(storageUsageButton)
                    }

                    GToolTip {
                        visible: storageUsageHover.hovered && !filelightPopup.opened
                        text: lang.language === "tr" ? "Filelight ile disk kullanımını incele" : "Inspect disk usage with Filelight"
                        delay: 450
                    }
                    HoverHandler { id: storageUsageHover }
                }

                Rectangle {
                    visible: directory.storageTotalBytes > 0
                             && !(root.categoryKey === "videos" && root.dlnaViewActive)
                    Layout.preferredWidth: visible ? 1 : 0
                    Layout.preferredHeight: 14
                    color: AppTheme.border
                }

                RowLayout {
                    Layout.fillWidth: false
                    spacing: 4
                    GText {
                        readonly property int visibleCount: root.categoryKey === "videos" && root.dlnaViewActive
                                                            ? (dlnaMedia && dlnaMedia.displayEntries ? dlnaMedia.displayEntries.length : 0)
                                                            : (root.mediaGalleryCategory && root.searchVisible
                                                               ? root.galleryFilesForView().length
                                                               : (root.groupedCategory && root.searchVisible
                                                                  ? root.groupedCategoryFiles.length : directory.count))
                        text: directory.searchActive
                              ? visibleCount + " " + (lang.language === "tr" ? "sonuç" : (visibleCount === 1 ? "result" : "results"))
                              : lang.language === "tr"
                              ? visibleCount + " öğe"
                              : visibleCount + (visibleCount === 1 ? " item" : " items")
                        baseColor: AppTheme.textMuted
                        basePixelSize: 10
                        baseFontWeight: Font.Medium
                    }
                    GText {
                        objectName: "directorySizeLabel"
                        visible: root.currentLocationHasFooterSize && !directory.searchActive && !root.pickerMode
                        readonly property bool ready: directoryProperties.statsReady
                                && directoryProperties.statsState !== "cached"
                                && root.locationsEquivalent(directoryProperties.path, root.sizeLocation(directory.location))
                        readonly property bool cached: directoryProperties.statsAvailable && !ready
                                && root.locationsEquivalent(directoryProperties.path, root.sizeLocation(directory.location))
                        readonly property bool failed: !directoryProperties.statsAvailable
                                && (directoryProperties.statsState === "unavailable" || directoryProperties.statsState === "error"
                                    || directoryProperties.statsState === "excluded"
                                    || directoryProperties.statsState === "denied")
                        readonly property bool partial: !ready && directoryProperties.calculating
                                && root.locationsEquivalent(directoryProperties.path, root.sizeLocation(directory.location))
                                && (directoryProperties.fileCount > 0 || directoryProperties.folderCount > 0)
                        text: "· " + (ready ? root.formatTransferBytes(directoryProperties.totalSize)
                                          : cached ? "≈ " + root.formatTransferBytes(directoryProperties.totalSize)
                                          : failed ? "—"
                                          : partial ? "≥ " + root.formatTransferBytes(directoryProperties.totalSize) : "…")
                        baseColor: AppTheme.textMuted
                        basePixelSize: 10
                        HoverHandler { id: directorySizeHover }
                        GToolTip {
                            visible: directorySizeHover.hovered
                            text: directoryProperties.statsState === "excluded"
                                    ? (lang.language === "tr" ? "Sanal dosya sistemleri boyut hesabına katılmaz."
                                                             : "Virtual filesystems are excluded from size accounting.")
                                    : directoryProperties.statsState === "denied"
                                    ? (lang.language === "tr" ? "Boyut hesabı kullanıcı izinleriyle yapılır; bu klasörün içeriği okunamıyor."
                                                             : "Sizes are calculated with your user's permissions; this folder's contents cannot be read.")
                                    : parent.failed
                                    ? (lang.language === "tr" ? "Boyut hesaplanamadı. Konuma erişimi kontrol edip yeniden deneyin."
                                                             : "The size could not be calculated. Check access to this location and try again.")
                                    : parent.cached
                                    ? (lang.language === "tr" ? "Diskte kapladığı alan (son denetimdeki değer); alt klasörler ve gizli dosyalar dahil. Başka programların alt klasörlerde yaptığı değişiklikler klasör yeniden açıldığında işlenir; hemen denetlemek için Yenile'yi kullanın. Bağlı hacimler ve sanal dosya sistemleri ayrı tutulur."
                                                             : "Space used on disk (as of the last check), including subfolders and hidden files. Changes other programs make in subfolders are applied when the folder is opened again; use Refresh to check now. Mounted volumes and virtual filesystems are kept separate.")
                                    : parent.partial
                                    ? (lang.language === "tr" ? "Hesaplanıyor. Şu ana kadar bulunan alan gösteriliyor; tarama bitince diskte kapladığı toplam alan görünecek."
                                                             : "Calculating. Showing the space found so far; the total space used on disk appears when the scan finishes.")
                                    : (lang.language === "tr" ? "Diskte kapladığı alan; alt klasörler ve gizli dosyalar dahil. Birden çok adı olan dosya (sabit bağlantı) bir kez sayılır. Bağlantıların hedefleri, bağlı hacimler ve sanal dosya sistemleri ayrı tutulur."
                                                             : "Space used on disk, including subfolders and hidden files. A file with several names (hard links) is counted once. Link targets, mounted volumes and virtual filesystems are kept separate.")
                        }
                    }
                }
                GToolButton {
                    objectName: "terminalMinimizedBadge"
                    visible: root.navigationVisible && root.terminalMinimized
                    implicitWidth: Math.max(48, implicitContentWidth + leftPadding + rightPadding); implicitHeight: 24
                    leftPadding: 6; rightPadding: 6; topPadding: 2; bottomPadding: 2
                    text: root.terminalPrograms.join(", ")
                    basePixelSize: 10
                    icon.width: 13; icon.height: 13
                    icon.source: AppTheme.icon("menu-terminal.svg")
                    primary: true
                    onClicked: root.terminalRestoreRequested()
                    GToolTip {
                        text: lang.language === "tr" ? "Terminali göster" : "Show the terminal"
                    }
                }
                GToolButton {
                    objectName: "operationProgressToggle"
                    visible: root.navigationVisible && root.effectivePresentation
                        && root.effectivePresentation.activeCount > 0
                        && (!AppTheme.kioProgressEnabled || !!root.operationPresentation)
                    implicitWidth: Math.max(48, implicitContentWidth + leftPadding + rightPadding); implicitHeight: 24
                    leftPadding: 6; rightPadding: 6; topPadding: 2; bottomPadding: 2
                    text: root.effectivePresentation ? root.effectivePresentation.compactLabel : ""
                    basePixelSize: 10
                    icon.width: 13; icon.height: 13
                    icon.source: AppTheme.icon(root.effectivePresentation && root.effectivePresentation.minimized
                                               ? "paste-queue.svg" : "music-minimize.svg")
                    primary: root.effectivePresentation && root.effectivePresentation.minimized
                    onClicked: if (root.effectivePresentation) root.effectivePresentation.toggle()
                    GToolTip {
                        text: lang.t(root.effectivePresentation && root.effectivePresentation.minimized
                                     ? "operation_restore" : "operation_minimize")
                    }
                }
            }
        }
    }

    GModalPopup {
        id: categorySettingsPopup
        objectName: "musicCategorySettings"
        parent: Overlay.overlay
        anchors.centerIn: parent
        width: Math.min(560, Math.max(1, (parent ? parent.width : root.width) - 32))
        height: Math.min(580, Math.max(1, (parent ? parent.height : root.height) - 32))
        padding: 0
        property bool musicBackgroundDraft: true
        property int musicQueueDraft: 50
        property bool musicHoverDraft: true
        property bool musicHoverAnimationsDraft: true
        property int musicHoverDelayDraft: 600
        function commonLabel(key) { const language = root.lang.language; return root.lang.t(key) }
        onAboutToShow: {
            categoryRootsEditor.reload()
            if (root.categoryKey === "music") {
                musicLibraryView.dismissHoverPreview()
                musicHoverDraft = AppTheme.musicHoverEnabled
                musicHoverAnimationsDraft = AppTheme.musicHoverAnimationsEnabled
                musicHoverDelayDraft = AppTheme.musicHoverDelayMs
                musicHoverDelayInput.currentIndex = Math.max(0, musicHoverDelayInput.valueModel.indexOf(musicHoverDelayDraft))
                if (root.musicPlayer) {
                    musicBackgroundDraft = root.musicPlayer.backgroundPlayback
                    musicQueueDraft = root.musicPlayer.queueLimit
                }
            }
        }

        ColumnLayout {
            anchors.fill: parent
            spacing: 0

            ColumnLayout {
                Layout.fillWidth: true
                Layout.leftMargin: 24
                Layout.rightMargin: 24
                Layout.topMargin: 22
                Layout.bottomMargin: 14
                spacing: 7
                GText {
                    Layout.fillWidth: true
                    text: (root.contentIndexModel
                           ? root.contentIndexModel.titleForCategory(root.categoryKey, lang.language)
                           : root.categoryKey) + (lang.language === "tr" ? " Ayarları" : " Settings")
                    baseColor: AppTheme.text
                    basePixelSize: 20
                    baseFontWeight: Font.Bold
                }
                GText {
                    Layout.fillWidth: true
                    text: lang.language === "tr"
                          ? "Bu kategorinin dizinlerini, gizli dosya davranışını ve hariç tutma kurallarını buradan yönetebilirsin."
                          : "Manage this category's folders, hidden-file behavior, and ignore rules here."
                    baseColor: AppTheme.textMuted
                    basePixelSize: 10
                    wrapMode: Text.Wrap
                }
            }

            Rectangle { Layout.fillWidth: true; Layout.preferredHeight: 1; color: AppTheme.border }

            ScrollView {
                id: categorySettingsScroll
                objectName: "musicCategorySettingsScroll"

                GPopupWheelScroll {
                    parent: categorySettingsScroll
                    anchors.fill: parent
                    view: categorySettingsScroll.contentItem
                    scrollbar: categorySettingsScroll.ScrollBar.vertical
                }
                Layout.fillWidth: true
                Layout.fillHeight: true
                Layout.minimumWidth: 0
                contentWidth: availableWidth
                clip: true
                ScrollBar.horizontal.policy: ScrollBar.AlwaysOff
                ScrollBar.vertical.policy: ScrollBar.AsNeeded

                ColumnLayout {
                    objectName: "musicSettingsScrollContent"
                    width: Math.max(1, categorySettingsScroll.availableWidth)
                    spacing: 12
                    Item { Layout.preferredHeight: 4 }
                    MediaRootsEditor {
                        id: categoryRootsEditor
                        Layout.fillWidth: true
                        Layout.leftMargin: 24
                        Layout.rightMargin: 24
                        contentIndexModel: root.contentIndexModel
                        categoryKey: root.categoryKey
                        lang: root.lang
                        globalSingleClickOpen: AppTheme.singleClickOpen
                    }
                    Rectangle {
                        visible: root.categoryKey === "music"
                        Layout.fillWidth: true
                        Layout.leftMargin: 24
                        Layout.rightMargin: 24
                        Layout.preferredHeight: visible ? 1 : 0
                        color: AppTheme.border
                    }
                    ColumnLayout {
                        visible: root.categoryKey === "music"
                        Layout.fillWidth: true
                        Layout.minimumWidth: 0
                        Layout.leftMargin: 24
                        Layout.rightMargin: 24
                        spacing: 10

                        GText {
                            Layout.fillWidth: true
                            text: lang.language === "tr" ? "Müzik etiketleri" : "Music tags"
                            baseColor: AppTheme.text
                            basePixelSize: 12
                            baseFontWeight: Font.DemiBold
                        }

                        GText {
                            Layout.fillWidth: true
                            text: lang.language === "tr"
                                  ? "Albüm, sanatçı, yıl ve tür bilgileri arka planda okunur. Taramayı durdurup daha sonra kaldığın yerden devam ettirebilirsin."
                                  : "Album, artist, year and genre tags are read in the background. You can pause the scan and resume it later."
                            baseColor: AppTheme.textMuted
                            basePixelSize: 9
                            wrapMode: Text.Wrap
                        }

                        GProgressBar {
                            Layout.fillWidth: true
                            Layout.preferredHeight: 8
                            from: 0
                            to: 1
                            value: {
                                const library = root.musicPlayer ? root.musicPlayer.libraryManager : null
                                const progress = library ? Number(library.scanProgress) : 0
                                return isFinite(progress) ? progress : 0
                            }
                        }

                        RowLayout {
                            Layout.fillWidth: true
                            spacing: 10
                            ColumnLayout {
                                Layout.fillWidth: true
                                Layout.minimumWidth: 0
                                spacing: 2
                                GText {
                                    Layout.fillWidth: true
                                    readonly property var library: root.musicPlayer ? root.musicPlayer.libraryManager : null
                                    text: {
                                        if (!library)
                                            return ""
                                        const done = Number(library.scanCompleted || 0)
                                        const total = Number(library.scanTotal || 0)
                                        const remaining = Number(library.scanRemaining || 0)
                                        if (library.loading && library.scanPaused)
                                            return lang.language === "tr"
                                                   ? "Durduruldu · " + done + " / " + total + " okundu · " + remaining + " kaldı"
                                                   : "Paused · " + done + " / " + total + " read · " + remaining + " remaining"
                                        if (library.loading)
                                            return lang.language === "tr"
                                                   ? "Etiketler okunuyor · " + done + " / " + total + " okundu · " + remaining + " kaldı"
                                                   : "Reading tags · " + done + " / " + total + " read · " + remaining + " remaining"
                                        if (total > 0)
                                            return lang.language === "tr"
                                                   ? "Tamamlandı · " + done + " / " + total + " okundu"
                                                   : "Completed · " + done + " / " + total + " read"
                                        return lang.language === "tr" ? "Taranacak parça yok" : "No tracks to scan"
                                    }
                                    baseColor: library && library.scanPaused ? AppTheme.warning
                                           : (library && library.loading ? AppTheme.accent : AppTheme.textMuted)
                                    basePixelSize: 9
                                    baseFontWeight: Font.Medium
                                    elide: Text.ElideRight
                                }
                                GText {
                                    readonly property var library: root.musicPlayer ? root.musicPlayer.libraryManager : null
                                    text: library && Number(library.scanTotal || 0) > 0
                                          ? Math.round(Number(library.scanProgress || 0) * 100) + "%" : ""
                                    baseColor: AppTheme.textFaint
                                    basePixelSize: 8
                                }
                            }
                            GButton {
                                readonly property var library: root.musicPlayer ? root.musicPlayer.libraryManager : null
                                visible: !!library && !!library.loading
                                Layout.preferredWidth: 92
                                Layout.preferredHeight: 32
                                text: library && library.scanPaused
                                      ? (lang.language === "tr" ? "Devam et" : "Resume")
                                      : (lang.language === "tr" ? "Durdur" : "Pause")
                                onClicked: {
                                    if (!library) return
                                    if (library.scanPaused) library.resumeMetadataScan()
                                    else library.pauseMetadataScan()
                                }
                            }
                        }

                        Rectangle {
                            Layout.fillWidth: true
                            Layout.preferredHeight: 1
                            color: AppTheme.border
                        }

                        GText {
                            Layout.fillWidth: true
                            text: lang.language === "tr" ? "Oynatıcı" : "Player"
                            baseColor: AppTheme.text
                            basePixelSize: 12
                            baseFontWeight: Font.DemiBold
                        }

                        GCheckBox {
                            text: lang.language === "tr"
                                  ? "Arka planda oynat"
                                  : "Keep playing in background"
                            checked: categorySettingsPopup.musicBackgroundDraft
                            onToggled: categorySettingsPopup.musicBackgroundDraft = checked
                        }

                        GCheckBox {
                            objectName: "musicHoverEnabledCheck"
                            Layout.fillWidth: true
                            text: categorySettingsPopup.commonLabel("hover_preview")
                            checked: categorySettingsPopup.musicHoverDraft
                            onToggled: categorySettingsPopup.musicHoverDraft = checked
                        }
                        GCheckBox {
                            objectName: "musicHoverAnimationCheck"
                            Layout.fillWidth: true
                            text: categorySettingsPopup.commonLabel("hover_animations")
                            checked: categorySettingsPopup.musicHoverAnimationsDraft
                            onToggled: categorySettingsPopup.musicHoverAnimationsDraft = checked
                        }
                        RowLayout {
                            Layout.fillWidth: true
                            GText {
                                Layout.fillWidth: true
                                Layout.minimumWidth: 0
                                text: categorySettingsPopup.commonLabel("hover_delay")
                                baseColor: AppTheme.textMuted
                                basePixelSize: 10
                                wrapMode: Text.Wrap
                            }
                            GComboBox {
                                id: musicHoverDelayInput
                                objectName: "musicHoverDelayInput"
                                Layout.preferredWidth: 112
                                Layout.minimumWidth: 112
                                Layout.maximumWidth: 112
                                property var valueModel: AppTheme.hoverDelayOptions
                                model: valueModel.map(function(value) { return value + " ms" })
                                currentIndex: 0
                                onActivated: categorySettingsPopup.musicHoverDelayDraft = valueModel[currentIndex]
                            }
                        }

                        RowLayout {
                            objectName: "musicQueueSettingsRow"
                            Layout.fillWidth: true
                            spacing: 10
                            ColumnLayout {
                                Layout.fillWidth: true
                                Layout.minimumWidth: 0
                                spacing: 2
                                GText {
                                    Layout.fillWidth: true
                                    text: lang.language === "tr" ? "Kuyruk boyutu" : "Queue size"
                                    baseColor: AppTheme.text
                                    basePixelSize: 10
                                    baseFontWeight: Font.Medium
                                }
                                GText {
                                    Layout.fillWidth: true
                                    Layout.minimumWidth: 0
                                    text: lang.language === "tr"
                                          ? "Bir parçayla oynatmayı başlatırken veya rastgele yeni kuyruk oluştururken uygulanır. Mevcut kuyruk ve kayıtlı listeler değişmez."
                                          : "Applies when starting playback from a track or generating a random queue. Existing queues and saved playlists stay unchanged."
                                    baseColor: AppTheme.textMuted
                                    basePixelSize: 8
                                    wrapMode: Text.Wrap
                                }
                            }
                            GSpinBox {
                                from: 5
                                to: 500
                                stepSize: 5
                                editable: true
                                value: categorySettingsPopup.musicQueueDraft
                                onValueModified: categorySettingsPopup.musicQueueDraft = value
                                Layout.preferredWidth: 112
                                Layout.minimumWidth: 112
                                Layout.maximumWidth: 112
                            }
                        }
                    }
                    GText {
                        Layout.fillWidth: true
                        Layout.leftMargin: 24
                        Layout.rightMargin: 24
                        text: lang.language === "tr"
                              ? "Bir USB/CIFS/NFS yolu geçici olarak bağlı değilse ayarda kalır; yeniden bağlandığında sonraki taramada tekrar indexlenir."
                              : "Temporarily unavailable USB/CIFS/NFS paths stay configured and are indexed again after they reconnect."
                        baseColor: AppTheme.textFaint
                        basePixelSize: 9
                        wrapMode: Text.Wrap
                    }
                    Item { Layout.preferredHeight: 8 }
                }
            }

            Rectangle { Layout.fillWidth: true; Layout.preferredHeight: 1; color: AppTheme.border }

            RowLayout {
                Layout.fillWidth: true
                Layout.leftMargin: 18
                Layout.rightMargin: 18
                Layout.topMargin: 12
                Layout.bottomMargin: 14
                Item { Layout.fillWidth: true }
                GModalButton {
                    text: lang.language === "tr" ? "İptal" : "Cancel"
                    onClicked: categorySettingsPopup.close()
                }
                GModalButton {
                    objectName: "saveCategorySettings"
                    primary: true
                    text: lang.language === "tr" ? "Kaydet" : "Save"
                    onClicked: {
                        categoryRootsEditor.save()
                        if (root.categoryKey === "music") {
                            AppTheme.setMusicHoverPreferences(categorySettingsPopup.musicHoverDraft,
                                categorySettingsPopup.musicHoverAnimationsDraft, categorySettingsPopup.musicHoverDelayDraft)
                            if (root.musicPlayer) {
                                root.musicPlayer.backgroundPlayback = categorySettingsPopup.musicBackgroundDraft
                                root.musicPlayer.queueLimit = categorySettingsPopup.musicQueueDraft
                            }
                        }
                        categorySettingsPopup.close()
                    }
                }
            }
        }
    }

    Popup {
        id: filelightPopup
        parent: root
        popupType: Popup.Item
        modal: false
        dim: false
        focus: true
        width: 248
        height: filelightPopoverContent.implicitHeight + 28
        padding: 14
        closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside

        enter: Transition {
            ParallelAnimation {
                NumberAnimation { property: "opacity"; from: 0; to: 1; duration: 130; easing.type: Easing.OutCubic }
                NumberAnimation { property: "scale"; from: 0.97; to: 1; duration: 150; easing.type: Easing.OutBack }
            }
        }
        exit: Transition {
            ParallelAnimation {
                NumberAnimation { property: "opacity"; from: 1; to: 0; duration: 80; easing.type: Easing.InCubic }
                NumberAnimation { property: "scale"; from: 1; to: 0.985; duration: 80; easing.type: Easing.InCubic }
            }
        }

        background: Rectangle {
            radius: 16
            color: AppTheme.surface
            border.width: 1
            border.color: AppTheme.borderStrong
        }

        contentItem: ColumnLayout {
            id: filelightPopoverContent
            spacing: 8

            RowLayout {
                Layout.fillWidth: true
                spacing: 9

                Rectangle {
                    Layout.preferredWidth: 30
                    Layout.preferredHeight: 30
                    radius: 9
                    color: AppTheme.accentSoft
                    CrispIcon {
                        anchors.centerIn: parent
                        width: 18
                        height: 18
                        source: AppTheme.icon("filelight.svg")
                    }
                }

                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: 1
                    GText {
                        text: "Filelight"
                        baseColor: AppTheme.text
                        basePixelSize: 13
                        baseFontWeight: Font.DemiBold
                    }
                    GText {
                        text: lang.language === "tr" ? "Disk kullanımını incele" : "Inspect disk usage"
                        baseColor: AppTheme.textMuted
                        basePixelSize: 9
                    }
                }
            }

            Rectangle { Layout.fillWidth: true; Layout.preferredHeight: 1; color: AppTheme.border }

            GModalButton {
                Layout.fillWidth: true
                text: lang.language === "tr" ? "Konumda Aç" : "Open Location"
                onClicked: {
                    filelightPopup.close()
                    fileOps.openFilelight(directory.location)
                }
            }

            GModalButton {
                visible: !root.currentLocationIsHome
                Layout.fillWidth: true
                Layout.preferredHeight: visible ? implicitHeight : 0
                text: lang.language === "tr" ? "Ev Dizininde Aç" : "Open Home Folder"
                onClicked: {
                    filelightPopup.close()
                    fileOps.openFilelightHome()
                }
            }

            GModalButton {
                Layout.fillWidth: true
                text: lang.language === "tr" ? "Aygıtta Aç" : "Open Device"
                onClicked: {
                    filelightPopup.close()
                    fileOps.openFilelightDevice(directory.location)
                }
            }
        }
    }

    Rectangle {
        id: loadingOverlay
        anchors.fill: parent
        z: 15000
        visible: root.loadingOverlayReady && directory.loading && directory.count === 0
        color: AppTheme.dark ? "#B3121720" : "#D9F7F8FC"

        Rectangle {
            anchors.centerIn: parent
            width: Math.min(360, parent.width - 48)
            height: 132
            radius: 22
            color: AppTheme.surface
            border.width: 1
            border.color: AppTheme.borderStrong

            Column {
                anchors.centerIn: parent
                width: parent.width - 42
                spacing: 10
                GBusyIndicator {
                    anchors.horizontalCenter: parent.horizontalCenter
                    running: loadingOverlay.visible
                    width: 38
                    height: 38
                }
                GText {
                    anchors.horizontalCenter: parent.horizontalCenter
                    text: lang.language === "tr" ? "Dizin hazırlanıyor…" : "Preparing folder…"
                    baseColor: AppTheme.text
                    basePixelSize: 13
                    baseBold: true
                }
                GText {
                    width: parent.width
                    horizontalAlignment: Text.AlignHCenter
                    text: directory.displayLocation
                    baseColor: AppTheme.textMuted
                    basePixelSize: 10
                    elide: Text.ElideMiddle
                }
            }
        }
    }

    TextEditMenu {
        id: textEditContextMenu
        objectName: "browserTextEditMenu"
        parent: root.textEditTarget === locationField && root.navigationHost ? root.navigationHost : root
        editor: root.textEditTarget
        langManager: lang
        onClosed: {
            // Keep the selection/caret in the editor, but forget the menu target
            // after all trigger handlers have finished.
            Qt.callLater(function() {
                if (!textEditContextMenu.opened)
                    root.textEditTarget = null
            })
        }
    }

    TextEditMenu {
        id: propertiesTextEditMenu
        objectName: "propertiesTextEditMenu"
        parent: root
        maximumPopupHeight: Math.max(180, Math.min(620, root.hostWindow ? root.hostWindow.height - 24 : root.height - 24))
        // ContextMenu reparents this shared, application-styled menu to the
        // field that requested it, including fields inside the modal overlay.
        editor: parent && parent.selectedText !== undefined ? parent : null
        langManager: root.lang
        positioningBounds: Overlay.overlay
    }

    GMenu {
        id: breadcrumbContextMenu
        parent: root
        GMenuItem {
            icon.source: AppTheme.icon("viewer-folder.svg")
            text: lang.language === "tr" ? "Aç" : "Open"
            onTriggered: root.navigateTo(root.breadcrumbContextLocation)
        }
        GMenuItem {
            icon.source: AppTheme.icon("plus.svg")
            text: lang.language === "tr" ? "Yeni sekmede aç" : "Open in New Tab"
            onTriggered: root.requestNewTab(root.breadcrumbContextLocation)
        }
        GMenuSeparator {}
        GMenuItem {
            icon.source: AppTheme.icon("edit-copy.svg")
            text: lang.language === "tr" ? "Yolu kopyala" : "Copy Path"
            onTriggered: {
                fileOps.copyLocationToClipboard(root.breadcrumbContextLocation)
                root.requestToast(lang.language === "tr" ? "Yol kopyalandı" : "Path copied")
            }
        }
        GMenuItem {
            objectName: "breadcrumbOpenTerminalAction"
            icon.source: AppTheme.icon(root.externalTerminalMode ? "terminal-external.svg" : "menu-terminal.svg")
            text: root.terminalMenuText()
            enabled: root.breadcrumbContextLocation.startsWith("/")
                     || root.breadcrumbContextLocation.startsWith("file://")
            onTriggered: root.openTerminalFromMenu(root.breadcrumbContextLocation)
        }
    }

    // FileOperations tracks Shift through QApplication key events, so this
    // stays reactive even while the pointer is completely still.
    Binding {
        target: root
        property: "contextShiftDelete"
        value: itemContextMenu.opened && fileOps.shiftPressed
    }

    GMenu {
        id: itemContextMenu
        objectName: "itemContextMenu"
        closePolicy: Popup.CloseOnEscape
        property string pendingRenameSelection: ""
        parent: root
        function prepareOutsideDismiss() {
            // The pointer can cross an Application Actions row while leaving
            // the menu. Do not let the outside press re-arm a hovered submenu.
            submenuArmTimer.stop()
            root.submenuActivationReady = false
            itemContextMenu.currentIndex = -1
        }
        onAboutToShow: {
            root.itemMenuLive = true
            root.updateServiceMenuContext()
        }
        onOpened: {
            root.submenuActivationReady = false
            itemGitMenu.close()
            if (AppTheme.gitEnabled && !contextGit.busy)
                contextGit.setContext(root.selectedCount === 1 ? root.selectedLocalPath : (root.isCategoryLocation ? "" : root.currentLocation), root.selectedCount !== 1 || root.selectedIsDir)
            copyActionsMenu.close()
            applicationServiceMenu.close()
            compressMenu.close()
            shareMenu.close()
            fileActionsMenu.close()
            openWithMenu.close()
            root.prepareOpenWithSelection()
            fileOps.refreshShareTargets()
            submenuArmTimer.restart()
        }
        onAboutToHide: {
            // Disable hover-driven child activation as soon as dismissal starts,
            // not after the parent's exit animation has completed.
            root.submenuActivationReady = false
            itemContextMenu.currentIndex = -1
            applicationServiceMenu.close()
            openWithMenu.close()
        }
        onClosed: {
            root.itemMenuLive = false
            root.submenuActivationReady = false
            itemGitMenu.close()
            root.releaseGitMenuContext()
            copyActionsMenu.close()
            applicationServiceMenu.close()
            compressMenu.close()
            shareMenu.close()
            fileActionsMenu.close()
            openWithMenu.close()
            // Popup closing restores the previous focus. Start the editor
            // afterwards so that restoration cannot immediately submit it.
            const selection = pendingRenameSelection
            pendingRenameSelection = ""
            if (selection.length)
                Qt.callLater(function() {
                    if (JSON.stringify(root.selectedUrls) === selection)
                        root.renameSelection()
                })
        }

        GMenuItem {
            objectName: "contextOpenDefaultAction"
            readonly property bool singleFile: root.selectedCount === 1 && !root.selectedIsDir
            // Opening this file goes to Lurviko's own viewer (Settings → Operations).
            readonly property string internalKind: singleFile
                ? (root.selectedUrl.startsWith("file:") ? root.internalMediaKind(root.selectedName, root.selectedMimeType) : "")
                : filesOnly && root.itemMenuLive ? root.selectionInternalKind() : ""
            // Several files and no folders: each still opens with its own
            // type's default application (openSelected -> openDefaults).
            readonly property bool filesOnly: root.selectedCount > 1 && root.openWithFileCount === root.selectedCount
            readonly property bool sharedApplication: (singleFile || filesOnly)
                && openWithModel.defaultApplicationName.length > 0
            readonly property var applicationNames: openWithModel.defaultApplicationNames || []
            preserveIconColors: singleFile || sharedApplication
            icon.source: internalKind.length ? AppTheme.icon("logo.png")
                : singleFile || sharedApplication
                ? AppTheme.systemIcon(openWithModel.defaultApplicationIconName || root.selectedSystemIconName || "application-x-executable")
                : AppTheme.icon("menu-open.svg")
            text: internalKind === "mixed" ? lang.t("open")
                : internalKind === "image" ? (lang.language === "tr" ? "Lurviko görüntüleyicide aç" : "Open in Lurviko viewer")
                : internalKind === "video" ? (lang.language === "tr" ? "Lurviko oynatıcıda aç" : "Play in Lurviko player")
                : internalKind === "audio" ? (lang.language === "tr" ? "Lurviko mini oynatıcıda çal" : "Play in Lurviko mini player")
                : sharedApplication
                ? (lang.language === "tr" ? openWithModel.defaultApplicationName + " ile aç" : "Open with " + openWithModel.defaultApplicationName)
                : filesOnly && applicationNames.length > 1
                ? (lang.language === "tr" ? "Varsayılan uygulamalarla aç" : "Open with default applications")
                  + " (" + applicationNames.slice(0, 2).join(", ") + (applicationNames.length > 2 ? ", …" : "") + ")"
                : lang.t("open")
            shortcutAction: "open"
            visible: !root.isCategoryLocation || root.selectedCount <= 1
            enabled: root.selectedCount > 0
            onTriggered: root.openSelected()
        }
        GMenuItem {
            // With Lurviko's viewer as the double-click action, the desktop's
            // default application stays one click away.
            objectName: "contextOpenExternalDefaultAction"
            readonly property bool singleApplies: root.selectedCount === 1 && !root.selectedIsDir
                && root.selectedUrl.startsWith("file:")
                && root.internalMediaKind(root.selectedName, root.selectedMimeType).length > 0
                && openWithModel.defaultApplicationName.length > 0
            // Several files, no folders, at least one of which Lurviko's own
            // viewer would take: offer the desktop defaults for all of them.
            // openDefaults() launches each application once with its files.
            readonly property bool filesOnly: root.selectedCount > 1 && root.openWithFileCount === root.selectedCount
            readonly property var applicationNames: openWithModel.defaultApplicationNames || []
            readonly property bool sharedApplication: openWithModel.defaultApplicationName.length > 0
            readonly property bool multiApplies: filesOnly && root.itemMenuLive
                && (sharedApplication || applicationNames.length > 0)
                && root.selectionInternalKind().length > 0
            // Same rule as the Open entry above: category pages keep batch
            // selections to their own batch actions.
            visible: singleApplies || (multiApplies && !root.isCategoryLocation)
            preserveIconColors: singleApplies || sharedApplication
            icon.source: singleApplies || sharedApplication
                ? AppTheme.systemIcon(openWithModel.defaultApplicationIconName || root.selectedSystemIconName || "application-x-executable")
                : AppTheme.icon("menu-open.svg")
            text: singleApplies || sharedApplication
                ? (lang.language === "tr" ? openWithModel.defaultApplicationName + " ile aç" : "Open with " + openWithModel.defaultApplicationName)
                : (lang.language === "tr" ? "Varsayılan uygulamalarla aç" : "Open with default applications")
                  + " (" + applicationNames.slice(0, 2).join(", ") + (applicationNames.length > 2 ? ", …" : "") + ")"
            onTriggered: {
                if (singleApplies)
                    openWithModel.openDefault(root.selectedUrl, root.selectedMimeType)
                else
                    openWithModel.openDefaults(root.openWithSelectionUrls())
            }
        }

        GMenuItem {
            visible: (directory.searchActive || root.isCategoryLocation) && root.selectedCount === 1
                     && root.selectedUrl.length > 0
            icon.source: AppTheme.icon("viewer-folder.svg")
            text: lang.language === "tr" ? "Yolu aç" : "Open Containing Folder"
            onTriggered: root.openSelectedContainingFolder(false)
        }
        GMenuItem {
            visible: (directory.searchActive || root.isCategoryLocation) && root.selectedCount === 1
                     && root.selectedUrl.length > 0
            icon.source: AppTheme.icon("viewer-folder.svg")
            text: lang.language === "tr" ? "Yolu yeni sekmede aç" : "Open Containing Folder in New Tab"
            onTriggered: root.openSelectedContainingFolder(true)
        }
        GMenuItem {
            // Hides the entries from Recent Files only; the files stay on disk.
            objectName: "contextRemoveFromRecent"
            visible: root.categoryKey === "recent" && root.selectedCount > 0 && root.contentIndexModel !== null
            icon.source: AppTheme.icon("close-ui.svg")
            text: lang.language === "tr"
                  ? (root.selectedCount > 1 ? root.selectedCount + " öğeyi Son Dosyalardan kaldır" : "Son Dosyalardan kaldır")
                  : (root.selectedCount > 1 ? "Remove " + root.selectedCount + " items from Recent Files" : "Remove from Recent Files")
            onTriggered: {
                const urls = root.selectedUrls.slice()
                root.clearSelection()
                root.contentIndexModel.removeFromRecent(urls)
            }
        }

        GMenuItem {
            visible: root.selectedCount === 1 && root.selectedLinkType.length > 0
            icon.name: "go-jump"
            text: lang.language === "tr" ? "Hedefi göster" : "Show Target"
            onTriggered: root.showSelectedLinkTarget(false)
        }
        GMenuItem {
            visible: root.selectedCount === 1 && root.selectedLinkType.length > 0
            icon.name: "go-jump"
            text: lang.language === "tr" ? "Hedefi yeni sekmede göster" : "Show Target in New Tab"
            onTriggered: root.showSelectedLinkTarget(true)
        }

        GMenuItem {
            objectName: "openFoldersInNewTabAction"
            icon.source: AppTheme.icon("plus.svg")
            visible: root.itemMenuLive && root.selectedFolderUrls().length > 0
            text: lang.language === "tr" ? "Yeni sekmede aç" : "Open in New Tab"
            onTriggered: {
                const folders = root.selectedFolderUrls()
                root.closeContextMenus()
                for (let i = 0; i < folders.length; ++i)
                    root.requestNewTab(folders[i])
            }
        }

        GMenuItem {
            objectName: "contextOpenTerminalAction"
            icon.source: AppTheme.icon(root.externalTerminalMode ? "terminal-external.svg" : "menu-terminal.svg")
            visible: root.itemMenuLive && root.selectedCount === 1 && root.selectedIsDir
                     && !root.selectedIsCloud && root.selectedLocalPath.length > 0
            text: root.terminalMenuText()
            onTriggered: root.openTerminalFromMenu(root.selectedLocalPath)
        }

        GMenu {
            id: openWithMenu
            closePolicy: Popup.CloseOnEscape
            icon.name: "system-run"
            objectName: "openWithContextMenu"
            title: lang.t("open_with")
            // Do not tie submenu activation to the asynchronously rebuilt app
            // model. If local files are selected, Open With is always usable;
            // “More…” can populate/launch the complete chooser even when the
            // quick list is empty.
            menuEntryVisible: root.itemMenuLive && root.canOpenSelectionWithSameApp()
            enabled: menuEntryVisible
            onAboutToShow: root.prepareOpenWithSelection()

            Instantiator {
                model: openWithModel.quickApps
                delegate: GMenuItem {
                    required property var modelData
                    preserveIconColors: true
                    icon.source: AppTheme.systemIcon(modelData.iconName || "application-x-executable")
                    text: modelData.name + (modelData.isDefault ? (lang.language === "tr" ? "  · Varsayılan" : "  · Default") : "")
                    onTriggered: {
                        root.closeContextMenus()
                        openWithModel.openWith(modelData.desktopEntry)
                    }
                }
                onObjectAdded: function(index, object) { openWithMenu.insertItem(index, object) }
                onObjectRemoved: function(index, object) { openWithMenu.removeItem(object) }
            }

            GMenuSeparator { visible: openWithModel.quickApps.length > 0 }
            GMenuItem {
                icon.name: "application-x-executable"
                text: lang.language === "tr" ? "Daha Fazla…" : "More…"
                onTriggered: {
                    root.closeContextMenus()
                    root.openWithDialogForSelection()
                }
            }
        }

        GMenuItem {
            visible: root.selectedCount === 1
                     && root.selectedIsDir
                     && root.selectedLocalPath.length > 0
                     && !root.selectedUrl.startsWith("admin:")
                     && !root.selectedIsCloud
            icon.source: AppTheme.icon("root.svg")
            text: lang.t("open_as_administrator")
            onTriggered: {
                const adminUrl = root.administratorUrlForSelection()
                if (adminUrl.length > 0)
                    root.requestNewTab(adminUrl)
            }
        }

        GMenuItem {
            visible: root.selectedCount === 1 && !root.selectedIsDir && root.selectedIsCloud
            icon.name: "download"
            text: lang.language === "tr" ? "İndir ve aç" : "Download and open"
            onTriggered: root.cloudManagerFor(root.selectedUrl).downloadAndOpen(root.selectedUrl, root.selectedName, root.selectedMimeType)
        }
        GMenuItem {
            visible: root.selectedCount === 1 && !root.selectedIsDir && root.selectedIsCloud
            icon.name: "download"
            text: lang.language === "tr" ? "İndir…" : "Download…"
            onTriggered: cloudDownloadFolderDialog.open()
        }
        GMenuItem {
            visible: root.selectedCount === 1 && root.selectedIsDir && root.selectedIsCloud
            icon.source: AppTheme.icon("archive.svg")
            text: lang.language === "tr" ? "ZIP olarak indir…" : "Download as ZIP…"
            onTriggered: cloudDownloadFolderDialog.open()
        }

        GMenuItem {
            visible: root.selectedCount === 1 && !root.selectedIsDir && root.selectedLocalPath.length > 0
                     && root.isAppImage(root.selectedName, root.selectedMimeType)
            icon.source: AppTheme.icon("appimage.svg")
            text: lang.language === "tr" ? "Çalıştır" : "Run"
            onTriggered: fileOps.runExecutable(root.selectedUrl)
        }

        GMenuSeparator {}

        GMenuItem {
            icon.source: AppTheme.icon("edit-cut.svg")
            text: (lang.language === "tr" ? "Kes" : "Cut"); shortcutAction: "cut"
            enabled: root.selectedCount > 0
            onTriggered: root.cutSelection()
        }
        GMenuItem {
            icon.source: AppTheme.icon("edit-copy.svg")
            text: (lang.language === "tr" ? "Kopyala" : "Copy"); shortcutAction: "copy"
            enabled: root.selectedCount > 0
            onTriggered: root.copySelection()
        }
        GMenu {
            id: copyActionsMenu
            closePolicy: Popup.CloseOnEscape
            icon.source: AppTheme.icon("copy-actions.svg")
            title: lang.language === "tr" ? "Kopyalama Eylemleri" : "Copy Actions"
            enabled: root.selectedCount > 0 && root.submenuActivationReady

            GMenuItem {
                icon.name: "insert-link"
                text: (lang.language === "tr" ? "Symlink Oluştur…" : "Create Symlink…"); shortcutAction: "symlink"
                enabled: root.selectedCanCreateLink
                onTriggered: root.showNewSymlinkDialog(true)
            }
            GMenuItem {
                icon.name: "insert-link"
                text: (lang.language === "tr" ? "Hardlink Oluştur…" : "Create Hardlink…"); shortcutAction: "hardlink"
                enabled: root.selectedCanCreateLink && !root.selectedIsDir
                         && root.selectedLinkType !== "symlink"
                onTriggered: root.showNewHardlinkDialog(true)
            }
            GMenuSeparator {}
            GMenuItem {
                icon.source: AppTheme.icon("clone.svg")
                text: lang.t("duplicate"); shortcutAction: "duplicate"
                enabled: root.selectedCount > 0
                onTriggered: root.duplicateSelection()
            }
        }
        GMenuItem {
            visible: root.selectedCount === 1 && root.selectedIsDir && !root.selectedIsCloud
            icon.source: AppTheme.icon("edit-paste.svg")
            text: (lang.language === "tr" ? "Klasöre yapıştır" : "Paste into folder"); shortcutAction: "paste_into"
            enabled: fileOps.canPaste
            onTriggered: root.pasteIntoSelection()
        }

        GMenuSeparator { visible: serviceMenuModel.favoriteEntries.length > 0 }

        // Use a dense, already-filtered favorite list here. Inserting delegates
        // from the full ServiceMenu model left "ghost" slots whenever an
        // inapplicable favorite (for example MediaInfo on a .js file) was
        // absent from the current context.
        Instantiator {
            model: serviceMenuModel.favoriteEntries
            delegate: GMenuItem {
                required property var modelData
                preserveIconColors: true
                icon.source: AppTheme.systemIcon(modelData.iconName || "system-run")
                text: "★  " + modelData.label
                onTriggered: serviceMenuModel.triggerKey(modelData.actionKey)
            }
            onObjectAdded: function(index, object) { itemContextMenu.insertItem(index + 5, object) }
            onObjectRemoved: function(index, object) { itemContextMenu.removeItem(object) }
        }

        GMenuItem {
            objectName: "contextRenameAction"
            icon.source: AppTheme.icon("edit-rename.svg")
            text: root.selectedCount > 1
                  ? (lang.language === "tr" ? "Toplu yeniden adlandır…" : "Batch rename…")
                  : lang.t("rename")
            shortcutAction: "rename"
            enabled: root.selectedCount > 0
                     && (root.selectedCount === 1 || !root.isCloudUrl(directory.location))
            onTriggered: {
                itemContextMenu.pendingRenameSelection = JSON.stringify(root.selectedUrls)
                itemContextMenu.dismiss()
            }
        }

        GMenu {
            id: shareMenu
            closePolicy: Popup.CloseOnEscape
            icon.name: "document-share"
            title: lang.language === "tr" ? "Paylaş" : "Share"
            // Selection-wide scans run only while the item menu is open (see
            // itemMenuLive); as live bindings they re-ran on every selection
            // change. Actions recompute the selection when triggered.
            property var uploadUrls: root.itemMenuLive ? root.localUploadSelectionUrls() : []
            property bool hasDirectory: root.itemMenuLive && root.shareSelectionContainsDirectory()
            enabled: uploadUrls.length > 0 && uploadUrls.length === root.selectedCount
                     && root.submenuActivationReady

            // Keep both actions discoverable; they become available only while
            // the private vault is unlocked (and is not processing another job).
            GMenuItem {
                objectName: "shareToPrivateVault"
                icon.source: AppTheme.icon("dashboard.svg")
                text: lang.language === "tr" ? "Kasaya Gönder" : "Send to Private Vault"
                enabled: !!root.privateVault && !!root.privateVault.unlocked && !root.privateVault.busy
                         && shareMenu.uploadUrls.length === root.selectedCount
                onTriggered: root.sendSelectionToPrivateVault(false)
            }

            GMenuItem {
                objectName: "shareToPrivateVaultAndDelete"
                icon.source: AppTheme.icon("delete.svg")
                text: lang.language === "tr" ? "Kasaya Gönder ve Sil" : "Send to Private Vault and Delete"
                enabled: !!root.privateVault && !!root.privateVault.unlocked && !root.privateVault.busy
                         && shareMenu.uploadUrls.length === root.selectedCount
                onTriggered: root.sendSelectionToPrivateVault(true)
            }

            GMenuSeparator {}

            property bool hasCloudTarget:
                root.cloudShareTargetAvailable("google")
                || root.cloudShareTargetAvailable("onedrive")
                || root.cloudShareTargetAvailable("dropbox")
                || root.cloudShareTargetAvailable("nextcloud")
                || root.cloudShareTargetAvailable("owncloud")
                || root.cloudShareTargetAvailable("mega")
                || root.cloudShareTargetAvailable("pcloud")
                || root.cloudShareTargetAvailable("webdav")

            GMenuItem {
                visible: shareMenu.uploadUrls.length > 0 && root.cloudShareTargetAvailable("google")
                icon.source: AppTheme.icon("cloud-google.svg")
                text: lang.language === "tr" ? "Google Drive'a gönder" : "Send to Google Drive"
                onTriggered: root.googleDrive.uploadPaths(root.localUploadSelectionUrls(), "gdrive://root")
            }

            GMenuItem {
                visible: shareMenu.uploadUrls.length > 0 && root.cloudShareTargetAvailable("onedrive")
                icon.source: AppTheme.icon("cloud-onedrive.svg")
                text: lang.language === "tr" ? "OneDrive'a gönder" : "Send to OneDrive"
                onTriggered: root.oneDrive.uploadPaths(root.localUploadSelectionUrls(), "onedrive://root")
            }

            GMenuItem {
                visible: shareMenu.uploadUrls.length > 0 && root.cloudShareTargetAvailable("dropbox")
                icon.source: AppTheme.icon("cloud-dropbox.svg")
                text: lang.language === "tr" ? "Dropbox'a gönder" : "Send to Dropbox"
                onTriggered: root.sendSelectionToConfiguredCloud("dropbox", root.localUploadSelectionUrls())
            }

            GMenuItem {
                visible: shareMenu.uploadUrls.length > 0 && root.cloudShareTargetAvailable("nextcloud")
                icon.source: AppTheme.icon("cloud-nextcloud.svg")
                text: lang.language === "tr" ? "Nextcloud'a gönder" : "Send to Nextcloud"
                onTriggered: root.sendSelectionToConfiguredCloud("nextcloud", root.localUploadSelectionUrls())
            }

            GMenuItem {
                visible: shareMenu.uploadUrls.length > 0 && root.cloudShareTargetAvailable("owncloud")
                icon.source: AppTheme.icon("cloud-owncloud.svg")
                text: lang.language === "tr" ? "ownCloud'a gönder" : "Send to ownCloud"
                onTriggered: root.sendSelectionToConfiguredCloud("owncloud", root.localUploadSelectionUrls())
            }

            GMenuItem {
                visible: shareMenu.uploadUrls.length > 0 && root.cloudShareTargetAvailable("mega")
                icon.source: AppTheme.icon("cloud-mega.svg")
                text: lang.language === "tr" ? "MEGA'ya gönder" : "Send to MEGA"
                onTriggered: root.sendSelectionToConfiguredCloud("mega", root.localUploadSelectionUrls())
            }

            GMenuItem {
                visible: shareMenu.uploadUrls.length > 0 && root.cloudShareTargetAvailable("pcloud")
                icon.source: AppTheme.icon("cloud-pcloud.svg")
                text: lang.language === "tr" ? "pCloud'a gönder" : "Send to pCloud"
                onTriggered: root.sendSelectionToConfiguredCloud("pcloud", root.localUploadSelectionUrls())
            }

            GMenuItem {
                visible: shareMenu.uploadUrls.length > 0 && root.cloudShareTargetAvailable("webdav")
                icon.source: AppTheme.icon("cloud.svg")
                text: lang.language === "tr" ? "WebDAV'a gönder" : "Send to WebDAV"
                onTriggered: root.sendSelectionToConfiguredCloud("webdav", root.localUploadSelectionUrls())
            }

            GMenuSeparator {
                visible: shareMenu.hasCloudTarget
                         && (fileOps.kdeConnectAvailable || fileOps.bluetoothAvailable
                             || fileOps.emailShareAvailable)
            }

            Instantiator {
                model: fileOps.kdeConnectDevices
                delegate: GMenuItem {
                    required property var modelData
                    icon.name: "kdeconnect"
                    text: lang.language === "tr"
                          ? "KDE Connect ile " + modelData.name + "'e gönder"
                          : "Send to " + modelData.name + " with KDE Connect"
                    onTriggered: fileOps.shareViaKdeConnect(root.localUploadSelectionUrls(), modelData.id)
                }
                // Two vault actions and their separator precede the original
                // nine cloud/separator slots in this menu.
                onObjectAdded: function(index, object) { shareMenu.insertItem(index + 12, object) }
                onObjectRemoved: function(index, object) { shareMenu.removeItem(object) }
            }

            GMenuItem {
                visible: fileOps.kdeConnectAvailable && fileOps.kdeConnectDevices.length === 0
                icon.name: "kdeconnect"
                enabled: false
                text: lang.language === "tr" ? "Bağlı KDE Connect cihazı yok" : "No connected KDE Connect device"
            }

            GMenuItem {
                visible: fileOps.bluetoothAvailable && !shareMenu.hasDirectory
                icon.name: "preferences-system-bluetooth"
                text: lang.language === "tr" ? "Bluetooth ile gönder…" : "Send via Bluetooth…"
                onTriggered: fileOps.shareViaBluetooth(root.localUploadSelectionUrls())
            }

            GMenuItem {
                visible: fileOps.emailShareAvailable && !shareMenu.hasDirectory
                icon.name: "mail-send"
                text: lang.language === "tr" ? "E-posta ile gönder…" : "Send via Email…"
                onTriggered: fileOps.shareViaEmail(root.localUploadSelectionUrls())
            }

            GMenuSeparator { visible: root.selectedCount === 1 }

            GMenuItem {
                visible: root.selectedCount === 1
                icon.source: AppTheme.icon("edit-copy.svg")
                text: lang.language === "tr" ? "Yolu kopyala" : "Copy Path"
                onTriggered: {
                    fileOps.copyLocationToClipboard(root.selectedUrl)
                    root.requestToast(lang.language === "tr" ? "Yol kopyalandı" : "Path copied")
                }
            }
        }

        GMenu {
            id: applicationServiceMenu
            closePolicy: Popup.CloseOnEscape
            icon.name: "system-run"
            title: lang.t("application_actions")
            enabled: serviceMenuModel.count > 0 && root.submenuActivationReady
            // Hide only the parent menu's entry. Binding Popup.visible would OPEN
            // this submenu by itself whenever the next selection's actions load
            // (e.g. right-clicking another file while a menu is still open).
            menuEntryVisible: serviceMenuModel.count > 0

            Instantiator {
                model: serviceMenuModel
                delegate: GMenuItem {
                    required property int index
                    required property string label
                    required property string actionKey
                    required property string iconName
                    required property bool favorite
                    preserveIconColors: true
                    icon.source: AppTheme.systemIcon(iconName || "system-run")
                    text: label
                    favoriteActionVisible: true
                    favoriteActionChecked: favorite
                    onFavoriteActionClicked: serviceMenuModel.toggleFavoriteKey(actionKey)
                    onTriggered: serviceMenuModel.triggerKey(actionKey)
                }
                onObjectAdded: function(index, object) { applicationServiceMenu.insertItem(index, object) }
                onObjectRemoved: function(index, object) { applicationServiceMenu.removeItem(object) }
            }
        }

        GMenu {
            id: compressMenu
            closePolicy: Popup.CloseOnEscape
            icon.source: AppTheme.icon("archive.svg")
            title: lang.t("compress")
            property var sourceUrls: root.itemMenuLive ? root.compressionSelectionUrls() : []
            enabled: sourceUrls.length > 0
                     && sourceUrls.length === root.selectedCount
            GMenuItem { icon.source: AppTheme.icon("archive.svg"); text: "Zip"; onTriggered: fileOps.compressItems(root.compressionSelectionUrls(), "zip") }
            GMenuItem { icon.source: AppTheme.icon("archive.svg"); text: "7z"; onTriggered: fileOps.compressItems(root.compressionSelectionUrls(), "7z") }
            GMenuItem {
                objectName: "compressEncryptedAction"
                icon.source: AppTheme.icon("lock.svg")
                text: lang.t("compress_encrypted")
                onTriggered: encryptedArchiveDialog.openFor(root.compressionSelectionUrls())
            }
            GMenuSeparator {}
            GMenuItem { icon.source: AppTheme.icon("archive.svg"); text: "Tar"; onTriggered: fileOps.compressItems(root.compressionSelectionUrls(), "tar") }
            GMenuItem { icon.source: AppTheme.icon("archive.svg"); text: "Tar.gz"; onTriggered: fileOps.compressItems(root.compressionSelectionUrls(), "tar.gz") }
            GMenuItem { icon.source: AppTheme.icon("archive.svg"); text: "Tar.bz2"; onTriggered: fileOps.compressItems(root.compressionSelectionUrls(), "tar.bz2") }
            GMenuItem { icon.source: AppTheme.icon("archive.svg"); text: "Tar.xz"; onTriggered: fileOps.compressItems(root.compressionSelectionUrls(), "tar.xz") }
            GMenuItem { icon.source: AppTheme.icon("archive.svg"); text: "Tar.zst"; onTriggered: fileOps.compressItems(root.compressionSelectionUrls(), "tar.zst") }
        }

        GMenuSeparator { visible: root.selectedIsArchive }

        GMenuItem {
            visible: root.selectedIsArchive
            icon.source: AppTheme.icon("archive.svg")
            text: lang.language === "tr" ? "Buraya çıkar" : "Extract here"
            onTriggered: {
                const destination = root.isCategoryLocation
                        ? String(fileOps.navigationTarget(root.selectedUrl, root.selectedLocalPath).parentLocation)
                        : directory.location
                if (!root.isCategoryLocation) root.armResultSelectionForChangedItems(destination)
                if (destination.length) fileOps.extractArchive(root.selectedUrl, destination, false)
            }
        }
        GMenuItem {
            visible: root.selectedIsArchive
            icon.source: AppTheme.icon("archive.svg")
            text: lang.language === "tr" ? "Adıyla yeni dizine çıkar" : "Extract to named folder"
            onTriggered: {
                const destination = root.isCategoryLocation
                        ? String(fileOps.navigationTarget(root.selectedUrl, root.selectedLocalPath).parentLocation)
                        : directory.location
                if (!root.isCategoryLocation) root.armResultSelectionForChangedItems(destination)
                if (destination.length) fileOps.extractArchive(root.selectedUrl, destination, true)
            }
        }
        GMenuItem {
            visible: root.selectedIsArchive
            icon.source: AppTheme.icon("archive.svg")
            text: lang.language === "tr" ? "Dizine çıkar…" : "Extract to folder…"
            onTriggered: {
                root.pendingArchiveUrl = root.selectedUrl
                archiveDestinationDialog.open()
            }
        }

        GMenuSeparator { visible: root.selectedCanMountImage }

        GMenuItem {
            objectName: "mountDiskImageAction"
            visible: root.selectedCanMountImage && !root.selectedImageMounted
            enabled: !root.selectedImageBusy
            icon.source: AppTheme.icon("drive.svg")
            text: root.selectedImageBusy ? lang.t("image_mounting") : lang.t("mount_image")
            onTriggered: DiskImages.mountImage(root.selectedLocalPath)
        }
        GMenuItem {
            objectName: "unmountDiskImageAction"
            visible: root.selectedCanMountImage && root.selectedImageMounted
            enabled: !root.selectedImageBusy
            icon.source: AppTheme.icon("drive.svg")
            text: root.selectedImageBusy ? lang.t("image_unmounting") : lang.t("unmount_image")
            onTriggered: DiskImages.unmountImage(root.selectedLocalPath)
        }

        GMenuItem {
            visible: root.selectedCount === 1 && root.selectedIsDir
            icon.source: AppTheme.icon("favorite.svg")
            text: favoritesModel.contains(root.selectedUrl) ? lang.t("remove_favorite") : lang.t("add_favorite")
            onTriggered: {
                if (favoritesModel.contains(root.selectedUrl))
                    favoritesModel.removeFavorite(root.selectedUrl)
                else
                    favoritesModel.addFavorite(root.selectedUrl)
            }
        }

        GMenu {
            id: fileActionsMenu
            closePolicy: Popup.CloseOnEscape
            icon.source: AppTheme.icon("menu-action.svg")
            title: lang.language === "tr" ? "Eylemler" : "Actions"
            enabled: root.selectedCount > 0 && root.submenuActivationReady

            GMenuItem {
                icon.source: AppTheme.icon("edit-copy.svg")
                text: lang.t("copy_to")
                onTriggered: {
                    root.actionMode = "copy"
                    if (root.selectedIsCloud) {
                        root.drivePickerAction = "copy"
                        driveFolderPickerModel.location = directory.location
                        driveFolderPicker.open()
                    } else {
                        destinationInput.text = root.isCategoryLocation
                                                ? String(fileOps.navigationTarget(root.selectedUrl, root.selectedLocalPath).parentLocation || root.homeLocation)
                                                : directory.parentLocation
                        destinationDialog.open()
                    }
                }
            }

            GMenuItem {
                icon.name: "go-jump"
                text: lang.t("move_to")
                onTriggered: {
                    root.actionMode = "move"
                    if (root.selectedIsCloud) {
                        root.drivePickerAction = "move"
                        driveFolderPickerModel.location = directory.location
                        driveFolderPicker.open()
                    } else {
                        destinationInput.text = root.isCategoryLocation
                                                ? String(fileOps.navigationTarget(root.selectedUrl, root.selectedLocalPath).parentLocation || root.homeLocation)
                                                : directory.parentLocation
                        destinationDialog.open()
                    }
                }
            }
        }

        GMenuSeparator {}

        GMenuItem {
            visible: root.isTrashLocation && root.selectedCount > 0
            icon.name: "edit-undo"
            text: lang.language === "tr" ? "Eski konumuna taşı" : "Restore to former location"
            onTriggered: fileOps.restoreFromTrash(root.selectedUrls)
        }

        GMenuItem {
            icon.source: AppTheme.icon("delete.svg")
            text: (root.isTrashLocation || root.contextShiftDelete)
                  ? lang.t("delete_permanently") : lang.t("move_trash")
            shortcutAction: (root.isTrashLocation || root.contextShiftDelete) ? "delete" : "trash"
            enabled: root.selectedCount > 0
            onTriggered: {
                if (root.isTrashLocation || root.contextShiftDelete)
                    root.deleteSelection()
                else
                    root.trashSelection()
            }
        }
        GitActionsMenu {
            id: itemGitMenu
            closePolicy: Popup.CloseOnEscape
            controller: contextGit
            lang: root.lang
            onRequested: function(action, source) { root.openGitAction(action, source) }
        }
        GMenuSeparator { visible: root.selectedCount > 0 }

        GMenuItem {
            visible: root.selectedCount > 0
            icon.source: AppTheme.icon("properties.svg")
            text: lang.t("properties"); shortcutAction: "properties"
            onTriggered: root.openPropertiesForSelection()
        }
    }

    GMenu {
        id: backgroundContextMenu
        objectName: "backgroundContextMenu"
        maximumPopupHeight: Math.max(180, Math.min(620, root.height - 24))
        parent: root
        // The dedicated GPopupDismissHandler closes this menu on release
        // without interfering with the three-dot toolbar button's press.
        closePolicy: Popup.CloseOnEscape
        onOpened: {
                backgroundGitMenu.close()
                if (AppTheme.gitEnabled && !contextGit.busy) contextGit.setContext(root.currentLocation)
                sortMenu.close()
                newItemMenu.close()
        }
        onClosed: {
                backgroundGitMenu.close()
                root.releaseGitMenuContext()
                sortMenu.close()
                newItemMenu.close()
        }

        GMenu {
            id: newItemMenu
            icon.source: AppTheme.icon("plus.svg")
            closePolicy: Popup.CloseOnEscape
            title: lang.language === "tr" ? "Yeni" : "New"
            enabled: !root.isCategoryLocation && !root.isTrashLocation

            GMenuItem {
                icon.source: AppTheme.icon("folder.svg")
                text: lang.t("new_folder")
                shortcutAction: "new_folder"
                onTriggered: root.showNewFolderDialog()
            }
            GMenuItem {
                visible: !root.isCloudUrl(directory.location)
                icon.source: AppTheme.icon("file.svg")
                text: lang.language === "tr" ? "Yeni dosya…" : "New file…"
                shortcutAction: "new_file"
                onTriggered: root.showNewFileDialog()
            }
            GMenuSeparator { visible: root.currentLocationIsLocal }
            GMenuItem {
                visible: root.currentLocationIsLocal
                icon.name: "insert-link"
                text: lang.language === "tr" ? "Yeni symlink…" : "New symlink…"
                onTriggered: root.showNewSymlinkDialog()
            }
            GMenuItem {
                visible: root.currentLocationIsLocal
                icon.name: "insert-link"
                text: lang.language === "tr" ? "Yeni hardlink…" : "New hardlink…"
                onTriggered: root.showNewHardlinkDialog()
            }
        }

        GMenuItem {
            visible: !root.isCloudUrl(directory.location) && !root.isCategoryLocation
            icon.source: AppTheme.icon("edit-paste.svg")
            text: (lang.language === "tr" ? "Yapıştır" : "Paste"); shortcutAction: "paste"
            enabled: fileOps.canPaste
            onTriggered: root.pasteHere()
        }

        GMenuItem {
            visible: root.isCloudUrl(directory.location)
            icon.name: "document-send"
            text: lang.language === "tr" ? "Dosya yükle…" : "Upload file…"
            onTriggered: cloudUploadDialog.open()
        }

        GMenuItem {
            visible: root.administratorUrlForCurrentLocation().length > 0
            icon.source: AppTheme.icon("root.svg")
            text: lang.t("open_as_administrator")
            onTriggered: {
                const adminUrl = root.administratorUrlForCurrentLocation()
                if (adminUrl.length > 0)
                    root.requestNewTab(adminUrl)
            }
        }

        GMenuItem {
            objectName: "backgroundOpenTerminalAction"
            icon.source: AppTheme.icon(root.externalTerminalMode ? "terminal-external.svg" : "menu-terminal.svg")
            visible: root.currentLocationIsLocal && !root.isCategoryLocation
            text: root.terminalMenuText()
            shortcutAction: root.externalTerminalMode ? "terminal" : "terminal_panel"
            onTriggered: root.openTerminalFromMenu(directory.location)
        }
        GMenuSeparator {}
        GMenuItem { icon.name: "edit-select-all"; text: lang.t("select_all"); shortcutAction: "select_all"; onTriggered: root.selectAll() }
        GMenuItem { icon.name: "edit-select-none"; text: lang.t("clear_selection"); shortcutAction: "clear_selection"; enabled: root.selectedCount > 0; onTriggered: root.clearSelection() }

        GMenuSeparator {}

        GMenu {
            id: sortMenu
            icon.name: "view-sort-ascending"
            closePolicy: Popup.CloseOnEscape
            title: lang.t("sort_by")
            GMenuItem { text: lang.t("sort_name"); checkable: true; checked: directory.sortMode === "name"; onTriggered: directory.sortMode = "name" }
            GMenuItem { text: lang.t("sort_date"); checkable: true; checked: directory.sortMode === "date"; onTriggered: directory.sortMode = "date" }
            GMenuItem {
                text: root.categoryKey === "videos" && root.dlnaViewActive && lang.language === "tr"
                      ? "Son eklenen" : lang.t("sort_created")
                checkable: true
                checked: directory.sortMode === "created"
                onTriggered: {
                    directory.sortMode = "created"
                    if (root.categoryKey === "videos" && root.dlnaViewActive)
                        directory.sortAscending = false
                }
            }
            GMenuItem {
                objectName: "sortAddedItem"
                // Arrival time is known for indexed category rows only.
                visible: root.isCategoryLocation && !root.dlnaViewActive
                text: lang.t("sort_added")
                checkable: true
                checked: directory.sortMode === "added"
                onTriggered: directory.sortMode = "added"
            }
            GMenuItem { text: lang.t("sort_size"); checkable: true; checked: directory.sortMode === "size"; onTriggered: directory.sortMode = "size" }
            GMenuItem { text: lang.t("sort_type"); checkable: true; checked: directory.sortMode === "type"; onTriggered: directory.sortMode = "type" }
            GMenuSeparator {}
            GMenuItem { text: lang.t("ascending"); checkable: true; checked: directory.sortAscending; onTriggered: directory.sortAscending = true }
            GMenuItem { text: lang.t("descending"); checkable: true; checked: !directory.sortAscending; onTriggered: directory.sortAscending = false }
            GMenuSeparator { visible: timelineMenuItem.visible }
            GMenuItem {
                id: timelineMenuItem
                objectName: "categoryTimelineToggle"
                visible: root.isCategoryLocation && root.categoryKey !== "music" && !root.dlnaViewActive
                text: lang.language === "tr" ? "Zaman çizelgesi" : "Timeline"
                checkable: true
                checked: AppTheme.categoryTimelineVisible
                onTriggered: AppTheme.setCategoryTimelineVisible(!AppTheme.categoryTimelineVisible)
            }
        }

        GMenuSeparator {}
        GitActionsMenu {
            id: backgroundGitMenu
            controller: contextGit
            lang: root.lang
            onRequested: function(action, source) { root.openGitAction(action, source) }
        }
        GMenuItem { icon.source: AppTheme.icon("refresh.svg"); text: lang.t("refresh"); onTriggered: root.refreshDirectory() }
    }

    GModalPopup {
        id: openWithPopup
        objectName: "openWithPopup"
        property var choices: []
        function reload() { choices = openWithModel.applicationChoices(openWithFilter.text) }
        function launch(desktopEntry) {
            openWithModel.openWith(desktopEntry)
            close()
        }
        // Enter opens the first application that is left in the list.
        function launchFirst() {
            for (let i = 0; i < choices.length; ++i) {
                if (!choices[i].header) {
                    launch(choices[i].desktopEntry)
                    return
                }
            }
        }
        parent: Overlay.overlay
        modal: true
        focus: true
        anchors.centerIn: parent
        width: 460
        height: Math.min(560, parent ? parent.height - 40 : 560)
        padding: 18
        background: GModalSurface { }
        onAboutToShow: {
            openWithFilter.text = ""
            reload()
            openWithList.positionViewAtBeginning()
        }
        onOpened: openWithFilter.forceActiveFocus()
        onClosed: choices = []

        ColumnLayout {
            anchors.fill: parent
            spacing: 12

            GText { text: lang.t("open_with"); basePixelSize: 17; baseBold: true; baseColor: AppTheme.text }
            GText {
                text: root.selectedCount > 1
                      ? (lang.language === "tr" ? root.selectedCount + " öğe seçili" : root.selectedCount + " items selected")
                      : root.selectedName
                baseColor: AppTheme.textMuted
                basePixelSize: 11
                elide: Text.ElideMiddle
                Layout.fillWidth: true
            }

            GTextField {
                id: openWithFilter
                objectName: "openWithFilter"
                Layout.fillWidth: true
                Layout.preferredHeight: 36
                placeholderText: lang.language === "tr" ? "Uygulama ara…" : "Search applications…"
                onTextEdited: {
                    openWithPopup.reload()
                    openWithList.positionViewAtBeginning()
                }
                onAccepted: openWithPopup.launchFirst()
            }

            ListView {
                id: openWithList
                objectName: "openWithList"

                GPopupWheelScroll {
                    parent: openWithList
                    anchors.fill: parent
                    view: openWithList
                    scrollbar: openWithList.ScrollBar.vertical
                }
                ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }
                Layout.fillWidth: true
                Layout.fillHeight: true
                model: openWithPopup.choices
                spacing: 5
                clip: true
                delegate: Item {
                    id: openWithRow
                    required property var modelData
                    width: openWithList.width - 12
                    height: modelData.header ? 26 : 48

                    GText {
                        visible: openWithRow.modelData.header
                        anchors.left: parent.left
                        anchors.leftMargin: 4
                        anchors.verticalCenter: parent.verticalCenter
                        text: openWithRow.modelData.name === "recommended"
                              ? (lang.language === "tr" ? "Önerilen uygulamalar" : "Recommended applications")
                              : (lang.language === "tr" ? "Tüm uygulamalar" : "All applications")
                        baseColor: AppTheme.textMuted
                        basePixelSize: 11
                        baseBold: true
                    }
                    GButton {
                        visible: !openWithRow.modelData.header
                        anchors.fill: parent
                        HoverHandler { cursorShape: Qt.PointingHandCursor }
                        onClicked: openWithPopup.launch(openWithRow.modelData.desktopEntry)
                        background: Rectangle { radius: 10; color: parent.hovered ? AppTheme.accentSoft : AppTheme.surfaceRaised; border.color: AppTheme.border }
                        contentItem: RowLayout {
                            spacing: 10
                            CrispIcon {
                                Layout.preferredWidth: 26
                                Layout.preferredHeight: 26
                                source: openWithRow.modelData.header ? ""
                                        : AppTheme.systemIcon(openWithRow.modelData.iconName || "application-x-executable")
                                fillMode: Image.PreserveAspectFit
                                asynchronous: true
                            }
                            GText { text: openWithRow.modelData.name; baseColor: AppTheme.text; basePixelSize: 12; Layout.fillWidth: true; elide: Text.ElideRight }
                            GText { visible: !!openWithRow.modelData.isDefault; text: lang.t("default_app"); baseColor: AppTheme.accent; basePixelSize: 9; baseBold: true }
                        }
                    }
                }
            }

            GText {
                visible: openWithPopup.choices.length === 0
                text: lang.language === "tr" ? "Uygulama bulunamadı." : "No applications found."
                baseColor: AppTheme.textMuted
                basePixelSize: 11
            }

            GModalButton {
                Layout.alignment: Qt.AlignRight
                text: lang.t("cancel")
                onClicked: openWithPopup.close()
            }
        }
    }

    GModalPopup {
        id: propertiesDialog
        objectName: "filePropertiesDialog"
        property var selectionUrls: []
        readonly property bool multiple: selectionUrls.length > 1
        readonly property bool localSelection: fileProperties.allLocal
        readonly property bool hasFolders: multiple ? fileProperties.selectedFolders > 0 : root.selectedIsDir
        // A direct measurement is under way: show what it has found so far.
        readonly property bool measured: !FolderSizes.enabled && fileProperties.fileCount + fileProperties.folderCount > 0
        readonly property string keepExisting: lang.language === "tr" ? "Mevcut değerleri koru" : "Keep existing values"
        property int permissionMask: 0
        property bool modeEdited: false
        readonly property bool validMode: (!modeEdited || permissionModeInput.acceptableInput)
            && permissionOwnerPicker.acceptableInput && permissionGroupPicker.acceptableInput
        property int permissionDraft: 0
        property string ownerDraft: ""
        property string groupDraft: ""
        property bool recursiveDraft: false
        property bool administratorDraft: false
        property var ownerChoices: []
        property var groupChoices: []
        readonly property bool canEditAccess: !fileProperties.accessBusy
                && localSelection && fileProperties.linkType !== "symlink"
                && (fileProperties.permissionsEditable || administratorDraft)
        readonly property bool permissionsDirty: multiple
                ? ((permissionMask & fileProperties.mixedPermissionMask) !== 0
                   || ((permissionDraft ^ fileProperties.permissionMode) & permissionMask) !== 0
                   || ownerDraft.length > 0 || groupDraft.length > 0)
                : permissionDraft !== fileProperties.permissionMode
                  || ownerDraft !== fileProperties.ownerName || groupDraft !== fileProperties.groupName || recursiveDraft
        function reloadAccessChoices() {
            ownerChoices = fileProperties.availableOwners(administratorDraft)
            groupChoices = fileProperties.availableGroups(administratorDraft)
            if (multiple) {
                ownerChoices = [keepExisting].concat(ownerChoices)
                groupChoices = [keepExisting].concat(groupChoices)
            }
            if (ownerChoices.indexOf(ownerDraft) < 0) ownerDraft = multiple ? "" : fileProperties.ownerName
            if (groupChoices.indexOf(groupDraft) < 0) groupDraft = multiple ? "" : fileProperties.groupName
        }
        function resetAccessDraft() {
            permissionDraft = fileProperties.permissionMode
            permissionMask = 0
            modeEdited = false
            ownerDraft = multiple ? "" : fileProperties.ownerName
            groupDraft = multiple ? "" : fileProperties.groupName
            reloadAccessChoices()
            permissionModeInput.syncModeText()
        }
        function applyAccessDraft() {
            if (!canEditAccess || !permissionsDirty || !validMode) return
            if (multiple)
                fileProperties.applySelectionAccess(permissionDraft, permissionMask, ownerDraft, groupDraft, recursiveDraft, administratorDraft)
            else
                fileProperties.applyAccess(permissionDraft, ownerDraft, groupDraft, recursiveDraft, administratorDraft)
        }
        onAdministratorDraftChanged: reloadAccessChoices()
        parent: Overlay.overlay
        modal: true
        focus: true
        anchors.centerIn: parent
        // Same breathing room as Settings when the window is small.
        width: Math.min(880, Overlay.overlay.width - 48)
        height: Math.min(660, Overlay.overlay.height - 48)
        padding: 0
        // Tabs on the left, like Settings. Only tabs that apply are listed.
        property string currentTab: "general"
        readonly property var tabs: {
            const tr = lang.language === "tr"
            const list = [{id: "general", title: tr ? "Genel" : "General", icon: "info.svg",
                           subtitle: tr ? "Konum, boyut, tarihler ve tür" : "Location, size, dates and type"}]
            if (localSelection)
                list.push({id: "access", title: tr ? "İzinler" : "Permissions", icon: "lock.svg",
                           subtitle: tr ? "Erişim izinleri, sahip ve grup" : "Access permissions, owner and group"})
            if (localSelection && !multiple)
                list.push({id: "share", title: tr ? "Paylaşım" : "Sharing", icon: "menu-share.svg",
                           subtitle: tr ? "Ağ üzerinden Samba paylaşımı" : "Samba sharing on the network"})
            if (localSelection && fileProperties.linkType.length > 0)
                list.push({id: "link", title: tr ? "Bağlantı" : "Link", icon: "menu-link.svg",
                           subtitle: tr ? "Bağlantının hedefi" : "Where the link points"})
            if (localSelection && !multiple && !root.selectedIsDir)
                list.push({id: "checksums", title: tr ? "Sağlama Toplamları" : "Checksums", icon: "details.svg",
                           subtitle: tr ? "MD5, SHA ve BLAKE2 ile dosyayı doğrula" : "Verify the file with MD5, SHA and BLAKE2"})
            if (!multiple && !root.selectedIsDir)
                list.push({id: "app", title: tr ? "Uygulama" : "Application", icon: "menu-apps.svg",
                           subtitle: tr ? "Bu türü açan varsayılan uygulama" : "Default application for this type"})
            return list
        }
        readonly property var currentTabInfo: {
            for (let i = 0; i < tabs.length; ++i)
                if (tabs[i].id === currentTab) return tabs[i]
            return tabs[0]
        }
        onTabsChanged: if (!tabs.some(function(tab) { return tab.id === currentTab })) currentTab = "general"
        onCurrentTabChanged: { propertiesWheel.reset(); propertiesScroll.contentItem.contentY = 0 }
        // Switches to the tab that contains the given control.
        function showTabFor(item) {
            for (let entry = item; entry; entry = entry.parent) {
                if (entry.propertiesTab !== undefined) {
                    currentTab = entry.propertiesTab
                    return true
                }
            }
            return false
        }
        closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside
        onAboutToShow: {
            currentTab = "general"
            propertiesWheel.reset()
            recursiveDraft = false
            administratorDraft = false
            // A fast Properties click may arrive before the footer's debounce.
            // Start the shared source first so the dialog joins that one scan.
            if (directorySizeTimer.running && root.currentLocationIsLocal && !directory.loading) {
                directorySizeTimer.stop()
                root.directorySizeNeedsRefresh = false
                directoryProperties.inspectCached(directory.location)
            }
            fileProperties.inspectSelection(selectionUrls)
            resetAccessDraft()
            if (!multiple) openWithModel.setContext(root.selectedUrl, root.selectedMimeType)
            linkTargetInput.text = multiple ? "" : fileProperties.linkTarget
            Qt.callLater(function() {
                defaultAppCombo.currentIndex = openWithModel.indexForDesktopEntry(openWithModel.defaultDesktopEntry)
            })
        }
        onOpened: propertiesWheel.reset()
        onClosed: {
            propertiesTextEditMenu.close()
            propertiesWheel.reset(); fileProperties.cancelAccess(); fileProperties.cancelInspection()
        }
        background: GModalSurface { }

        Item {
            id: propertiesFrame
            anchors.fill: parent

            // Full-height side panel: what is selected, then the tabs.
            Item {
                id: propertiesSidePanel
                objectName: "filePropertiesSidePanel"
                anchors.left: parent.left
                anchors.top: parent.top
                anchors.bottom: parent.bottom
                width: Math.min(250, Math.max(200, propertiesFrame.width * 0.3))
                Item {
                    anchors.fill: parent
                    clip: true
                    Rectangle {
                        width: parent.width + 30
                        height: parent.height
                        radius: 26
                        color: AppTheme.dark ? Qt.rgba(1, 1, 1, 0.035)
                                             : Qt.rgba(AppTheme.accent.r, AppTheme.accent.g, AppTheme.accent.b, 0.045)
                    }
                }
                Rectangle {
                    anchors.top: parent.top; anchors.bottom: parent.bottom; anchors.right: parent.right
                    width: 1
                    color: AppTheme.dark ? Qt.rgba(1, 1, 1, 0.07) : Qt.rgba(0.05, 0.08, 0.19, 0.08)
                }

                ColumnLayout {
                    anchors.fill: parent
                    anchors.margins: 16
                    anchors.topMargin: 22
                    spacing: 3

                    Rectangle {
                        Layout.alignment: Qt.AlignHCenter
                        Layout.preferredWidth: 84
                        Layout.preferredHeight: 84
                        radius: 22
                        color: AppTheme.accentSoft
                        border.color: AppTheme.accentBorder
                        CrispIcon {
                            anchors.centerIn: parent
                            source: propertiesDialog.multiple ? AppTheme.icon("documents.svg") : root.iconForItem(root.selectedIsDir, root.selectedSuffix,
                                                     root.selectedIsDir && root.selectedLocalPath.length > 0
                                                     ? fileProperties.iconName : root.selectedSystemIconName,
                                                     root.selectedName)
                            width: 56
                            height: 56
                        }
                        MouseArea {
                            anchors.fill: parent
                            visible: !propertiesDialog.multiple && root.selectedIsDir && propertiesDialog.localSelection
                            cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                const title = lang.language === "tr" ? "Klasör ikonu seç" : "Choose folder icon"
                                const chosen = AppTheme.useSystemIcons
                                    ? iconPicker.chooseSystemIcon(AppTheme.iconPickerInitial(fileProperties.iconName || "folder"), title)
                                    : iconPicker.chooseIconFile(AppTheme.localIconSource(fileProperties.iconName), title)
                                if (chosen && chosen.length)
                                    fileProperties.setFolderIcon(chosen)
                            }
                        }
                        GToolTip {
                            visible: folderIconHover.hovered && !propertiesDialog.multiple && root.selectedIsDir && propertiesDialog.localSelection
                            text: lang.language === "tr" ? "İkonu değiştir" : "Change icon"
                        }
                        HoverHandler { id: folderIconHover }
                    }
                    GText {
                        Layout.fillWidth: true
                        Layout.topMargin: 10
                        horizontalAlignment: Text.AlignHCenter
                        text: propertiesDialog.multiple ? fileProperties.name : root.selectedName
                        baseColor: AppTheme.text
                        basePixelSize: 15
                        baseFontWeight: Font.DemiBold
                        wrapMode: Text.WrapAnywhere
                        maximumLineCount: 2
                        elide: Text.ElideMiddle
                    }
                    GText {
                        Layout.fillWidth: true
                        horizontalAlignment: Text.AlignHCenter
                        text: propertiesDialog.multiple && !propertiesDialog.localSelection
                                  ? (lang.language === "tr" ? "Uzak konumlardaki seçim" : "Selection from remote locations")
                                  : propertiesDialog.multiple
                                  ? (fileProperties.selectedFiles + (lang.language === "tr" ? " dosya · " : " files · ")
                                     + fileProperties.selectedFolders + (lang.language === "tr" ? " klasör" : " folders")
                                     + (fileProperties.selectedLinks ? " · " + fileProperties.selectedLinks + (lang.language === "tr" ? " bağlantı" : " links") : ""))
                                  : root.selectedIsDir
                                  ? (lang.language === "tr" ? "Klasör" : "Folder")
                                  : (root.selectedMimeType || (lang.language === "tr" ? "Dosya" : "File"))
                        baseColor: AppTheme.textMuted
                        basePixelSize: 11
                        wrapMode: Text.WordWrap
                        maximumLineCount: 2
                        elide: Text.ElideRight
                    }
                    GText {
                        Layout.fillWidth: true
                        visible: !propertiesDialog.multiple && root.selectedIsDir && propertiesDialog.localSelection
                        horizontalAlignment: Text.AlignHCenter
                        text: lang.language === "tr" ? "Değiştirmek için simgeye tıkla" : "Click the icon to change it"
                        baseColor: AppTheme.accent
                        basePixelSize: 9
                    }

                    Item { Layout.preferredHeight: 14 }

                    Repeater {
                        model: propertiesDialog.tabs
                        delegate: Rectangle {
                            id: propertiesTabEntry
                            required property var modelData
                            readonly property bool current: propertiesDialog.currentTab === modelData.id
                            objectName: "filePropertiesTab_" + modelData.id
                            Layout.fillWidth: true
                            implicitHeight: 38
                            radius: 11
                            color: current ? (AppTheme.dark ? Qt.rgba(1, 1, 1, 0.07) : Qt.rgba(1, 1, 1, 0.9))
                                           : (propertiesTabMouse.containsMouse ? AppTheme.surfaceHover : "transparent")
                            border.width: current ? 1 : 0
                            border.color: AppTheme.dark ? Qt.rgba(1, 1, 1, 0.08) : Qt.rgba(0.05, 0.08, 0.19, 0.08)
                            Rectangle {
                                visible: propertiesTabEntry.current
                                anchors.left: parent.left
                                anchors.leftMargin: 4
                                anchors.verticalCenter: parent.verticalCenter
                                width: 3; height: 16; radius: 2
                                color: AppTheme.accent
                            }
                            RowLayout {
                                anchors.fill: parent
                                anchors.leftMargin: 14
                                anchors.rightMargin: 10
                                spacing: 10
                                CrispIcon {
                                    Layout.preferredWidth: 18; Layout.preferredHeight: 18
                                    source: AppTheme.icon(propertiesTabEntry.modelData.icon,
                                                          propertiesTabEntry.current ? AppTheme.accent : AppTheme.textMuted)
                                }
                                GText {
                                    Layout.fillWidth: true
                                    text: propertiesTabEntry.modelData.title
                                    baseColor: propertiesTabEntry.current ? AppTheme.text : AppTheme.textMuted
                                    baseFontWeight: propertiesTabEntry.current ? Font.DemiBold : Font.Normal
                                    basePixelSize: 13
                                    elide: Text.ElideRight
                                }
                            }
                            MouseArea {
                                id: propertiesTabMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: propertiesDialog.currentTab = propertiesTabEntry.modelData.id
                            }
                        }
                    }
                    Item { Layout.fillHeight: true }
                }
            }

        ColumnLayout {
            anchors.left: propertiesSidePanel.right
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.bottom: parent.bottom
            anchors.leftMargin: 26
            anchors.rightMargin: 18
            anchors.topMargin: 22
            anchors.bottomMargin: 18
            spacing: 14

            GModalHeader {
                title: propertiesDialog.currentTabInfo.title
                subtitle: propertiesDialog.currentTabInfo.subtitle
                closeButtonName: "propertiesCloseButton"
                closeToolTip: lang.t("close")
                onCloseRequested: propertiesDialog.close()
            }

            ScrollView {
                id: propertiesScroll
                objectName: "filePropertiesScroll"
                Layout.fillWidth: true
                Layout.fillHeight: true
                clip: true
                contentWidth: availableWidth
                rightPadding: 12
                ScrollBar.vertical.policy: ScrollBar.AsNeeded

                ColumnLayout {
                    width: propertiesScroll.availableWidth
                    spacing: 14

                    Rectangle {
                        Layout.fillWidth: true
                        readonly property string propertiesTab: "general"
                        visible: propertiesDialog.currentTab === propertiesTab
                        Layout.preferredHeight: propertiesGrid.implicitHeight + 34
                        radius: 16
                        color: AppTheme.surfaceRaised
                        border.color: AppTheme.border

                        GridLayout {
                            id: propertiesGrid
                            anchors.fill: parent
                            anchors.margins: 17
                            columns: 2
                            columnSpacing: 18
                            rowSpacing: 12

                            GText { text: lang.t("location"); baseColor: AppTheme.textMuted; basePixelSize: 11; Layout.preferredWidth: 105 }
                            GText { text: propertiesDialog.multiple
                                   ? (fileProperties.commonLocation || (lang.language === "tr" ? "Farklı konumlar" : "Multiple locations"))
                                   : root.selectedLocalPath.length ? root.selectedLocalPath : root.selectedUrl; baseColor: AppTheme.text; basePixelSize: 11; Layout.fillWidth: true; elide: Text.ElideMiddle }

                            GText {
                                objectName: "propertiesSizeTitle"
                                // One file shows its length; a folder or a selection shows what it occupies.
                                text: propertiesDialog.localSelection && (propertiesDialog.multiple || root.selectedIsDir)
                                      ? (lang.language === "tr" ? "Diskteki boyut" : "Size on disk") : lang.t("size")
                                baseColor: AppTheme.textMuted; basePixelSize: 11
                            }
                            RowLayout {
                                Layout.fillWidth: true
                                spacing: 7
                                GBusyIndicator { visible: fileProperties.calculating && !fileProperties.statsAvailable; running: visible; Layout.preferredWidth: 18; Layout.preferredHeight: 18 }
                                GText {
                                    text: propertiesDialog.localSelection
                                          ? ((fileProperties.statsState === "unavailable" || fileProperties.statsState === "error"
                                              || fileProperties.statsState === "excluded" || fileProperties.statsState === "denied")
                                             && !fileProperties.statsAvailable
                                             ? (lang.language === "tr" ? "Kullanılamıyor" : "Unavailable")
                                             : fileProperties.calculating && !fileProperties.statsAvailable
                                             ? (propertiesDialog.measured
                                                ? "≥ " + fileProperties.formatBytes(fileProperties.totalSize)
                                                : lang.language === "tr" ? "Hesaplanıyor…" : "Calculating…")
                                             : ((fileProperties.calculating || fileProperties.statsState === "cached" || fileProperties.statsState === "unavailable") ? "≈ " : "")
                                                + fileProperties.formatBytes(fileProperties.totalSize))
                                          : propertiesDialog.multiple ? (lang.language === "tr" ? "Kullanılamıyor" : "Unavailable") : directory.formatBytes(root.selectedSize)
                                    baseColor: AppTheme.text; basePixelSize: 11
                                }
                            }

                            GText { visible: propertiesDialog.localSelection && (propertiesDialog.multiple || propertiesDialog.hasFolders); text: lang.language === "tr" ? "İçerik" : "Contents"; baseColor: AppTheme.textMuted; basePixelSize: 11 }
                            GText {
                                visible: propertiesDialog.localSelection && (propertiesDialog.multiple || propertiesDialog.hasFolders)
                                // Retain completed counters while the index validates metadata.
                                // A busy bit must not hide already available counts.
                                text: fileProperties.calculating && !fileProperties.statsAvailable && !propertiesDialog.measured ? "…" : (fileProperties.fileCount + (lang.language === "tr" ? " dosya · " : " files · ") + fileProperties.folderCount + (lang.language === "tr" ? " klasör" : " folders"))
                                baseColor: AppTheme.text; basePixelSize: 11
                            }

                            GText { visible: !propertiesDialog.multiple && propertiesDialog.localSelection; text: lang.language === "tr" ? "Oluşturma" : "Created"; baseColor: AppTheme.textMuted; basePixelSize: 11 }
                            GText { visible: !propertiesDialog.multiple && propertiesDialog.localSelection; text: fileProperties.created && !isNaN(fileProperties.created.getTime()) ? Qt.formatDateTime(fileProperties.created, "dd.MM.yyyy HH:mm") : "—"; baseColor: AppTheme.text; basePixelSize: 11 }

                            GText { visible: !propertiesDialog.multiple; text: lang.t("modified"); baseColor: AppTheme.textMuted; basePixelSize: 11 }
                            GText { visible: !propertiesDialog.multiple; text: root.selectedLocalPath.length > 0 && fileProperties.modified ? Qt.formatDateTime(fileProperties.modified, "dd.MM.yyyy HH:mm") : (root.selectedModified ? Qt.formatDateTime(root.selectedModified, "dd.MM.yyyy HH:mm") : "—"); baseColor: AppTheme.text; basePixelSize: 11 }

                            GText { visible: !propertiesDialog.multiple && propertiesDialog.localSelection; text: lang.language === "tr" ? "Son erişim" : "Last accessed"; baseColor: AppTheme.textMuted; basePixelSize: 11 }
                            GText { visible: !propertiesDialog.multiple && propertiesDialog.localSelection; text: fileProperties.accessed && !isNaN(fileProperties.accessed.getTime()) ? Qt.formatDateTime(fileProperties.accessed, "dd.MM.yyyy HH:mm") : "—"; baseColor: AppTheme.text; basePixelSize: 11 }

                            GText { visible: propertiesDialog.localSelection; text: lang.language === "tr" ? "İzinler" : "Permissions"; baseColor: AppTheme.textMuted; basePixelSize: 11 }
                            GText { visible: propertiesDialog.localSelection; text: fileProperties.permissionsText.length ? fileProperties.permissionsText : "—"; baseColor: AppTheme.text; basePixelSize: 11 }

                            GText { visible: !propertiesDialog.multiple; text: lang.t("mime_type"); baseColor: AppTheme.textMuted; basePixelSize: 11 }
                            GText { visible: !propertiesDialog.multiple; text: root.selectedMimeType || "—"; baseColor: AppTheme.text; basePixelSize: 11; Layout.fillWidth: true; elide: Text.ElideRight }
                        }
                    }

                    Rectangle {
                        readonly property string propertiesTab: "access"
                        visible: propertiesDialog.localSelection && propertiesDialog.currentTab === propertiesTab
                        Layout.fillWidth: true
                        Layout.preferredHeight: permissionsContent.implicitHeight + 32
                        radius: 16
                        color: AppTheme.surfaceRaised
                        border.color: AppTheme.border

                        ColumnLayout {
                            id: permissionsContent
                            objectName: "filePermissionEditor"
                            anchors.fill: parent
                            anchors.margins: 16
                            spacing: 10

                            RowLayout {
                                Layout.fillWidth: true
                                ColumnLayout {
                                    Layout.fillWidth: true
                                    spacing: 3
                                    GText { text: lang.language === "tr" ? "Sahibi" : "Owner"; baseColor: AppTheme.textMuted; basePixelSize: 10 }
                                    GAccountPicker {
                                        id: permissionOwnerPicker
                                        textEditMenu: propertiesTextEditMenu
                                        objectName: "permissionOwnerCombo"
                                        Layout.fillWidth: true
                                        implicitWidth: 160
                                        implicitHeight: 34
                                        model: propertiesDialog.ownerChoices
                                        value: propertiesDialog.ownerDraft
                                        allowKeep: propertiesDialog.multiple
                                        keepText: propertiesDialog.multiple
                                                  ? (fileProperties.ownerName || (lang.language === "tr" ? "Farklı" : "Mixed"))
                                                    + (lang.language === "tr" ? " · Koru" : " · Keep")
                                                  : (lang.language === "tr" ? "Kullanıcı ara…" : "Find a user…")
                                        Accessible.name: lang.language === "tr" ? "Sahibi" : "Owner"
                                        enabled: propertiesDialog.canEditAccess && count > 1
                                        onEdited: function(value) { propertiesDialog.ownerDraft = value }
                                    }
                                }
                                ColumnLayout {
                                    Layout.fillWidth: true
                                    spacing: 3
                                    GText { text: lang.language === "tr" ? "Grup" : "Group"; baseColor: AppTheme.textMuted; basePixelSize: 10 }
                                    GAccountPicker {
                                        id: permissionGroupPicker
                                        textEditMenu: propertiesTextEditMenu
                                        objectName: "permissionGroupCombo"
                                        Layout.fillWidth: true
                                        implicitWidth: 160
                                        implicitHeight: 34
                                        model: propertiesDialog.groupChoices
                                        value: propertiesDialog.groupDraft
                                        allowKeep: propertiesDialog.multiple
                                        keepText: propertiesDialog.multiple
                                                  ? (fileProperties.groupName || (lang.language === "tr" ? "Farklı" : "Mixed"))
                                                    + (lang.language === "tr" ? " · Koru" : " · Keep")
                                                  : (lang.language === "tr" ? "Grup ara…" : "Find a group…")
                                        Accessible.name: lang.language === "tr" ? "Grup" : "Group"
                                        enabled: propertiesDialog.canEditAccess && count > 1
                                        onEdited: function(value) { propertiesDialog.groupDraft = value }
                                    }
                                }
                                ColumnLayout {
                                    spacing: 3
                                    GText { text: lang.language === "tr" ? "İzin kodu" : "Mode"; baseColor: AppTheme.textMuted; basePixelSize: 10 }
                                    GTextField {
                                        id: permissionModeInput
                                        persistentSelection: true
                                        EditorContextMenu { menu: propertiesTextEditMenu }
                                        objectName: "permissionModeInput"
                                        Layout.preferredWidth: 76
                                        implicitHeight: 34
                                        leftPadding: 8
                                        rightPadding: 8
                                        horizontalAlignment: Text.AlignHCenter
                                        basePixelSize: 12
                                        baseFontFamily: "monospace"
                                        enabled: propertiesDialog.canEditAccess
                                        validator: RegularExpressionValidator { regularExpression: /0?[0-7]{3}/ }
                                        inputMethodHints: Qt.ImhDigitsOnly
                                        function syncModeText() {
                                            text = propertiesDialog.multiple && fileProperties.mixedPermissionMask && propertiesDialog.permissionMask !== 511
                                                 ? "" : "0" + propertiesDialog.permissionDraft.toString(8).padStart(3, "0")
                                        }
                                        placeholderText: lang.language === "tr" ? "Farklı" : "Mixed"
                                        Component.onCompleted: syncModeText()
                                        onTextEdited: {
                                            propertiesDialog.modeEdited = true
                                            if (acceptableInput) {
                                                propertiesDialog.permissionDraft = parseInt(text, 8)
                                                propertiesDialog.permissionMask = 511
                                            }
                                        }
                                        onActiveFocusChanged: if (!activeFocus) { syncModeText(); propertiesDialog.modeEdited = false }
                                        onAccepted: propertiesDialog.applyAccessDraft()
                                        Connections {
                                            target: propertiesDialog
                                            function onPermissionMaskChanged() {
                                                if (!permissionModeInput.activeFocus) permissionModeInput.syncModeText()
                                            }
                                            function onPermissionDraftChanged() {
                                                if (!permissionModeInput.activeFocus
                                                        || (permissionModeInput.acceptableInput
                                                            && parseInt(permissionModeInput.text, 8) !== propertiesDialog.permissionDraft))
                                                    permissionModeInput.syncModeText()
                                            }
                                        }
                                    }
                                }
                            }

                            Rectangle { Layout.fillWidth: true; Layout.preferredHeight: 1; color: AppTheme.border }

                            RowLayout {
                                Layout.fillWidth: true
                                spacing: 8
                                Item { Layout.preferredWidth: 100 }
                                Repeater {
                                    model: [lang.language === "tr" ? "Okuma" : "Read",
                                            lang.language === "tr" ? "Yazma" : "Write",
                                            propertiesDialog.multiple && propertiesDialog.hasFolders
                                                ? (lang.language === "tr" ? "Çalıştırma / Giriş" : "Execute / Enter")
                                                : root.selectedIsDir ? (lang.language === "tr" ? "Dizine girme" : "Enter folder")
                                                               : (lang.language === "tr" ? "Çalıştırma" : "Execute")]
                                    GText {
                                        required property string modelData
                                        Layout.fillWidth: true
                                        Layout.preferredWidth: 1
                                        text: modelData
                                        horizontalAlignment: Text.AlignHCenter
                                        baseColor: AppTheme.textMuted
                                        basePixelSize: 10
                                    }
                                }
                            }

                            Repeater {
                                model: [
                                    { label: lang.language === "tr" ? "Sahibi" : "Owner", key: "Owner", bits: [256, 128, 64] },
                                    { label: lang.language === "tr" ? "Grup" : "Group", key: "Group", bits: [32, 16, 8] },
                                    { label: lang.language === "tr" ? "Diğerleri" : "Others", key: "Other", bits: [4, 2, 1] }
                                ]
                                RowLayout {
                                    id: permissionRow
                                    required property var modelData
                                    Layout.fillWidth: true
                                    spacing: 8
                                    GText {
                                        Layout.preferredWidth: 100
                                        text: permissionRow.modelData.label
                                        baseColor: AppTheme.text
                                        basePixelSize: 11
                                    }
                                    Repeater {
                                        model: permissionRow.modelData.bits
                                        Item {
                                            required property int modelData
                                            required property int index
                                            Layout.fillWidth: true
                                            Layout.preferredWidth: 1
                                            Layout.preferredHeight: 30
                                            GCheckBox {
                                                objectName: "permission" + permissionRow.modelData.key + ["Read", "Write", "Execute"][parent.index]
                                                anchors.centerIn: parent
                                                width: 28
                                                enabled: propertiesDialog.canEditAccess
                                                tristate: propertiesDialog.multiple
                                                checkState: propertiesDialog.multiple
                                                            && (fileProperties.mixedPermissionMask & parent.modelData)
                                                            && !(propertiesDialog.permissionMask & parent.modelData)
                                                            ? Qt.PartiallyChecked
                                                            : (propertiesDialog.permissionDraft & parent.modelData) ? Qt.Checked : Qt.Unchecked
                                                nextCheckState: function() { return checkState === Qt.Checked ? Qt.Unchecked : Qt.Checked }
                                                Accessible.name: permissionRow.modelData.label + " "
                                                        + (lang.language === "tr" ? ["Okuma", "Yazma", root.selectedIsDir ? "Dizine girme" : "Çalıştırma"]
                                                                                  : ["Read", "Write", root.selectedIsDir ? "Enter folder" : "Execute"])[parent.index]
                                                onClicked: {
                                                    const bit = parent.modelData
                                                    const enabledBit = checkState === Qt.Checked
                                                    propertiesDialog.permissionMask |= bit
                                                    propertiesDialog.permissionDraft = enabledBit
                                                            ? propertiesDialog.permissionDraft | bit
                                                            : propertiesDialog.permissionDraft & ~bit
                                                }
                                            }
                                        }
                                    }
                                }
                            }

                            GCheckBox {
                                objectName: "allowFileExecution"
                                visible: !propertiesDialog.multiple && !root.selectedIsDir
                                Layout.fillWidth: true
                                text: lang.language === "tr" ? "Dosyanın program olarak çalıştırılmasına izin ver"
                                                             : "Allow executing this file as a program"
                                enabled: propertiesDialog.canEditAccess
                                checked: (propertiesDialog.permissionDraft & 73) !== 0
                                onToggled: {
                                    let mode = propertiesDialog.permissionDraft
                                    // Add execute only to owner and classes that can read the file.
                                    propertiesDialog.permissionDraft = checked
                                            ? mode | 64 | ((mode & 32) ? 8 : 0) | ((mode & 4) ? 1 : 0)
                                            : mode & ~73
                                }
                            }

                            GCheckBox {
                                objectName: "recursiveAccessPermissions"
                                visible: propertiesDialog.hasFolders
                                Layout.fillWidth: true
                                enabled: propertiesDialog.canEditAccess
                                text: lang.language === "tr" ? "Alt dosya ve klasörlere de uygula" : "Apply to enclosed files and folders"
                                checked: propertiesDialog.recursiveDraft
                                onToggled: propertiesDialog.recursiveDraft = checked
                            }

                            GText {
                                objectName: "folderTraversalWarning"
                                visible: propertiesDialog.hasFolders && (!propertiesDialog.multiple || (propertiesDialog.permissionMask & 73) === 73) && (propertiesDialog.permissionDraft & 73) === 0
                                Layout.fillWidth: true
                                text: lang.language === "tr"
                                      ? "Bu izinler klasöre girme hakkını kaldırır. Dosyalar boşalmaz; ancak içerikleri ve boyut bilgileri okunamaz. Klasörler için genellikle 0755 veya 0700 kullanılır."
                                      : "These permissions remove folder access. Files keep their contents, but their data and sizes cannot be read. Folders typically use 0755 or 0700."
                                baseColor: AppTheme.danger
                                basePixelSize: 10
                                wrapMode: Text.Wrap
                            }

                            GText {
                                objectName: "specialPermissionsHint"
                                Layout.fillWidth: true
                                text: fileProperties.specialPermissionsHint()
                                baseColor: AppTheme.textMuted
                                basePixelSize: 10
                                wrapMode: Text.Wrap
                            }

                            GCheckBox {
                                objectName: "administratorAccessPermissions"
                                Layout.fillWidth: true
                                enabled: fileProperties.administratorAvailable && !fileProperties.accessBusy
                                text: lang.language === "tr" ? "Yönetici yetkisi kullan" : "Use administrator authentication"
                                checked: propertiesDialog.administratorDraft
                                onToggled: propertiesDialog.administratorDraft = checked
                            }

                            RowLayout {
                                visible: fileProperties.accessBusy
                                Layout.fillWidth: true
                                GBusyIndicator { running: fileProperties.accessBusy; Layout.preferredWidth: 20; Layout.preferredHeight: 20 }
                                GText {
                                    Layout.fillWidth: true
                                    text: (lang.language === "tr" ? "Erişim ayarları uygulanıyor · " : "Applying access settings · ")
                                            + fileProperties.accessCompleted
                                            + (fileProperties.accessSkipped > 0 ? fileProperties.accessSkippedSummary() : "")
                                    baseColor: AppTheme.textMuted
                                    basePixelSize: 10
                                }
                            }

                            GText {
                                visible: fileProperties.accessError.length > 0
                                Layout.fillWidth: true
                                text: fileProperties.accessError
                                baseColor: AppTheme.danger
                                basePixelSize: 10
                                wrapMode: Text.Wrap
                            }

                            GText {
                                Layout.fillWidth: true
                                wrapMode: Text.Wrap
                                text: propertiesDialog.multiple
                                      ? (lang.language === "tr"
                                         ? "Yalnızca değiştirdiğin izinler, sahip ve grup seçili öğelere uygulanır. Çizgili kutular farklı izinleri gösterir. Sembolik bağlantılar ve özel dosyalar atlanır; sabit bağlantılar aynı inode izinlerini paylaşır. Özyinelemeli çalıştırma izni klasörlere ve zaten çalıştırılabilir dosyalara uygulanır. İçerik sayısı alt öğeleri de içerir."
                                         : "Only edited permissions, owner and group apply to the selected items. Dashed boxes indicate mixed permissions. Symbolic links and special files are skipped; hard links share inode permissions. Recursive execute applies to folders and files already executable. Contents includes descendants.")
                                      : fileProperties.linkType === "symlink"
                                      ? (lang.language === "tr" ? "Sembolik bağlantının izinleri değiştirilemez. Hedefin özelliklerini açabilirsin."
                                                               : "Symbolic link permissions cannot be edited. Open the target's properties instead.")
                                      : !fileProperties.administratorAvailable
                                        ? (lang.language === "tr" ? "Yöneticiyle değişiklik için kio-admin paketini kurabilirsin."
                                                                 : "Install kio-admin to enable administrator changes.")
                                      : !propertiesDialog.canEditAccess && !fileProperties.accessBusy
                                        ? (lang.language === "tr" ? "Bu öğenin izinlerini değiştirme yetkin yok."
                                                                 : "You do not have permission to change this item.")
                                        : fileProperties.linkType === "hardlink"
                                          ? (lang.language === "tr" ? "Sabit bağlantılar aynı dosya izinlerini paylaşır. Değişiklik diğer sabit bağlantılara da yansır."
                                                                   : "Hard links share the same file permissions. Changes also affect its other hard links.")
                                        : root.selectedIsDir
                                          ? (propertiesDialog.recursiveDraft
                                             ? (lang.language === "tr" ? "İzinler, sahip ve grup alt öğelere uygulanır. Çalıştırma izni klasörlere ve zaten çalıştırılabilir dosyalara uygulanır."
                                                                      : "Permissions, owner and group apply to descendants. Execute applies to folders and files already executable.")
                                             : (lang.language === "tr" ? "Dizine girme izni klasörü açmayı sağlar. Değişiklikler yalnızca bu klasöre uygulanır."
                                                                      : "Enter folder allows access to the directory. Changes apply only to this folder."))
                                          : (lang.language === "tr" ? "Değişiklikler Uygula düğmesiyle kaydedilir."
                                                                   : "Save your changes with Apply.")
                                baseColor: AppTheme.textMuted
                                basePixelSize: 10
                            }
                        }
                    }

                    SambaSharePanel {
                        textEditMenu: propertiesTextEditMenu
                        objectName: "sambaSharePanel"
                        property string propertiesTab: "share"
                        Layout.fillWidth: true
                        visible: propertiesDialog.localSelection && !propertiesDialog.multiple
                                 && propertiesDialog.currentTab === propertiesTab
                        // Stay loaded across tab switches while the dialog is open.
                        active: propertiesDialog.localSelection && !propertiesDialog.multiple && propertiesDialog.opened
                        folder: fileProperties.directory
                        location: fileProperties.path
                        lang: root.lang
                        onNotify: function(message) { root.requestToast(message) }
                    }

                    ChecksumPanel {
                        id: checksumPanel
                        objectName: "checksumPanel"
                        readonly property string propertiesTab: "checksums"
                        // Hashing starts once the tab is opened and stops when
                        // the dialog closes.
                        property bool visited: false
                        Layout.fillWidth: true
                        visible: propertiesDialog.currentTab === propertiesTab
                        onVisibleChanged: if (visible) visited = true
                        location: visited && propertiesDialog.opened && propertiesDialog.localSelection
                                  && !propertiesDialog.multiple && !root.selectedIsDir ? fileProperties.path : ""
                        fileSize: Number(fileProperties.totalSize || 0)
                        lang: root.lang
                        textEditMenu: propertiesTextEditMenu
                        onNotify: function(message) { root.requestToast(message) }
                        Connections {
                            target: propertiesDialog
                            function onClosed() { checksumPanel.visited = false }
                        }
                    }

                    Rectangle {
                        readonly property string propertiesTab: "link"
                        visible: propertiesDialog.localSelection && fileProperties.linkType.length > 0
                                 && propertiesDialog.currentTab === propertiesTab
                        Layout.fillWidth: true
                        Layout.preferredHeight: linkDetails.implicitHeight + 30
                        radius: 16
                        color: AppTheme.surfaceRaised
                        border.color: AppTheme.border

                        ColumnLayout {
                            id: linkDetails
                            anchors.fill: parent
                            anchors.margins: 15
                            spacing: 10

                            RowLayout {
                                Layout.fillWidth: true
                                GText {
                                    text: lang.language === "tr" ? "Tür" : "Type"
                                    baseColor: AppTheme.textMuted
                                    basePixelSize: 11
                                    Layout.preferredWidth: 105
                                }
                                GText {
                                    text: root.linkTypeText(fileProperties.linkType)
                                    baseColor: AppTheme.text
                                    basePixelSize: 11
                                    baseFontWeight: Font.DemiBold
                                    Layout.fillWidth: true
                                }
                            }

                            RowLayout {
                                visible: fileProperties.linkType === "hardlink"
                                Layout.fillWidth: true
                                GText { text: "Inode"; baseColor: AppTheme.textMuted; basePixelSize: 11; Layout.preferredWidth: 105 }
                                GText { text: String(fileProperties.inode); baseColor: AppTheme.text; basePixelSize: 11; Layout.fillWidth: true }
                            }
                            RowLayout {
                                visible: fileProperties.linkType === "hardlink"
                                Layout.fillWidth: true
                                GText { text: lang.language === "tr" ? "Bağ sayısı" : "Link count"; baseColor: AppTheme.textMuted; basePixelSize: 11; Layout.preferredWidth: 105 }
                                GText { text: String(fileProperties.linkCount); baseColor: AppTheme.text; basePixelSize: 11; Layout.fillWidth: true }
                            }

                            GText {
                                visible: fileProperties.linkType === "hardlink"
                                Layout.fillWidth: true
                                wrapMode: Text.WordWrap
                                text: lang.language === "tr"
                                      ? "Hardlink'in tek bir hedefi yoktur; tüm adlar aynı inode'a eşittir. Aşağıya başka bir dosya seçersen bu dizin girdisi o dosyanın inode'una yeniden bağlanır."
                                      : "A hard link has no single target; every name is an equal reference to the same inode. Enter another file below to re-link this directory entry to that file's inode."
                                baseColor: AppTheme.textFaint
                                basePixelSize: 10
                            }

                            RowLayout {
                                visible: fileProperties.linkType !== "hardlink"
                                Layout.fillWidth: true
                                GText { text: lang.language === "tr" ? "Hedef" : "Target"; baseColor: AppTheme.textMuted; basePixelSize: 11; Layout.preferredWidth: 105 }
                                GText {
                                    text: fileProperties.linkTarget.length ? fileProperties.linkTarget : "—"
                                    baseColor: AppTheme.text
                                    basePixelSize: 11
                                    Layout.fillWidth: true
                                    elide: Text.ElideMiddle
                                }
                            }

                            RowLayout {
                                visible: fileProperties.linkType === "symlink"
                                Layout.fillWidth: true
                                GText { text: lang.language === "tr" ? "Hedef durumu" : "Target status"; baseColor: AppTheme.textMuted; basePixelSize: 11; Layout.preferredWidth: 105 }
                                GText {
                                    text: fileProperties.linkTargetExists
                                          ? (lang.language === "tr" ? "Mevcut" : "Available")
                                          : (lang.language === "tr" ? "Bulunamadı / kırık bağlantı" : "Missing / broken link")
                                    baseColor: fileProperties.linkTargetExists ? AppTheme.success : AppTheme.danger
                                    basePixelSize: 11
                                    baseFontWeight: Font.DemiBold
                                }
                            }

                            GTextField {
                                id: linkTargetInput
                                objectName: "propertyLinkTargetInput"
                                persistentSelection: true
                                EditorContextMenu { menu: propertiesTextEditMenu }
                                Layout.fillWidth: true
                                placeholderText: fileProperties.linkType === "hardlink"
                                                 ? (lang.language === "tr" ? "Yeni bağlanacak dosyanın yolu" : "Path of the file to link to")
                                                 : (lang.language === "tr" ? "Yeni hedef konumu veya URL" : "New target path or URL")
                                selectByMouse: true
                            }

                            GModalButton {
                                Layout.alignment: Qt.AlignRight
                                primary: true
                                enabled: linkTargetInput.text.trim().length > 0
                                text: fileProperties.linkType === "hardlink"
                                      ? (lang.language === "tr" ? "Başka dosyaya bağla" : "Link to another file")
                                      : (lang.language === "tr" ? "Hedefi değiştir" : "Change target")
                                onClicked: {
                                    if (fileProperties.setLinkTarget(linkTargetInput.text)) {
                                        linkTargetInput.text = fileProperties.linkTarget
                                        directory.requestRefresh()
                                        root.requestToast(lang.language === "tr" ? "Bağlantı hedefi güncellendi." : "Link target updated.")
                                    }
                                }
                            }
                        }
                    }

                    Rectangle {
                        readonly property string propertiesTab: "app"
                        visible: !propertiesDialog.multiple && !root.selectedIsDir
                                 && propertiesDialog.currentTab === propertiesTab
                        Layout.fillWidth: true
                        Layout.preferredHeight: 128
                        radius: 16
                        color: AppTheme.surfaceRaised
                        border.color: AppTheme.border

                        ColumnLayout {
                            anchors.fill: parent
                            anchors.margins: 14
                            spacing: 10
                            GComboBox {
                                id: defaultAppCombo
                                Layout.fillWidth: true
                                model: openWithModel
                                textRole: "name"
                                valueRole: "desktopEntry"
                            }
                            GModalButton {
                                id: setDefaultButton
                                primary: true
                                Layout.fillWidth: true
                                enabled: defaultAppCombo.currentIndex >= 0
                                text: lang.t("set_default_app")
                                onClicked: {
                                    if (openWithModel.setDefaultApplication(defaultAppCombo.currentValue)) {
                                        root.requestToast(lang.t("default_app_changed"))
                                        propertiesDialog.close()
                                    }
                                }
                            }
                        }
                    }

                    Item { Layout.preferredHeight: 1 }
                }
            }

            GPopupWheelScroll {
                id: propertiesWheel
                parent: propertiesScroll
                anchors.fill: parent
                view: propertiesScroll.contentItem
                scrollbar: propertiesScroll.ScrollBar.vertical
                enabled: propertiesDialog.visible
            }

            RowLayout {
                Layout.fillWidth: true
                GText {
                    Layout.fillWidth: true
                    // The side panel already explains how to change a folder icon.
                    text: ""
                    baseColor: AppTheme.textFaint
                    basePixelSize: 9
                }
                GModalButton {
                    objectName: "applyFilePermissions"
                    // Only permissions are applied; keep it visible elsewhere while
                    // an unsaved permission draft exists.
                    visible: propertiesDialog.localSelection
                             && (propertiesDialog.currentTab === "access" || propertiesDialog.permissionsDirty)
                    enabled: propertiesDialog.canEditAccess && propertiesDialog.permissionsDirty && propertiesDialog.validMode
                    primary: true
                    text: lang.language === "tr" ? "Uygula" : "Apply"
                    onClicked: propertiesDialog.applyAccessDraft()
                }
                GModalButton {
                    visible: fileProperties.accessBusy
                    text: lang.language === "tr" ? "İptal" : "Cancel"
                    onClicked: fileProperties.cancelAccess()
                }
                GModalButton {
                    id: propertiesDoneButton
                    text: lang.t("close")
                    onClicked: propertiesDialog.close()
                }
            }
        }
        }
    }

    GModalPopup {
        id: renameDialog
        objectName: "renameDialog"
        property bool batchMode: false
        property var targetUrls: []
        property string errorText: ""
        parent: Overlay.overlay
        modal: true
        focus: true
        anchors.centerIn: parent
        width: Math.min(520, Overlay.overlay.width - 40)
        height: batchMode ? 410 : 250
        padding: 22
        closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside
        background: GModalSurface { }
        ColumnLayout {
            anchors.fill: parent
            spacing: 14

            RowLayout {
                Layout.fillWidth: true
                spacing: 12
                Rectangle {
                    Layout.preferredWidth: 42
                    Layout.preferredHeight: 42
                    radius: 12
                    color: AppTheme.accentSoft
                    GText {
                        anchors.centerIn: parent
                        text: renameDialog.batchMode ? "#" : "✎"
                        baseColor: AppTheme.accent
                        basePixelSize: 20
                        baseBold: true
                    }
                }
                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: 2
                    GText {
                        text: renameDialog.batchMode
                              ? (lang.language === "tr" ? "Toplu yeniden adlandır" : "Batch rename")
                              : lang.t("rename")
                        baseColor: AppTheme.text
                        basePixelSize: 18
                        baseFontWeight: Font.DemiBold
                    }
                    GText {
                        text: renameDialog.batchMode
                              ? renameDialog.targetUrls.length + (lang.language === "tr" ? " öğe seçildi" : " items selected")
                              : root.selectedName
                        baseColor: AppTheme.textMuted
                        basePixelSize: 10
                        Layout.fillWidth: true
                        elide: Text.ElideMiddle
                    }
                }
            }

            GText {
                text: renameDialog.batchMode
                      ? (lang.language === "tr" ? "Ad kalıbı" : "Name pattern")
                      : (lang.language === "tr" ? "Yeni ad" : "New name")
                baseColor: AppTheme.textMuted
                basePixelSize: 10
                baseBold: true
            }
            GTextField {
                id: renameInput
                Layout.fillWidth: true
                selectByMouse: true
                onTextChanged: renameDialog.errorText = ""
                onAccepted: root.commitRename()
                background: Rectangle {
                    radius: 11
                    color: AppTheme.surfaceRaised
                    border.width: renameInput.activeFocus ? 2 : 1
                    border.color: renameInput.activeFocus ? AppTheme.accent : AppTheme.border
                }
            }

            RowLayout {
                visible: renameDialog.batchMode
                Layout.fillWidth: true
                GText {
                    text: lang.language === "tr" ? "Başlangıç numarası" : "Start number"
                    baseColor: AppTheme.textMuted
                    basePixelSize: 11
                    Layout.fillWidth: true
                }
                GSpinBox {
                    id: batchRenameStart
                    from: 0
                    to: 999999
                    value: 1
                    editable: true
                    Layout.preferredWidth: 120
                }
            }

            Rectangle {
                visible: renameDialog.batchMode
                Layout.fillWidth: true
                Layout.preferredHeight: 102
                radius: 13
                color: AppTheme.surfaceRaised
                border.color: AppTheme.border
                ColumnLayout {
                    anchors.fill: parent
                    anchors.margins: 12
                    spacing: 5
                    GText {
                        text: lang.language === "tr" ? "ÖNİZLEME" : "PREVIEW"
                        baseColor: AppTheme.textMuted
                        basePixelSize: 9
                        baseBold: true
                        baseLetterSpacing: 0.7
                    }
                    GText {
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        text: root.batchRenamePreviewText()
                        baseColor: AppTheme.text
                        basePixelSize: 10
                        lineHeight: 1.25
                        elide: Text.ElideRight
                    }
                }
            }

            GText {
                visible: renameDialog.batchMode
                text: lang.language === "tr"
                      ? "# numarayı gösterir; ### kullanırsan 001, 002 biçiminde ilerler. Dosya uzantıları korunur."
                      : "# inserts the number; ### produces 001, 002, and so on. File extensions are preserved."
                baseColor: AppTheme.textMuted
                basePixelSize: 9
                Layout.fillWidth: true
                wrapMode: Text.WordWrap
            }

            GText {
                visible: renameDialog.errorText.length > 0
                text: renameDialog.errorText
                baseColor: AppTheme.danger
                basePixelSize: 10
                Layout.fillWidth: true
                wrapMode: Text.WordWrap
            }

            Item { Layout.fillHeight: true }
            RowLayout {
                Layout.fillWidth: true
                Layout.alignment: Qt.AlignRight
                Item { Layout.fillWidth: true }
                GModalButton {
                    id: renameCancelButton
                    text: lang.t("cancel")
                    onClicked: renameDialog.close()
                }
                GModalButton {
                    id: renameSaveButton
                    primary: true
                    text: renameDialog.batchMode
                          ? (lang.language === "tr" ? "Tümünü yeniden adlandır" : "Rename all")
                          : lang.t("save")
                    enabled: renameInput.text.trim().length > 0
                    onClicked: root.commitRename()
                }
            }
        }
    }

    GModalPopup {
        id: newFolderDialog
        parent: Overlay.overlay
        modal: true
        focus: true
        anchors.centerIn: parent
        width: 360
        height: 170
        padding: 18
        background: GModalSurface { }

        function createFolder(allowHidden) {
            const folderName = newFolderInput.text.trim()
            if (!folderName.length)
                return false
            if (!allowHidden && root.needsHiddenNameConfirmation(folderName, "")) {
                root.requestHiddenNameConfirmation("create_folder", folderName, directory.location)
                return false
            }

            root.armResultSelectionForNames([folderName], directory.location)
            if (directory.location.startsWith("gdrive://")) {
                directory.googleCreateFolder(folderName)
                newFolderDialog.close()
            } else if (directory.location.startsWith("onedrive://")) {
                directory.oneDriveCreateFolder(folderName)
                newFolderDialog.close()
            } else if (fileOps.createFolder(directory.location, folderName)) {
                newFolderDialog.close()
            } else {
                root.clearPendingResultSelection()
                root.requestToast(lang.localizeMessage(fileOps.lastError))
                return false
            }
            return true
        }

        ColumnLayout {
            anchors.fill: parent
            spacing: 12
            GText { text: lang.t("new_folder"); basePixelSize: 16; baseBold: true; baseColor: AppTheme.text }
            GTextField {
                id: newFolderInput
                Layout.fillWidth: true
                onAccepted: newFolderDialog.createFolder()
            }
            Item { Layout.fillHeight: true }
            RowLayout {
                Layout.alignment: Qt.AlignRight
                GModalButton { text: lang.t("cancel"); onClicked: newFolderDialog.close() }
                GModalButton {
                    primary: true
                    text: lang.t("create")
                    enabled: newFolderInput.text.trim().length > 0
                    onClicked: newFolderDialog.createFolder()
                }
            }
        }
    }

    GModalPopup {
        id: newFileDialog
        parent: Overlay.overlay
        modal: true
        focus: true
        anchors.centerIn: parent
        width: 360
        height: 170
        padding: 18
        closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside
        background: GModalSurface { }

        function createFile(allowHidden) {
            const fileName = newFileInput.text.trim()
            if (!allowHidden && root.needsHiddenNameConfirmation(fileName, "")) {
                root.requestHiddenNameConfirmation("create_file", fileName, directory.location)
                return false
            }
            if (fileOps.createFile(directory.location, fileName)) {
                newFileDialog.close()
                return true
            }
            return false
        }

        ColumnLayout {
            anchors.fill: parent
            spacing: 12
            GText {
                text: lang.language === "tr" ? "Yeni dosya" : "New file"
                basePixelSize: 16
                baseBold: true
                baseColor: AppTheme.text
            }
            GTextField {
                id: newFileInput
                Layout.fillWidth: true
                onAccepted: newFileDialog.createFile()
            }
            Item { Layout.fillHeight: true }
            RowLayout {
                Layout.alignment: Qt.AlignRight
                GModalButton {
                    text: lang.t("cancel")
                    onClicked: newFileDialog.close()
                }
                GModalButton {
                    primary: true
                    text: lang.t("create")
                    onClicked: newFileDialog.createFile()
                }
            }
        }
    }

    GModalPopup {
        id: newSymlinkDialog
        property string destinationLocation: ""
        parent: Overlay.overlay
        modal: true
        focus: true
        anchors.centerIn: parent
        width: 460
        height: 245
        padding: 18
        closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside
        background: GModalSurface { }

        function createLink() {
            const name = newSymlinkNameInput.text.trim()
            const target = newSymlinkTargetInput.text.trim()
            if (!name.length || !target.length)
                return
            root.armResultSelectionForNames([name], destinationLocation)
            if (fileOps.createSymbolicLink(destinationLocation, name, target)) {
                newSymlinkDialog.close()
            } else {
                root.clearPendingResultSelection()
                root.requestToast(lang.localizeMessage(fileOps.lastError))
            }
        }

        ColumnLayout {
            anchors.fill: parent
            spacing: 10
            GText {
                text: lang.language === "tr" ? "Yeni symlink" : "New symlink"
                baseColor: AppTheme.text
                basePixelSize: 16
                baseBold: true
            }
            GTextField {
                id: newSymlinkNameInput
                Layout.fillWidth: true
                placeholderText: lang.language === "tr" ? "Bağlantı adı" : "Link name"
                onAccepted: newSymlinkDialog.createLink()
            }
            GTextField {
                id: newSymlinkTargetInput
                Layout.fillWidth: true
                placeholderText: lang.language === "tr" ? "Hedef yol (mutlak veya göreli)" : "Target path (absolute or relative)"
                onAccepted: newSymlinkDialog.createLink()
            }
            GText {
                Layout.fillWidth: true
                text: lang.language === "tr"
                      ? "Symlink dosya veya klasöre gidebilir; hedef henüz yoksa da oluşturulabilir."
                      : "A symlink may point to a file or folder, and the target may not exist yet."
                baseColor: AppTheme.textMuted
                basePixelSize: 10
                wrapMode: Text.WordWrap
            }
            Item { Layout.fillHeight: true }
            RowLayout {
                Layout.alignment: Qt.AlignRight
                GModalButton { text: lang.t("cancel"); onClicked: newSymlinkDialog.close() }
                GModalButton {
                    primary: true
                    text: lang.t("create")
                    enabled: newSymlinkNameInput.text.trim().length > 0 && newSymlinkTargetInput.text.trim().length > 0
                    onClicked: newSymlinkDialog.createLink()
                }
            }
        }
    }

    GModalPopup {
        id: newHardlinkDialog
        property string destinationLocation: ""
        parent: Overlay.overlay
        modal: true
        focus: true
        anchors.centerIn: parent
        width: 460
        height: 245
        padding: 18
        closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside
        background: GModalSurface { }

        function createLink() {
            const name = newHardlinkNameInput.text.trim()
            const target = newHardlinkTargetInput.text.trim()
            if (!name.length || !target.length)
                return
            root.armResultSelectionForNames([name], destinationLocation)
            if (fileOps.createHardLink(destinationLocation, name, target)) {
                newHardlinkDialog.close()
            } else {
                root.clearPendingResultSelection()
                root.requestToast(lang.localizeMessage(fileOps.lastError))
            }
        }

        ColumnLayout {
            anchors.fill: parent
            spacing: 10
            GText {
                text: lang.language === "tr" ? "Yeni hardlink" : "New hardlink"
                baseColor: AppTheme.text
                basePixelSize: 16
                baseBold: true
            }
            GTextField {
                id: newHardlinkNameInput
                Layout.fillWidth: true
                placeholderText: lang.language === "tr" ? "Bağlantı adı" : "Link name"
                onAccepted: newHardlinkDialog.createLink()
            }
            GTextField {
                id: newHardlinkTargetInput
                Layout.fillWidth: true
                placeholderText: lang.language === "tr" ? "Mevcut dosyanın yolu" : "Path to an existing file"
                onAccepted: newHardlinkDialog.createLink()
            }
            GText {
                Layout.fillWidth: true
                text: lang.language === "tr"
                      ? "Hardlink yalnız mevcut normal dosyaya ve aynı dosya sistemi içinde oluşturulabilir."
                      : "A hard link requires an existing regular file on the same filesystem."
                baseColor: AppTheme.textMuted
                basePixelSize: 10
                wrapMode: Text.WordWrap
            }
            Item { Layout.fillHeight: true }
            RowLayout {
                Layout.alignment: Qt.AlignRight
                GModalButton { text: lang.t("cancel"); onClicked: newHardlinkDialog.close() }
                GModalButton {
                    primary: true
                    text: lang.t("create")
                    enabled: newHardlinkNameInput.text.trim().length > 0 && newHardlinkTargetInput.text.trim().length > 0
                    onClicked: newHardlinkDialog.createLink()
                }
            }
        }
    }

    GModalPopup {
        id: driveFolderPicker
        parent: Overlay.overlay
        modal: true
        focus: true
        anchors.centerIn: parent
        width: 500
        height: 520
        padding: 18
        background: GModalSurface { }

        ColumnLayout {
            anchors.fill: parent
            spacing: 10
            GText {
                text: root.drivePickerAction === "copy"
                    ? ((driveFolderPickerModel.location.startsWith("onedrive://") ? "OneDrive" : "Google Drive") + (lang.language === "tr" ? " hedef klasörü — Kopyala" : " destination — Copy"))
                    : ((driveFolderPickerModel.location.startsWith("onedrive://") ? "OneDrive" : "Google Drive") + (lang.language === "tr" ? " hedef klasörü — Taşı" : " destination — Move"))
                baseColor: AppTheme.text
                basePixelSize: 16
                baseBold: true
            }
            RowLayout {
                Layout.fillWidth: true
                GButton {
                    HoverHandler { cursorShape: Qt.PointingHandCursor }
                    text: ""
                    display: AbstractButton.IconOnly
                    icon.source: AppTheme.icon("nav-up.svg")
                    icon.width: 16; icon.height: 16
                    enabled: driveFolderPickerModel.location !== "gdrive://root" && driveFolderPickerModel.location !== "onedrive://root"
                    onClicked: driveFolderPickerModel.location = driveFolderPickerModel.parentLocation
                }
                GText {
                    Layout.fillWidth: true
                    text: driveFolderPickerModel.displayLocation
                    baseColor: AppTheme.textMuted
                    elide: Text.ElideMiddle
                    basePixelSize: 11
                }
            }
            Rectangle { Layout.fillWidth: true; Layout.preferredHeight: 1; color: AppTheme.border }
            ListView {
                id: driveFolderList

                GPopupWheelScroll {
                    parent: driveFolderList
                    anchors.fill: parent
                    view: driveFolderList
                    scrollbar: driveFolderList.ScrollBar.vertical
                }
                Layout.fillWidth: true
                Layout.fillHeight: true
                model: driveFolderPickerModel
                spacing: 5
                clip: true
                delegate: Rectangle {
                    required property string name
                    required property string itemUrl
                    required property bool isDir
                    required property string systemIconName
                    visible: isDir
                    width: driveFolderList.width
                    height: isDir ? 48 : 0
                    radius: 11
                    color: folderPickerMouse.containsMouse ? AppTheme.accentSoft : AppTheme.surfaceRaised
                    border.color: folderPickerMouse.containsMouse ? AppTheme.accentBorder : AppTheme.border
                    RowLayout {
                        anchors.fill: parent
                        anchors.margins: 10
                        spacing: 10
                        CrispIcon {
                            source: root.iconForItem(true, "", systemIconName, name)
                            width: 25
                            height: 25
                        }
                        GText { text: name; baseColor: AppTheme.text; basePixelSize: 12; Layout.fillWidth: true; elide: Text.ElideRight }
                        GText { text: "›"; baseColor: AppTheme.textMuted; basePixelSize: 17 }
                    }
                    MouseArea {
                        id: folderPickerMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onDoubleClicked: driveFolderPickerModel.location = itemUrl
                    }
                }
            }
            RowLayout {
                Layout.alignment: Qt.AlignRight
                GModalButton { text: lang.t("cancel"); onClicked: driveFolderPicker.close() }
                GModalButton {
                    primary: true
                    text: root.drivePickerAction === "copy" ? lang.t("copy") : lang.t("move")
                    onClicked: {
                        for (let i = 0; i < root.selectedUrls.length; ++i) {
                            const manager = root.cloudManagerFor(root.selectedUrls[i])
                            if (root.drivePickerAction === "copy")
                                manager.copyItem(root.selectedUrls[i], driveFolderPickerModel.location)
                            else
                                manager.moveItem(root.selectedUrls[i], driveFolderPickerModel.location)
                        }
                        driveFolderPicker.close()
                    }
                }
            }
        }
    }

    GModalPopup {
        id: destinationDialog
        parent: Overlay.overlay
        modal: true
        focus: true
        anchors.centerIn: parent
        width: 430
        height: 195
        padding: 18
        background: GModalSurface { }
        ColumnLayout {
            anchors.fill: parent
            spacing: 12
            GText { text: root.actionMode === "copy" ? lang.t("copy_to") : lang.t("move_to"); basePixelSize: 16; baseBold: true; baseColor: AppTheme.text }
            GTextField { id: destinationInput; Layout.fillWidth: true }
            Item { Layout.fillHeight: true }
            RowLayout {
                Layout.alignment: Qt.AlignRight
                GModalButton { text: lang.t("cancel"); onClicked: destinationDialog.close() }
                GModalButton {
                    primary: true
                    text: root.actionMode === "copy" ? lang.t("copy") : lang.t("move")
                    onClicked: {
                        if (root.isCloudUrl(directory.location)) {
                            const manager = root.currentCloudManager()
                            for (let i = 0; i < root.selectedUrls.length; ++i) {
                                if (root.actionMode === "copy")
                                    manager.copyItem(root.selectedUrls[i], destinationInput.text)
                                else
                                    manager.moveItem(root.selectedUrls[i], destinationInput.text)
                            }
                        } else {
                            if (root.selectedUrls.length <= 1) {
                                if (root.actionMode === "copy")
                                    fileOps.copyItem(root.selectedUrl, destinationInput.text)
                                else
                                    fileOps.moveItem(root.selectedUrl, destinationInput.text)
                            } else if (root.actionMode === "copy") {
                                fileOps.copyMany(root.selectedUrls, destinationInput.text)
                            } else {
                                fileOps.moveMany(root.selectedUrls, destinationInput.text)
                            }
                        }
                        destinationDialog.close()
                    }
                }
            }
        }
    }

    EncryptedArchiveDialog {
        id: encryptedArchiveDialog
        lang: root.lang
        onCreateRequested: function(urls, format, password) {
            fileOps.compressEncryptedItems(urls, format, password)
        }
    }

    GModalPopup {
        id: archiveOverwriteDialog
        property bool proceeding: false
        parent: Overlay.overlay
        modal: true
        focus: true
        anchors.centerIn: parent
        width: 460
        height: 224
        padding: 18
        background: GModalSurface { }
        onAboutToShow: proceeding = false

        ColumnLayout {
            anchors.fill: parent
            spacing: 10
            GText {
                text: lang.language === "tr" ? "Aynı adlı öğeler zaten var" : "Items with the same name already exist"
                basePixelSize: 16
                baseBold: true
                baseColor: AppTheme.text
            }
            GText {
                Layout.fillWidth: true
                wrapMode: Text.Wrap
                baseColor: AppTheme.textMuted
                basePixelSize: 12
                text: {
                    const count = root.pendingArchiveConflicts ? root.pendingArchiveConflicts.length : 0
                    let preview = ""
                    const previewCount = Math.min(count, 3)
                    for (let i = 0; i < previewCount; ++i) {
                        if (i > 0) preview += "\n"
                        preview += root.pendingArchiveConflicts[i]
                    }
                    const more = count > 3 ? (lang.language === "tr" ? "\n… ve " + (count - 3) + " öğe daha" : "\n… and " + (count - 3) + " more") : ""
                    return (lang.language === "tr"
                            ? "Arşivdeki " + count + " öğe hedef dizinde zaten bulunuyor. Üzerine yazılsın mı?"
                            : count + " archive item(s) already exist in the destination. Overwrite them?")
                            + (preview.length ? "\n\n" + preview + more : "")
                }
            }
            Item { Layout.fillHeight: true }
            RowLayout {
                Layout.alignment: Qt.AlignRight
                GModalButton {
                    text: lang.t("cancel")
                    onClicked: {
                        root.clearPendingResultSelection()
                        archiveOverwriteDialog.close()
                    }
                }
                GModalButton {
                    danger: true
                    text: lang.language === "tr" ? "Üzerine yaz" : "Overwrite"
                    onClicked: {
                        archiveOverwriteDialog.proceeding = true
                        if (root.pendingArchiveConflictDestination === directory.location)
                            root.armResultSelectionForChangedItems(directory.location)
                        fileOps.extractArchiveOverwrite(root.pendingArchiveConflictSource,
                                                        root.pendingArchiveConflictDestination,
                                                        root.pendingArchiveConflictSubfolder)
                        archiveOverwriteDialog.close()
                    }
                }
            }
        }

        onClosed: {
            if (!proceeding)
                root.clearPendingResultSelection()
            proceeding = false
            root.pendingArchiveConflictSource = ""
            root.pendingArchiveConflictDestination = ""
            root.pendingArchiveConflictSubfolder = false
            root.pendingArchiveConflicts = []
        }
    }

    GModalPopup {
        id: confirmEmptyTrashDialog
        parent: Overlay.overlay
        modal: true
        focus: true
        anchors.centerIn: parent
        width: 410
        height: 190
        padding: 18
        background: GModalSurface { }

        ColumnLayout {
            anchors.fill: parent
            spacing: 12
            GText {
                text: lang.language === "tr" ? "Çöp boşaltılsın mı?" : "Empty the Trash?"
                basePixelSize: 16
                baseBold: true
                baseColor: AppTheme.text
            }
            GText {
                Layout.fillWidth: true
                wrapMode: Text.WordWrap
                text: lang.language === "tr"
                      ? "Çöpteki tüm öğeler kalıcı olarak silinecek. Bu işlem geri alınamaz."
                      : "All items in the Trash will be permanently deleted. This action cannot be undone."
                baseColor: AppTheme.textMuted
                basePixelSize: 12
            }
            Item { Layout.fillHeight: true }
            RowLayout {
                Layout.alignment: Qt.AlignRight
                GModalButton {
                    text: lang.t("cancel")
                    onClicked: confirmEmptyTrashDialog.close()
                }
                GModalButton {
                    danger: true
                    text: lang.language === "tr" ? "Çöpü Boşalt" : "Empty Trash"
                    onClicked: {
                        fileOps.emptyTrash()
                        confirmEmptyTrashDialog.close()
                    }
                }
            }
        }
    }

    GModalPopup {
        id: hiddenRenameDialog
        objectName: "hiddenRenameDialog"
        parent: Overlay.overlay
        anchors.centerIn: parent
        width: Math.min(460, parent.width - 32)
        implicitHeight: hiddenRenameContent.implicitHeight + topPadding + bottomPadding
        closePolicy: Popup.CloseOnEscape
        property string actionType: "rename"
        property string targetUrl: ""
        property string newName: ""
        onAboutToShow: dontAskHiddenAgain.checked = false
        onOpened: hiddenRenameCancelButton.forceActiveFocus()
        onClosed: {
            const finishedAction = actionType
            const finishedTarget = targetUrl
            targetUrl = ""
            dontAskHiddenAgain.checked = false
            Qt.callLater(function() {
                if (finishedAction === "create_folder" && newFolderDialog.visible)
                    newFolderInput.forceActiveFocus()
                else if (finishedAction === "create_file" && newFileDialog.visible)
                    newFileInput.forceActiveFocus()
                else if (finishedAction === "batch_rename" && renameDialog.visible)
                    renameInput.forceActiveFocus()
                else if (finishedAction === "rename" && root.inlineRenameUrl === finishedTarget
                         && root.inlineRenameEditor && root.inlineRenameEditor.visible)
                    root.inlineRenameEditor.forceActiveFocus()
            })
        }
        function confirmAction() {
            const skipNextTime = dontAskHiddenAgain.checked
            let accepted = false
            if (actionType === "rename" && targetUrl.length && root.inlineRenameUrl === targetUrl)
                accepted = root.commitInlineRename(targetUrl, newName, true)
            else if (targetUrl === directory.location) {
                if (actionType === "create_folder" && newFolderDialog.visible && newFolderInput.text.trim() === newName)
                    accepted = newFolderDialog.createFolder(true)
                else if (actionType === "create_file" && newFileDialog.visible && newFileInput.text.trim() === newName)
                    accepted = newFileDialog.createFile(true)
                else if (actionType === "batch_rename" && renameDialog.visible && renameInput.text.trim() === newName)
                    accepted = root.commitRename(true)
            }
            // Cancelling or rejecting an invalid operation must not save the opt-out.
            if (accepted && skipNextTime)
                AppTheme.setSkipHiddenNameConfirmation(true)
            close()
        }
        contentItem: ColumnLayout {
            id: hiddenRenameContent
            spacing: 16
            GText {
                Layout.fillWidth: true
                text: {
                    if (hiddenRenameDialog.actionType === "create_folder")
                        return lang.language === "tr" ? "Gizli klasör oluşturulsun mu?" : "Create a hidden folder?"
                    if (hiddenRenameDialog.actionType === "create_file")
                        return lang.language === "tr" ? "Gizli dosya oluşturulsun mu?" : "Create a hidden file?"
                    return lang.language === "tr" ? "Gizli ad kullanılarak yeniden adlandırılsın mı?" : "Rename using a hidden name?"
                }
                baseColor: AppTheme.text
                basePixelSize: 16
                baseFontWeight: Font.DemiBold
                wrapMode: Text.WordWrap
            }
            Rectangle {
                Layout.fillWidth: true
                implicitHeight: hiddenRenameName.implicitHeight + 24
                radius: 10
                color: AppTheme.surfaceRaised
                border.color: AppTheme.border
                GText {
                    id: hiddenRenameName
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.leftMargin: 12
                    anchors.rightMargin: 12
                    anchors.verticalCenter: parent.verticalCenter
                    text: hiddenRenameDialog.newName
                    textFormat: Text.PlainText
                    wrapMode: Text.WrapAnywhere
                    maximumLineCount: 3
                    elide: Text.ElideMiddle
                    baseColor: AppTheme.text
                    basePixelSize: 14
                    baseFontWeight: Font.Medium
                }
            }
            GText {
                Layout.fillWidth: true
                text: lang.language === "tr"
                      ? "Noktayla başlayan dosya ve klasörler gizlenir. Bunları görüntülemek için “Gizli dosyaları göster” seçeneğini açmak gerekebilir."
                      : "Files and folders with names beginning with a dot are hidden. You may need to enable “Show hidden files” to see them."
                baseColor: AppTheme.textMuted
                basePixelSize: 12
                wrapMode: Text.WordWrap
            }
            ColumnLayout {
                Layout.fillWidth: true
                spacing: 2
                GCheckBox {
                    id: dontAskHiddenAgain
                    objectName: "dontAskHiddenAgain"
                    Layout.fillWidth: true
                    text: lang.t("dont_ask_again")
                    basePixelSize: 12
                }
                GText {
                    Layout.fillWidth: true
                    text: lang.language === "tr"
                          ? "Dosya ve klasör oluşturma ile yeniden adlandırma için geçerlidir. Görünüm menüsünden değiştirilebilir."
                          : "Applies to file and folder creation and renaming. You can change this in View."
                    baseColor: AppTheme.textMuted
                    basePixelSize: 11
                    wrapMode: Text.WordWrap
                }
            }
            RowLayout {
                Layout.alignment: Qt.AlignRight
                spacing: 8
                GModalButton {
                    id: hiddenRenameCancelButton
                    text: lang.t("cancel")
                    onClicked: hiddenRenameDialog.close()
                }
                GModalButton {
                    objectName: "confirmHiddenRenameButton"
                    primary: true
                    text: hiddenRenameDialog.actionType.startsWith("create_") ? lang.t("create") : lang.t("rename")
                    onClicked: hiddenRenameDialog.confirmAction()
                }
            }
        }
    }

    GModalPopup {
        id: confirmDeleteDialog
        parent: Overlay.overlay
        modal: true
        focus: true
        anchors.centerIn: parent
        width: 400
        height: 218
        padding: 18
        onOpened: dontAskDeleteAgain.checked = false
        onClosed: dontAskDeleteAgain.checked = false
        background: GModalSurface { }
        ColumnLayout {
            anchors.fill: parent
            spacing: 12
            GText { text: lang.t("delete_permanently") + "?"; basePixelSize: 16; baseBold: true; baseColor: AppTheme.text }
            GText {
                text: root.selectedCount > 1
                      ? (lang.language === "tr" ? root.selectedCount + " öğe" : root.selectedCount + " items")
                      : root.selectedName
                baseColor: AppTheme.textMuted
                basePixelSize: 12
            }

            GCheckBox {
                id: dontAskDeleteAgain
                text: lang.t("dont_ask_again")
                basePixelSize: 12
                palette.windowText: AppTheme.textMuted
                HoverHandler { cursorShape: Qt.PointingHandCursor }
                indicator: Rectangle {
                    implicitWidth: 18
                    implicitHeight: 18
                    x: dontAskDeleteAgain.leftPadding
                    y: parent.height / 2 - height / 2
                    radius: 5
                    color: dontAskDeleteAgain.checked ? AppTheme.accent : AppTheme.surfaceRaised
                    border.color: dontAskDeleteAgain.checked ? AppTheme.accent : AppTheme.borderStrong
                    border.width: 1
                    GText {
                        anchors.centerIn: parent
                        text: "✓"
                        visible: dontAskDeleteAgain.checked
                        baseColor: "white"
                        basePixelSize: 13
                        baseBold: true
                    }
                }
                contentItem: GText {
        typographyRole: "menu"
                    leftPadding: dontAskDeleteAgain.indicator.width + 8
                    text: dontAskDeleteAgain.text
                    baseColor: AppTheme.textMuted
                    font: dontAskDeleteAgain.font
                    verticalAlignment: Text.AlignVCenter
                }
            }

            Item { Layout.fillHeight: true }
            RowLayout {
                Layout.alignment: Qt.AlignRight
                GModalButton { text: lang.t("cancel"); onClicked: confirmDeleteDialog.close() }
                GModalButton {
                    danger: true
                    text: lang.t("delete")
                    onClicked: {
                        // The preference only becomes permanent when the destructive
                        // action itself is confirmed. Cancelling never changes it.
                        if (dontAskDeleteAgain.checked)
                            AppTheme.setSkipPermanentDeleteConfirmation(true)
                        root.performPermanentDelete()
                        confirmDeleteDialog.close()
                    }
                }
            }
        }
    }
    FileDialog {
        id: cloudUploadDialog
        title: directory.location.startsWith("onedrive://") ? (lang.language === "tr" ? "OneDrive'a dosya yükle" : "Upload file to OneDrive") : (lang.language === "tr" ? "Google Drive'a dosya yükle" : "Upload file to Google Drive")
        fileMode: FileDialog.OpenFile
        onAccepted: root.currentCloudManager().uploadFile(selectedFile.toString(), directory.location)
    }

    FolderDialog {
        id: cloudDownloadFolderDialog
        title: root.selectedIsDir
               ? (lang.language === "tr" ? "ZIP'in kaydedileceği klasörü seç" : "Choose folder for ZIP")
               : (lang.language === "tr" ? "İndirilecek klasörü seç" : "Choose download folder")
        onAccepted: {
            const manager = root.cloudManagerFor(root.selectedUrl)
            if (!manager)
                return
            if (root.selectedIsDir)
                manager.downloadFolderAsZip(root.selectedUrl, root.selectedName, selectedFolder.toString())
            else
                manager.downloadToFolder(root.selectedUrl, root.selectedName, root.selectedMimeType, selectedFolder.toString())
        }
    }

    FolderDialog {
        id: archiveDestinationDialog
        title: lang.language === "tr" ? "Arşivin çıkarılacağı dizini seç" : "Choose extraction folder"
        onAccepted: {
            const target = selectedFolder.toString()
            if (target === directory.location)
                root.armResultSelectionForChangedItems(directory.location)
            fileOps.extractArchive(root.pendingArchiveUrl, target, false)
            root.pendingArchiveUrl = ""
        }
        onRejected: root.pendingArchiveUrl = ""
    }


    // Standalone BrowserPane (QML tests/embedded uses) still uses the exact
    // same renderer; production receives the window-wide presentation.
    OperationPresentation {
        id: standaloneOperationPresentation
        objectName: "operationPresentation"
        operations: fileOps.operations
        nativeProgress: AppTheme.kioProgressEnabled
        autoHide: AppTheme.operationAutoHide
        showOnCompletion: AppTheme.operationShowOnCompletion
        hideDelayMs: AppTheme.operationAutoHideSeconds * 1000
        hovered: standaloneOperationToast.cardsHovered
    }
    OperationToastLayer {
        id: standaloneOperationToast
        anchors.fill: parent
        visible: !root.operationPresentation
        lang: root.lang
        presentation: standaloneOperationPresentation
        operationSources: [fileOps]
        backdropSource: browserContent
        bottomMargin: 42
    }

    // Lurviko's viewers for ordinary folders (Settings → Operations). Created
    // on first use and destroyed on close, so idle panes hold no media stack.
    readonly property var internalPhotoViewer: internalPhotoLoader.item
    readonly property var internalVideoViewer: internalVideoLoader.item
    Loader {
        id: internalPhotoLoader
        active: false
        sourceComponent: PhotoViewer {
            objectName: "internalPhotoViewer"
            lang: root.lang
            hostWindow: root.hostWindow
            onBrowseRequested: function(location) { root.navigateTo(location) }
            onClosed: Qt.callLater(function() { internalPhotoLoader.active = false })
        }
    }
    Loader {
        id: internalVideoLoader
        active: false
        sourceComponent: VideoViewer {
            objectName: "internalVideoViewer"
            lang: root.lang
            hostWindow: root.hostWindow
            onBrowseRequested: function(location) { root.navigateTo(location) }
            onClosed: Qt.callLater(function() { internalVideoLoader.active = false })
        }
    }
}
