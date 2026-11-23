/// One MessagePack value.
///
/// The decoder produces `.int` for every integer that fits in `Int64` and `.uint` only for
/// values above `Int64.max`, so a number has one representation after decoding.
public enum MsgPackValue: Sendable, Hashable {
  case `nil`
  case bool(Bool)
  case int(Int64)
  case uint(UInt64)
  case float(Double)
  case string(String)
  case binary([UInt8])
  case array([MsgPackValue])
  case map([MsgPackValue: MsgPackValue])
  case ext(type: Int8, data: [UInt8])
}

extension MsgPackValue {
  public var isNil: Bool {
    if case .nil = self { return true }
    return false
  }

  public var boolValue: Bool? {
    if case .bool(let value) = self { return value }
    return nil
  }

  /// The value as an `Int`, when it is an integer that fits.
  public var intValue: Int? {
    switch self {
    case .int(let value): return Int(exactly: value)
    case .uint(let value): return Int(exactly: value)
    default: return nil
    }
  }

  /// The value as a `Double`, when it is a float or an integer.
  public var doubleValue: Double? {
    switch self {
    case .float(let value): return value
    case .int(let value): return Double(value)
    case .uint(let value): return Double(value)
    default: return nil
    }
  }

  public var stringValue: String? {
    if case .string(let value) = self { return value }
    return nil
  }

  public var arrayValue: [MsgPackValue]? {
    if case .array(let value) = self { return value }
    return nil
  }

  public var mapValue: [MsgPackValue: MsgPackValue]? {
    if case .map(let value) = self { return value }
    return nil
  }

  /// The value stored under a string key, when this is a map that has it.
  public subscript(key: String) -> MsgPackValue? {
    mapValue?[.string(key)]
  }

  /// The element at `index`, when this is an array that long.
  public subscript(index: Int) -> MsgPackValue? {
    guard let items = arrayValue, items.indices.contains(index) else { return nil }
    return items[index]
  }
}

extension MsgPackValue: ExpressibleByNilLiteral, ExpressibleByBooleanLiteral,
  ExpressibleByIntegerLiteral, ExpressibleByFloatLiteral, ExpressibleByStringLiteral,
  ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral
{
  public init(nilLiteral: ()) { self = .nil }
  public init(booleanLiteral value: Bool) { self = .bool(value) }
  public init(integerLiteral value: Int64) { self = .int(value) }
  public init(floatLiteral value: Double) { self = .float(value) }
  public init(stringLiteral value: String) { self = .string(value) }
  public init(arrayLiteral elements: MsgPackValue...) { self = .array(elements) }
  public init(dictionaryLiteral elements: (MsgPackValue, MsgPackValue)...) {
    var map: [MsgPackValue: MsgPackValue] = [:]
    for (key, value) in elements { map[key] = value }
    self = .map(map)
  }
}

extension MsgPackValue: CustomStringConvertible {
  public var description: String {
    switch self {
    case .nil: return "nil"
    case .bool(let value): return String(value)
    case .int(let value): return String(value)
    case .uint(let value): return String(value)
    case .float(let value): return String(value)
    case .string(let value): return "\"\(value)\""
    case .binary(let value): return "<\(value.count) bytes>"
    case .array(let items): return "[" + items.map(\.description).joined(separator: ", ") + "]"
    case .map(let map):
      let pairs = map.map { "\($0.key): \($0.value)" }.sorted()
      return "{" + pairs.joined(separator: ", ") + "}"
    case .ext(let type, let data): return "<ext \(type), \(data.count) bytes>"
    }
  }
}
