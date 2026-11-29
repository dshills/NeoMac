# NeoMac

A native macOS front end for [Neovim](https://neovim.io), written in Swift.

Neovim runs as a separate process and does all the editing. NeoMac draws the screen
Neovim describes, sends it keyboard and mouse input, and supplies the macOS behaviour
around it: windows and tabs, menus, opening files from Finder and the command line,
input methods, and settings.

## Status

Not released. There is no signed or notarized build to download and no automatic
updates yet; for now NeoMac is built from source.

What the 1.0 specification asks for, and how far each requirement is covered by a
test, is in [docs/requirements-coverage.md](docs/requirements-coverage.md). The
performance measurements, including the two latency limits that are not yet met, are
in [docs/perf-results.md](docs/perf-results.md).

## What it does

- Drawing with Metal and Core Text: ligatures, font fallback, emoji, double-width
  text, underline styles, and smooth scrolling.
- Neovim's multigrid protocol, so floating windows and split windows are separate
  layers.
- Input methods (Japanese, Chinese, Korean and others), dead keys, and macOS key
  equivalents alongside Neovim's own mappings.
- A bundled Neovim, or one you choose; attaching to a Neovim that is already running,
  by socket path or `host:port`.
- A `neomac` command-line tool inside the app bundle.

## Requirements

- macOS 15.0 or later on Apple silicon.
- To build: Xcode with Swift 6 and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

## Building

Download the pinned Neovim release (checksum verified); the app build copies it into
the bundle:

```bash
make fetch-nvim
```

Build the app:

```bash
make app
```

Build and launch it:

```bash
make run
```

Run the tests:

```bash
make test
```

Build a release configuration and copy it to `/Applications`:

```bash
make install
```

The other targets are described in the [Makefile](Makefile).

## How it is organised

| Path | Contents |
|---|---|
| `Sources/` | The Swift package: MessagePack and RPC, the UI model, the renderer, shared app logic |
| `App/` | The AppKit application |
| `Tests/` | The package's tests |
| `specs/` | The specification and the implementation plan, with its decision log |
| `docs/` | Measurements, the manual test checklist, release setup |
| `reports/`, `research_notes/` | Background research the specification started from |

## License

NeoMac is licensed under the Apache License, Version 2.0, the license Neovim itself
uses. See [LICENSE](LICENSE) and [NOTICE](NOTICE).

The Neovim bundled in a built app, and the components it is built from, stay under
their own licenses. Their texts are in
[App/NeoMac/Resources/Licenses](App/NeoMac/Resources/Licenses).
