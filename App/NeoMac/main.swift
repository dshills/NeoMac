import AppKit

// The application is set up in code: no storyboard, no nib (SPEC.md PLAT-3).

// A held key repeats; the accent popup never appears in an editor window (SPEC.md KEY-9).
// Registered, not set: it is a default for this app that leaves the user's own choice alone.
UserDefaults.standard.register(defaults: ["ApplePressAndHoldEnabled": false])

let application = NSApplication.shared
// NSApplication holds its delegate weakly; this top-level constant keeps it alive.
let appDelegate = AppDelegate()
application.delegate = appDelegate
application.setActivationPolicy(.regular)
application.run()
