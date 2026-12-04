# NeoMac

A native macOS front end for [Neovim](https://neovim.io), written in Swift.

Neovim runs as a separate process and does all the editing. NeoMac draws the screen
Neovim describes, sends it keyboard and mouse input, and supplies the macOS behaviour
around it: windows and tabs, menus, opening files from Finder and the command line,
input methods, and settings. It is an AppKit application that draws with Metal and
Core Text, with no web view and no cross-platform toolkit.

![Split windows with highlighted code, diagnostics and two floating windows](docs/images/scene-windows.png)

*A frame drawn by the app's self-test: splits, tree-sitter highlighting, diagnostics, a
window bar and two floating windows.*

## Contents

- [Status](#status)
- [Features](#features)
- [What it does not do](#what-it-does-not-do)
- [Requirements](#requirements)
- [Building and installing](#building-and-installing)
- [Using NeoMac](#using-neomac)
- [Settings](#settings)
- [Menus and key equivalents](#menus-and-key-equivalents)
- [Performance](#performance)
- [How it works](#how-it-works)
- [Testing](#testing)
- [Project documents](#project-documents)
- [License](#license)

## Status

NeoMac is not released. It builds, passes its tests and runs on the machine it is
developed on, but several things stand between it and a 1.0:

- **No download.** There is no signed, notarized build. For now NeoMac is built from
  source and signed ad hoc, which is fine on your own Mac and not for handing to
  anyone else.
- **No automatic updates.** The update framework is not included yet, so
  NeoMac ▸ Check for Updates… is disabled.
- **Two latency limits are not met.** See [Performance](#performance).
- **The manual checklist has not been run.** 110 checks that need a person at the
  keyboard are written down in
  [docs/manual-test-checklist.md](docs/manual-test-checklist.md); none has been
  signed off.
- **Tested on one configuration.** Development and measurement were on macOS 27 with
  a 60 Hz display. macOS 15, the oldest version supported, and 120 Hz displays have
  not been tried.

The version is 0.1.0. Every requirement of the specification and what checks it is
listed in [docs/requirements-coverage.md](docs/requirements-coverage.md).

## Features

### Drawing

- Metal for the grid, Core Text for shaping and rasterizing glyphs.
- Ligatures (which can be turned off), font fallback through the system's cascade,
  colour emoji, and double-width characters.
- Bold and italic from the font family's own faces where they exist.
- Every underline style Neovim has: underline, undercurl, double, dotted, dashed, and
  strikethrough, in the highlight's `special` colour.
- Box drawing, block elements and Powerline separators are drawn by NeoMac itself, so
  lines in neighbouring cells meet exactly at any font size and `linespace`.
- Cells are a whole number of device pixels, so backgrounds never show seams.
- Cursor shapes, colours and blinking as `guicursor` describes them.
- Smooth scrolling: a scrolled window slides to its new position over a short,
  adjustable time. It is off when macOS "Reduce motion" is on.
- Nothing is drawn unless something changed. An idle window presents no frames and
  uses almost no processor time.

![A terminal buffer with colours, text styles, box drawing, CJK text and emoji](docs/images/scene-terminal.png)

*Another self-test frame: a terminal buffer with 256 colours, text styles, box drawing,
CJK text and emoji.*

### Neovim's multigrid protocol

With multigrid on (the default), each Neovim window is its own layer. Floating windows
and the message area are placed and stacked as Neovim asks, and scrolling can animate
one window without touching the others.

### Keyboard and text input

- Input methods work as they do in any Mac app: Japanese, Chinese and Korean
  composition, the emoji picker and dictation. Text being composed is drawn at the
  cursor and reaches Neovim only when committed.
- By default the input method is active only in modes where text is entered, so normal
  mode commands are never swallowed by it.
- Each Option key can be Meta (`<M-x>`) or left to the keyboard layout for composing
  characters such as `é`. The automatic setting picks Meta on US and ABC layouts.
- Command chords that are not menu shortcuts are sent to Neovim as `<D-…>`, so they
  can be mapped. Any menu shortcut can be changed or removed to free its chord.
- Chords macOS normally keeps from applications, such as `<C-Tab>` and `<C-Space>`,
  reach Neovim.
- Key repeat is never dropped or merged: every key press is one input to Neovim, in
  order.

### Mouse and trackpad

- Clicks, drags and scrolling go to the window under the pointer, including floating
  windows.
- Trackpad scrolling is counted in fractions of a cell, so slow gestures scroll one
  line at a time and nothing is lost between events.
- Command-click opens `http`, `https` and `mailto` links that Neovim has marked as
  URLs.
- Files dropped from Finder open in the window they are dropped on.

### Windows and files

- Each editor window has its own Neovim. Windows can be merged into native macOS tabs
  and go full screen.
- The title bar shows the current file with its proxy icon and the edited indicator.
- NeoMac appears in Finder's Open With menu for text and source files and for
  folders. Files can open in a new window or in the frontmost one.
- Closing a window or quitting asks Neovim to quit (`confirm qall`). If you cancel
  Neovim's prompt about unsaved changes, the window stays open and the app does not
  quit.
- The appearance can follow macOS or be fixed to light or dark, and Neovim's
  `background` option can follow it.

### Neovim, bundled or your own

- A built app contains an unmodified official Neovim release (currently 0.12.7), so it
  works with nothing else installed.
- A different `nvim` binary can be chosen in Settings, along with extra arguments.
- Neovim 0.12.0 or later is required. An older one is refused with an explanation,
  not half-supported.
- A window can attach to a Neovim that is already running, over a Unix socket or TCP.
  Neovim's `:restart` and `:connect` are followed in the same window.
- Spawned Neovims get your login shell's environment, so `PATH` and the rest are what
  they are in a terminal.

### A command-line tool

`neomac` opens files in a new window from a shell, can wait for that window to close
(so it works as `$EDITOR`), and can attach a window to a running server.

### Careful with what it is sent

Neovim may be on another machine. NeoMac puts limits on what a server can make it
allocate (message size, string size, nesting depth, grid size and count) and closes
the connection with an explanation when one is exceeded. Events that refer to rows,
columns or grids that do not exist are ignored.

### Private

NeoMac collects nothing and sends nothing. It reads and writes none of your Neovim
configuration files.

## What it does not do

These are deliberate omissions for 1.0, not oversights:

- Intel Macs, and macOS before 15.0.
- The Mac App Store and the App Sandbox.
- Its own command line, completion menu, message area or tab line. Neovim draws these
  in its grids, as it does in a terminal.
- Images inside the grid.
- Window transparency, blur, shadows under floats, and the `blend` highlight
  attribute (`winblend`, `pumblend`). Floating windows are opaque.
- Cursor movement animation. Scrolling is the only animation.
- VoiceOver access to the text in the grid. Menus, alerts and Settings are accessible.
- A file browser, sidebar, or any editing interface Neovim does not draw.
- Restoring windows from the last run.
- Two NeoMac windows on one Neovim.

## Requirements

To run:

- macOS 15.0 or later.
- Apple silicon. The app and the bundled Neovim are arm64 only.

To build:

- Xcode with Swift 6.2 or later. Development uses Xcode 27.2 and Swift 6.4.
- [XcodeGen](https://github.com/yonaskolb/XcodeGen), which generates the Xcode project
  from `project.yml`. The generated project is not committed.

NeoMac uses no third-party packages.

## Building and installing

Download the pinned Neovim release into `Vendor/nvim`. The script checks the archive
against a SHA-256 recorded in it. The app build copies this Neovim into the bundle,
and the integration tests run against it.

```bash
make fetch-nvim
```

Build a debug app:

```bash
make app
```

Build and launch it:

```bash
make run
```

Build a release configuration and copy it to `/Applications`, replacing any copy
already there:

```bash
make install
```

To put the command-line tool on your `PATH`, link it from the installed app into a
directory that is on it. For example (this directory may need `sudo`):

```bash
ln -s /Applications/NeoMac.app/Contents/Resources/bin/neomac /usr/local/bin/neomac
```

## Using NeoMac

### From the command line

```text
usage: neomac [--wait|-w] [--server ADDR] [--help|-h] [--version|-V] [FILE...] [-- NVIM_ARG...]

  FILE...          Files to open in a new editor window.
  -w, --wait       Wait until that window closes; exit with Neovim's exit status.
  --server ADDR    Attach a new window to the Neovim server at ADDR (a socket path
                   or host:port). Not with files, --wait or --.
  -- NVIM_ARG...   Arguments passed to Neovim unchanged.
  -h, --help       Show this help.
  -V, --version    Show the version of NeoMac.
```

Open files in a new window. Neovim starts in the shell's working directory with the
shell's environment:

```bash
neomac README.md Package.swift
```

An environment variable whose name or value is not valid UTF-8 cannot be passed on:
`neomac` leaves it out and says so on standard error. A file name or other argument that
is not valid UTF-8 is refused, with exit status 64.

Use NeoMac where a program waits for an editor to finish, such as Git:

```bash
git config --global core.editor "neomac --wait"
```

Pass arguments through to Neovim:

```bash
neomac -- -d old.txt new.txt
```

If NeoMac is not running, `neomac` starts it.

### Attaching to a running Neovim

Start a Neovim that listens on a socket:

```bash
nvim --headless --listen /tmp/nvim.sock
```

Then attach a window to it, from a shell or with File ▸ Connect to Server…:

```bash
neomac --server /tmp/nvim.sock
```

A TCP address is given as `host:port`. Closing a window that is attached to a server
NeoMac did not start detaches from it and leaves it running.

### Knowing you are in NeoMac

Before your configuration loads, NeoMac sets three global variables:

| Variable | Value |
|---|---|
| `g:neomac` | `v:true` |
| `g:neomac_version` | The app's version, for example `0.1.0` |
| `g:neomac_channel` | The RPC channel id of the NeoMac UI |

So a configuration can treat NeoMac differently from a terminal:

```lua
if vim.g.neomac then
  vim.o.guifont = "JetBrains Mono:h14"
end
```

Apart from these variables, NeoMac defines only an autocommand group named `NeoMac`
and functions under `_G.NeoMac`, which keep the title bar's file and edited indicator
current. It creates no mappings or commands and changes no option but `background`,
and that only when the setting for it is on.

### Fonts

The font and size are chosen in Settings. Neovim's `guifont` option overrides them for
that window when it is set. It takes a comma-separated list, and the first family that
is installed is used:

```vim
:set guifont=JetBrains\ Mono:h14,Menlo:h13
```

`linespace` adds space between lines. View ▸ Bigger and View ▸ Smaller change the size
for one window without saving it.

## Settings

NeoMac ▸ Settings… (⌘,) has these:

| Setting | Values | Default |
|---|---|---|
| Font family and size | Any installed fixed-pitch family, 6 to 72 pt | System monospaced, 13 pt |
| Ligatures | On, off | On |
| Left Option key, Right Option key | Automatic, Meta, Compose | Automatic |
| Use input method in | Text-entry modes only, All modes | Text-entry modes only |
| Scroll animation duration | 0 to 300 ms; 0 turns it off | 80 ms |
| Multigrid | On, off | On |
| Neovim binary | Empty for the bundled one, or a path | Empty |
| Extra Neovim arguments | Text | Empty |
| Open files from Finder in | New window, Frontmost window | New window |
| Appearance | System, Light, Dark | System |
| Sync `background` with appearance | On, off | On |
| Menu key equivalents | See below | See below |

Multigrid, the Neovim binary and the extra arguments apply to windows opened
afterwards. Everything else applies at once.

Settings also has an Updates pane with "Automatically check for updates". It has no
effect yet, because nothing checks for updates.

## Menus and key equivalents

| Menu item | Default key | What it does |
|---|---|---|
| NeoMac ▸ Settings… | ⌘, | Opens Settings |
| NeoMac ▸ Acknowledgements | | Shows the licenses of everything in the bundle |
| NeoMac ▸ Quit NeoMac | ⌘Q | Quits each window's Neovim, with its confirmation |
| File ▸ New Window | ⌘N | A new window with a new Neovim |
| File ▸ Open… | ⌘O | Opens files or folders |
| File ▸ Connect to Server… | | Attaches a new window to a running Neovim |
| File ▸ Save | ⌘S | Runs `:write` |
| File ▸ Close | ⌘W | Runs `:confirm quit`, which closes the current Neovim window |
| File ▸ Close Window | ⇧⌘W | Closes the editor window: quits its Neovim, or detaches from a server NeoMac did not start |
| Edit ▸ Copy | ⌘C | Yanks the visual selection to the clipboard |
| Edit ▸ Paste | ⌘V | Pastes the clipboard's text |
| View ▸ Bigger / Smaller / Actual Size | ⌘= / ⌘- / ⌘0 | Changes this window's font size |
| View ▸ Enter Full Screen | ⌃⌘F | |
| Window ▸ Minimize | ⌘M | |

Every key equivalent except Quit and Settings… can be changed or removed in Settings.
A chord that no menu item uses goes to Neovim, so removing ⌘S, for example, lets you
map `<D-s>` yourself.

## Performance

The specification sets eight limits. They were measured on a release build with an
Apple M4 Pro and a 60 Hz display, where one refresh interval is 16.67 ms.

| Requirement | Limit | Measured | Met |
|---|---|---|---|
| Idle: frames presented in 10 s | 0 | 0 | Yes |
| Idle: processor time in 10 s | Under 50 ms | 7.7 ms | Yes |
| Key press to bytes written to Neovim, 95th percentile | 1 ms | 0.23 ms | Yes |
| Neovim's update read to frame on screen, 99th percentile | 33.33 ms | 48.10 ms | **No** |
| Key press to the frame showing the character, 95th percentile | 35.33 ms | 32.70 ms | Not reliably |
| Decoding a redraw of a whole 200 × 60 grid, 95th percentile | 4 ms | 0.49 ms | Yes |
| The same update-to-screen limit while scrolling continuously, 99th percentile | 33.33 ms | 48.66 ms | **No** |
| Keys held, inputs sent and lines scrolled while scrolling | All equal | 1,333 each | Yes |
| `neomac file` to the first frame showing the file, 95th percentile | 400 ms | 99.7 ms | Yes |
| Memory after paging through a large file | 200 MB | 76.5 MB | Yes |

The two that are not met are both the worst case of getting a finished frame onto the
screen. NeoMac's own work is a small part of it: decoding and drawing take a
millisecond or two. The rest is waiting for the next refresh to draw in, and then the two
refreshes the window server takes to show a frame from a windowed Metal layer. Several
other ways of presenting were built and measured, and each was either slower or not
dependable. The key-to-screen figure sits on its limit: it was under it in 11 full
runs of 14.

The whole account, including what was tried and rejected, is in
[docs/perf-results.md](docs/perf-results.md).

## How it works

```mermaid
flowchart TB
  nvim["Neovim<br/>spawned with --embed, or a running server"]

  subgraph reader["Reader thread, one per connection"]
    direction LR
    decode["MessagePack decoder"] --> rpc["RPC session"] --> model["Grid model"]
  end

  subgraph main["Main thread"]
    direction LR
    renderer["Renderer<br/>Metal, Core Text glyph atlas"]
    events["Event queue<br/>title, mode, bell, options"]
    input["Key and mouse translation,<br/>input method client"]
  end

  screen["Window"]

  nvim -- "bytes over stdio, a Unix socket or TCP" --> decode
  model -- "snapshot at each flush, latest wins" --> renderer
  model -- "in order, never dropped" --> events
  renderer --> screen
  input -- "nvim_input, in order, not waiting for replies" --> nvim
```

- **One reader thread per connection** does blocking reads on a file descriptor,
  whether that is a pipe to a spawned Neovim, a Unix socket or a TCP socket. Redraw
  events are decoded and applied to the grid model on that thread.
- **Only flushed states are ever shown.** At each `flush` that changed something
  visible, the model publishes an immutable snapshot. Rows are copy-on-write, so a
  snapshot shares every row that did not change. If the main thread has not yet taken
  the previous snapshot, the new one replaces it.
- **Things that must not be lost travel separately.** Title changes, mode changes,
  bells, option changes, `restart` and `connect` go through an ordered queue that is
  never skipped.
- **The renderer rebuilds only what changed.** Each row carries a version that stands
  for its contents. The renderer keeps the quads it built for each version and
  rebuilds only versions it has not seen. A row that a scroll moves keeps its version,
  so scrolling a 60-line window by one line builds about two rows, not sixty.
- **Input never waits.** Each key is encoded on the calling thread and written in
  order by a serial queue. Nothing waits for Neovim's reply, and input is never
  resent.
- **Frames are drawn on demand.** A display link runs only while something is waiting
  to be shown, which is why an idle window costs nothing.

### Source layout

Everything that can be tested without a window is in a Swift package, `NeoMacKit`.
The application target is thin and sits on top of it.

| Path | Contents |
|---|---|
| `Sources/MsgPack` | MessagePack values, a streaming decoder, an encoder |
| `Sources/NvimRPC` | Transports, the RPC session, typed calls, the child process |
| `Sources/NvimUI` | Redraw event parsing, the grid model, highlights, window layout |
| `Sources/KeyInput` | Translating key events to Neovim's notation; parsing `guifont` |
| `Sources/NeoMacRender` | The Metal renderer, the glyph atlas, shaping, font metrics |
| `Sources/NeoMacCore` | Settings, the server command line, sizing, cursor blink |
| `Sources/CLIProtocol` | The command-line tool's arguments and its protocol with the app |
| `Sources/neomac` | The command-line tool |
| `App/NeoMac` | The AppKit application: windows, the editor view, menus, Settings |
| `Tests` | One test target per library, and integration tests against a real Neovim |
| `scripts` | Fetching Neovim, signing, licenses, measurement, release |

The code is Swift 6 with strict concurrency checking, and warnings are errors. It is
about 14,000 lines of source and 10,000 lines of tests.

## Testing

Run the package's tests, more than 400 of them. The integration tests start the pinned
Neovim and talk to it; the renderer tests draw off screen and compare pixels.

```bash
make test
```

The gate for a release also fails if any test was skipped and if any requirement has
nothing checking it:

```bash
make release-check
```

The self-test launches the debug app, has it type into its own window, checks what it
finds, and saves pictures of several scenes to look at. It opens a window and takes
the keyboard for a few seconds. It starts Neovim with `--clean` and keeps settings of
its own, so it never touches your configuration.

```bash
make self-test
```

Run the benchmarks that need no window, in a release build:

```bash
make perf
```

Measure the performance limits in the running app. This takes about four minutes,
during which the NeoMac window must stay in front:

```bash
make perf-run
```

Check formatting:

```bash
make lint
```

Other targets, including regenerating the coverage table and the bundled license
texts, are described in the [Makefile](Makefile).

## Project documents

NeoMac was written against a specification, and the reasoning is kept with the code.

| Document | What it is |
|---|---|
| [specs/SPEC.md](specs/SPEC.md) | The 1.0 specification: 150 numbered requirements |
| [specs/PLAN.md](specs/PLAN.md) | The implementation plan in 13 phases, and a log of the decisions made along the way and why |
| [docs/requirements-coverage.md](docs/requirements-coverage.md) | Each requirement and the tests, self-test checks or checklist items that cover it |
| [docs/manual-test-checklist.md](docs/manual-test-checklist.md) | The checks that need a person |
| [docs/perf-results.md](docs/perf-results.md) | Every performance measurement, and the approaches that were tried and rejected |
| [docs/release-setup.md](docs/release-setup.md) | What a signed, notarized release needs |
| [reports/](reports) and [research_notes/](research_notes) | The research the specification started from: Neovim's UI protocol, existing Mac front ends, rendering approaches |

## License

NeoMac is licensed under the Apache License, Version 2.0, the license Neovim itself
uses. See [LICENSE](LICENSE) and [NOTICE](NOTICE).

The Neovim bundled in a built app, and the components it is built from, stay under
their own licenses. Their texts are in
[App/NeoMac/Resources/Licenses](App/NeoMac/Resources/Licenses), and the app shows them
under NeoMac ▸ Acknowledgements.
