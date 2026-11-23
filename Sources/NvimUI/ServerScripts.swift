import MsgPack

/// The Lua NeoMac runs in a server. None of it is stored in the server as a file, and what
/// it defines is limited to what SPEC.md CFG-2 permits: autocommands in the group `NeoMac`
/// and functions under `_G.NeoMac`.
public enum ServerScripts {
  /// Runs an Ex command for a menu action. If the command fails, Neovim shows the error
  /// in its own message area and history; nothing is raised to the caller, so NeoMac shows
  /// no alert (SPEC.md MENU-3). Nothing is defined in the server.
  ///
  /// Returns the `nvim_exec_lua` parameters. The call's result is true when the command
  /// succeeded.
  public static func runCommand(_ command: String) -> [MsgPackValue] {
    [.string(runCommandSource), [.string(command)]]
  }

  static let runCommandSource = """
    local ok, err = pcall(vim.cmd, ...)
    if not ok then
      -- Neovim's own text for the error, without the Lua wrapping around it: the full
      -- text is long enough to wrap, and a wrapped message stops at "Press ENTER".
      local text = tostring(err)
      text = text:match("Vim%b():(.*)") or text:match("^[^:]+:%d+: (.*)") or text
      vim.api.nvim_echo({ { text } }, true, { err = true })
    end
    return ok
    """

  /// Installs the autocommands that report the current buffer to this UI (SPEC.md WIN-6).
  ///
  /// Whatever buffer an event fired for, each report describes the buffer the user is in,
  /// so writing or changing a buffer in the background cannot replace what the window
  /// shows. Installing again replaces the autocommands, and one report is sent at once for
  /// the buffer that is already current.
  ///
  /// Returns the `nvim_exec_lua` parameters. `channel` is this UI's channel id.
  public static func installBufferReports(channel: Int) -> [MsgPackValue] {
    [.string(bufferReportsSource), [.int(Int64(channel))]]
  }

  static let bufferReportsSource = """
    local channel = ...
    _G.NeoMac = _G.NeoMac or {}
    function _G.NeoMac.report_buffer(time)
      local buffer = vim.api.nvim_get_current_buf()
      if not time then
        local seconds, microseconds = vim.uv.gettimeofday()
        time = seconds + microseconds / 1000000
      end
      pcall(vim.rpcnotify, channel, "neomac_buf", {
        name = vim.api.nvim_buf_get_name(buffer),
        modified = vim.bo[buffer].modified,
        buftype = vim.bo[buffer].buftype,
        time = time,
      })
    end
    -- While an autocommand runs for a buffer that is not the current one, Neovim makes
    -- that buffer current for its duration. The report is therefore made just after the
    -- autocommand, when the buffer the user is in is current again; the time reported is
    -- still the event's. Events in one pass of the loop give one report.
    local pending = false
    local group = vim.api.nvim_create_augroup("NeoMac", { clear = true })
    vim.api.nvim_create_autocmd({ "BufEnter", "BufFilePost", "BufModifiedSet", "BufWritePost" }, {
      group = group,
      callback = function()
        if pending then
          return
        end
        pending = true
        local seconds, microseconds = vim.uv.gettimeofday()
        local time = seconds + microseconds / 1000000
        vim.schedule(function()
          pending = false
          _G.NeoMac.report_buffer(time)
        end)
      end,
    })
    _G.NeoMac.report_buffer()
    """

  /// Sets the `background` option (SPEC.md APPR-2). Returns the `nvim_set_option_value`
  /// parameters.
  public static func setBackground(dark: Bool) -> [MsgPackValue] {
    ["background", .string(dark ? "dark" : "light"), [:]]
  }
}
