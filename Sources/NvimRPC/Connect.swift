import Darwin

/// Where a Neovim server listens.
public enum ServerAddress: Equatable, Sendable {
  case unix(path: String)
  case tcp(host: String, port: UInt16)
}

public enum ConnectError: Error, Equatable, Sendable, CustomStringConvertible {
  /// The socket path does not fit in a Unix socket address.
  case pathTooLong(String)
  /// The host name could not be resolved.
  case resolution(host: String, message: String)
  /// No connection was established before the deadline.
  case timedOut

  public var description: String {
    switch self {
    case .pathTooLong(let path): return "Socket path is too long: \(path)"
    case .resolution(let host, let message): return "Cannot resolve \(host): \(message)"
    case .timedOut: return "The connection timed out"
    }
  }
}

/// Classifies a server address. A string with no `/` that ends in `:` and a port number is
/// `host:port`; anything else is a socket path. A host that itself contains a colon must be
/// in brackets (`[::1]:6666`), since otherwise where the port starts is a guess.
public func parseAddress(_ text: String) -> ServerAddress {
  guard !text.contains("/"), let colon = text.lastIndex(of: ":") else {
    return .unix(path: text)
  }
  var host = String(text[..<colon])
  let digits = text[text.index(after: colon)...]
  guard !host.isEmpty, !digits.isEmpty, digits.allSatisfy({ $0.isASCII && $0.isNumber }),
    let port = UInt16(digits)
  else {
    return .unix(path: text)
  }
  // An IPv6 literal is written in brackets to keep its colons apart from the port's.
  if host.hasPrefix("[") && host.hasSuffix("]") && host.count > 2 {
    host = String(host.dropFirst().dropLast())
  } else if host.contains(":") {
    return .unix(path: text)
  }
  return .tcp(host: host, port: port)
}

/// Starts a process with pipes on its standard input, output and error.
///
/// The returned transport reads the child's standard output and writes its standard input.
/// Standard error is drained by the `ChildReaper`. Every other descriptor of this process
/// is closed in the child. On failure the error is a `POSIXFailure` carrying the system's
/// error for process creation (SPEC.md PROC-15).
public func spawn(
  executable: String, arguments: [String], environment: [String: String], cwd: String?
) throws -> (FDTransport, ChildProcess) {
  // Descriptors this function still has to close. Each is removed when something else
  // takes ownership of it.
  var owned: Set<Int32> = []
  defer { for descriptor in owned { close(descriptor) } }

  func makePipe() throws -> (read: Int32, write: Int32) {
    var ends: [Int32] = [0, 0]
    guard pipe(&ends) == 0 else { throw POSIXFailure("pipe", code: errno) }
    for descriptor in ends {
      setCloseOnExec(descriptor)
      owned.insert(descriptor)
    }
    return (ends[0], ends[1])
  }

  let stdinPipe = try makePipe()
  let stdoutPipe = try makePipe()
  let stderrPipe = try makePipe()

  var actions: posix_spawn_file_actions_t?
  posix_spawn_file_actions_init(&actions)
  defer { posix_spawn_file_actions_destroy(&actions) }
  for (descriptor, target) in [(stdinPipe.read, 0), (stdoutPipe.write, 1), (stderrPipe.write, 2)] {
    if descriptor == target {
      posix_spawn_file_actions_addinherit_np(&actions, descriptor)
    } else {
      posix_spawn_file_actions_adddup2(&actions, descriptor, Int32(target))
    }
  }
  if let cwd {
    posix_spawn_file_actions_addchdir_np(&actions, cwd)
  }

  var attributes: posix_spawnattr_t?
  posix_spawnattr_init(&attributes)
  defer { posix_spawnattr_destroy(&attributes) }
  // Close everything but the three pipes in the child, and give it default signal
  // handling with nothing blocked, whatever this process has set up.
  let flags = POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK
  posix_spawnattr_setflags(&attributes, Int16(flags))
  var everySignal: sigset_t = ~0
  var noSignal: sigset_t = 0
  posix_spawnattr_setsigdefault(&attributes, &everySignal)
  posix_spawnattr_setsigmask(&attributes, &noSignal)

  let argv: [UnsafeMutablePointer<CChar>?] = ([executable] + arguments).map { strdup($0) } + [nil]
  let envp: [UnsafeMutablePointer<CChar>?] =
    environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
  defer {
    for pointer in argv + envp { free(pointer) }
  }

  var pid: pid_t = 0
  let code = posix_spawn(&pid, executable, &actions, &attributes, argv, envp)
  guard code == 0 else { throw POSIXFailure("posix_spawn", code: code) }

  // From here the child exists and must be watched whatever else fails.
  owned.remove(stderrPipe.read)
  let child = ChildReaper.shared.adopt(pid: pid, stderrFD: stderrPipe.read)

  owned.remove(stdoutPipe.read)
  owned.remove(stdinPipe.write)
  do {
    let transport = try FDTransport(readFD: stdoutPipe.read, writeFD: stdinPipe.write)
    return (transport, child)
  } catch {
    child.terminate()
    throw error
  }
}

/// Connects to a Unix domain socket.
public func connectUnix(path: String) throws -> FDTransport {
  var address = sockaddr_un()
  let pathBytes = Array(path.utf8)
  // One byte is kept for the terminating zero.
  guard pathBytes.count < MemoryLayout.size(ofValue: address.sun_path) else {
    throw ConnectError.pathTooLong(path)
  }
  address.sun_family = sa_family_t(AF_UNIX)
  address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
  withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: pathBytes) }

  let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
  guard descriptor >= 0 else { throw POSIXFailure("socket", code: errno) }
  let result = withUnsafePointer(to: &address) { pointer in
    pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
      connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
    }
  }
  guard result == 0 else {
    let code = errno
    close(descriptor)
    throw POSIXFailure("connect", code: code)
  }
  return try FDTransport(readFD: descriptor, writeFD: descriptor)
}

/// Connects to a TCP port. `timeout` bounds socket establishment across all the addresses
/// the host resolves to; name resolution itself is not bounded.
public func connectTCP(
  host: String, port: UInt16, timeout: Duration = .seconds(5)
) throws -> FDTransport {
  var hints = addrinfo()
  hints.ai_family = AF_UNSPEC
  hints.ai_socktype = SOCK_STREAM
  var list: UnsafeMutablePointer<addrinfo>?
  let status = getaddrinfo(host, String(port), &hints, &list)
  guard status == 0, let list else {
    throw ConnectError.resolution(host: host, message: String(cString: gai_strerror(status)))
  }
  defer { freeaddrinfo(list) }

  let deadline = ContinuousClock.now + timeout
  var lastError: any Error = ConnectError.timedOut
  var cursor: UnsafeMutablePointer<addrinfo>? = list
  while let info = cursor {
    cursor = info.pointee.ai_next
    do {
      let descriptor = try connectSocket(to: info.pointee, deadline: deadline)
      return try FDTransport(readFD: descriptor, writeFD: descriptor)
    } catch ConnectError.timedOut {
      throw ConnectError.timedOut
    } catch {
      lastError = error
    }
  }
  throw lastError
}

/// Opens a socket for one resolved address and connects it, giving up at `deadline`.
private func connectSocket(
  to info: addrinfo, deadline: ContinuousClock.Instant
) throws -> Int32 {
  let descriptor = socket(info.ai_family, info.ai_socktype, info.ai_protocol)
  guard descriptor >= 0 else { throw POSIXFailure("socket", code: errno) }
  var connected = false
  defer { if !connected { close(descriptor) } }

  setNonBlocking(descriptor)
  if connect(descriptor, info.ai_addr, info.ai_addrlen) != 0 {
    guard errno == EINPROGRESS else { throw POSIXFailure("connect", code: errno) }
    while true {
      let remaining = deadline - ContinuousClock.now
      let milliseconds =
        remaining.components.seconds * 1000
        + remaining.components.attoseconds / 1_000_000_000_000_000
      guard milliseconds > 0 else { throw ConnectError.timedOut }
      var waiting = pollfd(fd: descriptor, events: Int16(POLLOUT), revents: 0)
      let ready = poll(&waiting, 1, Int32(min(milliseconds, Int64(Int32.max))))
      if ready > 0 { break }
      if ready == 0 { throw ConnectError.timedOut }
      guard errno == EINTR else { throw POSIXFailure("poll", code: errno) }
    }
    var failure: Int32 = 0
    var length = socklen_t(MemoryLayout<Int32>.size)
    guard getsockopt(descriptor, SOL_SOCKET, SO_ERROR, &failure, &length) == 0 else {
      throw POSIXFailure("getsockopt", code: errno)
    }
    guard failure == 0 else { throw POSIXFailure("connect", code: failure) }
  }

  // Keystrokes are small writes that must not wait for more data to batch with.
  var enabled: Int32 = 1
  setsockopt(
    descriptor, IPPROTO_TCP, TCP_NODELAY, &enabled, socklen_t(MemoryLayout<Int32>.size))
  connected = true
  return descriptor
}
