import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import QtTest
import Lurviko.App
import Lurviko.Backend

Item {
    width: 1280; height: 800
    ApplicationWindow {
        id: window
        width: 1280; height: 800; visible: true
        color: AppTheme.background
        property bool showingBrowser: true
        LanguageManager { id: language; language: "en" }
        FavoritesModel { id: favorites }
        QuickAccessModel { id: shortcuts }
        AdminEditManager { id: admin }
        QtObject { id: auth; property string googleAccessToken: ""; property string oneDriveAccessToken: "" }
        QtObject {
            id: prefs
            property bool showGoogle: false
            property bool showOneDrive: false
            property bool showDropbox: false
            property bool showNextcloud: false
            property bool showOwnCloud: false
            property bool showMega: false
            property bool showPCloud: false
            property bool showWebDav: false
        }
        QtObject { id: cloud; property string accessToken: ""; signal refreshRequested() }
        QtObject { id: storage; property var favoriteItems: [] }
        ContentIndexModel { id: contentIndex }
        Rectangle {
            visible: window.showingBrowser
            x: 10; y: 10 + page.tabStripHeight
            width: window.width - 20; height: window.height - y - 10
            topLeftRadius: 12; topRightRadius: 12
            bottomLeftRadius: AppTheme.panelRadius; bottomRightRadius: AppTheme.panelRadius
            color: page.navigationColor
        }
        ColumnLayout {
            anchors.fill: parent
            anchors.margins: 10
            spacing: 0
            Item {
                id: topHost
                Layout.fillWidth: true
                Layout.preferredHeight: window.showingBrowser ? page.headerHeight : 0
                visible: window.showingBrowser
            }
            RowLayout {
                Layout.fillWidth: true; Layout.fillHeight: true; spacing: window.showingBrowser ? 0 : 4
                SidebarShell {
                    id: sidebar
                    unifiedSurface: window.showingBrowser
                    Layout.preferredWidth: implicitWidth; Layout.fillHeight: true
                    lang: language; favoritesModel: favorites; storageModel: storage
                    currentLocation: window.showingBrowser ? page.visibleLocation : ""
                }
                TopSearchBar {
                    id: homeSearch
                    visible: !window.showingBrowser
                    Layout.fillWidth: true
                    Layout.alignment: Qt.AlignTop
                    lang: language
                }
                BrowsePage {
                    id: page
                    Layout.fillWidth: true; Layout.fillHeight: true
                    visible: window.showingBrowser
                    headerHost: topHost
                    initialLocation: String(fileArtworkFixtureUrl)
                    lang: language; contentIndexModel: contentIndex; musicPlayer: null
                    favoritesModel: favorites; quickAccessModel: shortcuts; adminEditor: admin
                    cloudAuth: auth; cloudIntegrationPreferences: prefs
                    googleDrive: cloud; oneDrive: cloud
                }
            }
        }
        GTextField { id: clipboardProbe; visible: false }
        TestCase {
            name: "BrowserChrome"
            when: windowShown
            property bool savedAutoHide
            function init() {
                savedAutoHide = AppTheme.sidebarAutoHide
                AppTheme.setSidebarAutoHide(false)
                window.showingBrowser = true
                window.requestActivate()
                tryCompare(window, "active", true)
                page.setSplitEnabled(false)
                page.activePane.currentLocation = String(fileArtworkFixtureUrl)
                page.activePane.closeSearch()
                wait(80)
            }
            function cleanup() {
                const menu = findChild(page, "browserTextEditMenu")
                if (menu) menu.close()
                page.activePane.closeSearch()
                page.activePane.forceActiveFocus()
                page.activePane.leaveLocationEdit()
                window.showingBrowser = true
                AppTheme.setSidebarAutoHide(savedAutoHide)
                wait(180)
            }
            function test_three_rows_span_the_sidebar_and_keep_explore_separate() {
                const tabs = findChild(page, "browserTabsBar")
                const navigation = findChild(page, "browserNavigationHost")
                const command = findChild(page, "browserCommandBar")
                const explore = findChild(sidebar, "sidebarExploreItem")
                const places = findChild(sidebar, "sidebarSection_places")
                const tabsPoint = tabs.mapToItem(window.contentItem, 0, 0)
                const navPoint = navigation.mapToItem(window.contentItem, 0, 0)
                const commandPoint = command.mapToItem(window.contentItem, 0, 0)
                compare(tabs.parent.parent, topHost)
                compare(tabs.width, topHost.width)
                verify(tabsPoint.x < page.x)
                verify(navPoint.y >= tabsPoint.y + tabs.height)
                verify(commandPoint.y >= navPoint.y + navigation.height)
                const explorePoint = explore.mapToItem(window.contentItem, 0, 0)
                verify(Math.abs(explorePoint.y - commandPoint.y) <= 2)
                verify(places.mapToItem(window.contentItem, 0, 0).y >= explorePoint.y + explore.height)
                verify(findChild(places, "sidebarSystemItem_dashboard") === null)
                verify(findChild(places, "sidebarSystemItem_homefolder").visible)
                grabImage(window.contentItem).save("/tmp/lurviko-browser-chrome.png")
            }
            function visualTab(index) {
                const row = findChild(page, "browserTabRow")
                for (let i = 0; i < row.children.length; ++i)
                    if (row.children[i].objectName === "browserTab" + index) return row.children[i]
                return null
            }
            function test_tab_buttons_are_centered_and_inside_the_contour() {
                const savedTabs = page.tabs
                const savedCurrent = page.currentTab
                try {
                    page.tabs = [page.makeTab(String(fileArtworkFixtureUrl)), page.makeTab(String(fileArtworkFixtureUrl))]
                    page.switchToTab(0, true)
                    wait(80)
                    const tab = visualTab(0)
                    const surface = findChild(tab, "fluidTabSurface")
                    const close = findChild(tab, "browserTabClose")
                    const plus = findChild(page, "browserNewTabButton")
                    verify(plus.width <= 28 && plus.height <= 28)
                    const faceCenter = tab.mapToItem(window.contentItem, 0, (surface.capTop + tab.height) / 2)
                    fuzzyCompare(plus.mapToItem(window.contentItem, 0, plus.height / 2).y, faceCenter.y, 0.5)
                    mouseMove(close, close.width / 2, close.height / 2)
                    verify(close.mapToItem(tab, close.width, close.height / 2).x <= tab.width - surface.wing - 4,
                        "Close hover stays inside the curved right border")
                } finally {
                    page.tabs = savedTabs
                    page.switchToTab(savedCurrent, true)
                }
            }
            function test_native_translucent_tab_occlusion_tracks_selection() {
                const savedTabs = page.tabs
                const savedCurrent = page.currentTab
                const savedQt = AppTheme.useQtTheme
                try {
                    inputTestHelper.setSystemThemeTestAppearance(false, true)
                    AppTheme.setQtTheme(true)
                    verify(AppTheme.translucentWindow)
                    const location = String(fileArtworkFixtureUrl)
                    page.tabs = [page.makeTab(location), page.makeTab(location), page.makeTab(location)]
                    page.switchToTab(1, true)
                    verify(inputTestHelper.settleQmlCreations(page))
                    const left = findChild(visualTab(0), "fluidTabSurface")
                    const active = findChild(visualTab(1), "fluidTabSurface")
                    const right = findChild(visualTab(2), "fluidTabSurface")
                    compare(active.tabOverlap, -findChild(page, "browserTabRow").spacing)
                    verify(!active.cutLeft && !active.cutRight)
                    verify(left.cutRight && right.cutLeft)
                    verify(visualTab(1).z > visualTab(0).z && visualTab(1).z > visualTab(2).z)
                    page.switchToTab(0, true)
                    verify(!left.cutLeft && !left.cutRight)
                    verify(active.cutLeft && active.cutRight)
                    verify(!right.cutLeft && !right.cutRight)
                    page.tabDragFrom = 0
                    verify(!active.cutLeft && !active.cutRight)
                    page.tabDragFrom = -1
                    AppTheme.setQtTheme(false)
                    verify(!active.cutLeft && !active.cutRight)
                } finally {
                    page.tabDragFrom = -1
                    page.tabs = savedTabs
                    page.switchToTab(savedCurrent, true)
                    AppTheme.setQtTheme(savedQt)
                    inputTestHelper.restoreSystemThemeTestAppearance()
                }
            }
            function test_view_session_preferences_are_shared_and_reversible() {
                const savedResume = BrowserSession.resumeSession
                const savedWarn = BrowserSession.warnOnMultipleTabs
                try {
                    const resume = findChild(page, "resumeSessionMenuItem")
                    const warn = findChild(page, "warnOnMultipleTabsMenuItem")
                    verify(resume.checkable && warn.checkable)
                    resume.triggered()
                    compare(BrowserSession.resumeSession, !savedResume)
                    compare(resume.checked, !savedResume)
                    warn.triggered()
                    compare(BrowserSession.warnOnMultipleTabs, !savedWarn)
                    compare(warn.checked, !savedWarn)
                } finally {
                    BrowserSession.setResumeSession(savedResume)
                    BrowserSession.setWarnOnMultipleTabs(savedWarn)
                }
            }
            function test_command_bar_never_overlaps_when_narrow_data() {
                return [{tag: "wide", width: 1280}, {tag: "medium", width: 860},
                        {tag: "narrow", width: 760}, {tag: "tight", width: 700}, {tag: "minimum", width: 620}]
            }
            function test_command_bar_never_overlaps_when_narrow(data) {
                const savedWidth = window.width
                try {
                    window.width = data.width
                    wait(120)
                    const bar = findChild(page, "browserCommandBar")
                    const row = findChild(page, "browserCommandControls")
                    verify(bar !== null && row !== null)
                    const boxes = []
                    for (let i = 0; i < row.children.length; ++i) {
                        const item = row.children[i]
                        if (!item.visible || item.width <= 0 || item.objectName === "categoryToolsHost") continue
                        if (item.implicitWidth > 0)
                            verify(item.width >= item.implicitWidth - 0.5,
                                   (item.objectName || item) + " squeezed below its size at " + data.width)
                        const p = item.mapToItem(bar, 0, 0)
                        boxes.push({name: item.objectName || String(item), left: p.x, right: p.x + item.width})
                    }
                    boxes.sort(function(a, b) { return a.left - b.left })
                    for (let i = 1; i < boxes.length; ++i)
                        verify(boxes[i].left >= boxes[i - 1].right - 0.5,
                               boxes[i - 1].name + " overlaps " + boxes[i].name + " at " + data.width)
                    verify(boxes[boxes.length - 1].right <= bar.width, "Last command button leaves the bar at " + data.width)
                } finally {
                    window.width = savedWidth
                    wait(80)
                }
            }
            function test_fluid_tabs_join_navigation_and_preserve_switching() {
                const savedTabs = page.tabs
                const savedCurrent = page.currentTab
                try {
                    const location = String(fileArtworkFixtureUrl)
                    page.tabs = [page.makeTab(location), page.makeTab(location + "/Mor"), page.makeTab(location)]
                    page.switchToTab(0, true)
                    verify(inputTestHelper.settleQmlCreations(page))
                    wait(60)
                    const activeTab = visualTab(0)
                    const inactiveTab = visualTab(1)
                    const active = findChild(activeTab, "fluidTabSurface")
                    const inactive = findChild(inactiveTab, "fluidTabSurface")
                    const navigation = findChild(page, "browserNavigationSurface")
                    grabImage(window.contentItem).save("/tmp/lurviko-bordered-tabs.png")
                    verify(active !== null && inactive !== null,
                        "Tab surfaces must be instantiated: " + activeTab + " / " + inactiveTab
                        + " (" + page.tabs.length + " tabs)")
                    verify(active.selected && !inactive.selected)
                    compare(active.fillColor, navigation.color)
                    fuzzyCompare(active.mapToItem(window.contentItem, 0, active.height).y,
                        navigation.mapToItem(window.contentItem, 0, 0).y, 0.1)
                    compare(active.base, active.height)
                    compare(inactive.base, inactive.height)
                    // Chrome / Windows 11 style: vertical sides, small concave feet.
                    verify(inactive.lowerRadius <= 8 && inactive.corner <= 8 && inactive.sideInset === 0)
                    compare(inactive.capTop, active.capTop)
                    verify(findChild(active, "fluidTabGlow") === null,
                        "Tabs must not allocate glow effects or offscreen textures")
                    verify(!active.selectionAnimating && !inactive.selectionAnimating)
                    verify(page.headerHeight <= 90)
                    verify(findChild(page, "browserCommandBar").height <= 40)
                    grabImage(window.contentItem).save("/tmp/lurviko-bordered-tabs.png")
                    const title = findChild(inactiveTab, "browserTabTitle")
                    const titleBefore = title.mapToItem(window.contentItem, 0, 0)
                    const fontBefore = title.font.weight
                    const titleWidth = title.width
                    const tabBefore = inactiveTab.mapToItem(window.contentItem, 0, 0)
                    // Flared feet overlap; the tab bodies keep a small 4 px gap.
                    compare(findChild(page, "browserTabRow").spacing, -12)
                    verify(activeTab.z > inactiveTab.z)
                    mouseClick(inactiveTab, 45, 22)
                    compare(page.currentTab, 1)
                    compare(visualTab(1), inactiveTab)
                    verify(findChild(inactiveTab, "fluidTabSurface").selectionAnimating,
                        "A tab change starts the short selection transition")
                    verify(inputTestHelper.settleQmlCreations(page))
                    const selectedTab = visualTab(1)
                    const selectedTitle = findChild(selectedTab, "browserTabTitle")
                    const titleAfter = selectedTitle.mapToItem(window.contentItem, 0, 0)
                    const tabAfter = selectedTab.mapToItem(window.contentItem, 0, 0)
                    fuzzyCompare(titleAfter.y, titleBefore.y, 0.1)
                    fuzzyCompare(titleAfter.x - tabAfter.x, titleBefore.x - tabBefore.x, 0.1)
                    compare(selectedTitle.font.weight, fontBefore)
                    fuzzyCompare(selectedTitle.width, titleWidth, 0.1)
                    const selectedSurface = findChild(selectedTab, "fluidTabSurface")
                    tryCompare(selectedSurface, "selectionProgress", 1)
                    tryCompare(selectedSurface, "selectionAnimating", false)
                    const previousSurface = findChild(visualTab(0), "fluidTabSurface")
                    tryCompare(previousSurface, "selectionProgress", 0)
                    verify(findChild(selectedSurface, "fluidTabGlow") === null)
                    verify(findChild(visualTab(1), "fluidTabSurface").selected)
                    mouseClick(visualTab(2), 45, 15, Qt.MiddleButton)
                    compare(page.tabs.length, 2)
                    const closeButton = findChild(visualTab(1), "browserTabClose")
                    verify(closeButton !== null && closeButton.visible)
                    verify(closeButton.width <= 22 && closeButton.height <= 22)
                    compare(closeButton.icon.width, 14)
                    compare(closeButton.icon.height, 14)
                    mouseClick(closeButton, closeButton.width / 2, closeButton.height / 2)
                    compare(page.tabs.length, 1)
                    compare(page.currentTab, 0)
                } finally {
                    page.tabs = savedTabs
                    page.switchToTab(savedCurrent, true)
                }
            }
            function test_new_tab_immediately_rebinds_joined_page_outline() {
                const savedTabs = page.tabs
                const savedCurrent = page.currentTab
                const location = String(fileArtworkFixtureUrl)
                try {
                    page.tabs = [page.makeTab(location)]
                    page.switchToTab(0, true)
                    verify(inputTestHelper.settleQmlCreations(page))
                    compare(page.activeTabSurface, findChild(visualTab(0), "fluidTabSurface"))
                    verify(page.activeTabSurface.pageOutlineJoined)
                    const generationBefore = page.activeSurfaceGeneration

                    page.addTab(location, true)
                    verify(inputTestHelper.settleQmlCreations(page))
                    tryCompare(page, "currentTab", 1)
                    verify(page.activeSurfaceGeneration > generationBefore,
                        "A new delegate must notify the page outline immediately")
                    compare(page.activeTabSurface, findChild(visualTab(1), "fluidTabSurface"))
                    verify(page.activeTabSurface.selected && page.activeTabSurface.pageOutlineJoined)
                    fuzzyCompare(page.activeTabSurface.mapToItem(topHost, 0,
                        page.activeTabSurface.base).y, page.tabStripHeight, 0.1)
                    page.switchToTab(0, true)
                    compare(page.activeTabSurface, findChild(visualTab(0), "fluidTabSurface"))
                    page.switchToTab(1, true)
                    compare(page.activeTabSurface, findChild(visualTab(1), "fluidTabSurface"))
                } finally {
                    page.tabs = savedTabs
                    page.switchToTab(savedCurrent, true)
                }
            }
            function test_inactive_tabs_have_half_outline_and_a_gap() {
                const savedTabs = page.tabs
                const savedCurrent = page.currentTab
                const location = String(fileArtworkFixtureUrl)
                try {
                    page.tabs = [page.makeTab(location), page.makeTab(location), page.makeTab(location)]
                    page.switchToTab(1, true)
                    verify(inputTestHelper.settleQmlCreations(page))
                    const passive = findChild(visualTab(0), "fluidTabSurface")
                    const active = findChild(visualTab(1), "fluidTabSurface")
                    tryCompare(passive, "selectionProgress", 0)
                    fuzzyCompare(passive.passiveOutlineColor.a, AppTheme.activeTabOutline.a * 0.5, 0.01)
                    compare(Qt.rgba(passive.passiveOutlineColor.r, passive.passiveOutlineColor.g,
                                    passive.passiveOutlineColor.b, 1),
                            Qt.rgba(AppTheme.activeTabOutline.r, AppTheme.activeTabOutline.g,
                                    AppTheme.activeTabOutline.b, 1))
                    // Tab bodies (between the flared feet) are 4 px apart.
                    const gap = (visualTab(1).x + active.wing) - (visualTab(0).x + visualTab(0).width - passive.wing)
                    fuzzyCompare(gap, 4, 0.01)
                    verify(findChild(visualTab(2), "browserTabDivider") === null,
                        "Outlined inactive tabs need no extra divider")
                } finally {
                    page.tabs = savedTabs
                    page.switchToTab(savedCurrent, true)
                }
            }
            function test_breadcrumbs_keep_an_empty_authority() {
                const pane = page.activePane
                const locations = function(raw) {
                    return pane.buildBreadcrumbItems(raw).map(function(item) { return item.location })
                }
                // "cache" is a folder of admin:/// — never a host.
                compare(locations("admin:///cache/transcoding/07"),
                        ["admin:///", "admin:///cache/", "admin:///cache/transcoding/",
                         "admin:///cache/transcoding/07/"])
                compare(locations("sftp://server/srv/data"),
                        ["sftp://server", "sftp://server/srv/", "sftp://server/srv/data/"])
            }
            function test_context_menu_opens_encryption_for_selected_local_items() {
                const pane = page.activePane
                pane.selectAll()
                const urls = pane.compressionSelectionUrls()
                verify(urls.length > 1)
                const action = findChild(pane, "compressEncryptedAction")
                const dialog = findChild(pane, "encryptedArchiveDialog")
                verify(action !== null && dialog !== null)
                try {
                    action.triggered()
                    tryCompare(dialog, "opened", true)
                    compare(dialog.sourceUrls.length, urls.length)
                    compare(dialog.sourceUrls[0], urls[0])
                    verify(!findChild(dialog, "encryptedArchiveCreate").enabled)
                    mouseClick(findChild(dialog, "encryptedArchiveCancel"))
                    tryCompare(dialog, "visible", false)
                    compare(dialog.sourceUrls.length, 0)
                } finally {
                    dialog.close()
                    pane.clearSelection()
                }
            }
            function test_compact_controls_stay_inset_from_their_backdrops() {
                const navigation = findChild(page, "browserNavigationHost")
                const commands = findChild(page, "browserCommandBar")
                for (const entry of [
                    {row: findChild(page, "paneNavigationBar"), bounds: navigation},
                    {row: findChild(page, "browserCommandControls"), bounds: commands}
                ]) {
                    for (let i = 0; i < entry.row.children.length; ++i) {
                        const control = entry.row.children[i]
                        if (!control.visible || control.width <= 0 || control.height <= 0) continue
                        const point = control.mapToItem(entry.bounds, 0, 0)
                        verify(point.y >= 3, control + " must have top padding")
                        verify(point.y + control.height <= entry.bounds.height - 3,
                            control + " must have bottom padding")
                    }
                }
            }
            function test_sidebar_selection_is_centered_in_its_panel() {
                const explore = findChild(sidebar, "sidebarExploreItem")
                const point = explore.mapToItem(sidebar.panel, 0, 0)
                fuzzyCompare(point.x, sidebar.panel.width - point.x - explore.width, 0.1)
                compare(sidebar.panel.color.a, 0)
                compare(page.activePane.color.a, 0)
                compare(page.activePane.border.width, 0)
            }
            function test_command_icons_use_editable_bundled_artwork() {
                const savedIcons = AppTheme.useSystemIcons
                try {
                    const artwork = {cut: "edit-cut.svg", copy: "edit-copy.svg", paste: "edit-paste.svg",
                        rename: "edit-rename.svg", trash: "delete.svg",
                        clipboard_history: "clipboard.svg", properties: "properties.svg",
                        share_kdeconnect: "menu-kdeconnect.svg", share_bluetooth: "menu-bluetooth.svg",
                        share_email: "menu-mail.svg"}
                    for (const mode of [false, true]) {
                        AppTheme.setSystemIcons(mode)
                        for (const key in artwork) {
                            const button = findChild(page, "command_" + key)
                            compare(decodeURIComponent(String(button.icon.source)), decodeURIComponent(AppTheme.icon(artwork[key])))
                            verify(!String(button.icon.source).startsWith("image://systemicon/"))
                        }
                        if (!mode)
                            verify(String(findChild(page, "browserRefreshButton").icon.source).indexOf("refresh.svg") >= 0)
                    }
                } finally { AppTheme.setSystemIcons(savedIcons) }
            }
            function test_clipboard_history_button_and_popup() {
                ClipboardHistory.clear()
                const history = findChild(page, "command_clipboard_history")
                const trash = findChild(page, "command_trash")
                const properties = findChild(page, "command_properties")
                verify(history !== null && history.visible)
                // Placed between Trash and Properties, not beside Paste.
                const left = history.mapToItem(page, 0, 0).x
                verify(left > trash.mapToItem(page, 0, 0).x, "after Trash")
                verify(left < properties.mapToItem(page, 0, 0).x, "before Properties")
                verify(!history.enabled, "nothing to show yet")

                const pane = page.activePane
                tryVerify(function() { return !pane.directory.loading && pane.directory.count > 1 })
                const entries = pane.directory.categoryEntries("")
                pane.setSelectedUrls([entries[0].itemUrl, entries[1].itemUrl], 0, 0)
                pane.copySelection()
                tryVerify(function() { return ClipboardHistory.count === 1 }, 5000)
                pane.setSelectedUrls([entries[0].itemUrl], 0, 0)
                pane.cutSelection()
                tryVerify(function() { return ClipboardHistory.count === 2 }, 5000)
                tryCompare(history, "enabled", true)

                const popup = findChild(page, "clipboardHistoryPopup")
                mouseClick(history, history.width / 2, history.height / 2)
                tryCompare(popup, "opened", true)
                const list = findChild(popup.contentItem, "clipboardHistoryList")
                tryCompare(list, "count", 2)
                // Older Copy of two items: picking it makes Paste use it again.
                // Entries are a live list: read the values before it reorders.
                const copyId = ClipboardHistory.entries[1].id
                compare(ClipboardHistory.entries[1].count, 2)
                verify(!ClipboardHistory.entries[1].cut)
                popup.choose(ClipboardHistory.entries[1])
                tryCompare(popup, "visible", false)
                tryVerify(function() { return !pane.fileOperations.clipboardCut && pane.fileOperations.clipboardUrls().length === 2 }, 5000)
                compare(ClipboardHistory.entries[0].id, copyId)
                compare(ClipboardHistory.count, 2)
                ClipboardHistory.clear()
                tryCompare(history, "enabled", false)
            }
            function test_discover_has_no_browser_header() {
                window.showingBrowser = false
                tryCompare(topHost, "visible", false)
                tryVerify(function() { return sidebar.y === 0 })
                verify(!findChild(page, "browserTabsBar").visible)
                verify(findChild(sidebar, "sidebarExploreItem").visible)
            }
            function test_category_tabs_keep_the_same_header() {
                const savedTabs = page.tabs
                try {
                    page.tabs = [page.makeTab("category:/videos"), page.makeTab("category:/music")]
                    wait(40)
                    verify(findChild(page, "browserTabsBar").visible)
                    verify(findChild(page, "browserNavigationHost").visible)
                    verify(topHost.height >= 82 && topHost.height <= 90)
                } finally { page.tabs = savedTabs }
            }
            function test_split_gives_each_pane_its_own_address_row() {
                const left = page.activePane
                page.setSplitEnabled(true)
                tryVerify(function() { return findChild(page, "browserRightPane") !== null })
                const other = findChild(page, "browserRightPane")
                // Split view moves navigation from the shared header into each pane.
                compare(left.navigationHost, null)
                compare(other.navigationHost, null)
                verify(!findChild(page, "browserNavigationHost").visible)
                const leftBar = findChild(left, "paneNavigationBar")
                const otherBar = findChild(other, "paneNavigationBar")
                tryVerify(function() { return leftBar.visible && otherBar.visible })
                // The row sits at the top of its pane, not below the content.
                verify(leftBar.mapToItem(left, 0, 0).y < 20)
                verify(otherBar.mapToItem(other, 0, 0).y < 20)
                const leftY = left.mapToItem(window.contentItem, 0, 0).y
                compare(other.mapToItem(window.contentItem, 0, 0).y, leftY)
                page.activePane = other
                verify(leftBar.visible && otherBar.visible)
                compare(other.mapToItem(window.contentItem, 0, 0).y, leftY)
                page.setSplitEnabled(false)
                tryVerify(function() { return left.navigationHost === findChild(page, "browserNavigationHost") })
                verify(findChild(page, "browserNavigationHost").visible)
                page.activePane = left
            }
            function test_home_search_context_menu_keeps_the_selection() {
                window.showingBrowser = false
                const field = findChild(homeSearch, "homeSearchField")
                field.text = "Search your home"
                field.forceActiveFocus()
                field.select(0, 6)
                mouseClick(field, field.width - 15, field.height / 2, Qt.RightButton)
                const menu = findChild(homeSearch, "homeSearchTextEditMenu")
                tryCompare(menu, "opened", true)
                compare(field.selectedText, "Search")
                verify(menu.itemAt(4).enabled)
                menu.close()
                wait(180)
            }
            function test_path_suggestions_open_below_the_address_field() {
                const pane = page.activePane
                pane.focusLocationField()
                const field = findChild(pane, "browserLocationField")
                tryCompare(field, "activeFocus", true)
                field.text = "/"
                pane.updateLocationCompletions()
                const popup = findChild(pane, "locationCompletionPopup")
                verify(popup)
                tryCompare(popup, "opened", true)
                let bar = field
                while (bar && bar.objectName !== "locationBar") bar = bar.parent
                verify(bar)
                const expected = bar.mapToItem(window.contentItem, 0, bar.height)
                const actual = popup.contentItem.mapToItem(window.contentItem, -popup.leftPadding, -popup.topPadding)
                fuzzyCompare(actual.x, expected.x, 1)
                verify(actual.y >= expected.y && actual.y <= expected.y + 8)
                fuzzyCompare(popup.width, bar.width, 1)
                pane.leaveLocationEdit()
            }
            function test_click_outside_closes_the_address_field_data() {
                return [{tag: "empty tab strip"}, {tag: "margin beside the tab strip"}, {tag: "active tab"},
                        {tag: "command bar"}, {tag: "command button"}, {tag: "sidebar heading"}, {tag: "files"}]
            }
            function test_click_outside_closes_the_address_field(data) {
                const pane = page.activePane
                const tabs = findChild(page, "browserTabsBar")
                pane.focusLocationField()
                const field = findChild(pane, "browserLocationField")
                tryCompare(field, "activeFocus", true)
                tryCompare(findChild(pane, "locationCompletionPopup"), "opened", true)
                // The open list covers part of the command bar and sidebar.
                if (data.tag.startsWith("command") || data.tag.startsWith("sidebar"))
                    pane.dismissLocationCompletion()
                if (data.tag === "empty tab strip")
                    mouseClick(tabs, tabs.width - 60, tabs.height / 2)
                else if (data.tag === "margin beside the tab strip")
                    mouseClick(tabs, tabs.width + 3, tabs.height / 2)
                else if (data.tag === "active tab")
                    mouseClick(findChild(page, "browserTabRow"), 60, tabs.height / 2)
                else if (data.tag === "command bar") {
                    const bar = findChild(page, "browserCommandBar")
                    mouseClick(bar, bar.width * 0.6, bar.height / 2)
                } else if (data.tag === "command button")
                    mouseClick(findChild(page, "command_properties"))
                else if (data.tag === "sidebar heading")
                    mouseClick(findChild(sidebar, "sidebarNetworkHeading"))
                else
                    mouseClick(pane, pane.width / 2, pane.height - 90)
                tryCompare(pane, "locationEditMode", false, 1000)
                compare(field.activeFocus, false)
            }
            function test_the_closing_click_still_reaches_its_target() {
                const pane = page.activePane
                const count = page.tabs.length
                pane.focusLocationField()
                tryCompare(findChild(pane, "browserLocationField"), "activeFocus", true)
                mouseClick(findChild(page, "browserNewTabButton"))
                tryVerify(function() { return page.tabs.length === count + 1 })
                tryCompare(page.activePane, "locationEditMode", false, 1000)
                page.closeTab(page.tabs.length - 1)
                tryVerify(function() { return page.tabs.length === count })
            }
            function test_clicking_a_suggestion_still_uses_it() {
                const pane = page.activePane
                pane.focusLocationField()
                const field = findChild(pane, "browserLocationField")
                tryCompare(field, "activeFocus", true)
                field.text = "/"
                pane.updateLocationCompletions()
                const popup = findChild(pane, "locationCompletionPopup")
                tryCompare(popup, "opened", true)
                const before = pane.directory.location
                mouseClick(popup.contentItem, popup.width / 2, 15)
                tryVerify(function() { return field.text !== "/" || pane.directory.location !== before }, 1000)
            }
            function test_click_in_the_address_field_keeps_it_open() {
                const pane = page.activePane
                pane.focusLocationField()
                const field = findChild(pane, "browserLocationField")
                tryCompare(field, "activeFocus", true)
                // The top edge is the part closest to the tab strip.
                mouseClick(field, field.width / 2, 2)
                wait(50)
                compare(pane.locationEditMode, true)
                compare(field.activeFocus, true)
            }
            function test_star_toggles_the_open_folder_in_favorites() {
                const pane = page.activePane
                const star = findChild(pane, "browserFavoriteButton")
                const refresh = findChild(pane, "browserRefreshButton")
                verify(star && star.visible)
                const location = pane.directory.location
                verify(!favorites.contains(location))
                verify(star.mapToItem(pane, 0, 0).x >= refresh.mapToItem(pane, refresh.width, 0).x)
                const plain = String(star.icon.source)
                verify(plain.indexOf("favorite-symbolic.svg") >= 0)

                mouseClick(star)
                verify(favorites.contains(location))
                compare(favorites.count, 1)
                compare(star.favorite, true)
                verify(String(star.icon.source) !== plain)
                verify(!pane.locationEditMode, "the click must not open the address field")

                mouseClick(star)
                verify(!favorites.contains(location))
                compare(star.favorite, false)
            }
            function test_star_follows_changes_made_elsewhere() {
                const pane = page.activePane
                const star = findChild(pane, "browserFavoriteButton")
                favorites.addFavorite(pane.directory.location)
                compare(star.favorite, true)
                favorites.removeFavorite(pane.directory.location)
                compare(star.favorite, false)
            }
            // A copy or rename that finishes selects its result.
            function finishResult(pane, name) {
                pane.armResultSelectionForNames([name], pane.directory.location)
                pane.pendingResultAwaitRefresh = true
                pane.finalizePendingResultSelection()
                compare(pane.pendingResultSelection, false)
                wait(50)
            }
            function test_finished_operation_leaves_the_keyboard_in_an_open_dialog() {
                const pane = page.activePane
                tryVerify(function() { return !pane.directory.loading && pane.directory.count > 1 })
                pane.forceActiveFocus()
                pane.showNewFileDialog()
                const input = window.activeFocusItem
                verify(input && input.text === "New File.txt")
                finishResult(pane, pane.directory.itemAt(0).name)
                const kept = window.activeFocusItem === input
                keyClick(Qt.Key_Escape)
                tryVerify(function() { return !pane.keyboardInUse || !pane.keyboardInUse() })
                verify(kept)
                pane.forceActiveFocus()
                finishResult(pane, pane.directory.itemAt(1).name)
                compare(window.activeFocusItem, pane)
                pane.clearSelection()
            }
            function test_finished_operation_does_not_end_an_inline_rename() {
                const pane = page.activePane
                tryVerify(function() { return !pane.directory.loading && pane.directory.count > 1 })
                pane.selectIndex(0, Qt.NoModifier)
                pane.beginInlineRename()
                tryVerify(function() { return pane.inlineRenameEditor && pane.inlineRenameEditor.activeFocus })
                const url = pane.inlineRenameUrl
                finishResult(pane, pane.directory.itemAt(1).name)
                const kept = pane.inlineRenameUrl === url && pane.inlineRenameEditor && pane.inlineRenameEditor.activeFocus
                pane.cancelInlineRename()
                pane.clearSelection()
                verify(kept)
            }
            function test_batch_rename_dialog_takes_typing_at_once() {
                const pane = page.activePane
                tryVerify(function() { return !pane.directory.loading && pane.directory.count > 1 })
                pane.setSelectedUrls([pane.directory.itemAt(0).itemUrl, pane.directory.itemAt(1).itemUrl], 0, 0)
                pane.renameSelection()
                const input = window.activeFocusItem
                const ready = input && input.text === "New name ###" && input.selectedText === input.text
                keyClick(Qt.Key_Escape)
                const dialog = findChild(pane, "renameDialog")
                if (dialog) { dialog.close(); tryCompare(dialog, "visible", false) }
                pane.clearSelection()
                verify(ready)
            }
            function test_context_menu_preserves_selected_text_data() {
                return [{tag: "address", address: true}, {tag: "search", address: false}]
            }
            function test_context_menu_preserves_selected_text(data) {
                const pane = page.activePane
                if (data.address) pane.focusLocationField()
                else pane.showSearch()
                const field = findChild(pane, data.address ? "browserLocationField" : "browserSearchField")
                tryCompare(field, "activeFocus", true)
                // Focus is assigned on callLater; allow the newly visible
                // search row to finish its layout before pointer input.
                wait(50)
                if (!data.address) field.text = "Selected search text"
                const text = field.text
                field.select(1, 7)
                const selected = field.selectedText
                mouseClick(field, field.width - 15, field.height / 2, Qt.RightButton)
                const menu = findChild(pane, "browserTextEditMenu")
                tryCompare(menu, "opened", true)
                compare(field.text, text)
                compare(field.selectedText, selected)
                if (data.address) verify(pane.locationEditMode)
                const position = menu.parent.mapToItem(window.contentItem, menu.x, menu.y)
                verify(position.x >= 0 && position.y >= 0)
                verify(position.x + menu.width <= window.width)
                const copyAction = menu.itemAt(4)
                verify(copyAction.enabled)
                mouseClick(copyAction, copyAction.width / 2, copyAction.height / 2)
                tryCompare(menu, "visible", false)
                clipboardProbe.text = ""
                clipboardProbe.paste()
                compare(clipboardProbe.text, selected)
            }
        }
    }
}
