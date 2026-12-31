#!/usr/bin/env bash
# Builds a slim Swift toolchain tree from the official release tarball.
#
#   build.sh [--profile core|full|format] [--with-docs] [--lean] [--distro D] [--arch A]
#            [--out DIR] [--tarball FILE] [--version 6.2.4]
#
# profile core    swift build / test / coverage / format / publish. C code is compiled and linked with the
#                 system gcc through clang-shim.
# profile full    core plus the real clang (bin/clang-<llvm version>), for packages with C or C++ dependencies.
# profile format  only swift-format and the libraries it loads: `swift format lint|format`, no compiler.
# --with-docs     keeps DocC (docc, swift-symbolgraph-extract, render templates) for `generate-documentation`.
# --lean          drops module .swiftdoc/.swiftsourceinfo/.abi.json files, the .swiftinterface files that sit next
#                 to a compiled module, and the unwind tables of swift-frontend, swift-driver and swift-format.
#                 swift-package and docc segfault without their unwind tables, so they keep them.
# --distro        the official tarball to start from: ubuntu2204 (default), ubuntu2404, debian12, ubi9, fedora39.
#                 Use the oldest one whose glibc your targets have: ubuntu2204 for .deb, ubi9 for .rpm.
# --arch          x86_64 or aarch64 (default: this machine). Cross-building needs the matching binutils
#                 (aarch64-linux-gnu-strip / x86_64-linux-gnu-strip), nothing else.
#
# It only deletes parts of the release and adds clang-shim. Nothing in it is specific to the generated SDKs.
set -euo pipefail

profile=core; out=/opt/miniswift; version=6.2.4; tarball=""; docs=0; lean=0; distro=ubuntu2204; arch="$(uname -m)"
while [ $# -gt 0 ]; do
  case "$1" in
    --profile) profile=$2; shift 2;;
    --out) out=$2; shift 2;;
    --tarball) tarball=$2; shift 2;;
    --with-docs) docs=1; shift;;
    --lean) lean=1; shift;;
    --version) version=$2; shift 2;;
    --distro) distro=$2; shift 2;;
    --arch) arch=$2; shift 2;;
    *) echo "unknown option $1" >&2; exit 2;;
  esac
done
case "$profile" in core|full|format) ;; *) echo "profile must be core, full or format" >&2; exit 2;; esac
case "$arch" in x86_64|aarch64) ;; *) echo "arch must be x86_64 or aarch64" >&2; exit 2;; esac
case "$distro" in
  ubuntu2204) file=ubuntu22.04;; ubuntu2404) file=ubuntu24.04;; debian12) file=debian12;;
  ubi9) file=ubi9;; fedora39) file=fedora39;;
  *) echo "unknown distro $distro" >&2; exit 2;;
esac
dir="$distro"; suffix=""; [ "$arch" = aarch64 ] && { dir="$distro-aarch64"; suffix="-aarch64"; }
url="https://download.swift.org/swift-${version}-release/${dir}/swift-${version}-RELEASE/swift-${version}-RELEASE-${file}${suffix}.tar.gz"

# Tools that work on the target architecture's ELF files, whichever machine this runs on.
host="$(uname -m)"
if [ "$arch" = "$host" ]; then STRIP=strip; OBJCOPY=objcopy; READELF=readelf
else STRIP="${arch}-linux-gnu-strip"; OBJCOPY="${arch}-linux-gnu-objcopy"; READELF="${arch}-linux-gnu-readelf"; fi
for t in "$STRIP" "$OBJCOPY" "$READELF"; do command -v "$t" >/dev/null || { echo "missing $t (apt install binutils-${arch}-linux-gnu)" >&2; exit 1; }; done

here="$(cd "$(dirname "$0")" && pwd)"
work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT
if [ -z "$tarball" ]; then tarball="$work/swift.tar.gz"; curl -fsSL -o "$tarball" "$url"; fi
mkdir -p "$out"
tar xzf "$tarball" -C "$out" --strip-components=1
u="$out/usr"
[ -x "$u/bin/swift-frontend" ] || { echo "not a Swift toolchain: $tarball" >&2; exit 1; }

# Developer tooling: IDE server, debugger, documentation, wasm runner, tools nothing here calls.
# (llvm-ar stays: Swift 6.4's build engine runs it to make static libraries. A host that has its own llvm-ar hides
# the mistake of removing it, which is how it was missed; test in a clean container.)
if [ "$docs" = 1 ]; then keep_docs="docc swift-symbolgraph-extract"; else keep_docs=""; fi
for f in sourcekit-lsp lldb-server clangd docc swift-build-sdk-interfaces wasmkit lldb-dap lldb \
         llvm-objdump llvm-symbolizer swift-help plutil swift-demangle \
         swift-api-digester swift-symbolgraph-extract swift-synthesize-interface swift-cache-tool \
         swift-legacy-driver swiftc-legacy-driver swift-experimental-sdk lldb-argdumper repl_swift; do
  case " $keep_docs " in *" $f "*) continue;; esac
  rm -f "$u/bin/$f"
done
# lld is never needed (the system linker links). The real clang (clang-<llvm version>) is kept only in the full profile.
rm -f "$u"/bin/{lld,ld.lld,ld64.lld,lld-link,wasm-ld,clang-cache,clang-cl,clang-cpp,clang,clang++}
[ "$profile" = full ] || rm -f "$u"/bin/clang-[0-9]*
rm -f "$u"/lib/liblldb* "$u"/lib/libsourcekit* "$u"/lib/libSwiftSourceKit* "$u"/lib/libLTO*
# SwiftPM's build engine, the default from Swift 6.3, reads the compiler's diagnostics through libclang. Without it
# `swift build` silently drops every compiler warning (errors still show). Older releases do not need it.
major="${version%%.*}"; rest="${version#*.}"; minor="${rest%%.*}"
if [ "$major" -gt 6 ] || { [ "$major" -eq 6 ] && [ "$minor" -ge 3 ]; }; then :; else rm -f "$u"/lib/libclang.so*; fi
# The embedded and static standard libraries, ABI baselines and the migrator.
rm -rf "$u"/lib/swift/embedded "$u"/lib/swift_static "$u"/lib/swift/FrameworkABIBaseline \
       "$u"/lib/swift/migrator "$u"/lib/swift/swiftToCxx "$u"/local "$u"/libexec/swift/linux
# share/pm holds resource bundles that SwiftPM's build engine loads at start-up, and share/swift holds the
# compiler's feature flags and diagnostics data; without them Swift 6.4 fails to build packages that use `package`
# access (found by bisection, 0.9 MB). share/docc is DocC's render templates. The rest (man pages, docs) goes.
if [ "$docs" = 1 ]; then find "$u/share" -mindepth 1 -maxdepth 1 ! -name docc ! -name pm ! -name swift -exec rm -rf {} +
else find "$u/share" -mindepth 1 -maxdepth 1 ! -name pm ! -name swift -exec rm -rf {} + 2>/dev/null || true; fi
# compiler-rt: only the profile runtime survives, because it is what `--enable-code-coverage` links.
# (the LLVM version in the path changes between Swift releases, so it is matched, not named)
find "$u"/lib/clang/*/lib -type f ! -name 'libclang_rt.profile-*.a' -delete 2>/dev/null || true
find "$u"/lib/clang/*/lib -type d -empty -delete 2>/dev/null || true
# The dependency scanner is a second embedded copy of Clang; implicit module builds do not use it.
rm -f "$u"/lib/swift/host/compiler/lib_InternalSwiftScan.so
# The macro plugins (Testing, Observation, SwiftMacros) load the swift-syntax libraries in host/ at run
# time, so those stay. Only the module interfaces for people who write their own macros go.
find "$u/lib/swift/host" -maxdepth 1 -name '*.swiftmodule' -exec rm -rf {} +
find "$u/lib/swift/host" -maxdepth 1 -xtype l -delete
rm -f "$u"/lib/swift/linux/{lib_InternalSwiftStaticMirror.so,libswiftRemoteMirror.so}

# `clang` is always the shim; it runs the real bin/clang-<llvm version> when that exists and gcc otherwise.
install -m 0755 "$here/clang-shim" "$u/bin/clang"
ln -sf clang "$u/bin/clang++"

# Symbols are not needed to build or run.
find "$u" -type f \( -path "$u/bin/*" -o -name '*.so' -o -name '*.so.*' \) ! -name '*.py' ! -name '*.cfg' | while read -r f; do
  head -c 4 "$f" | grep -q $'\x7fELF' && "$STRIP" --strip-unneeded "$f" 2>/dev/null || true
done

strip_unwind() { local real; real="$(readlink -f "$1")"; "$OBJCOPY" --remove-section=.eh_frame --remove-section=.eh_frame_hdr "$real" "$real.new" && mv "$real.new" "$real" && chmod +x "$real"; }

if [ "$lean" = 1 ] && [ "$profile" != format ]; then
  find "$u/lib" -type f \( -name '*.swiftdoc' -o -name '*.swiftsourceinfo' -o -name '*.abi.json' \) -delete
  find "$u/lib" -type f -name '*.swiftinterface' | while read -r f; do
    d="$(dirname "$f")"; s="$(basename "$f")"; s="${s%.private.swiftinterface}"; s="${s%.package.swiftinterface}"; s="${s%.swiftinterface}"
    [ -f "$d/$s.swiftmodule" ] && rm -f "$f"
  done
  for t in swift-frontend swift-driver swift-format; do strip_unwind "$u/bin/$t"; done
fi

if [ "$profile" = format ]; then
  # swift-format and the shared libraries it needs, resolved from the ELF headers so that this also works when
  # the target architecture is not the one this machine runs.
  keep="$(mktemp -d)"; mkdir -p "$keep/usr/bin" "$keep/usr/lib/swift/linux"; cp -a "$u/bin/swift-format" "$keep/usr/bin/"
  need() { "$READELF" -d "$1" 2>/dev/null | sed -n 's/.*Shared library: \[\(.*\)\]/\1/p'; }
  queue="$(need "$u/bin/swift-format")"
  while [ -n "$queue" ]; do
    next=""
    for lib in $queue; do
      src="$u/lib/swift/linux/$lib"; [ -e "$src" ] || continue
      [ -e "$keep/usr/lib/swift/linux/$lib" ] && continue
      cp -aL "$src" "$keep/usr/lib/swift/linux/"; next="$next $(need "$src")"
    done
    queue="$next"
  done
  rm -rf "$u"; mkdir -p "$u"; cp -a "$keep"/usr/. "$u"/; rm -rf "$keep"
  [ "$lean" = 1 ] && strip_unwind "$u/bin/swift-format"
fi

du -sm "$out" | awk -v p="$profile" '{print p ": " $1 " MB at '"$out"'"}'
