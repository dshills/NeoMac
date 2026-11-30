# NeoMac 1.0 Specification

Status: Draft 19 (2026-11-30)
Informative background: `reports/Native Swift Neovim GUI for Mac.md`

## 1. Purpose

NeoMac is a native macOS application, written in Swift, that acts as a graphical front end for Neovim. Neovim runs as a separate process and does all editing; NeoMac draws the screen Neovim describes, sends it keyboard and mouse input, and provides the macOS behaviour around it (windows, menus, file opening, text input, updates).

This section is informative. Release 1.0 concentrates on four areas, each of which has numbered requirements below: text input (sections 10 and 11), opening files from Finder and the command line (section 14), input-to-display latency (section 17), and idle resource use (section 17).

The key words MUST and MUST NOT are used as defined in RFC 2119 (the Internet Engineering Task Force's definition of requirement key words). Every MUST and MUST NOT is a 1.0 release requirement. Sections 4 through 17 are the requirements; section 18 gives the acceptance criteria.

## 2. Definitions

| Term | Meaning |
|---|---|
| Server | A Neovim process that NeoMac is attached to as a UI. |
| Spawned server | A server NeoMac started as a child process with `nvim --embed`. |
| External server | A server NeoMac did not start, reached by Unix socket path or `host:port`. |
| Owned server | A spawned server, or a server that replaced an owned server in the same editor window through a `restart` event. A server reached through a `connect` event, PROC-14 or CLI-7 is not owned. |
| Editor window | One macOS window attached to exactly one server. |
| Grid | A rectangular array of cells that Neovim describes through `grid_*` UI events. |
| Cell | One grid position: a text string (one grapheme cluster, or empty for the right half of a double-width character) and a highlight id. |
| Flush | The `flush` UI event, which marks a consistent screen state. |
| Mode | The mode name most recently received in a `mode_change` UI event. Before the first `mode_change` after an attach, the mode is `normal`. |
| Text-entry mode | Any of the modes `insert`, `replace`, `cmdline_normal`, `cmdline_insert`, `cmdline_replace`, `terminal`. |
| Direct key | A key event sent to Neovim as key notation without passing through the macOS input method (see KEY-2). |
| Refresh interval | 1 / (the current refresh rate of the display the window is on). |
| CLI | The `neomac` command-line tool shipped inside the app bundle. |
| Reference machine | An Apple Silicon Mac with an M1 chip or newer, on AC power, with Low Power Mode off. |
| Reference file | A text file of 10,000 lines, where line n (counting from 1) is n as a 6-digit zero-padded decimal number, one space, and 73 `x` characters (80 characters per line, 810,000 bytes with newlines). |
| Reference config | Neovim started with `--clean`, a 200-column by 60-row grid, the default font at 13 pt. |

### 2.1 Abbreviations and requirement id prefixes

| Abbreviation | Meaning |
|---|---|
| API | Application programming interface; here, Neovim's RPC API |
| ASCII | The 7-bit American Standard Code for Information Interchange character set |
| CLI | Command-line interface; here, the `neomac` tool |
| CPU | Central processing unit |
| EdDSA | Edwards-curve Digital Signature Algorithm, the signature scheme Sparkle uses for updates |
| GUI | Graphical user interface |
| HTTPS | Hypertext Transfer Protocol Secure |
| IME | Input method editor: the macOS facility for composing text such as Chinese, Japanese and Korean |
| JSON | JavaScript Object Notation |
| MiB | Mebibyte: 1,048,576 bytes |
| NUL | The byte with value 0 |
| RFC | Request for Comments, the document series of the Internet Engineering Task Force |
| RPC | Remote procedure call; here, MessagePack-RPC, the protocol Neovim speaks to its UIs |
| TCP | Transmission Control Protocol |
| UI | User interface |
| URL | Uniform resource locator |
| UTF-8 | The 8-bit Unicode Transformation Format |
| ADDR, FILE, NVIM_ARG | Placeholders in the CLI synopsis (CLI-2) |
| US, ABC | Names of macOS keyboard layouts |
| `CR`, `BS`, `Esc`, `Del` and the other names in KEY-4 | Neovim's names for keys |
| U+XXXX | A Unicode code point in hexadecimal |

Requirement ids have the form PREFIX-number. The prefixes are: PLAT (platform), PROC (server process lifecycle), RPC, GRID (grid model), REND (rendering), FONT, KEY (keyboard), IME, MOUSE, WIN (windows), MENU, OPEN (file opening), ENV (environment), CLI, SET (settings), CFG (Neovim-side configuration), APPR (appearance), BUND (bundling), DIST (distribution), LIC (licensing), PERF (performance), TEST.

## 3. Scope

### 3.1 In scope for 1.0

Sections 5 through 17 define the complete 1.0 feature set.

### 3.2 Non-goals for 1.0

NeoMac 1.0 MUST NOT depend on any of the following, and none is required for release:

1. Intel Macs, and macOS versions earlier than 15.0.
2. Mac App Store distribution and the App Sandbox.
3. Externalized messages, command line, popup menu, tabline or wildmenu (`ext_messages`, `ext_cmdline`, `ext_popupmenu`, `ext_tabline`, `ext_wildmenu`). Neovim draws these in its grids.
4. Images or graphics inside grids.
5. Window transparency, background blur, float shadows, and the `blend` highlight attribute. Floating windows are drawn opaque.
6. Cursor movement animation. The only animation is scroll animation (REND-14).
7. Externally positioned windows (`win_external_pos`). A grid placed by this event is not displayed.
8. VoiceOver access to grid contents. (Menus, alerts and the Settings window use standard controls and are accessible by default.)
9. A file browser, sidebars, or any editing UI that Neovim does not draw.
10. Restoring windows from a previous run of the app.
11. A Caps Lock indicator.
12. Sharing one server between two NeoMac windows.
13. A user-facing RPC command set for Neovim configuration to control NeoMac beyond what CFG-1 through CFG-3 define.
14. Pinch-to-zoom, Force Touch lookup, and Services menu integration.

## 4. Requirements: platform and compatibility

PLAT-1 through PLAT-3, REND-1 and DIST-4 name specific technologies (Swift, AppKit, Metal, Core Text, Sparkle). These are deliberate product constraints, not incidental implementation detail: the product is defined as a native Swift Mac app, and the research behind this specification selected these technologies.

- **PLAT-1** NeoMac MUST run on macOS 15.0 and later on Apple Silicon (arm64). The app binary and the bundled Neovim are arm64 only.
- **PLAT-2** NeoMac MUST be written in Swift using the Swift 6 language mode with strict concurrency checking enabled, and MUST build with zero concurrency warnings.
- **PLAT-3** The application shell (app lifecycle, windows, menus, the editor view) MUST be AppKit. SwiftUI MUST NOT be used outside the Settings window and the Acknowledgements window.
- **PLAT-4** NeoMac MUST support servers whose `api_level` (from `nvim_get_api_info`) is 14 or higher (Neovim 0.12.0 and later). 1.0 is verified against Neovim 0.12.x.
- **PLAT-5** When the server's `api_level` is below 14, NeoMac MUST NOT attach. It MUST show an alert stating the detected Neovim version, the minimum supported version (0.12.0), and the path of the binary or the address of the server, and MUST NOT leave an empty editor window open. NeoMac MUST close its connection to that server. If the server is a spawned server that is NeoMac's child process, NeoMac MUST terminate that process; any other server MUST be left running. For `neomac --wait` the refusal counts as a failure (CLI-5).
- **PLAT-6** NeoMac MUST ignore UI events whose names it does not recognise and MUST ignore extra trailing parameters on events it does recognise.
- **PLAT-7** NeoMac MUST NOT set or modify the `NVIM_APPNAME` environment variable. If it is present in the environment used to start a server (ENV-1), it is passed through unchanged.

## 5. Requirements: server lifecycle

- **PROC-1** Each editor window MUST be attached to at most one server at a time. A window is attached to no server only during a handover (PROC-6, PROC-7) or while it shows the failure sheet (PROC-10). NeoMac MUST NOT attach a second editor window to a server address that another editor window is attached to (PROC-17). While an editor window is attached to no server, keyboard and mouse input in it MUST be discarded: it is sent to no server and is not kept for the next one (such key-down events result in no input, so KEY-10 does not apply to them). Marked text that exists when the window ceases to be attached to a server MUST be discarded without being sent. At a handover (PROC-6, PROC-7) NeoMac MUST carry nothing it received from the previous server into the attachment to the new one: grids, highlight definitions, default colours, mode information and the cursor position are discarded; the mode is `normal` again until a `mode_change` (section 2); the mouse counts as disabled until a `mouse_on`; the cursor is not hidden by an earlier `busy_start`; the window title is `NeoMac` until a `set_title` (GRID-10); the represented file and the document-edited indicator are cleared until WIN-6 sets them; a button press in progress is forgotten, so that no `drag` or `release` is sent for it; and scroll accumulation (MOUSE-4) and any scroll animation are discarded. Until the first flush of the new server, the editor view keeps showing the last frame presented for the previous one. The font in use (FONT-2, FONT-4, FONT-5) stays until the new server reports `guifont` or `linespace`.
- **PROC-2** A spawned server MUST be started as `<nvim> --embed <extra-args> <cli-args> <files>` where `<nvim>` is chosen by BUND-3, `<extra-args>` is the "Extra Neovim arguments" setting split on whitespace, `<cli-args>` are the arguments after `--` on the CLI (CLI-6), and `<files>` are the paths to open. Its working directory is set by OPEN-2 or CLI-3 and its environment by ENV-1.
- **PROC-3** Before calling `nvim_ui_attach`, NeoMac MUST, in this order: (a) call `nvim_get_api_info` and apply PLAT-5; (b) set the global variables in CFG-1; (c) for a spawned server only, set the `background` option per APPR-2 (a); (d) call `nvim_set_client_info` with name `NeoMac`, the app version, and type `ui`. For a spawned server these steps happen before Neovim loads the user's configuration, because Neovim started with `--embed` does not load it until `nvim_ui_attach`. For an external server the configuration has already loaded; the same steps are performed at attach time and no ordering relative to the configuration is required.
- **PROC-4** NeoMac MUST call `nvim_ui_attach` with `rgb = true`, `ext_linegrid = true`, and `ext_multigrid` equal to the value the Multigrid setting (SET-1) had when the editor window was opened. That value is fixed for the life of the window: every later attach in the same window (after a `restart` or `connect`, PROC-6 and PROC-7) uses it, whatever the setting is by then, and a change to the setting affects only windows opened afterwards. No other `ext_*` option is enabled.
- **PROC-5** From the moment `nvim_ui_attach` is sent, the editor window MUST be visible and MUST accept keyboard input. (Rationale: prompts raised while the user's configuration loads need an answer.)
- **PROC-6** When a `restart` event with a `listen_addr` is received, NeoMac MUST wait for the current channel to close, then connect to `listen_addr` and repeat PROC-3 and PROC-4 in the same editor window. If the connection is not established within 5 seconds of the channel closing, NeoMac MUST show the failure sheet in PROC-10. The wait for the channel to close has no time limit, and that is intended: a `restart` event announces a restart and does not promise one. Neovim sends it before it tries to quit, and quitting can be refused (unsaved changes) or cancelled at a prompt, after which the server carries on and nothing listens at `listen_addr`. Until the channel closes, the editor window stays attached to the current server and behaves as if no event had been received. The announcement stands until the first of these: the channel closes, which starts the handover above; a later `restart` event, which replaces it; a `connect` event (PROC-7); or the server reporting that it is no longer exiting. To learn the last, NeoMac MUST read the server's `v:exitreason` after a `restart` event, again at intervals of at most 1 second while its value is not empty, and MUST withdraw the announcement when the value is empty. A channel that closes when no announcement stands is handled by PROC-8 and PROC-9.
- **PROC-7** When a `connect` event with a `server_addr` is received, NeoMac MUST first close its connection to the previous server (Neovim has already detached the UI when it sends this event), then connect to `server_addr` and repeat PROC-3 and PROC-4 in the same editor window. If the new connection is not established within 5 seconds, NeoMac MUST show the failure sheet in PROC-10; the window is then attached to no server and NeoMac MUST NOT reconnect to the previous one. NeoMac MUST NOT terminate the previous server's process. A relative socket path in `server_addr`, or in the `listen_addr` of PROC-6, is resolved against the working directory in which the editor window's spawned server was started (PROC-2), or against the user's home directory when the window was opened on an external server (PROC-14, CLI-7).
- **PROC-8** When the channel closes with no preceding `restart` or `connect` event:
  - if the server was spawned and exits normally (any exit code) within 2 seconds of the channel closing, the editor window MUST close with no alert;
  - if the server was spawned and is terminated by a signal within 2 seconds of the channel closing, NeoMac MUST show the failure sheet in PROC-10;
  - if the server was external (including an owned server that is not NeoMac's child process because it replaced a spawned server through `restart`), the editor window MUST close with no alert.
- **PROC-9** If, with no preceding `restart` or `connect` event, a spawned server's process is still running 2 seconds after its channel closes (for example after `:detach`), the editor window MUST close and NeoMac MUST leave the process running. PROC-8 and PROC-9 do not apply when NeoMac itself closed the connection because of an error (RPC-5, RPC-8, PROC-16); in those cases the window stays open showing the failure sheet. They also do not apply to a channel that closes as part of a `restart` or `connect` handover; in a handover the window stays open (PROC-6, PROC-7) and the previous process is left alone.
- **PROC-10** The failure sheet is a sheet on the editor window showing: a one-line description of the failure, the exit code or signal number when a process ended, and the last 4096 bytes of the server's standard error when available. It has one button, Close, which closes the window.
- **PROC-11** Closing an editor window attached to an owned server (close button, File ▸ Close Window, or app quit) MUST execute `confirm qall` in that server. The window closes only when the server's channel closes. If the user cancels Neovim's confirmation prompt, the window MUST stay open.
- **PROC-12** Closing an editor window attached to a server that is not owned MUST detach the UI (`nvim_ui_detach`), close the connection, and close the window without quitting the server.
- **PROC-13** Quitting the app MUST apply PROC-11 or PROC-12 to every editor window that is attached to a server; an editor window attached to no server (PROC-1) closes immediately, both on quit and when the user closes it. If the user cancels the confirmation prompt in any window, the app MUST NOT terminate, and windows on owned servers that have not exited stay open. A window attached to a server that is not owned has by then been detached and closed under PROC-12; it stays closed and its server is left running.
- **PROC-14** File ▸ Connect to Server… MUST prompt for an address (a Unix socket path or `host:port`; a relative socket path is resolved against the user's home directory) and open a new editor window attached to that external server. A connection fails when the operating system reports an error while connecting, or when the connection has not been established within 5 seconds of the attempt starting. A connection failure MUST be reported in an alert that includes the address and the system error text (for the time limit, a statement that the connection timed out), and no editor window is left open.
- **PROC-15** If a spawned server's process cannot be started (the operating system reports an error from process creation), NeoMac MUST show an alert naming the binary path and the system error text, and MUST NOT leave an editor window open.
- **PROC-16** If any call in PROC-3 returns an RPC error, or receives no response within 5 seconds, or `nvim_ui_attach` returns an RPC error, NeoMac MUST close the connection, terminate the server if it was spawned, and show the failure sheet in PROC-10 naming the call that failed. No time limit applies to the response to `nvim_ui_attach` itself.
- **PROC-17** Two addresses are the same when, after resolving a Unix socket path to an absolute path with symbolic links resolved, or lower-casing the host of a `host:port`, the strings are equal. If the address in PROC-6, PROC-7, PROC-14 or CLI-7 is the same as the address of a server already attached to another NeoMac editor window, NeoMac MUST NOT attach. This check is by address only: one server reached through two different addresses (for example `localhost:6666` and `127.0.0.1:6666`) is not detected, and Neovim then treats the two windows as two UIs on one server (non-goal 12). For PROC-14 and CLI-7 it MUST show an alert stating that the server is already open in another window and bring that window to the front. For PROC-6 and PROC-7 it MUST show the failure sheet in PROC-10.

## 6. Requirements: RPC

- **RPC-1** NeoMac MUST speak MessagePack-RPC over the spawned server's standard input and output, over a Unix domain socket, and over TCP.
- **RPC-2** NeoMac MUST answer every RPC request the server sends. Requests for methods NeoMac does not implement MUST receive an error response with the message `Unknown method: <name>`.
- **RPC-3** NeoMac MUST continue to process incoming requests and notifications while one of its own requests is awaiting a response.
- **RPC-4** Keyboard and mouse input MUST be sent without waiting for the response to any earlier message. If writing a message to the server's connection fails, NeoMac MUST NOT send that message again; it MUST close the connection and treat the channel as closed by the server (PROC-6 when a restart has been announced, otherwise PROC-8 and PROC-9).
- **RPC-5** If the incoming byte stream is not valid MessagePack-RPC, NeoMac MUST close the connection and show the failure sheet in PROC-10 with the description "Invalid data received from Neovim". The same applies to a `redraw` notification in which an event that NeoMac implements (GRID-1, GRID-2) has fewer parameters than Neovim's UI protocol defines for that event at `api_level` 14, or has a parameter whose MessagePack type is not the one the protocol defines. Events NeoMac does not recognise and extra trailing parameters are not invalid data (PLAT-6), and neither is an event that is well formed but refers to something that does not exist (RPC-9).
- **RPC-6** All events in one `redraw` notification MUST be applied in the order received. Screen state MUST be presented to the user only as of a `flush` event; a frame MUST NOT show a state between two flushes.
- **RPC-7** After a successful attach, an RPC error returned for a request NeoMac sent (for example `nvim_ui_try_resize`, or setting `background` under APPR-2) MUST be logged and MUST NOT show an alert, close the window, or be retried. MENU-3 covers errors from menu actions.
- **RPC-8** NeoMac MUST enforce the limits in the table below on data received from a server. When a limit is exceeded, NeoMac MUST close the connection and show the failure sheet in PROC-10 with the description "Neovim exceeded a NeoMac limit: <limit name>", where the limit name is the text in the first column. NeoMac MUST detect an over-limit string or binary from its declared length, without first buffering or allocating that amount. Message size is checked as bytes arrive: NeoMac MUST stop reading and apply this requirement as soon as the bytes buffered for one incomplete message exceed the limit. Data within the limits MUST NOT be rejected under this requirement.

| Limit name | Maximum |
|---|---|
| nesting depth | 64 levels of nested MessagePack arrays and maps |
| string size | 67,108,864 bytes (64 MiB) in one MessagePack string or binary value |
| message size | 268,435,456 bytes (256 MiB) in one RPC message |
| grid size | 4,096 columns and 2,048 rows in one grid |
| total cells | 4,194,304 cells summed over all grids of one server |
| grid count | 4,096 grids of one server |
| highlight count | 262,144 highlight ids defined by one server |
| pending events | 4,096 `set_title`, `option_set`, `mode_change`, `bell`, `mouse_on` and `mouse_off` events received since the last `flush`, counting every such event received |

- **RPC-9** A UI event that refers to a row or column outside its grid, or to a grid that does not exist, MUST be ignored and logged, and MUST NOT close the connection or change any grid. `grid_resize` is exempt from the second condition: a `grid_resize` naming a grid that does not exist creates that grid. A highlight id on a cell, or an `attr_id` in `mode_info_set`, that no `hl_attr_define` has defined is not an error: it MUST be treated as highlight id 0 (for a cell, the default colours and no attributes; for the cursor, the default colours swapped, REND-9) until it is defined, from when GRID-7 applies.

## 7. Requirements: grid model and UI events

- **GRID-1** NeoMac MUST implement these events: `grid_resize`, `grid_line`, `grid_clear`, `grid_destroy`, `grid_cursor_goto`, `grid_scroll`, `flush`, `hl_attr_define`, `default_colors_set`, `mode_info_set`, `mode_change`, `option_set`, `busy_start`, `busy_stop`, `mouse_on`, `mouse_off`, `set_title`, `bell`, `restart`, `connect`.
- **GRID-2** When multigrid is enabled, NeoMac MUST also implement: `win_pos`, `win_float_pos`, `win_hide`, `win_close`, `msg_set_pos`, `win_viewport`, `win_viewport_margins`.
- **GRID-3** A cell's text MUST be kept and drawn complete, as received: a base character together with every combining character that follows it in the cell. Cell text of any length, including text longer than 31 bytes of UTF-8, MUST be kept and drawn as received, without truncation or error. How cell text is held in memory is not specified.
- **GRID-4** A cell with empty text that follows a cell with non-empty text MUST be treated as the right half of a double-width character.
- **GRID-5** `grid_line` repeat counts and omitted highlight ids (meaning "same as the previous cell in this event") MUST be honoured.
- **GRID-6** Cells that use default foreground, background or special colours MUST be redrawn with the new colours when `default_colors_set` is received, without waiting for Neovim to resend them.
- **GRID-7** A highlight id that is redefined by a later `hl_attr_define` MUST take effect for all cells that carry that id at the next flush.
- **GRID-8** With multigrid enabled, non-floating window grids MUST be drawn at the positions given by `win_pos`; floating window grids MUST be drawn at the `screen_row`/`screen_col` given by `win_float_pos`, in ascending `compindex` order, on top of non-floating grids; the message grid MUST be drawn at the row given by `msg_set_pos`, in its `compindex` order.
- **GRID-9** A grid that has received `win_hide` MUST NOT be drawn until a later `win_pos` or `win_float_pos` for it. A grid that has received `win_close` or `grid_destroy` MUST be discarded.
- **GRID-10** `set_title` MUST set the editor window's title. Before any `set_title` is received the title is `NeoMac`.
- **GRID-11** `bell` MUST play the system alert sound. `visual_bell` MUST be ignored.
- **GRID-12** `option_set` MUST be handled for `guifont` (FONT-2) and `linespace` (FONT-5). Other options MUST be ignored.

## 8. Requirements: rendering

- **REND-1** Grids MUST be drawn with Metal. Glyphs MUST be shaped and rasterized with Core Text. NeoMac MUST NOT have a second, non-Metal renderer.
- **REND-2** Cell width and height MUST each be a whole number of device pixels, so that adjacent cell backgrounds meet with no gap or overlap at any backing scale factor. Both are worked out in device pixels: the font's measurements, which are in points, are multiplied by the window's backing scale factor and then rounded. They MUST be worked out again whenever that scale factor changes (REND-15), for example when the window moves to a display with another scale. The cell width is the advance width of the letter `M` in the face that draws a cell whose highlight is neither bold nor italic (the regular face, unless `guifont` asks for bold or italic, FONT-2), rounded to the nearest whole pixel, with exactly half a pixel rounded up. The cell height is the sum of that face's ascent, descent and leading and the `linespace` value (FONT-5), rounded up to the next whole pixel when it is not already whole. Each is at least 1 pixel.
- **REND-3** These highlight attributes MUST be rendered: `foreground`, `background`, `special`, `reverse`, `bold`, `italic`, `strikethrough`, `underline`, `undercurl`, `underdouble`, `underdotted`, `underdashed`. Underline styles use the `special` colour, or the foreground colour when `special` is not set.
- **REND-4** Colour values from Neovim MUST be interpreted as sRGB.
- **REND-5** Bold and italic MUST use the matching face of the font family when one exists. When none exists, bold MUST be drawn with the regular face and italic MUST be drawn with a synthetic slant.
- **REND-6** A grapheme with no glyph in the configured font MUST be drawn with a font chosen by the Core Text cascade list for that font. Colour emoji MUST be drawn in colour and occupy two cells.
- **REND-7** When the Ligatures setting is on and the font in use defines a ligature for a sequence of characters, that ligature MUST form when the sequence occupies adjacent cells in the same grid row with the same highlight id, and MUST NOT form across cells with different highlight ids. A font that defines no ligatures renders identically with the setting on or off. When the setting is off, no ligatures form.
- **REND-8** Characters U+2500 through U+259F (box drawing and block elements) and U+E0B0 through U+E0B3 (Powerline separators) MUST be drawn procedurally, filling the cell exactly, so that lines in adjacent cells connect with no visible gap at every font size and `linespace` value.
- **REND-9** The cursor MUST be drawn with the shape (`block`, `horizontal`, `vertical`), `cell_percentage` and `attr_id` given by `mode_info_set` for the current mode. An `attr_id` of 0 means the cursor uses the default colours swapped. The character under a block cursor MUST be drawn in the cursor's foreground colour. Before any `mode_info_set` has been received, while the last `mode_info_set` gave `cursor_style_enabled` as false, and when the current mode has no entry in the list, the cursor MUST be drawn as a block in the default colours swapped and MUST NOT blink.
- **REND-10** The cursor MUST blink using `blinkwait`, `blinkon` and `blinkoff` from `mode_info_set` when all three are non-zero, and MUST NOT blink otherwise. Blinking restarts from the `blinkwait` phase whenever the cursor moves or a key is sent.
- **REND-11** The cursor MUST be hidden between `busy_start` and `busy_stop`, whether or not the editor window is the key window. Outside that interval, when the editor window is not the key window, a block-shaped outline MUST be drawn in place of the cursor and it MUST NOT blink.
- **REND-12** A new frame MUST be presented only when at least one of these has occurred since the last presented frame: a flush that changed visible state, a cursor blink phase change, a scroll animation step, a change in input-method marked text, a window resize, the editor window becoming or ceasing to be the key window, or a change of backing scale factor, font or appearance.
- **REND-13** During a live window resize, existing content MUST stay anchored to the top-left corner at its original size (no stretching), and the area not covered by a grid MUST be filled with the default background colour. The window background, including under the title bar, MUST be the default background colour from `default_colors_set`.
- **REND-14** Scroll animation: when multigrid is enabled, the Scroll animation duration setting D is greater than 0, the macOS "Reduce motion" accessibility setting is off, and a `win_viewport` event reports a `scroll_delta` d with 0 < |d| ≤ the window grid's height, then at the next flush the scrolled region of that window MUST be displayed offset vertically by d rows (showing the rows that were visible before the scroll) and the absolute value of the offset MUST decrease monotonically to 0 over D milliseconds. Rows and columns identified by `win_viewport_margins` MUST NOT move. When |d| is greater than the window grid's height, or any condition above is false, the new content MUST be shown without animation. When several `win_viewport` events for the same window arrive before one flush, their `scroll_delta` values are summed and the sum is treated as d. When a qualifying scroll arrives while an animation for the same window is in progress, the new starting offset is the remaining offset plus d and the D-millisecond period restarts; if the absolute value of that sum exceeds the window grid's height, the animation ends and the new content is shown without animation. A change to the Scroll animation duration setting, or to "Reduce motion", applies to scrolls that arrive after the change. An animation in progress when the duration changes to another value greater than 0 MUST run to its end over the duration it started with. An animation in progress when the duration becomes 0, or when "Reduce motion" is turned on, MUST end at once: the next presented frame shows the content in its final place.
- **REND-15** When the window moves to a display with a different backing scale factor, glyphs MUST be re-rasterized at the new scale before the next presented frame.
- **REND-16** A cell whose highlight has a `url` attribute and whose URL scheme is `http`, `https` or `mailto` MUST open that URL in the default handler on Command-click, and that click MUST NOT be sent to Neovim. The drag and release that follow such a click MUST NOT be sent either. URLs with any other scheme MUST NOT be opened, and the click is sent to Neovim normally. When a URL with one of the three schemes cannot be opened (its text is not a valid URL, or macOS reports that opening it failed, as it does when no application handles the scheme), NeoMac MUST play the system alert sound once and MUST NOT show an alert or a Neovim message; the click, its drag and its release are still not sent to Neovim, and NeoMac does not try again.

## 9. Requirements: fonts

- **FONT-1** The default font is the system monospaced font at 13 pt. The Settings window lets the user choose any installed fixed-pitch font family and a size from 6 to 72 pt. When the saved family is not installed (for example it was removed after it was chosen), editor windows MUST use the system monospaced font at the saved size, and NeoMac MUST NOT show an alert or a Neovim message about it. The saved family MUST be kept as it is: the Settings window shows it as the selected font, marked as not installed, and an editor window uses it again from the next time the window's font is worked out with the family installed (when a window opens, or when the font or size setting changes).
- **FONT-2** When Neovim reports a non-empty `guifont`, it overrides the Settings font for that editor window. The value is a comma-separated list of entries `Name[:hSIZE][:b][:i]`, where underscores in `Name` stand for spaces and SIZE is a decimal point size. The first entry whose family is installed is used. An omitted size means the Settings font size. A size outside 6 to 72 pt is clamped to that range. An entry that does not match this form (for example an empty name, or a size that is not a decimal number) is treated as naming an unavailable family. The flags `:b` and `:i` add bold and italic to every cell of that editor window, on top of what the cell's highlight asks for: with `:b` a cell whose highlight is not bold is drawn as a bold cell and an italic one as bold italic; with `:i` a cell that is not italic is drawn as an italic cell and a bold one as bold italic; with both, every cell is bold italic. A highlight cannot take away what a flag adds. The face for each cell is then chosen as REND-5 says, with its fallbacks, and the cell size is measured from the face that draws cells with neither attribute (REND-2). The fields after the name may appear in any order; a flag given twice counts once, and when a size is given more than once the last one is used. When Neovim later reports an empty `guifont`, the override ends and that editor window uses the Settings font and size again.
- **FONT-3** When `guifont` is non-empty and no entry names an installed family, NeoMac MUST keep the font currently in use and MUST show one Neovim message (via `nvim_echo` with the `WarningMsg` highlight) listing the unavailable names.
- **FONT-4** Each editor window has a size adjustment: a number of points, 0 when the window opens, that is added to the size given by FONT-1/FONT-2. The size in use is that sum, clamped to the 6 to 72 pt range. View ▸ Bigger and View ▸ Smaller MUST change the frontmost editor window's adjustment so that its size in use goes up or down by 1 pt, stopping at 72 pt and 6 pt; at the limit the item does nothing. View ▸ Actual Size MUST set the adjustment to 0, which restores the size given by FONT-1/FONT-2. The adjustment belongs to that window only and is not saved. A change to the size given by FONT-1/FONT-2 (the Settings font size changes, or `guifont` begins to override, changes its size or ceases to override) MUST leave the adjustment as it is, so the size in use becomes the new size plus the adjustment, clamped: a window made 2 pt bigger while the Settings size is 13 pt shows 15 pt, and 18 pt once the Settings size is changed to 16 pt.
- **FONT-5** The `linespace` option value (a number of points, possibly fractional) MUST be added to the cell height, then rounded per REND-2. A `linespace` value below 0 is treated as 0.
- **FONT-6** After any change to the font, font size, or `linespace`, NeoMac MUST keep the window's size in points and call `nvim_ui_try_resize` with the number of whole columns and rows that now fit.

## 10. Requirements: keyboard

- **KEY-1** While the input method has marked text, NeoMac MUST NOT send key input to Neovim, with two exceptions: input that the input method directs (IME-3), and a Command chord that is not assigned to a menu item, which is sent as KEY-8 requires. A Command chord, whether it is sent to Neovim or triggers its menu item, MUST NOT itself commit, discard or otherwise change the marked text; the marked text stays until the input method changes it, IME-6 discards it, the window ceases to be attached to a server (PROC-1), or the window closes.
- **KEY-2** A key-down event is a direct key when any of these holds: (a) Control or Command is held; (b) Option is held and the Option key on that side is acting as Meta (KEY-6); (c) the key is one of the named keys in KEY-4; (d) the mode is not a text-entry mode and the "Use input method in" setting is "Text-entry modes only". All other key-down events are passed to the macOS text input system (section 11). A direct key that is not a named key (KEY-4) and for which the current keyboard layout produces no character with the Shift state held, and with Option held when Option is left to the layout (KEY-6), has no notation under KEY-3 or KEY-5 and MUST NOT be sent to Neovim as a direct key; the 英数 and かな keys of a Japanese keyboard are examples. With Command held, such a key is discarded: it is not sent and not offered to the input method. Without Command, it is passed to the macOS text input system as a key that is not direct is, in every mode and under either value of the "Use input method in" setting, and whatever the input system produces for it is handled as section 11 specifies.
- **KEY-3** A direct key with no modifier other than Shift, and which is not a named key, MUST be sent as the character the key produces in the current keyboard layout with Shift applied, with `<` sent as `<lt>`. A dead key in this situation MUST send its base character immediately, without composition.
- **KEY-4** Named keys and their Neovim names: Return `CR`; keypad Enter `kEnter`; Tab `Tab`; Escape `Esc`; Delete (backspace) `BS`; Forward Delete `Del`; arrows `Up` `Down` `Left` `Right`; `Home`; `End`; `PageUp`; `PageDown`; Help/Insert `Insert`; F1 through F20 as `F1`…`F20`; keypad digits `k0`…`k9`; keypad operators `kPlus` `kMinus` `kMultiply` `kDivide` `kPoint` `kEqual`. A named key with no modifiers is sent as `<Name>`.
- **KEY-5** Any other direct key MUST be sent as `<` + modifier prefixes + key name + `>`, where:
  - prefixes appear in the order `C-` (Control), `S-` (Shift), `M-` (Option), `D-` (Command); `C-` and `D-` are present when that modifier is held, `S-` follows the Shift rule below, and `M-` is present only when Option is held and the Option key on that side is acting as Meta (KEY-6);
  - for a named key, the key name is its name from KEY-4, and `S-` is included when Shift is held;
  - for any other key, the key name is the character the key produces in the current layout with Shift applied and with Control and Command ignored; Option is also ignored when that Option key is acting as Meta, and is applied when it is acting as Compose (a dead key yields its base character); if the resulting character is an ASCII letter (a to z, A to Z) it is sent in lower case and `S-` is included when Shift is held; otherwise `S-` is omitted;
  - the characters `<`, `\`, `|` and space are named `lt`, `Bslash`, `Bar` and `Space`.
  Examples: Control-A → `<C-a>`; Control-Shift-A → `<C-S-a>`; Command-Shift-1 on a US layout → `<D-!>`; Option-as-Meta + X → `<M-x>`; Command-Option-as-Compose-P on a US layout → `<D-π>`; Shift-Tab → `<S-Tab>`; Control-Space → `<C-Space>`.
- **KEY-6** Left Option and Right Option each have a setting with values Automatic, Meta and Compose. Meta makes Option a modifier sent as `M-`. Compose leaves Option to the keyboard layout (for example Option-U as a dead key). Automatic means Meta when the current keyboard layout's input source id is `com.apple.keylayout.US` or `com.apple.keylayout.ABC`, and Compose otherwise. The default for both sides is Automatic. When both Option keys are held and one is acting as Meta and the other as Compose, the event is treated as Meta.
- **KEY-7** Unless assigned to a menu item (KEY-8), these chords MUST reach Neovim as specified even though AppKit does not deliver them as ordinary key-down events: Control-Tab `<C-Tab>`, Control-Shift-Tab `<C-S-Tab>`, Control-Space `<C-Space>`, Control-6 `<C-6>`, Control-/ `<C-/>`, Command-. `<D-.>`.
- **KEY-8** A Command chord that is assigned to a menu item (MENU-2) MUST trigger that menu item and MUST NOT be sent to Neovim. A Command chord not assigned to any menu item MUST be sent to Neovim as `D-` notation, except a chord on a key that has no notation, which is discarded (KEY-2). This rule takes precedence over KEY-1 and IME-3: a key-down event with Command held is never offered to the input method, whether or not marked text exists; it triggers its menu item when assigned and is sent to Neovim otherwise, and it leaves any marked text as it is (KEY-1). A Command chord assigned to a menu item that is disabled at that moment (for example Edit ▸ Copy outside the visual modes, or File ▸ Save under OPEN-3) is consumed: the item's action MUST NOT be performed and the chord MUST NOT be sent to Neovim. KEY-8 applies to key-down events that macOS delivers to NeoMac. Chords that macOS consumes before any application receives them (for example Command-Tab, and Command-Space while it is assigned to Spotlight) never reach NeoMac and are outside this requirement.
- **KEY-9** Holding a key MUST repeat it at the system key-repeat rate. The press-and-hold accent popup MUST NOT appear in an editor window.
- **KEY-10** Every key-down event that is sent to Neovim as key input under this section or section 11 (a direct key, text the input method commits, or a key the input method hands back under IME-3) MUST produce exactly one `nvim_input` call, in the order the events occurred. A key-down that triggers a menu item (KEY-8) is not key input and is outside this rule: the chord itself is not sent, and the item's action makes the calls MENU-1 gives for it, which for Edit ▸ Paste is one `nvim_paste` call and no `nvim_input` call. The requests that File ▸ Save, File ▸ Close, Edit ▸ Copy and Edit ▸ Paste make to the window's server and the `nvim_input` calls of key-downs MUST be written to that server in the order in which the events that caused them occurred. NeoMac MUST NOT drop or coalesce key-down events, including at the maximum system key-repeat rate. The result of `nvim_input` (the number of bytes Neovim accepted) is not awaited (RPC-4) and NeoMac MUST NOT resend input on the basis of it.

## 11. Requirements: text input and input methods

- **IME-1** The editor view MUST implement `NSTextInputClient`. Committed text from the input method (including text from the emoji picker and dictation) MUST be sent to Neovim with `nvim_input`, with `<` sent as `<lt>`.
- **IME-2** Marked (uncommitted) text MUST be drawn by NeoMac over the grid, starting at the cursor cell, underlined, and MUST NOT be sent to Neovim or change any buffer until committed. It is drawn on the cursor's row of the cursor's grid only, left to right, in the default foreground colour on the default background colour, covering what the grid shows in those cells, and the cursor is not drawn while marked text exists. Each character takes one cell, or two when it is a double-width character or an emoji; a line break, a tab or any other control character takes one cell and is drawn as a blank cell. The part the input method reports as selected has an underline twice as thick as the rest. Marked text does not wrap and does not scroll: when a character would extend past the last column of the grid, that character and every character after it are not drawn, nothing is drawn on any other row or outside the grid, and the grid and the window do not change size. What is not drawn is still part of the composition and is committed with the rest (IME-1).
- **IME-3** While marked text exists, all key-down events MUST be offered to the input method first, except those with Command held (KEY-8). A key-down the input method does not use comes back to NeoMac as a command, through `doCommand(by:)`, and is then sent to Neovim as follows. Text the input method commits during the same key-down (IME-1) and what is sent for the commands that come back during it go in one `nvim_input` call (KEY-10), in the order in which the input method produced them.
  - When the key-down is a named key (KEY-4), or has Control held, or has Option held with the Option key on that side acting as Meta (KEY-6), and has a notation (KEY-2), it MUST be sent in the notation KEY-4 and KEY-5 give for that key and its modifiers, whatever the command is, and once only, however many commands come back for that key-down; the table below is not used for it. So Control-N pressed while a Korean syllable is being composed is sent as `<C-n>`, although macOS names it `moveDown:`, and Shift-Return is sent as `<S-CR>`.
  - For any other key-down, each command that comes back, and likewise a command that arrives while no key-down is being handled, MUST be sent as the input the table below gives for the command's selector. A selector that is not in the table produces no input, no sound and no message.

  | Selector | Input |
  |---|---|
  | `insertNewline:`, `insertLineBreak:`, `insertNewlineIgnoringFieldEditor:` | `<CR>` |
  | `insertTab:`, `insertTabIgnoringFieldEditor:` | `<Tab>` |
  | `insertBacktab:` | `<S-Tab>` |
  | `deleteBackward:` | `<BS>` |
  | `deleteForward:` | `<Del>` |
  | `cancelOperation:`, `complete:` | `<Esc>` |
  | `moveLeft:`, `moveBackward:` | `<Left>` |
  | `moveRight:`, `moveForward:` | `<Right>` |
  | `moveUp:` | `<Up>` |
  | `moveDown:` | `<Down>` |
  | `moveToBeginningOfLine:`, `moveToLeftEndOfLine:`, `scrollToBeginningOfDocument:` | `<Home>` |
  | `moveToEndOfLine:`, `moveToRightEndOfLine:`, `scrollToEndOfDocument:` | `<End>` |
  | `pageUp:`, `scrollPageUp:` | `<PageUp>` |
  | `pageDown:`, `scrollPageDown:` | `<PageDown>` |
- **IME-4** `firstRect(forCharacterRange:actualRange:)` MUST return the screen rectangle of the cursor cell, so candidate windows and the emoji picker appear at the cursor.
- **IME-5** `selectedRange`, `markedRange`, `attributedSubstring(forProposedRange:actualRange:)` and `firstRect` MUST return values that are consistent with one another for the same call sequence. Verification: Korean 2-Set input with Hanja conversion, Japanese Hiragana input with candidate selection, and Simplified Pinyin input each commit the selected text correctly.
- **IME-6** The "Use input method in" setting has values "Text-entry modes only" (default) and "All modes". With "Text-entry modes only", key events in other modes bypass the input method (KEY-2 d), apart from a key that produces no character (KEY-2), so no key that produces a character begins marked text in those modes. Marked text that begins in such a mode all the same (from a key that produces no character, or from input that is not a key-down, such as dictation) is composed and committed as IME-1 to IME-5 specify. If the mode changes to a non-text-entry mode while marked text exists, the marked text MUST be discarded without being sent. With "All modes", a mode change MUST NOT discard marked text. Changing the setting to "Text-entry modes only" while marked text exists and the mode is not a text-entry mode MUST discard the marked text without sending it; any other change to the setting leaves marked text as it is.
- **IME-7** Dead-key composition in text-entry modes MUST work (for example Option-E then E inserts `é` on a US layout when that Option key is set to Compose).

## 12. Requirements: mouse and trackpad

- **MOUSE-1** Mouse button and drag events MUST be sent with `nvim_input_mouse` only while the mouse is enabled (after `mouse_on`, before `mouse_off`), with one exception: when a press was sent while the mouse was enabled, the `drag` and `release` events for that press MUST still be sent after a `mouse_off`. Scroll events are sent regardless.
- **MOUSE-2** Left, right and middle buttons MUST be sent as `left`, `right`, `middle` with actions `press`, `drag` and `release`. A `drag` is sent only when the pointer moves to a different cell. Held Shift, Control, Option and Command are sent as modifiers `S`, `C`, `A` and `D`.
- **MOUSE-3** The grid, row and column sent MUST identify the cell under the pointer, so that a left click on a visible buffer cell moves the Neovim cursor to that cell, including inside floating windows. A button press at a point that is not over any grid cell (for example the padding left by REND-13) MUST NOT be sent. Once a press has been sent, `drag` and `release` events for that button MUST be sent even when the pointer is outside every grid or outside the window, using the grid of the press and the row and column of that grid's cell nearest to the pointer. If the grid of a press is discarded (GRID-9) while the button is still held, no further `drag` event is sent for that press, and its `release` MUST still be sent when the button is released, with the grid of the press and row 0, column 0, so that Neovim's record of the held button ends. A scroll step (MOUSE-4, MOUSE-5) MUST be sent with the grid, row and column of the cell under the pointer at the time of the scroll event that produced it. A step produced while the pointer is over no grid cell MUST NOT be sent and is discarded; it is not sent later. Accumulation under MOUSE-4 goes on wherever the pointer is.
- **MOUSE-4** Scrolling with precise deltas (trackpad, Magic Mouse) MUST accumulate the delta in points per axis. Each time the vertical accumulation reaches one cell height, one `wheel` `up` or `down` step is sent and one cell height is subtracted; horizontally, one cell width per `left` or `right` step. The remainder is discarded when the gesture and its momentum phase end. When one scroll event produces steps on both axes, under this requirement or MOUSE-5, all of its vertical steps MUST be sent first, followed by all of its horizontal steps.
- **MOUSE-5** Scrolling with non-precise deltas (a wheel mouse) MUST send, per event and axis, a number of steps equal to the absolute delta rounded up to a whole number, and never more than 100 steps per axis for one event; steps beyond 100 are discarded. The order of the steps of one event is given in MOUSE-4.
- **MOUSE-6** Dropping one or more files from Finder onto an editor window MUST execute `drop <path>` in that server for each file, in order, with each path escaped as by `fnameescape()`.

## 13. Requirements: windows, menus and app behaviour

- **WIN-1** NeoMac is a single-instance app. It keeps running when the last editor window closes. Activating the app with no editor windows open (for example clicking its Dock icon) MUST open a new editor window.
- **WIN-2** Launching the app without files opens one new editor window as defined by WIN-3 (working directory: the user's home directory). Launching it by opening files (OPEN-1) or through the CLI opens only the windows those requests create.
- **WIN-3** File ▸ New Window MUST open an editor window with a new spawned server whose working directory is the user's home directory. New windows start at 120 columns by 40 rows, or at the size of the most recently resized editor window when one has been recorded.
- **WIN-4** During and after a window resize, NeoMac MUST call `nvim_ui_try_resize` with the whole number of columns and rows that fit the content area, whenever that number changes. Both values have a minimum of 20 columns and 4 rows; the window cannot be made smaller.
- **WIN-5** Editor windows MUST support native full screen and macOS window tabbing (Window ▸ Merge All Windows and the tab bar). Each native tab remains a separate editor window with its own server.
- **WIN-6** The editor window's represented file (proxy icon) MUST be the file of the current buffer in the current Neovim window, and its document-edited indicator MUST reflect that buffer's `modified` option. Both MUST update within 100 ms of Neovim's `BufEnter`, `BufFilePost`, `BufModifiedSet` and `BufWritePost` events. A buffer with no file name, or a non-file buffer (`buftype` not empty), clears the represented file.
- **MENU-1** The menu bar MUST contain the items in the table below with the given default key equivalents.

| Menu ▸ Item | Default key | Action |
|---|---|---|
| NeoMac ▸ About NeoMac | none | Standard About panel with version and bundled Neovim version |
| NeoMac ▸ Acknowledgements | none | LIC-2 |
| NeoMac ▸ Check for Updates… | none | DIST-4 |
| NeoMac ▸ Settings… | ⌘, | Opens the Settings window |
| NeoMac ▸ Hide NeoMac / Hide Others / Show All | ⌘H / ⌥⌘H / none | Standard |
| NeoMac ▸ Quit NeoMac | ⌘Q | PROC-13 |
| File ▸ New Window | ⌘N | WIN-3 |
| File ▸ Open… | ⌘O | OPEN-4 |
| File ▸ Connect to Server… | none | PROC-14 |
| File ▸ Save | ⌘S | Executes `write` in the frontmost window's server |
| File ▸ Close | ⌘W | Executes `confirm quit` in the frontmost window's server |
| File ▸ Close Window | ⇧⌘W | PROC-11 / PROC-12 |
| Edit ▸ Copy | ⌘C | Sends `"+y`; enabled only when the mode is `visual` or `visual_select` |
| Edit ▸ Paste | ⌘V | Calls `nvim_paste` with the pasteboard's string, `crlf = true`, `phase = -1`; does nothing when the pasteboard has no string |
| View ▸ Bigger / Smaller / Actual Size | ⌘= / ⌘- / ⌘0 | FONT-4 |
| View ▸ Enter Full Screen | ⌃⌘F | Standard |
| Window ▸ Minimize / Zoom / tabbing items / window list | ⌘M / none | Standard |

- **MENU-2** The Settings window MUST let the user change or remove the key equivalent of every item in MENU-1 except Quit NeoMac and Settings…. The items it lists are exactly these twenty, each with a key equivalent of its own even where MENU-1 puts several on one row: About NeoMac, Acknowledgements, Check for Updates…, Hide NeoMac, Hide Others, Show All, New Window, Open…, Connect to Server…, Save, Close, Close Window, Copy, Paste, Bigger, Smaller, Actual Size, Enter Full Screen, Minimize and Zoom. The window-tabbing items and the entries of the window list are put in the menu bar by macOS: they are not listed in the Settings window, their key equivalents are whatever macOS gives them and cannot be changed in NeoMac, and nothing about them is saved. A removed or reassigned chord becomes available to Neovim per KEY-8. Changes take effect immediately and persist across launches. A key equivalent MUST include the Command modifier; a chord without Command MUST be rejected with an inline message. Assigning a chord that is already the key equivalent of another MENU-1 item (including Quit NeoMac and Settings…) MUST be rejected with an inline message naming the conflicting item, leaving both items unchanged. The same holds for a chord that is, at the moment of assigning, the key equivalent of an item macOS has put in the menu bar: it MUST be rejected with an inline message naming that item.
- **MENU-3** An error raised by Neovim while executing a menu action (for example `write` on an unnamed buffer) is shown by Neovim in its own message area; NeoMac MUST NOT show an alert for it.

## 14. Requirements: opening files, environment and the CLI

### 14.1 Finder and Launch Services

- **OPEN-1** NeoMac MUST declare itself an editor for `public.text`, `public.source-code`, `public.script` and `public.data` content types (rank Alternate) and for folders, so that it appears in Finder's Open With menu, and MUST handle open requests from Finder, the Dock, and `open -a`.
- **OPEN-2** With the "Open files from Finder in" setting at "New window" (default), one open request MUST create one new editor window whose spawned server receives all the request's files as arguments. The working directory is the folder itself when the first item is a folder, and otherwise the folder containing the first file.
- **OPEN-3** With the setting at "Frontmost window", the files MUST be opened in the frontmost editor window by executing `drop <path>` for each file, in order, with each path escaped as by `fnameescape()`. When there is no editor window, or the frontmost editor window is attached to no server (PROC-1), OPEN-2 applies. The menu items in MENU-1 whose action goes to a server (File ▸ Save, File ▸ Close, Edit ▸ Copy, Edit ▸ Paste) are disabled while the frontmost editor window is attached to no server and while there is no editor window. File ▸ Close Window and View ▸ Bigger, Smaller and Actual Size are disabled while there is no editor window.
- **OPEN-4** File ▸ Open… MUST show the standard open panel allowing multiple files and folders, and then behave as an open request under OPEN-2 or OPEN-3.

### 14.2 Environment

- **ENV-1** The environment for a spawned server is: the caller's environment when the window is created by the CLI (CLI-3); otherwise the captured login environment (ENV-2).
- **ENV-2** The captured login environment is obtained once per app launch by running `<shell> -l -i -c '/usr/bin/env -0'`, where `<shell>` is the login shell in the user's account record (falling back to `/bin/zsh` when the record has none), and parsing the NUL-separated `NAME=value` output. Records whose NAME does not match `[A-Za-z_][A-Za-z0-9_]*` are ignored. The capture succeeds when the shell exits with status 0 within the time limit and the parsed records include `PATH`; anything else is a failure (ENV-3). The run has a 5-second time limit, after which the shell process is terminated. The capture MUST complete or time out before the first spawned server that needs it is started.
- **ENV-3** If the capture fails or times out, NeoMac MUST use its own process environment, and MUST show one Neovim message in the first editor window (via `nvim_echo` with the `WarningMsg` highlight) stating that the shell environment could not be loaded.
- **ENV-4** NeoMac MUST NOT run the login shell capture for windows created by the CLI.

### 14.3 Command-line tool

- **CLI-1** The CLI executable is at `NeoMac.app/Contents/Resources/bin/neomac`. It is installed by symlinking that path into a directory on the user's `PATH`.
- **CLI-2** Synopsis: `neomac [--wait|-w] [--server ADDR] [--help|-h] [--version|-V] [FILE...] [-- NVIM_ARG...]`.
- **CLI-3** `neomac [FILE...]` MUST open one new editor window with a spawned server whose working directory is the CLI's working directory, whose environment is the CLI's environment, and whose file arguments are the given paths. Relative paths are resolved against the CLI's working directory. With no files, the window opens with no file arguments.
- **CLI-4** If NeoMac is not running, the CLI MUST launch it and proceed once it is ready. If the app has not accepted the request within 10 seconds, the CLI exits with status 69 and a message on standard error.
- **CLI-5** Without `--wait`, the CLI MUST exit with status 0 as soon as the app has accepted the request. With `--wait`, the CLI MUST block until the editor window it created closes. Its exit status is determined by the last server the window was attached to and how that attachment ended, regardless of when the window itself closes: a spawned server that exited normally → its exit status; a spawned server that PROC-8 found terminated by a signal → 128 + the signal number (reported when the user closes the failure sheet); any other failure sheet (RPC-5, RPC-8, PROC-6, PROC-7, PROC-16, PROC-17) or a PLAT-5 refusal → 70, and the status stays 70 whatever becomes of the server's process afterwards, including when NeoMac itself terminates it (PROC-16, PLAT-5); otherwise (PROC-9, or an external server, including an owned server that is not NeoMac's child process, whose exit status NeoMac cannot observe) → 0. A `restart` or `connect` event does not end the wait, because the window stays open.
- **CLI-6** Arguments after `--` MUST be passed to Neovim unchanged (PROC-2).
- **CLI-7** `--server ADDR` MUST open a new editor window attached to the external server at ADDR and cannot be combined with files, `--wait`, or `--`. Combining them is a usage error. A relative socket path in ADDR is resolved by the CLI against its working directory before it is sent. If the connection to ADDR fails (as PROC-14 defines a failure), NeoMac MUST create no editor window, MUST show the alert PROC-14 requires, and MUST send a `rejected` reply (CLI-10) whose `message` includes the address and the same error text as that alert. If ADDR is the same as the address of a server already attached to an editor window (PROC-17), NeoMac MUST create no editor window, MUST do what PROC-17 requires, and MUST send a `rejected` reply whose `message` states that the server is already open in another window. In both cases the CLI prints the message to standard error and exits with status 69 (CLI-11). The `accepted` reply is sent once the connection is established and the editor window has been created; a failure after that (PLAT-5, PROC-16) is reported as those requirements say and not to the CLI, which has already exited with status 0.
- **CLI-8** `--help` prints the synopsis and exits 0. `--version` prints the app version and exits 0. A usage error prints a message to standard error and exits 64.
- **CLI-9** The CLI and the app MUST communicate over the Unix domain socket `~/Library/Application Support/NeoMac/cli.sock`, created by the app with permissions `0600`. The app MUST reject connections from processes whose effective user id differs from its own. At launch the app MUST remove any existing file at that path before creating the socket. If the socket cannot be created, NeoMac MUST show one alert stating that the command-line tool is unavailable, with the system error text, and MUST otherwise continue to run normally.
- **CLI-10** Each message on that socket is a 4-byte big-endian unsigned length followed by that many bytes of UTF-8 JSON holding one object. The CLI sends exactly one request object, with these fields:

| Field | Type | Meaning |
|---|---|---|
| `protocol` | integer | Protocol version; 1 for NeoMac 1.0 |
| `action` | string | `open` (CLI-3) or `connect` (CLI-7) |
| `wait` | boolean | True when `--wait` was given |
| `cwd` | string | The CLI's working directory (absolute path) |
| `env` | object of string to string | The CLI's environment |
| `files` | array of strings | Absolute file paths; empty when none |
| `nvim_args` | array of strings | Arguments after `--`; empty when none |
| `server` | string | ADDR for `connect`; empty for `open` |

  The app replies with one of: `{"type":"accepted"}` once the editor window has been created; `{"type":"rejected","protocol":N,"message":"..."}` when it will not act on the request (CLI-12) or cannot create the editor window (BUND-3, PROC-15, CLI-7), where N is the app's protocol version. When an alert reports why the window was not created, `message` is that alert's text. A reply MUST be sent as soon as its outcome is known: NeoMac MUST send a `rejected` reply before showing the alert for the same failure, and MUST NOT wait for the user to dismiss any alert before replying. When `wait` is true the app later sends `{"type":"closed","status":N}` when the window closes, with N computed per CLI-5, and then closes the connection.
- **CLI-11** The CLI maps replies to exit statuses as follows: `accepted` without `--wait` → 0; `closed` → its `status`; `rejected` → 69, printing `message` to standard error, and when the reply's `protocol` differs from the CLI's own the message printed MUST name both versions; the connection closing before `accepted` → 69; the connection closing after `accepted` but before `closed` when waiting → 69.
- **CLI-12** A frame length greater than 16,777,216 bytes, a frame that is not valid UTF-8 JSON, a request that lacks a field in CLI-10 or has a field of the wrong type, an `action` other than `open` or `connect`, a `connect` request with `wait` true or with non-empty `files` or `nvim_args` or an empty `server`, an `open` request with a non-empty `server`, a `cwd`, file path or socket-path `server` that is not absolute, or a `protocol` other than the app's own version MUST cause the app to send a `rejected` reply stating the reason and close the connection without creating a window. A connection that closes before a complete request frame arrives is discarded with no other effect. A reply that the CLI cannot parse as one of the three reply objects MUST cause the CLI to exit with status 69 and a message on standard error.

## 15. Requirements: settings, configuration and appearance

- **SET-1** The Settings window MUST provide these settings with these defaults, stored in the app's user defaults:

| Setting | Values | Default | Applies |
|---|---|---|---|
| Font family and size | FONT-1 | System monospaced, 13 pt | Immediately, all windows |
| Ligatures | on/off | on | Immediately, all windows |
| Left Option key / Right Option key | Automatic, Meta, Compose | Automatic | Immediately |
| Use input method in | Text-entry modes only, All modes | Text-entry modes only | Immediately |
| Scroll animation duration | 0–300 ms (0 = off) | 80 ms | Immediately |
| Multigrid | on/off | on | New windows (PROC-4) |
| Neovim binary | empty (bundled) or a file path | empty | New windows |
| Extra Neovim arguments | text | empty | New windows |
| Open files from Finder in | New window, Frontmost window | New window | Immediately |
| Appearance | System, Light, Dark | System | Immediately |
| Sync `background` with appearance | on/off | on | Immediately |
| Automatically check for updates | on/off | on | Immediately |
| Menu key equivalents | MENU-2 | MENU-1 | Immediately |

- **CFG-1** As step (b) of PROC-3 (which for a spawned server is before the user's Neovim configuration is loaded), NeoMac MUST set `g:neomac` to `v:true`, `g:neomac_version` to the app version string, and `g:neomac_channel` to the RPC channel id of the NeoMac UI.
- **CFG-2** Apart from the three global variables in CFG-1, the only things NeoMac is permitted to define in a server are autocommands and Lua functions needed to implement WIN-6 and APPR-2. Those autocommands MUST be in an autocommand group named `NeoMac` and those functions MUST be under the Lua global table `_G.NeoMac`, and it MUST NOT create or change user mappings, user commands, or options other than `background` (APPR-2).
- **CFG-3** NeoMac MUST NOT read or write the user's Neovim configuration files.
- **APPR-1** The Appearance setting selects the app's appearance: System follows macOS; Light and Dark force that appearance for all NeoMac windows.
- **APPR-2** When "Sync `background` with appearance" is on, NeoMac MUST set Neovim's `background` option to `light` or `dark` to match the app's effective appearance (a) for a spawned server, in step (c) of PROC-3, which is before the user's configuration loads (a configuration that sets `background` itself therefore takes precedence at startup), and (b) for every server, each time the effective appearance changes while the window is open. Turning the setting on MUST immediately set `background` in every attached server to match the effective appearance. When the setting is off, NeoMac MUST NOT set `background`, and turning it off changes nothing in attached servers.

## 16. Requirements: bundling, distribution and licensing

- **BUND-1** The app bundle MUST contain an unmodified official Neovim arm64 release (binary, `lib` and `share/nvim/runtime`) under `Contents/Resources/nvim/`. The 1.0 release bundles the latest 0.12.x release available on the release date.
- **BUND-2** The bundled `nvim` binary MUST be signed with the app's Developer ID and the hardened runtime, with entitlements that allow (a) LuaJIT to compile and run code and (b) loading of unsigned dynamic libraries. Verification: in the bundled Neovim, `jit.status()` returns true, and a tree-sitter parser compiled on the test machine and not signed with the app's identity loads with `vim.treesitter.language.add()` without error.
- **BUND-3** The Neovim binary used for spawned servers is the "Neovim binary" setting when it is non-empty, and the bundled binary otherwise. If the configured path does not exist or is not executable, NeoMac MUST show an alert naming the path and MUST NOT open an editor window; it MUST NOT silently fall back to the bundled binary.
- **DIST-1** NeoMac MUST NOT enable the App Sandbox.
- **DIST-2** Release builds MUST be signed with a Developer ID Application certificate with the hardened runtime, notarized, and stapled. Verification: `codesign --verify --deep --strict`, `spctl --assess --type execute` and `xcrun stapler validate` all succeed on the released app.
- **DIST-3** The release artifact is a disk image containing `NeoMac.app`.
- **DIST-4** NeoMac MUST use Sparkle 2 for updates, with an EdDSA-signed appcast served over HTTPS. When the "Automatically check for updates" setting is on, a check MUST run at launch if at least 24 hours have passed since the last check, and every 24 hours while the app is running. When no check has been made before, that condition counts as met, so the check runs at that launch. Turning the setting on while the app is running applies the same test at that moment: a check runs at once when none has been made or 24 hours have passed since the last one, and otherwise when 24 hours have passed since the last one. NeoMac ▸ Check for Updates… MUST run a check immediately regardless of the setting. The time of the last check is the time the most recent check ended, whether it was automatic or started from Check for Updates…, and whether it found an update, found none or failed. The next automatic check is due 24 hours after that time and at no other time: a check from Check for Updates… or a failed check moves the next automatic check to 24 hours after itself, a launch at which less than 24 hours have passed since the last check runs no check then and leaves the next one due when the 24 hours are up, and at most one automatic check runs for each 24 hours.
- **DIST-6** Update failures: a failed automatic check or download (network error, unreachable or malformed appcast) MUST NOT show any alert and MUST NOT affect editor windows; it is retried at the next scheduled check. A failed check started from Check for Updates…, and a failed download of an update the user chose to install, MUST show Sparkle's standard error alert. An update whose EdDSA signature does not verify MUST NOT be installed. It is reported as a failed download is: no alert when the update was found by an automatic check, and Sparkle's standard error alert when the user chose to install it or started the check from Check for Updates…. NeoMac keeps nothing of such a download for later use; a later check that finds the update downloads and verifies it afresh. Installing an update MUST NOT begin while any editor window is open without the user confirming Sparkle's install prompt, and relaunching for an update MUST go through PROC-13. An update that fails to install after it has been downloaded and verified (for example because the folder that holds `NeoMac.app` cannot be written to, or the user declines to authorize the change) MUST leave the installed version in place and able to launch. The failure is reported by Sparkle's standard error alert and by nothing else; NeoMac shows no alert of its own and does not try the installation again by itself. The update is offered again at a later check (DIST-4). Whether NeoMac is relaunched after an installation that failed once NeoMac had quit is as Sparkle does it and is not specified here.
- **DIST-5** NeoMac MUST NOT collect or transmit telemetry or usage data. The only network connections NeoMac itself makes are Sparkle update checks and downloads, connections to external servers the user specifies (PROC-14, CLI-7), and connections to the address that a server an editor window is attached to names in a `restart` or `connect` event (PROC-6, PROC-7).
- **LIC-1** The app bundle MUST include Neovim's `LICENSE.txt` and the license texts of every bundled third-party component.
- **LIC-2** NeoMac ▸ Acknowledgements MUST open a window that displays those license texts.
- **LIC-3** NeoMac MUST NOT ship a Neovim built from modified source.

## 17. Requirements: performance and resource use

All measurements are on the reference machine with the reference config unless stated. Timing percentiles are over at least 1,000 samples, except PERF-7, which states its own sample count.

- **PERF-1 Idle.** With one editor window open, no input, no server output, and cursor blinking off (`guicursor` with no blink values), NeoMac MUST present zero frames over a 10-second interval and its process MUST consume less than 50 ms of CPU time over that interval.
- **PERF-2 Key send.** The time from AppKit delivering a direct-key event to NeoMac to the corresponding bytes being written to the server's connection MUST be at most 1 ms at the 95th percentile.
- **PERF-3 Flush to present.** For `redraw` notifications that contain a `flush` and change visible state (the only ones that cause a frame under REND-12), the time from NeoMac reading the last byte of the notification to the presentation time of the first frame that shows that notification's state or a later state (a frame is permitted to skip states superseded by a later flush) MUST be at most 2 refresh intervals at the 99th percentile.
- **PERF-4 End to end.** For single-character inserts in insert mode, the time from AppKit delivering the key-down event to the presentation time of the frame showing the character MUST be at most 2 refresh intervals plus 2 ms at the 95th percentile.
- **PERF-5 Decode.** Decoding and applying a `redraw` notification that rewrites every cell of the 200 × 60 grid MUST take at most 4 ms at the 95th percentile. The notification measured is fixed: one `grid_line` event with 60 entries, one per row, each starting at column 0 and giving all 200 cells of the row as single ASCII characters with no repeat counts, with a highlight id stated on every sixth cell (40 different ids in all) and omitted on the others; followed by one `flush` event; and nothing else. Samples alternate between two such notifications that differ in the character and the highlight id of every cell, so that each sample changes every cell. The time measured runs from the first byte of the notification being handed to the decoder until the state it produces has been published for drawing; it is measured without a window and without a server, in a release build. The benchmark in the test suite (`redrawDecodePerf`) builds these notifications and is the authority on their exact bytes.
- **PERF-6 Sustained scrolling.** While `<C-e>` is held at the maximum system key-repeat rate in the reference file, PERF-3 MUST hold and KEY-10 MUST hold.
- **PERF-7 Window open.** With the app already running, the time from starting `neomac` on the reference file to the first presented frame showing the file's first line MUST be at most 400 ms at the 95th percentile over 20 runs.
- **PERF-8 Memory.** With one editor window in the reference config after opening the reference file and scrolling from its first line to its last with `<C-f>`, NeoMac's own process (excluding the server) MUST have a physical memory footprint of at most 200 MB.
- **PERF-9** Release builds MUST include signposts or equivalent instrumentation sufficient to measure PERF-2 through PERF-5, viewable in Instruments.

## 18. Acceptance criteria and testing

- **TEST-1** MessagePack decoding, RPC framing, the RPC-8 limits and RPC-9, the grid model (section 7), key translation (KEY-3 through KEY-7), `guifont` parsing (FONT-2) and CLI argument parsing (CLI-2, CLI-7, CLI-8) MUST each have automated unit tests that run without a display.
- **TEST-2** There MUST be an automated integration test suite that starts a real Neovim (the bundled binary, `--clean`), drives it through NeoMac's RPC and grid layers without a window, and asserts that NeoMac's grid contents equal Neovim's own screen contents (as returned by `screenstring()` for every cell) after each scripted scenario. Scenarios MUST cover at least: typing text, scrolling, window splits, a floating window, double-width characters, combining characters, `:restart`, and resize.
- **TEST-3** Every requirement in sections 4 through 17 that is not covered by TEST-1 or TEST-2 MUST appear in a written manual test checklist kept in the repository, with one checklist item per requirement id.
- **TEST-4** 1.0 is releasable when all automated tests pass, every manual checklist item passes on macOS 15 and on the newest released macOS, and PERF-1 through PERF-8 are met and recorded with the hardware model and display refresh rate used.

## 19. Open decisions

These do not block planning. Each has a default that this specification assumes; changing one requires updating the sections named.

| # | Decision | Default assumed | Affects |
|---|---|---|---|
| 1 | Product name | NeoMac (working title) | All user-visible names, CLI name, `g:neomac*` |
| 2 | Bundle identifier | `com.dshills.neomac` | Signing, user defaults domain, Application Support path |
| 3 | NeoMac's own license and whether the source is public | Decided 2026-11-29: Apache License 2.0, the license Neovim itself uses, and the source is public (`LICENSE`, `NOTICE`). No requirement depends on it | LIC section, distribution |
| 4 | Bundle Neovim versus require a system install | Bundle, with override (BUND-1, BUND-3) | Section 16, release cadence |
| 5 | Minimum macOS | 15.0 | PLAT-1 |
| 6 | Scroll animation on by default | On, 80 ms | REND-14, SET-1 |
| 7 | Input method off outside text-entry modes by default | Yes | KEY-2, IME-6 |
| 8 | Homebrew cask | Out of scope for this spec; DIST-3 produces a compatible artifact | Distribution |
