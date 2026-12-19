import QtQuick

// Pauses a view's delegate recycling while its rows or its model change.
//
// With reuseItems on, Qt (seen with 6.12.1) keeps delegates with old data when
// rows are inserted, removed or moved, and when the model is detached and set
// again (switching tabs or view modes). Such a delegate fights with the real one
// over the inline rename editor, or shows a wrong file name in a row. Turning
// recycling off altogether made scrolling the grid about ten times as expensive.
QtObject {
    id: guard

    required property Flickable view
    readonly property var model: view ? view.model : null
    property bool rowsChanging: false

    onModelChanged: pause()

    function pause() {
        if (rowsChanging)
            return
        rowsChanging = true
        Qt.callLater(resume)
    }

    function resume() {
        // The delegates of changed rows are released by the next layout.
        if (view)
            view.forceLayout()
        rowsChanging = false
    }

    readonly property Connections rowChanges: Connections {
        target: guard.model
        function onRowsAboutToBeInserted() { guard.pause() }
        function onRowsAboutToBeRemoved() { guard.pause() }
        function onRowsAboutToBeMoved() { guard.pause() }
    }
}
