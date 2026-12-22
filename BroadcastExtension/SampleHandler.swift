import CoreImage
import CoreMedia
import Foundation
import ImageIO
import NaturalLanguage
import QuartzCore
import ReplayKit
import Translation
import UniformTypeIdentifiers
import Vision

/// Broadcast upload extension, Loupe-style:
/// - every ~0.5s: downscaled screen frame (720 wide JPEG) -> App Group container
/// - every ~1s: Vision OCR -> per-line translation with bounding boxes
///   -> JSON in App Group defaults, for the PiP window to draw over the frame.
/// Extension memory limit is ~50MB: never retain frames, one job at a time,
/// everything downscaled before use.
final class SampleHandler: RPBroadcastSampleHandler {
    // Concurrent so frame writes stay smooth while OCR is running.
    private let queue = DispatchQueue(label: "screentranslate.broadcast",
                                      qos: .userInitiated, attributes: .concurrent)
    private let ciContext = CIContext(options: [.cacheIntermediates: false])
    private var lastFrameTime: TimeInterval = 0
    private var lastOCRTime: TimeInterval = 0
    private var frameBusy = false
    private var ocrBusy = false
    private var lastOverlayKey = ""
    private var translationCache: [String: String] = [:]

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        Shared.saveOverlayLines([])
        lastOverlayKey = ""
        writeStatus("广播已开启，正在识别屏幕文字…")
    }

    override func broadcastFinished() {
        Shared.saveOverlayLines([])
        writeStatus("广播已停止")
    }

    override func processSampleBuffer(
        _ sampleBuffer: CMSampleBuffer,
        with sampleBufferType: RPSampleBufferType
    ) {
        guard sampleBufferType == .video else { return }
        let now = CACurrentMediaTime()
        let wantFrame = now - lastFrameTime >= 0.5 && !frameBusy
        let wantOCR = now - lastOCRTime >= 1.0 && !ocrBusy
        guard wantFrame || wantOCR else { return }
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let orientation = Self.orientation(of: sampleBuffer)

        if wantFrame {
            lastFrameTime = now
            frameBusy = true
            queue.async { [weak self] in
                guard let self else { return }
                autoreleasepool { self.writeFrame(pixelBuffer: pixelBuffer, orientation: orientation) }
                self.frameBusy = false
            }
        }
        if wantOCR {
            lastOCRTime = now
            ocrBusy = true
            queue.async { [weak self] in
                guard let self else { return }
                autoreleasepool { self.recognizeAndTranslate(pixelBuffer: pixelBuffer, orientation: orientation) }
            }
        }
    }

    private static func orientation(of sampleBuffer: CMSampleBuffer) -> CGImagePropertyOrientation {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false),
              CFArrayGetCount(attachments) > 0 else { return .up }
        let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFDictionary.self)
        guard let raw = CFDictionaryGetValue(
                dict, Unmanaged.passUnretained(RPVideoSampleOrientationKey as CFString).toOpaque())
        else { return .up }
        let number = unsafeBitCast(raw, to: NSNumber.self)
        return CGImagePropertyOrientation(rawValue: number.uint32Value) ?? .up
    }

    // MARK: - Frame -> shared container

    private func scaledImage(pixelBuffer: CVPixelBuffer,
                             orientation: CGImagePropertyOrientation,
                             targetWidth: CGFloat) -> CIImage? {
        var image = CIImage(cvPixelBuffer: pixelBuffer).oriented(orientation)
        let extent = image.extent
        guard extent.width > 0, extent.height > 0 else { return nil }
        if extent.origin != .zero {
            image = image.transformed(by: CGAffineTransform(translationX: -extent.origin.x,
                                                            y: -extent.origin.y))
        }
        let scale = min(1, targetWidth / extent.width)
        if scale < 1 {
            image = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        }
        return image
    }

    private func writeFrame(pixelBuffer: CVPixelBuffer, orientation: CGImagePropertyOrientation) {
        guard let url = Shared.frameFileURL,
              let image = scaledImage(pixelBuffer: pixelBuffer, orientation: orientation, targetWidth: 720),
              let data = ciContext.jpegRepresentation(
                  of: image,
                  colorSpace: CGColorSpaceCreateDeviceRGB(),
                  options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.6])
        else { return }
        // Atomic replace so the main app never reads a half-written file.
        let tmp = url.appendingPathExtension("tmp")
        do {
            try data.write(to: tmp)
            _ = try FileManager.default.replaceItemAt(url, withItemAt: tmp)
            Shared.defaults.set(Date().timeIntervalSince1970, forKey: Shared.Key.frameUpdatedAt)
        } catch {
            try? FileManager.default.removeItem(at: tmp)
        }
    }

    // MARK: - OCR + per-line translation

    private struct RawLine {
        var text: String
        var box: CGRect   // Vision normalized, origin bottom-left
    }

    private func recognizeAndTranslate(pixelBuffer: CVPixelBuffer,
                                       orientation: CGImagePropertyOrientation) {
        let defaults = Shared.defaults
        let sourceCode = defaults.string(forKey: Shared.Key.sourceLanguage) ?? "auto"
        let targetCode = defaults.string(forKey: Shared.Key.targetLanguage) ?? "zh-Hans"

        // OCR on a 1080-wide copy: much faster than full res, still reads chat text.
        guard let scaled = scaledImage(pixelBuffer: pixelBuffer, orientation: orientation, targetWidth: 1080),
              let cgImage = ciContext.createCGImage(scaled, from: scaled.extent) else {
            ocrBusy = false
            return
        }

        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = Shared.ocrLanguages(for: sourceCode)
        request.usesLanguageCorrection = true
        request.minimumTextHeight = 0.014
        // Region of interest uses Vision coordinates (origin bottom-left).
        switch defaults.string(forKey: Shared.Key.region) ?? "full" {
        case "top":
            request.regionOfInterest = CGRect(x: 0, y: 0.5, width: 1, height: 0.5)
        case "bottom":
            request.regionOfInterest = CGRect(x: 0, y: 0, width: 1, height: 0.5)
        default:
            break
        }

        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        do {
            try handler.perform([request])
        } catch {
            ocrBusy = false
            return
        }

        var seen = Set<String>()
        let rawLines: [RawLine] = (request.results ?? [])
            .sorted { $0.boundingBox.origin.y > $1.boundingBox.origin.y }
            .compactMap { obs -> RawLine? in
                guard let c = obs.topCandidates(1).first, c.confidence > 0.5 else { return nil }
                let t = c.string.trimmingCharacters(in: .whitespacesAndNewlines)
                guard Self.isWorthTranslating(t, targetCode: targetCode) else { return nil }
                guard seen.insert(t).inserted else { return nil }
                return RawLine(text: t, box: obs.boundingBox)
            }
        let lines = Array(rawLines.prefix(24))

        guard !lines.isEmpty else {
            if !lastOverlayKey.isEmpty {
                lastOverlayKey = ""
                Shared.saveOverlayLines([])
            }
            ocrBusy = false
            return
        }

        let joined = lines.map(\.text).joined(separator: "\n")
        let source = sourceCode == "auto"
            ? (Self.detectLanguage(joined) ?? "en")
            : sourceCode

        Task { [weak self] in
            guard let self else { return }
            defer { self.ocrBusy = false }

            var translations: [String: String] = [:]
            if source == targetCode {
                for line in lines { translations[line.text] = line.text }
            } else {
                let session = try? TranslationSession(
                    installedSource: Locale.Language(identifier: source),
                    target: Locale.Language(identifier: targetCode)
                )
                for line in lines {
                    if let cached = self.translationCache[line.text] {
                        translations[line.text] = cached
                        continue
                    }
                    guard let session,
                          let response = try? await session.translate(line.text)
                    else { continue }
                    translations[line.text] = response.targetText
                    if self.translationCache.count > 300 { self.translationCache.removeAll() }
                    self.translationCache[line.text] = response.targetText
                }
            }

            let overlay: [Shared.OverlayLine] = lines.compactMap { line in
                guard let translated = translations[line.text],
                      translated != line.text else { return nil }
                return Shared.OverlayLine(
                    original: line.text,
                    translation: translated,
                    x: Double(line.box.origin.x),
                    y: Double(line.box.origin.y),
                    w: Double(line.box.width),
                    h: Double(line.box.height)
                )
            }

            let key = overlay.map { "\($0.original)|\($0.translation)" }.joined(separator: "\n")
            guard key != self.lastOverlayKey else { return }
            self.lastOverlayKey = key
            Shared.saveOverlayLines(overlay)

            let originalText = overlay.map(\.original).joined(separator: "\n")
            let translationText = overlay.map(\.translation).joined(separator: "\n")
            if !translationText.isEmpty {
                self.publish(original: originalText, translation: translationText)
            } else if sessionUnavailable(source: source, target: targetCode) {
                self.publish(
                    original: joined,
                    translation: "翻译失败，语言包可能还没下载。\n请回「屏幕翻译」选好源语言，点「下载 / 准备语言包」。"
                )
            }
        }
    }

    private func sessionUnavailable(source: String, target: String) -> Bool {
        source != target
    }

    // MARK: - Filtering

    /// Strict filter: drop fragments, times, counts, chat chrome and own UI,
    /// keep real sentences/phrases worth overlaying.
    private static func isWorthTranslating(_ t: String, targetCode: String) -> Bool {
        guard t.count >= 2 else { return false }

        let letters = t.unicodeScalars.filter { CharacterSet.letters.contains($0) }
        guard letters.count >= 2 else { return false }
        // Mostly symbols/digits = fragment or UI chrome.
        guard Double(letters.count) / Double(t.count) >= 0.5 else { return false }

        let patterns = [
            #"^\d{1,2}:\d{2}(:\d{2})?\s*(AM|PM|am|pm)?$"#,
            #"^(周|星期)[一二三四五六日天]\s*\d{1,2}:\d{2}$"#,
            #"^\d{1,2}月\d{1,2}日.*$"#,
            #"^\d+\s*(位成员|人已读|已读|条消息|个赞)$"#,
            #"^.*\d+\s*位用户已读$"#,
            #"^\d+(\.\d+)?%?$"#,
            #"^[#@]\S+$"#,
        ]
        for pattern in patterns where t.range(of: pattern, options: .regularExpression) != nil {
            return false
        }

        let ownUI = ["屏幕翻译", "最新译文", "最近译文", "开启翻译小窗", "关闭翻译小窗",
                     "下载 / 准备语言包", "实时屏幕翻译", "等待翻译", "语音播报译文",
                     "灵动岛显示译文", "开启 / 停止屏幕广播", "翻译区域", "全屏", "上半屏", "下半屏"]
        if ownUI.contains(where: { t.contains($0) }) { return false }

        // Already in the target language (e.g. pure Chinese UI when target is
        // Chinese): overlaying it adds nothing.
        if targetCode.hasPrefix("zh") {
            let hasForeign = t.unicodeScalars.contains { scalar in
                (0x3040...0x30FF).contains(scalar.value) ||   // kana
                (0xAC00...0xD7A3).contains(scalar.value) ||   // hangul
                (0x0400...0x04FF).contains(scalar.value) ||   // cyrillic
                (0x0E00...0x0E7F).contains(scalar.value)      // thai
            }
            let latinLetters = t.unicodeScalars.filter {
                (0x41...0x5A).contains($0.value) || (0x61...0x7A).contains($0.value)
            }.count
            if !hasForeign && latinLetters < 4 { return false }
        }
        return true
    }

    // MARK: - Publish (voice / island / history)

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
