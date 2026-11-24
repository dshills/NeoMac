#!/bin/bash
# Writes the reference file of SPEC.md section 3: 10,000 lines, where line n is n as a
# 6-digit zero-padded number, one space, and 73 "x" characters (80 characters a line,
# 810,000 bytes with the newlines). Used by the performance measurements (PERF-6 to
# PERF-8).
#
# Usage: scripts/make-reference-file.sh [path]   (default: DerivedData/reference.txt)
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="${1:-$ROOT/DerivedData/reference.txt}"
mkdir -p "$(dirname "$OUT")"
awk 'BEGIN {
  tail = sprintf("%73s", ""); gsub(/ /, "x", tail)
  for (n = 1; n <= 10000; n++) printf "%06d %s\n", n, tail
}' > "$OUT"

BYTES="$(wc -c < "$OUT" | tr -d ' ')"
LINES="$(wc -l < "$OUT" | tr -d ' ')"
if [ "$BYTES" != "810000" ] || [ "$LINES" != "10000" ]; then
  echo "error: wrote $LINES lines and $BYTES bytes; expected 10000 and 810000" >&2
  exit 1
fi
echo "$OUT"
