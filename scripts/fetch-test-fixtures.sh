#!/bin/bash
# Downloads source used only by tests into Vendor/fixtures (git-ignored).
#
# tree-sitter-json: the grammar scripts/verify-bundled-nvim.sh compiles to check that
# the bundled Neovim can load a parser built on this machine (SPEC.md BUND-2). It is
# MIT licensed; its LICENSE is kept beside it. Neovim does not bundle a JSON parser,
# so a successful load cannot come from a built-in one, and the grammar is a single C
# file with no external scanner.
set -euo pipefail

TS_JSON_TAG="v0.24.8"
TS_JSON_SHA256="acf6e8362457e819ed8b613f2ad9a0e1b621a77556c296f3abea58f7880a9213"
TS_JSON_URL="https://github.com/tree-sitter/tree-sitter-json/archive/refs/tags/${TS_JSON_TAG}.tar.gz"

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DEST="$ROOT/Vendor/fixtures/tree-sitter-json"
STAMP="$DEST/.neomac-fetched"

if [ -f "$STAMP" ] && [ "$(cat "$STAMP")" = "$TS_JSON_TAG $TS_JSON_SHA256" ]; then
  echo "tree-sitter-json $TS_JSON_TAG is already in Vendor/fixtures."
  exit 0
fi

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

echo "Downloading tree-sitter-json $TS_JSON_TAG..."
curl --fail --location --silent --show-error --output "$WORK/source.tar.gz" "$TS_JSON_URL"
ACTUAL="$(shasum -a 256 "$WORK/source.tar.gz" | cut -d' ' -f1)"
if [ "$ACTUAL" != "$TS_JSON_SHA256" ]; then
  echo "error: checksum mismatch for tree-sitter-json $TS_JSON_TAG" >&2
  echo "  expected $TS_JSON_SHA256" >&2
  echo "  actual   $ACTUAL" >&2
  exit 1
fi

mkdir -p "$WORK/unpacked"
tar -xzf "$WORK/source.tar.gz" -C "$WORK/unpacked" --strip-components=1
for needed in src/parser.c src/tree_sitter/parser.h LICENSE; do
  if [ ! -f "$WORK/unpacked/$needed" ]; then
    echo "error: $needed is missing from the archive" >&2
    exit 1
  fi
done

rm -rf "$DEST"
mkdir -p "$DEST"
cp -R "$WORK/unpacked/src" "$WORK/unpacked/LICENSE" "$DEST/"
echo "$TS_JSON_TAG $TS_JSON_SHA256" > "$STAMP"
echo "tree-sitter-json $TS_JSON_TAG is in Vendor/fixtures/tree-sitter-json."
