#!/usr/bin/env bash
# build-images.sh --packages DIR [--name miniswift] [--version 6.4.4] [--base ubuntu:24.04] [--platforms linux/amd64] [--variants ...] [--push]
#
# Builds the miniswift images from the .deb files in DIR (make-packages.sh puts them in packages/deb).
# Tags: <name>:<version>[-<variant>] and <name>:<version>-<noble|jammy>[-<variant>], and <name>:<variant> for the newest;
# the default variant (toolchain) has no suffix. The default base is Ubuntu 24.04 (noble), as in the official swift images.
#
#   one platform   the images are loaded into the local Docker
#   several        needs --push (a multi-platform image cannot be loaded); use a registry name as --name
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
pk=""; name=miniswift; version=""; base="ubuntu:24.04"; platforms="linux/amd64"; variants="format toolchain docs full"; push=0
while [ $# -gt 0 ]; do case "$1" in
  --packages) pk=$2; shift 2;; --name) name=$2; shift 2;; --version) version=$2; shift 2;;
  --base) base=$2; shift 2;; --platforms) platforms=$2; shift 2;; --variants) variants=$2; shift 2;; --push) push=1; shift;;
  *) echo "unknown option $1" >&2; exit 2;; esac; done
[ -d "$pk" ] || { echo "--packages DIR is required" >&2; exit 2; }
[ -n "$version" ] || version="$(python3 -c "import json,sys;print(json.load(open(sys.argv[1]))['version'])" "$here/../versions.json")"
multi=0; case "$platforms" in *,*) multi=1;; esac
[ "$multi" = 0 ] || [ "$push" = 1 ] || { echo "several platforms need --push" >&2; exit 2; }
out="--load"; [ "$push" = 1 ] && out="--push"
case "$base" in ubuntu:24.04) codename=noble;; ubuntu:22.04) codename=jammy;; *) codename="$(echo "$base" | tr ":/" "--")";; esac
for v in $variants; do
  suffix="-$v"; tag_latest="$name:$v"; [ "$v" = toolchain ] && { suffix=""; tag_latest="$name:latest"; }
  docker buildx build --label parity.guard=1 --platform "$platforms" -f "$here/Dockerfile" \
    --build-arg VARIANT="$v" --build-arg VERSION="$version" --build-arg BASE="$base" \
    -t "$name:$version$suffix" -t "$name:$version-$codename$suffix" -t "$tag_latest" $out "$pk"
done
