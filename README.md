<p align="center">
  <img src="assets/icons/png/logo.png" width="96" alt="Lurviko logo">
</p>

<p align="center">Your files, media and cloud storage in one Linux desktop app.</p>
<p align="center">
  <a href="https://github.com/G-grbz/Lurviko/actions/workflows/ci.yml"><img src="https://github.com/G-grbz/Lurviko/actions/workflows/ci.yml/badge.svg" alt="Build and tests"></a>
  <a href="https://github.com/G-grbz/Lurviko/actions/workflows/codeql.yml"><img src="https://github.com/G-grbz/Lurviko/actions/workflows/codeql.yml/badge.svg" alt="CodeQL"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-GPL--3.0--or--later-blue" alt="Source license: GPL 3.0 or later"></a>
  <img src="https://img.shields.io/badge/platform-Linux-FCC624?logo=linux&logoColor=black" alt="Platform: Linux">
  <img src="https://img.shields.io/badge/Qt-6.8%2B-41CD52?logo=qt&logoColor=white" alt="Qt 6.8 or newer">
  <img src="https://img.shields.io/badge/KDE%20Frameworks-6-1D99F3?logo=kde&logoColor=white" alt="KDE Frameworks 6">
</p>
<p align="center"><a href="#features">Features</a> · <a href="#screenshots">Screenshots</a> · <a href="#build-and-install">Build & install</a> · <a href="#distribution-support">Distribution support</a> · <a href="CONTRIBUTING.md">Contribute</a></p>

Lurviko is a modern Qt Quick file manager for Linux, designed primarily for KDE Plasma and built on Qt 6 and KDE Frameworks 6. It combines everyday file operations with an Explore dashboard, indexed media libraries and built-in image, video and music players.

This is an actively developed Linux desktop application. The repository currently provides source builds; official AppImage or Flatpak packages are not yet shipped.

## Screenshots

<table>
  <tr>
    <td width="50%" align="center"><strong>Dark theme</strong></td>
    <td width="50%" align="center"><strong>Light theme</strong></td>
  </tr>
  <tr>
    <td><img src="dark.png" alt="Lurviko in dark mode"></td>
    <td><img src="light.png" alt="Lurviko in light mode"></td>
  </tr>
</table>

The screenshots show the current application with a locally selected icon theme. System icons follow your installed theme; bundled icons are also available.

## Features

- **File management:** Grid, List and [Miller Columns with Git status badges](docs/file-browser.md), tabs, split panes, editable breadcrumbs, recursive search, favorites, drag and drop, inline/batch rename, undo and familiar keyboard shortcuts.
- **Directory sizes:** off by default. **Properties** then measures the chosen folder on the spot with several threads, and nothing is calculated in the background. **All settings → Behavior → Keep folder sizes up to date** shows the open folder's size in the status bar instead, using an initial background cache fill beneath `/`, excluding other mounts and virtual filesystems; recursive totals of the space used on disk (as `du` reports it) shared by the footer and Properties; persistent caching, bounded workers and nonrecursive monitoring of visible directories. Startup reuses cached subtrees and yields to visible size requests. Unmonitored totals can be approximate; see [behavior and validation limits](docs/directory-size-performance.md).
- **Folder sharing:** [Samba usershares in Properties](docs/network-sharing.md), read-only by default, with asynchronous creation, updates and removal. Samba server setup and a network login are required.
- **Git management:** [Selected-file commits and safe repository synchronization](docs/git-management.md), an upstream-aware branch indicator, Fetch/Push/fast-forward Pull, history and change comparison, with no automatic stash or history rewrite.
- **Desktop integration:** KDE KIO transfers, selectable in-app progress, system icon themes, trash, network locations and `org.freedesktop.FileManager1` support for “Show in folder”. Files open through their MIME default applications.
- **Disk images:** right-click an image and choose **Mount** (**Unmount** when attached). ISO, IMG/RAW, SquashFS, EROFS, UDF and ext/FAT/NTFS/Btrfs/XFS images mount through UDisks without a root password; qcow2, VMDK, VDI, VHD/VHDX and DMG use `qemu-nbd` (asks for administrator rights, appears only when installed). Mounted images get their own sidebar section and an Explore section with the same cards as Disks; both are hidden while nothing is mounted. Encrypted (LUKS) volumes are not supported.
- **Explore:** configurable category shortcuts, filtered home indexing, media roots, date-grouped photo/video libraries, quick access and disk capacity indicators.
- **Media:** cached previews, photo viewing, video playback with subtitles, a music player and DLNA browsing/playback. Videos can [keep playing while you browse](docs/video-while-browsing.md): in split view, picture in picture, a separate window, or paused in the sidebar. Supported codecs depend on the installed Qt Multimedia backend.
- **Subtitles:** optional local AI translation and Whisper transcription, live translated cues and readable timing-aware splitting.
- **Cloud:** Google Drive and OneDrive sign-in, browsing and transfers, including context-menu uploads when connected. OAuth application credentials are configured by the user.
- **Private vault:** encrypted local storage using AES-256-GCM with Argon2id key derivation, optional KWallet quick unlock, configurable auto-lock and failed-password protection. Optional recovery keys are shown once, are single-use for password resets in Lurviko, and can be revoked/replaced. Independent read-only exports do not consume the key. See the [recovery format and independent export tool](docs/vault-recovery.md); a recovery key grants full vault access and must be kept secret.
- **Appearance:** light/dark application themes or optional [Qt desktop colors and native window translucency](docs/file-browser.md#qt-desktop-appearance), adjustable icons, wheel-scroll speed and persisted window/view preferences. Translucent windows can use KWin blur; the video player keeps its dark presentation.
- **Video chapters:** choose embedded chapter titles and timestamps from the **Chapters** control beside Audio. Chapter metadata is read asynchronously with `ffprobe`; selecting a chapter seeks to its start while preserving the playback state.

Folder drop targets use a distinct highlight and a plus badge at the top-left of the icon in Grid, List and Columns views. When KIO operation notifications are disabled, in-app progress can be minimized and restored using the button beside the item count. **View → Automatically minimize progress** controls automatic hiding, with a delay of 1–300 seconds (8 seconds by default). Completed minimized operations leave the indicator automatically; failures remain visible.

## Distribution support

**Primary target: Linux with KDE Plasma.** Development and desktop testing have been performed on **Manjaro Linux, x86_64, KDE Plasma/Wayland, Qt 6.11.2**. X11 launch profiles are available but do not imply equivalent testing on every graphics stack.

The current build requires **Qt ≥ 6.8**, **OpenSSL ≥ 3.2**, **KDE Frameworks 6**, **CMake ≥ 3.21** and a **C++17 compiler**. Merely installing a package called “Qt 6” is not sufficient.

| Distribution | Current status |
| --- | --- |
| Manjaro Linux, updated rolling installation | Tested development environment; recommended with KDE Plasma. |
| Arch Linux / EndeavourOS, fully updated | Appropriate dependency baseline; Arch Linux is the CI build target. Desktop behavior still needs testing on your installation. |
| Fedora KDE 43 / 44 | Qt package versions meet the minimum; source builds are expected when all listed KDE/OpenSSL development dependencies are installed. Not desktop-tested by this project. |
| openSUSE Tumbleweed | Candidate for source builds if the installed Qt/OpenSSL/KF6 packages meet the requirements; not yet verified by this project. |
| Debian 13 (trixie) | Builds against the stock Qt 6.8 / KF6 packages, and the automated test suite runs in a Debian 13 container. Install `kio6` for local file operations. Not desktop-tested by this project. |
| Ubuntu 24.04 LTS / Linux Mint 22 | Stock Qt 6.4 does **not** meet the minimum. A source build against the stock packages is unsupported. |
| Other/newer Linux distributions | Check the complete dependency versions before building; no blanket compatibility claim. |
| Windows / macOS | Not supported by this project. |

Package references: [Arch Qt](https://archlinux.org/packages/extra/x86_64/qt6-declarative/), [Fedora Qt](https://packages.fedoraproject.org/pkgs/qt6-qtdeclarative/qt6-qtdeclarative/index.html), [Debian stable Qt](https://packages.debian.org/stable/qt6-declarative-dev), [Ubuntu 24.04 Qt](https://packages.ubuntu.com/zh-cn/noble/qt6-declarative-dev). Distribution packages change; CMake checks your installed versions at configuration time.

On another Linux desktop, KDE libraries, KIO workers, D-Bus, a wallet service and any required authentication agents must still be installed. Integration may differ from Plasma. Only x86_64 has been tested; other architectures are unverified.

## Download prebuilt packages

Every release on the [Releases page](https://github.com/G-grbz/Lurviko/releases/latest)
includes ready-to-install x86_64 packages, so you do not need to compile anything.
Before a release is published, each package is installed and launched on a
clean system of its target distribution.

| Package | For | Install |
| --- | --- | --- |
| `Lurviko-<version>-x86_64.AppImage` | Any distribution with glibc 2.39+ (Ubuntu 24.04 / Mint 22, Debian 13, Fedora, openSUSE, Arch, …) | `chmod +x Lurviko-*.AppImage && ./Lurviko-*.AppImage` |
| `lurviko_<version>-1_amd64.deb` | Debian 13 (trixie) | `sudo apt install ./lurviko_*_amd64.deb` |
| `lurviko-<version>-1.x86_64.rpm` | Fedora 43 and newer | `sudo dnf install ./lurviko-*.x86_64.rpm` |
| `lurviko-<version>-1-x86_64.pkg.tar.zst` | Arch Linux / Manjaro / EndeavourOS | `sudo pacman -U lurviko-*.pkg.tar.zst` |

Verify downloads with `sha256sum -c SHA256SUMS --ignore-missing`.

**AppImage notes**

- Qt, KDE Frameworks (KIO workers for copy/move/trash) and the FFmpeg media
  backend are bundled. The desktop must still provide the usual base libraries
  (OpenGL/EGL, fontconfig, HarfBuzz, D-Bus); every desktop installation does.
- Delta updates: the AppImage embeds update information and each release ships
  a `.zsync` file, so [AppImageUpdate](https://github.com/AppImageCommunity/AppImageUpdate),
  Gear Lever or AppImageLauncher download only the changed blocks.
- Without FUSE (some minimal systems), run it with
  `APPIMAGE_EXTRACT_AND_RUN=1 ./Lurviko-*.AppImage`.
- Only the bundled KIO workers are available: `file:`, `trash:`, `remote:`,
  `ftp:` and `http(s):`. SFTP, SMB, MTP and other `kio-extras` protocols need a
  native package (.deb, .rpm, pkg.tar.zst or AUR).

## Build and install

### Arch Linux / AUR

Stable releases are available as [`lurviko`](https://aur.archlinux.org/packages/lurviko)
for x86_64. With an AUR helper:

```bash
yay -S lurviko
# or: paru -S lurviko
```

To build the AUR recipe directly:

```bash
git clone https://aur.archlinux.org/lurviko.git
cd lurviko
makepkg -si
```

The package compiles the matching release source and runs its regression tests.
For optional helpers and file-manager/D-Bus activation, see
[AUR packaging](packaging/aur/README.md#desktop-integration).

### 1. Install dependencies

**Arch Linux / Manjaro / EndeavourOS**

Keep a rolling installation fully updated:

```bash
sudo pacman -Syu --needed \
  base-devel git cmake ninja extra-cmake-modules \
  qt6-base qt6-declarative qt6-multimedia qt6-networkauth qt6-svg qt6-wayland \
  kio kservice kwallet kiconthemes karchive kwindowsystem openssl ffmpeg
```

Useful runtime helpers:

```bash
sudo pacman -S --needed \
  ffmpegthumbnailer poppler 7zip libarchive squashfs-tools \
  mkvtoolnix-cli qt6-imageformats breeze-icons desktop-file-utils python \
  udisks2
```

**Debian 13 (trixie)**

```bash
sudo apt install --no-install-recommends \
  build-essential git cmake ninja-build extra-cmake-modules pkg-config \
  qt6-base-dev qt6-declarative-dev qt6-multimedia-dev libqt6networkauth6-dev \
  qt6-svg-dev qt6-svg-plugins qt6-wayland libqt6sql6-sqlite \
  libkf6kio-dev libkf6service-dev libkf6wallet-dev libkf6iconthemes-dev \
  libkf6archive-dev libkf6windowsystem-dev kio6 libssl-dev \
  ffmpeg libavformat-dev libavcodec-dev libavutil-dev \
  qml6-module-qtquick qml6-module-qtquick-controls qml6-module-qtquick-layouts \
  qml6-module-qtquick-window qml6-module-qtquick-templates qml6-module-qtquick-effects \
  qml6-module-qtquick-dialogs qml6-module-qtquick-shapes qml6-module-qtqml-models \
  qml6-module-qtqml-workerscript qml6-module-qtcore qml6-module-qtmultimedia
```

`qt6-svg-plugins` is also needed while building (folder artwork is rendered
to PNG during the build), and `kio6` provides the local `file:` worker.

**Other distributions**

Install the development packages providing the following CMake targets/modules. Names vary between distributions; check versions first.

| Dependency | Required components |
| --- | --- |
| Qt 6.8+ | Quick, QuickControls2, Network, NetworkAuth, Concurrent, Widgets, DBus, Multimedia, Sql (SQLite driver) |
| KDE Frameworks 6 | KIO, Service, Wallet, IconThemes, Archive, WindowSystem; Extra CMake Modules |
| OpenSSL 3.2+ | Crypto development library |
| FFmpeg | libavformat, libavcodec, libavutil development libraries, `ffmpeg` and `ffprobe` |
| Toolchain | CMake 3.21+, Ninja or Make, C++17 compiler, pkg-config |
| Runtime | Qt SVG image plugin; Qt Wayland plugin for Wayland sessions; session D-Bus |

For optional previews and archive operations, install the tools in the table below. No Docker installation is required to build or run Lurviko; the CI uses disposable Arch Linux containers.

### 2. Compile

```bash
git clone https://github.com/G-grbz/Lurviko.git
cd Lurviko
cmake -S . -B build -G Ninja -DCMAKE_BUILD_TYPE=Release
cmake --build build --parallel 4
```

The embedded terminal panel (`F4`) is compiled from source with [libghostty-vt](https://github.com/ghostty-org/ghostty); building it needs **Zig 0.17.x** (build time only, nothing is added at run time). Arch provides `zig` in its repositories; elsewhere run `bash packaging/scripts/fetch-zig.sh` once before configuring, which downloads the pinned, checksum-verified toolchain into `.tools/`. Without Zig the build continues and `F4` falls back to your external terminal; pass `-DLURVIKO_EMBEDDED_TERMINAL=ON` to make it mandatory or `OFF` to skip it.

Use fewer build workers on memory-constrained machines. To try the application before installation:

```bash
./build/lurviko
./build/lurviko "$HOME/Downloads"
```

### 3. Install for your user

```bash
cmake --install build --prefix "$HOME/.local"
update-desktop-database "$HOME/.local/share/applications"
```

Ensure **`$HOME/.local/bin` is in your desktop session's `PATH`**, then restart the session if you changed it. This matters for the desktop launcher and D-Bus activation as well as the terminal command.

Alternatively, install system-wide:

```bash
sudo cmake --install build --prefix /usr/local
```

### Uninstall a source installation

Keep the build directory used for installation, including its
`install_manifest.txt`. Close Lurviko, then run from the source directory:

```bash
cmake --build build --target uninstall
update-desktop-database "$HOME/.local/share/applications"
```

For a system-wide source installation, use
`sudo cmake --build build --target uninstall`, followed by
`sudo update-desktop-database /usr/local/share/applications`.
The target removes the files recorded by the last installation, including
when `cmake --install` used a custom `--prefix`. Empty directories and user
settings, library data, encrypted vaults, caches and downloaded models remain.
Select another default file manager in your desktop settings if needed.

For an AUR/package-manager installation, use `sudo pacman -Rns lurviko`
instead; see [AUR removal notes](packaging/aur/README.md#uninstall).

### 4. Set as your folder manager (optional)

```bash
xdg-mime default lurviko.desktop inode/directory
xdg-mime default lurviko.desktop x-scheme-handler/trash
```

In Plasma, also select Lurviko under **System Settings → Default Applications → File Manager**. The installation includes the dock icon, desktop entry and FileManager1 D-Bus service. “Show in folder” can reveal/select a file when the calling app sends a `ShowItems` request; a request containing only a directory cannot identify an individual downloaded file.

### Launch profiles

The default launcher inherits your desktop environment. Configure a different profile only if needed:

```bash
cmake -S . -B build -DLURVIKO_LAUNCH_PROFILE=wayland
cmake --build build --parallel 4
cmake --install build --prefix "$HOME/.local"
```

Available profiles: `default`, `wayland`, `wayland-opengl`, `x11`, `x11-opengl`, `nvidia`, `nvidia-x11`, `custom`. The `custom` profile also requires `LURVIKO_CUSTOM_EXEC`.

## Optional integrations

| Capability | Helper/configuration |
| --- | --- |
| Video duration/FPS, thumbnails, subtitle extraction | `ffmpeg`, `ffprobe`, `ffmpegthumbnailer` |
| Embedded Matroska cover artwork | `mkvmerge`, `mkvextract` from MKVToolNix |
| PDF previews | `pdftoppm` from Poppler |
| Archive creation / extraction | `bsdtar` from libarchive creates and safely extracts archives; `7z` from 7zip inspects entries for overwrite confirmation. Format support depends on libarchive; unsafe destination links are rejected. |
| AppImage icon extraction | `unsquashfs` from squashfs-tools |
| CBR comic covers | `unrar`, `7z` or `bsdtar` (CBZ, CB7 and CBT need nothing extra) |
| APK, Windows program, `.desktop`, Blender and 3MF previews | Built in, no helper; off by default, enable them under Settings → File previews |
| Additional image formats | Qt image-format plugins |
| Administrator locations | `kio-admin` and a functioning Polkit agent |
| Administrator file ownership and permissions | `polkit` (`pkexec`), a functioning Polkit agent, and the installed Lurviko access helper |
| Terminal, external search, disk usage | Your configured terminal; optional `kfind`, `filelight` |
| Device/Bluetooth sending | Optional KDE Connect; for Bluetooth, BlueDevil (or another sending tool) and BlueZ's OBEX service (`bluez-obex`, on Debian and Fedora `bluez-obexd`) |
| Git status badges | Optional `git` executable; no Git library is required |
| Film metadata | A user-provided TMDB read-access token in settings or `TMDB_API_TOKEN` |

### File permissions and ownership

Properties provides an editable octal permission code, individual read/write/execute
controls, and searchable owner/group fields. Type an account prefix to see
suggestions and a faint completion hint. Tab completes a unique match or cycles
multiple suggestions; Up/Down moves the selection and Enter accepts it.
Normal changes use your current account's
permissions; the group selector lists groups your account belongs to. Enable
**Use administrator authentication** to select any system user or group and let
the system's authentication dialog authorize the change. This requires `polkit`
(`pkexec`), a running Polkit agent and the installed `lurviko-access-helper`;
Lurviko does not collect administrator passwords. The helper operates on pinned
file descriptors, skips symbolic links and other filesystems during recursion,
and can repair folders whose access permissions were removed. Selected paths
containing symbolic-link ancestors are rejected; use the resolved location.
Linux 6.5 or newer with glibc 2.39 or newer is required for these descriptor-based
permission changes; unsupported systems fail safely without path-based fallback.

Folders need execute ("Enter folder") permission to access their children and
read file metadata. `0644` is a common file mode; folders typically use `0755`
or `0700`. Removing folder access does not erase the files inside it.
Renaming or removing an item is controlled by its parent folder's permissions
(and sticky-bit restrictions), rather than the item's owner alone.

For folders, **Apply to enclosed files and folders** includes hidden entries,
skips symbolic links, and supports cancellation. Execute permissions apply to
subfolders and already executable files without making ordinary documents
executable. Cancellation stops further changes; changes already applied remain.

### Recent Files in Discover

The **Recent Files / Son Dosyalar** category shows archives, documents, images,
audio and video from the desktop's shared recently used list
(`~/.local/share/recently-used.xbel`): browser downloads, files received via
KDE Connect, and files opened or saved in applications. It does not scan
folders. Date window, roots and ignore rules are configurable. See
[Recent Files](docs/recent-files.md).

### Cloud accounts

Follow [Connect Google Drive and OneDrive](docs/cloud-accounts.md) for account
setup, browser sign-in, uploads, KWallet storage and troubleshooting.

- [Google Drive: create a Desktop OAuth client](docs/google-drive-setup.md)
- [OneDrive: register a Microsoft desktop application](docs/onedrive-setup.md)

Lurviko includes no shared OAuth credentials. The guides explain the required
permissions, provider policies and optional environment defaults. No shared TMDB
credentials are included either.

### Local AI subtitles

Lurviko runs its own bundled subtitle worker directly for Whisper transcription
and local AI translation. Runtime dependencies and model caches are managed in
Lurviko's user directories; no separate subtitle application is required.

AI features are optional and do not affect basic file browsing. Python 3.11+,
inference packages, models and adequate RAM/disk space are needed. Installation
and model downloads default to disabled; explicitly enable them in the subtitle
dialog if needed. That preference is saved and can be disabled there. Existing
cached models/user-provided runtimes work without download permission. New
packages use hash-locked dependencies; built-in models use immutable commits.
Existing subtitle translation does not load Whisper unless requested.

See [tools/subtitle-ai/README.md](tools/subtitle-ai/README.md), [runtime requirements](tools/subtitle-ai/requirements.txt) and [translation-only requirements](tools/subtitle-ai/requirements-translation.txt). Model licenses are separate from the application license. NVIDIA acceleration requires the compatible CUDA/cuDNN runtime; CPU execution is also supported.

## Keyboard shortcuts

Open **Explore → Keyboard shortcuts** using the keyboard icon next to the information button. Search or filter the action list, select an action, click **Record shortcut**, press a combination, and **Save**. Each action accepts up to eight alternative combinations. Symlink/hardlink creation and link-target navigation start unassigned.

The editor detects conflicts in overlapping contexts and offers an explicit reassignment option. Clear bindings to disable an action, restore an individual action's default, or restore all defaults. Changes apply immediately after saving and persist across restarts. File-browser, photo-viewer and video-player controls use their own contexts; fullscreen and quit are application-wide. The table below lists common defaults.

| Shortcut | Action |
| --- | --- |
| `Ctrl+C` / `Ctrl+X` / `Ctrl+V` | Copy / cut / paste |
| `Ctrl+Z` / `Ctrl+D` | Undo / duplicate |
| `F2` | Rename selection; batch rename for multiple items |
| `Delete` / `Shift+Delete` | Move to trash / permanently delete |
| `Ctrl+F` / `Ctrl+L` | Search / edit location |
| `Ctrl+H` / `F5` | Toggle hidden files / refresh |
| `Ctrl+T` / `Ctrl+W` / `Ctrl+Shift+T` | New tab / close tab / reopen closed tab |
| `Alt+Left` / `Alt+Right` / `Alt+Up` | Back / forward / parent directory |
| `Ctrl+Shift+N` / `Ctrl+N` | New folder / new file |
| `F4` | Show / hide the embedded terminal panel (local folders only) |
| `Shift+F4` | Open your external terminal here |
| `F3` | Toggle split view |
| `Ctrl+1` / `Ctrl+2` / `Ctrl+3` | Grid / List / Columns |
| `Ctrl++` / `Ctrl+-` / `Ctrl+0` | Increase / decrease / reset icons |
| `Alt+Enter` | Properties |

### Embedded terminal

`F4` docks a terminal under the file views. It supports tabs, side-by-side and
top/bottom splits, search in the scrollback, Ctrl+click on links, and optional
folder sync in either or both directions. Font, size, color scheme, background
opacity, scrollback length and the shell (your default, Bash, Zsh, Fish, …) are
set from the panel's gear button. Shells keep running while the panel is hidden,
and the tabs, splits and their folders can be restored after a restart.
While the terminal has focus, keys go to the shell; the terminal's own
shortcuts are listed and can be changed under **Keyboard Shortcuts → Terminal**:

| Shortcut | Action |
| --- | --- |
| `Ctrl+Shift+C` / `Ctrl+Shift+V` / `Ctrl+Shift+A` | Copy / paste / select all |
| `Ctrl+Shift+F` | Find in terminal (`Enter` older, `Shift+Enter` newer) |
| `Ctrl+Shift+T` / `Ctrl+Shift+W` | New tab / close terminal |
| `Ctrl+PgUp` / `Ctrl+PgDown` | Previous / next terminal tab |
| `Ctrl+Shift+E` / `Ctrl+Shift+O` | Split side by side / top and bottom |
| `Alt+Shift+Left` / `Alt+Shift+Right` | Previous / next split |
| `Ctrl++` / `Ctrl+-` / `Ctrl+0` | Larger / smaller / reset text |
| `Ctrl+Shift+K` | Clear scrollback |
| `Ctrl+Shift+X` | Open the current folder in your external terminal |

## Development and checks

```bash
bash .github/scripts/run-headless-tests.sh
```

The **Build and tests** workflow compiles and checks installation on Arch Linux, then runs the Python, QML and system-icon regression tests. The **CodeQL** workflow performs C++ analysis with a manual full build, plus Python and GitHub Actions analysis, on pushes/PRs and weekly. See [tests/README.md](tests/README.md) for native integration harnesses and [CONTRIBUTING.md](CONTRIBUTING.md) for contribution guidance.

| Directory | Contents |
| --- | --- |
| `src/` | Native models, file operations, desktop/cloud/media integration |
| `qml/` | Application UI and shared controls |
| `assets/` | Bundled icons and branding |
| `tools/` | Subtitle workers and user-data migration tool |
| `packaging/` | Desktop entry template and D-Bus activation service |
| `tests/` | Python, QML and native regression harnesses |

The application keeps persistent data under the canonical `Lurviko` user data directory (normally `~/.local/share/Lurviko`). Configuration/cache locations also follow their Qt/XDG settings. Local settings, indexes, downloaded models, build outputs and credentials are not part of the source repository.

The executable is `lurviko` and the desktop entry is `lurviko.desktop`.

### Release notifications

Lurviko checks [GitHub releases](https://github.com/G-grbz/Lurviko/releases) asynchronously after startup and every six hours. A dot on Explore's information button and a release card beneath **Features** appear when a newer stable version is available. Clicking the card opens the official release page. This check announces releases; installation is manual. Offline checks never block startup or show error popups.

## License

The original Lurviko application source is licensed under **GNU GPL v3 or any later version** (`GPL-3.0-or-later`); see [LICENSE](LICENSE). Bundled tools retain their own existing notices. Third-party artwork, trademarks, libraries and downloaded models are subject to their respective terms; see [THIRD_PARTY.md](THIRD_PARTY.md).


## Git version tags

Git support is optional and disabled by default. Enable it in **View → Enable Git module** to show repository controls and status badges. Disable it to stop per-directory Git status queries. The Git dialog offers local/remote version checks, annotated tags, and safe push retries.
