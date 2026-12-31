#!/usr/bin/env python3
"""Run the existing independent test harnesses, with per-test timings and state."""
import argparse
from concurrent.futures import ThreadPoolExecutor, as_completed
from dataclasses import dataclass
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time


@dataclass(frozen=True)
class Check:
    name: str
    args: tuple
    arch_only: bool = False


def python_checks(*names, arch_only=False):
    return tuple(Check(name, ("python3", f"tests/{name}.py"), arch_only) for name in names)


def xcb(name, script, **env):
    return Check(name, ("xvfb-run", "-a", "env", *(f"{key}={value}" for key, value in env.items()),
                        "python3", f"tests/{script}.py"), True)


GL = {"LIBGL_ALWAYS_SOFTWARE": "1", "QSG_RHI_BACKEND": "opengl"}
SUITES = {
    "quick": python_checks("test-gfile-ui-controls", "test-release-policy", "test-source-uninstall",
                           "test-packaging-source-contract", "test-ci-plan"),
    "smoke": (
        *python_checks("run-app-startup-test"),
        Check("QML browser smoke", ("env", "LURVIKO_QML_TEST_FILE=tst_BrowserSession.qml",
                                   "python3", "tests/run-qml-tests.py")),
    ),
    "core": (
        *python_checks("run-security-tests", "run-memory-tests", "run-history-tests", "run-index-tests",
                       "run-directory-size-tests", "run-category-selection-tests", "run-browser-session-tests",
                       "run-columns-tests", "run-search-tests", "run-git-tests", "run-git-operations-tests",
                       "run-properties-tests", "run-checksum-tests", "run-administrator-access-tests",
                       "run-archive-progress-tests", "run-archive-drop-tests", "run-vault-tests",
                       "test-vault-recovery-tool"),
        *python_checks("run-file-operations-tests", arch_only=True),
    ),
    "appearance": (
        *python_checks("run-branding-tests", "run-system-icon-tests", "run-folder-icon-tests"),
        *python_checks("run-desktop-appearance-tests", arch_only=True),
        xcb("Desktop appearance QML X11", "run-qml-tests", LURVIKO_QML_TEST_QPA="xcb",
            LURVIKO_QML_TEST_FILE="tst_DesktopAppearance.qml"),
        xcb("Desktop appearance OpenGL", "run-desktop-appearance-tests", **GL, LURVIKO_APPEARANCE_QPA="xcb",
            LURVIKO_APPEARANCE_BACKEND="rhi", LURVIKO_APPEARANCE_SCALES="1,1.5"),
        xcb("Fluid tabs OpenGL", "run-qml-tests", **GL, LURVIKO_QML_TEST_QPA="xcb",
            LURVIKO_QML_TEST_BACKEND="rhi", LURVIKO_QML_TEST_FILE="tst_FluidTabs.qml"),
    ),
    "media": (
        *python_checks("run-chapter-tests", "run-tmdb-tests", "run-music-presentation-tests",
                       "run-thumbnail-tests"),
        *python_checks("test-ai-download-policy", "test-subtitle-translation-formatting",
                       "test-subtitle-readable-cues", "run-subtitle-tests", arch_only=True),
        Check("test-translation-quality",
              ("python3", "-m", "pytest", "-q", "-p", "no:cacheprovider", "tests/test-translation-quality.py"), True),
        xcb("Music library OpenGL", "run-qml-tests", **GL, LURVIKO_QML_TEST_QPA="xcb",
            LURVIKO_QML_TEST_BACKEND="rhi", LURVIKO_QML_TEST_FILE="tst_MusicLibraryView.qml"),
    ),
    "desktop": (
        *python_checks("run-terminal-tests", "run-samba-share-tests", "run-sftp-tests"),
        *python_checks("run-menu-tests", "run-target-tests", arch_only=True),
    ),
    "qml": python_checks("run-qml-tests"),
}


def run(check, state):
    started = time.monotonic()
    with tempfile.TemporaryDirectory(prefix="test-", dir=state) as directory:
        root = Path(directory)
        runtime = root / "runtime"
        runtime.mkdir(mode=0o700)
        env = dict(os.environ, PYTHONDONTWRITEBYTECODE="1",
                   QT_QPA_PLATFORM="offscreen", QT_QUICK_BACKEND="software",
                   XDG_RUNTIME_DIR=str(runtime), XDG_CONFIG_HOME=str(root / "config"),
                   XDG_DATA_HOME=str(root / "data"), XDG_CACHE_HOME=str(root / "cache"))
        log = root / "log"
        with log.open("w+b") as stream:
            try:
                result = subprocess.run(check.args, env=env, stdout=stream, stderr=subprocess.STDOUT)
                code = result.returncode
            except OSError as error:
                stream.write(f"{error}\n".encode())
                code = 127
            stream.seek(0)
            output = stream.read().decode(errors="replace")
    return check.name, code, time.monotonic() - started, output


def report(result):
    name, status, elapsed, output = result
    print(f"::group::{name} ({elapsed:.1f}s, exit {status})")
    print(output, end="" if output.endswith("\n") else "\n")
    print("::endgroup::", flush=True)
    return status


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--platform", choices=("arch", "debian"), default="arch")
    parser.add_argument("--suites", default="all")
    parser.add_argument("--jobs", type=int, default=1)
    parser.add_argument("--list", action="store_true")
    args = parser.parse_args()
    chosen = list(SUITES) if args.suites == "all" else args.suites.split(",")
    if args.jobs < 1 or any(suite not in SUITES for suite in chosen):
        parser.error("expected positive jobs and valid suites")
    checks = [check for suite in dict.fromkeys(chosen) for check in SUITES[suite]
              if args.platform == "arch" or not check.arch_only]
    if "qml" in chosen:
        # The full QML harness already runs the focused browser smoke cases.
        checks = [check for check in checks if check.name != "QML browser smoke"]
    if args.list:
        for check in checks:
            print(check.name)
        return 0

    os.chdir(Path(__file__).resolve().parents[2])
    failures = []
    with tempfile.TemporaryDirectory(prefix="lurviko-ci-") as state:
        if args.jobs == 1:
            for check in checks:
                status = report(run(check, state))
                if status:
                    failures.append(check.name)
                    if chosen == ["quick"]:
                        break
        else:
            # Start the longest single harness early so it can overlap the
            # independent native suites rather than extending the tail.
            checks.sort(key=lambda check: check.name != "run-qml-tests")
            with ThreadPoolExecutor(max_workers=args.jobs) as pool:
                for future in as_completed(pool.submit(run, check, state) for check in checks):
                    result = future.result()
                    if report(result):
                        failures.append(result[0])
    if failures:
        print("Failed: " + ", ".join(failures), file=sys.stderr)
    return int(bool(failures))


if __name__ == "__main__":
    sys.exit(main())
