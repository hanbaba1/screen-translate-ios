import CoreMedia
import Foundation
import NaturalLanguage
import QuartzCore
import ReplayKit
import Translation
import Vision

/// Broadcast upload extension: throttled screen frames -> Vision OCR ->
/// on-device translation -> App Group defaults for the main app's PiP window.
/// Extension memory limit is ~50MB: never retain frames, one OCR at a time.
final class SampleHandler: RPBroadcastSampleHandler {
    private let queue = DispatchQueue(label: "screentranslate.broadcast", qos: .userInitiated)
    private var lastProcessTime: TimeInterval = 0
    private var isBusy = false
    private var lastText = ""

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        writeStatus("广播已开启，正在识别屏幕文字…")
    }

    override func broadcastFinished() {
        writeStatus("广播已停止")
    }

    override func processSampleBuffer(
        _ sampleBuffer: CMSampleBuffer,
        with sampleBufferType: RPSampleBufferType
    ) {
        guard sampleBufferType == .video else { return }
        let now = CACurrentMediaTime()
        guard now - lastProcessTime >= 1.5, !isBusy else { return }
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        lastProcessTime = now
        isBusy = true

        queue.async { [weak self] in
            guard let self else { return }
            self.recognizeAndTranslate(pixelBuffer: pixelBuffer)
        }
    }

    // MARK: - OCR + translation

    private func recognizeAndTranslate(pixelBuffer: CVPixelBuffer) {
        let defaults = Shared.defaults
        let sourceCode = defaults.string(forKey: Shared.Key.sourceLanguage) ?? "auto"
        let targetCode = defaults.string(forKey: Shared.Key.targetLanguage) ?? "zh-Hans"

        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = Shared.ocrLanguages(for: sourceCode)
        request.usesLanguageCorrection = true
        request.minimumTextHeight = 0.012
        // Full-resolution frame + accurate OCR for small chat text.
        // Region of interest uses Vision coordinates (origin bottom-left).
        switch defaults.string(forKey: Shared.Key.region) ?? "full" {
        case "top":
            request.regionOfInterest = CGRect(x: 0, y: 0.5, width: 1, height: 0.5)
        case "bottom":
            request.regionOfInterest = CGRect(x: 0, y: 0, width: 1, height: 0.5)
        default:
            break
        }

        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, options: [:])
        do {
            try handler.perform([request])
        } catch {
            isBusy = false
            return
        }

        let lines = (request.results ?? [])
            .sorted { $0.boundingBox.origin.y > $1.boundingBox.origin.y }
            .compactMap { obs -> String? in
                guard let c = obs.topCandidates(1).first, c.confidence > 0.35 else { return nil }
                let t = c.string.trimmingCharacters(in: .whitespaces)
                guard t.count >= 2 else { return nil }
                if t.range(of: #"^\d{1,2}:\d{2}$"#, options: .regularExpression) != nil { return nil }
                let ownUI = ["屏幕翻译", "最新译文", "最近译文", "开启翻译小窗", "关闭翻译小窗", "下载 / 准备语言包", "实时屏幕翻译", "等待翻译"]
                if ownUI.contains(where: { t.contains($0) }) { return nil }
                return t
            }
        let text = lines.joined(separator: "\n")

        guard !text.isEmpty, text != lastText else {
            isBusy = false
            return
        }
        lastText = text

        let source = sourceCode == "auto"
            ? (Self.detectLanguage(text) ?? "en")
            : sourceCode
        if source == targetCode {
            publish(original: text, translation: text)
            isBusy = false
            return
        }

        Task { [weak self] in
            guard let self else { return }
            defer { self.isBusy = false }
            do {
                let session = try TranslationSession(
                    installedSource: Locale.Language(identifier: source),
                    target: Locale.Language(identifier: targetCode)
                )
                let response = try await session.translate(text)
                self.publish(original: text, translation: response.targetText)
            } catch {
                self.publish(
                    original: text,
                    translation: "翻译失败，语言包可能还没下载。\n请回「屏幕翻译」选好源语言，点「下载 / 准备语言包」。"
                )
            }
        }
    }

    private func publish(original: String, translation: String) {
        let defaults = Shared.defaults
        defaults.set(original, forKey: Shared.Key.latestOriginal)
        defaults.set(translation, forKey: Shared.Key.latestTranslation)
        defaults.set(Date().timeIntervalSince1970, forKey: Shared.Key.updatedAt)
        if !translation.isEmpty {
            var history = defaults.stringArray(forKey: Shared.Key.history) ?? []
            if history.last != translation {
                history.append(translation)
                if history.count > 30 { history.removeFirst(history.count - 30) }
                defaults.set(history, forKey: Shared.Key.history)
            }
        }
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName("com.hanzhenghang.screentranslate.updated" as CFString),
            nil, nil, true
        )
    }

    private func writeStatus(_ message: String) {
        publish(original: "", translation: message)
    }

    private static func detectLanguage(_ text: String) -> String? {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        guard let language = recognizer.dominantLanguage else { return nil }
        switch language {
        case .simplifiedChinese: return "zh-Hans"
        case .traditionalChinese: return "zh-Hant"
        default: return language.rawValue
        }
    }
}
