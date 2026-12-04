import Foundation

/// The version of the protocol between the `neomac` tool and the app: 1 for NeoMac 1.0
/// (SPEC.md CLI-10).
public let cliProtocolVersion = 1

/// The one request the tool sends (SPEC.md CLI-10).
public struct CLIRequest: Equatable, Sendable {
  public enum Action: String, Sendable {
    case open
    case connect
  }

  public var action: Action
  public var wait: Bool
  /// The tool's working directory, absolute.
  public var cwd: String
  /// The tool's environment.
  public var env: [String: String]
  /// Absolute file paths.
  public var files: [String]
  /// The arguments after `--`.
  public var nvimArguments: [String]
  /// The address for `connect`; empty for `open`.
  public var server: String

  public init(
    action: Action, wait: Bool = false, cwd: String, env: [String: String] = [:],
    files: [String] = [], nvimArguments: [String] = [], server: String = ""
  ) {
    self.action = action
    self.wait = wait
    self.cwd = cwd
    self.env = env
    self.files = files
    self.nvimArguments = nvimArguments
    self.server = server
  }

  /// The request a command line stands for, as the tool sends it: file paths and a
  /// socket-path address are made absolute against the tool's working directory
  /// (CLI-3, CLI-7).
  public static func make(
    for command: CLICommand, cwd: String, env: [String: String]
  ) -> CLIRequest? {
    switch command {
    case .open(let files, let wait, let nvimArguments):
      return CLIRequest(
        action: .open, wait: wait, cwd: cwd, env: env,
        files: files.map { absolute($0, in: cwd) }, nvimArguments: nvimArguments)
    case .connect(let address):
      let server = isHostAndPort(address) ? address : absolute(address, in: cwd)
      return CLIRequest(action: .connect, cwd: cwd, env: env, server: server)
    case .help, .version, .usageError:
      return nil
    }
  }

  static func absolute(_ path: String, in directory: String) -> String {
    if path.hasPrefix("/") { return path }
    if path == "~" || path.hasPrefix("~/") {
      // The shell expands this before the tool sees it; a quoted one means the home.
      return NSHomeDirectory() + path.dropFirst()
    }
    return directory.hasSuffix("/") ? directory + path : directory + "/" + path
  }

  /// Whether an address is `host:port` rather than a socket path: no `/`, and a port
  /// number after the last colon. A host that itself contains a colon must be in brackets
  /// (`[::1]:6666`). The same rule the app uses for addresses.
  public static func isHostAndPort(_ address: String) -> Bool {
    guard !address.contains("/"), let colon = address.lastIndex(of: ":") else { return false }
    let port = address[address.index(after: colon)...]
    let host = address[..<colon]
    guard !host.isEmpty, !port.isEmpty, port.allSatisfy({ $0.isASCII && $0.isNumber }),
      UInt16(port) != nil
    else { return false }
    if host.hasPrefix("[") && host.hasSuffix("]") && host.count > 2 { return true }
    return !host.contains(":")
  }

  // MARK: JSON

  public func encoded() -> Data {
    let object: [String: Any] = [
      "protocol": cliProtocolVersion, "action": action.rawValue, "wait": wait, "cwd": cwd,
      "env": env, "files": files, "nvim_args": nvimArguments, "server": server,
    ]
    // These are strings, numbers, booleans, arrays and dictionaries: always valid JSON.
    return (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
  }

  /// Why a request is not acted on (SPEC.md CLI-12).
  public struct Rejection: Error, Equatable, Sendable {
    public var message: String
  }

  /// Reads and checks a request as the app does. Every way a request can be wrong in
  /// CLI-12 ends in a `Rejection` whose message states the reason.
  public static func decode(_ payload: Data) -> Result<CLIRequest, Rejection> {
    func reject(_ message: String) -> Result<CLIRequest, Rejection> {
      .failure(Rejection(message: message))
    }
    guard let json = try? JSONSerialization.jsonObject(with: payload),
      let object = json as? [String: Any]
    else { return reject("the request is not a JSON object") }

    // The version first: a different version may have different fields, and the tool
    // is to be told both versions.
    guard let version = integer(object["protocol"]) else {
      return reject("the request has no integer field \"protocol\"")
    }
    guard version == cliProtocolVersion else {
      return reject(
        "the command-line tool speaks protocol \(version) and the app protocol "
          + "\(cliProtocolVersion); they are from different versions of NeoMac")
    }

    guard let actionName = object["action"] as? String else {
      return reject("the request has no string field \"action\"")
    }
    guard let wait = boolean(object["wait"]) else {
      return reject("the request has no boolean field \"wait\"")
    }
    guard let cwd = object["cwd"] as? String else {
      return reject("the request has no string field \"cwd\"")
    }
    guard let env = object["env"] as? [String: String] else {
      return reject("the request has no field \"env\" that is an object of strings")
    }
    guard let files = object["files"] as? [String] else {
      return reject("the request has no field \"files\" that is an array of strings")
    }
    guard let nvimArguments = object["nvim_args"] as? [String] else {
      return reject("the request has no field \"nvim_args\" that is an array of strings")
    }
    guard let server = object["server"] as? String else {
      return reject("the request has no string field \"server\"")
    }
    guard let action = Action(rawValue: actionName) else {
      return reject("the action \"\(actionName)\" is not known")
    }
    // A string with a NUL character in it cannot be handed to a process as an argument,
    // a path or an environment entry: it would be cut short there without a word. The
    // tool never sends one, since its own arguments and environment cannot hold one.
    func hasNUL(_ text: String) -> Bool { text.unicodeScalars.contains { $0.value == 0 } }
    let fieldsWithNUL: [(name: String, found: Bool)] = [
      ("cwd", hasNUL(cwd)),
      ("env", env.contains { hasNUL($0.key) || hasNUL($0.value) }),
      ("files", files.contains(where: hasNUL)),
      ("nvim_args", nvimArguments.contains(where: hasNUL)),
      ("server", hasNUL(server)),
    ]
    if let field = fieldsWithNUL.first(where: \.found) {
      return reject("\"\(field.name)\" has a NUL character in it")
    }
    // An environment entry is `NAME=value`, divided at the first `=`: a name that is
    // empty or has one in it would reach the server as another variable. The tool never
    // sends one.
    // By its byte: as text, an `=` with a combining mark after it is another character.
    if env.keys.contains(where: { $0.isEmpty || $0.utf8.contains(UInt8(ascii: "=")) }) {
      return reject("\"env\" has a name that is empty or has \"=\" in it")
    }
    guard cwd.hasPrefix("/") else { return reject("\"cwd\" is not an absolute path") }

    switch action {
    case .open:
      guard server.isEmpty else { return reject("an open request cannot name a server") }
      if let relative = files.first(where: { !$0.hasPrefix("/") }) {
        return reject("the file path \"\(relative)\" is not absolute")
      }
    case .connect:
      guard !wait else { return reject("a connect request cannot wait") }
      guard files.isEmpty else { return reject("a connect request cannot have files") }
      guard nvimArguments.isEmpty else {
        return reject("a connect request cannot have Neovim arguments")
      }
      guard !server.isEmpty else { return reject("a connect request must name a server") }
      guard server.hasPrefix("/") || isHostAndPort(server) else {
        return reject("the server's socket path \"\(server)\" is not absolute")
      }
    }
    return .success(
      CLIRequest(
        action: action, wait: wait, cwd: cwd, env: env, files: files,
        nvimArguments: nvimArguments, server: server))
  }
}

/// What the app answers (SPEC.md CLI-10).
public enum CLIReply: Equatable, Sendable {
  /// The editor window has been created.
  case accepted
  /// The app will not act on the request. `protocolVersion` is the app's.
  case rejected(protocolVersion: Int, message: String)
  /// The window has closed, with the status the tool exits with (CLI-5).
  case closed(status: Int32)

  public func encoded() -> Data {
    let object: [String: Any]
    switch self {
    case .accepted:
      object = ["type": "accepted"]
    case .rejected(let version, let message):
      object = ["type": "rejected", "protocol": version, "message": message]
    case .closed(let status):
      object = ["type": "closed", "status": Int(status)]
    }
    return (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
  }

  /// Reads a reply as the tool does. Nil when it is not one of the three replies
  /// (CLI-12: the tool then exits with status 69).
  public static func decode(_ payload: Data) -> CLIReply? {
    guard let json = try? JSONSerialization.jsonObject(with: payload),
      let object = json as? [String: Any], let type = object["type"] as? String
    else { return nil }
    switch type {
    case "accepted":
      return .accepted
    case "rejected":
      guard let version = integer(object["protocol"]), let message = object["message"] as? String
      else { return nil }
      return .rejected(protocolVersion: version, message: message)
    case "closed":
      guard let status = integer(object["status"]), let narrow = Int32(exactly: status) else {
        return nil
      }
      return .closed(status: narrow)
    default:
      return nil
    }
  }
}

/// A JSON number that is a whole number, and not a boolean. `JSONSerialization` gives both
/// as `NSNumber`; only the type of the underlying value tells them apart.
private func integer(_ value: Any?) -> Int? {
  guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else {
    return nil
  }
  guard let exact = Int(exactly: number.doubleValue), number.doubleValue == Double(exact) else {
    return nil
  }
  return exact
}

/// A JSON `true` or `false`, and not a number.
private func boolean(_ value: Any?) -> Bool? {
  guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else {
    return nil
  }
  return number.boolValue
}
