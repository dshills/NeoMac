import Foundation
import MsgPack
import NvimRPC
import NvimTestSupport
import NvimUI
import Testing

// The behaviours SPEC.md marks as unverified, proven against the pinned Neovim.

/// The notations KEY-5 and KEY-7 emit that the plan singles out for checking.
private let notations = [
  "<C-a>", "<C-S-a>", "<D-!>", "<M-x>", "<D-π>", "<S-Tab>", "<C-Space>", "<C-Tab>",
  "<C-S-Tab>", "<C-6>", "<C-/>", "<D-.>", "<kEnter>", "<F20>",
]

/// Spike S1: Neovim accepts each notation exactly as NeoMac sends it. For every notation a
/// mapping is defined with that left-hand side; sending the same string through
/// `nvim_input` must run that mapping and no other.
@Test(.timeLimit(.minutes(1)))
func neovimAcceptsTheKeyNotationNeoMacSends() async throws {
  let (session, child) = try spawnEmbeddedNvim()
  let define = """
    local keys = ...
    vim.g.neomac_fired = {}
    for index, lhs in ipairs(keys) do
      vim.keymap.set("n", lhs, function()
        local fired = vim.g.neomac_fired
        table.insert(fired, index)
        vim.g.neomac_fired = fired
      end)
    end
    """
  _ = try await session.request(
    "nvim_exec_lua", [.string(define), [.array(notations.map { .string($0) })]])

  for (index, notation) in notations.enumerated() {
    _ = try await session.request("nvim_command", ["let g:neomac_fired = []"])
    _ = try await session.request("nvim_input", [.string(notation)])
    // Pending input is consumed before a later request is handled.
    let fired = try await session.request("nvim_eval", ["g:neomac_fired"])
    #expect(fired == [.int(Int64(index + 1))], "\(notation) ran mappings \(fired)")
  }

  // The text forms: "<lt>" types a "<", and other text is typed as it is.
  _ = try await session.request("nvim_input", ["ia<lt>b|c\\d<Esc>"])
  #expect(try await session.request("nvim_get_current_line") == "a<b|c\\d")

  session.send("nvim_command", ["qa!"])
  #expect(await child.waitForExit() == .exited(code: 0))
}

/// Waits until Neovim is at a confirmation prompt: mode `r?`.
private func waitForConfirmPrompt(_ nvim: AttachedNvim) async throws -> Bool {
  let deadline = ContinuousClock.now + .seconds(10)
  while ContinuousClock.now < deadline {
    // nvim_get_mode is answered even while Neovim waits for the user.
    let mode = try await nvim.session.rpc.request("nvim_get_mode", [], timeout: .seconds(5))
    if mode["mode"] == "r?" { return true }
    try await Task.sleep(for: .milliseconds(5))
  }
  return false
}

/// Spike S2: closing a window runs `confirm qall` as a request (PROC-11). If the user
/// cancels the prompt, the request is answered and the channel stays open; if the server
/// quits, the channel closes instead. That difference is how the app tells the two apart.
@Test(.timeLimit(.minutes(1)))
func aCancelledQuitPromptIsToldApartFromAQuit() async throws {
  let nvim = try await AttachedNvim.start()
  try await nvim.request("nvim_buf_set_lines", [0, 0, -1, false, ["unsaved text"]])

  // Cancel.
  let answered = Locked<String?>(nil)
  let closing = Task {
    do {
      _ = try await nvim.session.rpc.request("nvim_command", ["confirm qall"])
      answered.update { $0 = "result" }
    } catch let error as RPCError {
      answered.update { $0 = "error: \(error.message)" }
    } catch {
      answered.update { $0 = "closed: \(error)" }
    }
  }
  #expect(try await waitForConfirmPrompt(nvim))
  // The prompt is on the grid, where the user will read it.
  let prompt = try #require(nvim.session.takeSnapshot())
  let lines = (0..<24).map { row in
    prompt.grid(1)?.rows[row].map(\.text).joined() ?? ""
  }
  #expect(lines.contains { $0.contains("Save changes") })
  #expect(lines.contains { $0.contains("(C)ancel") })
  #expect(answered.value == nil)

  nvim.session.rpc.send("nvim_input", ["c"])
  await closing.value
  // The request was answered: Neovim did not quit.
  #expect(answered.value == "result")
  #expect(nvim.child.exitStatus == nil)
  #expect(try await nvim.request("nvim_eval", ["1+1"]) == 2)
  #expect(try await nvim.request("nvim_get_current_line", []) == "unsaved text")

  // Quit without saving ("No"): the channel closes and the process exits normally.
  let secondAnswer = Locked<String?>(nil)
  let quitting = Task {
    do {
      _ = try await nvim.session.rpc.request("nvim_command", ["confirm qall"])
      secondAnswer.update { $0 = "result" }
    } catch {
      secondAnswer.update { $0 = "\(error)" }
    }
  }
  #expect(try await waitForConfirmPrompt(nvim))
  nvim.session.rpc.send("nvim_input", ["n"])
  await quitting.value
  #expect(secondAnswer.value == "\(RPCSessionError.closed(.eof))")
  #expect(await nvim.child.waitForExit() == .exited(code: 0))
}

/// PROC-11 with nothing to save: `confirm qall` quits at once, with no prompt.
@Test(.timeLimit(.minutes(1)))
func confirmQallQuitsAtOnceWhenNothingIsModified() async throws {
  let nvim = try await AttachedNvim.start()
  await #expect(throws: RPCSessionError.closed(.eof)) {
    try await nvim.session.rpc.request("nvim_command", ["confirm qall"])
  }
  #expect(await nvim.child.waitForExit() == .exited(code: 0))
}

/// PROC-8: `:cq 3` exits with that status, and the channel closing is all the app sees.
@Test(.timeLimit(.minutes(1)))
func cquitExitsWithItsStatus() async throws {
  let nvim = try await AttachedNvim.start()
  nvim.session.rpc.send("nvim_command", ["cq 3"])
  #expect(await nvim.child.waitForExit() == .exited(code: 3))
}
