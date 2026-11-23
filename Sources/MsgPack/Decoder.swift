/// Turns a stream of bytes, delivered in arbitrary pieces, into complete MessagePack values.
///
/// Bytes are scanned once as they arrive to find where the current top-level value ends
/// (headers only, no allocation per value), so a value split across many `feed` calls costs
/// time proportional to its size, not to its size times the number of pieces. Until a value
/// is complete nothing of it is returned or consumed.
///
/// The RPC-8 limits are enforced during the scan: nesting depth and string size from the
/// headers alone, message size as the buffered bytes of one incomplete value grow. After any
/// error the decoder stays failed and rethrows it.
public struct StreamDecoder {
  public let limits: MsgPackLimits

  private var buffer: [UInt8] = []
  /// Where the current (not yet returned) top-level value starts in `buffer`.
  private var messageStart = 0
  /// How far the scan has got. Everything before it belongs to complete nested values.
  private var scanIndex = 0
  /// For each array or map still open in the scan, outermost first, the values it still needs.
  private var open: [UInt64] = []
  private var failure: MsgPackError?

  /// Above this many bytes of capacity the buffer is released rather than reused.
  private static let retainedCapacity = 1 << 20

  public init(limits: MsgPackLimits = .standard) {
    self.limits = limits
  }

  /// The bytes fed that have not been returned as part of a value yet.
  public var bufferedByteCount: Int { buffer.count - messageStart }

  /// Adds received bytes. Call `next()` or `nextMessage()` until it returns nil afterwards.
  public mutating func feed<Bytes: Sequence>(_ bytes: Bytes) where Bytes.Element == UInt8 {
    if messageStart == buffer.count {
      if buffer.capacity > Self.retainedCapacity {
        buffer = []
      } else {
        buffer.removeAll(keepingCapacity: true)
      }
      scanIndex = 0
      messageStart = 0
    } else if messageStart >= 65536 && messageStart >= buffer.count / 2 {
      buffer.removeFirst(messageStart)
      scanIndex -= messageStart
      messageStart = 0
    }
    buffer.append(contentsOf: bytes)
  }

  /// Returns the next complete top-level value as a tree, or nil when more bytes are needed.
  public mutating func next() throws -> MsgPackValue? {
    guard var reader = try nextMessage() else { return nil }
    do {
      return try reader.readValue()
    } catch let error as MsgPackError {
      failure = error
      throw error
    }
  }

  /// Returns a reader over the next complete top-level value, or nil when more bytes are
  /// needed. The reader shares the decoder's buffer, so it should be used and dropped before
  /// the next `feed`; keeping it longer is safe but costs a copy.
  public mutating func nextMessage() throws -> MsgPackReader? {
    if let failure { throw failure }
    do {
      guard let messageEnd = try scan() else {
        guard bufferedByteCount <= limits.maxMessageBytes else {
          throw MsgPackError.limitExceeded(MsgPackLimitName.messageSize)
        }
        return nil
      }
      guard messageEnd - messageStart <= limits.maxMessageBytes else {
        throw MsgPackError.limitExceeded(MsgPackLimitName.messageSize)
      }
      let reader = MsgPackReader(bytes: buffer, range: messageStart..<messageEnd, limits: limits)
      messageStart = messageEnd
      return reader
    } catch let error as MsgPackError {
      failure = error
      throw error
    }
  }

  /// Moves `scanIndex` over every complete value that is buffered. Returns the index just
  /// past the current top-level value once all of it is present, otherwise nil.
  private mutating func scan() throws -> Int? {
    while true {
      guard let header = try parseHeader(buffer, at: scanIndex, end: buffer.count) else {
        return nil
      }
      switch header {
      case .scalar(let size):
        guard scanIndex + size <= buffer.count else { return nil }
        scanIndex += size
      case .bytes(let headerSize, let payloadSize):
        // Checked from the declared length, before the payload has arrived.
        guard payloadSize <= limits.maxStringBytes else {
          throw MsgPackError.limitExceeded(MsgPackLimitName.stringSize)
        }
        guard scanIndex + headerSize + payloadSize <= buffer.count else { return nil }
        scanIndex += headerSize + payloadSize
      case .container(let headerSize, let itemCount):
        guard open.count < limits.maxNestingDepth else {
          throw MsgPackError.limitExceeded(MsgPackLimitName.nestingDepth)
        }
        scanIndex += headerSize
        if itemCount > 0 {
          open.append(itemCount)
          continue
        }
      }
      // One value just ended. It may have been the last one its containers were waiting for.
      while let needed = open.last {
        if needed > 1 {
          open[open.count - 1] = needed - 1
          break
        }
        open.removeLast()
      }
      if open.isEmpty { return scanIndex }
    }
  }
}
