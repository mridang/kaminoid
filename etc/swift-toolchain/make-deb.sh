#!/usr/bin/env bash
# make-deb.sh [--version 6.2.4] [--tarball FILE] [--out DIR]
# Builds five Debian packages (Ubuntu 24.04, amd64) from the official release, so a CI job installs only
# what it needs:
#
#   swift-slim-runtime  Swift standard library, Foundation and ICU (shared by everything below)
#   swift-slim-format   swift-format                           -> `swift format lint|format`
#   swift-slim          compiler, SwiftPM, Testing, coverage   -> build, test, publish
#   swift-slim-docs     DocC                                   -> swift package generate-documentation
#   swift-slim-clang    the real clang                         -> packages with C or C++ dependencies
#
# Everything installs under /usr/lib/swift-slim; /usr/bin gets symlinks. It is built with --lean.
set -euo pipefail
version=6.2.4; tarball=""; out="$PWD/deb"
while [ $# -gt 0 ]; do case "$1" in
  --version) version=$2; shift 2;; --tarball) tarball=$2; shift 2;; --out) out=$2; shift 2;;
  *) echo "unknown option $1" >&2; exit 2;; esac; done
here="$(cd "$(dirname "$0")" && pwd)"; mkdir -p "$out"; out="$(cd "$out" && pwd)"
work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT
args=(--version "$version"); [ -n "$tarball" ] && args+=(--tarball "$tarball")
"$here/build.sh" --profile core --with-docs --lean --out "$work/tree" "${args[@]}" >/dev/null
t="$work/tree/usr"
# clang-17 comes straight from the release, stripped, so the core tree keeps its gcc shim
if [ -z "$tarball" ]; then tarball="$work/swift.tgz"; curl -fsSL -o "$tarball" "https://download.swift.org/swift-${version}-release/ubuntu2404/swift-${version}-RELEASE/swift-${version}-RELEASE-ubuntu24.04.tar.gz"; fi
mkdir -p "$work/clang"; tar xzf "$tarball" -C "$work/clang" --strip-components=1 --wildcards '*/usr/bin/clang-17'
strip --strip-unneeded "$work/clang/usr/bin/clang-17"

dest=/usr/lib/swift-slim
mk() { # name description depends files-from-find-list
  local name=$1 desc=$2 deps=$3 list=$4 root="$work/pkg-$1"
  rm -rf "$root"; mkdir -p "$root/DEBIAN" "$root$dest"
  while IFS= read -r rel; do
    [ -n "$rel" ] || continue
    mkdir -p "$root$dest/$(dirname "$rel")"; cp -a "$t/$rel" "$root$dest/$rel"
  done < "$list"
  cat > "$root/DEBIAN/control" <<C
Package: $name
Version: ${version}-1
Architecture: amd64
Maintainer: Swift slim <noreply@example.invalid>
Section: devel
Priority: optional
Depends: $deps
Description: $desc
 A pruned build of the official Swift ${version} release for Linux. See etc/swift-toolchain/README.md.
C
  echo "$root"
}
cd "$t"
find lib/swift/linux -maxdepth 1 -name '*.so' -o -maxdepth 1 -name '*.so.*' | sort > "$work/runtime.list"
echo bin/swift-format > "$work/format.list"
{ echo bin/docc; echo bin/swift-symbolgraph-extract; find share/docc | sort; } > "$work/docs.list"
find . \( -type f -o -type l \) | sed 's|^\./||' | sort > "$work/all.list"
sort "$work/runtime.list" "$work/format.list" "$work/docs.list" | sort -u > "$work/other.list"
comm -23 "$work/all.list" "$work/other.list" > "$work/compiler.list"
# the shim is installed as clang-shim so that the clang package can take the name `clang`
sed -i 's|^bin/clang$|bin/clang-shim|' "$work/compiler.list"; mv "$t/bin/clang" "$t/bin/clang-shim"; ln -sf clang-shim "$t/bin/clang++"
echo bin/clang-17 > "$work/clang.list"; cp -a "$work/clang/usr/bin/clang-17" "$t/bin/clang-17"
libs="libc6, libstdc++6, libgcc-s1, zlib1g, libcurl4t64, libxml2, libsqlite3-0, libncurses6, tzdata"
r=$(mk swift-slim-runtime "Swift runtime libraries (standard library, Foundation, ICU)" "$libs" "$work/runtime.list")
f=$(mk swift-slim-format "swift-format from the Swift ${version} release" "swift-slim-runtime (= ${version}-1)" "$work/format.list")
c=$(mk swift-slim "Swift ${version} compiler, SwiftPM and test runner without IDE tooling" "swift-slim-runtime (= ${version}-1), swift-slim-format (= ${version}-1), gcc, binutils, libc6-dev, libstdc++-13-dev | libstdc++-dev, git" "$work/compiler.list")
d=$(mk swift-slim-docs "DocC for the slim Swift toolchain" "swift-slim (= ${version}-1)" "$work/docs.list")
k=$(mk swift-slim-clang "clang for the slim Swift toolchain (C and C++ package dependencies)" "swift-slim (= ${version}-1)" "$work/clang.list")
# /usr/bin links
link() { local root=$1; shift; mkdir -p "$root/usr/bin"; for b in "$@"; do ln -sf "../lib/swift-slim/bin/$b" "$root/usr/bin/$b"; done; }
link "$f" swift-format
link "$c" swift swiftc swift-build swift-test swift-run swift-package swift-frontend swift-driver
link "$d" docc
# the shim is `clang` until the clang package replaces it
cat > "$c/DEBIAN/postinst" <<'S'
#!/bin/sh
set -e
d=/usr/lib/swift-slim/bin
if [ -e "$d/clang-17" ]; then ln -sf clang-17 "$d/clang"; else ln -sf clang-shim "$d/clang"; fi
ln -sf clang "$d/clang++"
S
cat > "$k/DEBIAN/postinst" <<'S'
#!/bin/sh
set -e
d=/usr/lib/swift-slim/bin; ln -sf clang-17 "$d/clang"; ln -sf clang "$d/clang++"
S
cat > "$k/DEBIAN/prerm" <<'S'
#!/bin/sh
set -e
d=/usr/lib/swift-slim/bin; [ "$1" = remove ] && { ln -sf clang-shim "$d/clang"; ln -sf clang "$d/clang++"; } || true
S
chmod 0755 "$c/DEBIAN/postinst" "$k/DEBIAN/postinst" "$k/DEBIAN/prerm"
for p in "$r" "$f" "$c" "$d" "$k"; do
  n="$(basename "$p")"; n="${n#pkg-}"
  dpkg-deb --root-owner-group -Zxz -z9 -b "$p" "$out/${n}_${version}-1_amd64.deb" >/dev/null
done
ls -l "$out"/*.deb | awk '{printf "%7.1f MB  %s\n", $5/1048576, $9}'
