import Testing

@testable import MsgPack

/// Decodes one complete value from `bytes`, failing if they hold less or more than that.
func decodeOne(_ bytes: [UInt8], limits: MsgPackLimits = .standard) throws -> MsgPackValue {
  var decoder = StreamDecoder(limits: limits)
  decoder.feed(bytes)
  let value = try #require(try decoder.next())
  #expect(try decoder.next() == nil)
  #expect(decoder.bufferedByteCount == 0)
  return value
}

private func repeated(_ byte: UInt8, _ count: Int) -> [UInt8] {
  [UInt8](repeating: byte, count: count)
}

@Test func encodesScalarsInTheirShortestForm() throws {
  let cases: [(MsgPackValue, [UInt8])] = [
    (nil, [0xc0]),
    (false, [0xc2]),
    (true, [0xc3]),
    (0, [0x00]),
    (127, [0x7f]),
    (128, [0xcc, 0x80]),
    (255, [0xcc, 0xff]),
    (256, [0xcd, 0x01, 0x00]),
    (65535, [0xcd, 0xff, 0xff]),
    (65536, [0xce, 0x00, 0x01, 0x00, 0x00]),
    (4_294_967_295, [0xce, 0xff, 0xff, 0xff, 0xff]),
    (4_294_967_296, [0xcf, 0, 0, 0, 1, 0, 0, 0, 0]),
    (.int(Int64.max), [0xcf, 0x7f] + repeated(0xff, 7)),
    (.uint(UInt64(Int64.max) + 1), [0xcf, 0x80] + repeated(0x00, 7)),
    (.uint(UInt64.max), [0xcf] + repeated(0xff, 8)),
    (-1, [0xff]),
    (-32, [0xe0]),
    (-33, [0xd0, 0xdf]),
    (-128, [0xd0, 0x80]),
    (-129, [0xd1, 0xff, 0x7f]),
    (-32768, [0xd1, 0x80, 0x00]),
    (-32769, [0xd2, 0xff, 0xff, 0x7f, 0xff]),
    (-2_147_483_648, [0xd2, 0x80, 0x00, 0x00, 0x00]),
    (-2_147_483_649, [0xd3, 0xff, 0xff, 0xff, 0xff, 0x7f, 0xff, 0xff, 0xff]),
    (.int(Int64.min), [0xd3, 0x80] + repeated(0x00, 7)),
    (1.5, [0xcb, 0x3f, 0xf8, 0, 0, 0, 0, 0, 0]),
    (-0.0, [0xcb, 0x80, 0, 0, 0, 0, 0, 0, 0]),
    ("", [0xa0]),
    ("a", [0xa1, 0x61]),
    ("é✓", [0xa5, 0xc3, 0xa9, 0xe2, 0x9c, 0x93]),
  ]
  for (value, bytes) in cases {
    #expect(MsgPackEncoder.encode(value) == bytes, "encoding \(value)")
    #expect(try decodeOne(bytes) == value, "decoding \(value)")
  }
}

@Test func encodesEveryLengthWidth() throws {
  // (value, expected header bytes, total encoded size)
  let cases: [(MsgPackValue, [UInt8], Int)] = [
    (.string(String(repeating: "x", count: 31)), [0xbf], 32),
    (.string(String(repeating: "x", count: 32)), [0xd9, 0x20], 34),
    (.string(String(repeating: "x", count: 255)), [0xd9, 0xff], 257),
    (.string(String(repeating: "x", count: 256)), [0xda, 0x01, 0x00], 259),
    (.string(String(repeating: "x", count: 65535)), [0xda, 0xff, 0xff], 65538),
    (.string(String(repeating: "x", count: 65536)), [0xdb, 0x00, 0x01, 0x00, 0x00], 65541),
    (.binary([]), [0xc4, 0x00], 2),
    (.binary(repeated(7, 255)), [0xc4, 0xff], 257),
    (.binary(repeated(7, 256)), [0xc5, 0x01, 0x00], 259),
    (.binary(repeated(7, 65536)), [0xc6, 0x00, 0x01, 0x00, 0x00], 65541),
    (.array([]), [0x90], 1),
    (.array(.init(repeating: 1, count: 15)), [0x9f], 16),
    (.array(.init(repeating: 1, count: 16)), [0xdc, 0x00, 0x10], 19),
    (.array(.init(repeating: 1, count: 65536)), [0xdd, 0x00, 0x01, 0x00, 0x00], 65541),
    (.map([:]), [0x80], 1),
    (.ext(type: 1, data: [9]), [0xd4, 0x01], 3),
    (.ext(type: 2, data: [9, 9]), [0xd5, 0x02], 4),
    (.ext(type: 3, data: repeated(9, 4)), [0xd6, 0x03], 6),
    (.ext(type: 4, data: repeated(9, 8)), [0xd7, 0x04], 10),
    (.ext(type: -1, data: repeated(9, 16)), [0xd8, 0xff], 18),
    (.ext(type: 5, data: []), [0xc7, 0x00, 0x05], 3),
    (.ext(type: 5, data: repeated(9, 3)), [0xc7, 0x03, 0x05], 6),
    (.ext(type: -128, data: repeated(9, 256)), [0xc8, 0x01, 0x00, 0x80], 260),
    (.ext(type: 127, data: repeated(9, 65536)), [0xc9, 0x00, 0x01, 0x00, 0x00, 0x7f], 65542),
  ]
  for (value, header, size) in cases {
    let bytes = MsgPackEncoder.encode(value)
    #expect(Array(bytes.prefix(header.count)) == header)
    #expect(bytes.count == size)
    #expect(try decodeOne(bytes) == value)
  }
}

@Test func encodesMapsOfEveryHeaderWidth() throws {
  for count in [1, 15, 16, 65536] {
    var map: [MsgPackValue: MsgPackValue] = [:]
    for key in 0..<count { map[.int(Int64(key))] = .int(Int64(key) * 2) }
    let bytes = MsgPackEncoder.encode(.map(map))
    switch count {
    case ...15: #expect(bytes[0] == 0x80 | UInt8(count))
    case ...65535: #expect(Array(bytes.prefix(3)) == [0xde, 0x00, 0x10])
    default: #expect(Array(bytes.prefix(5)) == [0xdf, 0x00, 0x01, 0x00, 0x00])
    }
    #expect(try decodeOne(bytes) == .map(map))
  }
}

@Test func decodesEncodingsThatAreNotTheShortest() throws {
  let cases: [([UInt8], MsgPackValue)] = [
    ([0xcc, 0x05], 5),
    ([0xcd, 0x00, 0x05], 5),
    ([0xce, 0x00, 0x00, 0x00, 0x05], 5),
    ([0xcf, 0, 0, 0, 0, 0, 0, 0, 5], 5),
    ([0xd0, 0x05], 5),
    ([0xd1, 0x00, 0x05], 5),
    ([0xd2, 0xff, 0xff, 0xff, 0xff], -1),
    ([0xd3] + repeated(0xff, 8), -1),
    ([0xca, 0x3f, 0xc0, 0x00, 0x00], 1.5),
    ([0xd9, 0x01, 0x61], "a"),
    ([0xda, 0x00, 0x01, 0x61], "a"),
    ([0xdb, 0x00, 0x00, 0x00, 0x01, 0x61], "a"),
    ([0xdc, 0x00, 0x01, 0x07], [7]),
    ([0xdd, 0x00, 0x00, 0x00, 0x01, 0x07], [7]),
    ([0xde, 0x00, 0x01, 0x01, 0x02], [1: 2]),
    ([0xdf, 0x00, 0x00, 0x00, 0x01, 0x01, 0x02], [1: 2]),
    ([0xc5, 0x00, 0x01, 0x07], .binary([7])),
    ([0xc6, 0x00, 0x00, 0x00, 0x01, 0x07], .binary([7])),
  ]
  for (bytes, value) in cases {
    #expect(try decodeOne(bytes) == value)
  }
}

@Test func aRepeatedMapKeyKeepsTheLastValue() throws {
  // {1: 2, 1: 3}
  #expect(try decodeOne([0x82, 0x01, 0x02, 0x01, 0x03]) == [1: 3])
}

@Test func stringBytesThatAreNotUTF8AreReplacedNotRejected() throws {
  #expect(try decodeOne([0xa2, 0xff, 0x41]) == "\u{FFFD}A")
}

/// A small deterministic generator, so a failure can be reproduced.
private struct SplitMix64 {
  var state: UInt64
  mutating func next() -> UInt64 {
    state &+= 0x9e37_79b9_7f4a_7c15
    var z = state
    z = (z ^ (z >> 30)) &* 0xbf58_476d_1ce4_e5b9
    z = (z ^ (z >> 27)) &* 0x94d0_49bb_1331_11eb
    return z ^ (z >> 31)
  }
  mutating func below(_ bound: Int) -> Int { Int(next() % UInt64(bound)) }
}

private func randomValue(_ random: inout SplitMix64, depth: Int) -> MsgPackValue {
  switch random.below(depth < 4 ? 10 : 7) {
  case 0: return .nil
  case 1: return .bool(random.below(2) == 0)
  case 2:
    // Spread over every width.
    let shift = UInt64(random.below(64))
    return .int(Int64(bitPattern: random.next()) >> Int64(shift))
  case 3:
    let value = random.next()
    return Int64(exactly: value).map(MsgPackValue.int) ?? .uint(value)
  case 4: return .float(Double(random.below(1_000_000)) / 64 - 4096)
  case 5:
    let length = [0, 1, 31, 32, 300][random.below(5)]
    return .string(String((0..<length).map { _ in "aé✓ z".randomElementDeterministic(&random) }))
  case 6: return .binary((0..<random.below(40)).map { _ in UInt8(random.below(256)) })
  case 7: return .array((0..<random.below(20)).map { _ in randomValue(&random, depth: depth + 1) })
  case 8:
    var map: [MsgPackValue: MsgPackValue] = [:]
    for _ in 0..<random.below(20) {
      map[.int(Int64(random.below(1000)))] = randomValue(&random, depth: depth + 1)
    }
    return .map(map)
  default:
    let size = [0, 1, 2, 3, 4, 8, 16, 17][random.below(8)]
    return .ext(
      type: Int8(truncatingIfNeeded: random.below(256)),
      data: (0..<size).map { _ in UInt8(random.below(256)) })
  }
}

extension String {
  fileprivate func randomElementDeterministic(_ random: inout SplitMix64) -> Character {
    let characters = Array(self)
    return characters[random.below(characters.count)]
  }
}

@Test func randomValuesSurviveEncodingAndDecoding() throws {
  var random = SplitMix64(state: 20_261_123)
  for _ in 0..<500 {
    let value = randomValue(&random, depth: 0)
    #expect(try decodeOne(MsgPackEncoder.encode(value)) == value)
  }
}
