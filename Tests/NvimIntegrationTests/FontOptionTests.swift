import Foundation
import MsgPack
import NeoMacRender
import NvimRPC
import NvimTestSupport
import NvimUI
import Testing

// FONT-3 and FONT-5 against a real Neovim: what its option events lead to.

/// Applies the font options Neovim has reported since the last call, as the app does, and
/// returns the messages it was told to show.
private func applyOptions(
  from nvim: AttachedNvim, to selection: inout FontSelection
) async throws -> [String] {
  var messages: [String] = []
  for queued in nvim.session.events.drain() {
    guard case .optionChanged(let option) = queued.event else { continue }
    let outcome: FontSelection.Outcome
    switch option {
    case .guifont(let value): outcome = selection.setGuifont(value)
    case .linespace(let value): outcome = selection.setLinespace(Double(value))
    }
    if case .unavailable(let message) = outcome {
      messages.append(message)
      try await nvim.request("nvim_echo", [[[.string(message), "WarningMsg"]], true, [:]])
    }
  }
  return messages
}

@Test(.timeLimit(.minutes(1)))
func anUnavailableGuifontGivesOneMessageAndKeepsTheFontAndGrid() async throws {
  let nvim = try await AttachedNvim.start()
  var selection = FontSelection(settingsFamily: "", settingsSize: 13)
  // Whatever the options are at attach is not a change.
  _ = try await ScreenCompare.expectMatch(nvim, "after attach")
  _ = try await applyOptions(from: nvim, to: &selection)
  let family = selection.fontSet.familyName
  let metrics = CellMetrics(fontSet: selection.fontSet, linespace: selection.linespace, scale: 2)

  try await nvim.command("set guifont=NoSuchFont:h14")
  let after = try await ScreenCompare.expectMatch(nvim, "after setting guifont")
  let messages = try await applyOptions(from: nvim, to: &selection)
  // Exactly one message, naming the font.
  #expect(messages.count == 1)
  #expect(messages.first?.contains("NoSuchFont") == true)
  let shown = try await nvim.request("nvim_exec2", ["messages", ["output": true]])
  let text = shown["output"]?.stringValue ?? ""
  #expect(text.components(separatedBy: "NoSuchFont").count - 1 == 1)

  // The font in use and the grid are as they were.
  #expect(selection.fontSet.familyName == family)
  #expect(
    CellMetrics(fontSet: selection.fontSet, linespace: selection.linespace, scale: 2) == metrics)
  #expect(after.columns == 80 && after.rows == 24)

  // A font that is installed is taken, with no message.
  try await nvim.command("set guifont=Menlo:h16")
  try await ScreenCompare.expectMatch(nvim, "after a usable guifont")
  #expect(try await applyOptions(from: nvim, to: &selection).isEmpty)
  #expect(selection.fontSet.familyName == "Menlo")
  #expect(selection.fontSet.size == 16)
  #expect(await nvim.quit() == .exited(code: 0))
}

@Test(.timeLimit(.minutes(1)))
func aNegativeLinespaceLeavesTheCellHeightAsItIsWithNone() async throws {
  let nvim = try await AttachedNvim.start()
  var selection = FontSelection(settingsFamily: "", settingsSize: 13)
  _ = try await ScreenCompare.expectMatch(nvim, "after attach")
  _ = try await applyOptions(from: nvim, to: &selection)
  let plain = CellMetrics(fontSet: selection.fontSet, linespace: selection.linespace, scale: 2)

  try await nvim.command("set linespace=4")
  try await ScreenCompare.expectMatch(nvim, "linespace 4")
  _ = try await applyOptions(from: nvim, to: &selection)
  #expect(selection.linespace == 4)
  #expect(
    CellMetrics(fontSet: selection.fontSet, linespace: selection.linespace, scale: 2).cellHeight
      == plain.cellHeight + 8)

  try await nvim.command("set linespace=-3")
  try await ScreenCompare.expectMatch(nvim, "linespace -3")
  _ = try await applyOptions(from: nvim, to: &selection)
  #expect(selection.linespace == 0)
  #expect(
    CellMetrics(fontSet: selection.fontSet, linespace: selection.linespace, scale: 2) == plain)
  #expect(await nvim.quit() == .exited(code: 0))
}
