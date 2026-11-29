# NeoMac 1.0 Implementation Plan

Implements: `specs/SPEC.md` (Draft 13, 2026-11-29). Requirement ids below (PLAT-1, KEY-5, …) refer to that document.

## 1. Overview

The work is split into 13 phases, numbered 0 to 12. Each phase ends with something that builds, has automated tests where the spec allows them, and adds its items to the manual test checklist. Phases are ordered by dependency. The three behaviours the spec flags as unverified are proven early, in Phase 4: detecting a cancelled quit prompt, the key notation Neovim accepts, and the signing entitlements the bundled Neovim needs.

### 1.1 Toolchain and environment

- Xcode 27.2, Swift 6.4, macOS 27 SDK, deployment target macOS 15.0, arm64 only.
- XcodeGen (already installed) generates `NeoMac.xcodeproj` from `project.yml`. The generated project is not committed.
- Neovim 0.12.6 official arm64 release is the pinned bundled version. `scripts/fetch-nvim.sh` downloads it into `Vendor/nvim/` (not committed) and verifies a SHA-256 recorded in the script.
- The directory is not yet a git repository; Phase 0 runs `git init`.

### 1.2 Repository layout

```
NeoMac/
  project.yml                     XcodeGen project definition
  Makefile                        build / test / lint / app / release entry points
  Package.swift                   NeoMacKit: all code that can be tested without a window
  Sources/
    MsgPack/                      MessagePack value type, streaming decoder, encoder
    NvimRPC/                      transports, RPC session, API info, typed calls
    NvimUI/                       redraw event parsing, grid model, highlights, layout
    KeyInput/                     key translation, guifont parsing (pure logic)
    CLIProtocol/                  CLI argument parsing, socket framing, JSON messages
    NeoMacRender/                 Metal renderer, glyph atlas, font metrics
    neomac/                       CLI executable
  Tests/                          one test target per library, plus NvimIntegrationTests
  App/
    NeoMac/                       AppKit application target (not in the package)
    NeoMac/Resources/             Info.plist, entitlements, Assets, Lua shim
  scripts/                        fetch-nvim.sh, sign-nvim.sh, release.sh, make-reference-file.sh, perf/
  docs/manual-test-checklist.md   TEST-3 checklist, grown phase by phase
  Vendor/nvim/                    fetched Neovim release (git-ignored)
```

### 1.3 Architecture decisions that hold for every phase

| # | Decision | Reason |
|---|---|---|
| A1 | All protocol, grid, key-translation and CLI logic lives in the `NeoMacKit` package, with no AppKit imports in `MsgPack`, `NvimRPC`, `NvimUI`, `KeyInput` and `CLIProtocol`. | TEST-1 and TEST-2 require tests that run without a display. |
| A2 | One connection = one reader thread doing blocking `read()` on a file descriptor, feeding a streaming decoder. Stdio pipes, Unix sockets and TCP sockets are all plain file descriptors behind one `Transport` protocol. | One code path for RPC-1; no framework scheduling between bytes arriving and decoding (PERF-3). |
| A3 | Redraw events are decoded and applied to the grid model on the reader thread. At each `flush` that changed visible state, the model publishes an immutable `FrameSnapshot` into a latest-wins slot (rows and the highlight table are copy-on-write, so unchanged data is shared) and signals the main thread once. A later snapshot may replace one the main thread has not yet consumed. | RPC-6 (only flush states are visible), REND-12, one main-thread hop per flush, PERF-5. |
| A3d | Renderer damage is computed against what the renderer last drew, not against the previous snapshot. Every grid row carries a version number that the reader thread increments whenever the row's cells change; a grid carries a version for size and position, and an incarnation number taken from a per-session counter each time a grid id is created (first `grid_resize` for that id, including after `grid_destroy` or `win_close`). Renderer cache keys are (session generation, grid id, incarnation, row), so a destroyed and re-created grid never matches stale rows even if its row versions repeat. The renderer stores the version it last built for each (grid, row) and, when it consumes a snapshot, rebuilds exactly the rows whose version differs, plus all rows when the highlight-table version, default colours, font or scale changed. *Amended by D21: a row moved whole by a scroll keeps its version, and the renderer keeps its quads.* | Snapshots can be skipped (A3), so per-flush dirty sets would lose changes. |
| A3e | Every snapshot and every queued event carries the window's session generation, a counter the window increments each time it attaches (first attach, `restart`, `connect`). When the renderer or any main-thread consumer sees a new generation it discards all state derived from the previous one before using the new data: row and grid versions (A3d), layout, cursor and blink state, scroll animation and scrollback, marked text, and pending latency samples. The generation is assigned before the session's callbacks are registered and before its attach begins, and `channelClosed` carries it too. Events from an older generation that are still in the queue are dropped, with one routed exception: `channelClosed` of the generation being replaced is consumed by the handover state machine (it is the signal a `restart` handover waits for, and is ignored during a `connect` handover, where NeoMac closed that connection itself); it never reaches the PROC-8/PROC-9 logic of the new generation. | Grid ids, row versions and flush sequence numbers restart from the same values in a new session, so they cannot identify state across a handover. |
| A3b | Discrete events that must never be lost (title change, bell, option change, mouse enabled or disabled, mode change, `restart`, `connect`, `neomac_buf` notifications, channel closed) go through a separate lock-protected first-in-first-out `UIEventQueue`, drained in order on the main thread. Delivery timing is by kind: (1) events that describe screen-related state inside a `redraw` batch (title, bell, option, mouse enabled, mode) are staged and appended at that batch's `flush`; staging is an ordered list that preserves the order in which the events were decoded, because mode changes and bells are ordered effects (a change to `normal` and back to `insert` inside one flush must still discard marked text under IME-6). Only two reductions are applied, neither of which changes any effect: a mode change to the mode that is already current is dropped (re-assigning the same state has no observable effect; every bell is kept), and a title replaces an earlier staged title in place. Option events are never reduced: each `option_set` is kept in received order, because each one has its own effect (for example FONT-3 requires a message for every unavailable `guifont` value). Unit test: `guifont=NoSuchFont` followed by `guifont=Menlo:h14` in one flush drains both, in order. Independently of those reductions, a counter of every staging-kind event received since the last flush (title, option, mode, bell, mouse on or off; reduced or not) is kept, exactly as RPC-8 defines "pending events"; when it passes 4,096 the session closes with `.limitExceeded("pending events")` (RPC-8), since blocking could never reach the flush that would release it; (2) `restart` and `connect` are appended as soon as they are decoded, without waiting for a flush; (3) notifications that are not `redraw` (`neomac_buf`) are appended as soon as they are decoded; (4) at end of stream, staged events and all other effects of an unflushed batch are discarded (nothing from a state between flushes is ever shown or acted on, RPC-6), then `channelClosed` is appended. | Snapshots are replaceable; events are not. Lifecycle and buffer notifications never wait on a flush that may not come. Reader order is preserved. |
| A3c | Decoder and model resource limits (SPEC.md RPC-8), all enforced with overflow-checked arithmetic. Exceeding one closes the session with `CloseReason.limitExceeded(name)`, which the window shows as the RPC-8 failure sheet "Neovim exceeded a NeoMac limit: <limit name>"; this is distinct from `.invalidData` (RPC-5). The limits: container nesting depth ≤ 64; a single string or binary ≤ 64 MiB; one complete RPC message ≤ 256 MiB of buffered bytes; array and map element counts are never used to pre-allocate more than 4,096 elements; a grid is at most 4,096 columns by 2,048 rows. Per-session aggregate budgets, checked before allocating: total cells across all grids ≤ 4,194,304; grids ≤ 4,096; highlight table entries ≤ 262,144. Exceeding any of these closes the session with `.limitExceeded`. Events with out-of-range rows, columns or grid ids are ignored and logged without closing anything (RPC-9). `UIEventQueue` holds at most 4,096 undrained events; when it is full the reader thread blocks until the main thread drains (back-pressure through the socket to Neovim), so no event is dropped and memory stays bounded while the main thread is stalled. | Input from a server, including a remote one, must not be able to exhaust memory or trap on overflow. |
| A4 | Outgoing messages are encoded on the calling thread and written by a serial write queue per connection. `nvim_input` and `nvim_input_mouse` are sent as requests that nothing awaits: a successful response is discarded, an error response is logged with the method name (RPC-7), and input is never resent. | RPC-4, RPC-7, KEY-10 ordering, PERF-2. |
| A5 | The RPC session answers incoming requests on the reader thread and never blocks it waiting for one of its own responses. | RPC-2, RPC-3. |
| A6 | The renderer draws only when marked dirty. A display link obtained from the view (`NSView.displayLink(target:selector:)`) is started on damage and paused when a frame completes with nothing pending. | REND-12, PERF-1. |
| A7 | The drawable uses `bgra8Unorm` (not `_srgb`) so glyph coverage is blended in gamma space, matching Core Graphics text weight. Colours are converted from sRGB values directly. | REND-4; closest match to native text appearance. |
| A8 | An editor window owns an `Endpoint` value: `.spawned(process)` or `.external(address)`. Handover (`restart`, `connect`) replaces the endpoint and the session; the window and renderer are kept. | PROC-1, PROC-6, PROC-7. |
| A9 | Settings are one `Settings` type backed by `UserDefaults`, read by AppKit code and by the SwiftUI Settings window. | SET-1, PLAT-3. |
| A10 | Until Phase 10 adds login-environment capture, spawned servers use the app's own process environment. Until Phase 11 adds Developer ID signing, the bundled Neovim is signed ad hoc with the same entitlements. | Keeps earlier phases independently runnable. |

### 1.4 Spec changes made or proposed while planning

Planning exposed three gaps in SPEC.md. All three were closed by amending the spec; they are listed here so the user can review them.

1. Applied (Draft 7): the "owned server" definition, with PROC-8, PROC-11, PROC-12 and CLI-5 updated, so that a window whose spawned server was replaced by `:restart` still quits that server on close.
2. Applied (Draft 8): KEY-8 covers only key-down events macOS delivers to NeoMac.
3. Applied (Draft 9), approved by the user on 2026-11-23: RPC-8, resource limits on what a server may send, and RPC-9, out-of-range events are ignored.
4. Applied (Draft 11), asked for by the user on 2026-11-29 after a spec review found it: what `neomac --server ADDR` does when the window cannot be attached (CLI-7), what a connection failure is (PROC-14), and when the app's replies to the tool are sent (CLI-10). See D23.
5. Applied (Draft 12), asked for by the user on 2026-11-29 after a spec review found it: KEY-1 forbade key input while text is being composed, and KEY-8 sent Command chords to Neovim all the same, saying it overrode IME-3 but not KEY-1. See D24.
6. Applied (Draft 13), asked for by the user on 2026-11-29: the six warnings the spec review still raised, each a case the spec did not cover (PLAT-5, KEY-8, CLI-5, RPC-5, REND-14, MOUSE-3). See D25.

### 1.5 Things only the user can supply

These block Phase 11 only. Every earlier phase proceeds without them.

1. An Apple Developer ID Application certificate and notarization credentials (DIST-2).
2. The HTTPS URL where the Sparkle appcast will be hosted (DIST-4).
3. Confirmation of the bundle identifier (spec open decision 2; default `com.dshills.neomac`).

### 1.6 Conventions

- Every phase ends with `make test` (runs `swift test`) and `make app` (runs XcodeGen and `xcodebuild`) passing with zero warnings under Swift 6 strict concurrency (PLAT-2).
- Every phase appends its manual checks to `docs/manual-test-checklist.md`, one item per requirement id not covered by an automated test (TEST-3).
- Integration tests that need Neovim use `Vendor/nvim/bin/nvim`; they fail with a clear message telling the developer to run `make fetch-nvim` when it is missing.

---

## Phase 0 — Project scaffold

**Goal:** an empty AppKit app and an empty package that build and test from the command line.

**Requirements:** PLAT-1, PLAT-2, PLAT-3 (structure only), BUND-1 (fetch script only).

**Files to create**
- `.gitignore` (`.build/`, `*.xcodeproj`, `Vendor/`, `DerivedData/`, `specs/.review/`)
- `Package.swift` — swift-tools-version 6.2, platform `.macOS(.v15)`, Swift language mode 6, the seven targets in 1.2 with empty placeholder sources, one test target each.
- `project.yml` — app target `NeoMac`, bundle id `com.dshills.neomac`, deployment target 15.0, `ARCHS = arm64`, `SWIFT_VERSION = 6`, `SWIFT_STRICT_CONCURRENCY = complete`, `SWIFT_TREAT_WARNINGS_AS_ERRORS = YES`, App Sandbox off (DIST-1), local package dependency on `NeoMacKit`.
- `App/NeoMac/main.swift`, `AppDelegate.swift` — `NSApplication` set up in code, no storyboard; opens one empty `NSWindow` titled `NeoMac`.
- `App/NeoMac/Resources/Info.plist`, `NeoMac.entitlements` (empty), `Assets.xcassets` (placeholder icon).
- `Makefile` — targets `fetch-nvim`, `test`, `app`, `run`, `lint` (`swift format lint --strict --recursive Sources Tests App`), `clean`.
- `scripts/fetch-nvim.sh` — downloads `nvim-macos-arm64.tar.gz` for v0.12.6 from the Neovim GitHub release, verifies SHA-256, unpacks to `Vendor/nvim/` so that `Vendor/nvim/bin/nvim`, `Vendor/nvim/lib` and `Vendor/nvim/share/nvim/runtime` exist.
- `docs/manual-test-checklist.md` — header and empty sections per spec section.

**Steps**
1. `git init`; add `.gitignore`.
2. Create the package and placeholder targets; confirm `swift build` and `swift test` pass.
3. Create `project.yml` and the app sources; confirm `make app` produces `NeoMac.app` and `make run` shows the empty window.
4. Write and run `scripts/fetch-nvim.sh`; record the SHA-256 in the script.

**Acceptance criteria**
- `make test` exits 0. `make app` exits 0 with zero warnings.
- `lipo -archs NeoMac.app/Contents/MacOS/NeoMac` prints `arm64` only; `Info.plist` has `LSMinimumSystemVersion` 15.0.
- `Vendor/nvim/bin/nvim --version` prints `NVIM v0.12.6`.
- `codesign -d --entitlements - NeoMac.app` shows no `com.apple.security.app-sandbox` key.

**Risks:** XcodeGen support for Xcode 27 project format. Mitigation: if generation fails, commit a hand-made `.xcodeproj` and drop `project.yml`; nothing else in the plan depends on XcodeGen.

---

## Phase 1 — MessagePack and RPC

**Entry gate:** none. Decision P1 was approved on 2026-11-23 and SPEC.md Draft 9 states the limits as RPC-8 and RPC-9.

**Goal:** talk MessagePack-RPC to a real Neovim over all three transports, without any UI.

**Requirements:** RPC-1, RPC-2, RPC-3, RPC-4, RPC-5 (detection; the sheet is Phase 4), RPC-8 (nesting depth, string size, message size; detection), TEST-1 (MessagePack decoding, RPC framing, limits).

**Files to create**
- `Sources/MsgPack/Value.swift` — `enum MsgPackValue: Sendable` (nil, bool, int, uint, float, string, binary, array, map, ext).
- `Sources/MsgPack/Decoder.swift` — `struct StreamDecoder`: `feed(_ bytes:)`, `next() throws -> MsgPackValue?`, and `nextMessage() throws -> MsgPackReader?`. Arriving bytes are scanned once (headers only) to find the end of the current top-level value, so a value split over many reads costs time linear in its size. Returns "need more bytes" without consuming a partial value. Throws `MsgPackError.invalid` on reserved type byte `0xc1`.
- `Sources/MsgPack/Reader.swift` — `struct MsgPackReader`: the low-level cursor calls (`readArrayHeader`, `readMapHeader`, `readInt`, `readString`, `readBinary`, `skipValue`, `peekKind`, `readValue`) so later phases decode redraw batches without building a `MsgPackValue` tree. String bytes that are not UTF-8 are decoded with U+FFFD in place of each invalid sequence, not rejected (decision D1); `readBinary` returns a string's exact bytes.
- `Sources/MsgPack/Limits.swift` — `MsgPackError`, `MsgPackLimits` (the three decoder limits of RPC-8, injectable for tests) and the RPC-8 limit names.
- `Sources/MsgPack/Encoder.swift` — appends to a `[UInt8]` buffer.
- `Sources/NvimRPC/Transport.swift` — `protocol Transport: Sendable { read(into:) ; write(_:) ; close() }`; `FDTransport` over file descriptors.
- `Sources/NvimRPC/Connect.swift` — `spawn(executable:arguments:environment:cwd:) -> (FDTransport, ChildProcess)` using `posix_spawn` with pipes for stdin, stdout and stderr; `connectUnix(path:)`; `connectTCP(host:port:)`; `parseAddress(_:)` (a string containing no `/` and ending in `:digits` is `host:port`, anything else is a socket path).
- `Sources/NvimRPC/ChildProcess.swift` — pid, `waitForExit() async -> ExitStatus` (`.exited(code)` or `.signaled(signal)`), `terminate()`, and a ring buffer keeping the last 4096 bytes of stderr.
- `Sources/NvimRPC/ChildReaper.swift` — a process-wide registry that owns the `waitpid` and the stderr draining (dispatch sources on one serial queue) for every spawned child for the child's whole life, independent of any session or window. `ChildProcess` is a handle onto a registry entry; dropping the handle (for example after a handover or `:detach`) leaves the entry in place until the child exits, at which point it is reaped, its stderr pipe is closed and the entry is removed. Unit test: spawn `/bin/sleep 1`, drop the handle, and assert that after exit no zombie remains (`kill(pid, 0)` fails with `ESRCH`) and the registry is empty.
- `Sources/NvimRPC/RPCSession.swift` — reader thread (A2), write queue (A4), request id allocation, `request(_:_:) async throws -> MsgPackValue`, `send(_:_:)` (non-awaiting request: success discarded, error response logged, never retried; unit test with an injected error response asserts one log entry and no resend), `onNotification`, `onRequest` handler returning a value or error, `onClose(reason)` where reason is `.eof`, `.invalidData`, `.limitExceeded(name)` or `.localClose`.
- `Tests/MsgPackTests/`, `Tests/NvimRPCTests/`.

**Key decisions**
- Hand-written codec, no third-party MessagePack dependency (no maintained Swift library fits; see research report).
- Incoming requests whose method has no registered handler are answered with error `Unknown method: <name>` (RPC-2). No handlers are registered in this phase.
- `request` is implemented with a continuation stored by message id; the reader thread resumes it. The reader thread never awaits (A5, RPC-3).

**Steps**
1. Codec with unit tests: every MessagePack type and width, boundary integers, nested containers, values split across `feed` calls at every byte offset, invalid input, and the A3c limits: each rejection reports `.limitExceeded` with the RPC-8 limit name; nesting depth 64 accepted and 65 rejected; a string of exactly 64 MiB declared length accepted and one byte more rejected; a `str32` header declaring 4 GiB rejected on the header alone without waiting for or allocating the body; an `array32` header declaring 2³²−1 elements does not allocate more than 4,096 slots up front; the decoder stops and reports `limitExceeded("message size")` at the first `feed` that takes the bytes buffered for one incomplete message past the limit, without reading further (tested with a lowered limit injected into the decoder, feeding one byte at a time and asserting rejection at exactly limit + 1 bytes).
2. `FDTransport` and the three connect functions.
3. `RPCSession` with unit tests against an in-memory transport: response correlation out of order, unknown-method reply, a notification arriving while a request is pending, invalid bytes producing `.invalidData`.
4. Integration tests (`NvimIntegrationTests`): spawn `nvim --embed --headless --clean`; call `nvim_get_api_info`; call `nvim_eval("1+1")`; start `nvim --headless --clean --listen <tmp socket>` and connect by Unix socket; start with `--listen 127.0.0.1:<port>` and connect by TCP; call `rpcrequest(<chan>, "nope")` from Neovim via `nvim_exec_lua` and assert Neovim receives the `Unknown method: nope` error.

**Acceptance criteria**
- All unit tests pass; the split-at-every-offset decoder test passes for a response of more than 1 MiB built from the vendored Neovim's real API metadata (`nvim --api-info` is 32 KB in 0.12.6, so the test repeats it inside one response): fed one byte per `feed`, which makes every offset a split point, and in two pieces at a spread of offsets.
- The three transports each complete `nvim_eval("1+1") == 2` against real Neovim.
- Out-of-order response correlation is proven with the in-memory transport (responses delivered in reverse order resolve the right continuations). Against real Neovim, the test sends `nvim_exec_lua` whose body calls `vim.rpcrequest(chan, "nope")` and `vim.rpcnotify(chan, "ping")` before returning; it asserts that NeoMac answered `nope` with the unknown-method error and received `ping` while its own `nvim_exec_lua` request was still pending (RPC-2, RPC-3). No test relies on Neovim executing two client requests concurrently.
- Feeding the byte `0xc1` to a live session closes it with reason `.invalidData`.

**Risks:** Neovim requires nested responses in stack order when it calls back into the client; Phase 1 registers no handlers, so this cannot occur yet. Phase 4 registers none either; revisit only if a handler is ever added.

---

## Phase 2 — UI attach and the grid model (headless)

**Goal:** attach as a UI and keep a grid that matches Neovim's own screen, verified cell by cell, with no window.

**Requirements:** PLAT-4, PLAT-5 (decision logic), PLAT-6, PROC-3 (steps a, b, d), PROC-4 (with `ext_multigrid = false`), RPC-6, GRID-1 (all events parsed; `restart` and `connect` surfaced as callbacks only), GRID-3, GRID-4, GRID-5, GRID-6, GRID-7, GRID-12 (parsing), RPC-8 (grid size, total cells, grid count, highlight count, pending events), RPC-9, CFG-1, PERF-5 (benchmark), TEST-1 (grid model), TEST-2 (all scenarios except floating window and `:restart`).

**Files to create**
- `Sources/NvimRPC/APIInfo.swift` — decodes only the channel id and `version` map from `nvim_get_api_info`, skipping the rest with `skipValue`; `struct NvimVersion { major, minor, patch, apiLevel }`; `static let minimumAPILevel = 14`.
- `Sources/NvimUI/RedrawParser.swift` — reads one `redraw` notification with the cursor API and calls typed methods on a `RedrawSink`; unknown event names are skipped whole; extra trailing parameters in each event tuple are skipped (PLAT-6).
- `Sources/NvimUI/Limits.swift` — `UILimits` (the five model limits of RPC-8, injectable for tests) and their RPC-8 names.
- `Sources/NvimUI/WindowLayout.swift` — per grid: kind (`window`, `float`, `message`), position, `zindex`, `compindex`, hidden flag. Only what the visible-change rules below need; Phase 6 adds viewport margins and scroll deltas. `UIState` handles `win_pos`, `win_float_pos`, `win_hide`, `win_close` and `msg_set_pos` from this phase on, so that a layout change publishes a snapshot and changes to a hidden grid do not.
- `Sources/NvimUI/Cell.swift` — `struct Cell { var text: String; var hl: Int32 }`; text of any length is stored as received (GRID-3).
- `Sources/NvimUI/Grid.swift` — rows as `[[Cell]]`, each row with a version, plus a size version and an incarnation (A3d); `resize` (throws `limitExceeded` with the RPC-8 limit name above 4,096 × 2,048 or when the session's total-cell or grid-count budget would be exceeded, and invalid data for negative sizes; row and column arguments of every other event are bounds-checked against the grid and out-of-range events are ignored and logged), `clear`, a `grid_line` applied cell by cell as it is decoded (`takeRow` / `putRow`) with repeat and inherited highlight id (GRID-5) and restored whole if it runs past the grid (RPC-9), `scroll(top:bot:left:right:rows:)`. Row versions take the place of a dirty-row set: a row's version changes only when its cells do.
- `Sources/NvimUI/Highlights.swift` — `struct HighlightAttributes` (foreground, background, special as optional RGB; reverse, bold, italic, strikethrough, underline style enum, url); table keyed by id; default colours stored separately so cells holding "default" resolve at draw time (GRID-6, GRID-7).
- `Sources/NvimUI/ModeInfo.swift` — cursor shape, cell percentage, blink timings, `attr_id` per mode; current mode name, initially `normal`.
- `Sources/NvimUI/UIState.swift` — implements `RedrawSink`; owns grids, highlights, modes, options (`guifont`, `linespace`), title, busy flag, mouse-enabled flag; on `flush` builds and publishes a `FrameSnapshot` (A3).
- `Sources/NvimUI/FrameSnapshot.swift` — immutable, `Sendable`, self-contained: grids with rows, cursor (grid, row, col), the complete highlight table and default colours as copy-on-write values (a snapshot never refers to state the reader thread can later mutate), mode info for the current mode, busy flag, and a flush sequence number.
- `Sources/NvimUI/UIEventQueue.swift` — the ordered event channel of decision A3b: `enum UIEvent { titleChanged, bell, optionChanged, mouseEnabledChanged, modeChanged, restart(addr), connect(addr), bufferInfo(…), channelClosed(reason) }`, each queued with its session generation (A3e); `append` (reader thread; waits while 4,096 events are undrained), `drain()` (main thread). `bufferInfo` is decoded from a `neomac_buf` notification whose one parameter is a map `{name, modified, buftype}`; a malformed one is logged and dropped, not treated as invalid data, because anything running in the server can send a notification under that name.
- `Sources/NvimUI/VisibleChange.swift` — tracks whether anything visible changed since the last published snapshot: a cell, cursor position, mode or busy flag changed on a grid that is not hidden; a layout change that alters what is composed on screen (a grid's position, size, `compindex`, viewport margins or message-grid row changed; a grid was shown, hidden, closed or destroyed; a non-zero `scroll_delta` was received); default colours changed; a highlight id was redefined to different attributes and that id is carried by at least one cell of a non-hidden grid (checked by scanning at flush). A flush with no visible change publishes no snapshot (REND-12).
- `Sources/NvimUI/UISession.swift` — `attach(options:)` performing PROC-3 then PROC-4: `nvim_get_api_info` → version check → `nvim_set_var` for `neomac`, `neomac_version`, `neomac_channel` → optional pre-attach hook (used in Phase 8 for `background`) → `nvim_set_client_info("NeoMac", {…}, "ui", {}, {})` → `nvim_ui_attach(cols, rows, {rgb, ext_linegrid, ext_multigrid})`. Each pre-attach call has a 5-second timeout; failures throw `AttachError.callFailed(name, reason)` or `.unsupportedVersion(NvimVersion)`.
- `Tests/NvimUITests/` (unit), `Tests/NvimIntegrationTests/ScreenCompare.swift`.

**Key decisions**
- `ScreenCompare` helper: after a scripted input, send one `nvim_exec_lua` request whose body runs `vim.cmd("redraw!")` and then returns `screenstring(r, c)` for every cell. Messages on one channel are ordered, so the `redraw` notification carrying that redraw's flush is processed by the reader thread before the response. The comparison therefore uses the grid state as of the moment the response is processed (captured on the reader thread together with its flush sequence number); it does not wait for any later flush. The request has a 5-second timeout that fails the test. No further input is sent until the comparison has finished. Double-width right halves compare as empty string.
- Test sessions attach at 80 × 24 with `--clean`.

**Steps**
1. `RedrawParser` and `UIState` with unit tests driven by hand-built MessagePack: `grid_resize` to 5,000 × 10 is rejected as `limitExceeded("grid size")`; creating grids of legal size until the 4,194,304-cell session budget is passed is rejected with `"total cells"` at the grid that passes it; the 4,097th grid is rejected with `"grid count"`; the 262,145th distinct highlight id is rejected with `"highlight count"`; an event naming a grid id that was never created is ignored (RPC-9); with the main-thread consumer stalled, appending 10,000 events blocks the reader at 4,096 and loses none once draining resumes; `grid_line` and `grid_scroll` with out-of-range coordinates change nothing and do not trap; each GRID-1 event, repeat counts, inherited highlight ids, wide characters, combining characters up to 31 bytes, `grid_scroll` in both directions with partial regions, unknown event, extra parameter, `default_colors_set` after cells exist, `hl_attr_define` redefinition.
2. `UISession.attach`; unit tests with a scripted transport for the version check (level 13 rejected, 14 and 15 accepted), the call order, a call returning an error, and a call timing out. `attach` accepts a `willSendAttach` callback invoked after the pre-attach calls succeed and before `nvim_ui_attach` is written, and does not wait for the `nvim_ui_attach` response before input can be sent (PROC-5). Integration test: a config file whose only line is `vim.fn.input("ready? ")` blocks startup; the test sends `nvim_input("y<CR>")` after `willSendAttach` and asserts the attach response then arrives.
3. Integration scenarios against real Neovim with `ScreenCompare`: typing text; scrolling a 500-line buffer with `<C-e>`, `<C-y>`, `<C-f>`, `gg`, `G`; `:split` and `:vsplit`; double-width characters (`你好`, emoji); combining characters (`e` + U+0301, a 4-mark sequence); `nvim_ui_try_resize` to 100 × 30 and to 40 × 10.
4. Integration test for CFG-1: launch with `-u <file>` whose only line writes `vim.g.neomac`, `vim.g.neomac_version`, `vim.g.neomac_channel` to a temp file; assert the file shows `true`, the version, and a positive integer.
5. Benchmark test for PERF-5: a recorded `redraw` notification that rewrites all 12,000 cells of a 200 × 60 grid; measure decode + apply over 1,000 iterations in a release build (`swift test -c release --filter Perf`).

**Acceptance criteria**
- All six integration scenarios report zero mismatched cells.
- CFG-1 test passes, proving the variables are set before the user configuration runs.
- PERF-5 benchmark: 95th percentile ≤ 4 ms on the development machine; the figure is written to the test log.
- A snapshot is never published except at a `flush`, and only when visible state changed: unit tests assert (a0) a `neomac_buf` notification with no following flush is drained immediately; a `connect` event in a batch with no `flush` is drained; a batch that sets the title and then hits end of stream without `flush` drains only `channelClosed`, publishes no snapshot and leaves the title unchanged; 4,096 `set_title` events across many batches with no `flush` leave exactly one staged title and the session open, and the 4,097th closes it with `limitExceeded("pending events")`; the staged sequence `mode insert, bell, mode normal, bell, bell, mode insert` drains at flush as `insert, bell, normal, bell, bell, insert` in that order; 5,000 alternating distinct mode changes with no flush close the session with `limitExceeded("pending events")`, (a) no publish between flushes, (b) a flush after events that touch only a hidden grid, or that redefine an unused highlight id, publishes nothing, while a flush whose only event moves a float, hides a window, or changes `compindex` publishes a snapshot, (c) three flushes consumed late by the main thread yield the third state while all discrete events from the three flushes are drained in order, (d) a `restart` event followed immediately by channel close is drained as `restart` then `channelClosed`, (e) a snapshot taken before a highlight id is redefined still resolves the old attributes.

**Risks:** `screenstring()` and the UI grid can differ for cells Neovim has not redrawn since attach; mitigated by the `redraw!` inside every comparison request.

---

## Phase 3 — Metal renderer (offscreen)

**Goal:** turn a `FrameSnapshot` of one grid into pixels, testable without a window.

**Requirements:** REND-1, REND-2, REND-3, REND-4, REND-5, REND-6, REND-12 (damage tracking API), REND-15, FONT-1 (default font).

**Files to create**
- `Sources/NeoMacRender/FontSet.swift` — resolves regular, bold, italic and bold-italic `CTFont`s for a family and size; records which faces are missing (REND-5); default is `NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)` via Core Text.
- `Sources/NeoMacRender/CellMetrics.swift` — from a `FontSet`, `linespace` and backing scale: cell width = advance of `M` × scale rounded to nearest whole pixel (minimum 1); cell height = ceil((ascent + descent + leading + linespace) × scale); baseline offset in pixels (REND-2).
- `Sources/NeoMacRender/GlyphAtlas.swift` — pages of 2048 × 2048 pixels: `r8Unorm` pages for coverage glyphs (at most 8 pages, 32 MB) and `bgra8Unorm` pages for colour glyphs (at most 2 pages, 32 MB); shelf packing; a new page is allocated when the current one is full; cache keyed by (font id, glyph id, scale). Eviction: when a format's page limit is reached, the atlas sets a `needsReset` flag; at the start of the next frame, before any instance buffer is built and never during a frame, all pages and the shaped-run cache are cleared and every row is marked dirty so visible content is re-rasterized. Pages are released only after the command buffer of the last frame that used them has completed. Current-frame guarantee: instance building for a frame is a preflight pass that requests every glyph the frame needs before any draw call is encoded; if a request cannot be satisfied within the page limit even after a reset, the atlas allocates overflow pages beyond the limit for that frame, so a frame is always drawn completely from the snapshot in hand and never depends on a later redraw from Neovim. Overflow pages are released when that frame's command buffer completes, and `needsReset` is set for the next frame. The overflow is bounded by the number of visible cells.
- `Sources/NeoMacRender/Shaper.swift` — shapes one run of same-highlight cells with `CTLine`; returns glyphs with font (after Core Text fallback) and cell positions; a cache of at most 20,000 entries keyed by (run text, face) that drops the runs unused for longest, kept as two generations of 10,000 (a run used in the current generation is kept; when that generation is full the older one is dropped). The ligatures flag joins the key in Phase 7. In this phase runs are single cells.
- `Sources/NeoMacRender/Rasterizer.swift` — draws a glyph into a `CGContext` at device scale; colour glyphs (emoji) into BGRA; synthetic slant matrix when the italic face is missing.
- `Sources/NeoMacRender/Shaders.swift` — the Metal shader source as a Swift string, compiled when a renderer is created, so that `swift build`, `swift test` and Xcode all build it the same way with no resource bundle. One instanced quad pipeline; each instance carries its kind (solid rectangle, coverage glyph, colour glyph, undercurl, dotted line, dashed line). A frame draws, per grid: backgrounds, then glyphs (one draw call per atlas page), then decorations (underline styles, strikethrough; the cursor joins in Phase 4). If shader compilation shows up in the PERF-7 window-open time, Phase 12 moves to a precompiled library.
- `Sources/NeoMacRender/GridRenderer.swift` — per-row quad lists rebuilt only for rows whose version differs from the one last built (A3d) and is not found at another row after a scroll (D21), copied into one instance buffer per frame; `draw(snapshot:into:)`, and `encode(into:commandBuffer:)` for a caller that presents a drawable; `needsDisplay` flag set by `setSnapshot`, `setScale`, `setFont` and cleared by `draw` (REND-12, A6); on `setScale` the atlas and shaped-run caches are cleared (REND-15).
- `Tests/NeoMacRenderTests/` — renders into an offscreen `MTLTexture`, reads pixels back.

**Key decisions**
- Underline styles are drawn in the decoration pass from cell rectangles, not from font glyphs: single, double, dotted, dashed, and undercurl as a sine wave computed in the fragment shader. Colour is `special`, falling back to foreground (REND-3).
- `reverse` swaps resolved foreground and background before drawing.
- A double-width cell's glyph quad spans two cells; the right-half cell draws background only.

**Steps**
1. `FontSet` and `CellMetrics` with unit tests at scales 1.0 and 2.0, sizes 6 to 72, `linespace` 0, 0.5, 3.
2. Atlas, rasterizer, shaper; test that a glyph requested twice is rasterized once.
3. Pipeline and `GridRenderer`.
4. Offscreen tests (pixel assertions, no golden image files):
   - a row of alternating background colours has exactly cell-width runs with no pixel of another colour between them, at scale 1 and 2 and at sizes 11, 12, 13, 13.5 (REND-2);
   - colour `#336699` foreground on a full-block character reads back as (0x33, 0x66, 0x99) (REND-4);
   - bold text has more covered pixels than regular for the same string; a family with no italic face renders differently for italic than regular (REND-5);
   - a CJK character absent from the default font renders non-empty and spans two cells; an emoji cell contains pixels with unequal R, G, B (REND-6);
   - each of the five underline styles and strikethrough produce pixels of the `special` colour in the expected vertical band (REND-3);
   - `needsDisplay` is false after `draw` and true after each setter (REND-12);
   - skipped-snapshot damage (A3d): snapshot 1 is drawn; snapshot 2 changes row 3 and is never given to the renderer; snapshot 3 changes row 7; drawing snapshot 3 shows both the row 3 and the row 7 changes (pixel check), and rebuilds only those two rows (counter check);
   - grid re-creation (A3d): draw grid 5 showing `AAAA` at row version 1; destroy grid 5 and create it again with `BBBB` at row version 1; the frame shows `BBBB`;
   - session replacement (A3e): draw a snapshot from generation 1 in which grid 2 row 0 has version 5 and shows `AAAA`; then draw a snapshot from generation 2 in which grid 2 row 0 also has version 5 but holds `BBBB`; the frame shows `BBBB`;
   - single-frame atlas overflow: with atlas capacity injected as one 256 × 256 page, a snapshot whose visible cells need more glyphs than fit is drawn completely and correctly in one frame (pixel check on cells in the first and last rows), using overflow pages;
   - cache stress: rendering 200 successive snapshots that together contain 60,000 distinct Unicode graphemes (CJK ranges) and 50,000 distinct run strings keeps atlas pages within the limits above, keeps the shaped-run cache at or below 20,000 entries, triggers at least one reset, and the frame after a reset renders the current snapshot correctly (pixel check on three known cells).

**Acceptance criteria:** all offscreen tests pass; `make test` runs them on the development machine's GPU; the renderer has no code path that draws text with anything other than Metal (REND-1, checked by review: no `NSView.draw(_:)` text drawing).

**Risks**
- Text weight differs visibly from Terminal.app. Mitigation: A7; a side-by-side manual check is added to the checklist in Phase 4 when there is a window, and blending is tuned there.
- Offscreen Metal is unavailable in some headless contexts. Mitigation: render tests skip with a logged message when `MTLCreateSystemDefaultDevice()` returns nil.

---

## Phase 4 — First light: editor window, spawned server, keyboard

**Goal:** a usable single-window editor: launch the app, get Neovim in a window, type, resize, quit. Prove the three unverified behaviours.

**Requirements:** PLAT-5 (alert), PLAT-7, PROC-1 (single window), PROC-2 (without CLI arguments), PROC-5, PROC-8, PROC-9, PROC-10, PROC-11, PROC-15, PROC-16, RPC-5 (sheet), RPC-8 (sheet), RPC-7, GRID-10, GRID-11, REND-9, REND-10, REND-11, REND-12 (display link), WIN-4, KEY-2 (a, c), KEY-3, KEY-4, KEY-5, KEY-7, KEY-9, KEY-10, BUND-1 (embedding in the dev build), BUND-2 (ad hoc spike), BUND-3, PERF-9, TEST-1 (key translation).

**Files to create**
- `Sources/KeyInput/KeyEvent.swift` — plain value: key code, modifier set (with left/right Option distinguished), `characters`, `charactersIgnoringModifiers`, `isRepeat`.
- `Sources/KeyInput/LayoutTranslator.swift` — `protocol LayoutTranslator { func character(keyCode:, shift:, option:) -> String? }` returning the layout's character with dead keys resolved to their base character; the real implementation (in the app target) uses `UCKeyTranslate` with `kUCKeyTranslateNoDeadKeysMask` on the current keyboard layout data.
- `Sources/KeyInput/KeyTranslator.swift` — `translate(_ event:, config:, mode:, layout:) -> KeyAction` where `KeyAction` is `.send(String)` or `.textInput`; implements KEY-2 through KEY-5 and the named-key table KEY-4. Option settings and input-method gating are parameters defaulted to "Compose" and "All modes" until Phase 5.
- `App/NeoMac/Editor/EditorWindowController.swift` — owns the `Endpoint`, `UISession`, `EditorView`; lifecycle state machine: `starting → attached → closing → closed | failed`.
- `App/NeoMac/Editor/EditorView.swift` — `NSView` backed by `CAMetalLayer`; display link (A6); converts view size to columns and rows; `keyDown`, `performKeyEquivalent`, `flagsChanged`.
- `App/NeoMac/Editor/CursorController.swift` — shape, blink timer, key-window state, busy flag (REND-9, REND-10, REND-11).
- `App/NeoMac/Editor/FailureSheet.swift` — PROC-10.
- `App/NeoMac/Server/ServerLauncher.swift` — chooses the binary (BUND-3), builds arguments (PROC-2), validates the path is an executable file, spawns.
- `Sources/NeoMacCore/Settings.swift` (decision D5) — the non-UI settings model: typed accessors, change notifications and the SET-1 defaults for every setting, backed by `UserDefaults` (decision A9). From this phase on, every later phase reads its settings from this type; the Settings window that edits them arrives in Phase 8. Unit tests for defaults and round-trips.
- `App/NeoMac/Support/Signposts.swift` — `OSSignposter` intervals `KeySend`, `DecodeApply`, `FlushToPresent`, `KeyToPresent` (PERF-9).
- `App/NeoMac/Support/UCKeyLayoutTranslator.swift`.
- `scripts/sign-nvim.sh` — signs every Mach-O file under a Neovim directory with hardened runtime and `App/NeoMac/Resources/Nvim.entitlements`, using the identity in `$SIGN_IDENTITY` (default `-`, ad hoc).
- `App/NeoMac/Resources/Nvim.entitlements` — `com.apple.security.cs.allow-jit`, `com.apple.security.cs.allow-unsigned-executable-memory`, `com.apple.security.cs.disable-library-validation`.
- `scripts/verify-bundled-nvim.sh` — runs the BUND-2 verification (below).
- `project.yml` — two build phases: (1) copy `Vendor/nvim/` to `Contents/Resources/nvim/`; (2) run `sign-nvim.sh` on the copy only when the build setting `NEOMAC_SIGN_NVIM_IN_BUILD` is `YES`, which is the default for Debug and is `NO` for Release.

**Key decisions**
- Attach ordering (PROC-5): the controller creates the window and view, and in the `willSendAttach` callback orders the window front, makes it key and makes `EditorView` first responder; only then is `nvim_ui_attach` written. Key events are sent from that moment; the controller does not wait for the attach response. The state `starting` accepts input.
- Attach failure (PROC-16, PLAT-5): every `AttachError` and every failure before `attached` goes through one cleanup function: close the RPC session; if the endpoint is a spawned child, send `SIGTERM`, then `SIGKILL` if it has not exited after 2 seconds; then show the failure sheet naming the failed call (PROC-16), or for `.unsupportedVersion` close the window and show the PLAT-5 alert.
- Close flow (PROC-11): the window's close button and the close action send `nvim_command("confirm qall")` as a request. If the response arrives, Neovim did not quit (the user cancelled, or an error occurred) and the window returns to `attached`. If the channel closes first, PROC-8 applies. The window's `windowShouldClose` always returns false; the window is closed only by the state machine.
- PROC-8 and PROC-9: on channel close without local error, wait up to 2 seconds for the child's exit status. Exited → close window. Signalled → failure sheet. Still running → close window, leave the process.
- Key events: `keyDown` builds a `KeyEvent`, calls `KeyTranslator`; `.send` goes to `nvim_input` immediately; `.textInput` goes to `interpretKeyEvents`, whose `insertText` sends the text with `<` → `<lt>` (full input-method support is Phase 5).
- KEY-7 chords are caught in `performKeyEquivalent` (Control-Tab, Control-Shift-Tab, Command-.) and in `keyDown` via key code where AppKit reports altered characters (Control-Space, Control-6, Control-/).
- KEY-9: at launch, before `NSApplication.run`, register `ApplePressAndHoldEnabled = false` in the app's user defaults.
- Resize (WIN-4): `EditorView` computes `floor(contentPixels / cellPixels)`, clamps to ≥ 20 × 4, and calls `nvim_ui_try_resize` only when the pair changes; the window's `contentMinSize` is set from 20 × 4 cells.
- Blink restart (REND-10): `CursorController.restartBlink()` is called on every snapshot whose cursor position changed and on every `nvim_input` send.

**Steps**
1. `KeyTranslator` with table-driven unit tests: every named key with and without each modifier; all KEY-5 examples from the spec; US and German fake layouts; dead-key base characters; `<`, `\`, `|`, space naming; ASCII-letter Shift rule.
2. Integration test of key notation against real Neovim: for each of `<C-a>`, `<C-S-a>`, `<D-!>`, `<M-x>`, `<D-π>`, `<S-Tab>`, `<C-Space>`, `<C-Tab>`, `<C-S-Tab>`, `<C-6>`, `<C-/>`, `<D-.>`, `<kEnter>`, `<F20>`, define a mapping with that exact left-hand side, send the string through `nvim_input`, and assert the mapping fired. **This is spike S1 (key notation).** If any fails, stop work on key translation, record the failing notation and what Neovim does accept in section 3, and ask the user to approve an amendment to SPEC.md KEY-5 before changing anything; the spec is not edited without that approval. Once approved, the test list here becomes the regression test for the amended contract.
3. **Spike S2 (cancel detection):** integration test: modify a buffer, send `nvim_command("confirm qall")` as a request, send `nvim_input("c")` (Cancel) once the prompt is on the grid, assert the request's response arrives and the channel stays open; then repeat with `n` (No) and assert the channel closes and the process exits with status 0. If the response does not arrive after Cancel, fall back to sending `nvim_exec_lua` that runs `pcall(vim.cmd, "confirm qall")` and then `vim.rpcnotify(chan, "neomac_close_cancelled")`, and re-run the test.
4. `ServerLauncher`, `EditorWindowController`, `EditorView`, cursor, failure sheet; wire `AppDelegate` to open one editor window at launch using `Vendor`-embedded Neovim.
5. **Spike S3 (entitlements):** `scripts/verify-bundled-nvim.sh` runs the bundled, ad-hoc-signed, hardened-runtime `nvim --headless --clean` and asserts (a) `jit.status()` is true; (b) a tree-sitter parser compiled on this machine, left unsigned, loads via `vim.treesitter.language.add()`. The fixture is the JSON grammar (`tree-sitter/tree-sitter-json`, MIT licence, chosen because Neovim does not bundle a JSON parser, so success cannot come from a built-in one, and because its parser is a single C file with no external scanner). `scripts/fetch-test-fixtures.sh` downloads the source archive of one tagged release, whose tag and SHA-256 are recorded in the script when this step is implemented, into `Vendor/fixtures/tree-sitter-json/` (git-ignored) and keeps its `LICENSE`. The verify script runs `cc -arch arm64 -shared -fPIC -O1 -I src -o "$TMP/json.so" src/parser.c`, confirms with `codesign -dv` that the result has no Developer ID signature, then runs the bundled `nvim --headless --clean` with a Lua chunk that calls `vim.treesitter.language.add("json", { path = "$TMP/json.so" })`, parses `{"a": 1}` with `vim.treesitter.get_string_parser`, and exits non-zero unless the root node type is `document`. Then remove entitlements one at a time and keep the smallest set that still passes; record the result in `Nvim.entitlements` and in section 3.
6. Signposts around key send, decode/apply, flush-to-present and key-to-present.
7. Manual checklist items for: PROC-5, PROC-8 to PROC-11, PROC-15, PROC-16, RPC-5, GRID-10, GRID-11, REND-9 to REND-12, WIN-4, KEY-7, KEY-9, KEY-10, PLAT-5, PLAT-7, BUND-3, text weight compared with Terminal.app.

**Acceptance criteria**
- `make run` opens a window showing Neovim; typing, `:help`, `:split`, window resize and `:q` work; the window title follows `:set title`.
- S1, S2 and S3 tests pass (after any documented fallback).
- `kill -SEGV <nvim pid>` shows the failure sheet with "signal 11" and the stderr tail; `:cq 3` closes the window with no alert; `:detach` closes the window within about 2 seconds and `pgrep nvim` still lists the process.
- Setting the Neovim binary default (`defaults write com.dshills.neomac NvimPath /nonexistent`) shows an alert naming that path and no editor window (BUND-3).
- Pointing `NvimPath` at a script that prints garbage to stdout shows the failure sheet "Invalid data received from Neovim" (RPC-5).
- Pointing `NvimPath` at a script that writes a MessagePack array nested 65 levels deep shows the failure sheet "Neovim exceeded a NeoMac limit: nesting depth" (RPC-8).
- Pointing `NvimPath` at a script that reads stdin and never writes shows, after 5 seconds, the failure sheet naming `nvim_get_api_info`, and the script's process is gone within 3 seconds after that (PROC-16).
- With a user config whose first line is `vim.fn.input("ready? ")`, the window is visible showing the prompt and typing `y` then Return continues startup (PROC-5).
- With blinking off and no input, Instruments shows no `FlushToPresent` intervals over 10 seconds (REND-12).
- Holding `j` in a 10,000-line buffer: the count of `KeySend` signposts equals the count of key-down events logged by a debug counter (KEY-10).
- `env | grep NVIM_APPNAME` inside `:terminal` matches the app's own environment (PLAT-7).

**Risks**
- AppKit delivers altered characters for Control chords on non-US layouts. Mitigation: `KeyTranslator` uses key code plus `LayoutTranslator`, never `characters`, for direct keys.
- S2 fallback changes how PROC-13 is implemented in Phase 8; the state machine exposes only "close requested → cancelled | closed", so the fallback is local to one function.

---

## Phase 5 — Text input and input methods

**Goal:** correct composition for dead keys, CJK input methods, the emoji picker and dictation; Option key behaviour; input-method gating by mode.

**Requirements:** KEY-1, KEY-2 (b, d), KEY-6, KEY-8 (Command chords never reach the input method), IME-1 through IME-7.

**Files to create or modify**
- `App/NeoMac/Editor/EditorView+TextInput.swift` — `NSTextInputClient` conformance: `insertText`, `setMarkedText`, `unmarkText`, `hasMarkedText`, `markedRange`, `selectedRange`, `attributedSubstring(forProposedRange:actualRange:)`, `firstRect(forCharacterRange:actualRange:)`, `characterIndex(for:)`, `validAttributesForMarkedText`, `doCommand(by:)`.
- `Sources/KeyInput/MarkedTextState.swift` (in the package so it can be unit-tested, decision D5) — marked string and selected sub-range, with the range arithmetic the input client answers from, and `InputEventBuffer`, which implements the one-input-per-key-down rule below. The anchor cell is the cursor cell of the frame last shown, kept by the view.
- `Sources/NeoMacRender/MarkedTextLayer.swift` — the `MarkedText` value the renderer draws over the grid from the cursor cell, underlined, with the selected sub-range in a thicker underline (IME-2). Marked text is not on Neovim's screen, so its cell widths are decided here: two cells for East Asian wide and fullwidth characters and for emoji, by Unicode range, one otherwise. The cursor is not drawn while marked text covers its cell.
- `Sources/KeyInput/KeyTranslator.swift` — add Option configuration (left, right: Automatic, Meta, Compose), the both-held rule, and the "Use input method in" gate (KEY-2 b and d, KEY-6).
- `App/NeoMac/Support/InputSourceMonitor.swift` — current keyboard layout input source id via Text Input Sources; observes `kTISNotifySelectedKeyboardInputSourceChanged` (KEY-6 Automatic).
- `Sources/KeyInput/DoCommandMap.swift` — maps selectors passed to `doCommand(by:)` (`insertNewline:`, `deleteBackward:`, `moveLeft:`, `cancelOperation:`, `insertTab:`, …) to Neovim key names.

**Key decisions**
- Text model presented to the input method: the document is empty except for the marked text. `selectedRange` is the insertion point inside the marked text (or `{0, 0}`), `markedRange` is `{0, length}` or `NSNotFound`, `attributedSubstring` returns the requested slice of the marked text or nil, `firstRect` returns the screen rectangle of the cursor cell for every requested range (IME-4), with `actualRange` set to the marked range. These four always derive from the single `MarkedTextState`, which gives IME-5 consistency.
- Key routing order in `keyDown`: Command held → never the input method (KEY-8). Else if marked text exists → `inputContext.handleEvent` (IME-3). Else `KeyTranslator` decides `.send` or `.textInput` (KEY-2).
- Mode change to a non-text-entry mode with the gate on: `inputContext.discardMarkedText()` and clear `MarkedTextState` (IME-6). The view acts on every `modeChanged` event drained from `UIEventQueue`, in order, not on the mode recorded in the latest snapshot, so a transition through a non-text-entry mode inside one flush still discards. Unit test: drained events `normal` then `insert` with marked text present leave no marked text.
- `doCommand(by:)` with no mapping for the selector sends nothing.
- KEY-10 accounting for input-method keys: while one key-down is inside `inputContext.handleEvent` / `interpretKeyEvents`, text from `insertText` and key names from `doCommand(by:)` are appended, in callback order, to a per-event buffer instead of being sent. When the call returns, a non-empty buffer is sent as exactly one `nvim_input` call; an empty buffer (composition continues) sends nothing. `insertText` that arrives outside any key-down (emoji picker, dictation) is sent as one `nvim_input` call per callback. Unit test with a fake input context that calls `insertText` twice and `doCommand` once during one event: one call containing all three in order.

**Steps**
1. Extend `KeyTranslator` and its unit tests: Option per side in each of the three settings, Automatic with US, ABC and German input source ids, both Option keys with mixed roles, gate on and off in each mode.
2. Implement `NSTextInputClient` and marked-text drawing; snapshot with marked text marks the renderer dirty (REND-12).
3. Unit-test `MarkedTextState` range arithmetic, including surrogate pairs.
4. Manual checklist with exact scripts for: US dead keys (Option-E, E → `é`) with Compose (IME-7); Korean 2-Set with Hanja conversion, Japanese Hiragana with candidate selection, Simplified Pinyin (IME-5); emoji picker (Control-Command-Space) and dictation inserting at the cursor (IME-1, IME-4); marked text never appearing in `:undolist` or triggering `TextChangedI` before commit (IME-2); arrow keys moving within candidates while composing (IME-3); Escape during composition with the gate on discards marked text and does not insert it (IME-6); the same with "All modes" keeps it; Command-S during composition triggers no input-method action (KEY-8).

**Acceptance criteria:** unit tests pass; every checklist item above passes on macOS 27 with the three named input methods.

**Risks**
- `NSTextInputClient` and main-actor isolation under Swift 6. Mitigation: the conformance lives in an extension of the `@MainActor` view using `@preconcurrency` conformance if the SDK protocol is not main-actor annotated; no cross-actor state.
- Input methods query `firstRect` before the grid reflects a commit. Mitigation: `firstRect` uses the cursor cell from the latest published snapshot, never a pending value.

---

## Phase 6 — Multigrid, mouse and scroll animation

**Goal:** per-window grids composed in Neovim's order, mouse input mapped to the right grid, animated scrolling.

**Requirements:** PROC-4 (`ext_multigrid` from a setting value), GRID-2, GRID-8, GRID-9, REND-14, MOUSE-1, MOUSE-2, MOUSE-3, MOUSE-4, MOUSE-5, TEST-2 (floating window scenario).

**Files to create or modify**
- `Sources/NvimUI/WindowLayout.swift` — per grid: kind (`window`, `float`, `message`), position, size, `compindex`, hidden flag, viewport margins, pending `scroll_delta` sum.
- `Sources/NvimUI/UIState.swift` — handle `win_pos`, `win_float_pos` (use `screen_row`, `screen_col`, `compindex`), `win_hide`, `win_close`, `msg_set_pos`, `win_viewport`, `win_viewport_margins`; `grid_destroy` discards layout too.
- `Sources/NvimUI/Compositor.swift` — `composedText(row:col:)`: resolves which grid's cell is visible at a screen position (non-floats, then floats and message grid ascending by `compindex`), used by tests and by mouse hit-testing.
- `Sources/NeoMacRender/GridRenderer.swift` — draws a list of positioned grids in composition order, each with a scissor rectangle; per-grid vertical pixel offset and a margin-excluding scissor for animation.
- `Sources/NeoMacRender/ScrollAnimator.swift` — per-grid state: start offset, start time, duration D; `offset(at time:)` with ease-out; `add(delta:height:)` implementing the REND-14 summing and restart rules.
- `Sources/NvimUI/ScrollbackBuffer.swift` — per window grid: the cumulative scroll position, the continuity generation, and the rows that have scrolled out above and below the viewport (at most twice the grid's height each side), so they can be drawn there while the scroll is animated. Carried whole in every snapshot.
- `Sources/KeyInput/MouseInput.swift` — `MouseTracker` (press, drag and release per button, MOUSE-1 to MOUSE-3) and `MouseInput`, pure and unit-tested like `ScrollAccumulator`; the view only converts events to cells.
- `App/NeoMac/Editor/EditorView+Mouse.swift` — `mouseDown/Dragged/Up`, right and other buttons, `scrollWheel`.
- `Sources/KeyInput/ScrollAccumulator.swift` — MOUSE-4 and MOUSE-5 arithmetic as a pure type.

**Key decisions**
- Mouse coordinates: hit-test with `Compositor` to get the top-most grid at the pointer, then send that grid id and grid-relative row and column. A press over no grid is dropped; while a button is down, drag and release use the press's grid with row and column clamped into that grid (MOUSE-3), and are still sent after `mouse_off` (MOUSE-1).
- Scroll animation data is assembled at `flush`, never when an individual event arrives, so it does not depend on the order of `grid_scroll`, `grid_line` and `win_viewport` within a batch. `UIState` retains, per window grid, the rows as of the previous flush (shared copy-on-write with the last snapshot, so no extra copy) and sums the `scroll_delta` values received since. At flush, if the sum d qualifies under REND-14, the rows that were visible at the previous flush and are no longer in the viewport (the first |d| viewport rows for d > 0, the last |d| for d < 0, excluding margin rows) are taken from the retained rows and handed to `ScrollbackBuffer`, and `ScrollAnimator.add` is called. The retained rows are then replaced with the current ones.
- Animation continuity across skipped snapshots: `UIState` (reader thread, sole owner) keeps for each window grid a cumulative `scrollPosition` (the running sum of qualifying deltas), a `scrollGeneration` that is incremented whenever a non-qualifying scroll, a resize or a `grid_clear` invalidates continuity, and the `ScrollbackBuffer` ring of the most recent 2 × height rows that scrolled out. Every snapshot carries all three by value (the ring is copy-on-write), so each snapshot is complete on its own. `ScrollAnimator` (main thread, sole owner) remembers the `scrollPosition` and generation of the last snapshot it consumed; on a new snapshot with the same generation, d is the difference in `scrollPosition`, however many snapshots were skipped, and is applied with the REND-14 restart rule; with a different generation the animation ends and content is shown without animation. Unit test: five scrolling flushes consumed one at a time and the same five consumed only at the end produce the same total offset and the same rows drawn in the first frame.
- "Reduce motion" is read from `NSWorkspace.shared.accessibilityDisplayShouldReduceMotion` and observed for changes.
- While any animation is active the display link stays running; it pauses when all offsets reach 0 (REND-12 lists animation steps as a trigger).
- Scroll animation duration and the multigrid flag are read from `Settings` defaults (80 ms, on); the Settings UI arrives in Phase 8.

**Steps**
1. Layout events and `Compositor` with unit tests: overlapping floats ordered by `compindex`, hidden then re-shown grid, closed grid, message grid position.
2. Integration tests with multigrid attach, comparing `Compositor.composedText` with `screenstring()`: splits; a floating window opened with `nvim_open_win` over two splits; two overlapping floats with different `zindex`; a multi-line message that scrolls the message grid; `:only` closing windows.
3. Renderer changes for positioned grids.
4. Recorded-event unit tests for animation assembly: a batch with `grid_scroll` before `win_viewport` and the same batch with `win_viewport` first produce identical animation state; two scrolls in one flush; a window with top and bottom margins; a scroll arriving mid-animation. Then `ScrollAnimator` and `ScrollAccumulator` unit tests: every clause of REND-14 (|d| equal to height animates, height + 1 does not; summing within a flush; restart during an animation; overflow ends it; D = 0; reduce motion) and of MOUSE-4 and MOUSE-5 (remainders, sign changes, gesture end, momentum end, non-precise rounding up).
5. Mouse handling; manual checklist for MOUSE-1 to MOUSE-5, GRID-8 visual check with a completion popup and a floating terminal, REND-14 visual check including a window with a winbar (margins stay still).

**Acceptance criteria**
- All multigrid integration scenarios report zero mismatched cells.
- Unit tests for animation and scroll accumulation pass.
- Manual: clicking any visible cell, including inside a float, moves the cursor there; trackpad scrolling of one cell height sends exactly one wheel step (verified with a debug counter); with `:set mouse=`, clicks send nothing and scrolling still works.
- With multigrid set off in defaults, Phase 2 scenarios still pass and no `win_*` events are received.

**Risks**
- Neovim multigrid bugs on reattach (open upstream issues). Mitigation: the Multigrid setting; Phase 9 tests `:restart` in both modes.
- `scroll_delta` is approximate for jumps larger than a screen; REND-14 already excludes those.

---

## Phase 7 — Text rendering completeness and fonts

**Goal:** ligatures, procedural box drawing, `guifont` and `linespace`, clickable URLs, resize appearance.

**Requirements:** GRID-12 (applied), REND-7, REND-8, REND-13, REND-16, FONT-2, FONT-3, FONT-4 (mechanism), FONT-5, FONT-6, TEST-1 (`guifont` parsing).

**Files to create or modify**
- `Sources/KeyInput/GuiFont.swift` — `parse(_:) -> [GuiFontEntry]` with name, optional size, bold, italic, and a `valid` flag (FONT-2).
- `Sources/NeoMacRender/Shaper.swift` — runs become maximal sequences of adjacent non-empty cells in one row with the same highlight id; the ligatures flag selects the Core Text ligature attribute (REND-7); a glyph produced from several cells is drawn as one quad spanning them.
- `Sources/NeoMacRender/BoxDrawing.swift` — procedural geometry for U+2500–U+259F and U+E0B0–U+E0B3 from cell size; rasterized into the atlas per (code point, cell size) (REND-8).
- `Sources/NeoMacRender/FontSelection.swift` (in the package so it can be unit-tested and used by the integration test, decision D5) — effective font per window: Settings font, overridden by `guifont`, adjusted by the per-window size delta (FONT-4); `linespace`; each change reports `unchanged`, `changed` or `unavailable(message)`. `EditorWindowController` acts on the outcome: on `changed` it gives the view the new font, which keeps the window's point size and reports the cells that now fit, sent as `nvim_ui_try_resize` (FONT-6); on `unavailable` it sends the FONT-3 warning with `nvim_echo`.
- `App/NeoMac/Editor/EditorView+Mouse.swift` — Command-click URL handling (REND-16).
- `App/NeoMac/Editor/EditorWindowController.swift` — window `backgroundColor` and title-bar appearance from default background (`titlebarAppearsTransparent = true`); live-resize behaviour (REND-13).

**Key decisions**
- REND-13: the Metal layer's `contentsGravity` is top-left and the drawable size tracks the view; areas outside the grids are cleared to the default background each frame. During live resize, frames are presented synchronously with the resize (`presentsWithTransaction = true` only while `inLiveResize`).
- URL click: the cell under a Command-click is looked up through `Compositor`; if its highlight has a `url` and the scheme, lower-cased, is `http`, `https` or `mailto`, open with `NSWorkspace` and do not send the press, drag or release for that click.
- Installed-family lookup for `guifont` uses `CTFontDescriptor` matching on family name, case-insensitive.

**Steps**
1. `GuiFont.parse` unit tests: single and multiple entries, underscores, `:h` sizes including fractional, `:b`, `:i`, clamping, each malformed form in FONT-2.
2. Shaper runs and ligature offscreen tests using a test fixture font: `Tests/Fixtures/Fonts/FiraCode-Regular.ttf` (SIL Open Font License; its `OFL.txt` is committed beside it, the file's SHA-256 is asserted by the test, and it is registered for the test process only with `CTFontManagerRegisterFontsForURL(…, .process, …)`; it is not part of the app bundle). These tests never skip for a missing font: `!=` with one highlight renders differently from the two glyphs separately; with two highlight ids it renders as two glyphs; setting off renders two glyphs; the default system font renders identically on and off.
3. Box-drawing offscreen tests: for a horizontal line across 10 cells, every pixel column in the line's row band is covered, at sizes 9 to 24 and `linespace` 0 to 6; the same for a vertical line across rows; corner pieces connect to both neighbours.
4. `FontController`; integration test: `:set guifont=NoSuchFont:h14` produces exactly one message containing `NoSuchFont` and keeps the grid size; `:set linespace=-3` leaves cell height equal to `linespace=0`.
5. URL click and resize appearance; checklist items for REND-13, REND-16, FONT-3, FONT-4, FONT-6.

**Acceptance criteria:** unit and offscreen tests pass; manual: `:set guifont=Menlo:h16` changes the font and the grid's column and row counts while the window frame is unchanged; dragging the window edge shows no stretching and no colour other than the default background in the uncovered strip.

**Release gate:** `make release-check` runs the whole test suite and fails if any test was skipped (including the Metal-unavailable skip from Phase 3); `scripts/release.sh` (Phase 11) runs it first.

**Risks:** ligature shaping cost on full-screen redraws. Mitigation: the shaped-run cache from Phase 3; PERF-3 is measured in Phase 12 with ligatures on.

---

## Phase 8 — Windows, menus, settings, appearance

**Goal:** the complete app shell around the editor.

**Requirements:** PLAT-3, PROC-3 (step c), PROC-13, KEY-8 (menu side), FONT-1 (chooser), FONT-4 (menu items), WIN-1, WIN-2, WIN-3, WIN-5, WIN-6, MENU-1, MENU-2, MENU-3, SET-1, CFG-2, CFG-3, APPR-1, APPR-2.

**Files to create or modify**
- `App/NeoMac/Settings/Settings.swift` (created in Phase 4) — no change beyond any accessor found missing.
- `App/NeoMac/Settings/SettingsWindow.swift` and `SettingsViews/*.swift` — SwiftUI panes (General, Text, Keyboard, Menu Shortcuts, Neovim, Updates) hosted in an AppKit window.
- `App/NeoMac/Settings/ShortcutRecorder.swift` — records a chord; enforces "must include Command" and the conflict rule with inline messages (MENU-2).
- `App/NeoMac/Menus/MainMenu.swift` — builds MENU-1 in code; key equivalents applied from `Settings`; `validateMenuItem` enables Copy only in `visual` or `visual_select` mode and disables server-command items when the front window has no server (OPEN-3 last sentence).
- `App/NeoMac/Menus/MenuActions.swift` — Save, Close, Close Window, Copy (`nvim_input("\"+y")`), Paste (`nvim_paste`), font size items. Commands (`write`, `confirm quit`, `confirm qall`) are run through one helper that sends `nvim_exec_lua` with an inline chunk (nothing is defined in the server, CFG-2): `local ok, err = pcall(vim.cmd, ...); if not ok then vim.api.nvim_echo({{err}}, true, {err = true}) end`. A failing command is therefore shown by Neovim in its own message area and message history, and NeoMac shows no alert (MENU-3); an RPC-level error from the call itself is logged only (RPC-7). The Phase 4 close flow is switched to this helper; spike S2's test is re-run against it.
- `App/NeoMac/App/WindowManager.swift` — list of editor windows, new-window creation with size memory (WIN-3), reopen handling (WIN-1), quit coordination (PROC-13).
- `App/NeoMac/Resources/neomac.lua` — the shim: creates augroup `NeoMac`; autocommands on `BufEnter`, `BufFilePost`, `BufModifiedSet`, `BufWritePost` that call `vim.rpcnotify(vim.g.neomac_channel, "neomac_buf", {name, modified, buftype})`; functions under `_G.NeoMac` (CFG-2). Whatever buffer an event fired for, the notification always describes the current buffer of the current window at that moment (`nvim_get_current_buf()`): its name, `modified` and `buftype`. A write or modification of a background buffer (for example `:wall`, or a plugin editing another buffer) therefore re-reports the unchanged current buffer and cannot replace the proxy state. The app clears the represented file when the name is empty or `buftype` is not empty, and sets the edited indicator from `modified` in every case. On installation the shim immediately sends one `neomac_buf` notification for the current buffer, so state that existed before installation (the file opened at startup) is reflected without waiting for an event. Every notification carries the wall-clock time of the Neovim event (`vim.uv.gettimeofday()`).
- `App/NeoMac/Editor/ProxyIconController.swift` — sets `representedURL` and `isDocumentEdited` from `neomac_buf` notifications (WIN-6).
- `App/NeoMac/App/AppearanceController.swift` — APPR-1 (`NSApp.appearance`), observes effective appearance, drives APPR-2.

**Key decisions**
- PROC-13: `applicationShouldTerminate` returns `.terminateLater` and asks every window to close (PROC-11 flow; external windows arrive in Phase 9). When all windows have closed it replies true. When any window reports "cancelled" (the mechanism proven in spike S2) it replies false; windows already closed stay closed.
- APPR-2 (a) uses the pre-attach hook from Phase 2: `nvim_set_option_value("background", …)` between CFG-1 and `nvim_set_client_info`, only for spawned servers and only when the setting is on. APPR-2 (b) and "setting turned on" send the same call to every attached window.
- The Lua shim is installed with `nvim_exec_lua` immediately after `nvim_ui_attach` is sent, for spawned and external servers alike; the shim is idempotent (clears the augroup first).
- KEY-8: because menu key equivalents are real `NSMenuItem` equivalents, AppKit dispatches them before `keyDown`; removing an equivalent in Settings is enough for the chord to reach `KeyTranslator`.
- WIN-5: `NSWindow.tabbingMode = .preferred` is not forced; the system preference decides. `tabbingIdentifier` is shared by all editor windows.
- "Applies: New windows" settings are read once when a window is created.

**Steps**
1. Confirm the Phase 4 `Settings` model covers every SET-1 row; add what is missing.
2. Main menu and actions; `WindowManager`; quit flow.
3. Integration test for MENU-3: on an unnamed modified buffer, run the Save action and assert the composed screen contains `E32` (Neovim's "No file name" error) and that the action returned no error to the caller.
3a. Lua shim, proxy icon; integration test: load the shim into headless Neovim, edit a file, modify it, write it, and assert the `neomac_buf` notifications carry the right name and modified flag; with two file buffers in two splits, modifying and writing the non-current one through `nvim_buf_set_lines` and `:wall` yields notifications that still name the current buffer with its own modified flag; `:enew` reports an empty name; `:terminal` and `:help` report a non-empty `buftype`; assert `:autocmd NeoMac` lists only the four events and that no mappings, commands or options changed (compare `:map`, `:command`, and `:set all` output before and after, excluding `background`) (CFG-2).
4. Appearance; integration test for APPR-2 (a): a user config that sets `background=light` wins over a pre-attach `dark`.
5. Settings window and shortcut recorder.
6. Checklist items for every MENU-1 row, MENU-2 (change, remove, conflict, no-Command), MENU-3, WIN-1, WIN-2, WIN-3, WIN-5, WIN-6 (including the 100 ms bound, measured from the Neovim event: the app logs, for each `neomac_buf`, its own wall-clock time when the window's represented file and edited flag have been applied minus the event time carried in the notification; the check requires every logged value over a 50-event session on a local server to be ≤ 100 ms; also that a file given on the command line shows its proxy icon without any further action), PROC-13 (cancel in the second of three windows), SET-1 "Applies" column for each row, APPR-1, APPR-2, CFG-3 (`fs_usage` filter on the Neovim config directory during a session shows no access by the NeoMac process).

**Acceptance criteria:** automated tests pass; all Phase 8 checklist items pass; `rg "import SwiftUI" App` lists only files under `App/NeoMac/Settings/` and the Acknowledgements window file added in Phase 11 (PLAT-3).

**Risks:** a Command chord whose menu equivalent has been removed might still be swallowed inside the app (by the responder chain, the Window menu's automatic items, or the input context) instead of reaching `KeyTranslator`. This is a defect to fix, not an exemption. Verification: a debug build logs every key-down event the app receives; the checklist removes every MENU-1 equivalent, presses Command with each letter, digit and US-layout punctuation key (with and without Shift and Option), and requires that every chord that appears in the log also arrives in Neovim (checked with a catch-all `<D-…>` mapping that records what fired). Chords absent from the log were consumed by macOS before delivery and are outside KEY-8 as SPEC.md Draft 8 states.

---

## Phase 9 — External servers and handover

**Goal:** attach to servers NeoMac did not start, and survive `:restart` and `:connect`.

**Requirements:** PROC-1 (no-server states, duplicate rule), PROC-6, PROC-7, PROC-12, PROC-14, PROC-17, GRID-1 (`restart`, `connect` handled), TEST-2 (`:restart` scenario).

**Files to create or modify**
- `Sources/NvimRPC/ServerAddress.swift` — `normalized(_:)` per PROC-17 (absolute path with symlinks resolved; host lower-cased).
- `Sources/NvimRPC/ServerAddress.swift` (was planned as `App/NeoMac/Server/Endpoint.swift`; see D12) — `struct Endpoint { var connection: .child | .address(ServerAddress) | .none; var owned: Bool }`, following the spec's "owned server" definition: `owned` is true for a spawned server and stays true across a `restart` handover; it becomes false after a `connect` handover and is false for PROC-14 and CLI-7 windows.
- `App/NeoMac/Editor/EditorWindowController.swift` — handover states `handingOver(kind, address, deadline)`; `restart` waits for channel close then connects; `connect` closes the old session first; 5-second deadline; failure sheet on timeout or duplicate; for the replacement session, in this order: allocate the new session generation (A3e) and a fresh `UIState`; create the session and register its callbacks tagged with that generation; only then begin PROC-3 and PROC-4; after `nvim_ui_attach` is sent, re-install the Lua shim and send the current size. Unit test with a scripted transport that delivers a `redraw` batch and then closes during the attach calls: the redraw is applied to the new `UIState` only, and the close is reported with the new generation.
- `App/NeoMac/App/WindowManager.swift` — address registry for the duplicate check; `openExternal(address:)`.
- `App/NeoMac/Menus/ConnectPanel.swift` — File ▸ Connect to Server… prompt (PROC-14).
- `Sources/NvimRPC/Handover.swift` — `HandoverTracker` (what a closing channel means: restart announced, child ended, external ended) and `RPCSession.exitWasCancelled` (D9).
- `Sources/NvimUI/ServerScripts.swift` — `prepareForMultigridAttach` and `resendFloatPositions` (D10).
- `App/NeoMac/Support/SelfTest+Handover.swift` — the handover checks of `make self-test` (D12).
- Spawned servers are started with `--embed` only; on `restart` the new server's address comes from the event.

**Key decisions**
- A channel close during `handingOver` never triggers PROC-8 or PROC-9; the old child process handle is dropped without signalling it. The child stays registered with `ChildReaper` (Phase 1), which reaps it and drains its stderr whenever it exits; that exit does not touch the window, the replacement connection or the CLI-5 final status. Integration test: after `:connect` to a second server, kill the first server and assert the window's session is still attached, its recorded final status is unchanged, and the first server's pid has been reaped.
- After `connect`, the endpoint is `.address(server_addr)` with `owned = false`, so closing the window detaches (PROC-12).
- After `restart`, the endpoint is `.address(listen_addr)` with `owned` unchanged. Neovim starts the replacement server itself, so it is not NeoMac's child: closing the window sends `confirm qall` when `owned` (PROC-11); a channel close is handled by the external-server branch of PROC-8 (window closes, no alert); and the CLI-5 final status is 0 because the exit status cannot be observed. These three rules are stated in SPEC.md Draft 7 (owned-server definition, PROC-8, CLI-5).
- Connection attempts during handover retry every 50 ms until the deadline, because the new server's socket may not exist yet.
- Connection contract (`connectUnix`, `connectTCP`, used here and by PROC-14 and CLI-7): each call takes an absolute deadline that covers name resolution and socket establishment, uses a non-blocking socket with `poll`, and is cancellable. On deadline or cancellation it closes every descriptor it opened and returns `.timedOut` or `.cancelled`; a result that completes after its caller has timed out or cancelled is discarded and its descriptor closed, so no late connection can attach. The handover's 5-second limit is one deadline shared by all retries; PROC-14 and CLI-7 use a 5-second deadline per attempt with no retry. Unit tests: connect to a non-routable address times out at the deadline with no descriptor leaked (descriptor count before and after); cancel during connect; a listener that accepts just after the deadline is not used.

**Steps**
1. `ServerAddress` unit tests (relative path, symlink, mixed-case host, `host:port` detection).
2. Unit tests for the ownership and final-status table: spawned → exit code; spawned → signal; spawned → restart → close (owned, status 0, `confirm qall` sent); spawned → connect → close (not owned, detach, status 0); external → restart → close (not owned, detach). Then headless integration tests through `UISession`: `:restart` (grid matches `screenstring()` afterwards, in single-grid and multigrid modes); `:connect <addr>` to a second headless server (grid then matches the second server's screen; first server process still alive); `connect` to an address nothing listens on (error after 5 s).
3. Window-level handover, external open, connect panel, duplicate check.
4. Checklist items: PROC-6, PROC-7, PROC-12 (server still running after window close, checked with `nvim --server <addr> --remote-expr 1`), PROC-14 failure alert text, PROC-17 both alert and failure-sheet paths.

**Acceptance criteria:** integration tests pass; checklist items pass; after `:restart` the proxy icon and `g:neomac_channel` are correct for the new server.

**Risks:** the `restart` event gains a `chan_config` parameter in Neovim 0.13; PLAT-6 already makes the parser ignore it, and 1.0 is verified on 0.12.x only. Recorded in section 3 as a follow-up after 1.0.

---

## Phase 10 — Opening files, environment and the CLI

**Goal:** files open correctly from Finder, drag-and-drop and the command line, with the right environment.

**Requirements:** PROC-2 (CLI arguments), MOUSE-6, OPEN-1, OPEN-2, OPEN-3, OPEN-4, ENV-1, ENV-2, ENV-3, ENV-4, CLI-1 through CLI-12, WIN-2 (CLI launch), TEST-1 (CLI argument parsing).

**Files to create or modify**
- `Sources/CLIProtocol/Arguments.swift` — parser for CLI-2 producing `.open(files, wait, nvimArgs)`, `.connect(addr)`, `.help`, `.version`, or `.usageError(message)` (CLI-7, CLI-8).
- `Sources/CLIProtocol/Messages.swift` — `Request`, `Reply` (`accepted`, `rejected`, `closed`) as `Codable`; strict decoding that rejects missing or mistyped fields (CLI-12).
- `Sources/CLIProtocol/Framing.swift` — 4-byte big-endian length frames, 16,777,216-byte limit.
- `Sources/neomac/main.swift` — resolves its own real path to find the enclosing `NeoMac.app`; connects to the socket; if that fails, launches the app with `NSWorkspace.openApplication` passing the argument `--launched-by-cli`, then retries the connection every 100 ms; sends the request; maps replies to exit statuses (CLI-11). One deadline of 10 seconds, measured from the start of the CLI process, covers launching, connecting, sending and receiving the `accepted` reply: if `accepted` (or `rejected`) has not been received when it expires, the CLI prints a message and exits 69 (CLI-4). The deadline does not apply to waiting for `closed`.
- `Sources/CLIProtocol/Server.swift`, `Client.swift`, `Socket.swift` (see D13; the plan had the server in the app and the client in `main.swift`) — creates the directory and socket (removing a stale file), `chmod 0600`, checks peer effective user id with `getpeereid`, one handler per connection, alert on creation failure (CLI-9).
- `App/NeoMac/CLI/CLIRequestHandler.swift` — creates the window (CLI-3, CLI-7), replies `accepted`, and for `wait` registers a completion that sends `closed` with the CLI-5 status. When no window is created it replies `rejected` with the words of the alert, before the alert is shown (CLI-10, D23).
- `App/NeoMac/Editor/EditorWindowController.swift` — records the CLI-5 "final status" (exit code, 128 + signal, 70, or 0) as the lifecycle progresses; reports it when the window closes.
- `App/NeoMac/Server/LoginEnvironment.swift` — ENV-2 capture as a lazily started async value: it starts at launch when the app was not launched with `--launched-by-cli`, and otherwise only when the first window that is not created by the CLI is requested. A session in which every window comes from the CLI never runs the shell (ENV-4); shell from `getpwuid`; 5-second limit then `SIGKILL`; parsing and success rule; ENV-3 fallback flag.
- `App/NeoMac/App/AppDelegate.swift` — `application(_:open:)` for OPEN-1 to OPEN-3; suppress the default window when launched with `--launched-by-cli` or with files (WIN-2).
- `App/NeoMac/Resources/Info.plist` — `CFBundleDocumentTypes` for `public.text`, `public.source-code`, `public.script`, `public.data` and `public.folder`, role Editor, rank Alternate.
- `App/NeoMac/Editor/EditorView+Drop.swift` — file drops (MOUSE-6).
- `project.yml` — build the `neomac` product and copy it to `Contents/Resources/bin/neomac` (CLI-1).

**Key decisions**
- `drop` commands (OPEN-3, MOUSE-6) are built by calling `nvim_call_function("fnameescape", [path])` and then `nvim_command("drop " + escaped)`, one file at a time, in order.
- Windows created before the login environment is ready wait for it (bounded by the 5-second limit); CLI-created windows never wait (ENV-4).
- The ENV-3 warning is delivered to the first editor window after its attach completes, once per app launch.
- The CLI sends its full `environ` and `getcwd()`; relative file arguments are made absolute in the CLI before sending.

**Steps**
1. `Arguments`, `Messages`, `Framing` with unit tests: every CLI-2 form, every CLI-7 conflict, every CLI-12 malformed case, frame-length limit, truncated frame.
2. `LoginEnvironment` with unit tests for the parser (non-matching names ignored, missing `PATH` is failure) and integration tests using stub shells: one that prints a banner before the environment, one that exits 1, one that sleeps 10 seconds.
3. `CLIServer`, handler and the `neomac` tool; integration tests that run the built CLI against a test instance of the server component with a fake window factory: accepted, rejected with protocol mismatch (both versions in the message), connection dropped before `accepted`, dropped while waiting, unparseable reply → 69, a server that accepts the connection but never replies → 69 after 10 seconds. A separate test launches the app component with `--launched-by-cli`, opens two CLI windows, and asserts the stub login shell was never executed (ENV-4).
4. Finder open handling, document types, drop handling.
5. Checklist items: OPEN-1 (appears in Open With for `.txt`, `.swift`, an extensionless file and a folder), OPEN-2 working-directory rule for file and folder, OPEN-3, OPEN-4, MOUSE-6, ENV-1 (Finder launch has the login shell's `PATH`; CLI launch has the caller's exported variable), ENV-3, ENV-4, CLI-3, CLI-4 (app not running), CLI-5 with `git commit` using `GIT_EDITOR="neomac --wait"`, `:cq 3` returning 3, a killed server returning 128 + signal after the sheet is closed, CLI-6 (`neomac -- -u NONE`), CLI-7, CLI-9 (socket permissions; a second user's connection refused, tested with `sudo -u nobody nc -U`).

**Acceptance criteria:** unit and integration tests pass; checklist items pass; `stat -f %Lp ~/Library/Application\ Support/NeoMac/cli.sock` prints `600`.

**Risks**
- Interactive login shells with slow or prompting startup files. Mitigation: the 5-second limit and ENV-3; stdin of the shell is `/dev/null`.
- `NSWorkspace` launch from a CLI tool when the app is quarantined or translocated. Mitigation: the CLI resolves the app from its own path; the checklist covers launching from `/Applications`.

---

## Phase 11 — Bundling, signing, updates, licensing

**Goal:** a notarized, self-updating disk image. Requires the three items in section 1.5.

**Requirements:** PLAT-1 (release build), BUND-1, BUND-2 (Developer ID), DIST-1 through DIST-6, LIC-1, LIC-2, LIC-3.

**Files to create or modify**
- `project.yml` — Sparkle 2 as a Swift package dependency; release configuration with hardened runtime; `SUFeedURL`, `SUPublicEDKey`, `SUScheduledCheckInterval = 86400`, `SUEnableAutomaticChecks` driven by the setting.
- `App/NeoMac/Updates/UpdaterController.swift` — wraps `SPUStandardUpdaterController`; binds "Automatically check for updates"; Check for Updates… action; delegate that routes "relaunch to install" through `WindowManager`'s PROC-13 quit flow and postpones installation when a window cancels (DIST-6).
- `App/NeoMac/App/AcknowledgementsWindow.swift` — SwiftUI text view listing bundled licenses (LIC-2).
- `App/NeoMac/Resources/Licenses/` — `Neovim-LICENSE.txt` copied from the fetched release by the build, `Sparkle-LICENSE.txt`, and one license file per third-party component compiled into the bundled Neovim (LIC-1).
- `scripts/license-inventory.sh` — reads the dependency list for the pinned Neovim tag (`cmake.deps/deps.txt` in the Neovim source at that tag: LuaJIT, libuv, tree-sitter and its bundled parsers, lpeg, luv, unibilium, utf8proc and any others listed), and fails if any listed component has no license file under `Licenses/`. `release.sh` runs it.
- `docs/release-setup.md` — one-time release bootstrap (below).
- `scripts/release.sh` — in this order: (1) delete `Vendor/nvim` and run `fetch-nvim.sh` with checksum verification (LIC-3: only the official artifact, never a local build); (2) `make release-check`; (3) clean build of the Release configuration with `NEOMAC_SIGN_NVIM_IN_BUILD=NO`, which copies that fetched artifact into the bundle unsigned and unmodified; (4) assert that `NeoMac.app/Contents/Resources/nvim/bin/nvim --version` prints the pinned version, that `lib` and `share/nvim/runtime` exist beside it, and that the SHA-256 of every file under the bundle's `nvim/` directory equals that of the same file under `Vendor/nvim/` (nothing has been signed or altered yet); (5) `sign-nvim.sh` with the Developer ID identity; sign the CLI, Sparkle helpers and the app, inside-out; zip the app and notarize it with `notarytool`; `xcrun stapler staple NeoMac.app`; create the disk image (`hdiutil`) from the stapled app; sign, notarize and staple the disk image too; run the DIST-2 verification commands on the app (`codesign --verify --deep --strict NeoMac.app`, `spctl --assess --type execute NeoMac.app`, `xcrun stapler validate NeoMac.app`) and `xcrun stapler validate NeoMac.dmg`; run `license-inventory.sh` and `verify-bundled-nvim.sh`; generate the appcast entry with Sparkle's `generate_appcast`.
- `App/NeoMac/Resources/NeoMac.entitlements` — hardened-runtime entitlements for the app itself: none for JIT; `com.apple.security.automation.apple-events` is not added.

**Key decisions**
- Update signing key: created once with Sparkle's `generate_keys`, which stores the private EdDSA key in the developer's login Keychain. Only the public key is committed (as `SUPublicEDKey`). The private key is exported once with `generate_keys -x` to a file that goes straight into the user's password manager as the backup and is then deleted from disk; it is never committed, never written to the repository directory, and never passed on a command line. `release.sh` signs through `sign_update` reading the Keychain item and fails if the item is missing. `docs/release-setup.md` records these steps, the Developer ID and `notarytool` Keychain-profile setup, and how to restore the key on a new machine.
- Automatic checks are silent on failure by using Sparkle's background check path (`checkForUpdatesInBackground`), which shows no error UI; user-initiated checks use `checkForUpdates`, which shows Sparkle's standard alerts (DIST-6).
- Sparkle configuration: `automaticallyChecksForUpdates` follows the setting; `updateCheckInterval = 86400`; `automaticallyDownloadsUpdates = false`, so nothing is downloaded or installed without the user choosing Install in Sparkle's prompt. Consequences for DIST-6: the only automatic network step is the appcast check, which is silent on failure; a download happens only after the user chose to install, and its failure shows Sparkle's standard error alert; installation always follows an explicit confirmation, whether or not editor windows are open.
- DIST-4 schedule: Sparkle stores the last check time in user defaults (`SULastCheckTime`) and at launch checks when the interval has elapsed, then re-arms a timer for the interval. The plan relies on that behaviour and verifies it against the spec's rule in step 4.
- DIST-5: no analytics code or dependencies; Sparkle's system-profile submission is disabled (`SUEnableSystemProfiling` false).
- The pinned Neovim version is one variable in `fetch-nvim.sh`; the release checklist includes bumping it to the latest 0.12.x (BUND-1).

**Steps**
1. Sparkle integration, updater controller, settings binding, menu item.
2. Acknowledgements window and license resources.
3. `release.sh`; produce a signed, notarized build.
4. Update tests against a local HTTPS appcast server that logs requests: (a) with `SULastCheckTime` set to 25 hours ago, launching produces an appcast request within 60 seconds; (b) with it set to 1 hour ago, no request occurs in 3 minutes; (c) with the setting off and the time 25 hours ago, no request occurs; (d) `updateCheckInterval` reads 86400 at run time; (e) Check for Updates… produces a request immediately in all three cases; (f) a higher version installs after the user confirms; (g) an archive altered after signing is refused; (h) an appcast entry whose archive URL returns 404 shows Sparkle's error alert after the user chooses Install; (i) with the server stopped, an automatic check shows nothing; (j) with three windows, where the first has no unsaved changes and the second does: cancelling Neovim's unsaved-changes prompt in the second during relaunch leaves the old version running, the first window closed (its server exited), and the second and third open, as PROC-13 specifies.
5. Checklist items: DIST-1 to DIST-6, LIC-1 to LIC-3, BUND-2 on the notarized build on a second Mac or a fresh user account.

**Acceptance criteria**
- `codesign --verify --deep --strict NeoMac.app`, `spctl --assess --type execute NeoMac.app` and `xcrun stapler validate NeoMac.app` all succeed on the app copied out of the disk image; `xcrun stapler validate NeoMac.dmg` also succeeds.
- `license-inventory.sh` exits 0, and the Acknowledgements window shows every file under `Licenses/`.
- `git log -p` and the working tree contain no private key material (`rg -l "PRIVATE KEY"` and a search for the exported key's file name return nothing).
- `verify-bundled-nvim.sh` passes against the notarized app.
- With the network disabled, launching the app shows no alert and opens an editor window; Check for Updates… shows Sparkle's error alert.
- A network capture during 10 minutes of editing with automatic checks off shows no connections from the NeoMac process (DIST-5).
- The disk image contains `NeoMac.app` (DIST-3).

**Risks**
- Notarization rejects the bundled Neovim's entitlements. Mitigation: S3 already minimised the set; VimR ships with a superset, so acceptance is expected.
- Section 1.5 items unavailable. Mitigation: Phase 12 does not depend on notarization and proceeds; release is blocked until they exist.

---

## Phase 12 — Performance, checklist completion, release readiness

**Goal:** measure every PERF requirement, fix what misses, complete TEST-3 and TEST-4.

**Requirements:** PERF-1 through PERF-9, KEY-10 (under load), TEST-3, TEST-4.

**Files to create**
- `scripts/make-reference-file.sh` — writes the spec's reference file (10,000 lines, 80 characters each).
- `scripts/perf/collect.sh` — records an Instruments trace with the NeoMac signposts for a scripted scenario and exports interval durations as CSV (`xctrace export`).
- `scripts/perf/percentiles.py` — prints p95 and p99 per signpost name and pass or fail against the PERF thresholds given the display refresh rate.
- `scripts/perf/keyrepeat.swift` — posts synthetic key-down events at the maximum repeat rate through `CGEvent` for PERF-4 and PERF-6 (requires Accessibility permission on the test machine).
- `scripts/perf/window-open.sh` — runs `neomac` on the reference file 20 times, reading a `FirstFileFrame` signpost (PERF-7).
- `docs/perf-results.md` — recorded results with hardware model, macOS version, refresh rate (TEST-4).
- `docs/requirements-coverage.md` — every requirement id mapped to an automated test name or a checklist item (TEST-3).

**Measurement definitions**
- Clock: every timestamp is in the `mach_absolute_time` domain, converted to nanoseconds with `mach_timebase_info`. That is the domain of `CACurrentMediaTime()`, of `NSEvent.timestamp` and of `MTLDrawable.presentedTime` (both expressed in seconds), so those are multiplied by 10⁹ and compared directly with `mach_absolute_time()` readings taken on the reader thread and write queue. `mach_continuous_time` is not used, because it keeps counting during sleep and the others do not. A self-check at harness start reads `CACurrentMediaTime()` and `mach_absolute_time()` back to back and fails the run if they differ by more than 1 ms; a controlled-delay check inserts a known 20 ms sleep between a read timestamp and an artificial presentation and requires the measured interval to be 20 ms ± 2 ms.
- Read time: the reader thread records `mach_absolute_time()` immediately after the `read()` that completes a `redraw` notification, and attaches it with the flush sequence number to that notification's flush.
- Presentation time: `MTLDrawable.addPresentedHandler` supplies `presentedTime` for each presented frame; the frame records the flush sequence number of the snapshot it drew.
- PERF-3 sample: for every visible-change flush with sequence number n, the sample is the `presentedTime` of the first frame whose snapshot sequence number is ≥ n, minus n's read time. A frame that skips superseded snapshots therefore closes the samples of all of them. The reader thread keeps the pending (n, read time) pairs in a ring of at most 1,024 entries; if the ring is full the oldest pair is dropped and a drop counter is incremented, so bookkeeping stays bounded in normal use even if presentation stalls. The same bound and counter apply to pending key samples. The presented handler emits one `FlushToPresent` signpost interval per pair. The perf scripts read the drop counters at the end of a run and discard the run if either is non-zero.
- PERF-2 sample: from the entry of whichever AppKit handler first receives the direct-key event (`keyDown`, or `performKeyEquivalent` for the KEY-7 chords delivered there; the timestamp is taken as the first statement of both) to the completion of the `write()` that carries the encoded `nvim_input`, recorded on the write queue. The measured key set includes at least one chord from each path.
- PERF-4 sample: the app is started with `--perf-expect <string>` and the harness, in insert mode on an empty first line, types that string one key every 100 ms in batches of 100 characters (well inside the 200-column reference grid, so no line wraps). After each batch the harness sends `<Esc>cc`, which empties the line and returns to insert mode at column 0, and waits 200 ms; those setup keys are not sampled. Ten batches give 1,000 samples. Key k (counting from 0 within its batch) is expected to appear in the cell at row 0, column k of the buffer window's grid. At each flush the reader thread checks, for the oldest key not yet matched, whether that cell now holds the expected character; the first flush where it does is key k's echo flush. The sample is that flush's presentation time (as defined for PERF-3) minus k's `keyDown` entry time. A flush that changes something else first (cursor only, statusline) does not match and is not attributed. A key with no matching flush within 1 second invalidates the run.
- PERF-5 sample: time from the first byte of the notification being handed to the decoder to the end of applying its last event, on the reader thread.

**Steps**
1. Generate the reference file; add the `FirstFileFrame` signpost, the read-time and presented-handler plumbing above, and a frame counter exposed to the scripts.
2. PERF-1: 10-second idle sample of presented frames (signpost count) and CPU time (`proc_pid_rusage` delta).
3. PERF-2, PERF-3, PERF-4, PERF-5 from signposts over at least 1,000 samples each, on the built-in display and on a 60 Hz external display if available.
4. PERF-6: hold `<C-e>` via the synthetic key script on the reference file; check PERF-3 and that sent-input count equals event count.
5. PERF-7; then PERF-8: open the reference file in the reference config, press `<C-f>` repeatedly (one press every 50 ms, sent by the synthetic key script) until the last line is displayed, wait 5 seconds, and read the physical footprint of the NeoMac pid with the `footprint` tool; the Neovim process is not included.
6. For each miss, profile and fix, then re-measure. Expected hot spots: main-thread hop latency, instance-buffer rebuilds, shaping cache misses.
7. Fill `docs/requirements-coverage.md` by script: list all requirement ids from `SPEC.md`, fail if any id has neither a test reference nor a checklist item.
8. Run the entire manual checklist on macOS 15 (a VM or second machine) and on macOS 27; record results.

**Acceptance criteria:** PERF-1 through PERF-8 met and recorded; the coverage script reports zero unmapped requirement ids; every checklist item is marked passed on both macOS versions; `make test` passes.

**Risks**
- ProMotion displays lower their refresh rate when no frames are presented, and REND-12 forbids presenting idle frames to keep the rate up. If PERF-4 misses on a 120 Hz display for this reason, the fix is a spec change (allow keep-alive frames for a bounded time after input), which must be agreed with the user before implementing.
- No macOS 15 machine available. Mitigation: a macOS 15 virtual machine on Apple Silicon; Metal works in the Virtualization framework's guest.

---

## 2. Requirement coverage by phase

| Area | Requirement → phase |
|---|---|
| PLAT | 1→0,11 · 2→0 · 3→0,8 · 4→2 · 5→2,4 · 6→2 · 7→4 |
| PROC | 1→4,9 · 2→4,10 · 3→2,8 · 4→2,6 · 5→4 · 6→9 · 7→9 · 8→4 · 9→4 · 10→4 · 11→4 · 12→9 · 13→8 · 14→9 · 15→4 · 16→4 · 17→9 |
| RPC | 1→1 · 2→1 · 3→1 · 4→1 · 5→1,4 · 6→2 · 7→4,8 · 8→1,2,4 · 9→2 |
| GRID | 1→2,4,9 · 2→6 · 3→2 · 4→2 · 5→2 · 6→2 · 7→2 · 8→6 · 9→6 · 10→4 · 11→4 · 12→2,7 |
| REND | 1→3 · 2→3 · 3→3 · 4→3 · 5→3 · 6→3 · 7→7 · 8→7 · 9→4 · 10→4 · 11→4 · 12→3,4 · 13→7 · 14→6 · 15→3 · 16→7 |
| FONT | 1→3,8 · 2→7 · 3→7 · 4→7,8 · 5→7 · 6→7 |
| KEY | 1→5 · 2→4,5 · 3→4 · 4→4 · 5→4 · 6→5 · 7→4 · 8→5,8 · 9→4 · 10→4,12 |
| IME | 1–7→5 |
| MOUSE | 1–5→6 · 6→10 |
| WIN | 1→8 · 2→8,10 · 3→8 · 4→4 · 5→8 · 6→8 |
| MENU | 1–3→8 |
| OPEN | 1–4→10 |
| ENV | 1–4→10 |
| CLI | 1–12→10 |
| SET | 1→8 |
| CFG | 1→2 · 2→8 · 3→8 |
| APPR | 1→8 · 2→8 |
| BUND | 1→0,4,11 · 2→4,11 · 3→4 |
| DIST | 1→0,11 · 2–6→11 |
| LIC | 1–3→11 |
| PERF | 1–8→12 · 5→2,12 · 9→4 |
| TEST | 1→1,2,4,7,10 · 2→2,6,9 · 3→every phase,12 · 4→12 |

## 3. Decision log

Updated during implementation. Entries so far are the planned spikes.

| Id | Question | Where resolved | Outcome |
|---|---|---|---|
| S1 | Does Neovim accept the exact key notation KEY-5 emits? | Phase 4 step 2 | Yes. Each of the fourteen notations, sent through `nvim_input`, runs the mapping defined with that left-hand side and no other (test `neovimAcceptsTheKeyNotationNeoMacSends`, Neovim 0.12.6). No change to KEY-5. |
| S2 | Does a cancelled `confirm qall` return a response to the request? | Phase 4 step 3 | Yes. After Cancel the `nvim_command("confirm qall")` request returns normally and the channel stays open; after No the channel closes and the process exits with status 0 (test `aCancelledQuitPromptIsToldApartFromAQuit`). The fallback is not needed. While the prompt shows, `nvim_get_mode` reports mode `r?` with `blocking` false. |
| S3 | Smallest entitlement set for the bundled Neovim (BUND-2) | Phase 4 step 5 | Not yet run. The scripts exist (`make fetch-fixtures verify-nvim`), and the debug build embeds Neovim signed ad hoc with the hardened runtime and the three starting entitlements, with which it starts and runs. Running the verification, and then removing entitlements one at a time, is outstanding. |
| F1 | `restart` event `chan_config` parameter in Neovim 0.13 | after 1.0 | not planned for 1.0 |
| D1 | What should the decoder do with a MessagePack string that is not valid UTF-8? The plan first said to reject it as invalid data. | Phase 1 | Decode it, replacing each invalid sequence with U+FFFD. Neovim strings are byte strings: the integration test `aStringFromNvimThatIsNotUTF8DoesNotEndTheSession` shows Neovim 0.12.6 sending a lone `0xff` in a `str`. Rejecting would end the session under RPC-5 for something as ordinary as a file name in another encoding. SPEC.md does not cover this case; RPC-5 is unchanged. |
| D2 | What does an embedded Neovim do when its standard input closes? | Phase 1 (observed) | It exits with status 1 and writes nothing to standard error (test `closingTheSessionEndsAnEmbeddedNvim`). Closing the pipe is therefore not a clean quit: Phase 4 must quit an owned server with a quit command (PROC-11), or its exit status is reported as a failure under CLI-5. |
| D3 | Can a request to Neovim go unanswered while Neovim is healthy? | Phase 2 (observed) | Yes. Neovim can stop inside an API call at its "Press ENTER" prompt: `nvim_buf_set_lines` did, after a swap-file message, when several test instances shared one swap directory. It answers once a key is pressed. So no request made after attach may be assumed to return promptly, nothing on the main thread may wait for one, and the screen must keep updating meanwhile (which it does: the prompt is drawn by redraw events). Test instances run with `-n` (no swap file). |
| D4 | What is sent for a direct key whose only modifier is an Option key left to the layout (possible only outside text-entry modes with "Use input method in: Text-entry modes only")? Read literally, KEY-5 gives `<` + no prefixes + character + `>`, for example `<π>`, which Neovim reads as four characters of text. | Phase 4 | The character itself, as KEY-3 sends an unmodified key: `π`. No modifier is being stated, so there is nothing to put in angle brackets. Flagged for the user's review as a reading of KEY-5. |
| D5 | Where does app logic that needs no window live? | Phase 4 | In a package module, `NeoMacCore`: `Settings`, the server command line (`ServerCommand`), grid sizing and the cursor blink schedule, each with unit tests. The app target has no test bundle, and decision A1 already puts everything testable without a window in the package. `App/NeoMac/Settings/Settings.swift` in this plan is therefore `Sources/NeoMacCore/Settings.swift`. |
| D6 | What is a run for ligature shaping? | Phase 7 | A maximal sequence of adjacent cells in one row with the same highlight id, each holding a single-width character drawn from the font. A space ends a run, as does a double-width character and a box-drawing character. REND-7 as written would also join cells across a space; no font in use forms a ligature across one, and ending runs at spaces makes runs words, which recur and are found again in the shaped-run cache. Flagged for the user's review as a narrowing of REND-7. |
| D7 | Which buffer does an autocommand see as current? The plan had the shim report `nvim_get_current_buf()` from inside each autocommand. | Phase 8 (observed) | Not always the user's. While an autocommand runs for a buffer that is not current (`:wall`, or `nvim_buf_set_lines` on a background buffer), Neovim makes that buffer current for the autocommand's duration, so the report named the background buffer. The shim now defers the report with `vim.schedule` to just after the autocommand, when the user's buffer is current again; the time it carries is still the event's. Events in one pass of the event loop give one report. |
| D8 | How are the shim and the command helper delivered? | Phase 8 | As Lua text in the package (`ServerScripts`), sent with `nvim_exec_lua`, not as the resource file `neomac.lua`: one source used by the app and by the integration tests. The buffer reports are installed when `nvim_ui_attach` has returned, not at the moment it is sent; the report made on installation covers the buffer already current. The command helper echoes Neovim's own text for an error with the Lua wrapping removed, because the full text is long enough to wrap and a wrapped message stops at "Press ENTER" (decision D3). |
| D9 | Does a `restart` event mean the server is going to exit? | Phase 9 (observed with Neovim 0.12.6) | No. Neovim sends the event before it runs the command that quits (`:qall`, or the `+cmd` given), and that command can be refused (`E37` with unsaved changes) or cancelled at its prompt (`:confirm restart`). The server then carries on and nothing listens at the announced address. Acting on the event at the next channel close, whenever that came, would make an ordinary `:quit` minutes later wait 5 seconds and end in the failure sheet. So the announcement is withdrawn when the server says it is no longer exiting: after the event NeoMac asks for `v:exitreason` (`RPCSession.exitWasCancelled`), again every 100 ms while the answer still names the restart (the prompt is up, or autocommands are processing events on the way out), and forgets the restart when the answer is empty. A restart that goes through never answers: the channel closes first. A Neovim without `v:exitreason` cannot say, and the announcement stands. `HandoverTracker` holds this; announcements are numbered so a late answer about an old one cannot withdraw a newer one. Integration test: `aRestartNeovimDoesNotGoThroughWithIsToldApartFromOneItDoes`. PROC-6 is unchanged: a restart that happens is followed exactly as it says. |
| D10 | What does a multigrid UI receive when it attaches to a server another multigrid UI was on? | Phase 9 (observed, and read in the Neovim 0.12.6 source: `ui_detach_impl`, `win_grid_alloc`, `win_ui_flush`) | Each window's grid, empty, and no `win_pos`: the window would show nothing. When the last UI detaches Neovim does not recompute which extensions are in use, so it stays in multigrid mode, keeps the window grids marked as drawn, and has already cleared each window's "position changed" mark. NeoMac therefore prepares such a server before `nvim_ui_attach` (`ServerScripts.prepareForMultigridAttach`, run as a PROC-3 step for servers that were already running: PROC-14, CLI-7 and the target of `:connect`): a Lua UI callback is attached and detached, which makes Neovim recompute its extensions (none, with no UI); every tab page is visited and drawn, which without multigrid makes Neovim give up each window's grid; and every tab page is visited once more, which marks its windows as moved. This runs from a tab page added and removed again, with autocommands off, and only when no UI is attached. After the attach, floating windows of the current tab page have their configuration set to what it already is (`resendFloatPositions`), because a float keeps its grid and so loses its mark at the first draw. Integration test `aSecondMultigridUIOnAServerIsSentItsWindows` checks both that the unprepared attach is incomplete (so the workaround can be removed when Neovim changes) and that the prepared one matches `screenstring()` in every tab page with no change to tab pages, windows, buffers or window sizes and no autocommand run. Not covered: a server that has another UI attached at the time (two UIs on one server are non-goal 12). A failure of the preparation does not fail the attach. |
| D11 | Is `background` set before attach for the server Neovim starts on `:restart`? | Phase 9 | No: PROC-3 (c) and APPR-2 (a) say "for a spawned server only", and the replacement is not spawned by NeoMac. The consequence is visible: with background sync on and a light appearance, a window that has been through `:restart` shows Neovim's default (`dark`) unless the user's configuration sets `background`, until the appearance next changes (APPR-2 b). The replacement is started with the same arguments as the server it replaces, so it also waits for a UI before loading the configuration, and the same pre-attach step would work for it. **Open question for the user:** should PROC-3 (c) and APPR-2 (a) cover an owned server that replaced a spawned one? If so it is a one-line change (`child != nil` becomes `tracker.endpoint.owned` in `EditorWindowController.beginSession`) and a SPEC amendment. |
| D12 | Where do the Phase 9 pieces live? | Phase 9 | `Endpoint`, `AttachmentEnd`, `HandoverTracker` and `RPCSession.exitWasCancelled` are in the package (`Sources/NvimRPC/ServerAddress.swift`, `Handover.swift`) so the ownership table and the close rules have unit tests; the plan had `Endpoint` in the app. The window keeps `ChildProcess` itself and drops it at a handover. The app self-test (`make self-test`) now also drives `:restart`, `:connect`, a window on an external server, the duplicate rule by both routes, a failed connection, and closing by detach (`App/NeoMac/Support/SelfTest+Handover.swift`). |
| D13 | Where do the command-line pieces live, and how are they tested? | Phase 10 | The socket server (`CLIServer`, `CLIConnection`), the tool's whole behaviour (`CLIClient`) and the launch argument are in the package module `CLIProtocol`, not the app, so the tool and the app's side are tested against each other without the app: every CLI-11 outcome in process, and the built `neomac` binary run as a process (including the 10-second give-up). The app adds only `CLIRequestHandler`, which makes the window and answers. `LoginEnvironment` and `LoginEnvironmentSource` are in `NeoMacCore`, tested with stand-in shell scripts; the shell is started in a session of its own with `/dev/null` as input and default signals, and killed by process group at the time limit. In debug builds only, the tool honours `NEOMAC_CLI_SOCKET` so tests and the self-test use a socket of their own and never touch a NeoMac the user has running. |
| D14 | Smaller choices made in Phase 10. | Phase 10 | (a) A dropped or opened file is opened with one `nvim_exec_lua` per file that runs `drop` on `fnameescape(path)` (`ServerScripts.dropFile`), not `nvim_call_function` followed by `nvim_command`: one message per file, in order, with nothing awaited, and Neovim shows its own error if it refuses. Tested with file names containing spaces, `%`, `#`, `\|`, quotes, `$`, a tab and a leading `-` or `+`. (b) `neomac --server` to an address already open in a window, or to one that cannot be reached, is answered `rejected` with the text of the alert the app shows, so the tool prints it and exits 69: no window was created, which is what `accepted` reports. (c) A window whose Neovim is too old (PLAT-5) or whose attach failed ends a `--wait` with status 70; CLI-5 does not list PLAT-5, and 0 would tell the caller the edit succeeded. (d) The socket is made private by `bind`, `chmod 0600`, then `listen`; nothing can connect before `listen`. Narrowing the process's umask around `bind` was tried first and withdrawn: it is process-wide, and corrupted the permissions of directories other threads created at that moment. (e) The Xcode target for the tool is `NeoMacTool` (product `neomac`, module `NeoMacCLI`): a target named `neomac` shares its build directory with the app target `NeoMac` on a case-insensitive volume. (f) A self-test launch gives every server `--clean -n` and never runs the login shell; its window manager is built that way rather than each call remembering to. |
| D15 | How much of Phase 11 can be done without the section 1.5 items? | Phase 11 (part) | **Done:** the license texts (LIC-1), collected by `scripts/collect-licenses.sh` from the sources named in the pinned Neovim's own `cmake.deps/deps.txt`, each archive checked against the SHA-256 that file gives, with a `MANIFEST.txt` of where each came from; `scripts/license-inventory.sh`, which fails when any listed component has no text (three are excluded with reasons: the Windows clipboard helper, the optional wasmtime, and the uncrustify formatter); the Acknowledgements window (LIC-2), an AppKit list-and-text window rather than SwiftUI, checked by the self-test against the bundle's contents; `scripts/release.sh` and `docs/release-setup.md`, **written and not run**. **Blocked on the user:** the Developer ID certificate and notarization profile (DIST-2, DIST-3, BUND-2 on a notarized build), the appcast address and the creation of the update signing key in the user's Keychain (DIST-4, DIST-6), and with them all of Sparkle: the package dependency, `UpdaterController`, the "Automatically check for updates" behaviour, Check for Updates… (which stays disabled), `sparkle.txt`, the appcast step of `release.sh`, and the update tests of step 4. Sparkle is left out entirely rather than half-configured: without a feed address and a public key it cannot run, and nothing about it could be verified. Bundle identifier: still the default `com.dshills.neomac`, unconfirmed. |
| D16 | How much of Phase 12 has been done? | Phase 12 (part) | **Done:** `scripts/requirements-coverage.py` writes `docs/requirements-coverage.md` from the tests, the self-test and the checklist, and fails when a requirement has none (TEST-3); `make release-check` runs it with `--check`. All 150 requirements are mapped; sixteen that were tested but not named in a test now are, and PLAT-1, PLAT-2, PERF-1 to PERF-4, PERF-6 to PERF-8 and TEST-1, TEST-3, TEST-4 have checklist items. `scripts/make-reference-file.sh` writes the reference file. `docs/perf-results.md` records the machine and PERF-5 (0.49 ms at p95 against 4 ms). **Not done:** the measurement harness (`scripts/perf/collect.sh`, `percentiles.py`, `keyrepeat.swift`, `window-open.sh`, the `FirstFileFrame` signpost and the read-time and presented-time plumbing), so PERF-1 to PERF-4 and PERF-6 to PERF-8 are unmeasured; and the manual checklist, of which no item has been run by a person on either macOS version. The harness posts synthetic key events with `CGEvent`, which needs the Accessibility permission and a watched run, and the refresh-interval limits call for a 120 Hz display as well as the 60 Hz one this machine has: both are the owner's to arrange. |
| D17 | How are PERF-1 to PERF-8 measured, and what did the first measurement show? | Phase 12 | **Harness.** The app measures itself: started with `NEOMAC_PERF=<dir>` it runs the scenarios (`App/NeoMac/Support/PerfRun.swift`), writes every sample to `samples.csv`, and `scripts/perf/percentiles.py` judges them; `make perf-run` does the whole thing on a release build. This replaces three things in the Phase 12 file list. (a) `keyrepeat.swift`: keys are real key-down events put on the app's own event queue, which from AppKit onwards is the path of a key from the keyboard, needs no Accessibility permission and cannot reach another app. (b) `xctrace` export in `collect.sh`: the exact figures need a drawable's `presentedTime`, which a signpost cannot carry as an end time, so the samples are logged directly; the signposts remain for Instruments (PERF-9), `KeySend` now ending on the write queue and `FlushToPresent` begun on the reader thread with the exact read-to-presentation time noted at its end. (c) `window-open.sh`: the run starts the bundled `neomac` itself and passes its start time in the environment. The definitions of section "Measurement definitions" are otherwise followed: read time stamped on the reader thread after each `read()` (`RPCSession.Handlers.onRead`), a ring of at most 1,024 flush times with a drop counter (`UISession.takeFlushTimes`), the echo of each typed character matched to the first state that shows it (`EchoTracker`), and the two clock checks. A run stops if its window is not in front. Like the self-test it uses `--clean`, never the login shell, and settings and a socket of its own. **Results** (`docs/perf-results.md`; M4 Pro, 60 Hz, release): PERF-1, 2, 5, 7, 8 and the KEY-10 half of PERF-6 are met; PERF-4 is on its limit (35.2 ms against 35.33 ms, and over it in one run of four), so not reliably met; **PERF-3 (47.5 ms at p99) and PERF-6 (48.6 ms) are not met against 33.33 ms.** **One fix made:** frames are drawn as soon as they are wanted instead of at the display link's next callback (plan decision A9 had the link drive every frame), which took the median from 43.8 to 28.1 ms and PERF-4 from 49 ms to its limit; the link now only paces animations. **Tried and rejected by measurement:** `presentsWithTransaction`, and more than one draw per refresh interval. **Open, for the user:** a frame reaches the screen on the second refresh after it is drawn, so PERF-3's limit of two intervals is the window server's own worst case with nothing left for the app; drawing late in each interval would bring the p99 to about two intervals plus a few milliseconds but not under. The limit needs a decision before more is built. |
| D18 | Should frames be drawn late in each refresh interval, to cut the 48 ms tail of PERF-3? | Phase 12 (user asked for it to be built, 2026-11-24) | Built, measured, and **left off by default** (`NEOMAC_DRAW_LATE=1` turns it on). `FramePacer` (`NeoMacCore`, unit-tested) learns where the refreshes fall from the times frames were shown, draws one frame per refresh a margin ahead of it, sets the margin from how long recent frames took to draw, and stops for two seconds after any frame that misses its refresh. With the machine quiet it brought PERF-3 from 47.5 to 34.8 ms and held PERF-4 at 35.0 ms, in every such run; refresh prediction and the timer were exact. It is off because in three other runs most frames missed their refresh, for a reason not visible to the app, and each miss costs a whole refresh, which made typing worse than drawing at once; and because it did nothing for scrolling (PERF-6 stayed at 48.6 ms), where frames were late whatever the margin. (Those frames take 3 to 4 ms from start to hand-over in the app, but 0.6 ms to draw without a window, `ScrollPerfTests`; the rest is probably the wait for a drawable, now recorded as `DrawableWait` and not yet measured.) Also tried and rejected by measurement: a margin from the GPU's completion time, and skipping a refresh after a late frame. The measurement run gained what this needed: the refresh each paced frame was drawn for and the one it was shown at, draw durations, timer lateness, and options for partial and fixed-margin runs. Drawing at once (D17) remains the behaviour, with one change to how it is scheduled: a precise timer in place of a dispatch delay. PERF-3 and PERF-6 remain unmet and the decision about their limit remains open. |
| D19 | Why did the render tests sometimes hang, and what was done? | After Phase 12 (observed) | A process that asks Core Text to find or derive fonts on several threads at once can be left with every one of those calls waiting for the system font registry's reply, for good. The test suite does exactly that (many tests create a `FontSet` at the same moment, one of them just after registering the fixture font), and hung this way about one run in ten on its own and more often in a full run. `FontSet` now makes those calls one at a time, under a lock (`FontSet.withRegistry`), and the tests register their font under the same lock; 30 runs in a row then passed. The app asks only from the main thread, so nothing changes for it. Also made reliable: the descriptor-leak test of Phase 9, which compared the whole process's descriptor count around one attempt while other tests ran, now makes twenty attempts and requires that the count did not grow by anything like twenty. *Extended 2026-11-25:* the hang came back once, with one thread creating a font under the lock and another shaping text that needed a fallback font, which is also a call to the font registry and was not under the lock. Shaping a run that is in neither cache now holds the lock too (`Shaper.shapeWithCoreText`). The app is unaffected either way: it shapes and creates fonts on the main thread only. |
| D20 | Do the figures of D17 and D18 hold on a machine left alone, and where do a scroll frame's 3 ms go? | After Phase 12 (user freed the machine for tests, 2026-11-24) | **They hold for drawing at once.** Three runs one after another with nothing else running gave PERF-3 47.4 to 47.7 ms, PERF-4 35.15 to 35.31 ms (limit 35.33), PERF-6 48.5 ms, and PERF-1, 2, 7, 8 and the KEY-10 half of PERF-6 met each time: PERF-3 and PERF-6 are a refresh interval over their limit on a quiet machine too. **They do not hold for drawing late.** D18 says it brought PERF-3 to 34.8 ms "with the machine quiet, in every such run"; in three runs made straight after, equally quiet, it was worse than drawing at once every time (PERF-3 48.4 to 50.5 ms, PERF-4 37.2 to 37.5 ms), with a third to a half of the paced typing frames and nearly all the paced scroll frames missing their refresh. What made the early runs good is not known. It stays off. **D18's guess about scroll frames was wrong.** The wait for a drawable is 0.12 ms. The 3 ms is the drawing: the windowless benchmark's 0.6 ms was for frames drawn back to back, and the same frame drawn every 1/60 s with the thread asleep in between takes 2.9 ms (4.2 ms at p95), 2.4 ms of it building the 59 rows that moved; busy-waiting between frames gives 0.6 ms again, and quality of service makes no difference. `ScrollPerfTests` now measures both and guards both. **Not done:** keeping the moved rows across a scroll, which would take most of that 2.4 ms away. It would not change whether PERF-6 is met (the two refresh intervals after drawing decide that), so it is an efficiency matter, more so at 120 Hz. Details in `docs/perf-results.md`. Also from this session: the self-test now saves the Settings window as the window server shows it, because drawing its view into a bitmap hid the selected tab's label. |
| D21 | Should the rows a scroll moves be built again? | After Phase 12 (user asked for it to be built, 2026-11-25) | **No: they are kept.** This changes what a row version means in decision A3d, which had the version replaced whenever a row's cells change and the renderer keeping one version per (grid, row). (a) **Model:** a version now stands for a whole row's cells. An edit gives the row a new one, as before; a full-width `grid_scroll` moves each row's version with it (`Grid.scroll`), so within one incarnation and width of a grid, rows with the same version hold the same cells, in one snapshot or across snapshots, and two rows may share a version (the rows scrolled into view keep their old cells and version until Neovim writes them). A scroll of part of the width still gives every row it changes a new version, since that row is a mixture no row held before. (b) **Renderer:** a row's quads are stored relative to the row's own top and placed when the frame is put together, so they serve at any row. When a row's version is not the one cached at its place, the renderer looks for that version among the rows as it had them before this frame and takes those quads; only a version it does not have is built. Skipped snapshots are still covered: the comparison is against what the renderer last built, not the previous snapshot. Everything that discarded the cache before still does (generation, incarnation, width, highlights, default colours, font, scale, ligatures, atlas reset). **Why now:** decision D20 measured that building the 59 moved rows was 2.4 ms of a scroll frame's 2.9 ms as the app draws it. **Measured** (windowless benchmark, release, M4 Pro): a scroll frame builds 2 rows instead of 59; 0.68 to 0.12 ms back to back, 2.92 to between 1.10 and 1.34 ms paced as the app draws (p95 4.26 to between 1.89 and 2.42). In the running app (three runs): a scroll frame's drawing went from 3.0 to 1.5 ms at the median, 9% more frames were shown, and PERF-6's median from 44 to 31 ms; its p99 stayed at 48.3 ms, so PERF-6 is still not met, as expected (D17). PERF-4 was over its limit by 0.11 ms in two of those three runs and is counted as unchanged: on its limit, under it in seven runs of ten. **Tests:** `RowReuseTests` compares every frame after a scroll with a fresh renderer's frame of the same state and counts the rows built (up, down, a region, several scrolls between frames, an edited moved row, a row that comes back, part of the width, duplicate rows); `GridEventTests` pins the versions. **Not done:** the scroll animation still builds the rows that have gone out of view on each of its frames (one or two rows; about 0.3 to 0.5 ms of the paced frame). |
| D22 | Is there another way to get a frame on the screen sooner than two refresh intervals after it is drawn? | After Phase 12 (user asked for the system to be made as good as it can be, 2026-11-25) | **Three were tried and none is kept** (`docs/perf-results.md`, "Three more ways to the screen"). (a) `CAMetalDisplayLink`: in a window it schedules each frame three refresh intervals ahead whatever latency is asked for (49.8 ms measured at 2, 1 and 0.5; Apple documents that windowed modes on macOS may take longer): 20 ms worse than drawing at once. (b) `displaySyncEnabled = false`, for every frame or only for frames that stand alone: on a still screen a typed character was on screen 4.5 ms sooner on average (key to screen 22.5 against 27 ms at the median) with PERF-3, PERF-4 and PERF-6 unchanged when frames in a run were kept in step, and PERF-6 at 64 ms when they were not; but with another window animating on the screen it was not dependable (in one run of two every frame took a refresh and a half longer, 43 ms from key to screen), while frames kept in step measured the same on a busy screen as on a still one. (c) Late drawing (D18) with frames out of step: the misses that made D18 undependable all but disappeared (0 to 2 in about 1,050 typing frames), which shows they came from the layer's wait for the refresh, but every frame then waits for its moment, so the median rose 7 ms for a p99 of 37.4 ms at best, and scrolling was worse. More than one frame per refresh interval queues out of step as it does in step. **So drawing stays as D17 left it:** at once, one frame per refresh interval, every frame in step with the display. The 48 ms at p99 of PERF-3 and PERF-6 is the window server's own: about one interval before it takes a frame, one frame of a window per refresh, and so up to one interval of waiting and up to two of pipeline for a flush that just missed a frame. The decision about those limits (D17) is unchanged and still open. **PERF-4** was 32.5 to 32.7 ms in these six full runs, under its limit; the figure has a step in it (nine characters in ten are shown within 32.6 ms, the next few in a hundred 2 to 3 ms later), so its 95th percentile falls either side of 35.33 ms from run to run: under it in ten full runs of thirteen. **Kept from this:** `scripts/perf/moving-window.swift`, a window with constant motion to measure beside; a still screen had made (b) look like a gain. |
| D23 | What does `neomac --server ADDR` do when the window cannot be attached? | After Phase 12 (user asked for the gap to be closed, 2026-11-29) | A spec review found that CLI-7 said nothing about a failed connection: PROC-14 gave the alert only for the menu item, and CLI-4's time limit gave the tool's exit status but not what the app does. **Decided (SPEC.md Draft 11):** the app does for the tool what it does for File ▸ Connect to Server…, and tells the tool as well. A connection that fails leaves no window, shows the PROC-14 alert, and sends `rejected` with the address and the same error text; an address another window is on does what PROC-17 says and sends `rejected` saying so; either way the tool prints the message and exits 69. PROC-14 now says what a failure is: an error from the system, or no connection within 5 seconds, which is what the code already did. A failure after the window exists (PLAT-5, PROC-16) is not reported to the tool, which has exited 0 by then; `--wait` cannot be combined with `--server`. **The alert is kept, not replaced by the message in the terminal,** because PROC-17 already required an alert for CLI-7's duplicate case and the two cases should not differ; the owner may prefer the terminal alone, which would be a one-line change in each place. **Found while writing it:** the reply was sent only after the alert had been dismissed, because the alert is modal and the reply followed it. A person who left the alert up for more than what remained of CLI-4's 10 seconds got "NeoMac did not accept the request" in place of the reason, for `--server` and for a spawned window that could not be made (BUND-3, PROC-15) alike. CLI-10 now requires the reply before the alert, and `WindowManager` tells its caller why a window is refused before it shows the alert (`Refusal`). **Checked by:** the self-test (the caller is told before the alert, in its words, for a failed connection and for a duplicate address), written and not yet run, since a self-test takes the screen; and the CLI-7 checklist item. |
| D24 | While text is being composed, does a Command chord reach Neovim? | After Phase 12 (user asked for the conflict to be resolved, 2026-11-29) | KEY-1 said no key input is sent while the input method has marked text except as the input method directs; KEY-8 said a Command chord no menu item claims is sent to Neovim whether or not marked text exists, and named IME-3 as what it overrides but not KEY-1. **Decided (SPEC.md Draft 12): KEY-8 stands, and KEY-1 names it as an exception.** That is what KEY-8 has said since Draft 8 and what the app has done since Phase 5, so nothing about the behaviour changes. The other reading, dropping the chord while composing, would make a `<D-…>` mapping work or not depending on whether a composition happens to be open, and Command chords are never the input method's on macOS in any case. KEY-1 now also says what becomes of the composition: a Command chord, sent or claimed by a menu item, does not commit or discard it; it stays until the input method changes it or a mode change discards it under IME-6. IME-3 says that keys with Command held are the exception to "offered to the input method first". **Code:** the decision of where a key-down goes was in `EditorView.handleKeyDown`, in the app target, where no test reached it; KEY-1, KEY-8 and IME-3 had checklist items only. It is now `KeyTranslator.route` in the `KeyInput` package, with a third outcome for a Command chord on a key that produces nothing (dropped, as before, not offered to the input method). `KeyRouteTests` checks that a Command chord goes the same way composing or not and never to the input method, over every key the test layout knows and every named key, and that while composing every other key goes to the input method, including Control chords, named keys and Option as Meta. **Not covered by a test:** that the composition on screen is left alone, which is the view's doing; the KEY-8 checklist item now asks for it. |
| D25 | What happens in the six cases the spec review still found uncovered? | After Phase 12 (user asked for them to be closed, 2026-11-29) | Each was settled by reading what the app does, keeping it where it is sound, and saying so in SPEC.md Draft 13. Five needed no change to the app. **(1) A Neovim that is too old (PLAT-5):** the connection is closed; a spawned server that is NeoMac's child is terminated, any other is left running; `neomac --wait` exits 70. The app did all three. **(2) A Command chord whose menu item is disabled (KEY-8):** consumed; the item does nothing and the chord is not sent to Neovim. AppKit's menu claims the key equivalent of a disabled item without performing it, which a windowless probe confirmed (`NSMenu.performKeyEquivalent` returned true for a disabled item and did not call its action), so the app already behaved so. Forwarding was rejected: Command-C outside the visual modes would reach Neovim as `<D-c>`, which an insert-mode buffer with no mapping for it takes as text. **(3) Which exit status when NeoMac ends a server after an error (CLI-5):** 70, and it stays 70. The 128 + signal rule is for a server PROC-8 found killed with no error first. The app set the status when it showed the sheet and never revised it. **(4) An implemented event with missing or wrongly typed parameters (RPC-5):** invalid data, with the failure sheet. Ignoring it, as RPC-9 does for references to things that do not exist, was rejected: after such an event the screen NeoMac holds may no longer be the one Neovim has. `GridEventTests` and `UISessionTests` already checked it. **(5) A setting changing while a scroll is animated (REND-14): the one change to the app.** The animator timed a running animation by the current setting, so lengthening the duration made the offset jump back, against the rule that it only ever shrinks. Now an animation keeps the length it started with; setting the duration to 0 ends it at once, as it did, and so now does turning Reduce motion on, which before only kept later scrolls from animating; later scrolls take the new setting. Two new tests in `ScrollTests`. **(6) Scrolling with the pointer over no grid cell (MOUSE-3):** the step is not sent and is not kept for later; accumulation goes on. The app did this. **Checked by a person, not a test:** (1), (2) and (6) have checklist items; the self-test also reports whether Command-C is consumed while Copy is disabled, written and not yet run. |
| P1 | The resource limits in decision A3c are observable restrictions that SPEC.md does not state (it defines only invalid MessagePack-RPC in RPC-5). Proposed amendment: a new requirement RPC-8 listing the limits and stating that exceeding one is handled as RPC-5. | user decision, 2026-11-23 | approved; SPEC.md Draft 9 adds RPC-8 and RPC-9 |
