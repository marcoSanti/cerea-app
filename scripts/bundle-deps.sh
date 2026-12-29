#!/bin/bash
# What the Mac app carries besides its own code, for one processor (docs/packaging.md):
#
#   scripts/bundle-deps.sh arm64|x86_64 OUT
#
#   OUT/Helpers/galopin    built from the Cerea commit in scripts/cerea-pin
#   OUT/Resources/node     the Node.js that commit's desktop app pins, checked by SHA-256
#   OUT/Resources/engine-pins.json  the goose and Vibe versions that galopin installs
#   OUT/Resources/licenses
#
# Runs on macOS and Linux; needs git, curl, jq and Go 1.24 or newer. scripts/embed-deps.sh puts OUT
# into Cerea.app. Downloads and Go's caches stay in $CEREA_DEPS_CACHE. CEREA_REPO may name a local
# clone that already has the pinned commit. A pin older than the Cerea this app needs stops the build,
# unless CEREA_PIN_OLD=1.
set -euo pipefail

die() { echo "bundle-deps: $*" >&2; exit 1; }

[ $# -eq 2 ] || die "usage: bundle-deps.sh arm64|x86_64 OUT"
case $1 in
  arm64) goarch=arm64 nodearch=arm64 ;;
  x86_64) goarch=amd64 nodearch=x64 ;;
  *) die "unknown processor $1" ;;
esac
arch=$1
for tool in git curl jq go tar; do command -v "$tool" >/dev/null || die "$tool is needed"; done

scripts=$(cd -P "$(dirname "$0")" && pwd)
pin=$(tr -d '[:space:]' <"$scripts/cerea-pin")
[[ $pin =~ ^[0-9a-f]{40}$ ]] || die "scripts/cerea-pin does not hold a full commit id"
repo=${CEREA_REPO:-https://github.com/paoloviviani/Cerea}

mkdir -p "$2"
out=$(cd -P "$2" && pwd)
cache=${CEREA_DEPS_CACHE:-${TMPDIR:-/tmp}/cerea-deps}
mkdir -p "$cache/downloads"
cache=$(cd -P "$cache" && pwd)

sha256() { if command -v shasum >/dev/null; then shasum -a 256 "$1"; else sha256sum "$1"; fi | cut -d' ' -f1; }

# The pinned commit of Cerea, fetched afresh: its files say which versions go in.
src=$(mktemp -d "${TMPDIR:-/tmp}/cerea-source.XXXXXX")
trap 'rm -rf "$src"' EXIT
git -C "$src" init --quiet
git -C "$src" fetch --quiet --depth 1 "$repo" "$pin" || die "could not fetch $pin from $repo"
git -C "$src" -c advice.detachedHead=false checkout --quiet FETCH_HEAD
[ "$(git -C "$src" rev-parse HEAD)" = "$pin" ] || die "fetched something other than the pinned commit"

# galopin, as Cerea releases it (desktop/scripts/build-galopin.mjs): static, trimmed, and its version
# the Cerea version, so the computer is not shown as outdated.
version=$(jq -r .version "$src/package.json")
[[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "no X.Y.Z version in Cerea's package.json"
# This app's choices for Vibe follow the galopin of 0.102.0 (docs/this-computer.md): an older one
# refuses --no-vibe-search and lists a Mistral plan's models only with the free models too. One before
# 0.105.0 does not know the code that confirms this Mac, and would hand it on to what it starts.
need=0.105.0
if [ "$(printf '%s\n' "$need" "$version" | sort -V | head -n 1)" != "$need" ]; then
  [ "${CEREA_PIN_OLD:-}" = 1 ] ||
    die "scripts/cerea-pin holds Cerea $version, and the app needs $need or newer: move the pin (CEREA_PIN_OLD=1 builds anyway)"
  echo "bundle-deps: warning: Cerea $version is older than $need, taken because CEREA_PIN_OLD=1" >&2
elif [ "${CEREA_PIN_OLD:-}" = 1 ]; then
  die "Cerea $version is new enough: take CEREA_PIN_OLD out, so that an older one is refused again"
fi
rm -rf "$out/Helpers" "$out/Resources"
mkdir -p "$out/Helpers" "$out/Resources/licenses"
(cd "$src/agent" && CGO_ENABLED=0 GOOS=darwin GOARCH=$goarch \
  GOMODCACHE="$cache/gomod" GOCACHE="$cache/gocache" \
  go build -modcacherw -trimpath -ldflags="-s -w -X main.agentVersion=$version" -o "$out/Helpers/galopin" .)

# Node: the version and checksum of Cerea's desktop app at the same commit.
node_version=$(jq -r .version "$src/desktop/node-pins.json")
node_sha=$(jq -r ".sha256[\"darwin-$nodearch\"]" "$src/desktop/node-pins.json")
[[ $node_version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && $node_sha =~ ^[0-9a-f]{64}$ ]] || die "no Node pin for darwin-$nodearch"
name="node-v$node_version-darwin-$nodearch.tar.gz"
tarball="$cache/downloads/$name"
if [ ! -f "$tarball" ] || [ "$(sha256 "$tarball")" != "$node_sha" ]; then
  rm -f "$tarball"
  curl --fail --silent --show-error --location --proto '=https' --max-time 600 --retry 2 -o "$tarball.part" \
    "https://nodejs.org/dist/v$node_version/$name" || die "could not download $name"
  got=$(sha256 "$tarball.part")
  [ "$got" = "$node_sha" ] || { rm -f "$tarball.part"; die "checksum mismatch for $name: $got"; }
  mv "$tarball.part" "$tarball"
fi
node="$out/Resources/node"
mkdir -p "$node"
tar -xzf "$tarball" -C "$node" --strip-components=1
# Trimmed as Cerea's desktop app trims it: npm and npx need none of these. bin/node is left as
# nodejs.org signed it, so nothing here may rewrite it.
for p in include share CHANGELOG.md README.md lib/node_modules/corepack bin/corepack; do rm -rf "${node:?}/$p"; done
# What the app checks its copy of Node against (CereaCore's StableCopy).
printf '%s\n%s\n' "$(sha256 "$node/bin/node")" "$node_version" >"$node/.node-sha256"

# The goose and Vibe this galopin installs: the app offers an update only for another version.
jq -n --arg goose "$(tr -d '[:space:]' <"$src/agent/packaging/goose-version")" \
  --arg vibe "$(tr -d '[:space:]' <"$src/agent/packaging/vibe-version")" \
  --arg lock "$(sha256 "$src/agent/packaging/vibe-requirements.txt")" \
  '{goose: $goose, vibe: $vibe, vibeLock: $lock}' >"$out/Resources/engine-pins.json"

licenses="$out/Resources/licenses"
cp "$src/LICENSE" "$licenses/galopin-LICENSE.txt"
cp "$src/NOTICE" "$licenses/galopin-NOTICE.txt"
cp "$src/agent/THIRD_PARTY_LICENSES" "$licenses/galopin-THIRD_PARTY_LICENSES.txt"
cp "$node/LICENSE" "$licenses/node-LICENSE.txt"

echo "bundle-deps: galopin $version ($pin), $(du -h "$out/Helpers/galopin" | cut -f1); Node $node_version, $(du -sh "$node" | cut -f1); $arch"
