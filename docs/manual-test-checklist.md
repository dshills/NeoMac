# NeoMac manual test checklist

One item per requirement id in `specs/SPEC.md` that no automated test covers (TEST-3).
Each phase of `specs/PLAN.md` adds its items here. Before a release, every item is run on
macOS 15 and on the newest released macOS, and the result recorded (TEST-4).

Format: `- [ ] REQ-ID — what to do — what must be observed`

## platform and compatibility (SPEC section 4)

- [ ] PLAT-1 — `lipo -archs NeoMac.app/Contents/MacOS/NeoMac` and the same for `Contents/Resources/nvim/bin/nvim` each print `arm64` only; `/usr/libexec/PlistBuddy -c "Print :LSMinimumSystemVersion" NeoMac.app/Contents/Info.plist` prints `15.0`; the release build launches and edits a file on macOS 15.0 and on the newest macOS.
- [ ] PLAT-2 — `project.yml` and `Package.swift` set the Swift 6 language mode with complete strict concurrency and warnings as errors; `make app` and `swift build` finish with no warning (a concurrency warning would stop the build).
- [ ] PLAT-3 — `rg "import SwiftUI" App` lists only files under `App/NeoMac/Settings/` (and, once it exists, the Acknowledgements window). The app has no storyboard or nib.
- [ ] PLAT-5 — Run `defaults write com.dshills.neomac NvimPath <path to a Neovim older than 0.12>`, then open a window — an alert states the Neovim version found, the minimum (0.12.0) and the binary's path; no editor window is left open, and `pgrep -lf <that path>` shows the old Neovim is no longer running. With the setting still in place, `neomac --wait file.txt; echo $?` prints 70 once the alert is dismissed. Afterwards `defaults delete com.dshills.neomac NvimPath`.
- [ ] PLAT-7 — Launch NeoMac from a shell with `NVIM_APPNAME=nvim-test` set, run `:terminal`, then `env | grep NVIM_APPNAME` — it prints `NVIM_APPNAME=nvim-test`. Launch without the variable — it prints nothing.

## server lifecycle (SPEC section 5)

- [ ] PROC-5 — Use a configuration whose first line is `vim.fn.input("ready? ")` and open a window — the window is visible showing the prompt; typing `y` then Return continues startup.
- [ ] PROC-8 — In an editor window run `:cq 3` — the window closes with no alert. In another, run `kill -SEGV <nvim pid>` from a shell — the failure sheet appears saying Neovim quit unexpectedly, with "signal 11" and the end of its standard error; Close closes the window.
- [ ] PROC-9 — Run `:detach` — the window closes within about 2 seconds and `pgrep nvim` still lists the process.
- [ ] PROC-10 — On any failure sheet — it is a sheet on the editor window with a one-line description, the exit code or signal when a process ended, the end of the server's standard error when there is any, and one button, Close, which closes the window.
- [ ] PROC-11 — With unsaved changes, press the window's close button — Neovim's "Save changes" prompt appears in the window. Answer Cancel — the window stays open and keeps working. Close again and answer No — the window closes. Repeat with File ▸ Close Window and with NeoMac ▸ Quit (the app does not quit when the prompt is cancelled).
- [ ] PROC-15 — Set `NvimPath` to a file that is executable but is not a program the system can run (for example a text file with the execute bit and no interpreter line) — an alert names that path with the system's error text; no editor window is left open.
- [ ] PROC-16 — Set `NvimPath` to a script that reads standard input and never writes — after 5 seconds the failure sheet names `nvim_get_api_info`; the script's process is gone within 3 seconds after that.
- [ ] PROC-6 — In an editor window with no unsaved changes run `:restart` — the same window stays open, goes blank for a moment and shows the restarted Neovim; `:echo getpid()` differs from before, `:echo g:neomac_channel` is a number, and after `:edit` of a file the title bar shows its icon. Closing the window afterwards asks about unsaved changes as before, and `pgrep nvim` shows no leftover process once it has closed. With unsaved changes, `:restart` — Neovim shows `E37` and the window carries on as before; `:write`, then `:quit` — the window closes at once, with no five-second wait and no failure sheet. `:confirm restart` with unsaved changes, answered Cancel, likewise leaves the window as it was.
- [ ] PROC-7 — Start a second Neovim with `nvim --headless --listen /tmp/second.sock`. In an editor window run `:connect /tmp/second.sock` — the window shows the second server (`:echo v:servername` is `/tmp/second.sock`), and the first server's process is still running (`pgrep nvim`; stop it by hand afterwards). `:connect /tmp/no-such.sock` — after about 5 seconds the failure sheet appears naming the address; its Close button closes the window, and NeoMac does not go back to the previous server.
- [ ] PROC-12 — With a window attached to `/tmp/second.sock` (by `:connect` or File ▸ Connect to Server…), close the window, with unsaved changes in it — it closes at once without asking, and `nvim --server /tmp/second.sock --remote-expr 1` still prints `1`. Connect again — the windows, their contents and any floating window are all shown, in single-grid and in multigrid mode, including after switching to another tab page.
- [ ] PROC-14 — File ▸ Connect to Server… prompts for an address. Enter `/tmp/second.sock` — a new editor window opens on that server. Enter a relative path such as `second.sock` with a server listening at `~/second.sock` — it connects to that. Enter `localhost:6666` with `nvim --headless --listen localhost:6666` running — it connects. Enter `/tmp/no-such.sock` — an alert shows the address and "No such file or directory", and no window is left. Cancel in the prompt does nothing.
- [ ] PROC-17 — With a window attached to `/tmp/second.sock`, File ▸ Connect to Server… with `/tmp/../tmp/second.sock` — an alert says the server is already open in another window and that window comes to the front; no second window opens. In a different editor window run `:connect /tmp/second.sock` — that window shows the failure sheet saying the server is already open in another NeoMac window.

## RPC (SPEC section 6)

- [ ] RPC-5 — Set `NvimPath` to a script that prints text to standard output — the failure sheet says "Invalid data received from Neovim".
- [ ] RPC-7 — Shrink the window to its minimum and resize it quickly many times — no alert appears, the window does not close, and the grid matches the window when resizing stops.
- [ ] RPC-8 — Set `NvimPath` to a script that writes a MessagePack array nested 65 levels deep (65 bytes `0x91`) — the failure sheet says "Neovim exceeded a NeoMac limit: nesting depth".

## grid model and UI events (SPEC section 7)

- [ ] GRID-10 — A new window's title is `NeoMac`. Run `:set title titlestring=hello` — the title becomes `hello`.
- [ ] GRID-11 — In normal mode press Escape with `:set belloff=` — the system alert sound plays. With `:set visualbell` nothing flashes.

## rendering (SPEC section 8)

- [ ] GRID-8 (visual) — With multigrid on, open two splits, a completion popup (`<C-x><C-l>` in insert mode) and a floating terminal over them — each is drawn at its position, floats above windows, and nothing is drawn outside its own area. `:set cmdheight=3` and a long `:echo` — the message area covers the windows' last rows and uncovers them afterwards. `make self-test` draws such scenes (splits with two floats, the completion menu, the command line's menu, a terminal with colours and styles) and saves them as `DerivedData/self-test/scene-*.png` to look at; that does not replace doing it by hand in a window.
- [ ] REND-4 — On a wide-gamut display (a MacBook's own, or any that System Settings lists with a P3 or HDR profile): `:hi Normal guibg=#ff0000` — the window's red is the same red as a `#ff0000` swatch in Digital Color Meter set to sRGB, or beside the same colour in Safari, not a more saturated one. The colours of a familiar colour scheme match those of a colour-managed terminal showing the same scheme.
- [ ] REND-14 — With multigrid on and the default 80 ms: `<C-e>`, `<C-y>`, `<C-d>` and the trackpad scroll the text smoothly, the old lines sliding out as the new ones slide in. With `:set winbar=hello` the window bar stays still while the text beneath it scrolls. `<C-f>` on a long file (a jump of a whole screen or more) shows the new page at once. With System Settings ▸ Accessibility ▸ Display ▸ Reduce motion on, nothing animates. With `defaults write com.dshills.neomac ScrollAnimationDuration 0`, nothing animates.
- [ ] REND-7 — With a font that has ligatures (for example Fira Code) and Ligatures on, type `a != b -> c` — `!=` and `->` are drawn as ligatures; in `a !` followed by `=` in another highlight (for instance half of it selected in visual mode) they are not joined. Turn Ligatures off — no ligatures; the text does not shift.
- [ ] REND-8 — `:vsplit`, `:split` and a bordered float (`:lua vim.api.nvim_open_win(0, false, {relative='editor', row=2, col=4, width=30, height=6, border='double'})`), at 9 pt, 13 pt and 24 pt and with `:set linespace=5` — every separator and border line is continuous with no gaps, and corners join. A Powerline-style statusline's separators span the full cell height.
- [ ] REND-13 — Drag the window's edge slowly and quickly — the text stays anchored at the top-left at its own size and is never stretched; the strip uncovered at the right and bottom is the editor's background colour. The title bar is the same colour as the editor background, also after `:colorscheme` changes it.
- [ ] REND-16 — In a buffer where a URL has a `url` highlight (for example `:help` links in a terminal buffer running `printf '\e]8;;https://example.com\e\\link\e]8;;\e\\\n'`), Command-click the link — it opens in the default browser and the cursor does not move. Command-click ordinary text — the click goes to Neovim. A link with a `file:` URL does not open.
- [ ] REND-9 — In normal mode the cursor is a block and the character under it is drawn in the cursor's foreground colour; in insert mode it is a vertical bar; after `r` it is a horizontal bar. `:set guicursor=n:hor50` gives a half-height bar.
- [ ] REND-10 — `:set guicursor=a:blinkwait700-blinkon400-blinkoff250` — the cursor blinks; moving it or typing shows it at once and blinking resumes after the wait. `:set guicursor=a:blinkon0` — it does not blink.
- [ ] REND-11 — Click another app's window — the cursor becomes a hollow block and does not blink. Run `:sleep 5` — the cursor is not drawn during the sleep, in the key window and when it is not key.
- [ ] REND-12 — With blinking off and no input, record 10 seconds in Instruments with the Points of Interest instrument — there are no `FlushToPresent` intervals.
- [ ] REND text weight — Open the same file in Terminal.app and NeoMac with the same font and size, side by side — the text is the same weight and equally sharp.

## fonts (SPEC section 9)

- [ ] FONT-1 — A new window with default settings uses the system monospaced font at 13 pt.
- [ ] FONT-3 — `:set guifont=NoSuchFont:h14` — one warning message names `NoSuchFont`; the font and the number of columns and rows do not change. `:set guifont=NoSuchFont,Menlo:h15` — Menlo at 15 pt is used and no message appears.
- [ ] FONT-4 — View ▸ Bigger and View ▸ Smaller change the font size of the frontmost window by one point each time, between 6 and 72; View ▸ Actual Size restores it. A second window is not affected, and a window opened afterwards has the Settings size.
- [ ] FONT-6 — `:set guifont=Menlo:h16`, then `:set linespace=4`, then View ▸ Bigger — each time the window's frame stays exactly where and as large as it was, and `:echo &columns &lines` reports the columns and rows that now fit.

## keyboard (SPEC section 10)

- [ ] KEY-1 — While composing with any input method, type further letters — nothing reaches the buffer until the composition is committed.
- [ ] KEY-6 — US layout, both Option keys Automatic: `:nnoremap <M-x> :echo 'meta'<CR>`, press Option-X — the mapping runs. Switch to the German layout — Option-L in insert mode inserts `@`. Set Left Option to Meta and Right Option to Compose — left Option-X runs the mapping, right Option-X inserts `≈`; holding both and pressing X runs the mapping.
- [ ] KEY-8 — While composing with an input method, press Command-W — the window's close flow starts and the input method takes no action on the key. `:nnoremap <D-j> :echo 'cmd'<CR>`, press Command-J — the mapping runs. `:inoremap <D-j> <Cmd>let g:cmd_j = 1<CR>`, then in insert mode start composing with Japanese Hiragana and press Command-J with the composition still open — `:echo g:cmd_j` later prints 1, and at the moment of the key press the composition is still on screen, underlined and unchanged, and can be carried on and committed (KEY-1). In normal mode, where Edit ▸ Copy is dimmed, press Command-C in a buffer with `:nnoremap <D-c> :echo 'leaked'<CR>` — nothing is echoed; in insert mode press Command-C — nothing is inserted.
- [ ] KEY-7 — With `:nnoremap <C-Tab> :echo 'ctab'<CR>` and likewise for `<C-S-Tab>`, `<C-Space>`, `<C-6>`, `<C-/>` and `<D-.>`, press each chord — each mapping runs.
- [ ] KEY-9 — In insert mode hold `e` — it repeats at the system key-repeat rate and no accent popup appears.
- [ ] KEY-10 — Open a 10,000-line buffer and hold `j` to the end — the cursor reaches the last line without stopping early or running on after the key is released; in Instruments the number of `KeySend` intervals equals the number of key-down events.

## text input and input methods (SPEC section 11)

- [ ] IME-1 — In insert mode press Control-Command-Space and pick an emoji; then dictate a sentence (Fn twice) — each is inserted at the cursor. Typing `<` through an input method inserts `<`, not a key name.
- [ ] IME-2 — With the Japanese Hiragana input method, type `nihon` in insert mode and do not commit — the text shows at the cursor, underlined; `:undolist` in another window of the same server shows no new entry and a `TextChangedI` autocommand has not fired. Press Return to commit — it fires once.
- [ ] IME-3 — While composing with Japanese Hiragana, press Space and use the arrow keys — they move within the candidates and the cursor in the buffer does not move. Press Escape — the composition is cancelled by the input method.
- [ ] IME-4 — While composing, and when opening the emoji picker — the candidate window and the picker appear at the cursor cell, in every split and after scrolling.
- [ ] IME-5 — Korean 2-Set: type `gksrmf`, then Option-Return and choose a Hanja — the chosen text is committed. Japanese Hiragana: type `kanji`, Space, choose the second candidate, Return — that candidate is committed. Simplified Pinyin: type `nihao`, choose a candidate with a digit — it is committed. In each case exactly the chosen text appears, once.
- [ ] IME-6 — With "Use input method in: Text-entry modes only", start composing in insert mode and press Escape — the marked text disappears, nothing is inserted, and the mode is normal. In normal mode with a CJK input method selected, `j` and `k` move the cursor without starting a composition. With "All modes", start composing in normal mode — the composition survives a mode change.
- [ ] IME-7 — US layout, Option key set to Compose: in insert mode press Option-E then E — `é` is inserted. Option-U then O — `ö`.

## mouse and trackpad (SPEC section 12)

- [ ] MOUSE-1 — With `:set mouse=a`, click in the text — the cursor moves there. With `:set mouse=`, click — nothing is sent (the cursor stays), and scrolling with the trackpad still scrolls. Press and hold in the text, run nothing, and while holding have a timer run `:set mouse=` (`:call timer_start(2000, {-> execute('set mouse=')})`), then drag and release — the selection still follows the pointer and ends at the release.
- [ ] MOUSE-2 — Drag with the left button — a visual selection follows, changing only when the pointer enters another cell. Right-click and middle-click with `:nnoremap <RightMouse> :echo 'right'<CR>` and `<MiddleMouse>` likewise — each mapping runs. Shift-click, Control-click, Option-click and Command-click with mappings for `<S-LeftMouse>`, `<C-LeftMouse>`, `<A-LeftMouse>` and `<D-LeftMouse>` — each runs.
- [ ] MOUSE-3 — With two splits and a floating window (for example a completion popup or `:lua vim.api.nvim_open_win(0, true, {relative='editor', row=3, col=10, width=30, height=5})`), click a cell in each — the cursor goes to exactly that cell, also inside the float. Click in the strip to the right of the last column or below the last row — nothing happens. Start a drag in the text and move the pointer out of the window — the selection extends to the nearest edge cell and ends where the button is released.
- [ ] MOUSE-4 — With a trackpad, scroll slowly by one cell height — the text moves by exactly one line (a debug counter of wheel steps shows one). A fast flick scrolls with momentum and stops cleanly; a second small movement after a pause does not jump. Resize the window so that a strip is left to the right of the last column, put the pointer in that strip and scroll — nothing scrolls; move the pointer back over the text and scroll — it scrolls from there, with no jump for what was scrolled over the strip (MOUSE-3).
- [ ] MOUSE-5 — With a wheel mouse, one notch scrolls at least one line, and a fast spin scrolls proportionally more.

## windows, menus and app behaviour (SPEC section 13)

- [ ] WIN-1 — Close every editor window — NeoMac keeps running with its menu bar. Click its Dock icon — a new editor window opens. Launching NeoMac while it is running does not start a second copy.
- [ ] WIN-2 — Launch NeoMac with no files — exactly one editor window opens, and `:pwd` in it is the home directory.
- [ ] WIN-3 — With no saved state (`defaults delete com.dshills.neomac LastGridColumns; defaults delete com.dshills.neomac LastGridRows`), File ▸ New Window opens a window of 120 columns by 40 rows (`:echo &columns &lines`). Resize one window, then File ▸ New Window — the new window has the resized window's columns and rows.
- [ ] WIN-5 — View ▸ Enter Full Screen and back works. With two editor windows, Window ▸ Merge All Windows makes them tabs of one window; each tab is still its own Neovim (`:echo getpid()` differs), and closing one tab does not affect the other.
- [ ] WIN-6 — `:edit` a file — its icon and name appear in the title bar (Command-click the title shows its path). Change the buffer — the close button shows the unsaved dot; `:write` clears it. `:enew`, `:help` and `:terminal` clear the icon. With two splits, `:wall` after changing the other buffer leaves the title bar on the current file. In a debug build, the log lines "neomac_buf applied … ms after the event" over a session of 50 buffer changes on a local server are all at most 100 ms. A file given on the command line shows its icon with no further action.
- [ ] MENU-1 — Every item of the table in SPEC.md MENU-1 is in the menu bar, in the menu and with the key equivalent the table gives, and does what the table says: About shows the app's version and the bundled Neovim's; Save writes the buffer; Close closes the Neovim window (asking first when there are changes); Close Window closes the editor window; Copy is enabled only with a visual selection and puts it on the clipboard; Paste inserts the clipboard's text and does nothing when the clipboard has no text; Bigger, Smaller and Actual Size change the font size.
- [ ] MENU-2 — In Settings ▸ Menu Shortcuts: change Save to ⌥⌘S — the menu shows it at once and it still works after relaunching. Remove Save's shortcut — ⌘S now reaches Neovim (`:nnoremap <D-s> :echo 'neovim'<CR>` runs). Try to give Copy the shortcut ⌃C — it is rejected with a message that a shortcut must include Command. Try to give Copy ⌘Q, then ⌘O — each is rejected naming the item that has it, and both items keep their shortcuts. Quit NeoMac and Settings… offer no Change or Remove.
- [ ] MENU-3 — In a buffer with no name, File ▸ Save — Neovim shows `E32: No file name` in its message area and NeoMac shows no alert. With unsaved changes, File ▸ Close — Neovim asks, and Cancel leaves everything as it was.
- [ ] KEY-8 (menu side) — In a debug build that logs every key-down, remove every MENU-1 key equivalent in Settings and add `:nnoremap` mappings for `<D-…>` chords that record what fired. Press Command with each letter, digit and US-layout punctuation key, with and without Shift and Option — every chord that appears in the app's log also arrives in Neovim.
- [ ] PROC-13 — With three editor windows that each have unsaved changes, NeoMac ▸ Quit — each window asks. Answer No in the first, Cancel in the second — the first window has closed, the second and third are still open, and the app has not quit. Quit again and answer No everywhere — the app quits.
- [ ] WIN-4 — Drag the window's corner — the grid follows in whole cells while dragging and afterwards (`:echo &columns &lines` matches what is visible). The window cannot be made smaller than 20 columns by 4 rows.

## opening files, environment and the CLI (SPEC section 14)

- [ ] OPEN-1 — In Finder, Open With on a `.txt` file, a `.swift` file, a file with no extension and a folder each lists NeoMac. Choosing it opens the item. `open -a NeoMac somefile` and dropping a file on the Dock icon do the same. Launching NeoMac by opening a file opens only that window, not an empty one as well (WIN-2).
- [ ] OPEN-2 — With "Open files from Finder in" at New window, select two files in one folder and open them with NeoMac — one new window, `:args` lists both, and `:pwd` is their folder. Open a folder — `:pwd` is the folder itself.
- [ ] OPEN-3 — With the setting at Frontmost window, open a file from Finder — it opens in the frontmost editor window (`:ls` shows the earlier buffers too). With no editor window open, it opens a new window. While a window shows the failure sheet, File ▸ Save, File ▸ Close, Edit ▸ Copy and Edit ▸ Paste are disabled.
- [ ] OPEN-4 — File ▸ Open… shows the standard panel; choosing several files and a folder opens them as OPEN-2 or OPEN-3 says for the current setting. Cancel does nothing.
- [ ] MOUSE-6 — Drag two files from Finder onto an editor window, one of them with a space and a `%` in its name — both open in that window in the order dragged, and the last is the current buffer.
- [ ] ENV-1 — Launch NeoMac from the Dock: `:echo $PATH` matches `echo $PATH` in a new terminal's login shell (for example it has `/opt/homebrew/bin`). From a terminal, `FOO=bar neomac` — in that window `:echo $FOO` prints `bar`.
- [ ] ENV-3 — With a login shell whose startup file runs `sleep 10` (or `exit 1`), launch NeoMac from the Dock — the first window opens after about 5 seconds and shows one warning that the shell environment could not be loaded (`:messages` has it once); a second window shows none.
- [ ] ENV-4 — With that same slow startup file, quit NeoMac and run `neomac somefile` from a terminal — the window opens without the 5-second wait and with no warning.
- [ ] CLI-1 — `ln -s /Applications/NeoMac.app/Contents/Resources/bin/neomac /usr/local/bin/neomac`, then `neomac --version` prints the app's version and `neomac --help` the synopsis.
- [ ] CLI-3 — In a project directory, `neomac src/main.c README.md` — one new window with both files (`:args`), and `:pwd` is the directory the command was run in.
- [ ] CLI-4 — Quit NeoMac, then `neomac file` — NeoMac starts and shows only that window (no empty second window). Checked also with the app in `/Applications` after a fresh download (quarantined).
- [ ] CLI-5 — `GIT_EDITOR="neomac --wait" git commit` — git waits while the message is edited and commits when the window is closed with `:wq`. `neomac --wait x; echo $?` prints `3` after `:cq 3`, `0` after `:q`. Kill the window's `nvim` with `kill -9` — the failure sheet appears, and the command returns `137` only when the sheet is closed. `:restart` in the waited-for window does not end the wait.
- [ ] CLI-6 — `neomac -- -u NONE` opens a window in which `:scriptnames` shows no user configuration.
- [ ] CLI-7 — With `nvim --headless --listen /tmp/second.sock` running, `neomac --server /tmp/second.sock` opens a window on it; from `/tmp`, `neomac --server second.sock` does too. Running it again while that window is open brings the window to the front with the "already open" alert; the command prints that the server is already open in another window and exits 69 at once, while the alert is still on the screen. `neomac --server /tmp/nothing-listens.sock` shows an alert naming that path and "No such file or directory" and opens no window; the command prints the same words and exits 69 at once, again without waiting for the alert to be dismissed. `neomac --server /tmp/second.sock file`, `--wait --server …` and `--server … -- -R` each print a usage error and exit 64.
- [ ] CLI-9 — `stat -f %Lp ~/Library/Application\ Support/NeoMac/cli.sock` prints `600`. `sudo -u nobody nc -U ~/Library/Application\ Support/NeoMac/cli.sock` cannot connect or is dropped at once and no window opens. With `~/Library/Application Support/NeoMac` made read-only before launch, NeoMac shows one alert that the command-line tool is unavailable, with the system's error text, and otherwise works.

## settings, configuration and appearance (SPEC section 15)

- [ ] SET-1 — For each row of the table in SPEC.md SET-1, change the setting in the Settings window and check its "Applies" column: font, ligatures, Option keys, input-method mode, scroll animation, appearance and background sync take effect in open windows at once; Multigrid, Neovim binary and Extra Neovim arguments affect only windows opened afterwards (an open window is unchanged); every setting survives a relaunch.
- [ ] CFG-2 — In a new window: `:autocmd NeoMac` lists only `BufEnter`, `BufFilePost`, `BufModifiedSet` and `BufWritePost`; `:lua print(vim.inspect(vim.tbl_keys(_G.NeoMac)))` lists only NeoMac's functions; `:verbose map`, `:command` and `:verbose set` show nothing set by NeoMac other than `background`.
- [ ] CFG-3 — Run `sudo fs_usage -w -f filesys NeoMac | grep -i "$HOME/.config/nvim"` during a session that opens, edits and saves files — no access by the NeoMac process appears (accesses by the `nvim` process are expected).
- [ ] APPR-1 — Settings ▸ General ▸ Appearance: System follows macOS when it switches between light and dark; Light and Dark force that appearance for every NeoMac window, including Settings.
- [ ] APPR-2 — With background sync on and no `background` in the configuration, a new window in dark appearance has `:set background?` = dark, and switching macOS to light changes it to light in every open window. A configuration that sets `background=light` keeps light at startup in dark appearance. With sync off, nothing changes it; turning sync on sets it at once.

## bundling, distribution and licensing (SPEC section 16)

- [ ] BUND-1 — `ls NeoMac.app/Contents/Resources/nvim` shows `bin`, `lib` and `share`; `:version` in a new window reports the pinned release.
- [ ] BUND-2 — `make fetch-fixtures verify-nvim` passes: the bundled Neovim has the hardened runtime, LuaJIT compiles code, and a tree-sitter parser compiled on this machine loads.
- [ ] BUND-3 — `defaults write com.dshills.neomac NvimPath /nonexistent`, then open a window — an alert names `/nonexistent`; no editor window opens and the bundled Neovim is not used. Afterwards `defaults delete com.dshills.neomac NvimPath`.
- [ ] LIC-1 — `ls NeoMac.app/Contents/Resources/Licenses` lists `neovim.txt` and one file per component of the bundled Neovim; `make license-check` passes. On the release build, `sparkle.txt` is there too.
- [ ] LIC-2 — NeoMac ▸ Acknowledgements opens a window listing every one of those components; selecting each shows its license text, readable and scrollable; the text can be selected and copied.
- [ ] LIC-3 — `scripts/release.sh` step 4 passes: every file under the bundle's `nvim/` has the same SHA-256 as in the official release archive fetched by `scripts/fetch-nvim.sh`.
- [ ] DIST-1 — `codesign -d --entitlements - NeoMac.app` shows no `com.apple.security.app-sandbox`.
- [ ] DIST-2 — On the app copied out of the released disk image: `codesign --verify --deep --strict NeoMac.app`, `spctl --assess --type execute NeoMac.app` and `xcrun stapler validate NeoMac.app` all succeed; on a second Mac or a fresh user account it opens from Finder with no Gatekeeper warning beyond the first-launch confirmation, and `make verify-nvim`'s checks pass against it (BUND-2: LuaJIT compiles, a locally built parser loads).
- [ ] DIST-3 — The release artifact is a disk image; mounting it shows `NeoMac.app`. `xcrun stapler validate NeoMac.dmg` succeeds.
- [ ] DIST-4 — (after Sparkle is added) With automatic checks on and the last check more than 24 hours ago, launching makes one request for the appcast within a minute; with the last check an hour ago, none; NeoMac ▸ Check for Updates… makes one at once whatever the setting.
- [ ] DIST-5 — With automatic checks off, a network capture (for example Little Snitch or `nettop -p <pid>`) during 10 minutes of editing shows no connection from the NeoMac process.
- [ ] DIST-6 — (after Sparkle is added) With the network off, launching shows no alert and Check for Updates… shows Sparkle's error. An update archive altered after signing is refused. With three windows of which the second has unsaved changes, choosing to install and then cancelling Neovim's prompt in the second leaves the old version running with the second and third windows open.

## performance and resource use (SPEC section 17)

- [ ] PERF-1 — `make perf-run` reports 0 frames presented and under 50 ms of CPU time for the ten idle seconds, on each display and macOS version the release is checked on. Recorded in `docs/perf-results.md`.
- [ ] PERF-2 — `make perf-run` reports the key send at or under 1 ms at the 95th percentile, over at least 1,000 keys including Command chords. Recorded in `docs/perf-results.md`.
- [ ] PERF-3 — `make perf-run` reports flush to present while typing at or under 2 refresh intervals at the 99th percentile, on the built-in display and on a 60 Hz external display. Recorded in `docs/perf-results.md`. (Not met as first measured; see that file.)
- [ ] PERF-4 — `make perf-run` reports key to the frame showing it at or under 2 refresh intervals plus 2 ms at the 95th percentile, with every typed character seen. Recorded in `docs/perf-results.md`.
- [ ] PERF-6 — `make perf-run` reports, for `<C-e>` held in the reference file, flush to present within the PERF-3 limit and the same number of keys held, inputs sent and lines scrolled. Also by hand with the fastest Key Repeat setting: holding `<C-e>` for 20 seconds scrolls smoothly and stops at once on release. Recorded in `docs/perf-results.md`. (Flush to present not met as first measured.)
- [ ] PERF-7 — `make perf-run` reports `neomac` on the reference file to its first frame at or under 400 ms at the 95th percentile over 20 runs. Recorded in `docs/perf-results.md`.
- [ ] PERF-8 — `make perf-run` reports a footprint at or under 200 MB after scrolling the reference file to its end; `footprint -p <NeoMac pid>` by hand agrees. Recorded in `docs/perf-results.md`.
- [ ] PERF-9 — Profile a release build with the Points of Interest instrument while typing and scrolling — `KeySend`, `DecodeApply`, `FlushToPresent` and `KeyToPresent` intervals appear.

## testing and release readiness (SPEC section 18)

- [ ] TEST-1 — `make release-check` passes with no test skipped: the unit tests need no display and cover MessagePack decoding, RPC framing, the limits, the grid model, key translation, `guifont` parsing and command-line parsing.
- [ ] TEST-3 — `scripts/requirements-coverage.py --check` passes: `docs/requirements-coverage.md` is up to date and every requirement has an automated test or an item in this checklist.
- [ ] TEST-4 — Before a release: `make release-check` passes; every item of this checklist is ticked on macOS 15 and on the newest released macOS; `docs/perf-results.md` records PERF-1 to PERF-8 as met, with the hardware model and the display's refresh rate.
