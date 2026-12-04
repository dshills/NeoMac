import Darwin
import Darwin.crt_externs
import Foundation

/// What the tool was started with, as the bytes the system gave it. A request is JSON,
/// which holds text and not bytes, so what is not valid UTF-8 cannot be sent as it is:
/// an environment entry of that kind is left out and named, and an argument or a working
/// directory of that kind stops the tool (SPEC.md CLI-10).
public struct CLIInput: Equatable, Sendable {
  /// The arguments after the program name.
  public var arguments: [[UInt8]]
  /// The working directory's path.
  public var cwd: [UInt8]
  /// The environment's entries, each `NAME=value`.
  public var environment: [[UInt8]]

  public init(arguments: [[UInt8]], cwd: [UInt8], environment: [[UInt8]]) {
    self.arguments = arguments
    self.cwd = cwd
    self.environment = environment
  }

  /// What this process was started with.
  public static func current() -> CLIInput {
    var arguments: [[UInt8]] = []
    for index in 1..<max(1, Int(CommandLine.argc)) {
      guard let argument = CommandLine.unsafeArgv[index] else { break }
      arguments.append(bytes(argument))
    }
    // The environment as the system holds it, and not as Foundation reads it, which is
    // as text with what is not UTF-8 replaced.
    var environment: [[UInt8]] = []
    var entry: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>? = _NSGetEnviron().pointee
    while let place = entry, let text = place.pointee {
      environment.append(bytes(text))
      entry = place + 1
    }
    let cwd: [UInt8]
    if let path = getcwd(nil, 0) {
      cwd = bytes(path)
      free(path)
    } else {
      // No working directory to be had: what Foundation makes of that, as before.
      cwd = Array(FileManager.default.currentDirectoryPath.utf8)
    }
    return CLIInput(arguments: arguments, cwd: cwd, environment: environment)
  }

  private static func bytes(_ text: UnsafePointer<CChar>) -> [UInt8] {
    UnsafeBufferPointer(start: text, count: strlen(text)).map { UInt8(bitPattern: $0) }
  }

  /// The text `bytes` are, or nil when they are not valid UTF-8.
  static func text(_ bytes: [UInt8]) -> String? {
    String(bytes: bytes, encoding: .utf8)
  }

  /// `bytes` as text, with U+FFFD for what is not UTF-8 in them: for reading the
  /// arguments' options, which are ASCII. Nothing made this way is sent.
  static func decoded(_ bytes: [UInt8]) -> String {
    String(decoding: bytes, as: UTF8.self)
  }

  /// `bytes` for a message: U+FFFD stands for what is not UTF-8 in them and for every
  /// control character, so that a name cannot write to the terminal that shows it.
  static func shown(_ bytes: [UInt8]) -> String {
    var text = String.UnicodeScalarView()
    for scalar in decoded(bytes).unicodeScalars {
      let isControl = scalar.value < 0x20 || (0x7F...0x9F).contains(scalar.value)
      text.append(isControl ? "\u{FFFD}" : scalar)
    }
    return String(text)
  }

  /// The environment a request carries, and what of the tool's own it cannot.
  public struct Environment: Equatable, Sendable {
    public var entries: [String: String] = [:]
    /// The names of the variables left out for not being valid UTF-8, as `shown`, in
    /// the order first met.
    public var leftOut: [String] = []
    /// The names of the variables left out because an earlier one has the same name as
    /// text, in other bytes; as `shown`, in the order first met.
    public var sameAsEarlier: [String] = []
  }

  /// Reads `NAME=value` entries. Of two with one name the later counts. An entry with no
  /// `=`, or nothing before it, is not a variable. A variable whose name or value is not
  /// valid UTF-8 is left out and its name kept for the message. So, apart, is one whose
  /// name is the same text as an earlier one's in other bytes.
  public static func environment(from entries: [[UInt8]]) -> Environment {
    // By the name's own bytes: two names are one only when their bytes are.
    var names: [[UInt8]] = []
    var values: [[UInt8]: [UInt8]] = [:]
    for entry in entries {
      guard let equals = entry.firstIndex(of: UInt8(ascii: "=")), equals > 0 else { continue }
      let name = Array(entry[..<equals])
      if values.updateValue(Array(entry[(equals + 1)...]), forKey: name) == nil {
        names.append(name)
      }
    }
    var result = Environment()
    for name in names {
      guard let text = text(name), let value = values[name].flatMap(text(_:)) else {
        result.leftOut.append(shown(name))
        continue
      }
      // Text compares by canonical equivalence, so two names of different bytes can be
      // one key: the first met is sent, and the other is told of, not dropped unsaid.
      if result.entries[text] == nil {
        result.entries[text] = value
      } else {
        result.sameAsEarlier.append(shown(name))
      }
    }
    return result
  }

  /// Where in `arguments` the addresses are that a later `--server` replaced. The tool
  /// discards those unexamined (CLI-8), so what they hold stops nothing.
  var replacedAddresses: Set<Int> {
    let separator = Array("--".utf8)
    let option = Array("--server".utf8)
    let prefix = Array("--server=".utf8)
    var replaced = Set<Int>()
    var address: Int?
    var index = 0
    while index < arguments.count, arguments[index] != separator {
      var found: Int?
      if arguments[index] == option, index + 1 < arguments.count {
        index += 1
        found = index
      } else if arguments[index].starts(with: prefix) {
        found = index
      }
      if let found {
        if let address { replaced.insert(address) }
        address = found
      }
      index += 1
    }
    return replaced
  }

  /// Why the request cannot be made at all, or nil when it can: the first argument that
  /// is not valid UTF-8, and after the arguments the working directory.
  public var unsendable: String? {
    let replaced = replacedAddresses
    let argument = arguments.enumerated().first {
      !replaced.contains($0.offset) && Self.text($0.element) == nil
    }
    if let argument {
      return "the argument \"\(Self.shown(argument.element))\" is not valid UTF-8, "
        + "so it cannot be given to NeoMac"
    }
    if Self.text(cwd) == nil {
      return "the working directory \"\(Self.shown(cwd))\" is not valid UTF-8, "
        + "so it cannot be given to NeoMac"
    }
    return nil
  }
}
