// A small window with something moving in it at every refresh, so that the window
// server is composing a frame for each one. Run it beside a measurement run to see what
// a way of drawing does on a screen that is not still (docs/perf-results.md): the
// "display sync off" experiment looked good on a still screen and fell apart on this.
//
// Usage:
//   swiftc -O -o /tmp/moving-window scripts/perf/moving-window.swift
//   /tmp/moving-window &          # then: make perf-run; kill %1
import AppKit
import QuartzCore

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let window = NSWindow(
  contentRect: NSRect(x: 40, y: 40, width: 420, height: 260), styleMask: [.titled],
  backing: .buffered, defer: false)
window.title = "moving"
let view = NSView(frame: NSRect(x: 0, y: 0, width: 420, height: 260))
view.wantsLayer = true
view.layer?.backgroundColor = NSColor.black.cgColor
let dot = CALayer()
dot.frame = CGRect(x: 0, y: 100, width: 60, height: 60)
dot.backgroundColor = NSColor.systemOrange.cgColor
view.layer?.addSublayer(dot)
let move = CABasicAnimation(keyPath: "position.x")
move.fromValue = 30
move.toValue = 390
move.duration = 1.3
move.autoreverses = true
move.repeatCount = .infinity
dot.add(move, forKey: "move")
window.contentView = view
window.orderFrontRegardless()
app.run()
