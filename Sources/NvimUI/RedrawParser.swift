import MsgPack

/// Receives the UI events of a `redraw` notification, in order, as typed calls.
///
/// A method that throws `MsgPackError.limitExceeded` ends the session for that limit
/// (SPEC.md RPC-8). Events that refer to something that does not exist are for the sink to
/// ignore and log (RPC-9).
public protocol RedrawSink {
  mutating func gridResize(grid: Int, width: Int, height: Int) throws
  /// Starts one `grid_line`. Returning false skips its cells.
  mutating func gridLineBegin(grid: Int, row: Int, colStart: Int) -> Bool
  /// One entry of a `grid_line`'s cells. `hl` is nil when the entry omits it, meaning the
  /// highlight of the entry before (SPEC.md GRID-5).
  mutating func gridLineCell(text: String, hl: Int?, repeatCount: Int)
  mutating func gridLineEnd()
  mutating func gridClear(grid: Int)
  mutating func gridDestroy(grid: Int)
  mutating func gridCursorGoto(grid: Int, row: Int, col: Int)
  mutating func gridScroll(grid: Int, top: Int, bot: Int, left: Int, right: Int, rows: Int)
  mutating func flush()
  mutating func hlAttrDefine(id: Int, attributes: HighlightAttributes) throws
  mutating func defaultColorsSet(foreground: Int, background: Int, special: Int)
  mutating func modeInfoSet(cursorStyleEnabled: Bool, modes: [ModeInfo])
  mutating func modeChange(name: String, index: Int) throws
  mutating func optionSet(name: String, value: MsgPackValue) throws
  mutating func busyStart()
  mutating func busyStop()
  mutating func mouseOn() throws
  mutating func mouseOff() throws
  mutating func setTitle(_ title: String) throws
  mutating func bell() throws
  mutating func restart(address: String)
  mutating func connect(address: String)
  mutating func winPos(grid: Int, row: Int, col: Int, width: Int, height: Int)
  mutating func winFloatPos(
    grid: Int, mouseEnabled: Bool, zindex: Int, compindex: Int, row: Int, col: Int)
  mutating func winViewport(grid: Int, scrollDelta: Int)
  mutating func winViewportMargins(grid: Int, top: Int, bottom: Int, left: Int, right: Int)
  mutating func winHide(grid: Int)
  mutating func winClose(grid: Int)
  mutating func msgSetPos(grid: Int, row: Int, zindex: Int, compindex: Int)
}

/// Decodes one `redraw` notification straight from its bytes into calls on a sink, without
/// building a value tree.
///
/// The notification's parameters are a list of batches, each `[name, tuple, tuple, ...]`
/// where every tuple is one occurrence of the event `name`. An event name this parser does
/// not know is skipped whole, and parameters beyond those it reads are skipped
/// (SPEC.md PLAT-6). A known event with too few parameters, or with one of the wrong type,
/// is invalid data.
public enum RedrawParser {
  public static func parse<Sink: RedrawSink>(
    _ reader: inout MsgPackReader, into sink: inout Sink
  ) throws {
    let batchCount = try reader.readArrayHeader()
    for _ in 0..<batchCount {
      let itemCount = try reader.readArrayHeader()
      guard itemCount >= 1 else { throw MsgPackError.invalid }
      let name = try reader.readString()
      for _ in 1..<itemCount {
        try parseEvent(name, &reader, &sink)
      }
    }
  }

  private static func parseEvent<Sink: RedrawSink>(
    _ name: String, _ reader: inout MsgPackReader, _ sink: inout Sink
  ) throws {
    let count = try reader.readArrayHeader()
    /// How many of the tuple's parameters have been read; the rest are skipped at the end.
    var used = 0
    func need(_ needed: Int) throws {
      guard count >= needed else { throw MsgPackError.invalid }
    }

    switch name {
    case "grid_line":
      try need(4)
      let grid = try reader.readInt()
      let row = try reader.readInt()
      let colStart = try reader.readInt()
      if sink.gridLineBegin(grid: grid, row: row, colStart: colStart) {
        let cellCount = try reader.readArrayHeader()
        for _ in 0..<cellCount {
          let fieldCount = try reader.readArrayHeader()
          guard fieldCount >= 1 else { throw MsgPackError.invalid }
          let text = try reader.readString()
          let hl = fieldCount >= 2 ? try reader.readInt() : nil
          let repeatCount = fieldCount >= 3 ? try reader.readInt() : 1
          for _ in 0..<max(0, fieldCount - 3) { try reader.skipValue() }
          sink.gridLineCell(text: text, hl: hl, repeatCount: repeatCount)
        }
        sink.gridLineEnd()
      } else {
        try reader.skipValue()
      }
      used = 4
    case "grid_resize":
      try need(3)
      try sink.gridResize(
        grid: try reader.readInt(), width: try reader.readInt(), height: try reader.readInt())
      used = 3
    case "grid_clear":
      try need(1)
      sink.gridClear(grid: try reader.readInt())
      used = 1
    case "grid_destroy":
      try need(1)
      sink.gridDestroy(grid: try reader.readInt())
      used = 1
    case "grid_cursor_goto":
      try need(3)
      sink.gridCursorGoto(
        grid: try reader.readInt(), row: try reader.readInt(), col: try reader.readInt())
      used = 3
    case "grid_scroll":
      try need(6)
      sink.gridScroll(
        grid: try reader.readInt(), top: try reader.readInt(), bot: try reader.readInt(),
        left: try reader.readInt(), right: try reader.readInt(), rows: try reader.readInt())
      used = 6
    case "flush":
      sink.flush()
    case "hl_attr_define":
      try need(2)
      let id = try reader.readInt()
      try sink.hlAttrDefine(id: id, attributes: try readHighlight(&reader))
      used = 2
    case "default_colors_set":
      try need(3)
      sink.defaultColorsSet(
        foreground: try reader.readInt(), background: try reader.readInt(),
        special: try reader.readInt())
      used = 3
    case "mode_info_set":
      try need(2)
      let enabled = try reader.readBool()
      var modes: [ModeInfo] = []
      for _ in 0..<(try reader.readArrayHeader()) {
        modes.append(try readModeInfo(&reader))
      }
      sink.modeInfoSet(cursorStyleEnabled: enabled, modes: modes)
      used = 2
    case "mode_change":
      try need(2)
      try sink.modeChange(name: try reader.readString(), index: try reader.readInt())
      used = 2
    case "option_set":
      try need(2)
      try sink.optionSet(name: try reader.readString(), value: try reader.readValue())
      used = 2
    case "busy_start": sink.busyStart()
    case "busy_stop": sink.busyStop()
    case "mouse_on": try sink.mouseOn()
    case "mouse_off": try sink.mouseOff()
    case "set_title":
      try need(1)
      try sink.setTitle(try reader.readString())
      used = 1
    case "bell": try sink.bell()
    case "restart":
      try need(1)
      sink.restart(address: try reader.readString())
      used = 1
    case "connect":
      try need(1)
      sink.connect(address: try reader.readString())
      used = 1
    case "win_pos":
      // grid, win, start_row, start_col, width, height
      try need(6)
      let grid = try reader.readInt()
      try reader.skipValue()
      sink.winPos(
        grid: grid, row: try reader.readInt(), col: try reader.readInt(),
        width: try reader.readInt(), height: try reader.readInt())
      used = 6
    case "win_float_pos":
      // grid, win, anchor, anchor_grid, anchor_row, anchor_col, mouse_enabled, zindex,
      // compindex, screen_row, screen_col
      try need(11)
      let grid = try reader.readInt()
      for _ in 0..<5 { try reader.skipValue() }
      sink.winFloatPos(
        grid: grid, mouseEnabled: try reader.readBool(), zindex: try reader.readInt(),
        compindex: try reader.readInt(), row: try reader.readInt(), col: try reader.readInt())
      used = 11
    case "win_viewport":
      // grid, win, topline, botline, curline, curcol, line_count, scroll_delta
      try need(8)
      let grid = try reader.readInt()
      for _ in 0..<6 { try reader.skipValue() }
      sink.winViewport(grid: grid, scrollDelta: try reader.readInt())
      used = 8
    case "win_viewport_margins":
      // grid, win, top, bottom, left, right
      try need(6)
      let grid = try reader.readInt()
      try reader.skipValue()
      sink.winViewportMargins(
        grid: grid, top: try reader.readInt(), bottom: try reader.readInt(),
        left: try reader.readInt(), right: try reader.readInt())
      used = 6
    case "win_hide":
      try need(1)
      sink.winHide(grid: try reader.readInt())
      used = 1
    case "win_close":
      try need(1)
      sink.winClose(grid: try reader.readInt())
      used = 1
    case "msg_set_pos":
      // grid, row, scrolled, sep_char, zindex, compindex
      try need(6)
      let grid = try reader.readInt()
      let row = try reader.readInt()
      try reader.skipValue()
      try reader.skipValue()
      sink.msgSetPos(
        grid: grid, row: row, zindex: try reader.readInt(), compindex: try reader.readInt())
      used = 6
    default:
      break  // an event this version does not know
    }
    for _ in 0..<(count - used) { try reader.skipValue() }
  }

  private static func readHighlight(_ reader: inout MsgPackReader) throws -> HighlightAttributes {
    var attributes = HighlightAttributes()
    for _ in 0..<(try reader.readMapHeader()) {
      switch try reader.readString() {
      case "foreground": attributes.foreground = try readColor(&reader)
      case "background": attributes.background = try readColor(&reader)
      case "special": attributes.special = try readColor(&reader)
      case "reverse": attributes.reverse = try reader.readBool()
      case "bold": attributes.bold = try reader.readBool()
      case "italic": attributes.italic = try reader.readBool()
      case "strikethrough": attributes.strikethrough = try reader.readBool()
      case "underline": if try reader.readBool() { attributes.underline = .single }
      case "undercurl": if try reader.readBool() { attributes.underline = .curl }
      case "underdouble": if try reader.readBool() { attributes.underline = .double }
      case "underdotted": if try reader.readBool() { attributes.underline = .dotted }
      case "underdashed": if try reader.readBool() { attributes.underline = .dashed }
      case "blend": attributes.blend = min(100, max(0, try reader.readInt()))
      case "url": attributes.url = try reader.readString()
      default: try reader.skipValue()
      }
    }
    return attributes
  }

  /// A colour outside `0x000000...0xffffff` (Neovim uses -1 for "unset" in some modes) is
  /// read as the default colour.
  private static func readColor(_ reader: inout MsgPackReader) throws -> RGB? {
    let value = try reader.readInt()
    return (0...0xff_ffff).contains(value) ? RGB(UInt32(value)) : nil
  }

  private static func readModeInfo(_ reader: inout MsgPackReader) throws -> ModeInfo {
    var mode = ModeInfo()
    for _ in 0..<(try reader.readMapHeader()) {
      switch try reader.readString() {
      case "name": mode.name = try reader.readString()
      case "short_name": mode.shortName = try reader.readString()
      case "cursor_shape":
        switch try reader.readString() {
        case "horizontal": mode.cursorShape = .horizontal
        case "vertical": mode.cursorShape = .vertical
        default: mode.cursorShape = .block
        }
      case "cell_percentage": mode.cellPercentage = min(100, max(0, try reader.readInt()))
      case "blinkwait": mode.blinkWait = max(0, try reader.readInt())
      case "blinkon": mode.blinkOn = max(0, try reader.readInt())
      case "blinkoff": mode.blinkOff = max(0, try reader.readInt())
      case "attr_id": mode.attrID = Int32(clamping: try reader.readInt())
      default: try reader.skipValue()
      }
    }
    return mode
  }
}
