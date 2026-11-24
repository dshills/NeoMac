import Foundation
import Testing

@testable import CLIProtocol

// SPEC.md CLI-10, CLI-12.

@Test func aFrameIsItsLengthInFourBigEndianBytesThenThePayload() {
  #expect(CLIFrame.encode(Data("hi".utf8)) == Data([0, 0, 0, 2, 0x68, 0x69]))
  #expect(CLIFrame.encode(Data()) == Data([0, 0, 0, 0]))
  let large = CLIFrame.encode(Data(count: 0x0102_03))
  #expect(large.prefix(4) == Data([0, 1, 2, 3]))
  #expect(large.count == 0x0102_03 + 4)
}

@Test func framesAreReadHoweverTheBytesArrive() throws {
  let first = Data("{\"a\":1}".utf8)
  let second = Data("second".utf8)
  let stream = CLIFrame.encode(first) + CLIFrame.encode(second)

  // All at once.
  var whole = CLIFrameReader()
  whole.feed(stream)
  #expect(try whole.next() == first)
  #expect(try whole.next() == second)
  #expect(try whole.next() == nil)
  #expect(!whole.hasPartialFrame)

  // One byte at a time.
  var slow = CLIFrameReader()
  var frames: [Data] = []
  for byte in stream {
    slow.feed(Data([byte]))
    while let frame = try slow.next() { frames.append(frame) }
  }
  #expect(frames == [first, second])
}

@Test func aTruncatedFrameIsNotAFrame() throws {
  var reader = CLIFrameReader()
  #expect(!reader.hasPartialFrame)
  reader.feed(Data([0, 0]))
  #expect(try reader.next() == nil)
  #expect(reader.hasPartialFrame)
  reader.feed(Data([0, 5, 1, 2, 3]))
  #expect(try reader.next() == nil)
  #expect(reader.hasPartialFrame)
  reader.feed(Data([4, 5]))
  #expect(try reader.next() == Data([1, 2, 3, 4, 5]))
}

@Test func theLargestFrameIsAcceptedAndOneByteMoreIsNot() throws {
  #expect(CLIFrame.maxLength == 16_777_216)
  var atLimit = CLIFrameReader()
  atLimit.feed(Data([1, 0, 0, 0]))
  #expect(try atLimit.next() == nil)  // waiting for the payload, not refused

  var over = CLIFrameReader()
  over.feed(Data([1, 0, 0, 1]))
  #expect(throws: CLIFrameReader.Failure.tooLong(length: 16_777_217)) { try over.next() }

  var huge = CLIFrameReader()
  huge.feed(Data([0xFF, 0xFF, 0xFF, 0xFF, 1, 2, 3]))
  #expect(throws: CLIFrameReader.Failure.tooLong(length: 4_294_967_295)) { try huge.next() }
}
