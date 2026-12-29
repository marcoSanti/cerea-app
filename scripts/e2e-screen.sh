# Sourced by the CI steps that walk through the app, from the server's checkout: a 2x screen that
# stays awake, and the "browser" the app opens for sign-in ($RUNNER_TEMP/browser$2.sh).
#
#   source ../app/scripts/e2e-screen.sh SECONDS_AWAKE LOG_SUFFIX
#
# Leaves $out, $app, and $display and $awake to kill at the end.
out="$GITHUB_WORKSPACE/e2e"
app="$GITHUB_WORKSPACE/app/build/mac/Build/Products/Debug/Cerea.app"
mkdir -p "$out/pictures" "$out/logs"
clang -fobjc-arc -framework Foundation -framework CoreGraphics ../app/scripts/retina-display.m -o "$RUNNER_TEMP/retina" \
  && { "$RUNNER_TEMP/retina" > "$out/logs/display$2.log" 2>&1 & display=$!; sleep 6; }
sudo killall -9 iconservicesd iconservicesagent 2>/dev/null || true
clang -fobjc-arc -framework AppKit ../app/scripts/warm-icons.m -o "$RUNNER_TEMP/warm-icons" && "$RUNNER_TEMP/warm-icons" "$app" || true
# A screen that dozes off gives empty pictures.
caffeinate -d -i -u -t "$1" & awake=$!
printf '#!/bin/sh\ncd "%s" && CHROMIUM= CEREA_APP_NAME=Cerea exec "%s" drive.mjs "$1" allow >> "%s" 2>&1\n' \
  "$PWD" "$(which node)" "$out/logs/browser$2.log" > "$RUNNER_TEMP/browser$2.sh"
chmod +x "$RUNNER_TEMP/browser$2.sh"
export CHROMIUM=
