import Carbon.HIToolbox
import Foundation
import KeyInput

/// Asks the current keyboard layout what a key produces, with `UCKeyTranslate`.
/// Call it on the main thread: the text input source functions require it.
struct UCKeyLayoutTranslator: LayoutTranslator {
  func character(keyCode: UInt16, shift: Bool, capsLock: Bool, option: Bool) -> String? {
    guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
      let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData)
    else { return nil }
    let layoutData = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue() as Data

    // The modifier state UCKeyTranslate takes is the Carbon modifier bits shifted down.
    var modifiers: UInt32 = 0
    if shift { modifiers |= UInt32(shiftKey >> 8) & 0xff }
    if capsLock { modifiers |= UInt32(alphaLock >> 8) & 0xff }
    if option { modifiers |= UInt32(optionKey >> 8) & 0xff }

    var deadKeyState: UInt32 = 0
    var length = 0
    var characters = [UniChar](repeating: 0, count: 8)
    let status = layoutData.withUnsafeBytes { bytes -> OSStatus in
      guard let layout = bytes.bindMemory(to: UCKeyboardLayout.self).baseAddress else {
        return OSStatus(paramErr)
      }
      // No dead keys: a dead key gives its own character at once instead of waiting
      // for the key that would follow it (SPEC.md KEY-3).
      return UCKeyTranslate(
        layout, keyCode, UInt16(kUCKeyActionDown), modifiers, UInt32(LMGetKbdType()),
        OptionBits(kUCKeyTranslateNoDeadKeysMask), &deadKeyState, characters.count, &length,
        &characters)
    }
    guard status == noErr, length > 0 else { return nil }
    return String(utf16CodeUnits: characters, count: length)
  }

  /// The id of the current keyboard layout, such as `com.apple.keylayout.US` (KEY-6).
  static var inputSourceID: String? {
    guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
      let property = TISGetInputSourceProperty(source, kTISPropertyInputSourceID)
    else { return nil }
    return Unmanaged<CFString>.fromOpaque(property).takeUnretainedValue() as String
  }
}
