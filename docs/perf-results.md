# Performance results

What has been measured against the PERF requirements of `specs/SPEC.md`, and on what.
TEST-4 asks for PERF-1 to PERF-8 to be met and recorded with the hardware model and the
display's refresh rate before 1.0 is released.

## Machine

| | |
|---|---|
| Model | Mac16,11, Apple M4 Pro |
| Memory | 64 GB |
| macOS | 27.2.1 |
| Display | 5120 x 1440 at 60 Hz |
| Neovim | v0.12.6 (the pinned release) |
| Date | 2026-11-23 |

## Results

| Requirement | Limit | Result | How |
|---|---|---|---|
| PERF-1 Idle | 0 frames and under 50 ms of CPU in 10 s | **not yet measured** | Instruments trace of a release build |
| PERF-2 Key send | 1 ms at p95 | **not yet measured** | `KeySend` signpost |
| PERF-3 Flush to present | 2 refresh intervals at p99 | **not yet measured** | `FlushToPresent` signpost |
| PERF-4 End to end | 2 refresh intervals + 2 ms at p95 | **not yet measured** | `KeyToPresent` signpost |
| PERF-5 Decode | 4 ms at p95 | **met: 0.49 ms at p95** (median 0.46 ms, maximum 0.57 ms) | `make perf`: 12,000 cells of a 200 x 60 grid rewritten, release build |
| PERF-6 Sustained scrolling | PERF-3 holds; no key dropped or repeated | **not yet measured** | held `<C-e>` in the reference file |
| PERF-7 Window open | 400 ms at p95 over 20 runs | **not yet measured** | needs a signpost for the first frame that shows the file |
| PERF-8 Memory | 200 MB | **not yet measured** | `footprint` after scrolling the reference file |

## What the unmeasured ones are waiting for

PERF-5 is the only one with an automated measurement (`Tests/NvimUITests/PerfTests.swift`).
The others need work that has not been done, and decisions that are the owner's:

- **A release build driven for real.** The signposts (`KeySend`, `DecodeApply`,
  `FlushToPresent`, `KeyToPresent`) are in the app; what is missing is the harness of
  `specs/PLAN.md` Phase 12: recording a trace with `xctrace`, exporting the intervals, and
  computing the percentiles (`scripts/perf/`), plus the signpost for PERF-7.
- **Key events through AppKit.** PERF-2, PERF-4 and PERF-6 time real key-down events.
  The plan posts synthetic ones with `CGEvent`, which needs the Accessibility permission
  on the test machine and sends keys to whichever app is in front. That permission has
  to be granted by a person, and the run has to be watched.
- **Two displays.** PERF-3 and PERF-4 are stated in refresh intervals, and are to be
  measured on a 120 Hz built-in display as well as at 60 Hz. This machine has only a
  60 Hz display.

The reference file of the specification is written by `scripts/make-reference-file.sh`.
