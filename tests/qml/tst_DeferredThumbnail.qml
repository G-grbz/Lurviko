import QtQuick
import QtTest
import Lurviko.App

Item {
    width: 200
    height: 200

    Component {
        id: thumbnail
        DeferredThumbnail {
            candidateSource: Qt.resolvedUrl("../../assets/icons/png/music-cover.png")
            fileIdentity: "/photos/first.jpg"
            fileSuffix: "jpg"
            fileSize: 1000
            videoSettleDelay: 1500
            imageSettleDelay: 400
        }
    }

    TestCase {
        name: "DeferredThumbnail"
        when: windowShown

        function test_only_fresh_files_wait_data() {
            return [
                {tag: "old file", modified: new Date(Date.now() - 86400000), waits: false},
                {tag: "date far in the future", modified: new Date(2230, 7, 30), waits: false},
                {tag: "just written", modified: new Date(), waits: true}
            ]
        }

        function test_only_fresh_files_wait(data) {
            const item = createTemporaryObject(thumbnail, this, {fileModified: data.modified})
            verify(item)
            wait(60)
            compare(item.settledSource.length > 0, !data.waits)
            tryVerify(function() { return item.settledSource.length > 0 }, 2000)
        }

        function replaced(suffix, modified) {
            const item = createTemporaryObject(thumbnail, this, {
                fileSuffix: suffix, fileModified: new Date(Date.now() - 86400000)})
            verify(item)
            tryVerify(function() { return item.settledSource.length > 0 }, 1000)
            overwrite(item, modified, 2000)
            return item
        }
        function overwrite(item, modified, size) {
            item.fileModified = modified
            item.fileSize = size
            item.candidateSource = Qt.resolvedUrl("../../assets/icons/png/music-cover.png") + "?" + size
        }

        function test_replaced_image_with_an_older_date_is_shown_at_once() {
            const item = replaced("svg", new Date(Date.now() - 3600000))
            wait(60)
            compare(item.settledSource, item.candidateSource)
        }
        function test_growing_image_is_decoded_once_after_the_last_write() {
            const item = replaced("png", new Date())
            const before = item.settledSource
            for (let size = 2001; size < 2007; ++size) {
                wait(150)
                compare(item.settledSource, before)
                overwrite(item, new Date(), size)
            }
            tryVerify(function() { return item.settledSource === item.candidateSource }, 1000)
        }
        function test_replaced_video_still_waits_for_the_long_delay() {
            const item = replaced("mkv", new Date(Date.now() - 3600000))
            wait(700)
            compare(item.settledSource, "")
            tryVerify(function() { return item.settledSource === item.candidateSource }, 2000)
        }

        // Scrolling gives a recycled delegate another file.
        function test_recycled_delegate_shows_a_future_dated_file_at_once() {
            const item = createTemporaryObject(thumbnail, this, {fileModified: new Date(2230, 7, 30)})
            verify(item)
            tryCompare(item, "displayReady", true)
            item.fileIdentity = "/photos/second.jpg"
            wait(60)
            verify(item.settledSource.length > 0)
            compare(item.displayReady, true)
        }
    }
}
