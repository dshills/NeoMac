import Testing

@testable import MsgPack

@Test func walksARedrawShapedMessageWithoutBuildingATree() throws {
  let message: MsgPackValue = [
    2, "redraw",
    [
      ["grid_line", [1, 3, 0, [["a", 7], ["b"], ["", 0, 4]]]],
      ["unknown_event", [1, ["deep": [1, 2, 3]], "x"]],
      ["flush", []],
    ],
  ]
  var decoder = StreamDecoder()
  decoder.feed(MsgPackEncoder.encode(message))
  var reader = try #require(try decoder.nextMessage())

  #expect(try reader.readArrayHeader() == 3)
  #expect(try reader.readInt() == 2)
  #expect(try reader.readString() == "redraw")
  #expect(try reader.readArrayHeader() == 3)

  // grid_line
  #expect(try reader.readArrayHeader() == 2)
  #expect(try reader.readString() == "grid_line")
  #expect(try reader.readArrayHeader() == 4)
  #expect(try reader.readInt() == 1)
  #expect(try reader.readInt() == 3)
  #expect(try reader.readInt() == 0)
  #expect(try reader.readArrayHeader() == 3)
  #expect(try reader.readArrayHeader() == 2)
  #expect(try reader.readString() == "a")
  #expect(try reader.readInt() == 7)
  #expect(try reader.readArrayHeader() == 1)
  #expect(try reader.readString() == "b")
  try reader.skipValue()  // ["", 0, 4]

  // An event this code does not know: skipped whole, nested values included.
  #expect(try reader.readArrayHeader() == 2)
  #expect(try reader.readString() == "unknown_event")
  try reader.skipValue()

  #expect(try reader.readArrayHeader() == 2)
  #expect(try reader.readString() == "flush")
  #expect(try reader.readArrayHeader() == 0)
  #expect(reader.isAtEnd)
}

@Test func peeksTheKindOfEachType() throws {
  let cases: [(MsgPackValue, MsgPackReader.Kind)] = [
    (nil, .nil), (true, .bool), (5, .integer), (-5, .integer), (.uint(UInt64.max), .integer),
    (1.5, .float), ("s", .string), (.binary([1]), .binary), ([1], .array), ([1: 2], .map),
    (.ext(type: 1, data: [1]), .ext),
  ]
  for (value, kind) in cases {
    let reader = MsgPackReader(MsgPackEncoder.encode(value))
    #expect(try reader.peekKind() == kind)
  }
}

@Test func readsScalarsWithTypedCalls() throws {
  var encoder = MsgPackEncoder()
  encoder.encodeNil()
  encoder.encodeBool(true)
  encoder.encodeBool(false)
  encoder.encodeInt(-70000)
  encoder.encodeDouble(2.25)
  encoder.appendEncoded([0xca, 0x3f, 0xc0, 0x00, 0x00])  // float32 1.5
  encoder.encodeInt(3)
  encoder.encodeMapHeader(2)
  var reader = MsgPackReader(encoder.bytes)
  try reader.readNil()
  #expect(try reader.readBool() == true)
  #expect(try reader.readBool() == false)
  #expect(try reader.readInt() == -70000)
  #expect(try reader.readDouble() == 2.25)
  #expect(try reader.readDouble() == 1.5)
  #expect(try reader.readDouble() == 3.0)  // an integer where a number is expected
  #expect(try reader.readMapHeader() == 2)
  #expect(reader.isAtEnd)
}

@Test func readBinaryReturnsTheExactBytesOfAStringToo() throws {
  var reader = MsgPackReader([0xa2, 0xff, 0x41, 0xc4, 0x02, 0x00, 0x01])
  #expect(try reader.readBinary() == [0xff, 0x41])
  #expect(try reader.readBinary() == [0x00, 0x01])
}

@Test func typedReadsRejectOtherTypesWithoutMovingOn() throws {
  var reader = MsgPackReader(MsgPackEncoder.encode("text"))
  #expect(throws: MsgPackError.unexpectedType(expected: "integer")) { try reader.readInt() }
  #expect(throws: MsgPackError.unexpectedType(expected: "array")) {
    try reader.readArrayHeader()
  }
  #expect(throws: MsgPackError.unexpectedType(expected: "map")) { try reader.readMapHeader() }
  #expect(throws: MsgPackError.unexpectedType(expected: "boolean")) { try reader.readBool() }
  #expect(throws: MsgPackError.unexpectedType(expected: "nil")) { try reader.readNil() }
  // The value is still there to be read as what it is.
  #expect(try reader.readString() == "text")

  var number = MsgPackReader(MsgPackEncoder.encode(5))
  #expect(throws: MsgPackError.unexpectedType(expected: "string")) { try number.readString() }
  #expect(throws: MsgPackError.unexpectedType(expected: "binary")) { try number.readBinary() }
}

@Test func readIntRejectsAnIntegerTooLargeForSixtyFourSignedBits() {
  var reader = MsgPackReader(MsgPackEncoder.encode(.uint(UInt64.max)))
  #expect(throws: MsgPackError.self) { try reader.readInt() }
}

@Test func aReaderOverTruncatedBytesReportsTruncation() {
  let whole = MsgPackEncoder.encode(sampleValue)
  for length in 0..<whole.count {
    var reader = MsgPackReader(Array(whole[..<length]))
    #expect(throws: MsgPackError.truncated) { try reader.readValue() }
    var skipper = MsgPackReader(Array(whole[..<length]))
    #expect(throws: MsgPackError.truncated) { try skipper.skipValue() }
  }
}

@Test func skipValueStopsExactlyAfterOneValue() throws {
  var encoder = MsgPackEncoder()
  encoder.encode(sampleValue)
  encoder.encodeInt(99)
  var reader = MsgPackReader(encoder.bytes)
  try reader.skipValue()
  #expect(try reader.readInt() == 99)
  #expect(reader.isAtEnd)
}

@Test func accessorsReturnNilForOtherTypes() {
  let map: MsgPackValue = ["name": "nvim", "level": 14, "ratio": 0.5, "flags": [true, nil]]
  #expect(map["name"]?.stringValue == "nvim")
  #expect(map["level"]?.intValue == 14)
  #expect(map["level"]?.doubleValue == 14.0)
  #expect(map["ratio"]?.doubleValue == 0.5)
  #expect(map["flags"]?[0]?.boolValue == true)
  #expect(map["flags"]?[1]?.isNil == true)
  #expect(map["flags"]?[2] == nil)
  #expect(map["missing"] == nil)
  #expect(map["name"]?.intValue == nil)
  #expect(map.arrayValue == nil)
  #expect(MsgPackValue.uint(UInt64.max).intValue == nil)
  #expect(MsgPackValue.int(5).stringValue == nil)
  #expect(map["flags"]?.mapValue == nil)
}
