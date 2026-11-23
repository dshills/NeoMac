/// Why decoding stopped.
public enum MsgPackError: Error, Equatable, Sendable {
  /// The bytes are not MessagePack (the reserved type byte `0xc1`).
  case invalid
  /// A value of another type was found where a specific type was read.
  case unexpectedType(expected: String)
  /// A reader over a fixed byte array ran past its end.
  case truncated
  /// A limit in SPEC.md RPC-8 was exceeded. The payload is the limit's name from that table.
  case limitExceeded(String)
}

/// The names SPEC.md RPC-8 gives the limits the decoder enforces.
public enum MsgPackLimitName {
  public static let nestingDepth = "nesting depth"
  public static let stringSize = "string size"
  public static let messageSize = "message size"
}

/// Limits on received data (SPEC.md RPC-8). Tests inject smaller values.
public struct MsgPackLimits: Sendable, Equatable {
  /// Levels of nested arrays and maps in one message.
  public var maxNestingDepth: Int
  /// Bytes in one string, binary or extension payload.
  public var maxStringBytes: Int
  /// Bytes in one complete top-level value (one RPC message).
  public var maxMessageBytes: Int
  /// The most elements an array or map header may cause to be reserved up front.
  public var maxPreallocatedElements: Int

  public init(
    maxNestingDepth: Int = 64,
    maxStringBytes: Int = 64 * 1024 * 1024,
    maxMessageBytes: Int = 256 * 1024 * 1024,
    maxPreallocatedElements: Int = 4096
  ) {
    self.maxNestingDepth = maxNestingDepth
    self.maxStringBytes = maxStringBytes
    self.maxMessageBytes = maxMessageBytes
    self.maxPreallocatedElements = maxPreallocatedElements
  }

  public static let standard = MsgPackLimits()
}
