#!/bin/bash
# Measures the performance requirements (SPEC.md PERF-1 to PERF-8, apart from PERF-5,
# which `make perf` measures) on this machine, and says which are met.
#
# It builds the app, starts it as a measurement run (App/NeoMac/Support/PerfRun.swift),
# and passes what the run wrote to scripts/perf/percentiles.py. The run takes about four
# minutes, during which the NeoMac window must stay in front: it types into itself, with
# key events on its own queue. If the window loses the keyboard the run says so and its
# numbers are not used.
#
# The run never meets your own setup: Neovim is started with --clean, the login shell is
# not run, and the settings and the command-line socket are the run's own.
#
# Usage: scripts/perf/collect.sh [Release|Debug]
#   Release is the default and the only configuration the limits are meant for.
# Output: DerivedData/perf/<configuration>/samples.csv, info.txt and report.md
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"
CONFIG="${1:-Release}"
case "$CONFIG" in
  Release | Debug) ;;
  *) echo "usage: $0 [Release|Debug]" >&2; exit 64 ;;
esac
OUT="$ROOT/DerivedData/perf/$CONFIG"
APP="$ROOT/DerivedData/Build/Products/$CONFIG/NeoMac.app"

make app CONFIG="$CONFIG" > /dev/null
[ -x "$APP/Contents/MacOS/NeoMac" ] || { echo "error: no app at $APP" >&2; exit 1; }

rm -rf "$OUT"
mkdir -p "$OUT"
scripts/make-reference-file.sh "$OUT/reference.txt" > /dev/null

echo "Measuring; keep the NeoMac window in front until it closes (about four minutes)."
# Through Launch Services, as a user starts it: an app started straight from a shell is
# not made the active app, its window is not in front, and its frames do not reach the
# screen. -n: a copy of its own even if NeoMac is running; -W: wait for it to finish.
# NEOMAC_PERF_ONLY and NEOMAC_PERF_MARGIN_MS, when set, are for trying things out: a run
# of only some scenarios, or with a fixed draw margin, is not a measurement to record.
# NEOMAC_DRAW_LATE=1 measures the app with late drawing on (see docs/perf-results.md).
open -n -W --env "NEOMAC_PERF=$OUT" --env "NEOMAC_PERF_ONLY=${NEOMAC_PERF_ONLY:-}" \
  --env "NEOMAC_PERF_MARGIN_MS=${NEOMAC_PERF_MARGIN_MS:-}" \
  --env "NEOMAC_DRAW_LATE=${NEOMAC_DRAW_LATE:-}" "$APP"
[ -f "$OUT/samples.csv" ] || { echo "error: the run wrote no samples" >&2; exit 1; }
if grep -q '^error: ' "$OUT/info.txt"; then
  grep '^error: ' "$OUT/info.txt" >&2
  exit 1
fi

scripts/perf/percentiles.py "$OUT" | tee "$OUT/report.md"
exit "${PIPESTATUS[0]}"
