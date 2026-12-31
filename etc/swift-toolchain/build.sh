#!/usr/bin/env bash
# Builds a slim Swift toolchain from the official release tarball.
#
#   build.sh [--profile core|full] [--with-docs] [--out DIR] [--tarball FILE] [--version 6.2.4]
#
# --with-docs keeps DocC (docc, swift-symbolgraph-extract and the render templates), 18 MB, for
#             `swift package generate-documentation` with the swift-docc-plugin.
#
# core  swift build / swift format / swift package archive-source / swift test for packages whose
#       dependencies are pure Swift. C code is compiled and linked with the system gcc (see clang-shim).
# full  core plus the real clang, which any package with C or C++ targets needs. The generated SDKs
#       need it for their test-only dependencies (swift-nio, BoringSSL, swift-atomics).
#
# It deletes parts of the release; it adds nothing except clang-shim. Nothing in it is specific to
# the generated SDKs, so the directory can be lifted into any repository.
set -euo pipefail

profile=core; out=/opt/swift-slim; version=6.2.4; tarball=""; docs=0
while [ $# -gt 0 ]; do
  case "$1" in
    --profile) profile=$2; shift 2;;
    --out) out=$2; shift 2;;
    --tarball) tarball=$2; shift 2;;
    --with-docs) docs=1; shift;;
    --version) version=$2; shift 2;;
    *) echo "unknown option $1" >&2; exit 2;;
  esac
done
case "$profile" in core|full) ;; *) echo "profile must be core or full" >&2; exit 2;; esac
here="$(cd "$(dirname "$0")" && pwd)"
arch="$(uname -m)"; dir=ubuntu2404; file=ubuntu24.04
[ "$arch" = aarch64 ] && { dir=ubuntu2404-aarch64; file=ubuntu24.04-aarch64; }
url="https://download.swift.org/swift-${version}-release/${dir}/swift-${version}-RELEASE/swift-${version}-RELEASE-${file}.tar.gz"

work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT
if [ -z "$tarball" ]; then tarball="$work/swift.tar.gz"; curl -fsSL -o "$tarball" "$url"; fi
mkdir -p "$out"
tar xzf "$tarball" -C "$out" --strip-components=1
u="$out/usr"

# Developer tooling: IDE server, debugger, docs, formatter for macros, wasm runner.
if [ "$docs" = 1 ]; then keep_docs="docc swift-symbolgraph-extract"; else keep_docs=""; fi
for f in sourcekit-lsp lldb-server clangd docc swift-build-sdk-interfaces wasmkit lldb-dap lldb \
         llvm-objdump llvm-symbolizer swift-help plutil swift-demangle llvm-ar llvm-ranlib \
         swift-api-digester swift-symbolgraph-extract swift-synthesize-interface swift-cache-tool \
         swift-legacy-driver swiftc-legacy-driver swift-experimental-sdk lldb-argdumper repl_swift; do
  case " $keep_docs " in *" $f "*) continue;; esac
  rm -f "$u/bin/$f"
done
# lld is never needed (the system linker links). clang is kept only in the full profile.
rm -f "$u"/bin/{lld,ld.lld,ld64.lld,lld-link,wasm-ld,clang-cache,clang-cl,clang-cpp}
if [ "$profile" = core ]; then rm -f "$u"/bin/{clang,clang++,clang-17}; fi
rm -f "$u"/lib/liblldb* "$u"/lib/libsourcekit* "$u"/lib/libSwiftSourceKit* "$u"/lib/libclang.so* "$u"/lib/libLTO*
# The embedded and static standard libraries, ABI baselines and compiler-rt (sanitizers).
rm -rf "$u"/lib/swift/embedded "$u"/lib/swift_static "$u"/lib/swift/FrameworkABIBaseline \
       "$u"/lib/swift/migrator "$u"/lib/swift/swiftToCxx \
       "$u"/local "$u"/libexec/swift/linux
if [ "$docs" = 1 ]; then find "$u/share" -mindepth 1 -maxdepth 1 ! -name docc -exec rm -rf {} +; else rm -rf "$u/share"; fi
# compiler-rt: only the profile runtime survives, because it is what `--enable-code-coverage` links.
find "$u/lib/clang/17/lib" -type f ! -name 'libclang_rt.profile-*.a' -delete 2>/dev/null || true
find "$u/lib/clang/17/lib" -type d -empty -delete 2>/dev/null || true
# The dependency scanner is a second embedded copy of Clang; implicit module builds do not use it.
rm -f "$u"/lib/swift/host/compiler/lib_InternalSwiftScan.so
# The macro plugins (Testing, Observation, SwiftMacros) load the swift-syntax libraries in host/ at run
# time, so those stay. Only the module interfaces for people who write their own macros go.
find "$u/lib/swift/host" -maxdepth 1 -name '*.swiftmodule' -exec rm -rf {} +
find "$u/lib/swift/host" -maxdepth 1 -xtype l -delete
rm -f "$u"/lib/swift/linux/{lib_InternalSwiftStaticMirror.so,libswiftRemoteMirror.so}

if [ "$profile" = full ]; then
  ln -sf clang-17 "$u/bin/clang"; ln -sf clang-17 "$u/bin/clang++"
else
  install -m 0755 "$here/clang-shim" "$u/bin/clang"
  ln -sf clang "$u/bin/clang++"
fi

# Symbols are not needed to build or run; debug info of the shipped binaries is.
for f in "$u"/bin/* "$u"/lib/*.so* "$u"/lib/swift/linux/*.so* "$u"/lib/swift/host/compiler/*.so* \
         "$u"/lib/swift/host/plugins/*/*.so* "$u"/lib/swift/pm/*/*.so*; do
  [ -f "$f" ] && [ ! -L "$f" ] && file -b "$f" | grep -q ELF && strip --strip-unneeded "$f" 2>/dev/null || true
done

du -sm "$out" | awk -v p="$profile" '{print p ": " $1 " MB at '"$out"'"}'
