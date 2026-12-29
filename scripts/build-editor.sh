#!/bin/sh
# Builds the document editor's page (Editor/) into Mac/Resources/Editor, which is committed: building
# the app needs no Node. Run it after changing Editor/ and commit both.
# To take a newer editor from the web interface, first copy its files again:
#   scripts/build-editor.sh --from /path/to/cerea
set -eu
cd "$(dirname "$0")/../Editor"
if [ "${1:-}" = "--from" ]; then
  from="$2"
  for file in markdownEditor.ts picturePlace.ts markdownEditorTheme.css latexLanguage.ts documentFiles.ts mermaid/config.ts mermaid/render.ts; do
    cp "$from/src/lib/utils/$file" "web/$file"
  done
  git -C "$from" rev-parse HEAD > web/CEREA_COMMIT
  echo "Check that the versions in Editor/package.json are still Cerea's."
fi
npm ci --ignore-scripts --no-audit --no-fund
node build.mjs
