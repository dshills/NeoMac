import Foundation

/// The framing of messages on the CLI socket (SPEC.md CLI-10): a 4-byte big-endian
/// unsigned length, then that many bytes.
public enum CLIFrame {
  /// The largest payload accepted (CLI-12).
  public static let maxLength = 16_777_216

  /// A payload with its length in front.
  public static func encode(_ payload: Data) -> Data {
    var frame = Data(capacity: payload.count + 4)
    let length = UInt32(payload.count)
    frame.append(UInt8(truncatingIfNeeded: length >> 24))
    frame.append(UInt8(truncatingIfNeeded: length >> 16))
    frame.append(UInt8(truncatingIfNeeded: length >> 8))
    frame.append(UInt8(truncatingIfNeeded: length))
    frame.append(payload)
    return frame
  }
}

/// Takes bytes as they arrive and gives back whole frames.
public struct CLIFrameReader: Sendable {
  public enum Failure: Error, Equatable, Sendable {
    /// A frame announced a length over `CLIFrame.maxLength`. Nothing more can be read:
    /// where the next frame starts is unknown.
    case tooLong(length: Int)
  }

  private var buffer = Data()

  public init() {}

  public mutating func feed(_ bytes: Data) {
    buffer.append(bytes)
  }

  /// True when bytes of an unfinished frame are held.
  public var hasPartialFrame: Bool { !buffer.isEmpty }

  /// The next whole frame's payload, or nil when more bytes are needed.
  public mutating func next() throws -> Data? {
    guard buffer.count >= 4 else { return nil }
    let start = buffer.startIndex
    let length =
      Int(buffer[start]) << 24 | Int(buffer[start + 1]) << 16 | Int(buffer[start + 2]) << 8
      | Int(buffer[start + 3])
    guard length <= CLIFrame.maxLength else { throw Failure.tooLong(length: length) }
    guard buffer.count >= 4 + length else { return nil }
    let payload = Data(buffer[(start + 4)..<(start + 4 + length)])
    buffer = Data(buffer[(start + 4 + length)...])
    return payload
  }
}
