import AppKit

// The application is set up in code: no storyboard, no nib (SPEC.md PLAT-3).
let application = NSApplication.shared
// NSApplication holds its delegate weakly; this top-level constant keeps it alive.
let appDelegate = AppDelegate()
application.delegate = appDelegate
application.setActivationPolicy(.regular)
application.run()
