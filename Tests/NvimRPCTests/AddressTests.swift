import NvimRPC
import Testing

@Test func anAddressEndingInAPortWithNoSlashIsHostAndPort() {
  #expect(parseAddress("127.0.0.1:6666") == .tcp(host: "127.0.0.1", port: 6666))
  #expect(parseAddress("localhost:1") == .tcp(host: "localhost", port: 1))
  #expect(parseAddress("example.com:65535") == .tcp(host: "example.com", port: 65535))
  #expect(parseAddress("[::1]:6666") == .tcp(host: "::1", port: 6666))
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
