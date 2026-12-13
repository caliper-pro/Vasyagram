import Foundation

/// exteraGram stores a language code. Apple Speech needs a locale, including the region.
public enum SGSpeechSettings {
    public static let automatic = "none"
    private static let locales = [
        "en": "en-US", "es": "es-ES", "zh": "zh-CN", "hi": "hi-IN", "fa": "fa-IR",
        "fr": "fr-FR", "ru": "ru-RU", "pt": "pt-BR", "de": "de-DE", "ja": "ja-JP",
        "ko": "ko-KR", "it": "it-IT", "uk": "uk-UA", "gu": "gu-IN", "pl": "pl-PL",
        "nl": "nl-NL", "tr": "tr-TR", "vi": "vi-VN", "cs": "cs-CZ", "uz": "uz-UZ",
        "eo": "eo", "kk": "kk-KZ", "tg": "tg-TJ", "ca": "ca-ES"
    ]
    // Backups remain portable even when the current phone lacks the selected model.
    public static let languages = [automatic] + locales.keys.sorted()

    public static var recognitionLanguage: String {
        get {
            guard let code = UserDefaults.standard.string(forKey: "sg.extera.recognitionLanguage"), languages.contains(code) else { return automatic }
            return code
        }
        set {
            guard languages.contains(newValue) else { return }
            UserDefaults.standard.set(newValue, forKey: "sg.extera.recognitionLanguage")
        }
    }

    public static var postprocessingWithAi: Bool {
        get { UserDefaults.standard.bool(forKey: "sg.extera.postprocessingWithAi") }
        set { UserDefaults.standard.set(newValue, forKey: "sg.extera.postprocessingWithAi") }
    }

    public static func locale(for code: String) -> String? {
        return locales[code]
    }

    /// A manual language overrides the Premium backend for voice notes only.
    public static func localRequest(isVoice: Bool, usesApple: Bool, predicted: String?, appLocale: String) -> (locale: String, explicit: Bool)? {
        if isVoice, let locale = locales[recognitionLanguage] {
            return (locale, true)
        }
        guard usesApple else { return nil }
        let prediction = predicted?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return (prediction.isEmpty ? appLocale : prediction, false)
    }
}
