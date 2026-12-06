import AppKit
import ApplicationServices

/// Lettura/scrittura del campo di testo a fuoco via Accessibility, con fallback incolla.
enum AX {
  struct Field { let el: AXUIElement; let value: String; let sel: NSRange }
  nonisolated(unsafe) static var woken = Set<pid_t>()

  static func trusted(prompt: Bool) -> Bool {
    AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": prompt] as CFDictionary)
  }

  static let chromium: Set<String> = [
    "com.google.Chrome", "com.google.Chrome.beta", "com.google.Chrome.canary", "org.chromium.Chromium",
    "com.microsoft.edgemac", "com.brave.Browser", "company.thebrowser.Browser", "com.vivaldi.Vivaldi", "com.operasoftware.Opera",
  ]

  /// Electron (AXManualAccessibility) e Chromium (AXEnhancedUserInterface) costruiscono l'albero AX solo se richiesto.
  /// Ritorna true se è la prima volta: l'albero può impiegare un attimo a comparire.
  @discardableResult
  static func wake(_ app: NSRunningApplication) -> Bool {
    guard woken.insert(app.processIdentifier).inserted else { return false }
    let el = AXUIElementCreateApplication(app.processIdentifier)
    AXUIElementSetAttributeValue(el, "AXManualAccessibility" as CFString, kCFBooleanTrue)
    if chromium.contains(app.bundleIdentifier ?? "") {
      AXUIElementSetAttributeValue(el, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
    }
    return true
  }

  static func copy(_ el: AXUIElement, _ a: String) -> CFTypeRef? {
    var v: CFTypeRef?
    return AXUIElementCopyAttributeValue(el, a as CFString, &v) == .success ? v : nil
  }

  static func read() -> Field? {
    guard let app = NSWorkspace.shared.frontmostApplication,
          let f = copy(AXUIElementCreateApplication(app.processIdentifier), kAXFocusedUIElementAttribute) else { return nil }
    let el = f as! AXUIElement
    if copy(el, kAXSubroleAttribute) as? String == "AXSecureTextField" { return nil }
    guard let v = copy(el, kAXValueAttribute) as? String,
          let rv = copy(el, kAXSelectedTextRangeAttribute), CFGetTypeID(rv) == AXValueGetTypeID() else { return nil }
    var r = CFRange()
    guard AXValueGetValue(rv as! AXValue, .cfRange, &r) else { return nil }
    return Field(el: el, value: v, sel: NSRange(location: r.location, length: r.length))
  }

  static func setRange(_ el: AXUIElement, _ r: NSRange) -> Bool {
    var cf = CFRange(location: r.location, length: r.length)
    guard let v = AXValueCreate(.cfRange, &cf) else { return false }
    return AXUIElementSetAttributeValue(el, kAXSelectedTextRangeAttribute as CFString, v) == .success
  }

  /// Sostituisce `range` con `new` se il testo non è cambiato nel frattempo; ripristina il caret.
  static func replace(in f: Field, range: NSRange, expect: String, with new: String, viaPaste: Bool) async -> Bool {
    guard let cur = read(), CFEqual(cur.el, f.el) else { return false }
    let ns = cur.value as NSString
    guard range.location + range.length <= ns.length, ns.substring(with: range) == expect else { return false }
    let end = range.location + range.length, caret = cur.sel
    let delta = (new as NSString).length - range.length
    let newCaret: NSRange
    if caret == range { newCaret = NSRange(location: range.location, length: (new as NSString).length) }
    else if caret.location >= end { newCaret = NSRange(location: caret.location + delta, length: caret.length) }
    else if caret.location + caret.length <= range.location { newCaret = caret }
    else { return false }  // caret dentro la frase: l'utente sta editando

    if viaPaste {
      // Editor web (Draft.js, ProseMirror…): l'incolla passa dalla loro pipeline di input; l'AX set può desincronizzarli.
      guard setRange(cur.el, range) else { log("setRange fallito"); return false }
      var applied = false
      for _ in 0..<8 {  // l'albero AX di Chrome si aggiorna in ritardo
        try? await Task.sleep(for: .milliseconds(50))
        if read()?.sel == range { applied = true; break }
      }
      guard applied else { log("selezione non applicata"); return false }
      await paste(new)
      _ = setRange(cur.el, newCaret)
      return true
    }

    var ok = setRange(cur.el, range)
      && AXUIElementSetAttributeValue(cur.el, kAXSelectedTextAttribute as CFString, new as CFString) == .success
    if ok { try? await Task.sleep(for: .milliseconds(120)); ok = read()?.value != cur.value }
    if !ok {
      guard setRange(cur.el, range) else { return false }
      await paste(new)
      try? await Task.sleep(for: .milliseconds(150))
      ok = read()?.value != cur.value
    }
    if ok { _ = setRange(cur.el, newCaret) }
    return ok
  }

  /// Browser Chromium ed app Electron: editor web → incolla.
  static func prefersPaste(_ app: NSRunningApplication) -> Bool {
    if chromium.contains(app.bundleIdentifier ?? "") { return true }
    guard let url = app.bundleURL else { return false }
    return FileManager.default.fileExists(atPath: url.appendingPathComponent("Contents/Frameworks/Electron Framework.framework").path)
  }

  typealias Clip = [[NSPasteboard.PasteboardType: Data]]

  static func saveClipboard() -> Clip {
    (NSPasteboard.general.pasteboardItems ?? []).map { item in
      item.types.reduce(into: [:]) { d, t in if let x = item.data(forType: t) { d[t] = x } }
    }
  }

  static func restoreClipboard(_ saved: Clip) {
    let pb = NSPasteboard.general
    pb.clearContents()
    pb.writeObjects(saved.map { d in
      let it = NSPasteboardItem(); for (t, x) in d { it.setData(x, forType: t) }; return it
    })
  }

  /// Attende il rilascio dei modificatori dell'hotkey, così Cmd+tasto non si mescola a Ctrl/Opt fisici.
  static func waitModifiersReleased() async {
    var n = 0
    while !NSEvent.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty, n < 40 {
      try? await Task.sleep(for: .milliseconds(30)); n += 1
    }
  }

  /// Cmd+<tasto> sintetico (A=0, C=8, V=9).
  static func cmd(_ vk: CGKeyCode) {
    let src = CGEventSource(stateID: .combinedSessionState)
    for down in [true, false] {
      let e = CGEvent(keyboardEventSource: src, virtualKey: vk, keyDown: down)
      e?.flags = .maskCommand
      e?.post(tap: .cghidEventTap)
    }
  }

  static func paste(_ s: String) async {
    let saved = saveClipboard()
    let pb = NSPasteboard.general
    pb.clearContents(); pb.setString(s, forType: .string)
    await waitModifiersReleased()
    cmd(9)
    try? await Task.sleep(for: .milliseconds(250))
    restoreClipboard(saved)
  }

  /// Copia la selezione corrente (Cmd+C); nil se non cambia nulla negli appunti.
  static func copySelection() async -> String? {
    let pb = NSPasteboard.general
    pb.clearContents()
    let before = pb.changeCount
    cmd(8)
    for _ in 0..<10 {
      try? await Task.sleep(for: .milliseconds(40))
      if pb.changeCount != before, let s = pb.string(forType: .string), !s.isEmpty { return s }
    }
    return nil
  }

  /// Descrizione di cosa espone l'app a fuoco (solo metadati, mai contenuti) per il log.
  static func diagnose(_ app: NSRunningApplication) -> String {
    let ael = AXUIElementCreateApplication(app.processIdentifier)
    var f: CFTypeRef?
    let e = AXUIElementCopyAttributeValue(ael, kAXFocusedUIElementAttribute as CFString, &f)
    guard e == .success, let f else { return "nessun elemento a fuoco (err \(e.rawValue))" }
    let el = f as! AXUIElement
    var names: CFArray?; AXUIElementCopyAttributeNames(el, &names)
    let n = (names as? [String]) ?? []
    let v = copy(el, kAXValueAttribute)
    return "role=\(copy(el, kAXRoleAttribute) as? String ?? "-") subrole=\(copy(el, kAXSubroleAttribute) as? String ?? "-") "
      + "AXValue=\(v == nil ? "assente" : (v is String ? "String" : "altro")) range=\(n.contains(kAXSelectedTextRangeAttribute)) attrs=\(n.count)"
  }
}
