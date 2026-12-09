import AppKit
import Carbon.HIToolbox

enum Hotkey {
  nonisolated(unsafe) static var handler: (() -> Void)?
  nonisolated(unsafe) static var ref: EventHotKeyRef?
  /// Registra ⌃⌥T (non richiede permessi).
  static func register() {
    var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
    InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in Hotkey.handler?(); return noErr }, 1, &spec, nil, nil)
    RegisterEventHotKey(UInt32(kVK_ANSI_T), UInt32(controlKey | optionKey), EventHotKeyID(signature: 0x54524E53, id: 1),
                        GetApplicationEventTarget(), 0, &ref)
  }
}

/// Log su stderr e in ~/Library/Logs/TranslateIt.log (utile quando l'app gira dal Finder).
func log(_ s: String) {
  let line = "\(ISO8601DateFormatter().string(from: Date())) \(s)\n"
  fputs("[TranslateIt] \(line)", stderr)
  guard let dir = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first?.appendingPathComponent("Logs") else { return }
  let url = dir.appendingPathComponent("TranslateIt.log")
  if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close() }
  else { try? Data(line.utf8).write(to: url) }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
  let tr = Translator()
  var item: NSStatusItem!
  var monitor: Any?
  var debounce: Task<Void, Never>?
  var buf = ""
  var boundary = false
  var busy = false
  var warned = Set<String>()
  var autoOn = UserDefaults.standard.bool(forKey: "auto")
  var pauseMs = (UserDefaults.standard.object(forKey: "pause") as? Int) ?? 700
  let langs = [("en", "Inglese"), ("it", "Italiano"), ("es", "Spagnolo"), ("fr", "Francese"), ("de", "Tedesco"), ("pt", "Portoghese")]

  func applicationDidFinishLaunching(_ n: Notification) {
    item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    item.button?.image = NSImage(systemSymbolName: "translate", accessibilityDescription: "TranslateIt")
    item.menu = NSMenu(); item.menu?.delegate = self
    Hotkey.handler = { [weak self] in Task { @MainActor in await self?.run(auto: false) } }
    Hotkey.register()
    NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { n in
      if let a = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication { AX.wake(a) }
    }
    if !AX.trusted(prompt: true) { log("Accessibilità non concessa") }
    ensureMonitor()
  }

  // MARK: menu
  func menuNeedsUpdate(_ menu: NSMenu) {
    ensureMonitor()
    menu.removeAllItems()
    menu.addItem(withTitle: "Traduci ora  (⌃⌥T)", action: #selector(manual), keyEquivalent: "").target = self
    let a = menu.addItem(withTitle: "Auto: a fine frase", action: #selector(toggleAuto), keyEquivalent: "")
    a.target = self; a.state = autoOn ? .on : .off
    // Casella sempre visibile (vuota se spento): si capisce che è un interruttore, a differenza delle altre voci.
    a.onStateImage = NSImage(systemSymbolName: "checkmark.square.fill", accessibilityDescription: "attivo")
    a.offStateImage = NSImage(systemSymbolName: "square", accessibilityDescription: "spento")
    let p = NSMenuItem(title: "Pausa prima di tradurre", action: nil, keyEquivalent: ""), ps = NSMenu()
    for ms in [400, 700, 1200, 2000] {
      let i = ps.addItem(withTitle: "\(ms) ms", action: #selector(setPause(_:)), keyEquivalent: "")
      i.target = self; i.tag = ms; i.state = ms == pauseMs ? .on : .off
    }
    p.submenu = ps; menu.addItem(p)
    let t = NSMenuItem(title: "Traduci in", action: nil, keyEquivalent: ""), ts = NSMenu()
    for (c, n) in langs {
      let i = ts.addItem(withTitle: n, action: #selector(setTarget(_:)), keyEquivalent: "")
      i.target = self; i.representedObject = c; i.state = tr.target.minimalIdentifier == c ? .on : .off
    }
    t.submenu = ts; menu.addItem(t)
    menu.addItem(.separator())
    if !AX.trusted(prompt: false) { menu.addItem(withTitle: "Concedi Accessibilità…", action: #selector(askAX), keyEquivalent: "").target = self }
    menu.addItem(withTitle: "Esci", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
  }

  @objc func manual() { Task { await run(auto: false) } }
  @objc func askAX() { _ = AX.trusted(prompt: true) }
  @objc func toggleAuto() { autoOn.toggle(); UserDefaults.standard.set(autoOn, forKey: "auto"); ensureMonitor() }
  @objc func setPause(_ s: NSMenuItem) { pauseMs = s.tag; UserDefaults.standard.set(pauseMs, forKey: "pause") }
  @objc func setTarget(_ s: NSMenuItem) {
    let c = s.representedObject as! String
    tr.target = Locale.Language(identifier: c); UserDefaults.standard.set(c, forKey: "target")
  }

  // MARK: modalità automatica
  func ensureMonitor() {
    guard monitor == nil, AX.trusted(prompt: false) else { return }
    monitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] e in
      MainActor.assumeIsolated { self?.onKey(e) }
    }
  }

  func onKey(_ e: NSEvent) {
    guard autoOn, e.modifierFlags.intersection([.command, .control]).isEmpty else { return }
    if e.keyCode == 51 { if !buf.isEmpty { buf.removeLast() } }  // backspace
    else if let c = e.characters, let u = c.unicodeScalars.first, !(0xF700...0xF8FF).contains(u.value) { buf = String((buf + c).suffix(3)) }
    else { buf = "" }  // frecce, funzione…
    if Sentence.isBoundary(buf) { boundary = true }
    debounce?.cancel()
    guard boundary else { return }
    debounce = Task {
      try? await Task.sleep(for: .milliseconds(pauseMs))
      guard !Task.isCancelled else { return }
      boundary = false; buf = ""
      await run(auto: true)
    }
  }

  // MARK: traduzione
  func setBusy(_ b: Bool) { busy = b; item.button?.title = b ? " …" : "" }

  /// Ripiego dell'hotkey quando AX non espone il campo (es. editor web): usa solo gli appunti.
  /// Copia la selezione; se vuota, seleziona tutto il campo (Cmd+A) e copia; poi incolla la traduzione.
  func runViaClipboard(_ app: NSRunningApplication) async {
    guard !busy else { return }
    setBusy(true); defer { setBusy(false) }
    let saved = AX.saveClipboard()
    defer { AX.restoreClipboard(saved) }
    await AX.waitModifiersReleased()
    var src = await AX.copySelection()
    if src == nil { AX.cmd(0); try? await Task.sleep(for: .milliseconds(80)); src = await AX.copySelection() }
    guard let text = src?.trimmingCharacters(in: .whitespacesAndNewlines), text.count > 1, text.count <= 5000 else {
      log("appunti: niente da tradurre"); NSSound.beep(); return
    }
    guard let (code, conf) = Sentence.language(of: text), conf >= 0.3,
          Locale.Language(identifier: code).languageCode != tr.target.languageCode else {
      log("appunti: salto (lingua) \(text.prefix(40))"); NSSound.beep(); return
    }
    do {
      let out = try await tr.translate(text, from: code)
      guard !out.isEmpty, out != text else { return }
      let pb = NSPasteboard.general
      pb.clearContents(); pb.setString(out, forType: .string)
      AX.cmd(9)
      try? await Task.sleep(for: .milliseconds(300))
      log("appunti \(code): \(text.prefix(30)) → \(out.prefix(30))")
    } catch Translator.Err.notInstalled(let pair) { log("modello non installato: \(pair)")
    } catch { log("errore: \(error)") }
  }

  func run(auto: Bool) async {
    guard !busy else { return }
    guard AX.trusted(prompt: !auto) else { return }
    guard let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != getpid() else { return }
    if AX.wake(app) { try? await Task.sleep(for: .milliseconds(1200)) }  // primo contatto: l'albero AX si costruisce
    guard let f = AX.read() else {
      log("campo non leggibile in \(app.bundleIdentifier ?? "?"): \(AX.diagnose(app))")
      if !auto { await runViaClipboard(app) }  // senza AX: copia → traduci → incolla
      return
    }
    let ns = f.value as NSString
    let core: NSRange
    if auto {
      guard f.sel.length == 0, let h = Sentence.lastCompleted(in: ns.substring(to: min(f.sel.location, ns.length))) else { return }
      core = h.range
    } else {
      let r = f.sel.length > 0 ? f.sel : ns.paragraphRange(for: NSRange(location: min(f.sel.location, ns.length), length: 0))
      core = Sentence.trimmed(r, in: ns)
    }
    guard core.length > 1 else { return }
    let text = ns.substring(with: core)
    guard let (code, conf) = Sentence.language(of: text), conf >= (auto ? 0.6 : 0.3),
          Locale.Language(identifier: code).languageCode != tr.target.languageCode else {
      log("salto (lingua): \(text.prefix(40))"); if !auto { NSSound.beep() }; return
    }
    setBusy(true); defer { setBusy(false) }
    do {
      let out = try await tr.translate(text, from: code)
      guard !out.isEmpty, out != text else { return }
      let ok = await AX.replace(in: f, range: core, expect: text, with: out, viaPaste: AX.prefersPaste(app), manual: !auto)
      log(ok ? "\(code): \(text.prefix(30)) → \(out.prefix(30))" : "sostituzione fallita")
      if !ok && !auto { NSSound.beep() }
    } catch Translator.Err.notInstalled(let pair) {
      log("modello non installato: \(pair)")
      if warned.insert(pair).inserted {
        let al = NSAlert()
        al.messageText = "Modello di traduzione mancante (\(pair))"
        al.informativeText = "Scaricalo in Impostazioni di Sistema → Generali → Lingua e zona → Lingue di traduzione."
        NSApp.activate(); al.runModal()
      }
    } catch { log("errore: \(error)") }
  }
}
