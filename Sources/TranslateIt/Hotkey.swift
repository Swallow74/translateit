import AppKit
import Carbon.HIToolbox

/// Scorciatoie globali Carbon (nessun permesso richiesto): stessi modificatori per tutte, tasti T, Z, R.
@MainActor enum Hotkey {
  enum Action: UInt32, CaseIterable {
    case translate = 1, undo, read
    var key: Character { switch self { case .translate: "t"; case .undo: "z"; case .read: "r" } }
  }
  static let presets: [(id: String, mods: Int)] = [
    ("⌃⌥", controlKey | optionKey), ("⌃⇧", controlKey | shiftKey), ("⌥⇧", optionKey | shiftKey),
    ("⌃⌥⌘", controlKey | optionKey | cmdKey), ("⌥⇧⌘", optionKey | shiftKey | cmdKey),
  ]
  static var preset: String { UserDefaults.standard.string(forKey: "mods") ?? "⌃⌥" }
  static func label(_ a: Action) -> String { preset + a.key.uppercased() }

  static var handler: ((Action) -> Void)?
  private static var refs: [EventHotKeyRef] = []
  private static var installed = false

  /// (Ri)registra le scorciatoie; ritorna quelle rifiutate dal sistema (già usate da altre app).
  @discardableResult
  static func register() -> [Action] {
    if !installed {
      installed = true
      var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
      InstallEventHandler(GetApplicationEventTarget(), { _, e, _ in
        var id = EventHotKeyID()
        GetEventParameter(e, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                          MemoryLayout<EventHotKeyID>.size, nil, &id)
        MainActor.assumeIsolated { if let a = Action(rawValue: id.id) { Hotkey.handler?(a) } }
        return noErr
      }, 1, &spec, nil, nil)
    }
    refs.forEach { UnregisterEventHotKey($0) }; refs = []
    let mods = presets.first { $0.id == preset }?.mods ?? controlKey | optionKey
    return Action.allCases.filter { a in
      var ref: EventHotKeyRef?
      let s = RegisterEventHotKey(UInt32(Keyboard.code(a.key)), UInt32(mods), EventHotKeyID(signature: 0x54524E53, id: a.rawValue),
                                  GetApplicationEventTarget(), 0, &ref)
      if let ref { refs.append(ref) }
      return s != noErr
    }
  }
}

@MainActor enum Keyboard {
  static let ansi: [Character: Int] = ["a": kVK_ANSI_A, "c": kVK_ANSI_C, "v": kVK_ANSI_V, "z": kVK_ANSI_Z, "t": kVK_ANSI_T, "r": kVK_ANSI_R]

  /// Codice del tasto che produce `ch` con Cmd premuto nel layout attuale. Con i codici ANSI fissi,
  /// su una tastiera AZERTY "Cmd+A" sarebbe Cmd+Q (chiude l'app dell'utente).
  static func code(_ ch: Character) -> CGKeyCode {
    if let src = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
       let p = TISGetInputSourceProperty(src, kTISPropertyUnicodeKeyLayoutData) {
      let data = Unmanaged<CFData>.fromOpaque(p).takeUnretainedValue() as Data
      let hit: UInt16? = data.withUnsafeBytes { raw in
        guard let layout = raw.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return nil }
        return (0..<UInt16(127)).first { k in
          var dead: UInt32 = 0, n = 0, out = [UniChar](repeating: 0, count: 4)
          UCKeyTranslate(layout, k, UInt16(kUCKeyActionDown), UInt32(cmdKey >> 8), UInt32(LMGetKbdType()),
                         OptionBits(kUCKeyTranslateNoDeadKeysMask), &dead, 4, &n, &out)
          return n == 1 && String(utf16CodeUnits: out, count: 1) == String(ch)
        }
      }
      if let hit { return hit }
    }
    return CGKeyCode(ansi[ch] ?? 0)
  }
}
