import Foundation
import MsgPack
import NvimRPC
import NvimTestSupport
import NvimUI
import Testing

/// A real Neovim with NeoMac's UI layers attached and no window.
final class AttachedNvim: Sendable {
  let session: UISession
  let child: ChildProcess
  let info: APIInfo

  private init(session: UISession, child: ChildProcess, info: APIInfo) {
    self.session = session
    self.child = child
    self.info = info
  }

  /// Spawns the vendored Neovim with `--embed` and attaches at the given size.
  ///
  /// It runs with `-n` (no swap file). Without it, instances started by tests running at
  /// the same time share one swap directory; the first change to a buffer can then raise a
  /// swap-file message, and Neovim waits at its "Press ENTER" prompt instead of answering.
  static func start(
    arguments: [String] = ["--clean"], columns: Int = 80, rows: Int = 24,
    multigrid: Bool = false, environment: [String: String] = [:],
    willSendAttach: (@Sendable (UISession) -> Void)? = nil
  ) async throws -> AttachedNvim {
    let merged = ProcessInfo.processInfo.environment.merging(environment) { _, new in new }
    let (transport, child) = try spawn(
      executable: try VendoredNvim.executable().path,
      arguments: ["--embed", "-n"] + arguments,
      environment: merged, cwd: nil)
    let session = UISession(transport: transport, generation: 1, onUpdate: {})
    session.start()
    var options = UISession.AttachOptions(
      columns: columns, rows: rows, multigrid: multigrid, appVersion: "9.8.7")
    if let willSendAttach {
      options.willSendAttach = { willSendAttach(session) }
    }
    let info = try await session.attach(options)
    return AttachedNvim(session: session, child: child, info: info)
  }

  /// Types keys, in Neovim's key notation. Returns when Neovim has queued them; they are
  /// consumed before any later request is handled, because pending input takes priority
  /// over requests in Neovim's main loop.
  func input(_ keys: String) async throws {
    _ = try await session.rpc.request("nvim_input", [.string(keys)], timeout: .seconds(5))
  }

  func command(_ command: String) async throws {
    _ = try await session.rpc.request("nvim_command", [.string(command)], timeout: .seconds(5))
  }

  @discardableResult
  func request(_ method: String, _ params: [MsgPackValue]) async throws -> MsgPackValue {
    try await session.rpc.request(method, params, timeout: .seconds(5))
  }

  /// Quits Neovim and waits for the process to end.
  func quit() async -> NvimRPC.ExitStatus {
    session.rpc.send("nvim_command", ["qa!"])
    return await child.waitForExit()
  }
}

/// Compares NeoMac's grid with Neovim's own idea of the screen, cell by cell (TEST-2).
enum ScreenCompare {
  struct Result {
    let columns: Int
    let rows: Int
    /// The frame the comparison used.
    let frame: FrameSnapshot
    /// One line per cell that differs, or per structural difference.
    let mismatches: [String]

    /// The text of one row of the screen as NeoMac composes it.
    func text(row: Int) -> String {
      (0..<columns).map { Compositor.composedText(frame, row: row, col: $0) ?? "" }.joined()
    }
  }

  /// One request redraws and then reads every cell with `screenstring()`. Messages on one
  /// channel are ordered, so the redraw's events, flush included, are applied before the
  /// response is processed; the frame is captured at that moment.
  private static let lua = """
    vim.cmd("redraw!")
    local rows = {}
    for r = 1, vim.o.lines do
      local row = {}
      for c = 1, vim.o.columns do
        row[c] = vim.fn.screenstring(r, c)
      end
      rows[r] = row
    end
    return rows
    """

  static func run(_ nvim: AttachedNvim) async throws -> Result {
    try await run(session: nvim.session)
  }

  static func run(session: UISession) async throws -> Result {
    let (result, frame) = try await session.requestCapturingFrame(
      "nvim_exec_lua", [.string(lua), []], timeout: .seconds(5))
    let expected = try #require(result.arrayValue).map { $0.arrayValue ?? [] }
    var mismatches: [String] = []
    guard let grid = frame.grid(1) else {
      return Result(columns: 0, rows: 0, frame: frame, mismatches: ["there is no grid 1"])
    }
    if grid.height != expected.count || grid.width != (expected.first?.count ?? 0) {
      mismatches.append(
        "size: grid is \(grid.width) x \(grid.height), "
          + "Neovim's screen is \(expected.first?.count ?? 0) x \(expected.count)")
    }
    for row in 0..<min(grid.height, expected.count) {
      for col in 0..<min(grid.width, expected[row].count) {
        // What is shown at a screen cell is the top-most grid's cell there; with one grid
        // that is simply grid 1. The right half of a double-width character is the empty
        // string on both sides.
        let theirs = expected[row][col].stringValue ?? "<not a string>"
        let ours = Compositor.composedText(frame, row: row, col: col) ?? "<no grid>"
        if ours != theirs {
          mismatches.append("row \(row) col \(col): grid has \"\(ours)\", Neovim has \"\(theirs)\"")
        }
      }
    }
    return Result(columns: grid.width, rows: grid.height, frame: frame, mismatches: mismatches)
  }

  /// Runs the comparison and records every difference as a test failure.
  @discardableResult
  static func expectMatch(
    _ nvim: AttachedNvim, _ step: String, sourceLocation: SourceLocation = #_sourceLocation
  ) async throws -> Result {
    try await expectMatch(session: nvim.session, step, sourceLocation: sourceLocation)
  }

  @discardableResult
  static func expectMatch(
    session: UISession, _ step: String, sourceLocation: SourceLocation = #_sourceLocation
  ) async throws -> Result {
    let result = try await run(session: session)
    #expect(
      result.mismatches.isEmpty,
      "\(step): \(result.mismatches.count) mismatched cells; first: \(result.mismatches.prefix(5))",
      sourceLocation: sourceLocation)
    return result
  }
}
