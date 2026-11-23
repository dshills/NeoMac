import Testing

@testable import NvimUI

@Test func moduleIsLinked() {
  #expect(NvimUIModule.name == "NvimUI")
}
