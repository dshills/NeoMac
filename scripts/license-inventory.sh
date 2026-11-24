#!/bin/bash
# Checks that a license text is bundled for Neovim and for every third-party component
# built into the pinned Neovim release (SPEC.md LIC-1).
#
# The components are those listed in cmake.deps/deps.txt in the Neovim source at the
# pinned tag, read from GitHub. A component with no file under the Licenses directory
# is an error, and so is a license file that is empty.
#
# Usage: scripts/license-inventory.sh [Licenses directory]
#   The directory defaults to the one in the source tree; scripts/release.sh passes
#   the one inside the built app.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
LICENSES="${1:-$ROOT/App/NeoMac/Resources/Licenses}"
NVIM_VERSION="$(sed -n 's/^NVIM_VERSION="\(.*\)"$/\1/p' "$ROOT/scripts/fetch-nvim.sh")"
[ -n "$NVIM_VERSION" ] || { echo "error: no NVIM_VERSION in scripts/fetch-nvim.sh" >&2; exit 1; }
[ -d "$LICENSES" ] || { echo "error: no directory $LICENSES" >&2; exit 1; }

# Not part of the macOS release binary. Keep in step with scripts/collect-licenses.sh,
# which says why for each.
EXCLUDED="WIN32YANK_X86_64 WASMTIME UNCRUSTIFY"

DEPS="$(curl --fail --location --silent --show-error --retry 2 \
  "https://raw.githubusercontent.com/neovim/neovim/$NVIM_VERSION/cmake.deps/deps.txt")"

MISSING=0
check() {  # check FILE WHAT
  if [ ! -s "$LICENSES/$1" ]; then
    echo "MISSING: $1 ($2)" >&2
    MISSING=$((MISSING + 1))
  fi
}

check "neovim.txt" "Neovim $NVIM_VERSION"
COUNT=1
for NAME in $(echo "$DEPS" | sed -n 's/^\([A-Z0-9_]*\)_URL .*/\1/p'); do
  case " $EXCLUDED " in *" $NAME "*) continue ;; esac
  check "$(echo "$NAME" | tr 'A-Z_' 'a-z-').txt" "$NAME in deps.txt"
  COUNT=$((COUNT + 1))
done

# The texts must be the ones collected for this Neovim, not an earlier one's.
if ! grep -q "Neovim $NVIM_VERSION " "$LICENSES/MANIFEST.txt" 2>/dev/null; then
  echo "MISSING: MANIFEST.txt for Neovim $NVIM_VERSION; run scripts/collect-licenses.sh" >&2
  MISSING=$((MISSING + 1))
fi

# Sparkle is bundled once updates are (PLAN.md Phase 11).
if [ -d "$LICENSES/../../Frameworks/Sparkle.framework" ]; then
  check "sparkle.txt" "Sparkle.framework is in the app"
  COUNT=$((COUNT + 1))
fi

if [ "$MISSING" -gt 0 ]; then
  echo "license inventory: $MISSING of $COUNT license texts are missing from $LICENSES" >&2
  exit 1
fi
echo "license inventory: all $COUNT license texts are present for Neovim $NVIM_VERSION."
