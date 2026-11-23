/// What the bytes at one position say about the value that starts there.
enum Header {
  /// A value with no length field: `size` bytes in all, type byte included.
  case scalar(size: Int)
  /// A string, binary or extension: `headerSize` bytes, then `payloadSize` bytes.
  case bytes(headerSize: Int, payloadSize: Int)
  /// An array or map: `headerSize` bytes, then `itemCount` values (a map counts two per entry).
  case container(headerSize: Int, itemCount: UInt64)
}

/// Reads `count` bytes at `index` as a big-endian unsigned integer.
@inline(__always)
func bigEndian(_ bytes: [UInt8], at index: Int, count: Int) -> UInt64 {
  var value: UInt64 = 0
  for offset in 0..<count {
    value = (value << 8) | UInt64(bytes[index + offset])
  }
  return value
}

/// Parses the header of the value at `index`. Returns nil when the type byte or its length
/// field is not all present before `end`.
func parseHeader(_ bytes: [UInt8], at index: Int, end: Int) throws -> Header? {
  guard index < end else { return nil }
  let type = bytes[index]

  func bytesHeader(lengthWidth: Int, extra: Int = 0) -> Header? {
    guard index + 1 + lengthWidth <= end else { return nil }
    let length = bigEndian(bytes, at: index + 1, count: lengthWidth)
    return .bytes(headerSize: 1 + lengthWidth + extra, payloadSize: Int(length))
  }
  func containerHeader(lengthWidth: Int, itemsPerEntry: UInt64) -> Header? {
    guard index + 1 + lengthWidth <= end else { return nil }
    let length = bigEndian(bytes, at: index + 1, count: lengthWidth)
    return .container(headerSize: 1 + lengthWidth, itemCount: length * itemsPerEntry)
  }

  switch type {
  case 0x00...0x7f, 0xe0...0xff, 0xc0, 0xc2, 0xc3: return .scalar(size: 1)
  case 0x80...0x8f: return .container(headerSize: 1, itemCount: UInt64(type & 0x0f) * 2)
  case 0x90...0x9f: return .container(headerSize: 1, itemCount: UInt64(type & 0x0f))
  case 0xa0...0xbf: return .bytes(headerSize: 1, payloadSize: Int(type & 0x1f))
  case 0xc4, 0xd9: return bytesHeader(lengthWidth: 1)
  case 0xc5, 0xda: return bytesHeader(lengthWidth: 2)
  case 0xc6, 0xdb: return bytesHeader(lengthWidth: 4)
  case 0xc7: return bytesHeader(lengthWidth: 1, extra: 1)
  case 0xc8: return bytesHeader(lengthWidth: 2, extra: 1)
  case 0xc9: return bytesHeader(lengthWidth: 4, extra: 1)
  case 0xcc, 0xd0: return .scalar(size: 2)
  case 0xcd, 0xd1: return .scalar(size: 3)
  case 0xca, 0xce, 0xd2: return .scalar(size: 5)
  case 0xcb, 0xcf, 0xd3: return .scalar(size: 9)
  case 0xd4: return .bytes(headerSize: 2, payloadSize: 1)
  case 0xd5: return .bytes(headerSize: 2, payloadSize: 2)
  case 0xd6: return .bytes(headerSize: 2, payloadSize: 4)
  case 0xd7: return .bytes(headerSize: 2, payloadSize: 8)
  case 0xd8: return .bytes(headerSize: 2, payloadSize: 16)
  case 0xdc: return containerHeader(lengthWidth: 2, itemsPerEntry: 1)
  case 0xdd: return containerHeader(lengthWidth: 4, itemsPerEntry: 1)
  case 0xde: return containerHeader(lengthWidth: 2, itemsPerEntry: 2)
  case 0xdf: return containerHeader(lengthWidth: 4, itemsPerEntry: 2)
  default: throw MsgPackError.invalid  // 0xc1, the one reserved type byte
  }
}

/// A cursor over MessagePack bytes. It reads one value at a time without building a
/// `MsgPackValue` tree, which is how redraw batches are decoded.
///
/// A reader from `StreamDecoder.nextMessage()` covers exactly one complete, structurally
/// valid top-level value. A reader made from a byte array checks bounds as it goes and
/// throws `MsgPackError.truncated` when the bytes end early.
public struct MsgPackReader {
  /// The type of a value, as far as its first byte tells.
  public enum Kind: Sendable, Equatable {
    case `nil`, bool, integer, float, string, binary, array, map, ext
  }

  let bytes: [UInt8]
  var index: Int
  let end: Int
  let limits: MsgPackLimits

  public init(_ bytes: [UInt8], limits: MsgPackLimits = .standard) {
    self.init(bytes: bytes, range: 0..<bytes.count, limits: limits)
  }

  init(bytes: [UInt8], range: Range<Int>, limits: MsgPackLimits) {
    self.bytes = bytes
    self.index = range.lowerBound
    self.end = range.upperBound
    self.limits = limits
  }

  /// True when every byte has been read.
  public var isAtEnd: Bool { index >= end }

  /// The kind of the next value, without reading it.
  public func peekKind() throws -> Kind {
    guard index < end else { throw MsgPackError.truncated }
    switch bytes[index] {
    case 0xc0: return .nil
    case 0xc2, 0xc3: return .bool
    case 0x00...0x7f, 0xe0...0xff, 0xcc...0xcf, 0xd0...0xd3: return .integer
    case 0xca, 0xcb: return .float
    case 0xa0...0xbf, 0xd9...0xdb: return .string
    case 0xc4...0xc6: return .binary
    case 0x90...0x9f, 0xdc, 0xdd: return .array
    case 0x80...0x8f, 0xde, 0xdf: return .map
    case 0xc7...0xc9, 0xd4...0xd8: return .ext
    default: throw MsgPackError.invalid
    }
  }

  public mutating func readNil() throws {
    guard index < end else { throw MsgPackError.truncated }
    guard bytes[index] == 0xc0 else { throw MsgPackError.unexpectedType(expected: "nil") }
    index += 1
  }

  public mutating func readBool() throws -> Bool {
    guard index < end else { throw MsgPackError.truncated }
    switch bytes[index] {
    case 0xc2:
      index += 1
      return false
    case 0xc3:
      index += 1
      return true
    default: throw MsgPackError.unexpectedType(expected: "boolean")
    }
  }

  /// Reads an integer of any width. Throws when the value does not fit in `Int`.
  public mutating func readInt() throws -> Int {
    switch try readInteger() {
    case .int(let value): return Int(value)
    default: throw MsgPackError.unexpectedType(expected: "integer that fits in 64 signed bits")
    }
  }

  /// Reads a float, or an integer converted to a float.
  public mutating func readDouble() throws -> Double {
    guard index < end else { throw MsgPackError.truncated }
    switch bytes[index] {
    case 0xca: return Double(Float(bitPattern: UInt32(try fixedWidth(4))))
    case 0xcb: return Double(bitPattern: try fixedWidth(8))
    default:
      guard let value = try readInteger().doubleValue else {
        throw MsgPackError.unexpectedType(expected: "number")
      }
      return value
    }
  }

  /// Reads a string. Bytes that are not valid UTF-8 are replaced with U+FFFD rather than
  /// rejected: Neovim strings are byte strings and can legitimately hold other encodings
  /// (a file name, for example). Use `readBinary()` when the exact bytes matter.
  public mutating func readString() throws -> String {
    guard try peekKind() == .string else { throw MsgPackError.unexpectedType(expected: "string") }
    let payload = try payloadRange()
    return String(decoding: bytes[payload], as: UTF8.self)
  }

  /// Reads the raw bytes of a binary value or of a string.
  public mutating func readBinary() throws -> [UInt8] {
    let kind = try peekKind()
    guard kind == .binary || kind == .string else {
      throw MsgPackError.unexpectedType(expected: "binary")
    }
    return Array(bytes[try payloadRange()])
  }

  /// Reads an array header and returns the number of elements that follow.
  public mutating func readArrayHeader() throws -> Int {
    guard try peekKind() == .array else { throw MsgPackError.unexpectedType(expected: "array") }
    return try containerCount()
  }

  /// Reads a map header and returns the number of key-value pairs that follow.
  public mutating func readMapHeader() throws -> Int {
    guard try peekKind() == .map else { throw MsgPackError.unexpectedType(expected: "map") }
    return try containerCount() / 2
  }

  /// Skips one value of any type, including everything nested in it.
  public mutating func skipValue() throws {
    var remaining: UInt64 = 1
    while remaining > 0 {
      guard let header = try parseHeader(bytes, at: index, end: end) else {
        throw MsgPackError.truncated
      }
      remaining -= 1
      switch header {
      case .scalar(let size):
        try advance(size)
      case .bytes(let headerSize, let payloadSize):
        guard payloadSize <= limits.maxStringBytes else {
          throw MsgPackError.limitExceeded(MsgPackLimitName.stringSize)
        }
        try advance(headerSize + payloadSize)
      case .container(let headerSize, let itemCount):
        try advance(headerSize)
        let (sum, overflow) = remaining.addingReportingOverflow(itemCount)
        guard !overflow else { throw MsgPackError.invalid }
        remaining = sum
      }
    }
  }

  /// Reads one value of any type as a tree.
  public mutating func readValue() throws -> MsgPackValue {
    try readValue(depth: 0)
  }

  /// The number of elements to reserve for a container that declares `count` of them.
  static func initialCapacity(forCount count: Int, limits: MsgPackLimits) -> Int {
    min(count, limits.maxPreallocatedElements)
  }

  private mutating func readValue(depth: Int) throws -> MsgPackValue {
    switch try peekKind() {
    case .nil:
      index += 1
      return .nil
    case .bool: return .bool(try readBool())
    case .integer: return try readInteger()
    case .float: return .float(try readDouble())
    case .string: return .string(try readString())
    case .binary: return .binary(try readBinary())
    case .ext:
      let payload = try payloadRange()
      // The extension type is the last header byte, just before the payload.
      let type = Int8(bitPattern: bytes[payload.lowerBound - 1])
      return .ext(type: type, data: Array(bytes[payload]))
    case .array:
      let count = try readArrayHeader()
      guard depth < limits.maxNestingDepth else {
        throw MsgPackError.limitExceeded(MsgPackLimitName.nestingDepth)
      }
      var items: [MsgPackValue] = []
      items.reserveCapacity(Self.initialCapacity(forCount: count, limits: limits))
      for _ in 0..<count {
        items.append(try readValue(depth: depth + 1))
      }
      return .array(items)
    case .map:
      let count = try readMapHeader()
      guard depth < limits.maxNestingDepth else {
        throw MsgPackError.limitExceeded(MsgPackLimitName.nestingDepth)
      }
      var map: [MsgPackValue: MsgPackValue] = [:]
      map.reserveCapacity(Self.initialCapacity(forCount: count, limits: limits))
      for _ in 0..<count {
        let key = try readValue(depth: depth + 1)
        // Assignment, not uniqueKeysWithValues: a repeated key must not trap.
        map[key] = try readValue(depth: depth + 1)
      }
      return .map(map)
    }
  }

  private mutating func readInteger() throws -> MsgPackValue {
    guard index < end else { throw MsgPackError.truncated }
    let type = bytes[index]
    switch type {
    case 0x00...0x7f:
      index += 1
      return .int(Int64(type))
    case 0xe0...0xff:
      index += 1
      return .int(Int64(Int8(bitPattern: type)))
    case 0xcc: return .int(Int64(try fixedWidth(1)))
    case 0xcd: return .int(Int64(try fixedWidth(2)))
    case 0xce: return .int(Int64(try fixedWidth(4)))
    case 0xcf:
      let value = try fixedWidth(8)
      if let signed = Int64(exactly: value) { return .int(signed) }
      return .uint(value)
    case 0xd0: return .int(Int64(Int8(truncatingIfNeeded: try fixedWidth(1))))
    case 0xd1: return .int(Int64(Int16(truncatingIfNeeded: try fixedWidth(2))))
    case 0xd2: return .int(Int64(Int32(truncatingIfNeeded: try fixedWidth(4))))
    case 0xd3: return .int(Int64(bitPattern: try fixedWidth(8)))
    default: throw MsgPackError.unexpectedType(expected: "integer")
    }
  }

  /// Reads the `width` bytes after the type byte at `index` and moves past them.
  private mutating func fixedWidth(_ width: Int) throws -> UInt64 {
    guard index + 1 + width <= end else { throw MsgPackError.truncated }
    let value = bigEndian(bytes, at: index + 1, count: width)
    index += 1 + width
    return value
  }

  /// Moves past a string, binary or extension and returns where its payload is.
  private mutating func payloadRange() throws -> Range<Int> {
    guard
      case .bytes(let headerSize, let payloadSize)? = try parseHeader(bytes, at: index, end: end)
    else { throw MsgPackError.truncated }
    guard payloadSize <= limits.maxStringBytes else {
      throw MsgPackError.limitExceeded(MsgPackLimitName.stringSize)
    }
    let start = index + headerSize
    guard start + payloadSize <= end else { throw MsgPackError.truncated }
    index = start + payloadSize
    return start..<(start + payloadSize)
  }

  /// Moves past an array or map header and returns the number of values that follow it.
  private mutating func containerCount() throws -> Int {
    guard
      case .container(let headerSize, let itemCount)? = try parseHeader(bytes, at: index, end: end)
    else { throw MsgPackError.truncated }
    index += headerSize
    return Int(itemCount)
  }

  private mutating func advance(_ count: Int) throws {
    guard index + count <= end else { throw MsgPackError.truncated }
    index += count
  }
}
