import AppKit
import ServiceManagement

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
  let tr = Translator()
  let panel = ReadPanel()
  let defs = UserDefaults.standard
  var item: NSStatusItem!
  var monitor: Any?
  var debounce: Task<Void, Never>?
  var buf = ""
  var boundaries = 0  // frasi chiuse dall'utente e non ancora tradotte
  var busy = false
  var lastKey = Date.distantPast
  var warned = Set<String>()
  var status = ""
  var langs = ["en", "it", "es", "fr", "de", "pt"]
  var frontmost: NSRunningApplication? { NSWorkspace.shared.frontmostApplication }

  // MARK: preferenze
  var autoOn: Bool { get { defs.bool(forKey: "auto") } set { defs.set(newValue, forKey: "auto") } }
  var pauseMs: Int { defs.integer(forKey: "pause") }
  var target: String { defs.string(forKey: "target")! }
  var reading: String { defs.string(forKey: "reading")! }
  var excluded: [String] { get { defs.stringArray(forKey: "excluded") ?? [] } set { defs.set(newValue, forKey: "excluded") } }

  // MARK: annulla
  enum Undo {
    case fields([(field: AX.Field, range: NSRange, original: String, output: String)], paste: Bool)
    case native(pid_t)  // ripiego appunti: Cmd+Z dell'app
  }
  var lastUndo: Undo?
  var rejected = Set<String>()  // frasi la cui traduzione è stata annullata: l'auto mode non le ritocca

  func applicationDidFinishLaunching(_ n: Notification) {
    defs.register(defaults: [
      "pause": 700, "target": "en", "reading": Locale.Language(identifier: Locale.preferredLanguages.first ?? "it").minimalIdentifier,
      "excluded": ["com.apple.Terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty", "dev.warp.Warp-Stable", "net.kovidgoyal.kitty", "org.alacritty"],
    ])
    AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 1.5)  // un'app bloccata non deve bloccare il menu
    item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    item.button?.image = NSImage(systemSymbolName: "translate", accessibilityDescription: "TranslateIt")
    item.menu = NSMenu(); item.menu?.delegate = self
    Hotkey.handler = { [weak self] a in
      Task { @MainActor in
        switch a {
        case .translate: await self?.run(auto: false)
        case .undo: await self?.undo()
        case .read: await self?.readSelection()
        }
      }
    }
    registerHotkeys()
    NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] n in
      let a = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
      MainActor.assumeIsolated { self?.resetTyping(); if let a { AX.wake(a) } }
    }
    Task {
      let s = await Translator.supported()
      if !s.isEmpty { langs = s.sorted { languageName($0).localizedStandardCompare(languageName($1)) == .orderedAscending } }
    }
    if !AX.trusted(prompt: true) { log("Accessibilità non concessa") }
    Task {  // il permesso può arrivare dopo l'avvio
      while monitor == nil { ensureMonitor(); try? await Task.sleep(for: .seconds(2)) }
    }
    Updater.start()
  }

  // MARK: menu
  func menuNeedsUpdate(_ menu: NSMenu) {
    menu.removeAllItems()
    @discardableResult
    func add(_ title: String, _ sel: Selector?, to m: NSMenu, on: Bool? = nil, obj: Any? = nil) -> NSMenuItem {
      let i = m.addItem(withTitle: title, action: sel, keyEquivalent: "")
      i.target = self; i.representedObject = obj
      if let on { i.state = on ? .on : .off }
      return i
    }
    // Casella sempre visibile (vuota se spento): si capisce che è un interruttore, a differenza delle altre voci.
    func toggle(_ title: String, _ sel: Selector, on: Bool, obj: Any? = nil) {
      let i = add(title, sel, to: menu, on: on, obj: obj)
      i.onStateImage = NSImage(systemSymbolName: "checkmark.square.fill", accessibilityDescription: L("attivo", "on"))
      i.offStateImage = NSImage(systemSymbolName: "square", accessibilityDescription: L("spento", "off"))
    }
    func submenu(_ title: String) -> NSMenu {
      let i = NSMenuItem(title: title, action: nil, keyEquivalent: ""), m = NSMenu()
      i.submenu = m; menu.addItem(i); return m
    }

    if !AX.trusted(prompt: false) { 
      // macOS 27 ha rinominato il pannello Privacy → Accessibilità.
      let pane = if #available(macOS 27, *) { L("Controllo del dispositivo", "Device Control") } else { L("Accessibilità", "Accessibility") }
      add(L("⚠︎ Concedi ", "⚠︎ Grant ") + pane + "…", #selector(askAX), to: menu); menu.addItem(.separator())
    }
    if let r = Updater.available { add(L("⬆︎ Aggiorna a \(r.tag)…", "⬆︎ Update to \(r.tag)…"), #selector(offerUpdate), to: menu); menu.addItem(.separator()) }
    if !status.isEmpty { add(status, nil, to: menu); menu.addItem(.separator()) }

    add(L("Traduci ora", "Translate now") + "  (\(Hotkey.label(.translate)))", #selector(manual), to: menu)
    add(L("Leggi la selezione", "Read selection") + "  (\(Hotkey.label(.read)))", #selector(readNow), to: menu)
    add(L("Annulla ultima traduzione", "Undo last translation") + "  (\(Hotkey.label(.undo)))", lastUndo == nil ? nil : #selector(undoNow), to: menu)
    menu.addItem(.separator())

    toggle(L("Auto: a fine frase", "Auto: at end of sentence"), #selector(toggleAuto), on: autoOn)
    if autoOn, let a = frontmost, let id = a.bundleIdentifier {
      toggle(L("Auto anche in ", "Auto in ") + (a.localizedName ?? id), #selector(toggleExcluded(_:)), on: !excluded.contains(id), obj: id)
    }
    let ps = submenu(L("Pausa prima di tradurre", "Pause before translating"))
    for ms in [400, 700, 1200, 2000] { add("\(ms) ms", #selector(setPause(_:)), to: ps, on: ms == pauseMs, obj: ms) }
    menu.addItem(.separator())

    let ts = submenu(L("Traduci in", "Translate into") + ": " + languageName(target))
    for c in langs { add(languageName(c), #selector(setTarget(_:)), to: ts, on: c == target, obj: c) }
    let rs = submenu(L("Leggi in", "Read in") + ": " + languageName(reading))
    for c in langs { add(languageName(c), #selector(setReading(_:)), to: rs, on: c == reading, obj: c) }
    let hs = submenu(L("Scorciatoie", "Shortcuts") + ": \(Hotkey.preset)")
    for p in Hotkey.presets { add("\(p.id)T  \(p.id)R  \(p.id)Z", #selector(setMods(_:)), to: hs, on: p.id == Hotkey.preset, obj: p.id) }
    menu.addItem(.separator())

    toggle(L("Apri al login", "Open at login"), #selector(toggleLogin), on: SMAppService.mainApp.status == .enabled)
    toggle(L("Controlla aggiornamenti ogni giorno", "Check for updates daily"), #selector(toggleUpdates), on: Updater.automatic)
    add(L("Controlla aggiornamenti…", "Check for updates…"), Updater.installing ? nil : #selector(checkUpdates), to: menu)
    menu.addItem(.separator())
    add("TranslateIt \(Updater.current)", #selector(openSite), to: menu)
    menu.addItem(withTitle: L("Esci", "Quit"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
  }

  @objc func manual() { Task { await run(auto: false) } }
  @objc func readNow() { Task { await readSelection() } }
  @objc func undoNow() { Task { await undo() } }
  @objc func askAX() {
    _ = AX.trusted(prompt: true)
    Task { await openSettings("com.apple.settings.PrivacySecurity.extension?Privacy_Accessibility") }
  }
  @objc func toggleAuto() { autoOn.toggle(); resetTyping() }
  @objc func toggleExcluded(_ s: NSMenuItem) {
    let id = s.representedObject as! String
    if excluded.contains(id) { excluded.removeAll { $0 == id } } else { excluded.append(id) }
  }
  @objc func setPause(_ s: NSMenuItem) { defs.set(s.representedObject as! Int, forKey: "pause") }
  @objc func setTarget(_ s: NSMenuItem) { defs.set(s.representedObject as! String, forKey: "target") }
  @objc func setReading(_ s: NSMenuItem) { defs.set(s.representedObject as! String, forKey: "reading") }
  @objc func setMods(_ s: NSMenuItem) { defs.set(s.representedObject as! String, forKey: "mods"); registerHotkeys() }
  @objc func toggleLogin() {
    let s = SMAppService.mainApp
    do { if s.status == .enabled { try s.unregister() } else { try s.register() } }
    catch { alert(L("Impossibile cambiare l'apertura al login", "Couldn't change the login item"), error.localizedDescription) }
  }
  @objc func toggleUpdates() { Updater.automatic.toggle() }
  @objc func checkUpdates() { Task { await Updater.check(manual: true) } }
  @objc func offerUpdate() { if let r = Updater.available { Task { await Updater.offer(r) } } }
  @objc func openSite() { NSWorkspace.shared.open(URL(string: "https://github.com/Swallow74/translateit")!) }

  func registerHotkeys() {
    let taken = Hotkey.register().map(Hotkey.label)
    if !taken.isEmpty { report(L("Scorciatoie già in uso: ", "Shortcuts already in use: ") + taken.joined(separator: " "), beep: false) }
  }

  /// Esito visibile nel menu e nel log; mai testo dell'utente.
  func report(_ s: String, beep: Bool) { status = s; log(s); if beep { NSSound.beep() } }

  // MARK: modalità automatica
  func ensureMonitor() {
    guard monitor == nil, AX.trusted(prompt: false) else { return }
    monitor = NSEvent.addGlobalMonitorForEvents(matching: [.keyDown, .leftMouseDown]) { [weak self] e in
      MainActor.assumeIsolated { e.type == .keyDown ? self?.onKey(e) : self?.resetTyping() }
    }
    if let a = frontmost { AX.wake(a) }
  }

  /// Clic, frecce o cambio app: il caret non è più dove l'utente stava scrivendo.
  func resetTyping() { buf = ""; boundaries = 0; debounce?.cancel() }

  func onKey(_ e: NSEvent) {
    lastKey = Date()
    guard autoOn, e.modifierFlags.intersection([.command, .control]).isEmpty else { return }
    if e.keyCode == 51 {  // backspace
      if Sentence.isBoundary(buf) { boundaries = max(0, boundaries - 1) }
      if !buf.isEmpty { buf.removeLast() }
    } else if let c = e.characters, let u = c.unicodeScalars.first, !(0xF700...0xF8FF).contains(u.value) {
      buf = String((buf + c).suffix(3))
      if Sentence.isBoundary(buf) { boundaries += 1 }
    } else { return resetTyping() }  // frecce, funzione…
    debounce?.cancel()
    guard boundaries > 0 else { return }
    debounce = Task {
      try? await Task.sleep(for: .milliseconds(pauseMs))
      while busy, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(100)) }
      guard !Task.isCancelled else { return }
      let n = boundaries
      boundaries = 0
      // Attività separata: un tasto premuto ora annulla solo l'attesa, non la traduzione in corso.
      Task { await run(auto: true, sentences: n) }
    }
  }

  // MARK: traduzione
  func setBusy(_ b: Bool) { busy = b; item.button?.title = b ? " …" : "" }

  func fail(_ error: Error, quiet: Bool) {
    guard case Translator.Err.notInstalled(let pair) = error else {
      return report(L("Errore di traduzione", "Translation error") + " (\((error as NSError).domain) \((error as NSError).code))", beep: !quiet)
    }
    report(L("Modello mancante: ", "Missing model: ") + pair, beep: false)
    guard warned.insert(pair).inserted || !quiet else { return }  // in auto una volta sola per coppia
    if alert(L("Modello di traduzione mancante (\(pair))", "Translation model missing (\(pair))"),
             L("Scaricalo in Impostazioni di Sistema → Generali → Lingua e zona → Lingue di traduzione.",
               "Download it in System Settings → General → Language & Region → Translation Languages."),
             buttons: [L("Apri Impostazioni", "Open Settings"), L("Annulla", "Cancel")]) == 0 {
      Task { await openSettings("com.apple.Localization-Settings.extension") }
    }
  }

  /// Ripiego dell'hotkey quando AX non espone il campo (es. editor web): usa solo gli appunti.
  /// Copia la selezione; se vuota, seleziona tutto il campo (Cmd+A) e copia; poi incolla la traduzione.
  func runViaClipboard(_ app: NSRunningApplication) async {
    let saved = AX.saveClipboard()
    defer { AX.restoreClipboard(saved) }
    await AX.waitModifiersReleased()
    var src = await AX.copySelection()
    if src == nil { AX.cmd("a"); try? await Task.sleep(for: .milliseconds(80)); src = await AX.copySelection() }
    guard let text = src?.trimmingCharacters(in: .whitespacesAndNewlines), text.count > 1 else {
      return report(L("Niente da tradurre", "Nothing to translate"), beep: true)
    }
    guard text.count <= 5000 else { return report(L("Testo troppo lungo: seleziona una parte", "Text too long: select a part"), beep: true) }
    guard let code = source(of: text, minConfidence: 0.3) else { NSSound.beep(); return }
    do {
      let out = try await tr.translate(text, from: code, to: target)
      guard !out.isEmpty, out != text else { return }
      guard frontmost?.processIdentifier == app.processIdentifier else { return report(L("App cambiata: annullato", "App changed: cancelled"), beep: true) }
      AX.setTransient(out)
      AX.cmd("v")
      try? await Task.sleep(for: .milliseconds(300))
      lastUndo = .native(app.processIdentifier)
      report("\(L("Tradotto", "Translated")): \(code) → \(target)", beep: false)
    } catch { fail(error, quiet: false) }
  }

  /// Lingua del testo, o nil (con motivo nel menu) se incerta o uguale alla destinazione.
  func source(of text: String, minConfidence: Double) -> String? {
    guard let (code, conf) = Sentence.language(of: text), conf >= minConfidence else {
      report(L("Lingua non riconosciuta", "Language not recognized"), beep: false); return nil
    }
    guard !Translator.same(code, target) else { report(L("Già in ", "Already in ") + languageName(target), beep: false); return nil }
    return code
  }

  func run(auto: Bool, sentences: Int = 1) async {
    guard !busy, AX.trusted(prompt: !auto), let app = frontmost, app.processIdentifier != getpid() else { return }
    if auto, excluded.contains(app.bundleIdentifier ?? "") { return }
    setBusy(true); defer { setBusy(false) }
    if AX.wake(app) { try? await Task.sleep(for: .milliseconds(1200)) }  // primo contatto: l'albero AX si costruisce
    guard let f = await AX.readWaking(app) else {
      if AX.focusedIsSecure(app) { if !auto { report(L("Campo password: ignorato", "Password field: ignored"), beep: true) }; return }
      log("campo non leggibile in \(app.bundleIdentifier ?? "?"): \(AX.diagnose(app))")
      if !auto { await runViaClipboard(app) }  // senza AX: copia → traduci → incolla
      return
    }
    let ns = f.value as NSString
    let parts: [(range: NSRange, text: String)]
    if auto {
      guard f.sel.length == 0 else { return }
      parts = Sentence.completed(in: ns.substring(to: min(f.sel.location, ns.length)), count: sentences).filter { !rejected.contains($0.text) }
    } else {
      let r = f.sel.length > 0 ? f.sel : ns.paragraphRange(for: NSRange(location: min(f.sel.location, ns.length), length: 0))
      let core = Sentence.trimmed(NSIntersectionRange(r, NSRange(location: 0, length: ns.length)), in: ns)
      guard core.length > 1 else { return report(L("Niente da tradurre", "Nothing to translate"), beep: true) }
      parts = [(core, ns.substring(with: core))]
    }
    let paste = AX.prefersPaste(app)
    var done: [(field: AX.Field, range: NSRange, original: String, output: String)] = []
    defer { if !done.isEmpty { lastUndo = .fields(done, paste: paste) } }
    for (range, text) in parts {
      guard let code = source(of: text, minConfidence: auto ? 0.6 : 0.3) else { if !auto { NSSound.beep() }; continue }
      do {
        let out = try await tr.translate(text, from: code, to: target)
        guard !out.isEmpty, out != text else { continue }
        if paste, !done.isEmpty { try? await Task.sleep(for: .milliseconds(200)) }  // Chrome: albero AX in ritardo
        // Sostituire mentre si digita mescolerebbe le lettere: si aspetta la prima pausa (il testo del range viene poi riverificato).
        while auto, Date().timeIntervalSince(lastKey) < 0.35 {
          try? await Task.sleep(for: .milliseconds(30))
        }
        guard await AX.replace(in: f, range: range, expect: text, with: out, viaPaste: paste, manual: !auto) else {
          return report(L("Testo cambiato o non modificabile", "Text changed or not editable"), beep: !auto)
        }
        done.append((f, NSRange(location: range.location, length: (out as NSString).length), text, out))
        report("\(L("Tradotto", "Translated")): \(code) → \(target)", beep: false)
      } catch { return fail(error, quiet: auto) }
    }
  }

  /// Rimette il testo originale dell'ultima traduzione (tutte le frasi, se erano più d'una).
  func undo() async {
    guard !busy, let u = lastUndo else { NSSound.beep(); return }
    setBusy(true); defer { setBusy(false) }
    switch u {
    case .native(let pid):
      guard frontmost?.processIdentifier == pid else { NSSound.beep(); return }
      await AX.waitModifiersReleased()
      AX.cmd("z")
    case .fields(let parts, let paste):
      // Dall'ultima sostituita alla prima: così ogni range torna valido quando tocca a lui.
      for (n, p) in parts.reversed().enumerated() {
        if paste, n > 0 { try? await Task.sleep(for: .milliseconds(200)) }
        guard await AX.replace(in: p.field, range: p.range, expect: p.output, with: p.original, viaPaste: paste, manual: true) else {
          return report(L("Impossibile annullare: testo cambiato", "Can't undo: text changed"), beep: true)
        }
        rejected.insert(p.original)
      }
    }
    lastUndo = nil
    report(L("Traduzione annullata", "Translation undone"), beep: false)
  }

  /// Mostra la traduzione della selezione senza modificarla (pagine web, PDF, messaggi ricevuti).
  func readSelection() async {
    guard !busy, AX.trusted(prompt: true), let app = frontmost, app.processIdentifier != getpid() else { return }
    setBusy(true); defer { setBusy(false) }
    let sel: String?
    if AX.focusedIsSecure(app) { sel = nil }
    else if let f = AX.read(), f.sel.length > 0, f.sel.upperBound <= (f.value as NSString).length { sel = (f.value as NSString).substring(with: f.sel) }
    else {
      let saved = AX.saveClipboard()
      await AX.waitModifiersReleased()
      sel = await AX.copySelection()
      AX.restoreClipboard(saved)
    }
    guard let text = sel?.trimmingCharacters(in: .whitespacesAndNewlines), text.count > 1 else {
      return report(L("Nessun testo selezionato", "No text selected"), beep: true)
    }
    guard let (code, conf) = Sentence.language(of: text), conf >= 0.3 else {
      return report(L("Lingua non riconosciuta", "Language not recognized"), beep: true)
    }
    // Testo già nella lingua di lettura: mostra l'altra direzione.
    let dst = Translator.same(code, reading) ? target : reading
    guard !Translator.same(code, dst) else { return report(L("Già in ", "Already in ") + languageName(dst), beep: true) }
    do {
      panel.show(try await tr.translate(text, from: code, to: dst), title: "\(languageName(code)) → \(languageName(dst))")
      report("\(L("Letto", "Read")): \(code) → \(dst)", beep: false)
    } catch { fail(error, quiet: false) }
  }
}
