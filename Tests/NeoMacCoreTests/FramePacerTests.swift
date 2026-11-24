import NeoMacCore
import Testing

// When frames are drawn (SPEC.md PERF-3, PERF-6). Times are in seconds; the display in
// these tests refreshes every 10 ms, at 1.000, 1.010, 1.020 and so on.

private func pacer(margin: Double = 0.002) -> FramePacer {
  var pacer = FramePacer(period: 0.010, margin: margin)
  pacer.shown(at: 1.000)
  return pacer
}

private func close(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 1e-9 }

/// The decision as (draw time, refresh aimed at) in whole microseconds, for comparing.
private func decision(
  _ pacer: FramePacer, now: Double, lastDraw: Double = 0.5, lastRefresh: Double? = nil
) -> [Int?] {
  let made = pacer.decide(now: now, lastDraw: lastDraw, lastRefresh: lastRefresh)
  return [Int((made.time * 1e6).rounded()), made.refresh.map { Int(($0 * 1e6).rounded()) }]
}

@Test func withoutKnowingTheRefreshesAFrameIsDrawnAtOnceButOnePerInterval() {
  let pacer = FramePacer(period: 0.010, margin: 0.002)
  #expect(!pacer.knowsRefreshes(at: 5))
  // Nothing drawn lately: now.
  #expect(decision(pacer, now: 5.000, lastDraw: 4.000) == [5_000_000, nil])
  // One drawn 3 ms ago: when its interval is over.
  #expect(decision(pacer, now: 5.003, lastDraw: 5.000) == [5_010_000, nil])
}

@Test func knowingTheRefreshesAFrameIsDrawnJustBeforeTheNextOne() {
  let pacer = pacer()
  #expect(pacer.knowsRefreshes(at: 1.001))
  #expect(close(pacer.nextRefresh(after: 1.001) ?? 0, 1.010))
  // Asked for early or late in the interval, it is drawn at the same moment: 2 ms
  // before the refresh at 1.010, so everything that arrives until then is in it.
  #expect(decision(pacer, now: 1.001) == [1_008_000, 1_010_000])
  #expect(decision(pacer, now: 1.0079) == [1_008_000, 1_010_000])
  // Several intervals on, the same holds from the same anchor.
  #expect(decision(pacer, now: 1.0432) == [1_048_000, 1_050_000])
}

@Test func askedForTooLateForOneRefreshTheFrameIsDrawnForTheNext() {
  let pacer = pacer()
  // 1 ms before the refresh, inside the margin.
  #expect(decision(pacer, now: 1.009) == [1_018_000, 1_020_000])
  // Exactly at the draw time is still in time.
  #expect(decision(pacer, now: 1.008) == [1_008_000, 1_010_000])
}

@Test func oneFrameIsDrawnPerRefresh() {
  let pacer = pacer()
  // The frame drawn ahead of the refresh at 1.010 has that one; whatever is asked for
  // after it, however soon, gets the next.
  #expect(
    decision(pacer, now: 1.0083, lastDraw: 1.008, lastRefresh: 1.010) == [1_018_000, 1_020_000])
  #expect(
    decision(pacer, now: 1.0120, lastDraw: 1.008, lastRefresh: 1.010) == [1_018_000, 1_020_000])
  // Still so if that frame was somehow drawn early in its interval.
  #expect(
    decision(pacer, now: 1.004, lastDraw: 1.003, lastRefresh: 1.010) == [1_018_000, 1_020_000])
  // A frame drawn at once, before the refreshes were known, took the first refresh it
  // could be ready for: drawn at 1.003, that is 1.010.
  #expect(decision(pacer, now: 1.004, lastDraw: 1.003) == [1_018_000, 1_020_000])
  // Drawn at once too late for 1.010, it took 1.020, which is the one after that.
  #expect(decision(pacer, now: 1.0095, lastDraw: 1.0093) == [1_028_000, 1_030_000])
  // A frame from long ago has no bearing.
  #expect(
    decision(pacer, now: 1.204, lastDraw: 1.008, lastRefresh: 1.010) == [1_208_000, 1_210_000])
}

@Test func aMarginThatChangesBetweenFramesSkipsNoRefresh() {
  // The frame for 1.010 was drawn with a 2 ms margin. The margin then grows to 4 ms
  // because frames have become heavier: the next frame is for 1.020 all the same,
  // drawn 4 ms before it.
  var pacer = pacer()
  pacer.margin = 0.004
  #expect(
    decision(pacer, now: 1.0085, lastDraw: 1.008, lastRefresh: 1.010) == [1_016_000, 1_020_000])
  // And when it shrinks again, the same.
  pacer.margin = 0.001
  #expect(
    decision(pacer, now: 1.0165, lastDraw: 1.016, lastRefresh: 1.020) == [1_029_000, 1_030_000])
}

@Test func theMarginFollowsHowLongFramesTakeToDraw() {
  var pacer = FramePacer(period: 0.010)
  #expect(pacer.margin == FramePacer.minimumMargin)
  // Light frames: the least margin.
  pacer.drew(taking: 0.0002)
  #expect(pacer.margin == FramePacer.minimumMargin)
  // A heavy one: its time and the allowance, at once.
  pacer.drew(taking: 0.004)
  #expect(close(pacer.margin, 0.004 + FramePacer.safety))
  // Light frames again: back down, but slowly.
  pacer.drew(taking: 0.0002)
  #expect(pacer.margin < 0.0045 && pacer.margin > 0.0042)
  for _ in 0..<200 { pacer.drew(taking: 0.0002) }
  #expect(pacer.margin == FramePacer.minimumMargin)
  // A stall does not push the margin past its cap.
  pacer.drew(taking: 0.5)
  #expect(pacer.margin == FramePacer.maximumMargin)
}

@Test func afterAFrameMissesItsRefreshFramesAreDrawnAtOnceForAWhile() {
  var pacer = FramePacer(period: 0.010, margin: 0.002)
  pacer.shown(at: 2.000)
  // On time: drawn ahead of 2.010, shown at 2.020. Drawing late goes on.
  pacer.shown(at: 2.020, aimedAt: 2.010)
  #expect(pacer.knowsRefreshes(at: 2.021))
  #expect(
    decision(pacer, now: 2.021, lastDraw: 2.018, lastRefresh: 2.020) == [2_028_000, 2_030_000])

  // Late: drawn ahead of 2.030, shown at 2.050 instead of 2.040.
  pacer.shown(at: 2.050, aimedAt: 2.030)
  #expect(!pacer.knowsRefreshes(at: 2.051))
  // For the next two seconds a frame is drawn as soon as it is asked for, one per
  // refresh interval, as when the refreshes are not known.
  #expect(decision(pacer, now: 2.051, lastDraw: 2.028, lastRefresh: 2.030) == [2_051_000, nil])
  #expect(decision(pacer, now: 2.055, lastDraw: 2.051) == [2_061_000, nil])
  // Frames shown meanwhile keep the refreshes known for when it resumes.
  pacer.shown(at: 4.040)
  #expect(!pacer.knowsRefreshes(at: 4.045))
  #expect(pacer.knowsRefreshes(at: 4.051))
  #expect(decision(pacer, now: 4.051, lastDraw: 4.030) == [4_058_000, 4_060_000])
  // A frame drawn at once has no refresh it was meant for, and is never counted late.
  var other = FramePacer(period: 0.010, margin: 0.002)
  other.shown(at: 5.000)
  other.shown(at: 5.100)
  #expect(other.knowsRefreshes(at: 5.101))
  // Moving to another display starts afresh.
  pacer.shown(at: 4.090, aimedAt: 4.060)
  pacer.reset(period: 0.010, isSteady: true)
  #expect(pacer.pausedUntil == 0)
}

@Test func theMarginIsNeverMoreThanHalfAnInterval() {
  // A display that refreshes every 4 ms, and frames that have been taking 7 ms.
  var pacer = FramePacer(period: 0.004)
  pacer.shown(at: 1.000)
  pacer.drew(taking: 0.007)
  #expect(pacer.margin > 0.004)
  // The frame is drawn 2 ms ahead of a refresh, not at a time already past.
  #expect(decision(pacer, now: 1.0005) == [1_002_000, 1_004_000])
}

@Test func whatWasLearntGoesStaleAndIsLearntAgain() {
  var pacer = pacer()
  #expect(pacer.knowsRefreshes(at: 1.5))
  // More than half a second after the last frame shown, the refreshes are not trusted.
  #expect(!pacer.knowsRefreshes(at: 1.501))
  #expect(decision(pacer, now: 2.0, lastDraw: 1.0) == [2_000_000, nil])
  pacer.shown(at: 2.016)
  #expect(decision(pacer, now: 2.017, lastDraw: 1.0) == [2_024_000, 2_026_000])
  // A time from before the anchor says nothing.
  #expect(!pacer.knowsRefreshes(at: 2.0))
  // An older frame reported late does not move the anchor back.
  pacer.shown(at: 2.006)
  #expect(pacer.anchor == 2.016)
}

@Test func theRefreshIntervalIsRefinedFromTheFramesShown() {
  // Thought to be 10 ms, really 10.05 ms.
  var pacer = FramePacer(period: 0.010, margin: 0.002)
  var time = 1.0
  for _ in 0..<100 {
    pacer.shown(at: time)
    time += 0.01005
  }
  #expect(abs(pacer.period - 0.01005) < 0.000_002)
  // Frames several intervals apart measure it as well.
  var sparse = FramePacer(period: 0.010, margin: 0.002)
  time = 1.0
  for _ in 0..<100 {
    sparse.shown(at: time)
    time += 3 * 0.01005
  }
  #expect(abs(sparse.period - 0.01005) < 0.000_002)
  // A gap that fits no whole number of intervals near the expected one is not used.
  var odd = FramePacer(period: 0.010, margin: 0.002)
  odd.shown(at: 1.0)
  odd.shown(at: 1.0155)
  #expect(odd.period == 0.010)
  #expect(odd.anchor == 1.0155)
}

@Test func aDisplayWhoseRateVariesIsNeverPredicted() {
  var pacer = FramePacer(period: 0.010, margin: 0.002, isSteady: false)
  pacer.shown(at: 1.000)
  #expect(!pacer.knowsRefreshes(at: 1.001))
  #expect(decision(pacer, now: 1.001) == [1_001_000, nil])
  // Moving to another display forgets what was learnt.
  var moved = FramePacer(period: 0.010, margin: 0.002)
  moved.shown(at: 1.000)
  moved.reset(period: 0.008, isSteady: true)
  #expect(moved.anchor == nil && moved.period == 0.008)
  #expect(decision(moved, now: 1.001) == [1_001_000, nil])
}
