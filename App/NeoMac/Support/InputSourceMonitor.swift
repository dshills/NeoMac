import Carbon.HIToolbox
import Foundation

/// Knows which keyboard layout is in use, and says when that changes. The Automatic
/// setting of an Option key depends on it (SPEC.md KEY-6).
@MainActor
final class InputSourceMonitor {
  /// The current keyboard layout's input source id, such as `com.apple.keylayout.US`.
  private(set) var inputSourceID: String?
  var onChange: (() -> Void)?

  private var observer: (any NSObjectProtocol)?

  init() {
    inputSourceID = UCKeyLayoutTranslator.inputSourceID
    let name = Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String)
    observer = DistributedNotificationCenter.default().addObserver(
      forName: name, object: nil, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self else { return }
        let current = UCKeyLayoutTranslator.inputSourceID
        if current != self.inputSourceID {
          self.inputSourceID = current
          self.onChange?()
        }
      }
    }
  }

  isolated deinit {
    if let observer {
      DistributedNotificationCenter.default().removeObserver(observer)
    }
  }
}
