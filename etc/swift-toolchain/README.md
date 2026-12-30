# Slim Swift toolchain

Prunes the official Swift 6.2.4 release for Ubuntu 24.04 down to what a package needs to build, test,
format and publish. Nothing here is specific to the generated SDKs; copy this directory into any
repository.

```bash
./build.sh --profile core --out /opt/swift-core     # 444 MB, from a 3.2 GB install
./build.sh --profile full --out /opt/swift-full     # 581 MB
./smoke.sh /opt/swift-core                          # hello-world package: every step below
./smoke.sh /opt/swift-full path/to/package          # the same on a real package
```

Add `usr/bin` of the output to `PATH`. Pass `--tarball FILE` to reuse a downloaded release.

## Profiles

| Profile | Size | C compiler | Use it for |
|---|---|---|---|
| `core` | 444 MB | the system `gcc`, through `clang-shim` | packages whose dependencies are pure Swift |
| `full` | 581 MB | the real `clang` | packages with C or C++ targets, including the SDK test dependencies (swift-nio, BoringSSL, swift-atomics) |

The system must provide `gcc`, `ld.gold`, `libstdc++-dev`, `libc6-dev`, `binutils` and `git`
(plus `tzdata`, `libxml2` for Foundation). They are not part of the size above.

## What was verified (x86_64, Swift 6.2.4)

| Capability | core | full |
|---|---|---|
| `swift build` | yes | yes |
| `swift test`, `--enable-code-coverage` (Swift Testing) | yes | yes |
| `swift format lint --strict`, `swift format --in-place` | yes | yes |
| `swift package archive-source` (what a registry upload sends) | yes | yes |
| Build and test the generated petstore client | not run | yes: 2060 tests pass, 405 issues are all the missing Docker socket (the Pet, Store, loopback and redirect suites start a container) |
| `swift package-registry publish` | not run, needs a registry | not run |
| aarch64 | not run | not run |
| XCTest | libraries kept, not exercised | not exercised |

## What is removed, and why that is safe

Everything is a deletion; `build.sh` has the list with comments. In size order: the IDE server, debugger,
documentation tool and wasm runner (about 1 GB), the embedded and static standard libraries (700 MB),
the dependency scanner `lib_InternalSwiftScan.so` (157 MB, a second embedded Clang that implicit module
builds never load), the bundled `clang` and `lld` in `core` (225 MB), compiler-rt except the profile
runtime (56 MB), and symbols on every binary.

## Limits

- Foundation, ICU (36 MB) and the swift-syntax libraries (about 30 MB) stay because `swift-frontend`
  and SwiftPM link them. The floor for a working compiler is about 400 MB; going lower means
  rebuilding the compiler.
- `core` cannot compile C that depends on clang semantics (swift-nio's `CNIOAtomics` does); use `full`.
- It needs `-Xswiftc -use-ld=gold` only if you call `swiftc` yourself; SwiftPM works as is.
- SwiftLint is not included: it has no Linux build that works without SourceKit.
- Use Swift 6.2.3 or newer. swift-log 1.17.x uses `@nonexhaustive`, which 6.2.0 to 6.2.2 reject (apple/swift-log issue 533, closed); 1.18.0 raised its tools version to 6.2.3 in response. The generated petstore client builds unmodified on 6.2.4.
- `swift build` prints `Unable to locate libSwiftScan` and falls back to the `swift-frontend` scanner, because the 157 MB scanner library is removed. It is a warning only.
