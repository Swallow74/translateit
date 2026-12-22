import Foundation

@MainActor func selfTest() {
  var fail = 0
  func eq<T: Equatable>(_ a: T, _ b: T, _ n: String) { if a != b { fail += 1; print("FAIL \(n): \(a) != \(b)") } }
  eq(Sentence.lastCompleted(in: "Ciao mondo. Come stai? Bene. ")?.text, "Bene.", "ultima")
  eq(Sentence.lastCompleted(in: "Ciao mondo. Come stai? ")?.text, "Come stai?", "domanda")
  eq(Sentence.lastCompleted(in: "Prima riga.\nSeconda frase. ")?.text, "Seconda frase.", "newline")
  eq(Sentence.lastCompleted(in: "Ciao mondo.")?.text, nil, "senza spazio")
  eq(Sentence.lastCompleted(in: "Vedi es. ")?.text, nil, "abbreviazione")
  eq(Sentence.lastCompleted(in: "Costa 3.5 euro")?.text, nil, "decimale")
  eq(Sentence.lastCompleted(in: "Boh... ")?.text, nil, "puntini")
  eq(Sentence.lastCompleted(in: "Ciao mondo. Come sta")?.text, "Ciao mondo.", "frase precedente")
  eq(Sentence.isBoundary("a. "), true, "b1"); eq(Sentence.isBoundary("a."), false, "b2")
  eq(Sentence.isBoundary("1! "), true, "b3"); eq(Sentence.isBoundary("... "), false, "b4")
  let r = Sentence.lastCompleted(in: "Uno due. Tre quattro. ")!.range
  eq(r, NSRange(location: 9, length: 12), "range")
  eq(Sentence.language(of: "Buongiorno, come stai oggi?")?.code, "it", "lingua it")
  eq(Sentence.language(of: "Good morning, how are you today?")?.code, "en", "lingua en")
  let sel = NSRange(location: 4, length: 6), core = NSRange(location: 4, length: 5)
  eq(Sentence.newCaret(sel, replacing: core, newLength: 8, manual: true), NSRange(location: 12, length: 0), "selezione con spazio")
  eq(Sentence.newCaret(NSRange(location: 6, length: 0), replacing: core, newLength: 8, manual: false), nil, "auto: caret dentro")
  eq(Sentence.newCaret(NSRange(location: 20, length: 0), replacing: core, newLength: 8, manual: false), NSRange(location: 23, length: 0), "caret dopo")
  eq(Sentence.lastCompleted(in: "Use a tool, e.g. ")?.text, nil, "e.g.")
  eq(Sentence.lastCompleted(in: "Ciao. Parlo con il dott. Rossi domani. ")?.text, "Parlo con il dott. Rossi domani.", "abbreviazione interna")
  eq(Sentence.completed(in: "Uno due. Tre quattro. Cinque sei. Set", count: 2).map(\.text), ["Cinque sei.", "Tre quattro."], "ultime due")
  eq(Sentence.completed(in: "Uno due. ", count: 5).count, 1, "meno del richiesto")
  eq(Updater.isNewer("v1.2.0", than: "1.1"), true, "v1"); eq(Updater.isNewer("1.0.0", than: "1.0"), false, "v2")
  eq(Updater.isNewer("v0.9", than: "1.0"), false, "v3"); eq(Updater.isNewer("0.10.0", than: "0.9.9"), true, "v4")
  let rel = Updater.Release(["tag_name": "v9", "html_url": "https://example.com/r", "assets": [
    ["name": "a.dmg", "browser_download_url": "https://example.com/a.dmg"], ["name": "a.zip", "browser_download_url": "https://example.com/a.zip"]]])
  eq(rel?.zip?.lastPathComponent, "a.zip", "asset zip")
  eq(Set("acvztr".map { Keyboard.code($0) }).count, 6, "codici tasto distinti")
  print(fail == 0 ? "selftest OK" : "selftest FAIL (\(fail))")
  exit(fail == 0 ? 0 : 1)
}
