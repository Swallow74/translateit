import Foundation
import NaturalLanguage

/// Logica pura sul testo: fine frase, estrazione, lingua.
enum Sentence {
  static let enders: Set<unichar> = [0x2E, 0x21, 0x3F, 0x2026]  // . ! ? …
  static let abbrev: Set<String> = ["es", "ecc", "sig", "dott", "dr", "prof", "ing", "avv", "art", "pag", "tel", "cfr", "etc", "vs", "pp", "ca", "max", "min"]

  static func isWS(_ c: unichar) -> Bool { c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D || c == 0xA0 }
  static func isWord(_ c: unichar) -> Bool {
    guard let u = Unicode.Scalar(c) else { return false }
    return CharacterSet.alphanumerics.contains(u)
  }

  /// Ultimi 3 caratteri digitati = parola + [.!?…] + spazio.
  static func isBoundary(_ s: String) -> Bool {
    let u = Array(s.utf16.suffix(3))
    return u.count == 3 && isWord(u[0]) && enders.contains(u[1]) && isWS(u[2])
  }

  /// Ultima frase completa (parola+terminatore+spazio) in `prefix`. Range = solo la frase, senza spazi finali.
  static func lastCompleted(in prefix: String) -> (range: NSRange, text: String)? {
    let ns = prefix as NSString
    var j = ns.length - 1
    while j >= 2 {
      if isWS(ns.character(at: j)), enders.contains(ns.character(at: j - 1)), isWord(ns.character(at: j - 2)) { break }
      j -= 1
    }
    guard j >= 2 else { return nil }
    var t = j - 2  // inizio dell'ultima parola
    while t > 0, isWord(ns.character(at: t - 1)) { t -= 1 }
    let tok = ns.substring(with: NSRange(location: t, length: j - 1 - t)).lowercased()
    if ns.character(at: j - 1) == 0x2E, abbrev.contains(tok) { return nil }
    var s = 0
    var i = t
    while i > 0 {
      let c = ns.character(at: i - 1)
      if c == 0x0A || c == 0x0D || (isWS(c) && i >= 2 && enders.contains(ns.character(at: i - 2))) { s = i; break }
      i -= 1
    }
    while s < j, isWS(ns.character(at: s)) { s += 1 }
    let r = NSRange(location: s, length: j - s)
    let text = ns.substring(with: r)
    guard text.unicodeScalars.filter({ CharacterSet.letters.contains($0) }).count >= 2 else { return nil }
    return (r, text)
  }

  /// Toglie spazi/newline ai bordi del range.
  static func trimmed(_ r: NSRange, in ns: NSString) -> NSRange {
    var a = r.location, b = r.location + r.length
    while a < b, isWS(ns.character(at: a)) { a += 1 }
    while b > a, isWS(ns.character(at: b - 1)) { b -= 1 }
    return NSRange(location: a, length: b - a)
  }

  static func language(of s: String) -> (code: String, conf: Double)? {
    let r = NLLanguageRecognizer()
    r.processString(s)
    guard let l = r.dominantLanguage, l != .undetermined else { return nil }
    return (l.rawValue, r.languageHypotheses(withMaximum: 1)[l] ?? 0)
  }

  /// Caret dopo aver sostituito `range` con testo lungo `newLength`; nil = non sostituire.
  /// In auto il caret dentro il range significa che l'utente sta editando; con l'hotkey è normale
  /// (selezione con spazi ai bordi, caret a metà paragrafo) e finisce dopo la traduzione.
  static func newCaret(_ caret: NSRange, replacing range: NSRange, newLength: Int, manual: Bool) -> NSRange? {
    let end = range.location + range.length, delta = newLength - range.length
    if caret == range { return NSRange(location: range.location, length: newLength) }
    if caret.location >= end { return NSRange(location: caret.location + delta, length: caret.length) }
    if caret.location + caret.length <= range.location { return caret }
    return manual ? NSRange(location: range.location + newLength, length: 0) : nil
  }

  static func selfTest() {
    var fail = 0
    func eq<T: Equatable>(_ a: T, _ b: T, _ n: String) { if a != b { fail += 1; print("FAIL \(n): \(a) != \(b)") } }
    eq(lastCompleted(in: "Ciao mondo. Come stai? Bene. ")?.text, "Bene.", "ultima")
    eq(lastCompleted(in: "Ciao mondo. Come stai? ")?.text, "Come stai?", "domanda")
    eq(lastCompleted(in: "Prima riga.\nSeconda frase. ")?.text, "Seconda frase.", "newline")
    eq(lastCompleted(in: "Ciao mondo.")?.text, nil, "senza spazio")
    eq(lastCompleted(in: "Vedi es. ")?.text, nil, "abbreviazione")
    eq(lastCompleted(in: "Costa 3.5 euro")?.text, nil, "decimale")
    eq(lastCompleted(in: "Boh... ")?.text, nil, "puntini")
    eq(lastCompleted(in: "Ciao mondo. Come sta")?.text, "Ciao mondo.", "frase precedente")
    eq(isBoundary("a. "), true, "b1"); eq(isBoundary("a."), false, "b2")
    eq(isBoundary("1! "), true, "b3"); eq(isBoundary("... "), false, "b4")
    let r = lastCompleted(in: "Uno due. Tre quattro. ")!.range
    eq(r, NSRange(location: 9, length: 12), "range")
    eq(language(of: "Buongiorno, come stai oggi?")?.code, "it", "lingua it")
    eq(language(of: "Good morning, how are you today?")?.code, "en", "lingua en")
    let sel = NSRange(location: 4, length: 6), core = NSRange(location: 4, length: 5)
    eq(newCaret(sel, replacing: core, newLength: 8, manual: true), NSRange(location: 12, length: 0), "selezione con spazio")
    eq(newCaret(NSRange(location: 6, length: 0), replacing: core, newLength: 8, manual: false), nil, "auto: caret dentro")
    eq(newCaret(NSRange(location: 20, length: 0), replacing: core, newLength: 8, manual: false), NSRange(location: 23, length: 0), "caret dopo")
    print(fail == 0 ? "selftest OK" : "selftest FAIL (\(fail))")
    exit(fail == 0 ? 0 : 1)
  }
}
