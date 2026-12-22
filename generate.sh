#!/bin/sh
# Creates the Xcode project. On first run it makes project.local.yml (your signing team and
# bundle id, git-ignored) from the example and stops so you can fill it in.
set -e
cd "$(dirname "$0")"
command -v xcodegen >/dev/null || { echo "XcodeGen is needed: brew install xcodegen" >&2; exit 1; }
if [ ! -f project.local.yml ]; then
  cp project.local.yml.example project.local.yml
  echo "Created project.local.yml. Put your Apple team id (and a bundle id of your own) in it, then run ./generate.sh again."
  exit 0
fi
xcodegen generate
echo "Done. Open CereaPad.xcodeproj."
