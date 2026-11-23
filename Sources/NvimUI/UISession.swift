import Foundation
import MsgPack
import NvimRPC
import Synchronization
import os

/// Why attaching to a server failed.
public enum AttachError: Error, Equatable, Sendable {
  /// A call made while attaching returned an error or did not answer in time
  /// (SPEC.md PROC-16). `name` is the API function.
  case callFailed(name: String, reason: String)
  /// The server is older than NeoMac supports (SPEC.md PLAT-5).
  case unsupportedVersion(NvimVersion)
}

/// A value only the session's reader thread touches.
private final class ReaderConfined<Value>: @unchecked Sendable {
  var value: Value

  init(_ value: Value) {
    self.value = value
  }
}

/// Holds the newest snapshot the consumer has not taken. Publishing replaces whatever is
/// there: only the latest state matters for drawing.
private final class SnapshotSlot: Sendable {
  private let snapshot = Mutex<FrameSnapshot?>(nil)

  func put(_ new: FrameSnapshot) {
    snapshot.withLock { $0 = new }
  }

  func take() -> FrameSnapshot? {
    snapshot.withLock { held in
      defer { held = nil }
      return held
    }
  }
}

/// One UI attachment to a Neovim server: the RPC session, the screen model fed by its
/// `redraw` notifications, and the two channels that carry results to the main thread.
///
/// - Frames: `takeSnapshot()` returns the newest `FrameSnapshot` not yet taken. A newer one
///   replaces an older one that was never taken (plan decision A3).
/// - Events: `events` is ordered and lossless (A3b).
///
/// `onUpdate` is called on the reader thread whenever either has something new. It should
/// only schedule the consumer, which then calls `takeSnapshot()` and `events.drain()`.
public final class UISession: Sendable {
  public struct AttachOptions: Sendable {
    public var columns: Int
    public var rows: Int
    public var multigrid: Bool
    /// Sent as `g:neomac_version` and in `nvim_set_client_info`.
    public var appVersion: String
    /// How long each call before `nvim_ui_attach` may take (SPEC.md PROC-16).
    public var callTimeout: Duration
    /// Runs after the CFG-1 variables are set and before `nvim_set_client_info`.
    public var preAttach: (@Sendable (RPCSession) async throws -> Void)?
    /// Called just before `nvim_ui_attach` is sent: from here on the window must be visible
    /// and accept input (SPEC.md PROC-5), since the user's configuration may prompt.
    public var willSendAttach: (@Sendable () -> Void)?

    public init(
      columns: Int, rows: Int, multigrid: Bool = false, appVersion: String,
      callTimeout: Duration = .seconds(5),
      preAttach: (@Sendable (RPCSession) async throws -> Void)? = nil,
      willSendAttach: (@Sendable () -> Void)? = nil
    ) {
      self.columns = columns
      self.rows = rows
      self.multigrid = multigrid
      self.appVersion = appVersion
      self.callTimeout = callTimeout
      self.preAttach = preAttach
      self.willSendAttach = willSendAttach
    }
  }

  /// Identifies this attachment among those one window makes over time (first attach,
  /// `restart`, `connect`). Every snapshot and event carries it (plan decision A3e).
  public let generation: Int
  public let rpc: RPCSession
  public let events: UIEventQueue

  private let slot: SnapshotSlot
  private static let signposter = OSSignposter(
    subsystem: "com.dshills.neomac", category: .pointsOfInterest)
  private let state: ReaderConfined<UIState>

  public init(
    transport: any Transport,
    generation: Int,
    limits: MsgPackLimits = .standard,
    uiLimits: UILimits = .standard,
    log: @escaping @Sendable (String) -> Void = RPCSession.defaultLog,
    onUpdate: @escaping @Sendable () -> Void
  ) {
    let events = UIEventQueue(capacity: uiLimits.maxPendingEvents)
    let slot = SnapshotSlot()
    /// Set when something was queued or published during the notification being handled.
    let dirty = ReaderConfined(false)

    let emit: @Sendable (UIEvent) -> Void = { event in
      events.append(
        QueuedUIEvent(generation: generation, event: event),
        aboutToWait: onUpdate)
      dirty.value = true
    }
    let state = ReaderConfined(
      UIState(
        generation: generation, limits: uiLimits, log: log, emit: emit,
        publish: { snapshot in
          slot.put(snapshot)
          dirty.value = true
        }))

    let handlers = RPCSession.Handlers(
      onNotification: { method, params in
        defer {
          if dirty.value {
            dirty.value = false
            onUpdate()
          }
        }
        switch method {
        case "redraw":
          // PERF-9: the time to decode and apply one redraw, visible in Instruments.
          let interval = Self.signposter.beginInterval("DecodeApply")
          defer { Self.signposter.endInterval("DecodeApply", interval) }
          try RedrawParser.parse(&params, into: &state.value)
        case "neomac_buf":
          // Not part of a redraw, so it does not wait for a flush. A malformed one is
          // dropped rather than treated as a protocol error: anything running in the
          // server can send a notification under this name.
          do {
            emit(.bufferInfo(try BufferInfo(reading: &params)))
          } catch {
            log("Ignored a malformed neomac_buf notification")
          }
        default:
          break
        }
      },
      onClose: { reason in
        // Nothing from a state between two flushes is ever shown or acted on.
        state.value.discardUnflushed()
        events.append(
          QueuedUIEvent(generation: generation, event: .channelClosed(reason)),
          aboutToWait: onUpdate)
        onUpdate()
      })

    self.generation = generation
    self.events = events
    self.slot = slot
    self.state = state
    self.rpc = RPCSession(transport: transport, handlers: handlers, limits: limits, log: log)
  }

  /// Starts reading from the server.
  public func start() {
    rpc.start()
  }

  /// Returns the newest snapshot that has not been taken yet, if there is one.
  public func takeSnapshot() -> FrameSnapshot? {
    slot.take()
  }

  /// Ends the session. `channelClosed(.localClose)` follows on `events`.
  public func close() {
    rpc.close()
  }

  /// Performs SPEC.md PROC-3 and then PROC-4: checks the server's version, sets the CFG-1
  /// variables, identifies this client, and attaches the UI.
  ///
  /// Each call before `nvim_ui_attach` must answer within `options.callTimeout`. There is
  /// no time limit on `nvim_ui_attach` itself: for a spawned server it returns only after
  /// the user's configuration has loaded, which may wait on a prompt.
  @discardableResult
  public func attach(_ options: AttachOptions) async throws -> APIInfo {
    let info = try await call("nvim_get_api_info", [], options) { try APIInfo(reading: &$0) }
    guard info.version.isSupported else {
      throw AttachError.unsupportedVersion(info.version)
    }

    try await call("nvim_set_var", ["neomac", true], options)
    try await call("nvim_set_var", ["neomac_version", .string(options.appVersion)], options)
    try await call("nvim_set_var", ["neomac_channel", .int(Int64(info.channel))], options)

    if let preAttach = options.preAttach {
      try await preAttach(rpc)
    }

    let version = Self.versionMap(options.appVersion)
    try await call(
      "nvim_set_client_info", ["NeoMac", version, "ui", [:], [:]], options)

    options.willSendAttach?()
    let uiOptions: MsgPackValue = [
      "rgb": true, "ext_linegrid": true, "ext_multigrid": .bool(options.multigrid),
    ]
    do {
      _ = try await rpc.request(
        "nvim_ui_attach",
        [.int(Int64(options.columns)), .int(Int64(options.rows)), uiOptions])
    } catch {
      throw AttachError.callFailed(name: "nvim_ui_attach", reason: Self.describe(error))
    }
    return info
  }

  /// Sends a request and returns its result together with the screen model as it is at
  /// the moment the response is processed. Messages on one channel are ordered, so the
  /// model then includes every redraw the server sent before the response. For tests and
  /// diagnostics.
  public func requestCapturingFrame(
    _ method: String, _ params: [MsgPackValue] = [], timeout: Duration? = nil
  ) async throws -> (result: MsgPackValue, frame: FrameSnapshot) {
    try await rpc.request(method, params, timeout: timeout) { [state] reader in
      (result: try reader.readValue(), frame: state.value.makeSnapshot())
    }
  }

  private func call(
    _ name: String, _ params: [MsgPackValue], _ options: AttachOptions
  ) async throws {
    try await call(name, params, options) { try $0.skipValue() }
  }

  /// Makes one pre-attach call, turning any failure into `AttachError.callFailed`.
  private func call<Result: Sendable>(
    _ name: String, _ params: [MsgPackValue], _ options: AttachOptions,
    decode: @escaping @Sendable (inout MsgPackReader) throws -> Result
  ) async throws -> Result {
    do {
      return try await rpc.request(name, params, timeout: options.callTimeout, decode: decode)
    } catch RPCSessionError.timedOut(_) {
      let seconds =
        Double(options.callTimeout.components.seconds)
        + Double(options.callTimeout.components.attoseconds) / 1e18
      throw AttachError.callFailed(
        name: name, reason: "no response within \(seconds.formatted()) seconds")
    } catch {
      throw AttachError.callFailed(name: name, reason: Self.describe(error))
    }
  }

  private static func describe(_ error: any Error) -> String {
    switch error {
    case let error as RPCError: return error.message
    case RPCSessionError.closed(let reason): return "the connection closed (\(reason))"
    default: return "the response could not be read (\(error))"
    }
  }

  /// `"1.2.3"` as the `{major, minor, patch}` map `nvim_set_client_info` takes.
  private static func versionMap(_ version: String) -> MsgPackValue {
    let parts = version.split(separator: ".").map { Int64($0) ?? 0 }
    func part(_ index: Int) -> MsgPackValue {
      .int(parts.indices.contains(index) ? parts[index] : 0)
    }
    return ["major": part(0), "minor": part(1), "patch": part(2)]
  }
}
