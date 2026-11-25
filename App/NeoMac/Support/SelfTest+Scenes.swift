#if DEBUG
  import AppKit
  import NvimUI

  extension SelfTest {
    private static func wait(until condition: @MainActor () -> Bool) async {
      for _ in 0..<320 where !condition() {
        try? await Task.sleep(for: .milliseconds(25))
      }
    }

    /// Splits with highlighted code, diagnostics and two floating windows over them.
    private static let windowsScene = #"""
      vim.cmd('colorscheme habamax')
      vim.o.number = true
      vim.o.relativenumber = true
      vim.o.cursorline = true
      vim.o.signcolumn = 'yes'
      vim.o.laststatus = 2
      vim.o.showtabline = 2
      local lines = {
        'local function greet(name)',
        '  -- a comment with a link: https://example.com',
        '  local message = "Hello, " .. name .. "!"',
        '  if name ~= nil and #name >= 3 then',
        '    print(message, 42, 3.14, true)',
        '  end',
        '  return { ok = true, items = { 1, 2, 3 } }',
        'end',
        '',
        '-- 日本語 한국어 中文 😀 🚀 é ñ ü e\u{301} != -> => <= ...',
        '-- ┌─┬─┐ ╔═╗ ╭─╮ ▁▂▃▄▅▆▇█ ░▒▓ ⠁⠃⠇ \u{e0b0} \u{e0b2}',
        'greet("NeoMac")',
      }
      vim.api.nvim_buf_set_lines(0, 0, -1, false, lines)
      vim.bo.filetype = 'lua'
      pcall(vim.treesitter.start, 0, 'lua')
      local ns = vim.api.nvim_create_namespace('scene')
      vim.diagnostic.config({ virtual_text = true, signs = true, underline = true })
      vim.diagnostic.set(ns, 0, {
        { lnum = 2, col = 8, end_col = 15, severity = vim.diagnostic.severity.ERROR,
          message = 'an error here' },
        { lnum = 4, col = 4, end_col = 9, severity = vim.diagnostic.severity.WARN,
          message = 'a warning' },
        { lnum = 6, col = 9, end_col = 11, severity = vim.diagnostic.severity.HINT,
          message = 'a hint' },
      })
      vim.wo.winbar = ' %f  a window bar'
      vim.cmd('vsplit')
      vim.cmd('enew')
      vim.api.nvim_buf_set_lines(0, 0, -1, false, {
        '# A heading', '', 'Some *emphasis*, some **strong** text and `code`.', '',
        '- one', '- two', '', '```lua', 'print("fenced")', '```',
      })
      vim.bo.filetype = 'markdown'
      pcall(vim.treesitter.start, 0, 'markdown')
      vim.cmd('split')
      vim.cmd('help help')
      local first = vim.api.nvim_create_buf(false, true)
      vim.api.nvim_buf_set_lines(first, 0, -1, false,
        { 'A floating window', 'with a double border', '', '  over the splits' })
      vim.api.nvim_open_win(first, false, { relative = 'editor', row = 6, col = 28, width = 34,
        height = 5, border = 'double', title = ' Float ', title_pos = 'center' })
      local second = vim.api.nvim_create_buf(false, true)
      vim.api.nvim_buf_set_lines(second, 0, -1, false,
        { 'A second float', 'rounded, and blended', 'with what is under it' })
      local window = vim.api.nvim_open_win(second, false, { relative = 'editor', row = 16,
        col = 52, width = 30, height = 4, border = 'rounded' })
      vim.wo[window].winblend = 25
      vim.o.title = true
      vim.o.titlestring = 'scene-windows'
      """#

    /// A buffer whose words complete each other, with the cursor on an empty last line.
    private static let menuScene = #"""
      vim.cmd('only')
      vim.cmd('enew!')
      vim.api.nvim_buf_set_lines(0, 0, -1, false,
        { 'alpha', 'alphabet', 'alpine', 'altitude', 'alternate', 'always', '' })
      vim.cmd('normal! G')
      vim.o.titlestring = 'scene-menu'
      """#

    /// A terminal showing colours, styles and characters, from a program that is not a
    /// shell: no startup file of the user's is read.
    private static let terminalScene = #"""
      vim.cmd('enew!')
      local e = '\27['
      local out = {}
      local function add(s) out[#out + 1] = s end
      for i = 0, 15 do add(e .. '48;5;' .. i .. 'm  ') end
      add(e .. '0m\r\n')
      for i = 16, 87 do add(e .. '48;5;' .. i .. 'm ') end
      add(e .. '0m\r\n')
      for i = 0, 71 do
        add(e .. '48;2;' .. (i * 3) .. ';' .. (255 - i * 3) .. ';160m ')
      end
      add(e .. '0m\r\n\r\n')
      add(e .. '1mbold' .. e .. '0m ' .. e .. '3mitalic' .. e .. '0m ' .. e .. '1;3mboth' .. e
        .. '0m ' .. e .. '4munderline' .. e .. '0m ' .. e .. '4:3mundercurl' .. e .. '0m '
        .. e .. '4:2mdouble' .. e .. '0m ' .. e .. '9mstrike' .. e .. '0m ' .. e .. '7mreverse'
        .. e .. '0m ' .. e .. '2mfaint' .. e .. '0m\r\n')
      add(e .. '31mred ' .. e .. '32mgreen ' .. e .. '33myellow ' .. e .. '34mblue ' .. e
        .. '35mmagenta ' .. e .. '36mcyan ' .. e .. '91mbright red ' .. e .. '92mbright green'
        .. e .. '0m\r\n\r\n')
      add('┌──────┬──────┐  ╔══════╗  ╭──────╮  ▁▂▃▄▅▆▇█ ░▒▓\r\n')
      add('│ box  │ draw │  ║ dbl  ║  │ round│  \u{e0b0}\u{e0b1}\u{e0b2}\u{e0b3} ⠁⠃⠇⡇\r\n')
      add('└──────┴──────┘  ╚══════╝  ╰──────╯\r\n\r\n')
      add('日本語 한국어 中文 😀 🚀 👍🏽 é ñ ü e\u{301} != -> => <=\r\n')
      vim.fn.jobstart({ '/usr/bin/printf', '%s', table.concat(out) }, { term = true })
      vim.o.titlestring = 'scene-terminal'
      """#

    /// Draws scenes that use what plugins use (splits, floating windows, the completion
    /// menu, the command line's menu, a terminal) and saves a picture of each for a
    /// person to look at: `scene-*.png` beside the report. What is checked here is only
    /// that each scene came up; whether it is drawn right is for the eye (SPEC.md GRID-8).
    /// - Returns: false when a scene did not come up or could not be saved.
    static func checkScenes(
      delegate: AppDelegate, directory: String, report: inout [String]
    ) async -> Bool {
      var passed = true
      func check(_ name: String, _ value: Bool) {
        report.append("\(name): \(value)")
        if !value { passed = false }
      }
      guard case .opened(let window) = await delegate.windows.open(WindowRequest()) else {
        report.append("no window for the scenes")
        return false
      }
      await wait { window.state == .attached }

      let folder = directory + "/scenes"
      try? FileManager.default.createDirectory(
        atPath: folder, withIntermediateDirectories: true)
      /// Runs a scene's script and waits for the title it sets last.
      func run(_ name: String, _ script: String) async -> Bool {
        let path = folder + "/\(name).lua"
        try? script.write(toFile: path, atomically: true, encoding: .utf8)
        window.sendForSelfTest(
          "<Cmd>luafile \(path.replacingOccurrences(of: " ", with: "\\ "))<CR>")
        await wait { window.window.title == "scene-\(name)" }
        try? await Task.sleep(for: .milliseconds(500))
        return window.window.title == "scene-\(name)"
      }
      func save(_ name: String) -> Bool {
        writeFrame(of: window, to: directory + "/scene-\(name).png")
      }

      check("scene: splits and floats came up", await run("windows", windowsScene))
      // Three windows and two floats, each a grid of its own, besides the screen's.
      check(
        "scene: every window has its grid",
        (window.view.shownSnapshot?.grids.count ?? 0) >= 6)
      check("scene: splits and floats saved", save("windows"))

      check("scene: the completion buffer came up", await run("menu", menuScene))
      window.sendForSelfTest("Aal<C-n>")
      try? await Task.sleep(for: .milliseconds(500))
      check("scene: the completion menu saved", save("menu"))
      window.sendForSelfTest("<Esc>:set fo<Tab>")
      try? await Task.sleep(for: .milliseconds(500))
      check("scene: the command line's menu saved", save("cmdline"))
      window.sendForSelfTest("<Esc>")

      check("scene: the terminal came up", await run("terminal", terminalScene))
      check("scene: the terminal saved", save("terminal"))

      window.sendForSelfTest("<Cmd>qa!<CR>")
      await wait { window.state == .closed }
      check("scene: the window closed", window.state == .closed)
      return passed
    }
  }
#endif
