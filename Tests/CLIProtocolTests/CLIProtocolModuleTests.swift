import Testing

@testable import CLIProtocol

@Test func moduleIsLinked() {
  #expect(CLIProtocolModule.name == "CLIProtocol")
}
