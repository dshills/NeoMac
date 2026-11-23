import Foundation
import MsgPack
import NvimRPC
import Synchronization

/// A value shared between a test and the handlers it installs.
final class Locked<Value: Sendable>: Sendable {
  private let mutex: Mutex<Value>

  init(_ value: Value) {
    mutex = Mutex(value)
  }

  var value: Value {
    mutex.withLock { $0 }
  }

  func update(_ change: @Sendable (inout Value) -> Void) {
    mutex.withLock { change(&$0) }
  }
}

/// Polls until `condition` holds. Returns false if it still does not at the timeout.
func eventually(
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
/// and inspects what the session wrote.
final class InMemoryTransport: Transport, @unchecked Sendable {
  private let condition = NSCondition()
  private var incoming: [UInt8] = []
  private var ended = false
  private var closedFlag = false
  private var written: [UInt8] = []
  private var writes = 0

  func read(into buffer: UnsafeMutableRawBufferPointer) throws -> Int {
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

  func write(_ bytes: [UInt8]) throws {
    condition.lock()
    defer { condition.unlock() }
    guard !closedFlag else { throw TransportError.closed }
    written.append(contentsOf: bytes)
    writes += 1
  }

  func close() {
    condition.lock()
    closedFlag = true
    ended = true
    condition.broadcast()
    condition.unlock()
  }

  // MARK: The test's side

  func deliver(_ bytes: [UInt8]) {
    condition.lock()
    incoming.append(contentsOf: bytes)
    condition.broadcast()
    condition.unlock()
  }

  func deliver(_ value: MsgPackValue) {
    deliver(MsgPackEncoder.encode(value))
  }

  func deliverEndOfStream() {
    condition.lock()
    ended = true
    condition.broadcast()
    condition.unlock()
  }

  var isClosed: Bool {
    condition.lock()
    defer { condition.unlock() }
    return closedFlag
  }

  /// How many times `write` was called.
  var writeCount: Int {
    condition.lock()
    defer { condition.unlock() }
    return writes
  }

  /// Every complete message the session has written so far.
  var writtenMessages: [MsgPackValue] {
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
  func requestID(for method: String) -> MsgPackValue? {
    writtenMessages.first { $0[0] == 0 && $0[2]?.stringValue == method }?[1]
  }
}
