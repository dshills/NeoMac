import Foundation
import Testing

@testable import CLIProtocol

// SPEC.md CLI-3, CLI-7, CLI-10, CLI-12.

private func json(_ text: String) -> Data { Data(text.utf8) }

/// A valid open request as JSON text, with one field replaced or removed.
private func request(_ changes: [String: String?] = [:]) -> Data {
  var fields: [String: String] = [
    "protocol": "1", "action": "\"open\"", "wait": "false", "cwd": "\"/work\"",
    "env": "{\"PATH\":\"/usr/bin\"}", "files": "[\"/work/a.txt\"]", "nvim_args": "[]",
    "server": "\"\"",
  ]
  for (key, value) in changes { fields[key] = value }
  return json(
    "{"
      + fields.sorted { $0.key < $1.key }.map { "\"\($0.key)\":\($0.value)" }
      .joined(separator: ",") + "}")
}

private func rejection(_ payload: Data) -> String? {
  if case .failure(let rejection) = CLIRequest.decode(payload) { return rejection.message }
  return nil
}

@Test func aRequestSurvivesEncodingAndDecoding() throws {
  let open = CLIRequest(
    action: .open, wait: true, cwd: "/work", env: ["PATH": "/usr/bin", "EMPTY": "", "É": "ü\n"],
    files: ["/work/a b.txt", "/tmp/é"], nvimArguments: ["-u", "NONE"])
  #expect(try CLIRequest.decode(open.encoded()).get() == open)
  let connect = CLIRequest(action: .connect, cwd: "/work", server: "localhost:6666")
  #expect(try CLIRequest.decode(connect.encoded()).get() == connect)
  // The fields on the wire are the ones the specification names.
  let object = try #require(
    JSONSerialization.jsonObject(with: open.encoded()) as? [String: Any])
  #expect(
    Set(object.keys)
      == ["protocol", "action", "wait", "cwd", "env", "files", "nvim_args", "server"])
  #expect(object["protocol"] as? Int == 1)
}

@Test func theToolMakesPathsAbsoluteAgainstItsWorkingDirectory() {
  let open = CLIRequest.make(
    for: .open(files: ["a.txt", "sub/b", "/abs/c", "../d"], wait: true, nvimArguments: ["-R"]),
    cwd: "/work/dir", env: ["A": "1"])
  #expect(
    open
      == CLIRequest(
        action: .open, wait: true, cwd: "/work/dir", env: ["A": "1"],
        files: ["/work/dir/a.txt", "/work/dir/sub/b", "/abs/c", "/work/dir/../d"],
        nvimArguments: ["-R"]))
  // A socket path is made absolute; a host and port is left alone.
  #expect(
    CLIRequest.make(for: .connect(address: "nvim.sock"), cwd: "/work", env: [:])?.server
      == "/work/nvim.sock")
  #expect(
    CLIRequest.make(for: .connect(address: "/tmp/nvim.sock"), cwd: "/work", env: [:])?.server
      == "/tmp/nvim.sock")
  #expect(
    CLIRequest.make(for: .connect(address: "localhost:6666"), cwd: "/work", env: [:])?.server
      == "localhost:6666")
  #expect(CLIRequest.make(for: .help, cwd: "/", env: [:]) == nil)
  #expect(CLIRequest.make(for: .usageError("x"), cwd: "/", env: [:]) == nil)
}

@Test func hostAndPortIsToldFromASocketPath() {
  #expect(CLIRequest.isHostAndPort("localhost:6666"))
  #expect(CLIRequest.isHostAndPort("[::1]:6666"))
  #expect(CLIRequest.isHostAndPort("example.com:1"))
  #expect(!CLIRequest.isHostAndPort("nvim.sock"))
  #expect(!CLIRequest.isHostAndPort("dir/host:6666"))
  #expect(!CLIRequest.isHostAndPort("host:"))
  #expect(!CLIRequest.isHostAndPort(":6666"))
  #expect(!CLIRequest.isHostAndPort("host:port"))
  #expect(!CLIRequest.isHostAndPort("host:99999"))
  // A bare IPv6 literal is not: which colon starts the port would be a guess.
  #expect(!CLIRequest.isHostAndPort("::1"))
  #expect(!CLIRequest.isHostAndPort("fe80::1:6666"))
  // The same cases the app's own rule is tested with (AddressTests): the tool and the
  // app must agree on which kind an address is (PROC-14).
  for address in [
    "host:0", "host:0080", "host:000000000065535", "Example.COM:1", "not a host:1", "~:1",
    "[fe80::1%en0]:6666", "[localhost]:6666", "[]:6666", "[a:6666",
  ] {
    #expect(CLIRequest.isHostAndPort(address), "\(address)")
  }
  for address in [
    "host:65536", "host:+80", "host: 80", "host:\u{0668}\u{0660}", "[::1:6666", "a:b:6666", "",
    "relative/dir:6666", "/tmp/odd:6666", "name:-1", "name:12a",
  ] {
    #expect(!CLIRequest.isHostAndPort(address), "\(address)")
  }
}

@Test func aValidRequestIsAccepted() throws {
  let decoded = try CLIRequest.decode(request()).get()
  #expect(decoded.action == .open)
  #expect(decoded.files == ["/work/a.txt"])
  #expect(decoded.env == ["PATH": "/usr/bin"])
  // Fields the app does not know are not an error.
  #expect(rejection(request(["extra": "42"])) == nil)
}

@Test func whatIsNotAJSONObjectIsRejected() {
  #expect(rejection(json("not json")) == "the request is not a JSON object")
  #expect(rejection(json("[1,2]")) == "the request is not a JSON object")
  #expect(rejection(json("\"open\"")) == "the request is not a JSON object")
  #expect(rejection(Data([0xFF, 0xFE, 0x00])) == "the request is not a JSON object")
  #expect(rejection(Data()) == "the request is not a JSON object")
}

@Test(arguments: ["protocol", "action", "wait", "cwd", "env", "files", "nvim_args", "server"])
func aMissingFieldIsRejectedNamingIt(field: String) throws {
  let message = try #require(rejection(request([field: nil])))
  #expect(message.contains("\"\(field)\""))
}

@Test(
  arguments: [
    ("protocol", "\"1\""), ("protocol", "true"), ("protocol", "1.5"), ("action", "1"),
    ("wait", "1"), ("wait", "\"true\""), ("wait", "null"), ("cwd", "[]"), ("env", "[]"),
    ("env", "{\"A\":1}"), ("files", "\"/a\""), ("files", "[1]"), ("nvim_args", "{}"),
    ("nvim_args", "[null]"), ("server", "0"),
  ])
func aFieldOfTheWrongTypeIsRejectedNamingIt(field: String, value: String) throws {
  let message = try #require(rejection(request([field: value])))
  #expect(message.contains("\"\(field)\""))
}

@Test func anotherProtocolVersionIsRejectedNamingBothVersions() throws {
  let message = try #require(rejection(request(["protocol": "2"])))
  #expect(message.contains("protocol 2"))
  #expect(message.contains("protocol 1"))
  // The version is judged first: the other fields of a different version may differ.
  let bare = try #require(rejection(json("{\"protocol\":7}")))
  #expect(bare.contains("protocol 7") && bare.contains("protocol 1"))
}

@Test func anUnknownActionIsRejected() {
  #expect(rejection(request(["action": "\"quit\""])) == "the action \"quit\" is not known")
  #expect(rejection(request(["action": "\"\""])) == "the action \"\" is not known")
}

@Test func anEnvironmentNameThatCouldNotBeAVariablesIsRejected() {
  // CLI-12: an entry is NAME=value, divided at the first "=".
  let reason = "\"env\" has a name that is empty or has \"=\" in it"
  #expect(rejection(request(["env": "{\"\":\"value\"}"])) == reason)
  #expect(rejection(request(["env": "{\"A=B\":\"value\"}"])) == reason)
  #expect(rejection(request(["env": "{\"PATH\":\"/bin\",\"=\":\"\"}"])) == reason)
  // The byte is what divides an entry, whatever character it is part of as text.
  #expect(rejection(request(["env": "{\"A=\\u0301B\":\"value\"}"])) == reason)
  // In a value it is nothing special, and neither is an empty value.
  #expect(rejection(request(["env": "{\"A\":\"B=C\",\"EMPTY\":\"\"}"])) == nil)
  // After a NUL character anywhere, and before what the paths are.
  #expect(
    rejection(request(["env": "{\"A=B\":\"\"}", "nvim_args": "[\"\\u0000\"]"]))
      == "\"nvim_args\" has a NUL character in it")
  #expect(rejection(request(["env": "{\"A=B\":\"\"}", "cwd": "\"rel\""])) == reason)
}

@Test func aStringWithANULCharacterIsRejectedNamingItsField() {
  // CLI-12: such a string cannot reach a process whole.
  #expect(rejection(request(["cwd": "\"/wo\\u0000rk\""])) == "\"cwd\" has a NUL character in it")
  #expect(
    rejection(request(["env": "{\"PATH\":\"/usr/bin\\u0000:/evil\"}"]))
      == "\"env\" has a NUL character in it")
  #expect(
    rejection(request(["env": "{\"PA\\u0000TH\":\"/usr/bin\"}"]))
      == "\"env\" has a NUL character in it")
  #expect(
    rejection(request(["files": "[\"/ok\",\"/work/a.txt\\u0000.sh\"]"]))
      == "\"files\" has a NUL character in it")
  #expect(
    rejection(request(["nvim_args": "[\"-u\",\"NONE\\u0000\"]"]))
      == "\"nvim_args\" has a NUL character in it")
  #expect(
    rejection(
      request([
        "action": "\"connect\"", "files": "[]", "server": "\"/tmp/a\\u0000.sock\"",
      ])) == "\"server\" has a NUL character in it")
  // Of several, the first field in the order cwd, env, files, nvim_args, server; and the
  // check comes before whether a path is absolute.
  #expect(
    rejection(
      request([
        "cwd": "\"rel\\u0000\"", "files": "[\"rel\\u0000\"]", "nvim_args": "[\"\\u0000\"]",
      ])) == "\"cwd\" has a NUL character in it")
  #expect(
    rejection(request(["cwd": "\"rel\"", "files": "[\"/a\\u0000\"]"]))
      == "\"files\" has a NUL character in it")
  // Any other control character is a string like any other.
  #expect(rejection(request(["files": "[\"/work/a\\u0001\\n.txt\"]"])) == nil)
}

@Test func pathsThatAreNotAbsoluteAreRejected() {
  #expect(rejection(request(["cwd": "\"work\""])) == "\"cwd\" is not an absolute path")
  #expect(rejection(request(["cwd": "\"\""])) == "\"cwd\" is not an absolute path")
  #expect(
    rejection(request(["files": "[\"/ok\",\"rel/b\"]"]))
      == "the file path \"rel/b\" is not absolute")
  #expect(
    rejection(
      request(["action": "\"connect\"", "files": "[]", "server": "\"nvim.sock\""]))
      == "the server's socket path \"nvim.sock\" is not absolute")
}

@Test func anOpenRequestCannotNameAServer() {
  #expect(
    rejection(request(["server": "\"/tmp/s\""])) == "an open request cannot name a server")
}

@Test func aConnectRequestCarriesOnlyItsServer() throws {
  func connect(_ changes: [String: String?]) -> Data {
    var all: [String: String?] = [
      "action": "\"connect\"", "files": "[]", "server": "\"/tmp/nvim.sock\"",
    ]
    for (key, value) in changes { all[key] = value }
    return request(all)
  }
  #expect(try CLIRequest.decode(connect([:])).get().server == "/tmp/nvim.sock")
  #expect(try CLIRequest.decode(connect(["server": "\"host:6666\""])).get().server == "host:6666")
  #expect(rejection(connect(["wait": "true"])) == "a connect request cannot wait")
  #expect(rejection(connect(["files": "[\"/a\"]"])) == "a connect request cannot have files")
  #expect(
    rejection(connect(["nvim_args": "[\"-R\"]"]))
      == "a connect request cannot have Neovim arguments")
  #expect(rejection(connect(["server": "\"\""])) == "a connect request must name a server")
}

@Test func repliesSurviveEncodingAndDecoding() {
  for reply in [
    CLIReply.accepted, .rejected(protocolVersion: 1, message: "no \"thanks\"\n"),
    .closed(status: 0), .closed(status: 3), .closed(status: 139),
  ] {
    #expect(CLIReply.decode(reply.encoded()) == reply)
  }
  #expect(String(decoding: CLIReply.accepted.encoded(), as: UTF8.self) == "{\"type\":\"accepted\"}")
  #expect(
    String(decoding: CLIReply.closed(status: 3).encoded(), as: UTF8.self)
      == "{\"status\":3,\"type\":\"closed\"}")
}

@Test(
  arguments: [
    "", "nonsense", "[]", "{}", "{\"type\":\"other\"}", "{\"type\":1}",
    "{\"type\":\"rejected\"}", "{\"type\":\"rejected\",\"protocol\":1}",
    "{\"type\":\"rejected\",\"protocol\":\"1\",\"message\":\"x\"}", "{\"type\":\"closed\"}",
    "{\"type\":\"closed\",\"status\":\"0\"}", "{\"type\":\"closed\",\"status\":true}",
    "{\"type\":\"closed\",\"status\":1.5}", "{\"type\":\"closed\",\"status\":99999999999}",
  ])
func aReplyThatIsNotOneOfTheThreeIsNotUnderstood(text: String) {
  #expect(CLIReply.decode(Data(text.utf8)) == nil)
}

// MARK: CLI-12: a request that is invalid in several ways

@Test func ofSeveralThingsWrongWithARequestTheFirstInOrderIsTheReasonGiven() throws {
  // Every later fault is left in place while the earlier ones are put right, one by one.
  var faults: [String: String?] = [
    "protocol": "2", "action": "\"quit\"", "wait": "1", "cwd": "\"work\"", "env": "[]",
    "files": "[\"rel\"]", "nvim_args": "{}", "server": "0",
  ]
  func reason() throws -> String { try #require(rejection(request(faults))) }

  #expect(try reason().contains("protocol 2"))
  faults["protocol"] = "1"
  // The fields are taken in the order action, wait, cwd, env, files, nvim_args, server,
  // and their types come before what they say.
  #expect(try reason().contains("\"wait\""))
  faults["wait"] = "true"
  #expect(try reason().contains("\"env\""))
  faults["env"] = "{}"
  #expect(try reason().contains("\"nvim_args\""))
  faults["nvim_args"] = "[\"-R\"]"
  #expect(try reason().contains("\"server\""))
  faults["server"] = "\"/tmp/s\""
  #expect(try reason() == "the action \"quit\" is not known")
  faults["action"] = "\"open\""
  // A NUL character anywhere comes before what the paths are.
  faults["nvim_args"] = "[\"-R\\u0000\"]"
  #expect(try reason() == "\"nvim_args\" has a NUL character in it")
  faults["nvim_args"] = "[\"-R\"]"
  #expect(try reason() == "\"cwd\" is not an absolute path")
  faults["cwd"] = "\"/work\""
  // For open: a server before a relative file.
  #expect(try reason() == "an open request cannot name a server")
  faults["server"] = "\"\""
  #expect(try reason() == "the file path \"rel\" is not absolute")

  // For connect: wait, files, Neovim arguments, then the server.
  faults["action"] = "\"connect\""
  faults["server"] = "\"nvim.sock\""
  #expect(try reason() == "a connect request cannot wait")
  faults["wait"] = "false"
  #expect(try reason() == "a connect request cannot have files")
  faults["files"] = "[]"
  #expect(try reason() == "a connect request cannot have Neovim arguments")
  faults["nvim_args"] = "[]"
  #expect(try reason() == "the server's socket path \"nvim.sock\" is not absolute")
  faults["server"] = "\"\""
  #expect(try reason() == "a connect request must name a server")
}
