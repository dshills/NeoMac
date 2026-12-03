import Foundation
import MsgPack
import NvimRPC
import Synchronization

/// A value shared between a test and the handlers it installs.
public final class Locked<Value: Sendable>: Sendable {
  private let mutex: Mutex<Value>

  public init(_ value: Value) {
    mutex = Mutex(value)
  }

  public var value: Value {
    mutex.withLock { $0 }
  }

  public func update(_ change: @Sendable (inout Value) -> Void) {
    mutex.withLock { change(&$0) }
  }
}

/// Polls until `condition` holds. Returns false if it still does not at the timeout.
public func eventually(
  timeout: Duration = .seconds(5), _ condition: @Sendable () -> Bool
) async -> Bool {
  let deadline = ContinuousClock.now + timeout
  while ContinuousClock.now < deadline {
    if condition() { return true }
    try? await Task.sleep(for: .milliseconds(2))
  }
  return condition()
}

/// A transport whose far end is the test: the test delivers bytes for the session to read
/// and inspects what the session wrote. With a `responder` it plays the server's part:
/// each complete message the session writes is handed to it, and whatever it returns is
/// delivered back.
public final class InMemoryTransport: Transport, @unchecked Sendable {
  private let condition = NSCondition()
  private var incoming: [UInt8] = []
  private var ended = false
  private var closedFlag = false
  private var written: [UInt8] = []
  private var writes = 0
  private var writtenDecoder = StreamDecoder()
  private var responder: (@Sendable (MsgPackValue) -> [MsgPackValue])?
  private var writesFail = false

  /// What a write throws once `failWrites` has been called.
  public struct WriteFailed: Error {}

  public init() {}

  public func read(into buffer: UnsafeMutableRawBufferPointer) throws -> Int {
    condition.lock()
    defer { condition.unlock() }
    while incoming.isEmpty && !ended {
      condition.wait()
    }
    let count = min(buffer.count, incoming.count)
    buffer.copyBytes(from: incoming[..<count])
    incoming.removeFirst(count)
    return count
  }

  public func write(_ bytes: [UInt8]) throws {
    condition.lock()
    defer { condition.unlock() }
    guard !closedFlag else { throw TransportError.closed }
    guard !writesFail else { throw WriteFailed() }
    written.append(contentsOf: bytes)
    writes += 1
    // A peer that has closed its end answers nothing more. Without this a reply could
    // reach the reader after the end of the stream was announced and before it was
    // read, which no real connection does.
    guard let responder, !ended else { return }
    writtenDecoder.feed(bytes)
    while let message = try? writtenDecoder.next() {
      for reply in responder(message) {
        incoming.append(contentsOf: MsgPackEncoder.encode(reply))
      }
    }
    condition.broadcast()
  }

  public func close() {
    condition.lock()
    closedFlag = true
    ended = true
    condition.broadcast()
    condition.unlock()
  }

  // MARK: The test's side

  /// Makes every later write fail, as a broken pipe would, while reads go on waiting.
  public func failWrites() {
    condition.lock()
    writesFail = true
    condition.unlock()
  }

  /// Makes the transport answer what the session writes. Set it before the session starts.
  public func respond(_ responder: @escaping @Sendable (MsgPackValue) -> [MsgPackValue]) {
    condition.lock()
    self.responder = responder
    condition.unlock()
  }

  public func deliver(_ bytes: [UInt8]) {
    condition.lock()
    incoming.append(contentsOf: bytes)
    condition.broadcast()
    condition.unlock()
  }

  public func deliver(_ value: MsgPackValue) {
    deliver(MsgPackEncoder.encode(value))
  }

  public func deliverEndOfStream() {
    condition.lock()
    ended = true
    condition.broadcast()
    condition.unlock()
  }

  public var isClosed: Bool {
    condition.lock()
    defer { condition.unlock() }
    return closedFlag
  }

  /// How many times `write` was called.
  public var writeCount: Int {
    condition.lock()
    defer { condition.unlock() }
    return writes
  }

  /// Every complete message the session has written so far.
  public var writtenMessages: [MsgPackValue] {
    condition.lock()
    let bytes = written
    condition.unlock()
    var decoder = StreamDecoder()
    decoder.feed(bytes)
    var messages: [MsgPackValue] = []
    while let message = try? decoder.next() {
      messages.append(message)
    }
    return messages
  }

  /// The id the session gave its request for `method`.
  public func requestID(for method: String) -> MsgPackValue? {
    writtenMessages.first { $0[0] == 0 && $0[2]?.stringValue == method }?[1]
  }
}
