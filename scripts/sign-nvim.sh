#!/bin/bash
# Signs every Mach-O file under a Neovim directory with the hardened runtime
# (SPEC.md BUND-2). Executables also get the Neovim entitlements, which let LuaJIT
# run and let Neovim load libraries signed by someone else, such as tree-sitter
# parsers the user compiles.
#
# Usage: scripts/sign-nvim.sh <nvim directory>
#   SIGN_IDENTITY   the signing identity; "-" (the default) signs ad hoc
#   NVIM_ENTITLEMENTS  the entitlements file; defaults to the one in the repository
set -euo pipefail

if [ $# -ne 1 ] || [ ! -d "$1" ]; then
  echo "usage: $0 <nvim directory>" >&2
  exit 64
fi
DIRECTORY="$1"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
IDENTITY="${SIGN_IDENTITY:--}"
ENTITLEMENTS="${NVIM_ENTITLEMENTS:-$ROOT/App/NeoMac/Resources/Nvim.entitlements}"

# A secure timestamp needs a real identity and the network; ad hoc signing has neither.
if [ "$IDENTITY" = "-" ]; then
  TIMESTAMP="--timestamp=none"
else
  TIMESTAMP="--timestamp"
fi

count=0
while IFS= read -r -d '' file; do
  # Only Mach-O files can be signed this way; scripts and data are covered by the
  # app bundle's own seal.
  if ! file -b "$file" | grep -q "Mach-O"; then
    continue
  fi
  if file -b "$file" | grep -q "executable"; then
    codesign --force --sign "$IDENTITY" --options runtime $TIMESTAMP \
      --entitlements "$ENTITLEMENTS" "$file"
  else
    codesign --force --sign "$IDENTITY" --options runtime $TIMESTAMP "$file"
  fi
  count=$((count + 1))
done < <(find "$DIRECTORY" -type f \( -perm -u+x -o -name '*.so' -o -name '*.dylib' \) -print0)

if [ "$count" -eq 0 ]; then
  echo "error: no Mach-O files found under $DIRECTORY" >&2
  exit 1
fi
echo "Signed $count Mach-O files under $DIRECTORY with identity '$IDENTITY'."
