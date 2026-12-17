import AppKit

// Entry point. The integrator replaces the AppDelegate wiring after the parallel tasks merge.
let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
