#!/bin/bash
# Builds the Mac app to run on this CI Mac, unsigned, into build/mac; the arguments are more build
# settings for xcodebuild. Prints only the errors.
set -euo pipefail
cd "$(dirname "$0")/.."
scripts/xcodegen.sh
log="${RUNNER_TEMP:-/tmp}/build.log"
if ! xcodebuild -project CereaPad.xcodeproj -scheme CereaMac -destination 'platform=macOS' \
    -derivedDataPath build/mac CODE_SIGNING_ALLOWED=NO "$@" build > "$log" 2>&1; then
  grep -E 'error:|BUILD FAILED' "$log" | sed "s|$PWD/||" | awk '!seen[$0]++' | head -80
  exit 1
fi
