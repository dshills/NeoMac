/// Appends MessagePack values to a byte buffer, always in the shortest encoding.
public struct MsgPackEncoder {
  public private(set) var bytes: [UInt8] = []

  public init() {}

  /// Encodes one value on its own.
  public static func encode(_ value: MsgPackValue) -> [UInt8] {
    var encoder = MsgPackEncoder()
    encoder.encode(value)
    return encoder.bytes
  }

  public mutating func encodeNil() {
    bytes.append(0xc0)
  }

  public mutating func encodeBool(_ value: Bool) {
    bytes.append(value ? 0xc3 : 0xc2)
  }

  public mutating func encodeInt(_ value: Int64) {
    if value >= 0 {
      encodeUInt(UInt64(value))
    } else if value >= -32 {
      bytes.append(UInt8(bitPattern: Int8(value)))
    } else if value >= Int64(Int8.min) {
      bytes.append(0xd0)
      appendBigEndian(UInt64(bitPattern: value), width: 1)
    } else if value >= Int64(Int16.min) {
      bytes.append(0xd1)
      appendBigEndian(UInt64(bitPattern: value), width: 2)
    } else if value >= Int64(Int32.min) {
      bytes.append(0xd2)
      appendBigEndian(UInt64(bitPattern: value), width: 4)
    } else {
      bytes.append(0xd3)
      appendBigEndian(UInt64(bitPattern: value), width: 8)
    }
  }

  public mutating func encodeUInt(_ value: UInt64) {
    if value <= 0x7f {
      bytes.append(UInt8(value))
    } else if value <= 0xff {
      bytes.append(0xcc)
      appendBigEndian(value, width: 1)
    } else if value <= 0xffff {
      bytes.append(0xcd)
      appendBigEndian(value, width: 2)
    } else if value <= 0xffff_ffff {
      bytes.append(0xce)
      appendBigEndian(value, width: 4)
    } else {
      bytes.append(0xcf)
      appendBigEndian(value, width: 8)
    }
  }

  /// Encodes a float, always as a 64-bit value.
  public mutating func encodeDouble(_ value: Double) {
    bytes.append(0xcb)
    appendBigEndian(value.bitPattern, width: 8)
  }

  public mutating func encodeString(_ value: String) {
    let count = value.utf8.count
    precondition(count <= Int(UInt32.max), "string too long for MessagePack")
    if count <= 31 {
      bytes.append(0xa0 | UInt8(count))
    } else if count <= 0xff {
      bytes.append(0xd9)
      appendBigEndian(UInt64(count), width: 1)
    } else if count <= 0xffff {
      bytes.append(0xda)
      appendBigEndian(UInt64(count), width: 2)
    } else {
      bytes.append(0xdb)
      appendBigEndian(UInt64(count), width: 4)
    }
    bytes.append(contentsOf: value.utf8)
  }

  public mutating func encodeBinary(_ value: [UInt8]) {
    precondition(value.count <= Int(UInt32.max), "binary too long for MessagePack")
    if value.count <= 0xff {
      bytes.append(0xc4)
      appendBigEndian(UInt64(value.count), width: 1)
    } else if value.count <= 0xffff {
      bytes.append(0xc5)
      appendBigEndian(UInt64(value.count), width: 2)
    } else {
      bytes.append(0xc6)
      appendBigEndian(UInt64(value.count), width: 4)
    }
    bytes.append(contentsOf: value)
  }

  /// Starts an array. The caller encodes exactly `count` values after it.
  public mutating func encodeArrayHeader(_ count: Int) {
    precondition(count >= 0 && count <= Int(UInt32.max), "array too long for MessagePack")
    if count <= 15 {
      bytes.append(0x90 | UInt8(count))
    } else if count <= 0xffff {
      bytes.append(0xdc)
      appendBigEndian(UInt64(count), width: 2)
    } else {
      bytes.append(0xdd)
      appendBigEndian(UInt64(count), width: 4)
    }
  }

  /// Starts a map. The caller encodes exactly `count` key-value pairs after it.
  public mutating func encodeMapHeader(_ count: Int) {
    precondition(count >= 0 && count <= Int(UInt32.max), "map too long for MessagePack")
    if count <= 15 {
      bytes.append(0x80 | UInt8(count))
    } else if count <= 0xffff {
      bytes.append(0xde)
      appendBigEndian(UInt64(count), width: 2)
    } else {
      bytes.append(0xdf)
      appendBigEndian(UInt64(count), width: 4)
    }
  }

  public mutating func encodeExt(type: Int8, data: [UInt8]) {
    precondition(data.count <= Int(UInt32.max), "extension too long for MessagePack")
    switch data.count {
    case 1: bytes.append(0xd4)
    case 2: bytes.append(0xd5)
    case 4: bytes.append(0xd6)
    case 8: bytes.append(0xd7)
    case 16: bytes.append(0xd8)
    case ...0xff:
      bytes.append(0xc7)
      appendBigEndian(UInt64(data.count), width: 1)
    case ...0xffff:
      bytes.append(0xc8)
      appendBigEndian(UInt64(data.count), width: 2)
    default:
      bytes.append(0xc9)
      appendBigEndian(UInt64(data.count), width: 4)
    }
    bytes.append(UInt8(bitPattern: type))
    bytes.append(contentsOf: data)
  }

  /// Appends bytes that are already MessagePack, for example a value encoded earlier.
  public mutating func appendEncoded(_ encoded: [UInt8]) {
    bytes.append(contentsOf: encoded)
  }

  public mutating func encode(_ value: MsgPackValue) {
    switch value {
    case .nil: encodeNil()
    case .bool(let value): encodeBool(value)
    case .int(let value): encodeInt(value)
    case .uint(let value): encodeUInt(value)
    case .float(let value): encodeDouble(value)
    case .string(let value): encodeString(value)
    case .binary(let value): encodeBinary(value)
    case .array(let items):
      encodeArrayHeader(items.count)
      for item in items { encode(item) }
    case .map(let map):
      encodeMapHeader(map.count)
      for (key, value) in map {
        encode(key)
        encode(value)
      }
    case .ext(let type, let data): encodeExt(type: type, data: data)
    }
  }

  /// Appends the low `width` bytes of `value`, most significant first.
  private mutating func appendBigEndian(_ value: UInt64, width: Int) {
    for shift in stride(from: (width - 1) * 8, through: 0, by: -8) {
      bytes.append(UInt8(truncatingIfNeeded: value >> UInt64(shift)))
    }
  }
}
