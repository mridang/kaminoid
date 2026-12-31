# Slim Swift toolchain

Prunes the official Swift 6.2.4 release for Ubuntu 24.04 down to what a package needs to build, test,
format and publish. Nothing here is specific to the generated SDKs; copy this directory into any
repository.

```bash
./build.sh --profile core --out /opt/swift-core     # 444 MB, from a 3.2 GB install
./build.sh --profile full --out /opt/swift-full     # 581 MB
./build.sh --profile core --with-docs --out /opt/swift-core   # 462 MB: adds DocC (18 MB)
./build.sh --profile core --with-docs --lean --out /opt/swift-core   # 429 MB: build, test, coverage, format, publish, docs
./build.sh --profile format --lean --out /opt/swift-format          # 71 MB: swift format lint|format only, no compiler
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
| `swift package-registry publish` to a local registry (`local-registry.py`): hello package and the generated client | yes | not run |
| DocC: `swift package generate-documentation --warnings-as-errors` with swift-docc-plugin (`--with-docs`): generated petstore client, and testcontainers-swift (both targets) | yes (462 MB) | yes (598 MB) |
| SwiftLint 0.65.1 (`install-swiftlint.sh`, separate static binary): 0 violations in testcontainers-swift with `--strict`, 3947 in the generated client | runs | runs |
| testcontainers-swift (`mridang/testcontainers-swift`): build, `swift format lint --strict`, unit tests (637), docs | not run | yes; the one failure in the first run, `timeoutMessageContainsPortNumber`, passed 6 of 6 reruns (a port race in the test) |
| Build and test the generated petstore client | not run | yes: 2060 tests pass, 405 issues are all the missing Docker socket (the Pet, Store, loopback and redirect suites start a container) |
| aarch64 | not run | not run |
| XCTest | libraries kept, not exercised | not exercised |

## What is removed, and why that is safe

Everything is a deletion; `build.sh` has the list with comments. In size order: the IDE server, debugger,
documentation tool and wasm runner (about 1 GB), the embedded and static standard libraries (700 MB),
the dependency scanner `lib_InternalSwiftScan.so` (157 MB, a second embedded Clang that implicit module
builds never load), the bundled `clang` and `lld` in `core` (225 MB), compiler-rt except the profile
runtime (56 MB), and symbols on every binary.

Installed sizes:

| Build | Installed | `xz -9` tarball | Does |
|---|---|---|---|
| `--profile format --lean` | 71 MB | 16 MB | `swift format lint --strict`, `swift format --in-place`; no compiler |
| `--profile core --with-docs --lean` | 429 MB | 86 MB | build, test, coverage, format, publish, archive, DocC |
| `--profile core` | 444 MB | | the same without docs and without `--lean` |
| `--profile core --with-docs` | 462 MB | 90 MB | |
| `--profile full` | 581 MB | | adds the real clang for C and C++ dependencies |
| `--profile full --with-docs` | 598 MB | | |

What is inside the binaries (stripped, x86_64): `swift-frontend` is 161 MB: 106 MB of code (the Swift
compiler, clang and LLVM with every code generator), 26 MB read-only data, 13 MB unwind tables
(`.eh_frame`), 8 MB relocations. `swift-package` is 57 MB (34 MB code, 8 MB unwind tables), `docc` 17 MB,
`swift-format` 14 MB, `swift-driver` 7 MB. These are single statically linked programs; the sizes are code,
not data files, so only a rebuild of the compiler with fewer LLVM targets would shrink them further.

`--lean` removes what a build does not read: `.swiftdoc`, `.swiftsourceinfo` and `.abi.json` files, and
`.swiftinterface` files that sit next to a compiled `.swiftmodule` (Testing and a few others ship only as
`.swiftinterface`, so those stay), then the unwind tables of `swift-frontend`, `swift-driver` and
`swift-format`. It was tested by building and testing the hello package, building and documenting the
generated client with `--warnings-as-errors`, publishing to the local registry and linting both repositories.
`swift-package` and `docc` segfault without their unwind tables (tested), so they keep them. Without unwind
tables a crash prints no backtrace, so use the non-lean build to debug the compiler.

## Debian packages

`make-deb.sh` does everything in one command: download the official release, prune it, build the shim, split it
into packages and write the `.deb` files. Installing them needs no manual step; the maintainer scripts choose
the right `clang` and `/usr/bin` gets the links.

```bash
./make-deb.sh --out deb                      # Ubuntu 24.04, amd64, Swift 6.2.4
sudo apt install ./deb/swift-slim-format_*.deb ./deb/swift-slim-runtime_*.deb          # lint and format only
sudo apt install ./deb/swift-slim_*.deb ./deb/swift-slim-runtime_*.deb ./deb/swift-slim-format_*.deb   # build, test, publish
```

| Package | Download | Installed | Gives you |
|---|---|---|---|
| `swift-slim-runtime` | 15.9 MB | | standard library, Foundation, ICU |
| `swift-slim-format` | 1.9 MB | | `swift-format` |
| `swift-slim` | 65.8 MB | | compiler, SwiftPM, test runner, coverage |
| `swift-slim-docs` | 4.4 MB | | `docc` |
| `swift-slim-clang` | 28.5 MB | | the real `clang`, for packages with C or C++ dependencies |
| all five | **116.5 MB** | 568 MB | |

Lint and format alone: 17.8 MB download, about 71 MB installed. Everything except clang: 88 MB download,
431 MB installed.

Verified by installing the packages with `dpkg` and running with only `/usr/bin` on `PATH`: the smoke test, the
generated client's build, docs (`--warnings-as-errors`) and `swift format lint --strict`, a publish to the local
registry, and, after adding `swift-slim-clang` (whose `postinst` switches `clang` from the gcc shim to the real
binary), the testcontainers-swift build and its 637 unit tests. Installing it first failed on a file clash with
Ubuntu's `llvm` package (`/usr/bin/llvm-cov`), which is why `/usr/bin` links only tools whose names are unique.

Ubuntu 24.04 package names are hard-coded in `Depends` (`libcurl4t64` and others).

## Limits

- `swift-frontend` (161 MB) is the compiler. Foundation and ICU (about 70 MB with the Foundation libraries) stay because `swift-driver`, SwiftPM and `swift-format` need them. Going well below the current size means replacing those tools, not trimming files.
- `core` cannot compile C that depends on clang semantics (swift-nio's `CNIOAtomics` does); use `full`.
- It needs `-Xswiftc -use-ld=gold` only if you call `swiftc` yourself; SwiftPM works as is.
- Publishing needs `swiftc` to load the manifest, so the toolchain cannot be cut down to `swift-package` alone: that 116 MB set only does `archive-source`, and `package-registry publish` failed on it with `could not find CLI tool swiftc`.
- SwiftLint 0.58.2, the version testcontainers-swift's CI pins, is the dynamic build and aborts here with `Loading libsourcekitdInProc.so failed` (that library is 198 MB and is removed). 0.65.1 `swiftlint-static` has no such need.
- SwiftLint is not part of the toolchain: `install-swiftlint.sh` fetches the 92 MB static binary, which works with `.swiftlint.yml`. The generated client currently has 3947 violations under the repo's strict config (opening_brace 1179, line_length 979, redundant_string_enum_value 503, identifier_name 417, trailing_comma 381), which is why the repo does not run it.
- ICU: `swift-driver`, SwiftPM and `swift-format` load Foundation, which loads its own ICU build (`lib_FoundationICU.so`, 37 MB). `swift-frontend`, the compiler itself, does not. The Ubuntu libicu74 on the machine exports version-suffixed symbols (`ucal_open_74`) where Foundation imports plain ones, so it cannot be swapped in without a shim.
- Use Swift 6.2.3 or newer. swift-log 1.17.x uses `@nonexhaustive`, which 6.2.0 to 6.2.2 reject (apple/swift-log issue 533, closed); 1.18.0 raised its tools version to 6.2.3 in response. The generated petstore client builds unmodified on 6.2.4.
- `swift build` prints `Unable to locate libSwiftScan` and falls back to the `swift-frontend` scanner, because the 157 MB scanner library is removed. It is a warning only.
