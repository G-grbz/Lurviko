#!/usr/bin/env python3
"""Check KIO transfer results, partial failures, cancellation and asynchronous inspection."""
import os
from pathlib import Path
import shlex
import subprocess
import tempfile
import session_cleanup  # stops services the private D-Bus session activated

repo = Path(__file__).resolve().parents[1]
build = Path(os.environ.get("LURVIKO_TEST_BUILD_DIR", str(repo / "build"))).resolve()
# Use the build filesystem: /tmp may be a separate tmpfs with no per-volume
# trash, while KIO identifies its home trash by the home filesystem device.
with tempfile.TemporaryDirectory(prefix="lurviko-file-operations-", dir=build) as temporary:
    root = Path(temporary)
    for name in ("data", "data/Trash", "data/Trash/files", "data/Trash/info"):
        (root / name).mkdir(mode=0o700, exist_ok=True)
    main = (repo / "src/main.cpp").read_text()
    includes = "\n".join(line for line in main.splitlines() if line.startswith('#include "'))
    (root / "backend_test_types.h").write_text(includes)
    source = (repo / "tests/transfers/file_operations_integration.cpp").read_text()
    (root / "main.cpp").write_text(source)
    commands = subprocess.check_output(
        ["ninja", "-C", str(build), "-t", "commands", "lurviko"], text=True).splitlines()
    args = next(shlex.split(line) for line in commands
                if " -c " in line and line.endswith("/src/main.cpp"))
    args = args[:args.index("-MD")] + ["-I" + str(repo / "src"),
        "-I" + str(root), "-o", str(root / "main.o"), "-c", str(root / "main.cpp")]
    subprocess.run(args, cwd=build, check=True)
    link = shlex.split(next(line for line in commands if " -o lurviko " in line))
    link = [arg for arg in link if arg not in (":", "&&")
            and not arg.startswith("-Wl,--dependency-file=")]
    link = [str(root / "main.o") if arg == "CMakeFiles/lurviko.dir/src/main.cpp.o" else arg
            for arg in link]
    link[link.index("-o") + 1] = str(root / "file-operations-tests")
    subprocess.run(link, cwd=build, check=True)
    environment = dict(os.environ, QT_QPA_PLATFORM=os.environ.get("LURVIKO_ARCHIVE_QPA", "offscreen"),
        XDG_CONFIG_HOME=str(root / "config"), XDG_DATA_HOME=str(root / "data"),
        XDG_CACHE_HOME=str(root / "cache"), LURVIKO_ARCHIVE_TEST_ROOT=str(root),
        PULSE_SERVER="unix:" + str(root / "no-pulse"))
    if environment["QT_QPA_PLATFORM"] == "offscreen":
        environment["QT_QUICK_BACKEND"] = "software"
    # Leaves room for the trash and restore steps to use their full waits.
    session_cleanup.run(["dbus-run-session", "--", str(root / "file-operations-tests")], env=environment, check=True, timeout=480)
