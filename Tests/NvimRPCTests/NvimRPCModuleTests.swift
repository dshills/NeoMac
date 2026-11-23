import Testing

@testable import NvimRPC

@Test func moduleIsLinked() {
  #expect(NvimRPCModule.name == "NvimRPC")
}
