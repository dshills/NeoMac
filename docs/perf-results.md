# Performance results

What has been measured against the PERF requirements of `specs/SPEC.md`, and on what.
TEST-4 asks for PERF-1 to PERF-8 to be met and recorded with the hardware model and the
display's refresh rate before 1.0 is released.

**As measured here, PERF-3 and PERF-6 are not met, and PERF-4 is on its limit: under it
in eleven full runs of fourteen and over it in three, by at most 0.6 ms.** The others are met. Why, and what can be done, is below.

## Machine

| | |
|---|---|
| Model | Mac16,11, Apple M4 Pro |
| Memory | 64 GB |
| macOS | 27.2.1 (26B131) |
| Display | 5120 x 1440 at 60 Hz: a refresh interval of 16.67 ms |
| Neovim | v0.12.6 (the pinned release when these were measured; it is now v0.12.7), started with `--clean` |
| Build | Release, 200 x 60 grid, Menlo 13 pt, multigrid on |
| Date | 2026-11-24 and 2026-11-25 |

Not measured: a 120 Hz display, and macOS 15.

## Results

| Requirement | Limit | Result | Samples | Met |
|---|---|---|---|---|
| PERF-1 Idle: frames in 10 s | 0 | 0 | | yes |
| PERF-1 Idle: CPU time in 10 s | under 50 ms | 7.7 ms | | yes |
| PERF-2 Key send, p95 | 1 ms | 0.23 ms | 2,611 | yes |
| PERF-3 Flush to present, p99 | 33.33 ms (2 refresh intervals) | **48.10 ms** | 1,225 | **no** |
| PERF-4 Key to the frame showing it, p95 | 35.33 ms (2 intervals + 2 ms) | 32.70 ms | 1,000 | **not reliably**: in 11 runs of 14 |
| PERF-5 Decode, p95 | 4 ms | 0.49 ms | | yes |
| PERF-6 Sustained scrolling: flush to present, p99 | 33.33 ms | **48.66 ms** | 2,596 | **no** |
| PERF-6 Sustained scrolling: keys held / inputs sent / lines Neovim scrolled | all equal (KEY-10) | 1,333 / 1,333 / 1,333 | | yes |
| PERF-7 Window open, p95 of 20 | 400 ms | 99.7 ms | 20 | yes |
| PERF-8 Memory | 200 MB | 76.5 MB | | yes |

The table is the last full run, made on 2026-11-25 with the app as it now is (the rows
a scroll moves are kept, see below). The sections that follow are in the order things
were found out, and each gives its own figures.

PERF-4 was 32.7, 35.9, 35.2 and 35.2 ms in the first four runs against a limit of
35.33 ms. It is not to be counted as met until it is under the limit every time; why
it falls either side is in "PERF-4 again" below.

### Three more runs, with nothing else running

The four runs above were made between other work. Later the same day the machine was
left alone and the run was made three more times, one after another. The figures are
the same from run to run, and the same as before:

| | Run 1 | Run 2 | Run 3 |
|---|---|---|---|
| PERF-1 Idle: frames / CPU time in 10 s | 0 / 13.2 ms | 0 / 12.2 ms | 0 / 13.7 ms |
| PERF-2 Key send, p95 | 0.35 ms | 0.38 ms | 0.37 ms |
| PERF-3 Flush to present, p99 (median) | 47.67 ms (28.3) | 47.59 ms (28.1) | 47.42 ms (27.9) |
| PERF-4 Key to the frame showing it, p95 | 35.31 ms | 35.15 ms | 35.17 ms |
| PERF-6 Scrolling: flush to present, p99 (median) | 48.53 ms (44.2) | 48.50 ms (44.3) | 48.46 ms (44.5) |
| PERF-6 Keys held / inputs sent / lines scrolled | 1,333 / 1,333 / 1,333 | 1,333 / 1,333 / 1,333 | 1,333 / 1,333 / 1,333 |
| PERF-7 Window open, p95 of 20 | 121.3 ms | 119.8 ms | 114.7 ms |
| PERF-8 Memory | 74.5 MB | 72.2 MB | 72.4 MB |

So what the first table says does not come from the machine having been busy: PERF-3
and PERF-6 are a refresh interval over their limit every time, and PERF-4 sits 0.02 to
0.18 ms under its own.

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

## Drawing late in the interval: tried, and left switched off

The obvious remedy for the second cause is to draw each interval's one frame as late
as possible, just ahead of the refresh, so that everything arriving in the interval is
in it and nothing waits for the next. It is built (`FramePacer` in `NeoMacCore`: it
learns where the refreshes fall from the times frames were shown, and draws a margin
before the next one, the margin following how long recent frames took to draw) and it
was measured over some twenty runs. It is **off by default**; `NEOMAC_DRAW_LATE=1` in
the environment turns it on.

In the first runs made when the machine had been idle for a minute, it did what was
hoped for typing:

| | Drawn at once | Drawn late |
|---|---|---|
| PERF-3 typing: flush to screen, p99 | 47.5 ms | 34.8 ms |
| PERF-4 key to the frame showing it, p95 | 35.2 ms | 35.0 ms |
| PERF-6 scrolling: flush to screen, p99 | 48.6 ms | 48.6 ms |

The prediction of the refreshes was exact (the error was under 10 microseconds), the
timer fired within 0.1 ms of the chosen moment, and 99.8% of typed characters were
shown at the refresh after the one they were drawn ahead of.

It is not on by default for two reasons.

- **A frame that misses costs a whole refresh, and how often frames miss was not under
  control.** In three runs most or many frames missed, for no reason visible in the
  app's own figures: the same margin that gave 0.2% misses in one run gave 4%, 41% or
  100% in others. In those runs typing was worse than drawing at once is: PERF-3
  between 48 and 64 ms, PERF-4 between 37 and 55 ms. The runs were made whenever the
  machine had been idle for a minute, with whatever else was on the screen, so what
  differed between them is not known; it is the window server's side of the hand-over.
- **It did nothing for scrolling.** With a frame drawn for every refresh, frames were
  shown a refresh late whatever the margin, up to 6 ms. A scroll frame takes about
  3 ms from start to hand-over in the app (3.7 ms at the 95th percentile), against
  0.9 ms for a typed character, and a margin has to cover that. Where the 3 ms go is
  in "Where a scroll frame's time goes" below. Three further things were
  tried for scrolling and measured: a margin based on when the GPU finished the frame
  (typing got worse, scrolling no better); leaving one refresh without a frame after
  a late one, to let frames catch up (they were late again within a few frames); and
  falling back to drawing at once for two seconds after a late frame (that version,
  measured once, in a run where frames were often late, was at 55 ms for PERF-3 and
  49 ms for PERF-4).

Later, with the machine left alone and nothing else running, three runs were made with
drawing late switched on, straight after the three runs of drawing at once shown
further up. It was worse than drawing at once in all three:

| | Drawn at once (3 runs) | Drawn late (3 runs) |
|---|---|---|
| PERF-3 typing: flush to screen, p99 | 47.4 to 47.7 ms | 48.4 to 50.5 ms |
| PERF-4 key to the frame showing it, p95 | 35.2 to 35.3 ms | 37.2 to 37.5 ms |
| PERF-6 scrolling: flush to screen, p99 | 48.5 ms | 48.6 to 48.8 ms |

In each of them a third to a half of the typed frames that were drawn late missed the
refresh they were drawn for (50 of about 100 to 150), and drawing late was suspended
about fifty times in the 25 seconds of typing; while scrolling, nearly every frame
drawn late missed (36 to 40 of about 45). So a quiet machine is not what made the
early runs good, and what did is still not known.

So drawing at once stays: its figures are the same from run to run, and its worst case
is the one in the table above. Drawing late is there to be tried again when the cause
of the missed refreshes is understood, for which the run records, for every paced
frame, which refresh it was drawn for and which one it was shown at.

## Where a scroll frame's time goes

An earlier version of this page guessed that a scroll frame's 3 to 4 ms in the app,
against 0.6 ms for the same frame drawn without a window, were spent waiting for the
layer to give up a drawable. That was wrong, and so was the 0.6 ms as a figure for the
app. Measured since:

| Per scroll frame in the app (3 runs, about 1,010 frames each) | Median | p95 |
|---|---|---|
| Waiting for a drawable | 0.12 ms | 0.16 ms |
| Drawing, from start to hand-over (includes the wait) | 2.95 to 3.06 ms | 3.6 to 3.8 ms |
| Flush read to drawing started | 9.8 to 10.1 ms | 19.8 ms |
| Drawing started to on screen | 27.9 to 28.1 ms | 37.0 to 37.6 ms |

The wait for a drawable is nothing. The time is the drawing itself, and it is the same
work as in the windowless benchmark: what differs is that the benchmark drew its
frames back to back. `Tests/NeoMacRenderTests/ScrollPerfTests.swift` now also draws
them 1/60 s apart with the thread asleep in between, as the app does:

| The same scroll frame, release build, no window | Median | p95 |
|---|---|---|
| Frames back to back | 0.6 to 0.8 ms | 0.7 to 1.0 ms |
| A frame every 1/60 s, asleep in between | 2.9 ms | 4.2 ms |
| A frame every 1/60 s, busy in between | 0.6 ms | 0.7 ms |

After a pause the processor runs the same code four to five times slower; keeping the
thread busy through the pause, which no app should do, brings the speed back. Raising
or lowering the thread's quality of service changed nothing, and a pause of 1/120 s
costs as much as one of 1/60 s. Of the 2.9 ms, 2.4 ms is building the rows (59 of them:
every row that moved is built again), 0.35 ms is making the frame's buffer and encoder,
and the rest is under 0.2 ms. A typed character's frame, which builds one or two rows,
takes 0.9 ms in the app.

### Since then: the rows a scroll moves are kept (2026-11-25)

A row that a scroll moves whole now keeps its quads, so a scroll frame builds only the
rows that came into view: two in the benchmark (the new last line and the ruler)
instead of 59. How it is done is decision D21 in `specs/PLAN.md`. The same benchmark,
release build, no window:

| The same scroll frame | Before: median (p95) | After: median (p95) |
|---|---|---|
| Frames back to back, animation off | 0.68 ms (0.86) | 0.12 ms (0.14 to 0.22) |
| Frames back to back, animation on | 0.76 ms (0.98) | 0.18 to 0.21 ms (0.22 to 0.29) |
| A frame every 1/60 s, asleep in between, animation on | 2.92 ms (4.26) | 1.10 to 1.34 ms (1.89 to 2.42) |
| A frame every 1/60 s, asleep in between, animation off | not measured | 0.82 ms (1.67) |

In the running app, three measurement runs after the change against the three before
it (same machine, left alone both times):

| Sustained scrolling in the app | Before | After |
|---|---|---|
| Drawing a scroll frame, median (p95) | 2.95 to 3.06 ms (3.6 to 3.8) | 1.47 to 1.49 ms (1.72 to 1.75) |
| Frames shown in the 20 s of scrolling | 1,008 to 1,014 | 1,098 to 1,100 |
| Flush read to drawing started, median | 9.8 to 10.1 ms | 9.2 to 9.3 ms |
| Drawing started to on screen, median (p95) | 27.9 to 28.1 ms (37.0 to 37.6) | 26.3 to 27.0 ms (34.8 to 35.1) |
| PERF-6 flush to present, median | 44.2 to 44.5 ms | 31.1 to 31.2 ms |
| PERF-6 flush to present, p99 | 48.5 ms | 48.3 to 48.4 ms |

So the scroll frame costs half what it did, about nine in a hundred more frames reach
the screen, and the typical scrolled line is on screen 13 ms sooner. **PERF-6 is still
not met**: its p99 is set by the two refresh intervals after drawing and did not move.
Nothing else changed beyond its usual spread: PERF-3 47.4 to 47.5 ms, PERF-7 117 to
119 ms, PERF-8 73 to 75 MB, PERF-1 and PERF-2 met. PERF-4 was 34.68, 35.44 and
35.44 ms against 35.33 ms, so over its limit in two of these three runs by 0.11 ms,
where the three runs before were under it by 0.02 to 0.18 ms; a typed character's
frame builds the same one or two rows as before and was drawn slightly faster (0.83
against 0.92 ms), so this is taken to be the same figure sitting on its limit. All
told PERF-4 had then been under the limit in seven runs of ten.

What is left in a paced scroll frame is mostly what any frame costs after a pause
(putting the frame's quads together, its buffer and encoder), plus the scroll
animation, which draws the scrolled region a second time and builds the one or two
rows that have just gone out of view on each of its frames.

## Three more ways to the screen, tried and rejected (2026-11-25)

Each was measured with partial runs (typing and scrolling only), and the one that
looked good with six full runs, alternating with the present behaviour, and then on a
screen with something else moving on it (`scripts/perf/moving-window.swift`). None is
in the app.

**The system's display link for Metal layers (`CAMetalDisplayLink`).** It hands out
each frame's drawable and says when the frame will be shown. Asked for a latency of
2, 1 and 0.5 frames, it called back 49.8 ms (three refresh intervals) before the
presentation every time, and every frame was shown exactly then: flush to screen was
60 ms at the median and 67 ms at p99 while typing, 63 and 65 ms while scrolling.
Apple's documentation says as much: only 1.0 and 2.0 are accepted, and "the final
latency may be bigger if the system needs more time, such as for windowed modes on
macOS". Drawing at once is 20 ms better.

**Not keeping to the display's sync (`displaySyncEnabled = false`).** The layer then
passes each frame to the window server at once instead of holding it for the next
refresh.

| Still screen | In step (as now) | Out of step, every frame | Out of step, frames on their own only |
|---|---|---|---|
| Typing: key to screen, median | 26.9 to 27.2 ms | 24.3 ms (in an earlier batch, where in step gave 27.7 to 28.1 ms) | 22.4 to 22.7 ms |
| Typing: drawing to screen, median / p95 / longest | 26.5 / 31.7 / 35 ms | 22.3 / 30.7 / 47.5 ms | 22.0 to 22.3 / 31.2 to 31.5 / 44.6 to 48.3 ms |
| Typing frames more than 36 ms from drawing to screen | 0 of 1,125 | not counted | 5 to 16 of 1,125 |
| PERF-3 typing: flush to screen, p99 | 48.1 to 48.5 ms | 47.5 to 47.8 ms | 48.0 to 48.5 ms |
| PERF-4 key to the frame showing it, p95 | 32.70 ms | 32.56 ms | 32.54 to 32.62 ms |
| PERF-6 scrolling: flush to screen, p99 | 48.6 ms | **63.6 to 63.9 ms** | 48.6 ms |
| PERF-7 window open, p95 of 20 | 103 to 105 ms | not measured | 118 to 124 ms |

Out of step, a typed character is on screen 4.5 ms sooner on average; frames that
follow one another every refresh do worse, so the third column kept those in step
(a frame counted as following when the one before was drawn within 2.5 intervals, or
an animation was running). On a still screen that column is a gain for typing and a
small loss for opening a window. **On a screen with another window animating it is not
dependable:** in one of two runs every frame, in step or not, took a refresh and a
half longer (key to screen 43 ms at the median, scrolling 48 ms at the median and
65 ms at p99), and in the other scrolling's p99 was 62 ms; keeping every frame in
step gave 27 ms and 48 ms in both runs, the same as on a still screen. An editor is
rarely alone on the screen, so every frame stays in step.

Also measured out of step: with no wait between frames (more than one frame per
refresh interval) they queue, as they do in step: scrolling's p99 was 112 ms, and
95 ms with a 4 ms wait. One frame per refresh interval stays.

**Drawing late (`NEOMAC_DRAW_LATE`) with frames out of step.** Out of step, a frame
drawn a fixed 4, 6 or 8 ms before a refresh was shown 20.53, 22.53 and 24.53 ms later
at the median and within 0.07 ms of that at p95, and 0 to 2 typing frames in about
1,050 were late, where in step a third to a half were: the hand-over that was not
dependable is the layer's wait for the refresh. But it did not pay: every typed frame
now waits for its moment, so the median from flush to screen went from 23 to 30 ms
and PERF-4 from 32.6 to between 37.5 and 41.4 ms, for a p99 of 37.4 ms at best; with
the margin following the drawing time PERF-3's p99 was 48.2 ms. While scrolling a
fifth of the frames were a refresh late and PERF-6's p99 was 50 to 65 ms. And it
would inherit the trouble with a busy screen.

What these say about the limit itself: the window server puts a frame on the screen
at the first refresh that begins, usually, some 12 to 16 ms after it gets the frame
(17 ms and more when the layer keeps step), and shows one frame of a window per refresh. A flush
that arrives just after a frame has gone out therefore waits up to one interval to be
drawn and up to two more to be seen: the 48 ms of PERF-3 and PERF-6. Nothing tried
here or before moves that in a window without making something else worse.

**PERF-4 again.** In the six full runs of this comparison it was 32.54 to 32.70 ms,
against 34.7 to 35.9 ms in most earlier runs. Nothing in the app accounts for it; the
figure has a step in it. Nine typed characters in ten are on screen within 32.6 ms in
every run, and the next few in a hundred take 2 to 3 ms longer, so the 95th percentile
falls on one side of that step or the other. It has now been under its limit in ten
full runs of thirteen.

## What could still be done, and the decision it needs

- **Find out why late-drawn frames sometimes miss their refresh**, and what a frame
  that takes several milliseconds needs in order not to. If that can be made
  dependable, drawing late brings the p99 of PERF-3 to about 35 ms, as measured.
- **Build fewer rows in a scroll frame: done** (see "Since then" above). It does not
  bring PERF-6 inside its limit, which is set by the two refresh intervals after
  drawing; it is processor time saved on every scroll frame, and it matters more at
  120 Hz, where 3 ms was over a third of the interval. In the app it halved the cost
  of a scroll frame and took 13 ms off the median time from flush to screen.
- **Even then PERF-3 as written is not met**: its limit is exactly the two intervals
  the window server takes in the worst case, with no allowance for the app's own time.
  The best figure measured by any means was 34.8 ms against 33.33 ms.
  PERF-4, which allows two intervals plus 2 ms, has the same shape and is on its limit
  for the same reason.

So the limit of PERF-3 (and with it PERF-6) is for the project's owner to settle: for
example three refresh intervals as things are, or two plus a few milliseconds if late
drawing can be made dependable. `specs/PLAN.md` says a change to a performance limit is to be
agreed before anything is built around it.
