import Darwin

/// The clock performance is measured with: nanoseconds of uptime, not counting sleep.
///
/// This is the `mach_absolute_time` domain, which is also that of `CACurrentMediaTime()`,
/// of `NSEvent.timestamp` and of a Metal drawable's `presentedTime` (those three in
/// seconds). Times taken on the reader thread, on the write queue and at presentation can
/// therefore be subtracted from one another directly.
public enum UptimeClock {
  public static func now() -> UInt64 {
    clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
  }

  /// A time in seconds from one of the clocks named above, in this clock's nanoseconds.
  public static func nanoseconds(fromSeconds seconds: Double) -> UInt64 {
    seconds <= 0 ? 0 : UInt64((seconds * 1_000_000_000).rounded())
  }
}
