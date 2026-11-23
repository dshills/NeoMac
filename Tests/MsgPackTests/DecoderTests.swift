import Testing

@testable import MsgPack

/// One value that uses every MessagePack type and several widths of each.
let sampleValue: MsgPackValue = [
  nil, true, false, 0, 127, 128, 255, 256, 65535, 65536, 4_294_967_295, 4_294_967_296,
  -1, -32, -33, -128, -129, -32768, -32769, -2_147_483_648, -2_147_483_649,
  .uint(UInt64.max), .int(Int64.min), 1.5, "", "hello", "héllo wörld ✓",
  .string(String(repeating: "x", count: 40)), .string(String(repeating: "y", count: 300)),
  .binary([1, 2, 3]), .ext(type: 5, data: [9]), .ext(type: -1, data: [1, 2, 3]),
  [], [[1, [2, [3]]]], ["key": "value"], [1: ["nested": nil]],
]

@Test func returnsNothingUntilAValueIsComplete() throws {
  var decoder = StreamDecoder()
  #expect(try decoder.next() == nil)
  decoder.feed([0x92, 0x01])
  #expect(try decoder.next() == nil)
  #expect(decoder.bufferedByteCount == 2)
  decoder.feed([0x02])
  #expect(try decoder.next() == [1, 2])
  #expect(try decoder.next() == nil)
  #expect(decoder.bufferedByteCount == 0)
}

@Test func decodesSeveralValuesFromOneFeed() throws {
  var decoder = StreamDecoder()
  decoder.feed([0x01, 0xa1, 0x61, 0x91, 0xc0, 0x05])
  #expect(try decoder.next() == 1)
  #expect(try decoder.next() == "a")
  #expect(try decoder.next() == [nil])
  #expect(try decoder.next() == 5)
  #expect(try decoder.next() == nil)
}

@Test func decodesAValueSplitInTwoAtEveryByteOffset() throws {
  let bytes = MsgPackEncoder.encode(sampleValue)
  for split in 0...bytes.count {
    var decoder = StreamDecoder()
    decoder.feed(bytes[..<split])
    if split < bytes.count {
      #expect(try decoder.next() == nil, "split at \(split)")
      decoder.feed(bytes[split...])
    }
    #expect(try decoder.next() == sampleValue, "split at \(split)")
    #expect(try decoder.next() == nil)
  }
}

@Test func decodesValuesFedOneByteAtATime() throws {
  let bytes = MsgPackEncoder.encode(sampleValue)
  var decoder = StreamDecoder()
  var decoded: [MsgPackValue] = []
  for (offset, byte) in (bytes + bytes).enumerated() {
    decoder.feed(CollectionOfOne(byte))
    if let value = try decoder.next() {
      decoded.append(value)
      // A value appears exactly when its last byte arrives.
      #expect((offset + 1) % bytes.count == 0)
    }
  }
  #expect(decoded == [sampleValue, sampleValue])
}

@Test func keepsDecodingAcrossManyMessagesLargerThanTheCompactionThreshold() throws {
  // Exercises the buffer being trimmed while a partial value is carried over.
  let message = MsgPackEncoder.encode(.binary([UInt8](repeating: 3, count: 50_000)))
  let stream = Array((0..<8).map { _ in message }.joined())
  var decoder = StreamDecoder()
  var count = 0
  var offset = 0
  while offset < stream.count {
    let end = min(offset + 70_001, stream.count)
    decoder.feed(stream[offset..<end])
    offset = end
    while let value = try decoder.next() {
      #expect(value == .binary([UInt8](repeating: 3, count: 50_000)))
      count += 1
    }
  }
  #expect(count == 8)
}

@Test func rejectsTheReservedTypeByte() {
  var decoder = StreamDecoder()
  decoder.feed([0xc1])
  #expect(throws: MsgPackError.invalid) { try decoder.next() }

  var nested = StreamDecoder()
  nested.feed([0x92, 0x01, 0xc1])
  #expect(throws: MsgPackError.invalid) { try nested.next() }
}

@Test func staysFailedAfterAnError() {
  var decoder = StreamDecoder()
  decoder.feed([0xc1])
  #expect(throws: MsgPackError.invalid) { try decoder.next() }
  decoder.feed([0x01])
  #expect(throws: MsgPackError.invalid) { try decoder.next() }
  #expect(throws: MsgPackError.invalid) { try decoder.nextMessage() }
}

// MARK: - RPC-8 limits

private func nestedArrays(_ levels: Int) -> [UInt8] {
  [UInt8](repeating: 0x91, count: levels - 1) + [0x90]
}

@Test func acceptsSixtyFourLevelsOfNestingAndRejectsSixtyFive() throws {
  var accepted = StreamDecoder()
  accepted.feed(nestedArrays(64))
  #expect(try accepted.next() != nil)

  var rejected = StreamDecoder()
  rejected.feed(nestedArrays(65))
  #expect(throws: MsgPackError.limitExceeded("nesting depth")) { try rejected.next() }

  // Maps count as levels too: 64 arrays around one map is 65 levels.
  var mixed = StreamDecoder()
  mixed.feed([UInt8](repeating: 0x91, count: 64) + [0x80])
  #expect(throws: MsgPackError.limitExceeded("nesting depth")) { try mixed.next() }
}

@Test func theNestingLimitAlsoAppliesToAReaderOverPlainBytes() throws {
  var accepted = MsgPackReader(nestedArrays(64))
  _ = try accepted.readValue()
  var rejected = MsgPackReader(nestedArrays(65))
  #expect(throws: MsgPackError.limitExceeded("nesting depth")) { try rejected.readValue() }
}

@Test func acceptsAStringHeaderOfExactlyTheLimitAndRejectsOneByteMore() throws {
  // 64 MiB is 0x0400_0000. Only the header is fed: the decision is made from the declared
  // length, before any of the body exists.
  var atLimit = StreamDecoder()
  atLimit.feed([0xdb, 0x04, 0x00, 0x00, 0x00])
  #expect(try atLimit.next() == nil)

  for typeByte in [UInt8(0xdb), 0xc6, 0xc9] {  // str32, bin32, ext32
    var overLimit = StreamDecoder()
    overLimit.feed([typeByte, 0x04, 0x00, 0x00, 0x01])
    #expect(throws: MsgPackError.limitExceeded("string size")) { try overLimit.next() }
  }
}

@Test func rejectsAFourGibibyteStringFromItsHeaderAlone() {
  var decoder = StreamDecoder()
  decoder.feed([0xdb, 0xff, 0xff, 0xff, 0xff])
  #expect(throws: MsgPackError.limitExceeded("string size")) { try decoder.next() }
  // Nothing beyond the five header bytes was ever held.
  #expect(decoder.bufferedByteCount == 5)
}

@Test func aLoweredStringLimitAcceptsExactlyThatManyBytes() throws {
  let limits = MsgPackLimits(maxStringBytes: 10)
  #expect(try decodeOne([0xaa] + Array("0123456789".utf8), limits: limits) == "0123456789")

  var decoder = StreamDecoder(limits: limits)
  decoder.feed([0xab] + Array("0123456789A".utf8))
  #expect(throws: MsgPackError.limitExceeded("string size")) { try decoder.next() }
}

@Test func aHugeDeclaredElementCountReservesAtMostTheCap() throws {
  #expect(MsgPackReader.initialCapacity(forCount: 4_294_967_295, limits: .standard) == 4096)
  #expect(MsgPackReader.initialCapacity(forCount: 10, limits: .standard) == 10)

  // array32 declaring 2^32 - 1 elements, with two present.
  let bytes: [UInt8] = [0xdd, 0xff, 0xff, 0xff, 0xff, 0x01, 0x02]
  var decoder = StreamDecoder()
  decoder.feed(bytes)
  #expect(try decoder.next() == nil)

  var reader = MsgPackReader(bytes)
  #expect(throws: MsgPackError.truncated) { try reader.readValue() }

  // map32 declaring 2^32 - 1 entries.
  var mapReader = MsgPackReader([0xdf, 0xff, 0xff, 0xff, 0xff, 0x01, 0x02])
  #expect(throws: MsgPackError.truncated) { try mapReader.readValue() }
}

@Test func rejectsAnIncompleteMessageAtExactlyOneByteOverTheLimit() throws {
  let limit = 100
  var decoder = StreamDecoder(limits: MsgPackLimits(maxMessageBytes: limit))
  // An array of 1000 small integers: it stays incomplete for the whole test.
  let message: [UInt8] = [0xdc, 0x03, 0xe8] + [UInt8](repeating: 0x01, count: 200)
  for (offset, byte) in message.enumerated() {
    decoder.feed(CollectionOfOne(byte))
    let buffered = offset + 1
    if buffered <= limit {
      #expect(try decoder.next() == nil, "at \(buffered) bytes")
    } else {
      #expect(throws: MsgPackError.limitExceeded("message size")) { try decoder.next() }
      #expect(buffered == limit + 1)
      break
    }
  }
}

@Test func acceptsACompleteMessageOfExactlyTheLimitAndRejectsOneByteMore() throws {
  let limits = MsgPackLimits(maxMessageBytes: 100)
  // bin8 with a 98-byte payload is 100 bytes in all.
  let atLimit: [UInt8] = [0xc4, 98] + [UInt8](repeating: 0, count: 98)
  #expect(try decodeOne(atLimit, limits: limits) == .binary([UInt8](repeating: 0, count: 98)))

  var decoder = StreamDecoder(limits: limits)
  decoder.feed([0xc4, 99] + [UInt8](repeating: 0, count: 99))
  #expect(throws: MsgPackError.limitExceeded("message size")) { try decoder.next() }
}

@Test func theMessageLimitAppliesToEachMessageNotToTheStream() throws {
  var decoder = StreamDecoder(limits: MsgPackLimits(maxMessageBytes: 100))
  let message: [UInt8] = [0xc4, 60] + [UInt8](repeating: 0, count: 60)
  for _ in 0..<10 {
    decoder.feed(message)
    #expect(try decoder.next() != nil)
  }
}
