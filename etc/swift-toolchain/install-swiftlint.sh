#!/usr/bin/env bash
# install-swiftlint.sh [DIR] [VERSION]  -- the prebuilt static SwiftLint (about 92 MB, needs no Swift toolchain)
set -euo pipefail
dir="${1:-/opt/swiftlint}"; v="${2:-0.65.1}"; mkdir -p "$dir"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
curl -fsSL -o "$tmp/sl.zip" "https://github.com/realm/SwiftLint/releases/download/$v/swiftlint_linux_amd64.zip"
unzip -qo "$tmp/sl.zip" swiftlint-static -d "$dir"; mv "$dir/swiftlint-static" "$dir/swiftlint"; "$dir/swiftlint" version
