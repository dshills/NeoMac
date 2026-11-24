// swift-tools-version: 6.2
import PackageDescription

// NeoMacKit holds everything that can be built and tested without a window.
// The AppKit application target lives in App/ and is built through project.yml.

let strict: [SwiftSetting] = [
  .treatAllWarnings(as: .error)
]

let package = Package(
  name: "NeoMacKit",
  platforms: [.macOS(.v15)],
  products: [
    .library(name: "MsgPack", targets: ["MsgPack"]),
    .library(name: "NvimRPC", targets: ["NvimRPC"]),
    .library(name: "NvimUI", targets: ["NvimUI"]),
    .library(name: "KeyInput", targets: ["KeyInput"]),
    .library(name: "CLIProtocol", targets: ["CLIProtocol"]),
    .library(name: "NeoMacRender", targets: ["NeoMacRender"]),
    .library(name: "NeoMacCore", targets: ["NeoMacCore"]),
    .executable(name: "neomac", targets: ["NeoMacCLI"]),
  ],
  targets: [
    .target(name: "MsgPack", swiftSettings: strict),
    .target(name: "NvimRPC", dependencies: ["MsgPack"], swiftSettings: strict),
    .target(name: "NvimUI", dependencies: ["MsgPack", "NvimRPC"], swiftSettings: strict),
    .target(name: "KeyInput", swiftSettings: strict),
    .target(name: "CLIProtocol", swiftSettings: strict),
    .target(name: "NeoMacRender", dependencies: ["NvimUI", "KeyInput"], swiftSettings: strict),
    // App logic that needs no window: settings, the server command line, sizing, blink.
    .target(name: "NeoMacCore", swiftSettings: strict),
    // The module is NeoMacCLI, not neomac: on a case-insensitive volume a module
    // named "neomac" would collide with the app target's module "NeoMac".
    .executableTarget(
      name: "NeoMacCLI", dependencies: ["CLIProtocol"], path: "Sources/neomac",
      swiftSettings: strict),

    // Shared by the test targets: an in-memory transport and small helpers.
    .target(
      name: "NvimTestSupport", dependencies: ["MsgPack", "NvimRPC"],
      path: "Tests/NvimTestSupport", swiftSettings: strict),

    .testTarget(name: "MsgPackTests", dependencies: ["MsgPack"], swiftSettings: strict),
    .testTarget(
      name: "NvimRPCTests", dependencies: ["MsgPack", "NvimRPC", "NvimTestSupport"],
      swiftSettings: strict),
    .testTarget(
      name: "NvimUITests", dependencies: ["MsgPack", "NvimRPC", "NvimUI", "NvimTestSupport"],
      swiftSettings: strict),
    .testTarget(name: "KeyInputTests", dependencies: ["KeyInput"], swiftSettings: strict),
    .testTarget(
      name: "NeoMacCoreTests", dependencies: ["NeoMacCore", "CLIProtocol"], swiftSettings: strict),
    // Depends on the tool as well, so that the tool is built before the tests that run it.
    .testTarget(
      name: "CLIProtocolTests", dependencies: ["CLIProtocol", "NeoMacCLI"], swiftSettings: strict),
    .testTarget(
      name: "NeoMacRenderTests", dependencies: ["MsgPack", "NvimUI", "NeoMacRender"],
      swiftSettings: strict),
    .testTarget(
      name: "NvimIntegrationTests",
      dependencies: [
        "MsgPack", "NvimRPC", "NvimUI", "KeyInput", "NeoMacRender", "NvimTestSupport",
      ],
      swiftSettings: strict),
  ],
  swiftLanguageModes: [.v6]
)
