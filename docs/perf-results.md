# Performance results

What has been measured against the PERF requirements of `specs/SPEC.md`, and on what.
TEST-4 asks for PERF-1 to PERF-8 to be met and recorded with the hardware model and the
display's refresh rate before 1.0 is released.

**As measured here, PERF-3 and PERF-6 are not met, and PERF-4 is on its limit: under it
in three runs of four and over it in one.** The others are met. Why, and what can be
done, is below.

## Machine

| | |
|---|---|
| Model | Mac16,11, Apple M4 Pro |
| Memory | 64 GB |
| macOS | 27.2.1 (26B131) |
| Display | 5120 x 1440 at 60 Hz: a refresh interval of 16.67 ms |
| Neovim | v0.12.6 (the pinned release), started with `--clean` |
| Build | Release, 200 x 60 grid, Menlo 13 pt, multigrid on |
| Date | 2026-11-24 |

Not measured: a 120 Hz display, and macOS 15.

## Results

| Requirement | Limit | Result | Samples | Met |
|---|---|---|---|---|
| PERF-1 Idle: frames in 10 s | 0 | 0 | | yes |
| PERF-1 Idle: CPU time in 10 s | under 50 ms | 12.2 ms | | yes |
| PERF-2 Key send, p95 | 1 ms | 0.41 ms | 2,611 | yes |
| PERF-3 Flush to present, p99 | 33.33 ms (2 refresh intervals) | **47.48 ms** | 1,225 | **no** |
| PERF-4 Key to the frame showing it, p95 | 35.33 ms (2 intervals + 2 ms) | 35.20 ms | 1,000 | **not reliably**: in 3 runs of 4 |
| PERF-5 Decode, p95 | 4 ms | 0.49 ms | | yes |
| PERF-6 Sustained scrolling: flush to present, p99 | 33.33 ms | **48.61 ms** | 2,496 | **no** |
| PERF-6 Sustained scrolling: keys held / inputs sent / lines Neovim scrolled | all equal (KEY-10) | 1,333 / 1,333 / 1,333 | | yes |
| PERF-7 Window open, p95 of 20 | 400 ms | 121.6 ms | 20 | yes |
| PERF-8 Memory | 200 MB | 68.5 MB | | yes |

PERF-4 was 32.7, 35.9, 35.2 and 35.2 ms in four runs against a limit of 35.33 ms. The
table shows the last run. It is not to be counted as met until it is under the limit
every time.

## How it was measured

`make perf-run` (`scripts/perf/collect.sh`) builds the release app and starts it as a
measurement run (`App/NeoMac/Support/PerfRun.swift`), which drives itself and writes its
samples to `DerivedData/perf/Release/`; `scripts/perf/percentiles.py` judges them.
`make perf` measures PERF-5 separately.

- **Clock.** Everything is in uptime nanoseconds (`mach_absolute_time`), the clock of
  `CACurrentMediaTime()` and of a drawable's `presentedTime`. The run checks that the
  two agree (83 ns apart) and that 20 ms on one is 20 ms on the other (20.0003 ms).
- **Keys** are real key-down events put on the app's own event queue, so from AppKit
  onwards they take the path a key from the keyboard takes. They need no Accessibility
  permission and cannot reach another app. (The plan had synthetic events posted
  system-wide with `CGEvent`.)
- **PERF-2**: from the first statement of `keyDown` or `performKeyEquivalent` to the
  return of the `write()` that carries the `nvim_input`, on the write queue. 1,000
  characters, 100 Command chords through the key-equivalent path, and the scroll keys.
- **PERF-3**: from the return of the `read()` that completed a flush's notification, on
  the reader thread, to the `presentedTime` of the first frame showing that flush's
  state or a later one. Measured while typing.
- **PERF-4**: 1,000 characters typed in insert mode into an empty line, one every
  100 ms. Each is timed from its key-down to the `presentedTime` of the first frame in
  which the character is in its cell; a frame that only moved something else does not
  count. All 1,000 appeared where expected.
- **PERF-6**: `<C-e>` as a repeating key every 15 ms (the fastest Key Repeat setting)
  for 20 seconds in the reference file. Afterwards Neovim's top line was 1,334: every
  one of the 1,333 keys arrived exactly once.
- **PERF-7**: the `neomac` tool inside the app, run on the reference file 20 times with
  the app already running; from just before the tool is started to the `presentedTime`
  of the first frame whose top line is the file's first line.
- **PERF-8**: `<C-f>` from the first line of the reference file to the last, five
  seconds' wait, then the process's physical footprint (`phys_footprint`, the figure
  the `footprint` tool reports). The Neovim process is not included.
- **PERF-1**: no blinking cursor, no input; frames handed to the display and the
  process's CPU time over ten seconds.

A run stops, and says so, if its window stops being the key window of the active app
or is hidden: nothing measured of a window that is not on the screen means anything.

## Why PERF-3 and PERF-6 miss

The time from flush to screen has two parts, and the run records both.

| While typing | median | p90 | p99 |
|---|---|---|---|
| Flush read to drawing started | 0.6 ms | 1.7 ms | 18.0 ms |
| Drawing started to on screen | 26.6 ms | 31.0 ms | 34.9 ms |
| Flush read to on screen (PERF-3) | 28.1 ms | 32.0 ms | 47.5 ms |

1. **A frame reaches the screen on the second refresh after it is drawn.** From drawing
   to presentation took between 16.4 and 35.6 ms and never less than one whole refresh
   interval: a frame drawn during one interval is shown at the end of the next. This
   is the window server's compositing step, and it is outside the app. It means the
   best case for PERF-3 is between one and two refresh intervals, and the worst case
   of the best case is the limit itself with nothing to spare.
2. **A flush that arrives just after a frame was drawn waits for the next interval.**
   The layer shows one frame per refresh. About one flush in five while typing follows
   another within the same interval (Neovim sends the character, then the ruler); it
   is drawn up to 16.7 ms later, and reaches the screen up to 50 ms after it was read.
   Under sustained scrolling, with input faster than the display, most flushes are in
   this position: the median there is 43 ms.

Two things were tried and measured, and are not the answer:

- Presenting with the Core Animation transaction (`presentsWithTransaction`): slower.
  Drawing to presentation rose to a median of 41 ms.
- Drawing more than once per refresh interval: slower. The frames queue up behind one
  another; the p99 while scrolling rose to 74 ms.

One change was made as a result and is in the code: frames are drawn as soon as they
are wanted rather than at the display link's next callback. Before it, the median from
flush to screen was 43.8 ms and PERF-4 was at 49 ms; after it, 28.1 ms and 35 ms.

## What could still be done, and the decision it needs

- **Draw late in each refresh interval instead of at once.** If the one frame of an
  interval is drawn a few milliseconds before the interval ends, every flush of that
  interval is in it, and none waits for the next. That should bring the p99 of PERF-3
  and PERF-6 from about 48 ms to about two intervals plus the few milliseconds of
  margin, and take PERF-4 off its limit. It needs the app to track where in the
  refresh interval it is, and it is not built.
- **Even then PERF-3 as written is not met**: its limit is exactly the two intervals
  the window server takes in the worst case, with no allowance for the app's own time.
  PERF-4, which allows two intervals plus 2 ms, has the same shape and is on its limit
  for the same reason.

So the limit of PERF-3 (and with it PERF-6) is for the project's owner to settle: for
example two refresh intervals plus a few milliseconds with late drawing, or three
intervals as things are. `specs/PLAN.md` says a change to a performance limit is to be
agreed before anything is built around it.
