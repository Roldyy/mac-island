#!/bin/bash
# Installs the built app and leaves a single copy on this Mac.
# Refuses to replace a team-signed app with an unsigned (ad hoc) build: macOS would drop every permission
# already granted (Screen Recording, Accessibility...). ALLOW_UNSIGNED=1 overrides.
set -euo pipefail
cd "$(dirname "$0")/.."

SRC="${SRC:-build/Mac Island.app}"
DEST="${DEST:-/Applications/Mac Island.app}"
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

team() { codesign -dv "$1" 2>&1 | sed -n 's/^TeamIdentifier=//p' | grep -v '^not set$' || true; }

[ -d "$SRC" ] || { echo "error: $SRC is missing (make bundle)" >&2; exit 1; }
if [ -d "$DEST" ] && [ -n "$(team "$DEST")" ] && [ "$(team "$SRC")" != "$(team "$DEST")" ] && [ "${ALLOW_UNSIGNED:-}" != 1 ]; then
  echo "error: the installed app is signed by team $(team "$DEST"), this build is not. Nothing was changed." >&2
  echo "       Build on a Mac that has the Developer ID, or run: ALLOW_UNSIGNED=1 make install" >&2
  exit 1
fi

[ -n "${SKIP_QUIT:-}" ] || { pkill -x MacIsland || true; }
rm -rf "$DEST"
ditto "$SRC" "$DEST"
"$LSREGISTER" -u "$PWD/$SRC" 2>/dev/null || true
rm -rf "$SRC"
echo "installed $DEST"
