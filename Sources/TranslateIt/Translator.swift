import Foundation
import Translation

/// Wrapper su Translation.framework (modelli on-device già installati).
@MainActor final class Translator {
  enum Err: Error { case notInstalled(String) }
  var target = Locale.Language(identifier: UserDefaults.standard.string(forKey: "target") ?? "en")
  private var sessions: [String: TranslationSession] = [:]

  func translate(_ text: String, from code: String) async throws -> String {
    let src = Locale.Language(identifier: code)
    let pair = "\(code)>\(target.minimalIdentifier)"
    guard await LanguageAvailability().status(from: src, to: target) == .installed else { throw Err.notInstalled(pair) }
    let s = sessions[pair] ?? TranslationSession(installedSource: src, target: target, preferredStrategy: .highFidelity)
    sessions[pair] = s
    return try await s.translate(text).targetText
  }
}
