#!/usr/bin/env bash
# make-packages.sh [--formats deb,rpm,archlinux] [--arches amd64,arm64] [--version 6.2.4] [--cache DIR] [--out DIR] [--nfpm PATH]
#
# Builds the slim Swift toolchain as .deb and .rpm packages for amd64 and arm64 from one definition (nfpm).
# Each package family starts from the oldest official tarball whose glibc covers its targets:
#   deb  Ubuntu 22.04 tarball (glibc 2.35): Ubuntu 22.04 and 24.04, Debian 12 and newer
#   rpm  UBI 9 tarball        (glibc 2.34): RHEL, Rocky, Alma 9 and newer, Fedora, Amazon Linux 2023
#   archlinux  the Ubuntu 22.04 tarball (glibc 2.35; Arch is newer), as a pacman package. NOT RUN ON ARCH: see README.
#
# Packages (all install under /usr/lib/swift-slim/usr, the layout of the official toolchain; /usr/bin gets links for
# tools with unique names):
#   swift-slim-runtime  Swift standard library, Foundation, ICU
#   swift-slim-format   swift-format
#   swift-slim          compiler, SwiftPM, Testing, coverage, gcc-based clang shim
#   swift-slim-docs     DocC
#   swift-slim-clang    the real clang, for packages with C or C++ dependencies
#
# No package has a maintainer script: installing and removing only adds and removes files.
set -euo pipefail
here0="$(cd "$(dirname "$0")" && pwd)"
version="$(python3 -c "import json,sys;print(json.load(open(sys.argv[1]))['version'])" "$here0/versions.json")"
formats=deb,rpm,archlinux; arches=amd64,arm64; cache=""; out="$PWD/packages"; nfpm="$(command -v nfpm || true)"
while [ $# -gt 0 ]; do case "$1" in
  --formats) formats=$2; shift 2;; --arches) arches=$2; shift 2;; --version) version=$2; shift 2;;
  --cache) cache=$2; shift 2;; --out) out=$2; shift 2;; --nfpm) nfpm=$2; shift 2;;
  *) echo "unknown option $1" >&2; exit 2;; esac; done
[ -x "${nfpm:-}" ] || { echo "nfpm not found (https://nfpm.goreleaser.com); pass --nfpm PATH" >&2; exit 1; }
here="$(cd "$(dirname "$0")" && pwd)"; mkdir -p "$out"; out="$(cd "$out" && pwd)"
[ -n "$cache" ] || cache="$(mktemp -d)"; mkdir -p "$cache"
work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT
# The official layout is <root>/usr/bin, <root>/usr/lib ...; SwiftPM from Swift 6.3 finds its own libraries by it.
dest=/usr/lib/swift-slim/usr; rel=1
# Fixed file times: without this nfpm gives symlinks a date in 2042. Default to the commit time of this directory.
if [ -z "${SOURCE_DATE_EPOCH:-}" ]; then SOURCE_DATE_EPOCH="$(git -C "$here" log -1 --format=%ct -- . 2>/dev/null || true)"; [ -n "$SOURCE_DATE_EPOCH" ] || SOURCE_DATE_EPOCH=1700000000; fi
export SOURCE_DATE_EPOCH

distro_for() { case "$1" in deb|archlinux) echo ubuntu2204;; rpm) echo ubi9;; esac; }
# The tarball for a distro and architecture, downloaded once and checked against the sha256 pinned in versions.json.
tarball_for() { # distro arch
  local d=$1 a=$2 name="swift-${version}-$1-$2.tar.gz" url want got
  read -r url want < <(python3 - "$here/versions.json" "$version" "$d" "$a" <<'PY'
import json, sys
j = json.load(open(sys.argv[1]))
if j["version"] != sys.argv[2]:
    sys.exit("versions.json pins %s, not %s: run update-upstream.sh --version %s first" % (j["version"], sys.argv[2], sys.argv[2]))
t = j["tarballs"][sys.argv[3]][sys.argv[4]]
print(t["url"], t["sha256"])
PY
)
  [ -s "$cache/$name" ] || { curl -fsSL -o "$cache/$name.part" "$url" && mv "$cache/$name.part" "$cache/$name"; }
  got="$(sha256sum "$cache/$name" | cut -d' ' -f1)"
  [ "$got" = "$want" ] || { echo "sha256 mismatch for $name: expected $want, got $got" >&2; rm -f "$cache/$name"; exit 1; }
  echo "$cache/$name"
}

# Fail when the payload needs a system library that the package dependencies do not cover.
check_system_libs() { # tree arch(x86_64|aarch64)
  local t=$1 a=$2 rd=readelf; [ "$a" = "$(uname -m)" ] || rd="${a}-linux-gnu-readelf"
  command -v "$rd" >/dev/null || { echo "missing $rd" >&2; exit 1; }
  local own need unexpected
  own="$(find "$t" -type f \( -name '*.so' -o -name '*.so.*' \) -printf '%f\n' | sort -u)"
  need="$(find "$t" -type f | while read -r f; do { head -c4 "$f" | grep -q $'\x7fELF' && "$rd" -d "$f" 2>/dev/null | sed -n 's/.*Shared library: \[\(.*\)\]/\1/p'; } || true; done | sort -u)"
  unexpected="$(comm -23 <(echo "$need") <(echo "$own") | grep -vE '^ld-linux' | grep -vxFf <(grep -v '^#' "$here/system-libs.txt") || true)"
  [ -z "$unexpected" ] || { echo "the payload needs system libraries that are not in system-libs.txt (add them and the package dependencies): $unexpected" >&2; exit 1; }
}

# dependencies per format
dep_runtime_deb='libc6 (>= 2.35), libstdc++6, libgcc-s1, zlib1g, libcurl4 | libcurl4t64, libxml2, libsqlite3-0, libncurses6, libtinfo6, libuuid1, tzdata'
dep_runtime_rpm='glibc >= 2.34, libstdc++, libgcc, zlib, libcurl, libxml2, sqlite-libs, ncurses-libs, libuuid, tzdata'
dep_compiler_deb='gcc, binutils, libc6-dev, libstdc++-11-dev | libstdc++-12-dev | libstdc++-13-dev | libstdc++-14-dev | libstdc++-15-dev, git'
dep_compiler_rpm='gcc, binutils, glibc-devel, libstdc++-devel, git'
dep_runtime_arch='glibc, gcc-libs, zlib, curl, libxml2-legacy, sqlite, ncurses, util-linux-libs, tzdata'
dep_compiler_arch='gcc, binutils, git'

write_nfpm() { # fmt pkgname arch stage description links...
  local fmt=$1 name=$2 arch=$3 stage=$4 desc=$5; shift 5
  local pin_deb="(= ${version}-${rel})" pin_rpm="= ${version}-${rel}" rt_deb rt_rpm cp_deb cp_rpm
  local deb_deps="" rpm_deps="" arch_deps="" pin_arch="=${version}-${rel}"
  case "$name" in
    swift-slim-runtime) deb_deps="$dep_runtime_deb"; rpm_deps="$dep_runtime_rpm"; arch_deps="$dep_runtime_arch";;
    swift-slim-format) deb_deps="swift-slim-runtime $pin_deb"; rpm_deps="swift-slim-runtime $pin_rpm"; arch_deps="swift-slim-runtime$pin_arch";;
    swift-slim) deb_deps="swift-slim-runtime $pin_deb, swift-slim-format $pin_deb, $dep_compiler_deb"; rpm_deps="swift-slim-runtime $pin_rpm, swift-slim-format $pin_rpm, $dep_compiler_rpm"; arch_deps="swift-slim-runtime$pin_arch, swift-slim-format$pin_arch, $dep_compiler_arch";;
    swift-slim-docs|swift-slim-clang) deb_deps="swift-slim $pin_deb"; rpm_deps="swift-slim $pin_rpm"; arch_deps="swift-slim$pin_arch";;
  esac
  local f="$work/$name-$arch-$fmt.yaml"
  {
    echo "name: $name"; echo "arch: $arch"; echo "platform: linux"; echo "version: $version"; echo "release: \"$rel\""
    echo "section: devel"; echo "priority: optional"; echo "maintainer: Swift slim packaging <noreply@example.invalid>"
    echo "description: |"; echo "  $desc"
    echo "homepage: https://www.swift.org"; echo "license: Apache-2.0"
    echo "overrides:"
    echo "  deb:"; echo "    depends:"; echo "$deb_deps" | tr ',' '\n' | sed 's/^ *//' | sed 's/^/      - "/; s/$/"/'
    echo "  rpm:"; echo "    depends:"; echo "$rpm_deps" | tr ',' '\n' | sed 's/^ *//' | sed 's/^/      - "/; s/$/"/'
    echo "  archlinux:"; echo "    depends:"; echo "$arch_deps" | tr ',' '\n' | sed 's/^ *//' | sed 's/^/      - "/; s/$/"/'
    echo "deb:"; echo "  compression: xz"; echo "rpm:"; echo "  compression: xz"
    echo "contents:"
    # rpm only removes directories that the package declares; without this /usr/lib/swift-slim stays behind
    echo "  - dst: /usr/lib/swift-slim"; echo "    type: dir"
    echo "  - src: $stage/"; echo "    dst: $dest"; echo "    type: tree"
    for l in "$@"; do echo "  - src: ../lib/swift-slim/usr/bin/$l"; echo "    dst: /usr/bin/$l"; echo "    type: symlink"; done
  } > "$f"
  echo "$f"
}

stage() { # name listfile tree
  local s="$work/stage-$1-$4"; rm -rf "$s"; mkdir -p "$s"
  while IFS= read -r relp; do [ -n "$relp" ] || continue; mkdir -p "$s/$(dirname "$relp")"; cp -a "$3/$relp" "$s/$relp"; done < "$2"
  echo "$s"
}

distros=""; for fmt in ${formats//,/ }; do d="$(distro_for "$fmt")"; case " $distros " in *" $d "*) ;; *) distros="$distros $d";; esac; done
for arch in ${arches//,/ }; do
  case "$arch" in amd64) sarch=x86_64;; arm64) sarch=aarch64;; *) echo "bad arch $arch" >&2; exit 2;; esac
  for distro in $distros; do
    tb="$(tarball_for "$distro" "$sarch")"
    tree="$work/tree-$distro-$arch"
    "$here/build.sh" --profile full --with-docs --lean --distro "$distro" --arch "$sarch" --tarball "$tb" --version "$version" --out "$tree" > /dev/null
    t="$tree/usr"; check_system_libs "$t" "$sarch"; ( cd "$t"
      find lib/swift/linux -maxdepth 1 \( -name '*.so' -o -name '*.so.*' \) | sort > "$work/runtime.list"
      echo bin/swift-format > "$work/format.list"
      { echo bin/docc; echo bin/swift-symbolgraph-extract; find share/docc | sort; } > "$work/docs.list"
      ls bin/clang-[0-9]* > "$work/clang.list"
      find . \( -type f -o -type l \) | sed 's|^\./||' | sort > "$work/all.list"
      sort -u "$work/runtime.list" "$work/format.list" "$work/docs.list" "$work/clang.list" > "$work/other.list"
      comm -23 "$work/all.list" "$work/other.list" > "$work/compiler.list" )
    id="$distro-$arch"
    s_rt="$(stage runtime "$work/runtime.list" "$t" "$id")"; s_fm="$(stage format "$work/format.list" "$t" "$id")"
    s_cc="$(stage compiler "$work/compiler.list" "$t" "$id")"; s_dc="$(stage docs "$work/docs.list" "$t" "$id")"
    s_cl="$(stage clang "$work/clang.list" "$t" "$id")"
    for fmt in ${formats//,/ }; do
      [ "$(distro_for "$fmt")" = "$distro" ] || continue
      mkdir -p "$out/$fmt"
      emit() { "$nfpm" package --config "$1" --packager "$fmt" --target "$out/$fmt/" > /dev/null; }
      emit "$(write_nfpm "$fmt" swift-slim-runtime "$arch" "$s_rt" "Swift runtime libraries (standard library, Foundation, ICU)")"
      emit "$(write_nfpm "$fmt" swift-slim-format "$arch" "$s_fm" "swift-format from the Swift $version release" swift-format)"
      emit "$(write_nfpm "$fmt" swift-slim "$arch" "$s_cc" "Swift $version compiler, SwiftPM and test runner without IDE tooling" swift swiftc swift-build swift-test swift-run swift-package)"
      emit "$(write_nfpm "$fmt" swift-slim-docs "$arch" "$s_dc" "DocC for the slim Swift toolchain" docc)"
      emit "$(write_nfpm "$fmt" swift-slim-clang "$arch" "$s_cl" "clang for the slim Swift toolchain (C and C++ package dependencies)")"
    done
    rm -rf "$tree" "$work"/stage-*-"$id"
  done
done
find "$out" -type f \( -name '*.deb' -o -name '*.rpm' -o -name '*.pkg.tar.*' \) | sort | while read -r p; do printf "%7.1f MB  %s\n" "$(echo "$(stat -c %s "$p")/1048576" | bc -l)" "${p#$out/}"; done
