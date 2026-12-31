# miniswift

The official Swift toolchain, pruned to what building, testing, formatting, documenting and publishing a package
needs, and packaged as `.deb`, `.rpm`, Arch packages and a Nix derivation for x86_64 and arm64 Linux.

It is not a fork and not a different compiler. `build.sh` takes the tarball that swift.org publishes, deletes what a
package build never loads (IDE server, debugger, embedded and static standard libraries, ...), and adds one small
shell script. The sha256 of every tarball is pinned in `versions.json`, and `update-upstream.sh` checks swift.org's
GPG signatures when it updates it.

| | official Swift 6.4.4 | miniswift, lint and format only | miniswift, build, test, publish, docs | plus the C compiler |
|---|---|---|---|---|
| download (amd64) | 1073 MB | 23 MB | 154 MB | 193 MB |
| installed (amd64) | 3542 MB | 78 MB | 537 MB | 693 MB |
| download / installed (arm64) | | 21 / 76 MB | 139 / 510 MB | 174 / 659 MB |

The numbers are for the `.deb` files of Swift 6.4.4. Older releases are smaller (6.2.4: 444 MB installed without
the C compiler) because the build engine of Swift 6.3 and newer needs libclang (117 MB).

## Install

```bash
# Debian and Ubuntu (built to run on glibc 2.35 and newer); pick the architecture with the file name
sudo apt install ./miniswift-runtime_*_amd64.deb ./miniswift-format_*_amd64.deb ./miniswift_*_amd64.deb
# RHEL, Rocky, Alma 9 and newer, Fedora, Amazon Linux 2023 (built to run on glibc 2.34 and newer)
sudo dnf install ./miniswift-runtime-*.x86_64.rpm ./miniswift-format-*.x86_64.rpm ./miniswift-[0-9]*.x86_64.rpm
# Arch
sudo pacman -U miniswift-runtime-*-x86_64.pkg.tar.zst miniswift-format-*-x86_64.pkg.tar.zst miniswift-[0-9]*-x86_64.pkg.tar.zst
# Nix (x86_64-linux, aarch64-linux)
nix-build nix -A toolchainWithDocs
```

| Package | Contains | Needs |
|---|---|---|
| `miniswift-runtime` | standard library, Foundation, ICU | |
| `miniswift-format` | `swift format lint`, `swift format` | runtime |
| `miniswift` | compiler, SwiftPM, Swift Testing, coverage; `swift build`, `swift test`, `swift package` | runtime, format, gcc and g++ (the matching C++ library comes with g++), binutils, git, zip, unzip, zlib development files |
| `miniswift-docs` | DocC (`swift package generate-documentation`) | miniswift |
| `miniswift-clang` | the real clang, for packages with C or C++ dependencies | miniswift |

Without `miniswift-clang`, a gcc-based shim links and compiles simple C. Install the clang package when a dependency
has C or C++ code (swift-nio, swift-atomics, swift-numerics all do). The shim runs the real clang by itself as soon as
it is installed, and goes back to gcc when it is removed: no package has a maintainer script, so installing and
removing only adds and removes files, and nothing is left behind (checked for deb, rpm and Arch).

Everything installs under `/usr/lib/miniswift/usr`, the layout of the official toolchain (Swift 6.3 and newer find
their own libraries by it), and `/usr/bin` gets links for `swift`, `swiftc`, `swift-build`, `swift-test`,
`swift-run`, `swift-package`, `swift-format` and `docc`.

## Docker images

`docker/Dockerfile` builds an image from the `.deb` files, so the image and the packages cannot drift apart.
`docker/build-images.sh --packages packages/deb` builds the variants:

| Tag | Contains | Size on disk (amd64, Ubuntu 24.04) |
|---|---|---|
| `miniswift:<version>-format` | `swift format lint`, `swift format` | 303 MB |
| `miniswift:<version>` (and `latest`) | build, test, coverage, format, publish | 1.43 GB |
| `miniswift:<version>-docs` | plus DocC | not measured on 24.04 (1.37 GB on 22.04) |
| `miniswift:<version>-full` | plus the real clang, for C and C++ dependencies | 1.66 GB |

The base is Ubuntu 24.04, like the official swift images. Every tag also exists with the release name
(`miniswift:<version>-noble`, `...-noble-full`); `build-images.sh --base ubuntu:22.04` makes `-jammy` ones.

For comparison the official `swift:6.2` image is 5.06 GB on disk. Most of the 1.43 GB is not Swift: the base Ubuntu,
`gcc`, `g++`, `binutils`, the C library development files and `git` that the compiler package depends on.

The repo's own `SwiftClientSpec` (it generates the client, builds it and runs its whole test suite, including the tests
that start the mock server and proxy containers) was run with the spec's image replaced by `miniswift:full`, and passed.

Run a command in the current directory with the toolchain image: mount the directory at `/src`, set it as the working
directory, and run `swift test`, or `swift format lint --strict --recursive Sources Tests` with the `-format` tag.

Several platforms need `--push` (a multi-platform image cannot be loaded into the local Docker):
`build-images.sh --packages packages/deb --platforms linux/amd64,linux/arm64 --name ghcr.io/<owner>/miniswift --push`.
The arm64 image has not been built or run.

## What was verified

x86_64 was installed and run on one machine, Ubuntu 24.04. arm64 was run under qemu; "structure" means the package was inspected, not installed. Other distributions are expected to work from their glibc versions and package names, but none was run.

| | amd64 | arm64 |
|---|---|---|
| `.deb`: install, remove, nothing left behind | yes (Ubuntu 24.04 host, packages built from the Ubuntu 22.04 tarball) | structure; compiler, formatter and clang run, a Swift file type-checks (qemu) |
| `.rpm`: install, erase, `rpm -V`, nothing left behind | yes, with `rpm` itself on an Ubuntu host, `--nodeps` | structure |
| Arch package | structure (`.PKGINFO`, dependencies, no install script) | structure |
| PKGBUILD for the AUR | renders and parses; unpacking tested; `makepkg` not run | same |
| Nix derivation (`format`, `toolchainWithDocs`, `toolchainWithClang`) | built and smoke-tested | not built |
| `smoke.sh`: build, test, coverage, format lint, source archive, warnings visible | yes | no |
| Generated Swift client: build, docs with `--warnings-as-errors`, 2060 tests pass (the other 405 need Docker) | yes, on 6.2.4 and 6.4.4 | no |
| testcontainers-swift: build, format lint, 637 unit tests | yes, on 6.2.4 and 6.4.4 | no |
| Publishing to a registry (`swift package-registry publish`, local registry in `local-registry.py`) | yes, on 6.2.4 | no |
| Docker images: `format` and toolchain (smoke test in a clean container, lint of two repositories), `docs` (the client's documentation, warnings as errors), `full` (testcontainers-swift's 637 tests, and the repo's `SwiftClientSpec`) | yes | not built |
| `.rpm` and `.pkg.tar.zst` on their own distributions, Debian 12, Fedora, Amazon Linux, macOS | not run (`ci/release.yml` does it) | not run |

## Releasing in step with upstream

`versions.json` is the only place that names the Swift version.

```bash
./update-upstream.sh --check                  # exit 10 when swift.org has a newer release
./update-upstream.sh --verify-signatures      # pins it: downloads the four tarballs, checks GPG, writes sha256
./make-packages.sh --out packages             # 30 packages: deb, rpm, archlinux x amd64, arm64
./smoke.sh /nonexistent                       # after installing one of them
./make-pkgbuild.sh --repo <owner>/miniswift   # AUR recipe, once the assets are on the release
```

`ci/release.yml` does this on a schedule and opens a pull request, builds, and installs the packages on Ubuntu,
Debian, UBI, Fedora, Alma and Arch containers on x86_64 and arm64 runners. It has not run yet.

Three checks are meant to stop a new Swift release from shipping broken:

- **`smoke.sh` builds a deliberate warning and fails if it is not shown.** Swift 6.4's build engine silently drops
  every compiler warning when libclang is missing, and this test fails on a toolchain without it (checked).
- **`make-packages.sh` fails when the binaries need a system library that is not in `system-libs.txt`**, so the package
  dependencies are updated before release. The list came from reading the libraries the binaries need, which also
  showed that the first dependency lists had missed `libuuid`.
- **The sha256 of each tarball is checked before use**, and `update-upstream.sh --verify-signatures` checks swift.org's GPG signature.

What a new release has broken so far, for orientation: the LLVM version in file names changed (`clang-17` to
`clang-21`, so nothing is matched by number any more), `share/swift` and `share/pm` became required, and libclang
became required.

## Gotchas

- **Test in a clean container, not on a development machine.** Four problems were hidden by the machine the packages
  were first tested on, and the Docker images found all of them: `llvm-ar` (Swift 6.4's build engine runs it, and the
  pruning had removed it), `zip` (`swift package archive-source` runs it), `zlib1g-dev` (packages that link `-lz`, as
  swift-nio does, need `libz.so`), and the C++ library version: depending on a list of `libstdc++-NN-dev` alternatives
  installs the oldest, while clang wants the one that matches gcc, so the package now depends on `g++` and lets it choose.
- The repo's Swift specs pin a package version that only exists on Ubuntu 24.04 (`make=4.3-4.1build2`), which is why the
  images default to 24.04.

- `swift build` prints `Unable to locate libSwiftScan` and falls back to a slower scanner. The scanner library is 159 MB;
  it is not shipped. Harmless.
- `swift-format` 6.4 finds four trailing-whitespace errors in the generated petstore client that 6.2's did not
  (blank lines with eight spaces in `BaseApi.swift` and `DefaultApiClient.swift`). Regenerate with the same Swift
  version that lints.
- The packages are about a quarter larger than the first hand-built `.deb` files (which used `dpkg-deb -z9`). `nfpm` was
  asked for xz and its compression level was not chosen; whether that is the whole difference was not checked.
- Backtraces from a crashing compiler are lost: `--lean` removes unwind tables from `swift-frontend`, `swift-driver`
  and `swift-format` (not from `swift-package` or `docc`, which crash without them). Build without `--lean` to debug.
- The Arch package depends on `libxml2-legacy` because Arch's libxml2 no longer has the soname the Swift binaries link.
  Not tested on Arch.

## macOS

Not built, and not testable from the Linux machine this was made on. The tarballs are Linux only. On a Mac you can use
Apple's own Swift (Xcode or the command line tools), or run the arm64 Linux packages in a container or VM, which on
Apple Silicon is native arm64. A slim macOS toolchain would repackage swift.org's `.pkg` the same way, but needs
Mach-O tools (`lipo`, `strip`) and a Mac to verify it.

## Files

| File | Purpose |
|---|---|
| `versions.json` | the Swift version, the tarball URLs and their sha256 |
| `update-upstream.sh` | checks swift.org, pins the newest release |
| `build.sh` | prunes one tarball into a tree (`--profile core|full|format`, `--with-docs`, `--lean`, `--distro`, `--arch`) |
| `clang-shim` | installed as `clang`; runs the real clang when present, otherwise gcc |
| `make-packages.sh` | builds the packages with [nfpm](https://github.com/goreleaser/nfpm) |
| `make-pkgbuild.sh` | renders the AUR `PKGBUILD` |
| `nix/default.nix` | the same pruning as Nix packages |
| `system-libs.txt` | the system libraries the toolchain may need |
| `smoke.sh` | proves a toolchain: build, test, coverage, format, archive, warnings |
| `local-registry.py` | a registry that accepts `swift package-registry publish`, for tests |
| `install-swiftlint.sh` | SwiftLint, a separate static binary (not part of the toolchain) |
| `ci/release.yml` | the GitHub Actions workflow |
