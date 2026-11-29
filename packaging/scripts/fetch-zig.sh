#!/usr/bin/env bash
set -euo pipefail
# Usage: packaging/scripts/fetch-zig.sh [install-root]
#
# Downloads the pinned Zig toolchain used to build libghostty-vt (the embedded
# terminal engine) into <install-root>/zig-<version>/ and prints the path of
# the zig binary. The default root is <repo>/.tools, where CMake finds it
# without extra options. Distributions whose repositories ship a matching
# Zig 0.17.x (Arch, Fedora) do not need this script.
version=0.17.1
repo="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)"
root="${1:-${repo}/.tools}"

case "$(uname -m)" in
  x86_64)  arch=x86_64;  sha256=3581863e3cbcfd0fce0efc682ce7e9e93da96668a977791d356a26d2a7e9b17a;;
  *) echo "fetch-zig.sh: no pinned Zig checksum for $(uname -m); install Zig ${version} manually" >&2; exit 2;;
esac

dest="${root}/zig-${version}"
if [[ -x "${dest}/zig" ]] && [[ "$("${dest}/zig" version)" == "${version}" ]]; then
  echo "${dest}/zig"
  exit 0
fi

tarball="zig-${arch}-linux-${version}.tar.xz"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
curl -fsSL --retry 3 -o "${work}/${tarball}" "https://ziglang.org/download/${version}/${tarball}"
echo "${sha256}  ${work}/${tarball}" | sha256sum -c --quiet -
mkdir -p "${work}/unpacked"
tar -xJf "${work}/${tarball}" -C "${work}/unpacked" --strip-components=1
mkdir -p "$root"
rm -rf "$dest"
mv "${work}/unpacked" "$dest"
"${dest}/zig" version >/dev/null
echo "${dest}/zig"
