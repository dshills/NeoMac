import Testing

@testable import MsgPack

@Test func moduleIsLinked() {
  #expect(MsgPackModule.name == "MsgPack")
}
