import Darwin
import Synchronization

/// A byte stream to one Neovim server. Stdio pipes, Unix sockets and TCP sockets all sit
/// behind this one protocol (plan decision A2).
public protocol Transport: Sendable {
  /// Blocks until bytes arrive and returns how many were stored. Returns 0 at end of stream
  /// or after `close()`.
  func read(into buffer: UnsafeMutableRawBufferPointer) throws -> Int
  /// Writes all of `bytes`, blocking as needed. Throws `TransportError.closed` after `close()`.
  func write(_ bytes: [UInt8]) throws
  /// Stops the stream. Safe to call more than once and from any thread; a blocked `read`
  /// or `write` returns promptly.
  func close()
}

public enum TransportError: Error, Equatable, Sendable {
  case closed
}

/// A failed system call: what was attempted and the `errno` it left.
public struct POSIXFailure: Error, Equatable, Sendable, CustomStringConvertible {
  public let operation: String
  public let code: Int32

  public init(_ operation: String, code: Int32) {
    self.operation = operation
    self.code = code
  }

  /// The system's text for the error, for example "No such file or directory".
  public var message: String { String(cString: strerror(code)) }
  public var description: String { "\(operation): \(message)" }
}

/// A transport over file descriptors. The two descriptors are the same for a socket and
/// differ for a child's stdio pipes.
///
/// Both descriptors are non-blocking and every read and write waits in `poll` together with
/// a wake-up pipe, so `close()` can interrupt either from another thread without closing a
/// descriptor another thread is using.
public final class FDTransport: Transport {
  private let readFD: Int32
  private let writeFD: Int32
  private let wakeReadFD: Int32
  private let wakeWriteFD: Int32
  private let closed = Atomic<Bool>(false)
  /// Serialises writers. The value records that the write side has been shut.
  private let writeSideShut = Mutex<Bool>(false)

  /// Takes ownership of the descriptors: they are closed by this object, also when this
  /// initialiser throws.
  public init(readFD: Int32, writeFD: Int32) throws {
    var wake: [Int32] = [0, 0]
    guard pipe(&wake) == 0 else {
      let code = errno
      Darwin.close(readFD)
      if writeFD != readFD { Darwin.close(writeFD) }
      throw POSIXFailure("pipe", code: code)
    }
    self.readFD = readFD
    self.writeFD = writeFD
    self.wakeReadFD = wake[0]
    self.wakeWriteFD = wake[1]
    for descriptor in [readFD, writeFD, wake[0], wake[1]] {
      setCloseOnExec(descriptor)
      setNonBlocking(descriptor)
    }
    // A write to a peer that has gone away must fail with EPIPE, not kill the process.
    _ = fcntl(writeFD, F_SETNOSIGPIPE, 1)
  }

  deinit {
    Darwin.close(readFD)
    Darwin.close(wakeReadFD)
    Darwin.close(wakeWriteFD)
    let shut = writeSideShut.withLock { $0 }
    if writeFD != readFD && !shut { Darwin.close(writeFD) }
  }

  public func read(into buffer: UnsafeMutableRawBufferPointer) throws -> Int {
    while true {
      if closed.load(ordering: .sequentiallyConsistent) { return 0 }
      guard try waitUntilReady(readFD, events: Int16(POLLIN)) else { return 0 }
      let count = Darwin.read(readFD, buffer.baseAddress, buffer.count)
      if count >= 0 { return count }
      switch errno {
      case EAGAIN, EINTR: continue
      case ECONNRESET: return 0
      default: throw POSIXFailure("read", code: errno)
      }
    }
  }

  public func write(_ bytes: [UInt8]) throws {
    try writeSideShut.withLock { shut in
      guard !shut, !closed.load(ordering: .sequentiallyConsistent) else {
        throw TransportError.closed
      }
      var offset = 0
      while offset < bytes.count {
        let written = bytes.withUnsafeBytes { raw in
          Darwin.write(writeFD, raw.baseAddress! + offset, raw.count - offset)
        }
        if written > 0 {
          offset += written
          continue
        }
        switch errno {
        case EINTR: continue
        case EAGAIN:
          guard try waitUntilReady(writeFD, events: Int16(POLLOUT)) else {
            throw TransportError.closed
          }
        default: throw POSIXFailure("write", code: errno)
        }
      }
    }
  }

  public func close() {
    let (first, _) = closed.compareExchange(
      expected: false, desired: true, ordering: .sequentiallyConsistent)
    guard first else { return }
    // Never drained, so every current and future poll sees it.
    var byte: UInt8 = 1
    _ = Darwin.write(wakeWriteFD, &byte, 1)
    writeSideShut.withLock { shut in
      guard !shut else { return }
      if writeFD != readFD {
        // For a child's stdin this is what tells an embedded Neovim to exit.
        Darwin.close(writeFD)
      } else {
        shutdown(readFD, SHUT_RDWR)
      }
      shut = true
    }
  }

  /// Waits until `descriptor` is ready for `events`. Returns false when `close()` was called.
  private func waitUntilReady(_ descriptor: Int32, events: Int16) throws -> Bool {
    while true {
      var descriptors = [
        pollfd(fd: descriptor, events: events, revents: 0),
        pollfd(fd: wakeReadFD, events: Int16(POLLIN), revents: 0),
      ]
      let ready = poll(&descriptors, 2, -1)
      if ready < 0 {
        if errno == EINTR { continue }
        throw POSIXFailure("poll", code: errno)
      }
      if descriptors[1].revents != 0 { return false }
      // Any event on the descriptor, including hang-up or error, lets the caller's
      // read or write report what happened.
      if descriptors[0].revents != 0 { return true }
    }
  }
}

func setNonBlocking(_ descriptor: Int32) {
  let flags = fcntl(descriptor, F_GETFL)
  if flags >= 0 { _ = fcntl(descriptor, F_SETFL, flags | O_NONBLOCK) }
}

func setCloseOnExec(_ descriptor: Int32) {
  let flags = fcntl(descriptor, F_GETFD)
  if flags >= 0 { _ = fcntl(descriptor, F_SETFD, flags | FD_CLOEXEC) }
}
