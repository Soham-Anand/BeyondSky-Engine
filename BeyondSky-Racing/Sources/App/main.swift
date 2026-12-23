import AppKit

// The macOS host. `main.swift` owns the `NSApplication` and the app delegate for the
// lifetime of the process; `NSApplication.run()` never returns.
//
// Swift 6 treats top-level code as `@MainActor`-isolated, so everything below is
// main-thread confined.
let application = NSApplication.shared
let delegate = AppDelegate()

application.delegate = delegate
application.setActivationPolicy(.regular)
application.run()
