import Foundation

@main struct SGSpeechSettingsTests {
    static func main() {
        let defaults = UserDefaults.standard
        let language = "sg.extera.recognitionLanguage"
        let punctuation = "sg.extera.postprocessingWithAi"
        let previous = [language, punctuation].map { ($0, defaults.object(forKey: $0)) }
        defer { for (key, value) in previous { defaults.set(value, forKey: key) } }
        for (key, _) in previous { defaults.removeObject(forKey: key) }

        func request(voice: Bool = true, apple: Bool = true, prediction: String? = "pt-PT") -> (locale: String, explicit: Bool)? {
            SGSpeechSettings.localRequest(isVoice: voice, usesApple: apple, predicted: prediction, appLocale: "fr")
        }
        precondition(SGSpeechSettings.recognitionLanguage == "none" && !SGSpeechSettings.postprocessingWithAi)
        precondition(request(apple: false) == nil)
        precondition(request()?.locale == "pt-PT" && request()?.explicit == false)
        precondition(request(prediction: nil)?.locale == "fr" && request(prediction: "  ")?.locale == "fr")
        SGSpeechSettings.recognitionLanguage = "ru"
        SGSpeechSettings.postprocessingWithAi = true
        precondition(request(apple: false)?.locale == "ru-RU" && request()?.explicit == true)
        precondition(request(voice: false, apple: false) == nil && request(voice: false)?.locale == "pt-PT")
        SGSpeechSettings.recognitionLanguage = "unknown"
        precondition(defaults.string(forKey: language) == "ru" && defaults.bool(forKey: punctuation))
        defaults.set("unknown", forKey: language)
        precondition(request(apple: false) == nil && SGSpeechSettings.postprocessingWithAi)
        SGSpeechSettings.recognitionLanguage = "zh"
        precondition(request()?.locale == "zh-CN")
        SGSpeechSettings.recognitionLanguage = "none"
        precondition(request(apple: false) == nil)
    }
}
