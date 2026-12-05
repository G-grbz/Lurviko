#!/usr/bin/env python3
"""Select integration suites from the complete Git diff of the tested commit."""
import argparse
import json
from pathlib import PurePosixPath
import subprocess
import sys


GROUPS = ("core", "appearance", "media", "desktop", "qml")
DOC_FILES = {"README.md", "CONTRIBUTING.md", "COPYRIGHT", "LICENSE", "THIRD_PARTY.md",
             "dark.png", "light.png", "tests/README.md"}
SOURCE_GROUPS = {
    "core": ("archive", "checksum", "clipboard", "column", "contentindex", "directory",
             "file", "folderstats", "git", "history", "miller", "privatevault", "rename",
             "search", "storage", "trash", "vault"),
    "appearance": ("appmigration", "artwork", "bundledicon", "desktopappearance", "foldericon",
                   "iconpicker", "iconreference", "imagegeometry", "systemicon", "typography",
                   "sidebar", "appsidebar", "fluidtab", "explorenavigation", "crispicon"),
    "media": ("bitmapsubtitle", "framerate", "hwdecode", "media", "mpris", "music", "playback",
              "subtitle", "thumbnail", "tmdb", "video"),
    "desktop": ("admin", "cloud", "dbus", "diskimage", "dlna", "filechooser", "googledrive",
                "kdeconnect", "keyboard", "onedrive", "openwith", "portal", "samba",
                "servicemenu", "sftp", "shortcut", "sync", "terminal"),
}


def select(paths):
    selected = set()
    for path in paths:
        if path in DOC_FILES or path.startswith("docs/"):
            continue
        if path.startswith("assets/"):
            selected.update(("appearance", "media", "qml"))
        elif path.startswith("tools/subtitle-ai/"):
            selected.add("media")
        elif path.startswith("tests/qml/"):
            selected.update(("appearance", "media", "qml"))
        elif path.startswith(("src/", "qml/")):
            name = PurePosixPath(path).stem.lower()
            matches = [group for group, prefixes in SOURCE_GROUPS.items() if name.startswith(prefixes)]
            if not matches:
                return GROUPS
            selected.update(matches)
            selected.add("qml")
        else:
            # Shared files, build/test infrastructure and unknown paths affect all suites.
            return GROUPS
    return tuple(group for group in GROUPS if group in selected)


def changed_paths(base):
    if not base or not base.strip("0") or base.startswith("-"):
        raise ValueError("missing comparison commit")
    diff = subprocess.check_output(["git", "diff", "--name-only", "--no-renames", "-z", base, "HEAD", "--"])
    return [path.decode(errors="surrogateescape") for path in diff.split(b"\0") if path]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--base", default="")
    parser.add_argument("--mode", required=True, choices=("quick", "integration", "full"))
    args = parser.parse_args()
    groups = GROUPS if args.mode == "full" else ()
    if args.mode == "integration":
        try:
            groups = select(changed_paths(args.base))
        except (subprocess.CalledProcessError, ValueError) as error:
            print(f"Comparison unavailable. Running all integration suites. {error}", file=sys.stderr)
            groups = GROUPS
    print("groups=" + ",".join(groups))
    print("complete=" + str(groups == GROUPS).lower())
    platforms = [{"platform": "arch", "image": "archlinux:base", "name": "Arch Linux / Qt 6 / KDE Frameworks 6"}]
    if groups:
        platforms.append({"platform": "debian", "image": "debian:trixie", "name": "Debian 13 / Qt 6.8 (minimum supported Qt)"})
    print("platforms=" + json.dumps(platforms, separators=(",", ":")))


if __name__ == "__main__":
    main()
