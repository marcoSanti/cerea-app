#!/bin/bash
# Puts what scripts/bundle-deps.sh made into a built Cerea.app, signs it from the inside out and
# checks the result. macOS only. Signed ad hoc, or with the identity CEREA_SIGN_IDENTITY (the SHA-1
# of a certificate in the keychain CEREA_SIGN_KEYCHAIN, see scripts/signing-keychain.sh).
#
#   scripts/embed-deps.sh APP DEPS [--hardened]
#
# --hardened: the Hardened Runtime for the app, as it is shipped.
set -euo pipefail

die() { echo "embed-deps: $*" >&2; exit 1; }

[ $# -ge 2 ] || die "usage: embed-deps.sh APP DEPS [--hardened]"
app=$1 deps=$2
runtime=()
sign=(--force --timestamp=none --sign "${CEREA_SIGN_IDENTITY:--}")
if [ -n "${CEREA_SIGN_IDENTITY:-}" ]; then sign+=(--keychain "${CEREA_SIGN_KEYCHAIN:?}"); fi
case ${3:-} in
  --hardened) runtime=(--options runtime) ;;
  "") ;;
  *) die "unknown option $3" ;;
esac
[ -f "$app/Contents/Info.plist" ] || die "$app is not an app"
[ -x "$deps/Helpers/galopin" ] && [ -x "$deps/Resources/node/bin/node" ] || die "$deps is not from bundle-deps.sh"

# Where the app looks for them: Contents/Helpers/galopin, Contents/Resources/node and, beside it, engine-pins.json.
mkdir -p "$app/Contents/Helpers" "$app/Contents/Resources"
rm -rf "$app/Contents/Resources/node" "$app/Contents/Resources/licenses"
cp "$deps/Helpers/galopin" "$app/Contents/Helpers/galopin"
chmod 755 "$app/Contents/Helpers/galopin"
cp -R "$deps/Resources/node" "$deps/Resources/licenses" "$deps/Resources/engine-pins.json" "$app/Contents/Resources/"

galopin="$app/Contents/Helpers/galopin"
node="$app/Contents/Resources/node"
identifier=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Contents/Info.plist")

# Inside out, never --deep. Node is not signed again: it keeps the signature of the Node.js
# Foundation, which already has the Hardened Runtime and the JIT entitlements it needs.
# A debug build has libraries of its own beside the program.
find "$app/Contents/MacOS" -type f -name '*.dylib' -exec codesign "${sign[@]}" {} \;
codesign "${sign[@]}" --identifier "$identifier.galopin" "$galopin"
codesign --verify --strict "$node/bin/node" || die "Node's own signature no longer verifies"
# The app keeps the rights its build gave it, such as reading the location.
codesign "${sign[@]}" --preserve-metadata=entitlements ${runtime[@]+"${runtime[@]}"} "$app"

codesign --verify --strict "$galopin"
# macOS remembers permissions by this requirement: with our certificate it stays the same in every build.
requirement=$(codesign --display --requirements - "$app" 2>/dev/null | grep 'designated' || true)
echo "$requirement"
if [ -n "${CEREA_SIGN_IDENTITY:-}" ]; then
  case $requirement in *certificate*) ;; *) echo "embed-deps: the signature is not tied to the certificate" >&2; exit 1 ;; esac
fi
codesign --verify --strict "$app" || die "the signature of the app does not verify"

archs=$(lipo -archs "$app/Contents/MacOS/Cerea")
for binary in "$galopin" "$node/bin/node"; do
  [ "$(lipo -archs "$binary")" = "$archs" ] || die "$binary is not $archs, as the app is"
done

# Both run, when they are for this Mac's processor. npm and npx are scripts that find node on PATH.
if [ "$archs" = "$(uname -m)" ]; then
  echo "galopin $("$galopin" version)"
  echo "node $("$node/bin/node" --version)"
  echo "npm $(PATH="$node/bin:$PATH" "$node/bin/npm" --version)"
  echo "npx $(PATH="$node/bin:$PATH" "$node/bin/npx" --version)"
  # V8 compiles: without the JIT entitlement Node dies here.
  "$node/bin/node" -e 'let n=0; for (let i=0;i<1e7;i++) n+=i; if (!n) process.exit(1)'
fi

du -sh "$galopin" "$node"
du -sh "$app"
echo "embed-deps: $app ($archs) has galopin and Node, and its signature verifies"
