import Darwin
import Foundation

/// The Unix-socket plumbing shared by the `neomac` tool and the app (SPEC.md CLI-9).
public enum CLISocket {
  /// `~/Library/Application Support/NeoMac/cli.sock`.
  public static var defaultPath: String {
    NSHomeDirectory() + "/Library/Application Support/NeoMac/cli.sock"
  }

  /// A system call that failed, with the system's text for why.
  public struct Failure: Error, Equatable, Sendable, CustomStringConvertible {
    public var operation: String
    public var code: Int32

    public init(_ operation: String, code: Int32 = errno) {
      self.operation = operation
      self.code = code
    }

    /// The system's text for the error, such as "Permission denied".
    public var message: String { String(cString: strerror(code)) }
    public var description: String { "\(operation): \(message)" }
  }

  static func address(for path: String) throws -> sockaddr_un {
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    let bytes = Array(path.utf8)
    let capacity = MemoryLayout.size(ofValue: address.sun_path)
    guard bytes.count < capacity else { throw Failure("socket path", code: ENAMETOOLONG) }
    withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
    return address
  }

  static func withSockaddr<Result>(
    _ address: sockaddr_un, _ body: (UnsafePointer<sockaddr>, socklen_t) -> Result
  ) -> Result {
    var address = address
    return withUnsafePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        body($0, socklen_t(MemoryLayout<sockaddr_un>.size))
      }
    }
  }

  /// A socket that does not raise SIGPIPE when the other side has gone.
  static func makeSocket() throws -> Int32 {
    let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
    guard descriptor >= 0 else { throw Failure("socket") }
    var on: Int32 = 1
    setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
    _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC)
    return descriptor
  }

  /// Connects to the socket at `path`.
  public static func connect(path: String) throws -> Int32 {
    let address = try address(for: path)
    let descriptor = try makeSocket()
    let result = withSockaddr(address) { Darwin.connect(descriptor, $0, $1) }
    guard result == 0 else {
      let failure = Failure("connect")
      close(descriptor)
      throw failure
    }
    return descriptor
  }

  /// Writes all of `data`. False when the other side has gone.
  @discardableResult
  public static func write(_ data: Data, to descriptor: Int32) -> Bool {
    data.withUnsafeBytes { bytes in
      var offset = 0
      while offset < bytes.count {
        let count = Darwin.write(descriptor, bytes.baseAddress! + offset, bytes.count - offset)
        if count > 0 {
          offset += count
        } else if errno != EINTR {
          return false
        }
      }
      return true
    }
  }

  /// What a read produced.
  public enum ReadResult: Equatable, Sendable {
    case data(Data)
    /// The other side closed the connection.
    case end
    /// The deadline passed with nothing to read.
    case timedOut
  }

  /// Reads whatever is available, waiting until `deadline` for it; nil waits for ever.
  public static func read(
    from descriptor: Int32, deadline: ContinuousClock.Instant?
  ) -> ReadResult {
    while true {
      var timeout: Int32 = -1
      if let deadline {
        let remaining = deadline - ContinuousClock.now
        guard remaining > .zero else { return .timedOut }
        let parts = remaining.components
        let milliseconds = parts.seconds * 1000 + parts.attoseconds / 1_000_000_000_000_000
        timeout = Int32(clamping: max(1, milliseconds))
      }
      var poller = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
      let ready = poll(&poller, 1, timeout)
      if ready == 0 { continue }
      if ready < 0 {
        if errno == EINTR { continue }
        return .end
      }
      var buffer = [UInt8](repeating: 0, count: 65536)
      let count = Darwin.read(descriptor, &buffer, buffer.count)
      if count > 0 { return .data(Data(buffer[0..<count])) }
      if count < 0 && errno == EINTR { continue }
      return .end
    }
  }
}
