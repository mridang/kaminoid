#!/usr/bin/env bash
# update-upstream.sh [--check] [--version X.Y.Z] [--cache DIR] [--verify-signatures]
#
# Keeps versions.json (the one place that names the Swift version and the sha256 of each official tarball)
# in step with swift.org. Everything else (make-packages.sh, the Nix derivation, the PKGBUILD) reads it.
#
#   --check              download nothing; exit 0 if versions.json is the newest release, 10 if a newer one exists
#   --version X.Y.Z      pin that release instead of the newest
#   --verify-signatures  also check each tarball's GPG signature against the keys published at swift.org/keys
#
# After it runs: ./make-packages.sh builds all packages, ./smoke.sh proves one of them, then tag a release.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
check=0; want=""; cache=""; verify=0
while [ $# -gt 0 ]; do case "$1" in
  --check) check=1; shift;; --version) want=$2; shift 2;; --cache) cache=$2; shift 2;; --verify-signatures) verify=1; shift;;
  *) echo "unknown option $1" >&2; exit 2;; esac; done
[ -n "$cache" ] || cache="$(mktemp -d)"; mkdir -p "$cache"

exec python3 - "$here/versions.json" "$check" "$want" "$cache" "$verify" <<'PY'
import hashlib, json, os, subprocess, sys, tempfile, urllib.request

path, check, want, cache, verify = sys.argv[1], sys.argv[2] == "1", sys.argv[3], sys.argv[4], sys.argv[5] == "1"
# base distro -> (name in swift.org's release list, tarball file name part)
BASES = {"ubuntu2204": ("Ubuntu 22.04", "ubuntu22.04"), "ubi9": ("Red Hat Universal Base Image 9", "ubi9")}
ARCHES = ["x86_64", "aarch64"]

def fetch(url, dest=None):
    with urllib.request.urlopen(url, timeout=120) as r:
        data = r.read() if dest is None else None
        if dest is not None:
            h = hashlib.sha256()
            with open(dest + ".part", "wb") as f:
                while True:
                    chunk = r.read(1 << 22)
                    if not chunk: break
                    f.write(chunk); h.update(chunk)
            os.replace(dest + ".part", dest)
            return h.hexdigest()
        return data

current = json.load(open(path))["version"] if os.path.exists(path) else None
releases = json.loads(fetch("https://www.swift.org/api/v1/install/releases.json"))
by_name = {r["name"]: r for r in releases}
target = want or releases[-1]["name"]
if target not in by_name:
    sys.exit("swift.org has no release %s (newest is %s)" % (target, releases[-1]["name"]))

if check:
    newest = releases[-1]["name"]
    print("pinned %s, newest upstream %s" % (current, newest))
    sys.exit(0 if current == newest else 10)

offered = {p["name"]: p for p in by_name[target]["platforms"] if p.get("platform") == "Linux"}
for d, (jname, _) in BASES.items():
    p = offered.get(jname)
    if not p or any(a not in p["archs"] for a in ARCHES):
        sys.exit("Swift %s no longer offers %s for both architectures; choose another base in update-upstream.sh and build.sh" % (target, jname))

out = {"version": target, "released": by_name[target].get("date"), "tarballs": {}}
for d, (_, part) in BASES.items():
    out["tarballs"][d] = {}
    for a in ARCHES:
        dirn = d if a == "x86_64" else d + "-aarch64"
        suf = "" if a == "x86_64" else "-aarch64"
        url = "https://download.swift.org/swift-%s-release/%s/swift-%s-RELEASE/swift-%s-RELEASE-%s%s.tar.gz" % (target, dirn, target, target, part, suf)
        dest = os.path.join(cache, "swift-%s-%s-%s.tar.gz" % (target, d, a))
        if os.path.exists(dest):
            print("using cached %s %s" % (d, a), flush=True)
            h = hashlib.sha256()
            with open(dest, "rb") as f:
                for chunk in iter(lambda: f.read(1 << 22), b""): h.update(chunk)
            digest = h.hexdigest()
        else:
            print("fetching %s %s ..." % (d, a), flush=True)
            digest = fetch(url, dest)
        if verify:
            keys = os.path.join(cache, "swift-keys.asc")
            if not os.path.exists(keys): open(keys, "wb").write(fetch("https://www.swift.org/keys/all-keys.asc"))
            sig = dest + ".sig"; open(sig, "wb").write(fetch(url + ".sig"))
            home = tempfile.mkdtemp()
            subprocess.run(["gpg", "--homedir", home, "--batch", "--quiet", "--import", keys], check=True)
            r = subprocess.run(["gpg", "--homedir", home, "--batch", "--verify", sig, dest], capture_output=True, text=True)
            if r.returncode != 0: sys.exit("signature check failed for %s:\n%s" % (url, r.stderr))
            print("  signature ok", flush=True)
        out["tarballs"][d][a] = {"url": url, "sha256": digest}
json.dump(out, open(path, "w"), indent=2); open(path, "a").write("\n")
print("versions.json: %s -> %s" % (current, target))
PY
