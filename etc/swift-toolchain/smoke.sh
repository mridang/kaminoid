#!/usr/bin/env bash
# smoke.sh TOOLCHAIN_DIR [PACKAGE_DIR]
# Proves the toolchain can build, test, format, lint and archive. With a package directory it runs
# the same steps on that package (its Makefile targets: build, test, format, lint).
set -uo pipefail
tc="${1:?toolchain dir}"; pkg="${2:-}"
export PATH="$tc/usr/bin:$tc/bin:/usr/bin:/bin"
fail=0
step() { local n=$1; shift; if "$@" >"$log" 2>&1; then echo "PASS  $n"; else echo "FAIL  $n"; tail -5 "$log" | sed 's/^/        /'; fail=1; fi; }
log="$(mktemp)"

work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT
mkdir -p "$work/Hello/Sources/Hello" "$work/Hello/Tests/HelloTests"
cat > "$work/Hello/Package.swift" <<'P'
// swift-tools-version: 6.0
import PackageDescription
let package = Package(
  name: "Hello",
  products: [.library(name: "Hello", targets: ["Hello"])],
  targets: [
    .target(name: "Hello"),
    .testTarget(name: "HelloTests", dependencies: ["Hello"]),
  ]
)
P
printf 'public func hello() -> String {\n  "Hello, world"\n}\n' > "$work/Hello/Sources/Hello/Hello.swift"
cat > "$work/Hello/Tests/HelloTests/HelloTests.swift" <<'T'
import Testing

@testable import Hello

@Test func greets() {
  #expect(hello() == "Hello, world")
}
T
mkdir -p "$work/Warn/Sources/Warn"
printf '// swift-tools-version: 6.0\nimport PackageDescription\nlet package = Package(name: "Warn", targets: [.target(name: "Warn")])\n' > "$work/Warn/Package.swift"
printf 'public func g() { let unused = 1 }\n' > "$work/Warn/Sources/Warn/Warn.swift"
warning_shown() { local out; out="$(swift build 2>&1)" || return 1; printf "%s" "$out" | grep -q "never used"; }
( cd "$work/Warn" && step "warnings: swift build shows compiler warnings" warning_shown )
( cd "$work/Hello" && step "hello: swift build"            swift build
  cd "$work/Hello" && step "hello: swift test"             swift test
  cd "$work/Hello" && step "hello: swift test + coverage"  swift test --enable-code-coverage
  cd "$work/Hello" && step "hello: swift format lint"      swift format lint --recursive --strict Sources Tests
  cd "$work/Hello" && step "hello: swift package archive-source" swift package archive-source --output "$work/hello.zip" )
[ -n "$pkg" ] || exit $fail
cd "$pkg"
export SWIFT_SDK_STRICT_WARNINGS=1
step "package: build"        swift build
step "package: format lint"  swift format lint --recursive --strict Sources Tests examples
step "package: test (compile only)" swift build --build-tests
exit $fail
