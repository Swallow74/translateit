import Foundation
import Translation

/// Wrapper su Translation.framework (modelli on-device già installati).
@MainActor final class Translator {
  enum Err: Error { case notInstalled(String) }
  private var sessions: [String: TranslationSession] = [:]

  static func same(_ a: String, _ b: String) -> Bool {
    Locale.Language(identifier: a).languageCode == Locale.Language(identifier: b).languageCode
  }

  /// Varianti regionali da offrire: le altre (en-IE, de-AT…) allungano il menu senza cambiare la traduzione.
  private static let regional: Set<String> = ["en-GB", "pt-PT", "fr-CA", "es-MX", "zh-TW", "zh-HK", "ar-SA"]

  /// Codici minimi ("en", "en-GB", "zh-TW"…) delle lingue supportate dal sistema.
  static func supported() async -> [String] {
    Set(await LanguageAvailability().supportedLanguages.map(\.minimalIdentifier)).filter { !$0.contains("-") || regional.contains($0) }
  }

  func translate(_ text: String, from code: String, to target: String) async throws -> String {
    let src = Locale.Language(identifier: code), dst = Locale.Language(identifier: target)
    let pair = "\(code)>\(target)"
    guard await LanguageAvailability().status(from: src, to: dst) == .installed else {
      sessions[pair] = nil; throw Err.notInstalled("\(languageName(code)) → \(languageName(target))")
    }
    let s = sessions[pair] ?? TranslationSession(installedSource: src, target: dst, preferredStrategy: .highFidelity)
    sessions[pair] = s
    do { return try await s.translate(text).targetText } catch { sessions[pair] = nil; throw error }  // la prossima volta sessione nuova
  }
}
