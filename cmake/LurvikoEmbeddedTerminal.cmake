# Embedded terminal engine (libghostty-vt) -----------------------------------
#
# LURVIKO_EMBEDDED_TERMINAL:
#   AUTO (default) - enable when a suitable Zig toolchain is available,
#                    otherwise keep building without the embedded terminal.
#   ON             - require it; configuration fails without Zig/KPty.
#   OFF            - never build it.
#
# libghostty-vt is compiled from source with `zig build` and linked statically:
# Zig is a *build-time* tool only and the engine needs nothing but libc at run
# time. The PTY side uses glibc's forkpty() (src/terminal/terminalpty.cpp), so
# the embedded terminal adds no runtime package dependency at all.
#
# Zig lookup order:
#   1. -DZIG_EXECUTABLE=/path/to/zig
#   2. <source>/.tools/zig-<version>/zig  (packaging/scripts/fetch-zig.sh)
#   3. zig on PATH
#
# Offline builds: pass -DFETCHCONTENT_SOURCE_DIR_GHOSTTY=/path/to/ghostty
# (an unpacked vt-${LURVIKO_GHOSTTY_VT_VERSION} source tree). Zig then uses
# its existing package cache unless FETCHCONTENT_SOURCE_DIR_GHOSTTY_VT_DEPS
# points to the unpacked Ghostty dependencies archive.

set(LURVIKO_EMBEDDED_TERMINAL "AUTO" CACHE STRING
    "Build the embedded terminal panel (libghostty-vt): AUTO, ON or OFF")
set_property(CACHE LURVIKO_EMBEDDED_TERMINAL PROPERTY STRINGS AUTO ON OFF)

set(LURVIKO_GHOSTTY_VT_VERSION "1.0.2")
# App version from build.zig.zon at the pinned VT tag; update both together.
set(LURVIKO_GHOSTTY_APP_VERSION "1.4.1-dev")
set(LURVIKO_GHOSTTY_VT_SHA256 "c5c138c4a5673999b6678a4c7b48791c195ea86376cbb2221460a826eeaa16fc")
set(LURVIKO_GHOSTTY_VT_DEPS_SHA256 "c56156dbea82fdf71f13bf0d704cdf4393b6a04208d7f9691e0d7f60c7f9ca4d")
# libghostty-vt ${LURVIKO_GHOSTTY_VT_VERSION} declares minimum_zig_version 0.17.0.
set(LURVIKO_ZIG_REQUIRED_SERIES "0.17")
set(LURVIKO_ZIG_PINNED_VERSION "0.17.1")

set(LURVIKO_HAS_EMBEDDED_TERMINAL OFF)

string(TOUPPER "${LURVIKO_EMBEDDED_TERMINAL}" _lurviko_term_mode)
if(NOT _lurviko_term_mode MATCHES "^(AUTO|ON|OFF)$")
    message(FATAL_ERROR "LURVIKO_EMBEDDED_TERMINAL must be AUTO, ON or OFF (got '${LURVIKO_EMBEDDED_TERMINAL}')")
endif()

function(_lurviko_terminal_unavailable reason)
    if(_lurviko_term_mode STREQUAL "ON")
        message(FATAL_ERROR "Embedded terminal requested (LURVIKO_EMBEDDED_TERMINAL=ON) but ${reason}")
    endif()
    message(STATUS "Embedded terminal: disabled (${reason})")
endfunction()

if(_lurviko_term_mode STREQUAL "OFF")
    message(STATUS "Embedded terminal: disabled (LURVIKO_EMBEDDED_TERMINAL=OFF)")
    return()
endif()

# CI can restore the pinned engine's static archive and headers independently
# of the application. Source and package builds use the Zig build by default.
set(LURVIKO_GHOSTTY_VT_PREBUILT "" CACHE PATH "Directory containing a CI-built Ghostty VT archive and headers")
if(LURVIKO_GHOSTTY_VT_PREBUILT)
    if(NOT EXISTS "${LURVIKO_GHOSTTY_VT_PREBUILT}/lib/libghostty-vt.a"
       OR NOT EXISTS "${LURVIKO_GHOSTTY_VT_PREBUILT}/include/ghostty/vt.h")
        message(FATAL_ERROR "Incomplete prebuilt Ghostty VT directory: ${LURVIKO_GHOSTTY_VT_PREBUILT}")
    endif()
    add_library(ghostty-vt-static STATIC IMPORTED GLOBAL)
    set_target_properties(ghostty-vt-static PROPERTIES
        IMPORTED_LOCATION "${LURVIKO_GHOSTTY_VT_PREBUILT}/lib/libghostty-vt.a"
        INTERFACE_INCLUDE_DIRECTORIES "${LURVIKO_GHOSTTY_VT_PREBUILT}/include"
        INTERFACE_COMPILE_DEFINITIONS GHOSTTY_STATIC
    )
    set(LURVIKO_HAS_EMBEDDED_TERMINAL ON)
    message(STATUS "Embedded terminal: using cached libghostty-vt ${LURVIKO_GHOSTTY_VT_VERSION}")
    return()
endif()

# --- Zig ---------------------------------------------------------------------
if(NOT ZIG_EXECUTABLE)
    find_program(ZIG_EXECUTABLE zig
        HINTS "${CMAKE_CURRENT_LIST_DIR}/../.tools/zig-${LURVIKO_ZIG_PINNED_VERSION}"
        NO_CACHE)
endif()
if(NOT ZIG_EXECUTABLE)
    _lurviko_terminal_unavailable(
        "Zig ${LURVIKO_ZIG_REQUIRED_SERIES}.x was not found (run packaging/scripts/fetch-zig.sh)")
    return()
endif()

execute_process(COMMAND "${ZIG_EXECUTABLE}" version
    OUTPUT_VARIABLE _lurviko_zig_version
    OUTPUT_STRIP_TRAILING_WHITESPACE
    RESULT_VARIABLE _lurviko_zig_rc)
if(NOT _lurviko_zig_rc EQUAL 0
        OR NOT _lurviko_zig_version MATCHES "^${LURVIKO_ZIG_REQUIRED_SERIES}\\.[0-9]+$")
    _lurviko_terminal_unavailable(
        "${ZIG_EXECUTABLE} is version '${_lurviko_zig_version}', Zig ${LURVIKO_ZIG_REQUIRED_SERIES}.x is required "
        "(run packaging/scripts/fetch-zig.sh)")
    return()
endif()
# Ghostty's CMake wrapper reads this cache entry instead of searching again.
set(ZIG_EXECUTABLE "${ZIG_EXECUTABLE}" CACHE FILEPATH "Zig compiler used for libghostty-vt" FORCE)

# --- libghostty-vt -----------------------------------------------------------
# - cpu=baseline: Zig defaults to the *build machine's* CPU (-mcpu=native),
#   which would make packages crash on older CPUs. SIMD paths are still
#   selected at run time by highway.
# - Debug Lurviko builds still get an optimized engine: Zig Debug enables
#   UBSan, whose runtime is not linked into a C++/Qt executable.
# The GitHub source archive has no .git directory. Zig can otherwise discover
# Lurviko's enclosing Git checkout and mistake its tags for Ghostty releases.
# Pin both independent versions so builds never inherit parent Git metadata.
set(_lurviko_zig_flags
    "-Dcpu=baseline"
    "-Dversion-string=${LURVIKO_GHOSTTY_APP_VERSION}"
    "-Dlib-version-string=${LURVIKO_GHOSTTY_VT_VERSION}")
string(TOUPPER "${CMAKE_BUILD_TYPE}" _lurviko_bt)
if(NOT _lurviko_bt MATCHES "^(RELEASE|MINSIZEREL|RELWITHDEBINFO)$")
    list(APPEND _lurviko_zig_flags "-Doptimize=ReleaseFast")
endif()

include(FetchContent)
# Fetch the pinned package sources before running Zig so its build does not
# have to download lazy dependencies from the network.
if(NOT FETCHCONTENT_SOURCE_DIR_GHOSTTY OR FETCHCONTENT_SOURCE_DIR_GHOSTTY_VT_DEPS)
    FetchContent_Declare(ghostty_vt_deps
        URL "https://release.files.ghostty.org/libghostty-vt/${LURVIKO_GHOSTTY_VT_VERSION}/libghostty-vt-${LURVIKO_GHOSTTY_VT_VERSION}-deps.tar.gz"
        URL_HASH "SHA256=${LURVIKO_GHOSTTY_VT_DEPS_SHA256}"
        DOWNLOAD_EXTRACT_TIMESTAMP TRUE
    )
    FetchContent_MakeAvailable(ghostty_vt_deps)
    list(APPEND _lurviko_zig_flags "--system" "${ghostty_vt_deps_SOURCE_DIR}")
endif()
set(GHOSTTY_ZIG_BUILD_FLAGS "${_lurviko_zig_flags}" CACHE STRING
    "Additional flags passed to zig build for libghostty-vt" FORCE)

FetchContent_Declare(ghostty
    URL "https://github.com/ghostty-org/ghostty/archive/refs/tags/vt-${LURVIKO_GHOSTTY_VT_VERSION}.tar.gz"
    URL_HASH "SHA256=${LURVIKO_GHOSTTY_VT_SHA256}"
    DOWNLOAD_EXTRACT_TIMESTAMP TRUE
)
message(STATUS "Embedded terminal: using libghostty-vt ${LURVIKO_GHOSTTY_VT_VERSION} with Zig ${_lurviko_zig_version} (${ZIG_EXECUTABLE})")
FetchContent_MakeAvailable(ghostty)
# The engine is linked statically, so none of libghostty-vt's own install
# rules (static and shared library, headers, CMake package files) belong in
# Lurviko's packages. rpmbuild even fails on its static archive: brp-strip
# cannot unpack members that Zig names `.zig-cache/o/<hash>/<file>.o`.
# Excluding the directory drops those rules; ghostty-vt-static still depends
# on the zig build, so the library is built when Lurviko needs it.
set_property(DIRECTORY "${ghostty_SOURCE_DIR}" PROPERTY EXCLUDE_FROM_ALL TRUE)

if(NOT TARGET ghostty-vt-static)
    _lurviko_terminal_unavailable("libghostty-vt did not provide the ghostty-vt-static target")
    return()
endif()

set(LURVIKO_HAS_EMBEDDED_TERMINAL ON)
message(STATUS "Embedded terminal: enabled")
