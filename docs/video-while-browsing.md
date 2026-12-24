# Watching a video while browsing

Videos opened from folders, the Videos category and DLNA play in one viewer that
`qml/Main.qml` owns. Changing folder, closing a tab or going to Discover does not
end them. The buttons at the top right of the viewer choose where the picture is:

| Mode | Picture | Keyboard |
| --- | --- | --- |
| `full` | Covers the main window (default) | Video |
| `split` | Right part of the workspace, on every page; the divider can be dragged | Files |
| `pip` | Floating inside the main window; drag to move, drag a corner to resize, double-click for the full view, wheel for volume | Files |
| `window` | Independent window with its own taskbar entry | Video while that window is active |
| `mini` | None; a playing video pauses and resumes when its picture is shown again | Files |

The sidebar's video button (next to the mini music player) opens a card with
playback controls and the same modes. Another video opened meanwhile continues in
the current mode; from `mini` it returns to the last mode with a picture. Play in
the card continues a minimized video as sound only, without decoding pictures.

## Implementation notes

- `VideoViewer.presentation` is the chosen mode and `placement` the effective one:
  full screen overrides it, and `split` floats as `pip` while the window has no
  room for the page and the picture (`videoSplitSlot.hasRoom`,
  `minimumPageWidth` of the page).
- `capturesKeyboard` decides whether playback keys reach the video.
  `VideoPlayerInputManager`, the shortcuts in `Main.qml` and the file shortcuts
  all follow it.
- Changing the mode never reloads the media. Moving between windows uses the same
  hand-over as full screen (`movingToWindow`).
- Picture in picture lives inside the main window. Wayland gives applications no
  way to keep an ordinary window above others.
- Private Vault previews keep their own viewer without these modes
  (`browseAlong: false`): their decrypted files must close with the vault page.
- File dialogs have no window-wide player and use the pane's own viewer.

`tests/qml/tst_VideoWhileBrowsing.qml` plays a real file through every mode.
