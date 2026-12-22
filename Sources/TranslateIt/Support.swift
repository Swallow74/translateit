import AppKit

let isItalian = Locale.preferredLanguages.first?.hasPrefix("it") ?? false
/// Interfaccia bilingue: italiano se è la prima lingua di sistema, altrimenti inglese.
func L(_ it: String, _ en: String) -> String { isItalian ? it : en }

func languageName(_ code: String) -> String {
  Locale(identifier: isItalian ? "it" : "en").localizedString(forIdentifier: code)?.localizedCapitalized ?? code
}

/// Log su stderr e in ~/Library/Logs/TranslateIt.log. Solo metadati: mai il testo dell'utente.
func log(_ s: String) {
  let line = "\(ISO8601DateFormatter().string(from: Date())) \(s)\n"
  fputs("[TranslateIt] \(line)", stderr)
  guard let dir = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first?.appendingPathComponent("Logs") else { return }
  let url = dir.appendingPathComponent("TranslateIt.log")
  if let h = try? FileHandle(forWritingTo: url) {
    if h.seekToEndOfFile() > 1_000_000 { h.truncateFile(atOffset: 0) }
    h.write(Data(line.utf8)); try? h.close()
  } else { try? Data(line.utf8).write(to: url) }
}

/// Apre un pannello di Impostazioni di Sistema. Su macOS 27 un link diretto ad app chiusa la avvia senza finestra:
/// prima si apre l'app, poi si manda il link.
@MainActor func openSettings(_ pane: String) async {
  let ws = NSWorkspace.shared
  if let app = ws.urlForApplication(withBundleIdentifier: "com.apple.systempreferences") {
    _ = try? await ws.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration())
    try? await Task.sleep(for: .milliseconds(1500))
  }
  if let url = URL(string: "x-apple.systempreferences:" + pane) { ws.open(url) }
}

@MainActor @discardableResult
func alert(_ title: String, _ text: String, buttons: [String] = ["OK"]) -> Int {
  let a = NSAlert()
  a.messageText = title; a.informativeText = text
  buttons.forEach { a.addButton(withTitle: $0) }
  NSApp.activate()
  return a.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
}
