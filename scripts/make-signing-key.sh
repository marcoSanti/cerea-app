#!/bin/bash
# Makes the certificate the app's builds are signed with, once, on the owner's computer (macOS).
#
#   bash make-signing-key.sh
#
# It writes one file, ~/cerea-signing-key.txt, readable by you only, and copies it for pasting into
# the repository secret CEREA_SIGNING. The key itself is never printed. Whoever has the file can
# sign an app that macOS takes for ours: keep it in a password manager and delete it.
set -euo pipefail
umask 077

OPENSSL=/usr/bin/openssl
OUT="$HOME/cerea-signing-key.txt"
PAGE="https://github.com/paoloviviani/cerea-app/settings/secrets/actions/new"

if [ -e "$OUT" ]; then echo "$OUT is already there. Move it away to make a new key." >&2; exit 1; fi
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

cat >"$tmp/openssl.cnf" <<'CNF'
[req]
distinguished_name = dn
prompt = no
x509_extensions = ext
[dn]
CN = Cerea app signing
[ext]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
CNF
"$OPENSSL" rand -hex 24 >"$tmp/password"
# Ten years: builds after a new certificate make macOS ask for the app's permissions once more.
"$OPENSSL" req -x509 -newkey rsa:3072 -nodes -days 3650 -config "$tmp/openssl.cnf" \
  -keyout "$tmp/key.pem" -out "$tmp/cert.pem" 2>"$tmp/log" || { cat "$tmp/log" >&2; exit 1; }
# macOS reads only the old PKCS#12 encryption; OpenSSL 3 needs asking for it.
legacy=""
case "$("$OPENSSL" version)" in "OpenSSL 3"*) legacy="-legacy" ;; esac
# shellcheck disable=SC2086
"$OPENSSL" pkcs12 -export $legacy -name "Cerea app signing" -inkey "$tmp/key.pem" -in "$tmp/cert.pem" \
  -out "$tmp/key.p12" -passout "file:$tmp/password"
{ cat "$tmp/password"; "$OPENSSL" base64 -in "$tmp/key.p12"; } >"$OUT"

echo "The signing key is in $OUT."
if command -v pbcopy >/dev/null; then pbcopy <"$OUT"; echo "It is also copied."; fi
echo
echo "1. On the page that opens, enter the name CEREA_SIGNING, paste into Secret, and press Add secret."
echo "2. Keep a copy of the file in your password manager, then delete the file."
echo "3. Copy something else, so that the key does not stay on the clipboard."
if command -v open >/dev/null; then open "$PAGE"; else echo "The page: $PAGE"; fi
