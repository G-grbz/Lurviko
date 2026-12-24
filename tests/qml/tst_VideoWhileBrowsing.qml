import QtQuick
import QtQuick.Controls
import QtTest
import Lurviko.App
import Lurviko.Backend

Item {
    width: 1100
    height: 700
    ApplicationWindow {
        id: window
        width: 1100
        height: 700
        visible: true
        property bool mediaViewerConsumesF11: false
        property var activeVideoViewer: null
        property int pageKeys: 0
        property int pageClicks: 0
        property string browsedTo: ""
        function focusCurrentPage() { browserPage.forceActiveFocus() }
        LanguageManager { id: language }

        // The page the user browses, with the split slot next to it.
        FocusScope {
            id: browserPage
            focus: true
            width: splitSlot.visible ? 600 : parent.width
            height: parent.height
            Keys.onPressed: function(event) { window.pageKeys += 1; event.accepted = true }
            MouseArea { anchors.fill: parent; onClicked: { browserPage.forceActiveFocus(); window.pageClicks += 1 } }
        }
        Item {
            id: splitSlot
            x: 610
            y: 20
            width: 480
            height: parent.height - 40
            visible: viewer.visible && viewer.presentation === "split"
        }
        VideoViewer {
            id: viewer
            lang: language
            hostWindow: window
            browseAlong: true
            splitSlot: splitSlot
            onBrowseRequested: function(location) { window.browsedTo = location }
        }
        VideoViewer {
            id: vaultViewer
            lang: language
            hostWindow: window
            resetMediaOnClose: true
        }
        Item {
            id: sidebar
            width: 260
            height: parent.height
            MiniVideoControl {
                id: mini
                lang: language
                player: viewer
                panel: sidebar
                y: sidebar.height - 40
            }
        }

        SignalSpy { id: hidden; target: viewer; signalName: "controlsVisibleChanged" }

        TestCase {
            id: tests
            name: "VideoWhileBrowsing"
            when: windowShown

            function files() {
                return ["first.mp4", "second.mp4"].map(function(name) {
                    const url = videoBrowsingFixtureUrl + "/" + name
                    const path = decodeURIComponent(url.replace(/^file:\/\//, ""))
                    return { name: name, path: path, url: url, size: 1000, modifiedMs: 0,
                             parentPath: path.substring(0, path.lastIndexOf("/")) }
                })
            }
            function start() {
                viewer.openFiles(files(), 0)
                tryVerify(function() { return viewer.firstVideoFrameReady && viewer.playing }, 10000, "No playback")
                viewer.seekTo(20000)
                tryVerify(function() { return viewer.position >= 20000 }, 5000)
            }
            // Every change of view must continue, not start the file again.
            function verifyContinues(message) {
                const before = viewer.position
                verify(before >= 20000, message + ": position was lost (" + before + ")")
                tryVerify(function() { return viewer.playing && viewer.position > before }, 5000, message)
                compare(viewer.currentTitle, "first.mp4")
            }
            function init() {
                window.requestActivate()
                tryCompare(window, "active", true)
                browserPage.forceActiveFocus()
                window.pageKeys = 0
                window.pageClicks = 0
                window.browsedTo = ""
            }
            function cleanup() {
                viewer.close()
                vaultViewer.close()
                PlaybackResumeManager.clear(files()[0].path)
                PlaybackResumeManager.clear(files()[1].path)
                tryVerify(function() { return !viewer.visible && !vaultViewer.visible })
            }

            function test_playback_continues_in_every_mode() {
                start()
                compare(viewer.presentation, "full")
                verify(viewer.modal)
                for (const mode of ["pip", "split", "mini", "window", "pip", "full", "mini", "split", "full"]) {
                    viewer.setPresentation(mode)
                    tryCompare(viewer, "presentation", mode)
                    tryCompare(viewer, "movingToWindow", false)
                    verify(viewer.visible)
                    compare(viewer.modal, mode === "full", mode)
                    if (mode === "mini") {
                        tryVerify(function() { return viewer.paused })
                        verify(viewer.position >= 20000)
                    } else verifyContinues(mode)
                }
                compare(window.activeVideoViewer, viewer)
            }

            function test_geometry_follows_the_mode() {
                start()
                viewer.setPresentation("split")
                tryCompare(viewer, "width", splitSlot.width)
                compare(viewer.height, splitSlot.height)
                const corner = viewer.contentItem.mapToItem(null, 0, 0)
                compare(Math.round(corner.x), 610)
                compare(Math.round(corner.y), 20)
                splitSlot.x = 700
                splitSlot.width = 390
                tryCompare(viewer, "width", 390)
                tryVerify(function() { return Math.round(viewer.contentItem.mapToItem(null, 0, 0).x) === 700 })
                splitSlot.x = 610
                splitSlot.width = 480

                viewer.setPresentation("pip")
                tryVerify(function() { return viewer.width < 500 })
                verify(Math.abs(viewer.width / viewer.height - 16 / 9) < 0.02)
                verify(viewer.x + viewer.width <= window.width && viewer.y + viewer.height <= window.height)

                viewer.setPresentation("mini")
                verify(viewer.x + viewer.width < 0, "Nothing is left on the page")
            }

            function test_browsing_keeps_mouse_and_keyboard_data() {
                return [{tag: "pip"}, {tag: "split"}, {tag: "mini"}]
            }
            function test_browsing_keeps_mouse_and_keyboard(data) {
                start()
                verify(viewer.capturesKeyboard)
                verify(window.mediaViewerConsumesF11)
                viewer.setPresentation(data.tag)
                tryCompare(viewer, "presentation", data.tag)
                verify(!viewer.capturesKeyboard)
                verify(!window.mediaViewerConsumesF11)
                verify(browserPage.activeFocus, "The file view gets the focus back")
                mouseClick(browserPage, 300, 100)
                compare(window.pageClicks, 1)
                const before = window.pageKeys
                keyClick(Qt.Key_Space)
                keyClick(Qt.Key_Down)
                keyClick(Qt.Key_Escape)
                compare(window.pageKeys - before, 3)
                verify(viewer.visible)
                compare(viewer.playing, data.tag !== "mini", "Keys for the files do not reach the video")
                if (data.tag !== "mini") {
                    // Using the picture's buttons does not take the keyboard either.
                    viewer.revealControls()
                    mouseClick(findChild(viewer.contentItem, "videoCompactPlayButton"))
                    tryVerify(function() { return viewer.paused })
                    verify(browserPage.activeFocus)
                }
                viewer.setPresentation("full")
                tryVerify(function() { return viewer.capturesKeyboard })
                verify(window.mediaViewerConsumesF11)
            }

            function test_split_without_room_floats() {
                start()
                viewer.setPresentation("split")
                viewer.splitSlot = null
                compare(viewer.placement, "pip")
                tryVerify(function() { return viewer.width < 500 && viewer.x + viewer.width <= window.width })
                viewer.splitSlot = splitSlot
                compare(viewer.placement, "split")
                tryCompare(viewer, "width", splitSlot.width)
                verifyContinues("split with and without room")
            }

            // The focused file can disappear with its page during the video.
            function test_focus_returns_without_the_previous_item() {
                start()
                viewer.browserFocusItem = null
                viewer.setPresentation("split")
                tryVerify(function() { return browserPage.activeFocus })
            }

            function test_pip_moves_and_resizes_inside_the_window() {
                start()
                viewer.setPresentation("pip")
                tryVerify(function() { return viewer.width > 0 && viewer.width < 500 })
                const area = findChild(viewer.contentItem, "videoPipDragArea")
                const right = viewer.x + viewer.width
                const startX = viewer.x
                mousePress(area, 100, 100)
                mouseMove(area, 80, 80)
                mouseMove(area, 60, 60)
                mouseRelease(area, 60, 60)
                verify(viewer.x < startX, "Dragging moves the picture")
                verify(viewer.playing, "Dragging is not a click")
                viewer.movePip(-500, -500)
                verify(viewer.x >= 0 && viewer.y >= 0)
                viewer.movePip(5000, 5000)
                compare(Math.round(viewer.x + viewer.width), Math.round(right))
                const before = viewer.width
                const corner = findChild(viewer.contentItem, "videoPipResizeTopLeft")
                mousePress(corner, 4, 4)
                mouseMove(corner, -40, -20)
                mouseRelease(corner, -40, -20)
                verify(viewer.width > before)
                verify(Math.abs(viewer.x + viewer.width - right) <= 2, "The opposite corner stays")
                viewer.resizePip(420)
                mouseClick(area, 100, 100)
                tryVerify(function() { return viewer.paused })
            }

            // An empty spot of a bar, away from its buttons: the bars used to
            // hide and show again without end while the pointer rested there.
            function test_pip_bars_stay_under_the_pointer_data() {
                return [{tag: "top", fromTop: true}, {tag: "bottom", fromTop: false}]
            }
            function test_pip_bars_stay_under_the_pointer(data) {
                start()
                viewer.setPresentation("pip")
                tryVerify(function() { return viewer.width > 0 && viewer.width < 500 })
                const layer = findChild(viewer.contentItem, "videoCompactControls")
                mouseMove(browserPage, 300, 100)
                tryCompare(viewer, "controlsVisible", false)
                mouseMove(layer, 100, layer.height / 2)
                tryCompare(viewer, "controlsVisible", true)
                hidden.clear()
                const y = data.fromTop ? 10 : layer.height - 14
                for (let i = 0; i < 12; ++i) {
                    mouseMove(layer, 90 + i % 3, y)
                    wait(60)
                }
                wait(2200) // longer than the automatic hiding
                compare(hidden.count, 0, "The bars flicker")
                verify(viewer.controlsVisible)
                mouseMove(browserPage, 300, 100)
                tryCompare(viewer, "controlsVisible", false, 1000, "Leaving the picture hides them")
            }

            function test_next_video_keeps_the_mode() {
                start()
                viewer.setPresentation("pip")
                viewer.openFiles([files()[1]], 0)
                tryCompare(viewer, "currentTitle", "second.mp4")
                tryVerify(function() { return viewer.playing && viewer.position < 15000 }, 10000)
                compare(viewer.presentation, "pip")
                verify(PlaybackResumeManager.positionFor(files()[0].path) >= 20000, "First video remembers its place")
                // Opening one while minimized shows a picture again.
                viewer.setPresentation("mini")
                viewer.openFiles(files(), 0)
                tryCompare(viewer, "presentation", "pip")
            }

            function test_minimizing_pauses_and_resumes() {
                start()
                viewer.setPresentation("pip")
                viewer.setPresentation("mini")
                tryVerify(function() { return viewer.paused })
                const at = viewer.position
                wait(700)
                compare(viewer.position, at, "It really stands still")
                viewer.setPresentation("pip")
                tryVerify(function() { return viewer.playing && viewer.position > at }, 5000, "Resumes")
                verify(viewer.position < at + 5000, "From the same place")
            }
            function test_minimizing_keeps_the_users_pause() {
                start()
                viewer.setPresentation("pip")
                viewer.pause()
                tryVerify(function() { return viewer.paused })
                viewer.setPresentation("mini")
                viewer.setPresentation("pip")
                wait(500)
                verify(viewer.paused, "Paused by the user stays paused")
            }

            function test_same_video_goes_on() {
                start()
                viewer.setPresentation("mini")
                viewer.openFiles(files(), 0)
                compare(viewer.presentation, "full")
                verifyContinues("same file")
            }

            function test_separate_window() {
                start()
                viewer.setPresentation("window")
                const separate = inputTestHelper.objectChild(viewer, "videoDetachedWindow")
                verify(separate !== null)
                tryCompare(separate, "visible", true)
                tryVerify(function() { return viewer.parent === separate.contentItem })
                compare(viewer.width, separate.width)
                tryCompare(viewer, "movingToWindow", false)
                viewer.toggleHostFullScreen()
                tryVerify(function() { return viewer.viewerFullScreen && !viewer.movingToWindow })
                viewer.toggleHostFullScreen()
                tryVerify(function() { return !viewer.viewerFullScreen && !viewer.movingToWindow })
                compare(viewer.presentation, "window")
                tryVerify(function() { return viewer.parent === separate.contentItem })
                verifyContinues("full screen and back")
                separate.close()
                tryCompare(viewer, "visible", false)
                compare(viewer.presentation, "full")
                compare(window.activeVideoViewer, null)
                verify(!window.mediaViewerConsumesF11)
            }

            function test_open_location_keeps_the_video() {
                start()
                viewer.browseRequested.connect(function() {})
                const button = findChild(viewer.contentItem, "videoOpenLocationButton")
                verify(button !== null)
                button.clicked()
                compare(viewer.presentation, "pip")
                compare(window.browsedTo, files()[0].parentPath)
                verifyContinues("open location")
            }

            function test_sidebar_card() {
                verify(!mini.visible)
                start()
                verify(mini.visible)
                viewer.setPresentation("mini")
                mini.toggleCard()
                tryCompare(mini.card, "opened", true)
                compare(findChild(mini.card.contentItem, "miniVideoTitle").text, "first.mp4")
                compare(viewer.paused, true)
                mouseClick(findChild(mini.card.contentItem, "miniVideoPlayButton"))
                tryVerify(function() { return viewer.playing })
                compare(viewer.presentation, "mini", "Sound only")
                mouseClick(findChild(mini.card.contentItem, "miniVideoSplitButton"))
                tryCompare(viewer, "presentation", "split")
                tryCompare(mini.card, "visible", false)
                mini.toggleCard()
                tryCompare(mini.card, "opened", true)
                mouseClick(findChild(mini.card.contentItem, "miniVideoCloseButton"))
                tryCompare(viewer, "visible", false)
                verify(!mini.visible)
            }

            // Decrypted vault previews must end with their page.
            function test_vault_viewer_has_no_browsing_modes() {
                start()
                viewer.setPresentation("pip")
                vaultViewer.files = files()
                vaultViewer.openAt(1)
                tryVerify(function() { return vaultViewer.visible })
                verify(!viewer.visible, "One video at a time")
                compare(window.activeVideoViewer, vaultViewer)
                verify(window.mediaViewerConsumesF11)
                vaultViewer.setPresentation("mini")
                compare(vaultViewer.presentation, "full")
                verify(!findChild(vaultViewer.contentItem, "videoPresentationPanel").visible)
            }
        }
    }
}
