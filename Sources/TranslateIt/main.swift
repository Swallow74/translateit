import AppKit

if CommandLine.arguments.contains("--selftest") { Sentence.selfTest() }

MainActor.assumeIsolated {
  let app = NSApplication.shared
  let delegate = AppDelegate()
  app.delegate = delegate
  app.setActivationPolicy(.accessory)
  app.run()
}
