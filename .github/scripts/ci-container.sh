#!/usr/bin/env bash
# Run a CI step in the checked-out workspace inside its distribution container.
set -euo pipefail
platform="${LURVIKO_CI_PLATFORM:?}"
step="${1:?}"
shift

if [[ "$step" == dependencies ]]; then
    if [[ "$platform" == debian ]]; then
        LURVIKO_APT_INDEX_READY=1 bash packaging/scripts/deps/debian.sh \
            ccache xvfb xauth dbus dbus-x11 ffmpeg 7zip libarchive-tools zstd unzip \
            desktop-file-utils python3 python3-pytest python3-cryptography breeze-icon-theme \
            fonts-dejavu-core qml6-module-qttest
        useradd -m tester
    else
        bash .github/scripts/install-arch-deps.sh ccache
    fi
    exit
fi

export CCACHE_DIR="$PWD/.ci-cache/ccache"
export CCACHE_COMPILERCHECK=content CCACHE_MAXSIZE=500M
export CMAKE_CXX_COMPILER_LAUNCHER=ccache LURVIKO_TEST_BUILD_DIR="$PWD/build"
if [[ "$step" == prepare ]]; then
    mkdir -p "$CCACHE_DIR"
    if [[ "$platform" == debian ]]; then
        chown -R tester:tester "$PWD"
    fi
    exit
fi

as_builder() {
    if [[ "$platform" == debian ]]; then
        runuser -u tester -- "$@"
    else
        "$@"
    fi
}

case "$step" in
    tests) as_builder python3 .github/scripts/run-ci-tests.py --platform "$platform" "$@" ;;
    configure)
        for tool in cmake ninja g++ ccache ffmpeg ffprobe dbus-run-session; do
            command -v "$tool"
        done
        pkg-config --modversion Qt6Multimedia libavformat libavcodec libavutil
        engine="$PWD/.ci-cache/ghostty"
        terminal_args=()
        if [[ -f "$engine/lib/libghostty-vt.a" && -f "$engine/include/ghostty/vt.h" ]]; then
            # Keep header paths identical on cold and warm builds so compiler
            # cache entries from the first build can be reused.
            output="$PWD/build/_deps/ghostty-src/zig-out"
            as_builder mkdir -p "$output"
            as_builder cp -a "$engine/." "$output/"
            terminal_args+=("-DLURVIKO_GHOSTTY_VT_PREBUILT=$output")
        else
            zig="$(as_builder bash packaging/scripts/fetch-zig.sh)"
            terminal_args+=("-DZIG_EXECUTABLE=$zig" "-DLURVIKO_GHOSTTY_VT_PREBUILT=")
        fi
        as_builder cmake -S . -B build -G Ninja -DCMAKE_BUILD_TYPE=Release \
            -DLURVIKO_EMBEDDED_TERMINAL=ON "${terminal_args[@]}"
        ;;
    build)
        as_builder cmake --build build --parallel 4
        as_builder ccache --show-stats
        ;;
    cache-ghostty)
        engine=build/_deps/ghostty-src/zig-out
        mkdir -p .ci-cache/ghostty/lib
        cp -a "$engine/include" .ci-cache/ghostty/
        cp "$engine/lib/libghostty-vt.a" .ci-cache/ghostty/lib/
        ;;
    install)
        prefix="$(mktemp -d /tmp/lurviko-install.XXXXXX)"
        trap 'rm -rf "$prefix"' EXIT
        cmake --install build --prefix "$prefix"
        test -x "$prefix/bin/lurviko"
        grep -q '^Exec=.' "$prefix/share/applications/lurviko.desktop"
        test -f "$prefix/share/icons/hicolor/512x512/apps/lurviko.png"
        test -f "$prefix/share/dbus-1/services/org.freedesktop.FileManager1.service"
        test -f "$prefix/share/Lurviko/subtitle-ai/worker.py"
        desktop-file-validate "$prefix/share/applications/lurviko.desktop"
        test ! -e "$prefix/bin/g-file"
        touch "$prefix/share/Lurviko/personal-data-test"
        cmake --build build --target uninstall
        test ! -e "$prefix/bin/lurviko"
        test ! -e "$prefix/share/applications/lurviko.desktop"
        test ! -e "$prefix/share/dbus-1/services/org.freedesktop.FileManager1.service"
        test -e "$prefix/share/Lurviko/personal-data-test"
        ;;
    *) exit 2 ;;
esac
