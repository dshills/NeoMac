import Darwin
import Foundation
import Synchronization

/// One `neomac` invocation's connection to the app, after its request has been read and
/// found valid.
public final class CLIConnection: Sendable {
  private let descriptor: Mutex<Int32?>

  init(descriptor: Int32) {
    self.descriptor = Mutex(descriptor)
  }

  /// Sends a reply. Nothing happens if the tool has gone or the connection was closed.
  public func send(_ reply: CLIReply) {
    descriptor.withLock { descriptor in
      guard let descriptor else { return }
      CLISocket.write(CLIFrame.encode(reply.encoded()), to: descriptor)
    }
  }

  /// Sends bytes as one frame, whatever they are. For tests of what the tool does with a
  /// reply it cannot read.
  func sendFrame(_ payload: Data) {
    descriptor.withLock { descriptor in
      guard let descriptor else { return }
      CLISocket.write(CLIFrame.encode(payload), to: descriptor)
    }
  }

  /// Closes the connection. The tool, if it is still waiting, sees it end.
  public func close() {
    descriptor.withLock { descriptor in
      if let open = descriptor { Darwin.close(open) }
      descriptor = nil
    }
  }

  deinit {
    close()
  }
}

/// The app's end of the socket the `neomac` tool talks to (SPEC.md CLI-9, CLI-12).
///
/// Each connection carries one request. A request that is not valid is answered with
/// `rejected` and the connection closed, here; a valid one is handed to the handler,
/// which answers it and closes the connection when it is done.
public final class CLIServer: Sendable {
  public typealias Handler = @Sendable (CLIRequest, CLIConnection) -> Void

  public let path: String
  private let listener: Int32
  private let handler: Handler
  private let stopped = Atomic<Bool>(false)

  /// Creates the socket: its directory if need be, replacing any file already at `path`,
  /// with permissions `0600`.
  /// - Throws: `CLISocket.Failure` naming what the system refused.
  public init(path: String = CLISocket.defaultPath, handler: @escaping Handler) throws {
    self.path = path
    self.handler = handler
    let address = try CLISocket.address(for: path)
    let directory = (path as NSString).deletingLastPathComponent
    do {
      // Parents that are missing too, as on a new account.
      try FileManager.default.createDirectory(
        atPath: directory, withIntermediateDirectories: true,
        attributes: [.posixPermissions: 0o700])
    } catch {
      let underlying = (error as NSError).userInfo[NSUnderlyingErrorKey] as? NSError
      let code = underlying?.domain == NSPOSIXErrorDomain ? Int32(underlying?.code ?? 0) : EIO
      throw CLISocket.Failure("create \(directory)", code: code == 0 ? EIO : code)
    }
    // Whatever is there is from an earlier launch.
    if unlink(path) != 0 && errno != ENOENT { throw CLISocket.Failure("remove \(path)") }

    let descriptor = try CLISocket.makeSocket()
    let bound = CLISocket.withSockaddr(address) { bind(descriptor, $0, $1) }
    guard bound == 0 else {
      let failure = CLISocket.Failure("bind \(path)")
      Darwin.close(descriptor)
      throw failure
    }
    // Private before anything can connect: a socket takes no connections until it
    // listens. (Narrowing the process's umask around bind would do it too, but that is
    // process-wide and would catch files other threads create at that moment.)
    guard chmod(path, 0o600) == 0, listen(descriptor, 16) == 0 else {
      let failure = CLISocket.Failure("listen on \(path)")
      Darwin.close(descriptor)
      unlink(path)
      throw failure
    }
    listener = descriptor
  }

  /// Starts accepting connections, on a thread of its own.
  public func start() {
    let thread = Thread { [self] in
      while !stopped.load(ordering: .relaxed) {
        let connection = accept(listener, nil, nil)
        if connection < 0 {
          switch errno {
          case EINTR, ECONNABORTED:
            continue
          case EMFILE, ENFILE, ENOBUFS, ENOMEM:
            // Out of descriptors or memory for the moment: try again shortly rather
            // than leave the tool without an app to talk to.
            Thread.sleep(forTimeInterval: 0.1)
            continue
          default:
            return
          }
        }
        let worker = Thread { [self] in serve(connection) }
        worker.name = "NeoMac CLI connection"
        worker.start()
      }
    }
    thread.name = "NeoMac CLI listener"
    thread.start()
  }

  /// Stops accepting connections and removes the socket.
  public func stop() {
    guard !stopped.exchange(true, ordering: .relaxed) else { return }
    // Shutting the socket down first wakes the thread that is waiting in accept.
    shutdown(listener, SHUT_RDWR)
    Darwin.close(listener)
    unlink(path)
  }

  deinit {
    stop()
  }

  /// How long a connection may take to deliver its request before it is dropped.
  static let requestTimeout = Duration.seconds(10)

  private func serve(_ descriptor: Int32) {
    var on: Int32 = 1
    setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
    _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC)

    // Only this user's processes are listened to (CLI-9).
    var user: uid_t = 0
    var group: gid_t = 0
    guard getpeereid(descriptor, &user, &group) == 0, user == geteuid() else {
      Darwin.close(descriptor)
      return
    }

    func reject(_ message: String) {
      let reply = CLIReply.rejected(protocolVersion: cliProtocolVersion, message: message)
      CLISocket.write(CLIFrame.encode(reply.encoded()), to: descriptor)
      Darwin.close(descriptor)
    }

    var reader = CLIFrameReader()
    let deadline = ContinuousClock.now + Self.requestTimeout
    var payload: Data?
    while payload == nil {
      switch CLISocket.read(from: descriptor, deadline: deadline) {
      case .data(let bytes):
        reader.feed(bytes)
        do {
          payload = try reader.next()
        } catch {
          reject("the request is longer than \(CLIFrame.maxLength) bytes")
          return
        }
      case .end, .timedOut:
        // Closed, or silent, before a whole request arrived: nothing to answer.
        Darwin.close(descriptor)
        return
      }
    }

    switch CLIRequest.decode(payload ?? Data()) {
    case .failure(let rejection):
      reject(rejection.message)
    case .success(let request):
      handler(request, CLIConnection(descriptor: descriptor))
    }
  }
}
