import Testing

@testable import CLIProtocol

// SPEC.md CLI-2, CLI-7, CLI-8.

@Test func noArgumentsOpensAWindowWithNoFiles() {
  #expect(CLICommand.parse([]) == .open(files: [], wait: false, nvimArguments: []))
}

@Test func filesAreOpenedInTheOrderGiven() {
  #expect(
    CLICommand.parse(["a.txt", "dir/b.swift", "/abs/c"])
      == .open(files: ["a.txt", "dir/b.swift", "/abs/c"], wait: false, nvimArguments: []))
}

@Test(arguments: ["--wait", "-w"])
func waitCanBeGivenLongOrShortAndAnywhereBeforeTheSeparator(flag: String) {
  let waiting = CLICommand.open(files: ["a", "b"], wait: true, nvimArguments: [])
  #expect(CLICommand.parse([flag, "a", "b"]) == waiting)
  #expect(CLICommand.parse(["a", flag, "b"]) == waiting)
  #expect(CLICommand.parse(["a", "b", flag]) == waiting)
}

@Test func everythingAfterTheSeparatorGoesToNeovimUnchanged() {
  #expect(
    CLICommand.parse(["file", "--", "-u", "NONE", "--wait", "--help", "--", "x"])
      == .open(
        files: ["file"], wait: false, nvimArguments: ["-u", "NONE", "--wait", "--help", "--", "x"]))
  // The separator with nothing after it is allowed.
  #expect(CLICommand.parse(["--"]) == .open(files: [], wait: false, nvimArguments: []))
  #expect(
    CLICommand.parse(["-w", "--", "+10"]) == .open(files: [], wait: true, nvimArguments: ["+10"]))
}

@Test func serverTakesAnAddress() {
  #expect(CLICommand.parse(["--server", "/tmp/nvim.sock"]) == .connect(address: "/tmp/nvim.sock"))
  #expect(CLICommand.parse(["--server=localhost:6666"]) == .connect(address: "localhost:6666"))
  #expect(CLICommand.parse(["--server"]) == .usageError("--server needs an address"))
  #expect(CLICommand.parse(["--server="]) == .usageError("--server needs an address"))
}

@Test func serverCannotBeCombinedWithFilesWaitOrTheSeparator() {
  #expect(
    CLICommand.parse(["--server", "/tmp/s", "file"])
      == .usageError("--server cannot be combined with files"))
  #expect(
    CLICommand.parse(["file", "--server", "/tmp/s"])
      == .usageError("--server cannot be combined with files"))
  #expect(
    CLICommand.parse(["--wait", "--server", "/tmp/s"])
      == .usageError("--server cannot be combined with --wait"))
  #expect(
    CLICommand.parse(["--server", "/tmp/s", "-w"])
      == .usageError("--server cannot be combined with --wait"))
  #expect(
    CLICommand.parse(["--server", "/tmp/s", "--", "-u", "NONE"])
      == .usageError("--server cannot be combined with --"))
  // Even a separator with nothing after it.
  #expect(
    CLICommand.parse(["--server", "/tmp/s", "--"])
      == .usageError("--server cannot be combined with --"))
}

@Test(arguments: ["--help", "-h"])
func helpWinsOverEverythingBeforeTheSeparator(flag: String) {
  #expect(CLICommand.parse([flag]) == .help)
  #expect(CLICommand.parse(["file", "--wait", flag]) == .help)
  #expect(CLICommand.parse(["--bogus", flag]) == .help)
  #expect(CLICommand.parse(["--server", "/tmp/s", "file", flag]) == .help)
  // After the separator it is Neovim's.
  #expect(CLICommand.parse(["--", flag]) == .open(files: [], wait: false, nvimArguments: [flag]))
}

@Test(arguments: ["--version", "-V"])
func versionIsRecognised(flag: String) {
  #expect(CLICommand.parse([flag]) == .version)
  #expect(CLICommand.parse(["file", flag]) == .version)
  // Help wins when both are given.
  #expect(CLICommand.parse([flag, "--help"]) == .help)
}

@Test func anUnknownOptionIsAUsageError() {
  #expect(CLICommand.parse(["--bogus"]) == .usageError("unknown option --bogus"))
  #expect(CLICommand.parse(["file", "-x"]) == .usageError("unknown option -x"))
  // Lower-case -v is not the version flag.
  #expect(CLICommand.parse(["-v"]) == .usageError("unknown option -v"))
  #expect(CLICommand.parse(["-"]) == .usageError("unknown option -"))
  // The first problem is the one reported.
  #expect(CLICommand.parse(["--one", "--two"]) == .usageError("unknown option --one"))
  // A file whose name starts with a dash can be named with a path.
  #expect(CLICommand.parse(["./-x"]) == .open(files: ["./-x"], wait: false, nvimArguments: []))
}

@Test func theSynopsisIsTheOneInTheSpecification() {
  #expect(
    CLICommand.synopsis
      == "usage: neomac [--wait|-w] [--server ADDR] [--help|-h] [--version|-V] [FILE...] [-- NVIM_ARG...]"
  )
  #expect(CLICommand.helpText.hasPrefix(CLICommand.synopsis))
  #expect(CLIExitStatus.usage == 64)
  #expect(CLIExitStatus.unavailable == 69)
}

// MARK: CLI-8: which of help, version and a usage error wins

@Test func helpWinsOverVersionAndBothWinOverAUsageError() {
  // Help, wherever it stands before `--`, whatever else is there.
  for line in [
    ["--help", "--version"], ["-V", "-h"], ["--bogus", "--help"], ["--help", "--bogus"],
    ["--server", "addr", "--help"], ["--server=", "-h", "file.txt"],
    ["--wait", "a.txt", "-h", "-V", "-x"],
  ] {
    #expect(CLICommand.parse(line) == .help, "\(line)")
  }
  // Version, when help is not asked for.
  for line in [
    ["--version", "--bogus"], ["--bogus", "-V"], ["--server", "addr", "file.txt", "--version"],
    ["-w", "-V", "a.txt"],
  ] {
    #expect(CLICommand.parse(line) == .version, "\(line)")
  }
  // Without either, the first thing wrong is what is reported.
  #expect(CLICommand.parse(["--bogus", "-x"]) == .usageError("unknown option --bogus"))
  #expect(CLICommand.parse(["-x", "--server"]) == .usageError("unknown option -x"))
}

@Test func helpAndVersionAfterTheSeparatorAreNeovims() {
  #expect(
    CLICommand.parse(["a.txt", "--", "--help", "--version"])
      == .open(files: ["a.txt"], wait: false, nvimArguments: ["--help", "--version"]))
  // And the word after --server is its address, whatever it looks like.
  #expect(CLICommand.parse(["--server", "--version"]) == .connect(address: "--version"))
  #expect(CLICommand.parse(["--server", "--help"]) == .connect(address: "--help"))
  #expect(CLICommand.parse(["--server", "-h", "--help"]) == .help)
}

@Test func theSeparatorRightAfterServerIsItsAddressAndNotTheSeparator() {
  // The word after --server is its address whatever it looks like: `--` too.
  #expect(CLICommand.parse(["--server", "--"]) == .connect(address: "--"))
  // So what follows is still before any separator, and is read as options and files are.
  #expect(CLICommand.parse(["--server", "--", "--help"]) == .help)
  #expect(CLICommand.parse(["--server", "--", "-V"]) == .version)
  #expect(
    CLICommand.parse(["--server", "--", "file"])
      == .usageError("--server cannot be combined with files"))
  #expect(CLICommand.parse(["--server", "--", "--bogus"]) == .usageError("unknown option --bogus"))
  // A second `--` is the separator.
  #expect(
    CLICommand.parse(["--server", "--", "--"])
      == .usageError("--server cannot be combined with --"))
  #expect(
    CLICommand.parse(["--server", "--", "--", "--help"])
      == .usageError("--server cannot be combined with --"))
  // The one-word form has no such reading to settle.
  #expect(CLICommand.parse(["--server=--"]) == .connect(address: "--"))
  // And a separator before --server makes --server Neovim's.
  #expect(
    CLICommand.parse(["--", "--server", "/tmp/a"])
      == .open(files: [], wait: false, nvimArguments: ["--server", "/tmp/a"]))
}

// MARK: CLI-8: an option given more than once

@Test func theLastServerOptionSuppliesTheAddress() {
  #expect(
    CLICommand.parse(["--server", "/tmp/a", "--server", "/tmp/b"]) == .connect(address: "/tmp/b"))
  #expect(
    CLICommand.parse(["--server=/tmp/a", "--server", "/tmp/b"]) == .connect(address: "/tmp/b"))
  #expect(
    CLICommand.parse(["--server", "/tmp/a", "--server=/tmp/b"]) == .connect(address: "/tmp/b"))
  // The earlier ones are not examined, not even for having an address at all.
  #expect(CLICommand.parse(["--server=", "--server", "/tmp/b"]) == .connect(address: "/tmp/b"))
  // The last one is, and it is the one that counts.
  #expect(
    CLICommand.parse(["--server", "/tmp/a", "--server="])
      == .usageError("--server needs an address"))
  #expect(
    CLICommand.parse(["--server", "/tmp/a", "--server"])
      == .usageError("--server needs an address"))
}

@Test func aRepeatedFlagMeansWhatItMeansOnce() {
  #expect(
    CLICommand.parse(["-w", "file", "--wait"])
      == .open(files: ["file"], wait: true, nvimArguments: []))
  #expect(CLICommand.parse(["--help", "-h", "--help"]) == .help)
  #expect(CLICommand.parse(["-V", "--version"]) == .version)
}

@Test func anUnknownOptionIsReportedBeforeAServerOptionWithNoAddress() {
  #expect(CLICommand.parse(["--server=", "--bogus"]) == .usageError("unknown option --bogus"))
  #expect(CLICommand.parse(["--bogus", "--server"]) == .usageError("unknown option --bogus"))
  // And a missing address before a breach of what --server may be combined with.
  #expect(
    CLICommand.parse(["file", "--server", "/tmp/a", "--server"])
      == .usageError("--server needs an address"))
}
