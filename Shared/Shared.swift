import Foundation
import Vision

enum Shared {
    /// 通用签名：不写死某张证书的 App Group。
    /// 运行时从签名后 embedded.mobileprovision 的 Entitlements 里读
    /// com.apple.security.application-groups，主 App 与广播扩展都按同一
    /// 规则（优先通用组名，否则排序后第一个）选组，保证两边选到同一个。
    /// 这样任何人的证书只要在签名时启用了应用程序组就能共用容器；
    /// 读不到描述文件时回退到通用组名。
    static let appGroup: String = {
        let fallback = "group.com.hanzhenghang.screentranslate"
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let raw = try? Data(contentsOf: url),
              let text = String(data: raw, encoding: .isoLatin1),
              let start = text.range(of: "<?xml"),
              let end = text.range(of: "</plist>"),
              let plistData = String(text[start.lowerBound..<end.upperBound]).data(using: .utf8),
              let plist = try? PropertyListSerialization.propertyList(from: plistData, format: nil),
              let dict = plist as? [String: Any],
              let entitlements = dict["Entitlements"] as? [String: Any],
              let groups = entitlements["com.apple.security.application-groups"] as? [String],
              !groups.isEmpty
        else { return fallback }
        if groups.contains(fallback) { return fallback }
        return groups.sorted().first ?? fallback
    }()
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
        static let overlayLines = "overlayLines"   // JSON [OverlayLine]
        static let frameUpdatedAt = "frameUpdatedAt"
    }

    /// One OCR line with its translation and position.
    /// x/y/w/h are normalized (0...1), Vision coordinates: origin bottom-left.
    struct OverlayLine: Codable, Equatable {
        var original: String
        var translation: String
        var x: Double
        var y: Double
        var w: Double
        var h: Double
    }

    /// App Group shared container (frame.jpg lives here).
    static var containerURL: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)
    }

    static var frameFileURL: URL? {
        containerURL?.appendingPathComponent("frame.jpg")
    }

    static func saveOverlayLines(_ lines: [OverlayLine]) {
        if let data = try? JSONEncoder().encode(lines) {
            defaults.set(data, forKey: Key.overlayLines)
        }
    }

    static func loadOverlayLines() -> [OverlayLine] {
        guard let data = defaults.data(forKey: Key.overlayLines),
              let lines = try? JSONDecoder().decode([OverlayLine].self, from: data)
        else { return [] }
        return lines
    }

    struct LanguageOption: Identifiable, Hashable {
        let code: String
        let name: String
        var id: String { code }
    }

    /// Apple 本机翻译支持的全部语言（iOS 26）。
    static let allLanguages: [LanguageOption] = [
        .init(code: "zh-Hans", name: "简体中文"),
        .init(code: "zh-Hant", name: "繁体中文"),
        .init(code: "en", name: "英语（美国）"),
        .init(code: "en-GB", name: "英语（英国）"),
        .init(code: "ja", name: "日语"),
        .init(code: "ko", name: "韩语"),
        .init(code: "id", name: "印尼语"),
        .init(code: "th", name: "泰语"),
        .init(code: "vi", name: "越南语"),
        .init(code: "fr", name: "法语"),
        .init(code: "de", name: "德语"),
        .init(code: "es", name: "西班牙语"),
        .init(code: "it", name: "意大利语"),
        .init(code: "pt-BR", name: "葡萄牙语（巴西）"),
        .init(code: "nl", name: "荷兰语"),
        .init(code: "ru", name: "俄语"),
        .init(code: "uk", name: "乌克兰语"),
        .init(code: "pl", name: "波兰语"),
        .init(code: "tr", name: "土耳其语"),
        .init(code: "ar", name: "阿拉伯语"),
        .init(code: "hi", name: "印地语"),
    ]

    static let sourceOptions: [LanguageOption] =
        [.init(code: "auto", name: "自动识别")] + allLanguages

    static let targetOptions: [LanguageOption] = allLanguages

    /// Vision OCR recognition languages for a source code,
    /// filtered to what Vision actually supports on this device.
    static func ocrLanguages(for source: String) -> [String] {
        let wanted = rawOcrLanguages(for: source)
        let supported = (try? VNRecognizeTextRequest.supportedRecognitionLanguages(
            for: .accurate,
            revision: VNRecognizeTextRequest.currentRevision
        )) ?? []
        let filtered = wanted.filter { supported.contains($0) }
        return filtered.isEmpty ? ["en-US"] : filtered
    }

    private static func rawOcrLanguages(for source: String) -> [String] {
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
        case "id": return ["id-ID", "en-US"]
        case "it": return ["it-IT", "en-US"]
        case "pt-BR": return ["pt-BR", "en-US"]
        case "nl": return ["nl-NL", "en-US"]
        case "uk": return ["uk-UA", "en-US"]
        case "pl": return ["pl-PL", "en-US"]
        case "tr": return ["tr-TR", "en-US"]
        case "ar": return ["ar-SA", "en-US"]
        case "hi": return ["hi-IN", "en-US"]
        case "en-GB": return ["en-GB"]
        default: return ["en-US", "ja-JP", "ko-KR", "zh-Hans", "zh-Hant", "id-ID"]
        }
    }
}
