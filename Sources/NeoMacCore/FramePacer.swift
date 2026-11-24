/// Decides when to draw a frame that has been asked for (SPEC.md PERF-3, PERF-6).
///
/// The display shows one frame per refresh, and a frame takes a fixed route to it: one
/// drawn before a certain point in a refresh interval is on the screen two refreshes
/// later, and one drawn after that point a refresh later still. So within one interval
/// it does not matter to what a frame shows first how early it was drawn, only that it
/// was drawn before that point; but it matters a great deal to what arrives *after* it
/// was drawn, which has to wait for the next interval's frame.
///
/// The pacer therefore draws late: `margin` before the next refresh, so that everything
/// that arrives during the interval is in its one frame. To do that it has to know where
/// the refreshes fall, which it learns from the times frames were actually shown. When
/// it does not know (nothing shown lately, or a display whose rate varies), it draws at
/// once, no more than one frame per refresh interval.
///
/// All times are in seconds on one clock, the display's.
public struct FramePacer: Sendable, Equatable {
  /// The time between two refreshes. Refined from the times frames are shown.
  public private(set) var period: Double
  /// How long before a refresh the frame for it is drawn: the time drawing and handing
  /// over take, with something to spare.
  public var margin: Double
  /// How long after a frame was last shown the refreshes are still taken to fall where
  /// that frame says. Beyond it the estimate may have drifted.
  public var validity: Double
  /// False for a display that changes its refresh rate as it goes: its next refresh
  /// cannot be predicted from the last.
  public var isSteady: Bool
  /// A moment at which the display refreshed: the last time a frame was shown.
  public private(set) var anchor: Double?
  /// The longest a recent frame took to draw, fading as shorter ones follow.
  public private(set) var recentDrawCost = 0.0
  /// Until when frames are drawn at once because one drawn late missed its refresh.
  public private(set) var pausedUntil = 0.0

  public init(
    period: Double, margin: Double = FramePacer.minimumMargin, validity: Double = 0.5,
    isSteady: Bool = true
  ) {
    self.period = period
    self.margin = margin
    self.validity = validity
    self.isSteady = isSteady
  }

  /// A frame was shown at `time`: a refresh happened then.
  /// - Parameter refresh: the refresh the frame was drawn ahead of, when it was paced. A
  ///   frame is expected one refresh after that. One shown later still did not get
  ///   there in time, which costs it a whole refresh: drawing late is only worth doing
  ///   while frames make it. So after a late one the pacer stops predicting for a
  ///   while and frames are drawn at once, which is never as good at best and never as
  ///   bad at worst. Measured (docs/perf-results.md): about one frame in 500 is late
  ///   when the machine is quiet; under load, or with frames that take several
  ///   milliseconds to draw one after another, most are.
  public mutating func shown(at time: Double, aimedAt refresh: Double? = nil) {
    if let refresh, time > refresh + 1.5 * period {
      pausedUntil = max(pausedUntil, time + Self.pauseAfterLateFrame)
    }
    if let anchor, time > anchor, time - anchor < 0.25 {
      // Two refreshes a known number of intervals apart measure the interval.
      let intervals = ((time - anchor) / period).rounded()
      if intervals >= 1 {
        let measured = (time - anchor) / intervals
        if abs(measured - period) / period < 0.02 {
          period += (measured - period) * 0.1
        }
      }
    }
    if anchor.map({ time > $0 }) ?? true { anchor = time }
  }

  /// Forgets where the refreshes fall: the window moved to another display.
  public mutating func reset(period: Double, isSteady: Bool) {
    self.period = period
    self.isSteady = isSteady
    anchor = nil
    pausedUntil = 0
  }

  /// Whether the refreshes can be predicted at `now`.
  public func knowsRefreshes(at now: Double) -> Bool {
    guard isSteady, let anchor, now >= pausedUntil else { return false }
    return now >= anchor && now - anchor <= validity
  }

  /// The next refresh after `now`, if the refreshes can be predicted.
  public func nextRefresh(after now: Double) -> Double? {
    guard knowsRefreshes(at: now), let anchor else { return nil }
    return anchor + ((now - anchor) / period).rounded(.up) * period
  }

  /// When to draw a frame asked for at `now`, and which refresh it is drawn ahead of.
  public struct Decision: Sendable, Equatable {
    /// When to draw. A time not after `now` means at once.
    public var time: Double
    /// The refresh the frame is drawn just ahead of; nil when refreshes are not known
    /// and the frame is simply drawn at once.
    public var refresh: Double?

    public init(time: Double, refresh: Double?) {
      self.time = time
      self.refresh = refresh
    }
  }

  /// Decides when to draw a frame asked for at `now`.
  /// - Parameters:
  ///   - lastDraw: when the last frame was drawn.
  ///   - lastRefresh: the refresh the last frame was drawn ahead of, when it was paced.
  public func decide(now: Double, lastDraw: Double, lastRefresh: Double?) -> Decision {
    guard var refresh = nextRefresh(after: now), let anchor else {
      // Refreshes unknown: at once, but never two frames in one interval.
      return Decision(time: max(now, lastDraw + period), refresh: nil)
    }
    // Never more than half an interval ahead, however long drawing has been taking: on
    // a fast display the margin's cap could otherwise be longer than the interval.
    let margin = min(margin, period / 2)
    // Too late to be ready for this refresh: the next one.
    if refresh - margin < now { refresh += period }
    // One frame per refresh. The last frame's is the one it was drawn ahead of or, for
    // a frame drawn at once, the first it could have been ready for.
    let used =
      lastRefresh
      ?? anchor + ((lastDraw + Self.minimumMargin - anchor) / period).rounded(.up) * period
    if refresh < used + period / 2 { refresh = used + period }
    return Decision(time: refresh - margin, refresh: refresh)
  }

  /// Sets the margin from how long drawing has been taking: a frame has to be finished,
  /// not just begun, before the display stops taking frames for a refresh. The margin
  /// follows the longest recent draw at once and comes back down slowly.
  /// - Parameter duration: how long the frame just drawn took, from the start of drawing
  ///   to its being handed over.
  public mutating func drew(taking duration: Double) {
    recentDrawCost = max(duration, recentDrawCost * 0.95)
    margin = min(max(Self.minimumMargin, recentDrawCost + Self.safety), Self.maximumMargin)
  }

  /// The least margin: the hand-over itself, and the timer's own lateness.
  public static let minimumMargin = 0.0012
  /// The most: beyond this, drawing late costs more than it saves.
  public static let maximumMargin = 0.008
  /// What is allowed on top of the time drawing takes. Measured: with this, typed
  /// characters were shown at the refresh after the one they were drawn ahead of all
  /// but twice in 1,100, in each of two runs.
  public static let safety = 0.0005
  /// How long frames are drawn at once after one drawn late missed its refresh.
  public static let pauseAfterLateFrame = 2.0
}
