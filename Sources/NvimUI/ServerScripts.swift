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

  /// Opens a file with `:drop`, its path escaped as by `fnameescape()` (SPEC.md OPEN-3,
  /// MOUSE-6). If Neovim refuses, it says why in its own message area, as for a menu
  /// command. Nothing is defined in the server.
  ///
  /// Returns the `nvim_exec_lua` parameters. The call's result is true when the file was
  /// opened.
  public static func dropFile(_ path: String) -> [MsgPackValue] {
    [.string(dropFileSource), [.string(path)]]
  }

  static let dropFileSource = """
    local ok, err = pcall(vim.cmd, "drop " .. vim.fn.fnameescape((...)))
    if not ok then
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

  /// Prepares a server that was already running for a multigrid UI, before the UI
  /// attaches.
  ///
  /// Neovim sends `win_pos` only when a window's position changes, and a window's text
  /// only where it differs from what Neovim last drew into that window's grid. When the
  /// last UI detaches, Neovim (0.12) stays in the mode that UI asked for and keeps the
  /// window grids, marked as drawn. A multigrid UI attaching after an earlier multigrid
  /// UI is therefore sent each window's grid, empty, and never told where it goes: it
  /// would show none of the windows.
  ///
  /// This puts the server back as it is before any UI has attached:
  ///
  /// 1. Attaching and detaching a Lua UI callback makes Neovim work out again which UI
  ///    extensions are in use, which with no UI attached is none.
  /// 2. Without multigrid, drawing a window makes Neovim give up the window's grid; so
  ///    every tab page is visited and drawn.
  /// 3. Entering a tab page marks its windows as moved; so every tab page is visited
  ///    once more. A window without a grid stays marked until it has one.
  ///
  /// The visits start from a tab page added for the purpose and removed again, and run
  /// with autocommands off. The attach that follows is sent every window in full, and
  /// the windows of other tab pages when the user goes to them. Nothing is defined in
  /// the server.
  ///
  /// It does nothing when a UI is attached already: that UI would see the tab pages go
  /// by, and two UIs on one server are outside what NeoMac supports.
  ///
  /// Returns the `nvim_exec_lua` parameters. The call's result is true when it was done.
  public static func prepareForMultigridAttach() -> [MsgPackValue] {
    [.string(prepareForMultigridAttachSource), []]
  }

  static let prepareForMultigridAttachSource = """
    local api = vim.api
    if #api.nvim_list_uis() > 0 then return false end
    local namespace = api.nvim_create_namespace("")
    if not pcall(vim.ui_attach, namespace, { ext_cmdline = true }, function() end) then
      return false
    end
    vim.ui_detach(namespace)

    local current = api.nvim_get_current_tabpage()
    if not pcall(vim.cmd, "noautocmd tab split") then return false end
    local added = api.nvim_get_current_tabpage()
    if added == current then return false end
    local function enter(tab)
      pcall(vim.cmd, "noautocmd tabnext " .. api.nvim_tabpage_get_number(tab))
    end
    local function visit(draw)
      for _, tab in ipairs(api.nvim_list_tabpages()) do
        if tab ~= added and tab ~= current then
          enter(tab)
          if draw then pcall(vim.cmd, "redraw!") end
        end
      end
      enter(current)
      if draw then pcall(vim.cmd, "redraw!") end
    end
    visit(true)
    enter(added)
    visit(false)
    pcall(vim.cmd, "noautocmd tabclose " .. api.nvim_tabpage_get_number(added))
    return api.nvim_get_current_tabpage() == current
    """

  /// Makes Neovim say again where the floating windows of the current tab page are, after
  /// a multigrid UI has attached to a server that was already running.
  ///
  /// The preparation before the attach cannot cover them: a floating window keeps its
  /// grid whatever the UI, so Neovim counts its position as sent the next time it draws,
  /// whether or not anyone was there to receive it. Setting a float's configuration,
  /// here to what it already is, has its position sent again. Floats in other tab pages
  /// are placed when the user goes to them. Nothing is defined in the server.
  ///
  /// Returns the `nvim_exec_lua` parameters. The call's result is the number of floats.
  public static func resendFloatPositions() -> [MsgPackValue] {
    [.string(resendFloatPositionsSource), []]
  }

  static let resendFloatPositionsSource = """
    local api = vim.api
    local count = 0
    for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
      local ok, config = pcall(api.nvim_win_get_config, win)
      if ok and config.relative ~= "" then
        pcall(api.nvim_win_set_config, win, { hide = config.hide })
        count = count + 1
      end
    end
    return count
    """

  /// Sets the `background` option (SPEC.md APPR-2). Returns the `nvim_set_option_value`
  /// parameters.
  public static func setBackground(dark: Bool) -> [MsgPackValue] {
    ["background", .string(dark ? "dark" : "light"), [:]]
  }
}
