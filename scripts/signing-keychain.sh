#!/bin/bash
# The signing certificate, from the secret made by scripts/make-signing-key.sh, in a keychain of its
# own for one CI job. macOS only.
#
#   scripts/signing-keychain.sh add DIR     reads CEREA_SIGNING, prints the lines for $GITHUB_ENV
#   scripts/signing-keychain.sh remove DIR
#
# Nothing secret is printed.
set -euo pipefail
umask 077

die() { echo "signing-keychain: $*" >&2; exit 1; }

[ $# -eq 2 ] || die "usage: signing-keychain.sh add|remove DIR"
dir=$2 keychain="$2/cerea-signing.keychain-db"

case $1 in
  add)
    [ -n "${CEREA_SIGNING:-}" ] || die "CEREA_SIGNING is empty"
    mkdir -p "$dir"
    trap 'rm -f "$dir/key.p12"' EXIT
    # The first line is the password of the PKCS#12 file, the rest is the file in base64.
    p12_password=${CEREA_SIGNING%%$'\n'*}
    p12_password=${p12_password%$'\r'}
    printf '%s\n' "$CEREA_SIGNING" | tail -n +2 | tr -d ' \r\n' | /usr/bin/base64 -D >"$dir/key.p12"
    case $p12_password in *[!0-9a-f]* | "") die "CEREA_SIGNING is not what make-signing-key.sh makes" ;; esac
    password=$(/usr/bin/openssl rand -hex 24)
    # On standard input, so that no password shows in the process list.
    /usr/bin/security -i >/dev/null <<COMMANDS
create-keychain -p "$password" "$keychain"
set-keychain-settings "$keychain"
unlock-keychain -p "$password" "$keychain"
import "$dir/key.p12" -k "$keychain" -P "$p12_password" -T /usr/bin/codesign
set-key-partition-list -S apple-tool:,apple: -s -k "$password" "$keychain"
COMMANDS
    # codesign finds the key only in a keychain of the search list.
    others=()
    while IFS= read -r line; do [ -n "$line" ] && others+=("$line"); done \
      < <(/usr/bin/security list-keychains -d user | sed -e 's/^[[:space:]]*"//' -e 's/"[[:space:]]*$//')
    /usr/bin/security list-keychains -d user -s ${others[@]+"${others[@]}"} "$keychain"
    identity=$(/usr/bin/security find-certificate -Z -c "Cerea app signing" "$keychain" | awk '/^SHA-1 hash:/ {print $3; exit}')
    [ -n "$identity" ] || die "the certificate was not found in the keychain"
    # `security -i` does not report what failed inside it, and without the key's permission codesign
    # would wait for a dialog nobody sees: sign something now, with a time limit.
    cp /usr/bin/true "$dir/probe"
    /usr/bin/codesign --force --timestamp=none --sign "$identity" --keychain "$keychain" "$dir/probe" >&2 &
    probe=$!
    for _ in $(seq 60); do kill -0 "$probe" 2>/dev/null || break; sleep 0.5; done
    if kill -0 "$probe" 2>/dev/null; then kill "$probe"; die "signing waits for a permission"; fi
    wait "$probe" || die "signing with the certificate failed"
    rm -f "$dir/probe"
    echo "CEREA_SIGN_IDENTITY=$identity"
    echo "CEREA_SIGN_KEYCHAIN=$keychain"
    ;;
  remove)
    if [ -f "$keychain" ]; then /usr/bin/security delete-keychain "$keychain"; fi
    ;;
  *) die "usage: signing-keychain.sh add|remove DIR" ;;
esac
