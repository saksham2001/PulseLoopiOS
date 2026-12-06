import Foundation

/// Resolves the app's active output language for AI Coach prompts and summaries
/// (ported from Android `CoachLanguage.kt`, PR #146).
///
/// The name comes from the `coach_language` localized string (`"Russian"` in
/// `Localizable.xcstrings` for `ru`, `"English"` otherwise) rather than the raw
/// device locale, so it matches whichever translation iOS actually resolved.
enum CoachLanguage {

    /// English name of the app's resolved language (e.g. `"Russian"`), or `nil` when English.
    static func languageName(bundle: Bundle = .main) -> String? {
        let resolved = bundle.localizedString(forKey: "coach_language", value: "English", table: nil)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !resolved.isEmpty,
              resolved != "coach_language",
              resolved.caseInsensitiveCompare("English") != .orderedSame else {
            return nil
        }
        return resolved
    }

    /// Instruction appended to the developer prompt when the app is not in English.
    static func outputLanguageInstruction(
        what: String = "every user-visible field of your response",
        language: String? = languageName()
    ) -> String {
        guard let language, !language.isEmpty else { return "" }
        return "\n\nWrite \(what) in \(language) — the user's app language — even though these " +
            "instructions and the context packet are in English. Keep JSON keys, enum values, " +
            "and tool arguments in English."
    }
}
