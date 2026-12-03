import NvimRPC
import Testing

@Test func anAddressEndingInAPortWithNoSlashIsHostAndPort() {
  #expect(parseAddress("127.0.0.1:6666") == .tcp(host: "127.0.0.1", port: 6666))
  #expect(parseAddress("localhost:1") == .tcp(host: "localhost", port: 1))
  #expect(parseAddress("example.com:65535") == .tcp(host: "example.com", port: 65535))
  #expect(parseAddress("[::1]:6666") == .tcp(host: "::1", port: 6666))
}

// PROC-14: the whole of the rule that tells the two kinds of address apart.

@Test func thePortIsAnyRunOfDigitsWorthNoMoreThan65535() {
  #expect(parseAddress("host:0") == .tcp(host: "host", port: 0))
  #expect(parseAddress("host:0080") == .tcp(host: "host", port: 80))
  #expect(parseAddress("host:000000000065535") == .tcp(host: "host", port: 65535))
  #expect(parseAddress("host:65536") == .unix(path: "host:65536"))
  #expect(parseAddress("host:+80") == .unix(path: "host:+80"))
  #expect(parseAddress("host: 80") == .unix(path: "host: 80"))
  // Digits of another script are not a port.
  #expect(parseAddress("host:\u{0668}\u{0660}") == .unix(path: "host:\u{0668}\u{0660}"))
}

@Test func theHostIsTakenAsWrittenAndBracketsAreOnlyRemoved() {
  // What stands before the last colon is the host, with no check of what it is.
  #expect(parseAddress("Example.COM:1") == .tcp(host: "Example.COM", port: 1))
  #expect(parseAddress("not a host:1") == .tcp(host: "not a host", port: 1))
  #expect(parseAddress("~:1") == .tcp(host: "~", port: 1))
  // Brackets around it are removed, whatever they hold; a zone goes with the address.
  #expect(parseAddress("[fe80::1%en0]:6666") == .tcp(host: "fe80::1%en0", port: 6666))
  #expect(parseAddress("[localhost]:6666") == .tcp(host: "localhost", port: 6666))
  // Brackets with nothing in them, or only one of the pair, are part of a host name.
  #expect(parseAddress("[]:6666") == .tcp(host: "[]", port: 6666))
  #expect(parseAddress("[a:6666") == .tcp(host: "[a", port: 6666))
  // A colon in a host that is not in brackets makes the whole a socket path.
  #expect(parseAddress("[::1:6666") == .unix(path: "[::1:6666"))
  #expect(parseAddress("a:b:6666") == .unix(path: "a:b:6666"))
}

@Test func twoAddressesAreTheSameAfterTheHostIsLowerCased() {
  #expect(
    parseAddress("LocalHost:6666").normalized() == parseAddress("localhost:6666").normalized())
  #expect(parseAddress("host:080").normalized() == parseAddress("host:80").normalized())
  #expect(parseAddress("[::1]:1").normalized().text == "[::1]:1")
}

@Test func anythingElseIsASocketPath() {
  let paths = [
    "/tmp/nvim.sock",
    "relative/dir:6666",  // contains a slash
    "/tmp/odd:6666",  // contains a slash
    "nvim.sock",
    "name:",  // no digits
    "name:port",  // not digits
    "name:65536",  // not a port number
    "name:-1",
    ":6666",  // no host
    "::1",  // an IPv6 address with no port, not host ":" and port 1
    "fe80::1:6666",  // colons in the host and no brackets: where the port starts is a guess
    "name:12a",
    "",
  ]
  for path in paths {
    #expect(parseAddress(path) == .unix(path: path))
  }
}
