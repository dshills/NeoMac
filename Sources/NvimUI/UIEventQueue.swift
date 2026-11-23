import Foundation
import MsgPack
import NvimRPC

/// A UI option NeoMac acts on (SPEC.md GRID-12). Other options are ignored.
public enum UIOption: Sendable, Equatable {
  case guifont(String)
  case linespace(Int)
}

/// Something that happened once and must not be lost, unlike a frame, which a later frame
/// may replace (plan decision A3b).
public enum UIEvent: Sendable, Equatable {
  case titleChanged(String)
  case bell
  case optionChanged(UIOption)
  case mouseEnabledChanged(Bool)
  case modeChanged(name: String, index: Int)
  /// The user ran `:restart`. The new server listens at `address`.
  case restart(address: String)
  /// The user ran `:connect`. The UI is to attach to the server at `address`.
  case connect(address: String)
  /// The current buffer of the current window, reported by NeoMac's own autocommands
  /// through a `neomac_buf` notification (SPEC.md WIN-6).
  case bufferInfo(BufferInfo)
  case channelClosed(CloseReason)
}

/// What a `neomac_buf` notification says about the current buffer.
public struct BufferInfo: Sendable, Equatable {
  /// The buffer's file name exactly as Neovim holds it: bytes, not necessarily UTF-8.
  /// Empty for a buffer with no name.
  public var nameBytes: [UInt8]
  public var isModified: Bool
  /// The `buftype` option: empty for a normal file buffer.
  public var buftype: String
  /// When the Neovim event happened: seconds since 1970 by the server's clock. Zero when
  /// the report does not say.
  public var eventTime: Double

  public init(nameBytes: [UInt8], isModified: Bool, buftype: String, eventTime: Double = 0) {
    self.nameBytes = nameBytes
    self.isModified = isModified
    self.buftype = buftype
    self.eventTime = eventTime
  }

  /// Whether the buffer is a file that the window should represent: it has a name and is
  /// an ordinary buffer (SPEC.md WIN-6).
  public var representsFile: Bool { !nameBytes.isEmpty && buftype.isEmpty }

  public var name: String { String(decoding: nameBytes, as: UTF8.self) }

  /// Reads the notification's parameters: `[{name = ..., modified = ..., buftype = ...}]`.
  init(reading reader: inout MsgPackReader) throws {
    guard try reader.readArrayHeader() >= 1 else { throw MsgPackError.invalid }
    self.init(nameBytes: [], isModified: false, buftype: "")
    for _ in 0..<(try reader.readMapHeader()) {
      switch try reader.readString() {
      case "name": nameBytes = try reader.readBinary()
      case "modified": isModified = try reader.readBool()
      case "buftype": buftype = try reader.readString()
      case "time": eventTime = try reader.readDouble()
      default: try reader.skipValue()
      }
    }
  }
}

/// An event together with the session generation it came from (plan decision A3e).
public struct QueuedUIEvent: Sendable, Equatable {
  public var generation: Int
  public var event: UIEvent

  public init(generation: Int, event: UIEvent) {
    self.generation = generation
    self.event = event
  }
}

/// The ordered, lossless channel from the reader thread to the main thread.
///
/// It holds at most `capacity` undrained events. When it is full the appending thread
/// waits, which stops the reader thread reading, which pushes back through the connection
/// to the server: nothing is dropped and memory stays bounded while the consumer is stalled
/// (plan decision A3c).
public final class UIEventQueue: @unchecked Sendable {
  public let capacity: Int

  private let condition = NSCondition()
  private var items: [QueuedUIEvent] = []
  private var isShutDown = false

  public init(capacity: Int = 4096) {
    // A queue that can hold nothing could never accept an event.
    self.capacity = max(1, capacity)
  }

  /// Adds an event, waiting while the queue is full. `aboutToWait` is called, outside the
  /// lock, before each wait, so the caller can make sure the consumer has been told there
  /// is something to drain. Returns false if the queue was shut down and the event dropped.
  @discardableResult
  public func append(_ event: QueuedUIEvent, aboutToWait: () -> Void = {}) -> Bool {
    condition.lock()
    while items.count >= capacity && !isShutDown {
      condition.unlock()
      aboutToWait()
      condition.lock()
      if items.count >= capacity && !isShutDown {
        condition.wait()
      }
    }
    defer { condition.unlock() }
    guard !isShutDown else { return false }
    items.append(event)
    return true
  }

  /// Removes and returns every queued event, oldest first.
  public func drain() -> [QueuedUIEvent] {
    condition.lock()
    defer { condition.unlock() }
    let drained = items
    items.removeAll(keepingCapacity: true)
    condition.broadcast()
    return drained
  }

  public var count: Int {
    condition.lock()
    defer { condition.unlock() }
    return items.count
  }

  /// Releases any thread waiting in `append` and drops events appended from now on. For a
  /// consumer that is going away and will not drain again.
  public func shutDown() {
    condition.lock()
    isShutDown = true
    condition.broadcast()
    condition.unlock()
  }
}
