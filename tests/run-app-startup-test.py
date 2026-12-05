#!/usr/bin/env python3
"""Start the built application with an empty folder and private desktop state."""
import os
from pathlib import Path
import re
import subprocess
import tempfile
import time

import session_cleanup


repo = Path(__file__).resolve().parents[1]
build = Path(os.environ.get("LURVIKO_TEST_BUILD_DIR", repo / "build")).resolve()
fatal = re.compile(
    "QQmlApplicationEngine failed|module .* is not installed|Could not load the Qt platform plugin"
    "|error while loading shared libraries|No QtMultimedia backends found|Could not create Lurviko single-instance socket")
with tempfile.TemporaryDirectory(prefix="lurviko-startup-") as directory:
    root = Path(directory)
    for name in ("runtime", "tmp", "folder"):
        (root / name).mkdir(mode=0o700)
    config = root / "config" / "Lurviko"
    config.mkdir(parents=True)
    (config / "Lurviko.conf").write_text(f"[updates]\nlastCheck={int(time.time())}\n")
    environment = dict(os.environ, QT_QPA_PLATFORM="offscreen", QT_QUICK_BACKEND="software",
                       QT_NO_XDG_DESKTOP_PORTAL="1", TMPDIR=str(root / "tmp"),
                       XDG_RUNTIME_DIR=str(root / "runtime"), XDG_CONFIG_HOME=str(root / "config"),
                       XDG_DATA_HOME=str(root / "data"), XDG_CACHE_HOME=str(root / "cache"))
    result = session_cleanup.run(["timeout", "6s", "dbus-run-session", "--", str(build / "lurviko"),
                                  str(root / "folder")], env=environment,
                                 stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                 text=True, timeout=15)
    if result.returncode != 124 or fatal.search(result.stdout):
        raise SystemExit(result.stdout + f"\nLurviko startup failed (exit {result.returncode})")
    print("PASS: built application started in a private desktop session")
