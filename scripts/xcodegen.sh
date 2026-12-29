#!/bin/bash
# Makes the Xcode project on a CI Mac. Without an XcodeGen of its own the Mac gets the released one,
# checked: Homebrew has no build of it for Intel any more and takes 9 minutes to compile it.
set -euo pipefail
cd "$(dirname "$0")/.."
version=2.49.1
sum=85a9fc411a8d0c1679093b9cd56f6cc4d6b360758eb8a0819cc730e10730f63b
if ! command -v xcodegen > /dev/null; then
  to="${RUNNER_TEMP:-/tmp}/xcodegen-$version"
  mkdir -p "$to"
  if [ ! -x "$to/xcodegen/bin/xcodegen" ]; then
    curl -fsSL --retry 4 -o "$to/xcodegen.zip" \
      "https://github.com/yonaskolb/XcodeGen/releases/download/$version/xcodegen.zip"
    echo "$sum  $to/xcodegen.zip" | shasum -a 256 -c -
    unzip -qo "$to/xcodegen.zip" -d "$to"
  fi
  PATH="$to/xcodegen/bin:$PATH"
fi
xcodegen generate
