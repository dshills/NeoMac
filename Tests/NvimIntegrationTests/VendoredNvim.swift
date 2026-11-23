import Foundation

/// Locates the Neovim release that scripts/fetch-nvim.sh unpacks into Vendor/nvim.
/// Integration tests run against this binary, never against a system install.
enum VendoredNvim {
  struct Missing: Error, CustomStringConvertible {
    let path: String
    var description: String {
      "Neovim not found at \(path). Run `make fetch-nvim` first."
    }
  }

  /// The repository root, derived from this file's location (Tests/NvimIntegrationTests/).
  static var repositoryRoot: URL {
    URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .deletingLastPathComponent()
  }

  struct PinNotFound: Error, CustomStringConvertible {
    let path: String
    var description: String { "No NVIM_VERSION=\"…\" line in \(path)." }
  }

  /// The Neovim version scripts/fetch-nvim.sh pins, for example "v0.12.6".
  /// Read from the script so the pin lives in one place.
  static func pinnedVersion() throws -> String {
    let script = repositoryRoot.appendingPathComponent("scripts/fetch-nvim.sh")
    let prefix = "NVIM_VERSION=\""
    for line in try String(contentsOf: script, encoding: .utf8).split(separator: "\n") {
      guard line.hasPrefix(prefix), line.hasSuffix("\"") else { continue }
      return String(line.dropFirst(prefix.count).dropLast())
    }
    throw PinNotFound(path: script.path)
  }

  static func executable() throws -> URL {
    let url = repositoryRoot.appendingPathComponent("Vendor/nvim/bin/nvim")
    guard FileManager.default.isExecutableFile(atPath: url.path) else {
      throw Missing(path: url.path)
    }
    return url
  }

  /// Runs the vendored Neovim with the given arguments and returns its standard output.
  static func run(_ arguments: [String]) throws -> String {
    String(decoding: try runBytes(arguments), as: UTF8.self)
  }

  /// Runs the vendored Neovim with the given arguments and returns its standard output.
  static func runBytes(_ arguments: [String]) throws -> [UInt8] {
    let process = Process()
    process.executableURL = try executable()
    process.arguments = arguments
    let output = Pipe()
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    process.standardInput = FileHandle.nullDevice
    try process.run()
    let data = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return Array(data)
  }
}
