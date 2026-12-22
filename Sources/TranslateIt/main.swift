import AppKit

if CommandLine.arguments.contains("--selftest") { MainActor.assumeIsolated { selfTest() } }

// Verifica che questa copia accetterebbe <app> come aggiornamento (usato da release.sh e nelle prove).
if let i = CommandLine.arguments.firstIndex(of: "--verify-update"), CommandLine.arguments.count > i + 1 {
  let ok = MainActor.assumeIsolated { Updater.isTrusted(URL(fileURLWithPath: CommandLine.arguments[i + 1])) }
  print(ok ? "firma accettata" : "firma rifiutata"); exit(ok ? 0 : 1)
}

MainActor.assumeIsolated {
  // Due istanze tradurrebbero due volte lo stesso testo: la seconda esce.
  if let id = Bundle.main.bundleIdentifier,
     NSRunningApplication.runningApplications(withBundleIdentifier: id).contains(where: { $0.processIdentifier != getpid() }) {
    log("già in esecuzione: esco"); exit(0)
  }
  let app = NSApplication.shared
  let delegate = AppDelegate()
  app.delegate = delegate
  app.setActivationPolicy(.accessory)
  app.run()
}
