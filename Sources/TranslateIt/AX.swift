import AppKit
import ApplicationServices

/// Lettura/scrittura del campo di testo a fuoco via Accessibility, con fallback incolla.
@MainActor enum AX {
  struct Field { let el: AXUIElement; let value: String; let sel: NSRange }
  static var woken = Set<pid_t>()
  static var unreadable = Set<pid_t>()

  static func trusted(prompt: Bool) -> Bool {
    AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": prompt] as CFDictionary)
  }

  static let chromium: Set<String> = [
    "com.google.Chrome", "com.google.Chrome.beta", "com.google.Chrome.canary", "org.chromium.Chromium",
    "com.microsoft.edgemac", "com.brave.Browser", "company.thebrowser.Browser", "com.vivaldi.Vivaldi", "com.operasoftware.Opera",
    "company.thebrowser.dia", "ai.perplexity.comet", "com.openai.atlas",
  ]

  /// Electron (AXManualAccessibility) e Chromium (AXEnhancedUserInterface) costruiscono l'albero AX solo se richiesto.
  /// Ritorna true se è la prima volta: l'albero può impiegare un attimo a comparire.
  @discardableResult
  static func wake(_ app: NSRunningApplication) -> Bool {
    // Senza permesso le chiamate falliscono: non segnare l'app come già svegliata.
    guard trusted(prompt: false), woken.insert(app.processIdentifier).inserted else { return false }
    setFlags(app, true)
    return true
  }

  private static func setFlags(_ app: NSRunningApplication, _ on: Bool) {
    let el = AXUIElementCreateApplication(app.processIdentifier), v = on ? kCFBooleanTrue! : kCFBooleanFalse!
    AXUIElementSetAttributeValue(el, "AXManualAccessibility" as CFString, v)
    if chromium.contains(app.bundleIdentifier ?? "") {
      AXUIElementSetAttributeValue(el, "AXEnhancedUserInterface" as CFString, v)
    }
  }

  /// Chromium può spegnere l'accessibilità dopo un periodo di inattività: se il campo non è leggibile
  /// riaccende i flag e riprova. Se fallisce non riprova più per quel processo (editor che non espongono il campo).
  static func readWaking(_ app: NSRunningApplication) async -> Field? {
    if let f = read() { unreadable.remove(app.processIdentifier); return f }
    guard prefersPaste(app), !focusedIsSecure(app), unreadable.insert(app.processIdentifier).inserted else { return nil }
    setFlags(app, false); setFlags(app, true)
    for _ in 0..<8 {
      try? await Task.sleep(for: .milliseconds(100))
      if let f = read() { unreadable.remove(app.processIdentifier); return f }
    }
    return nil
  }

  static func focusedIsSecure(_ app: NSRunningApplication) -> Bool {
    guard let f = copy(AXUIElementCreateApplication(app.processIdentifier), kAXFocusedUIElementAttribute) else { return false }
    return copy(f as! AXUIElement, kAXSubroleAttribute) as? String == kAXSecureTextFieldSubrole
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
  /// `manual`: l'hotkey sostituisce anche se caret/selezione toccano il range.
  static func replace(in f: Field, range: NSRange, expect: String, with new: String, viaPaste: Bool, manual: Bool) async -> Bool {
    await waitModifiersReleased()  // prima di selezionare: nel frattempo l'utente può digitare
    guard let cur = read(), CFEqual(cur.el, f.el) else { log("campo a fuoco cambiato"); return false }
    let ns = cur.value as NSString
    guard range.location + range.length <= ns.length, ns.substring(with: range) == expect else { log("testo cambiato"); return false }
    guard let newCaret = Sentence.newCaret(cur.sel, replacing: range, newLength: (new as NSString).length, manual: manual)
    else { log("caret dentro la frase"); return false }

    if viaPaste {
      // Editor web (Draft.js, ProseMirror…): l'incolla passa dalla loro pipeline di input; l'AX set può desincronizzarli.
      guard setRange(cur.el, range) else { log("setRange fallito"); return false }
      var applied = false
      for _ in 0..<40 {  // l'albero AX di Chrome si aggiorna in ritardo
        if read()?.sel == range { applied = true; break }
        try? await Task.sleep(for: .milliseconds(10))
      }
      guard applied else { log("selezione non applicata"); return false }
      return await paste(new, replacing: cur, caret: newCaret)
    }

    var ok = setRange(cur.el, range)
      && AXUIElementSetAttributeValue(cur.el, kAXSelectedTextAttribute as CFString, new as CFString) == .success
    if ok { try? await Task.sleep(for: .milliseconds(120)); ok = read()?.value != cur.value }
    if !ok {
      guard setRange(cur.el, range) else { return false }
      return await paste(new, replacing: cur, caret: newCaret)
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

  /// Mette `s` negli appunti con i marcatori che dicono ai gestori di appunti di non salvarlo.
  static func setTransient(_ s: String) {
    let pb = NSPasteboard.general
    pb.clearContents()
    pb.setString(s, forType: .string)
    for t in ["org.nspasteboard.TransientType", "org.nspasteboard.AutoGeneratedType"] { pb.setData(Data(), forType: .init(t)) }
  }

  /// Cmd+<tasto> sintetico, secondo il layout di tastiera attivo.
  static func cmd(_ ch: Character) {
    let vk = Keyboard.code(ch), src = CGEventSource(stateID: .combinedSessionState)
    for down in [true, false] {
      let e = CGEvent(keyboardEventSource: src, virtualKey: vk, keyDown: down)
      e?.flags = down ? .maskCommand : []  // con Cmd anche nel rilascio il sistema lo crede ancora premuto
      e?.post(tap: .cghidEventTap)
    }
  }

  /// Incolla `s` sulla selezione, rimette il caret appena il campo cambia (chi scrive non se ne accorge),
  /// poi ripristina gli appunti. false se dopo ~1,5 s il campo è ancora quello di prima.
  static func paste(_ s: String, replacing old: Field, caret: NSRange) async -> Bool {
    let saved = saveClipboard(), start = ContinuousClock.now
    setTransient(s)
    cmd("v")
    var changed = false
    while !changed, start.duration(to: .now) < .milliseconds(1500) {
      try? await Task.sleep(for: .milliseconds(10))
      if let v = read()?.value, v != old.value { changed = true }
    }
    if changed {
      for _ in 0..<10 {  // Chrome può rifiutare un caret oltre la lunghezza che crede ancora attuale
        _ = setRange(old.el, caret)
        try? await Task.sleep(for: .milliseconds(20))
        if read()?.sel.location ?? 0 >= caret.location { break }  // oltre: l'utente ha già ripreso a scrivere
      }
    } else { log("incolla non applicato") }
    try? await Task.sleep(until: start + .milliseconds(300), clock: .continuous)
    restoreClipboard(saved)
    return changed
  }

  /// Copia la selezione corrente (Cmd+C); nil se non cambia nulla negli appunti.
  static func copySelection() async -> String? {
    let pb = NSPasteboard.general
    pb.clearContents()
    let before = pb.changeCount
    cmd("c")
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
