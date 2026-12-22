import Foundation

enum Shared {
    static let appGroup = "group.com.hanzhenghang.screentranslate"
    static let broadcastBundleID = "com.hanzhenghang.screentranslate.broadcast"

    static var defaults: UserDefaults {
        UserDefaults(suiteName: appGroup) ?? .standard
    }

    enum Key {
        static let sourceLanguage = "sourceLanguage"   // "auto" or BCP-47 code
        static let targetLanguage = "targetLanguage"
        static let latestOriginal = "latestOriginal"
        static let latestTranslation = "latestTranslation"
        static let updatedAt = "updatedAt"
        static let region = "region"               // full / top / bottom
        static let history = "history"             // [String], newest last
    }

    struct LanguageOption: Identifiable, Hashable {
        let code: String
        let name: String
        var id: String { code }
    }

    static let sourceOptions: [LanguageOption] = [
        .init(code: "auto", name: "自动识别"),
        .init(code: "en", name: "英语"),
        .init(code: "ja", name: "日语"),
        .init(code: "ko", name: "韩语"),
        .init(code: "zh-Hant", name: "繁体中文"),
        .init(code: "fr", name: "法语"),
        .init(code: "de", name: "德语"),
        .init(code: "es", name: "西班牙语"),
        .init(code: "ru", name: "俄语"),
        .init(code: "th", name: "泰语"),
        .init(code: "vi", name: "越南语"),
    ]

    static let targetOptions: [LanguageOption] = [
        .init(code: "zh-Hans", name: "简体中文"),
        .init(code: "en", name: "英语"),
        .init(code: "ja", name: "日语"),
        .init(code: "ko", name: "韩语"),
        .init(code: "zh-Hant", name: "繁体中文"),
    ]

    /// Vision OCR recognition languages for a source code.
    static func ocrLanguages(for source: String) -> [String] {
        switch source {
        case "ja": return ["ja-JP", "en-US"]
        case "ko": return ["ko-KR", "en-US"]
        case "zh-Hant": return ["zh-Hant", "en-US"]
        case "zh-Hans": return ["zh-Hans", "en-US"]
        case "en": return ["en-US"]
        case "fr": return ["fr-FR", "en-US"]
        case "de": return ["de-DE", "en-US"]
        case "es": return ["es-ES", "en-US"]
        case "ru": return ["ru-RU", "en-US"]
        case "th": return ["th-TH", "en-US"]
        case "vi": return ["vi-VT", "en-US"]
        default: return ["en-US", "ja-JP", "ko-KR", "zh-Hans", "zh-Hant"]
        }
    }
}
