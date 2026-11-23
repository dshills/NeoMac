import MsgPack

/// The version a Neovim server reports about itself.
public struct NvimVersion: Sendable, Equatable, CustomStringConvertible {
  /// The lowest `api_level` NeoMac attaches to: Neovim 0.12.0 (SPEC.md PLAT-4).
  public static let minimumAPILevel = 14
  /// The Neovim release that first has `minimumAPILevel`, for messages.
  public static let minimumVersionText = "0.12.0"

  public var major: Int
  public var minor: Int
  public var patch: Int
  public var apiLevel: Int

  public init(major: Int, minor: Int, patch: Int, apiLevel: Int) {
    self.major = major
    self.minor = minor
    self.patch = patch
    self.apiLevel = apiLevel
  }

  /// Whether NeoMac may attach to a server of this version (SPEC.md PLAT-5).
  public var isSupported: Bool { apiLevel >= Self.minimumAPILevel }

  public var description: String { "\(major).\(minor).\(patch)" }
}

/// What NeoMac needs from `nvim_get_api_info`: this client's channel id and the server's
/// version. The response also lists every API function and type; that part is skipped
/// without being decoded.
public struct APIInfo: Sendable, Equatable {
  public var channel: Int
  public var version: NvimVersion

  public init(channel: Int, version: NvimVersion) {
    self.channel = channel
    self.version = version
  }

  /// Reads the result of `nvim_get_api_info`: `[channel_id, {version: {...}, ...}]`.
  public init(reading reader: inout MsgPackReader) throws {
    guard try reader.readArrayHeader() == 2 else { throw MsgPackError.invalid }
    channel = try reader.readInt()
    var found: NvimVersion?
    for _ in 0..<(try reader.readMapHeader()) {
      if try reader.readString() == "version" {
        found = try Self.readVersion(&reader)
      } else {
        try reader.skipValue()
      }
    }
    guard let found else { throw MsgPackError.invalid }
    version = found
  }

  private static func readVersion(_ reader: inout MsgPackReader) throws -> NvimVersion {
    var version = NvimVersion(major: 0, minor: 0, patch: 0, apiLevel: -1)
    for _ in 0..<(try reader.readMapHeader()) {
      switch try reader.readString() {
      case "major": version.major = try reader.readInt()
      case "minor": version.minor = try reader.readInt()
      case "patch": version.patch = try reader.readInt()
      case "api_level": version.apiLevel = try reader.readInt()
      default: try reader.skipValue()
      }
    }
    guard version.apiLevel >= 0 else { throw MsgPackError.invalid }
    return version
  }
}
