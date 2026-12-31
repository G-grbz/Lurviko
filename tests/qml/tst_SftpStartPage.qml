import QtQuick
import QtQuick.Controls
import QtTest
import Lurviko.App
import Lurviko.Backend

Item {
    width: 1100; height: 800
    ApplicationWindow {
        id: window
        width: 1100; height: 800; visible: true
        LanguageManager { id: language; language: "tr" }
        FavoritesModel { id: favorites }
        AdminEditManager { id: admin }
        QtObject { id: auth; property string googleAccessToken: ""; property string oneDriveAccessToken: "" }
        QtObject { id: prefs; property bool showGoogle: false; property bool showOneDrive: false; property bool showDropbox: false; property bool showNextcloud: false; property bool showOwnCloud: false; property bool showMega: false; property bool showPCloud: false; property bool showWebDav: false }
        QtObject { id: cloud; property string accessToken: ""; signal refreshRequested() }
        BrowserPane {
            id: pane
            anchors.fill: parent
            initialLocation: String(fileArtworkFixtureUrl)
            lang: language; favoritesModel: favorites; adminEditor: admin
            cloudAuth: auth; cloudIntegrationPreferences: prefs; googleDrive: cloud; oneDrive: cloud
        }
        SftpConnections {
            id: standalone
            visible: false
            lang: language
        }
        QuickAccessModel { id: history }
        SftpConnections {
            id: managed
            anchors.fill: parent
            visible: false
            active: visible
            lang: language
            recentLocations: history.recentLocations
            onRemoveRecentRequested: function(locations) { history.removeRecentLocations(locations) }
        }
        SignalSpy { id: managedOpened; target: managed; signalName: "openLocation" }
        SignalSpy { id: opened; target: standalone; signalName: "openLocation" }
        TestCase {
            name: "SftpStartPage"
            when: windowShown

            function test_root_shows_start_page_instead_of_error() {
                const page = findChild(pane, "sftpConnections")
                verify(!page.visible)
                // Leaving while the first listing is still being drawn makes
                // Qt warn about delegates it cancels; that is not tested here.
                tryVerify(function() { return !pane.directory.loading && pane.directory.count > 0 }, 10000)
                const grid = findChild(pane, "fileGridView")
                let drawn = -1, unchanged = 0
                tryVerify(function() {
                    const now = grid.contentItem.children.length
                    unchanged = now > 1 && now === drawn ? unchanged + 1 : 0
                    drawn = now
                    return unchanged >= 5
                }, 15000)
                pane.currentLocation = "sftp://"
                tryCompare(page, "visible", true)
                verify(page.active)
                const view = findChild(pane, "fileGridView")
                verify(!view.visible || !view.parent.visible)
                pane.currentLocation = String(fileArtworkFixtureUrl)
                tryCompare(page, "visible", false)
            }

            function test_form_builds_safe_urls_data() {
                return [
                    {tag: "one-line", host: "me@nas.local:2222/srv/data", user: "", port: "", path: "", url: "sftp://me@nas.local:2222/srv/data"},
                    {tag: "fields", host: "nas.local", user: "ayse", port: "2200", path: "/home/ayse/Belgeler", url: "sftp://ayse@nas.local:2200/home/ayse/Belgeler"},
                    {tag: "fields-override", host: "me@nas", user: "you", port: "", path: "", url: "sftp://you@nas"},
                    {tag: "home", host: "10.0.0.5", user: "", port: "", path: "", url: "sftp://10.0.0.5"},
                    {tag: "injection", host: "-oProxyCommand=x", user: "", port: "", path: "", url: ""},
                    {tag: "relative-folder", host: "nas", user: "", port: "", path: "docs", url: ""}
                ]
            }
            function test_form_builds_safe_urls(data) {
                opened.clear()
                findChild(standalone, "sftpHostField").text = data.host
                findChild(standalone, "sftpUserField").text = data.user
                findChild(standalone, "sftpPortField").text = data.port
                findChild(standalone, "sftpPathField").text = data.path
                standalone.connectFromForm()
                if (data.url.length) {
                    compare(opened.count, 1)
                    compare(opened.signalArguments[0][0], data.url)
                    compare(standalone.errorText, "")
                } else {
                    compare(opened.count, 0)
                    verify(standalone.errorText.length > 0)
                }
            }

            function tiles(name) {
                const found = []
                const visit = function(item) {
                    if (item.objectName === name && item.visible) found.push(item)
                    for (let i = 0; i < item.children.length; ++i) visit(item.children[i])
                }
                visit(managed)
                return found
            }
            function press(tile, button) {
                const target = findChild(tile, button)
                verify(target && target.visible, button)
                const flick = findChild(managed, "sftpScroller").contentItem
                flick.contentY = Math.max(0, Math.min(flick.contentHeight - flick.height,
                    target.mapToItem(flick.contentItem, 0, 0).y - 200))
                wait(20)
                mouseClick(target)
            }
            function dialogItem(dialog, name) { return findChild(findChild(managed, dialog).contentItem, name) }
            function accept(dialog, button) {
                const popup = findChild(managed, dialog)
                tryCompare(popup, "opened", true)
                mouseClick(dialogItem(dialog, button))
            }

            function test_entries_can_be_edited_and_removed() {
                pane.visible = false
                managed.visible = true
                // Other test files share this history.
                history.removeRecentLocations(history.recentLocations.map(function(entry) { return entry.location }))
                for (const location of [String(fileArtworkFixtureUrl), "sftp://gateway/var", "sftp://nas", "sftp://gateway"])
                    history.setLastLocation(location)
                tryVerify(function() { return tiles("sftpConfigTile").length === 2 && tiles("sftpKnownTile").length === 3
                                              && tiles("sftpRecentTile").length === 3 }, 10000)

                // A recent connection goes at once, the server is not opened.
                press(tiles("sftpRecentTile")[1], "sftpTileRemove")
                tryVerify(function() { return tiles("sftpRecentTile").length === 2 })
                verify(tiles("sftpRecentTile").every(function(tile) { return tile.url !== "sftp://nas" }))
                press(managed, "sftpClearRecent")
                tryVerify(function() { return tiles("sftpRecentTile").length === 0 })
                // Only SFTP entries go; other visited folders stay.
                compare(history.recentLocations.length, 1)
                compare(history.recentLocations[0].location, String(fileArtworkFixtureUrl))

                // ~/.ssh/config: edit, then remove after confirmation.
                press(tiles("sftpConfigTile")[0], "sftpTileEdit")
                tryCompare(findChild(managed, "sftpEditDialog"), "opened", true)
                compare(dialogItem("sftpEditDialog", "sftpEditName").text, "gateway")
                compare(dialogItem("sftpEditDialog", "sftpEditHost").text, "192.0.2.1")
                compare(dialogItem("sftpEditDialog", "sftpEditUser").text, "root")
                verify(!dialogItem("sftpEditDialog", "sftpEditPath").visible)
                dialogItem("sftpEditDialog", "sftpEditName").text = "nas"
                accept("sftpEditDialog", "sftpEditSave")
                verify(dialogItem("sftpEditDialog", "sftpEditError").text.length > 0)   // name in use
                dialogItem("sftpEditDialog", "sftpEditName").text = "router"
                dialogItem("sftpEditDialog", "sftpEditPort").text = "2200"
                accept("sftpEditDialog", "sftpEditSave")
                tryCompare(findChild(managed, "sftpEditDialog"), "visible", false)
                tryVerify(function() { const all = tiles("sftpConfigTile")
                    return all.length === 2 && all[0].title === "router" && all[0].subtitle === "root@192.0.2.1:2200" })
                press(tiles("sftpConfigTile")[0], "sftpTileRemove")
                accept("sftpConfirmDialog", "sftpConfirmAccept")
                tryVerify(function() { const all = tiles("sftpConfigTile"); return all.length === 1 && all[0].title === "nas" })
                tryCompare(findChild(managed, "sftpConfirmDialog"), "visible", false)

                // known_hosts: one server, then the rest.
                press(tiles("sftpKnownTile")[0], "sftpTileRemove")
                accept("sftpConfirmDialog", "sftpConfirmAccept")
                tryVerify(function() { return tiles("sftpKnownTile").length === 2 })
                tryCompare(findChild(managed, "sftpConfirmDialog"), "visible", false)
                press(managed, "sftpClearKnown")
                accept("sftpConfirmDialog", "sftpConfirmAccept")
                tryVerify(function() { return tiles("sftpKnownTile").length === 0 })
                tryCompare(findChild(managed, "sftpConfirmDialog"), "visible", false)

                // Saved servers.
                findChild(managed, "sftpHostField").text = "me@backup.example/srv"
                managed.saveCurrent()
                tryVerify(function() { return tiles("sftpSavedTile").length === 1 })
                press(tiles("sftpSavedTile")[0], "sftpTileEdit")
                tryCompare(findChild(managed, "sftpEditDialog"), "opened", true)
                compare(dialogItem("sftpEditDialog", "sftpEditPath").text, "/srv")
                dialogItem("sftpEditDialog", "sftpEditName").text = "Yedek"
                dialogItem("sftpEditDialog", "sftpEditPath").text = "/data"
                accept("sftpEditDialog", "sftpEditSave")
                tryCompare(findChild(managed, "sftpEditDialog"), "visible", false)
                compare(managed.saved.length, 1)
                compare(managed.saved[0].name, "Yedek")
                compare(managed.saved[0].url, "sftp://me@backup.example/data")
                press(tiles("sftpSavedTile")[0], "sftpTileRemove")
                accept("sftpConfirmDialog", "sftpConfirmAccept")
                tryVerify(function() { return tiles("sftpSavedTile").length === 0 })
                compare(managedOpened.count, 0)
            }
            function cleanup() {
                managed.visible = false
                pane.visible = true
            }

            function test_saved_servers_round_trip() {
                findChild(standalone, "sftpHostField").text = "backup.example"
                findChild(standalone, "sftpUserField").text = "ops"
                findChild(standalone, "sftpPortField").text = ""
                findChild(standalone, "sftpPathField").text = "/srv"
                findChild(standalone, "sftpSaveName").text = "Yedek"
                standalone.saveCurrent()
                compare(standalone.saved.length, 1)
                compare(standalone.saved[0].name, "Yedek")
                compare(standalone.saved[0].url, "sftp://ops@backup.example/srv")
                standalone.saveCurrent()                    // same server is not duplicated
                compare(standalone.saved.length, 1)
                standalone.removeSaved("sftp://ops@backup.example/srv")
                compare(standalone.saved.length, 0)
            }
        }
    }
}
