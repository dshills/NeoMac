import AppKit
import NeoMacCore
import NeoMacRender
import NvimUI

/// Decides how the cursor is drawn from moment to moment: blinking with the current mode's
/// timings, and hollow while the window is not the key window (SPEC.md REND-10, REND-11).
/// Hiding the cursor while Neovim is busy is done by the renderer, from the snapshot.
@MainActor
final class CursorController {
  /// Called whenever the way the cursor should be drawn changes.
  var onChange: ((CursorDisplay) -> Void)?

  private var blink = CursorBlink(
    waitMilliseconds: 0, onMilliseconds: 0, offMilliseconds: 0, now: 0)
  private var timings = (wait: 0, on: 0, off: 0)
  private var timer: Timer?
  private var display = CursorDisplay.solid

  var isKeyWindow = true {
    didSet {
      if isKeyWindow != oldValue {
        // Becoming key starts the blink afresh; resigning stops it.
        blink.restart(now: CACurrentMediaTime())
        update()
      }
    }
  }

  /// Takes the blink timings of the current mode. A change starts the blink again.
  func setMode(_ mode: ModeInfo?) {
    let new = (mode?.blinkWait ?? 0, mode?.blinkOn ?? 0, mode?.blinkOff ?? 0)
    guard new != timings else { return }
    timings = new
    blink = CursorBlink(
      waitMilliseconds: new.0, onMilliseconds: new.1, offMilliseconds: new.2,
      now: CACurrentMediaTime())
    update()
  }

  /// The cursor moved or a key was sent: blinking starts again from its wait phase.
  func restartBlink() {
    guard blink.isBlinking else { return }
    blink.restart(now: CACurrentMediaTime())
    update()
  }

  func stop() {
    timer?.invalidate()
    timer = nil
  }

  private func update() {
    timer?.invalidate()
    timer = nil
    let now = CACurrentMediaTime()
    let new: CursorDisplay
    if !isKeyWindow {
      new = .outline
    } else {
      new = blink.isOn(at: now) ? .solid : .hidden
      if let next = blink.nextChange(after: now) {
        let timer = Timer(timeInterval: max(0.001, next - now), repeats: false) { [weak self] _ in
          MainActor.assumeIsolated { self?.update() }
        }
        // Common modes, so the cursor keeps blinking while a menu is open or the window
        // is being resized.
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
      }
    }
    if new != display {
      display = new
      onChange?(new)
    }
  }
}
