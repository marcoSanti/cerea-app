#!/bin/sh
# Creates the Xcode project. project.local.yml (your signing team and bundle id, git-ignored) is
# used when it exists.
set -e
cd "$(dirname "$0")"
command -v xcodegen >/dev/null || { echo "XcodeGen is needed: brew install xcodegen" >&2; exit 1; }
if [ -f project.local.yml ]; then
  export CEREA_LOCAL=YES
else
  export CEREA_LOCAL=NO
  echo "No project.local.yml: generating without a signing team (see project.local.yml.example)."
fi
xcodegen generate
echo "Done. Open CereaPad.xcodeproj."
