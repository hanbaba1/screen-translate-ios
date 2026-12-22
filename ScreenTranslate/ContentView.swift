import NaturalLanguage
import PhotosUI
import ReplayKit
import SwiftUI
import Translation
import Vision

struct ContentView: View {
    @StateObject private var pip = PiPManager()
    @ObservedObject private var background = BackgroundTranslator.shared
    @State private var sourceCode: String =
        Shared.defaults.string(forKey: Shared.Key.sourceLanguage) ?? "auto"
    @State private var targetCode: String =
        Shared.defaults.string(forKey: Shared.Key.targetLanguage) ?? "zh-Hans"
    @State private var translationConfig: TranslationSession.Configuration?
    @State private var latestOriginal = ""
    @State private var latestTranslation = ""
    @State private var status = ""
    @State private var photoItem: PhotosPickerItem?
    @State private var screenshotResult = ""
    @State private var isTranslatingScreenshot = false
    @State private var region: String =
        Shared.defaults.string(forKey: Shared.Key.region) ?? "full"
    @State private var history: [String] = []

    private let pollTimer = Timer.publish(every: 0.7, on: .main, in: .common).autoconnect()

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    languageSection
                    broadcastSection
                    latestSection
                    screenshotSection
                    helpSection
                }
                .padding()
            }
            .navigationTitle("屏幕翻译")
        }
        .translationTask(translationConfig) { session in
            do {
                try await session.prepareTranslation()
                await MainActor.run { status = "语言包已准备好" }
            } catch {
                await MainActor.run { status = "语言包准备失败：\(error.localizedDescription)" }
            }
        }
        .onReceive(pollTimer) { _ in pollLatest() }
        .onChange(of: sourceCode) { _, _ in saveLanguages() }
        .onChange(of: targetCode) { _, _ in saveLanguages() }
        .onChange(of: photoItem) { _, newItem in
            guard let newItem else { return }
            Task { await translateScreenshot(item: newItem) }
        }
    }

    // MARK: - Sections

    private var languageSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("语言").font(.headline)
            HStack {
                Picker("源语言", selection: $sourceCode) {
                    ForEach(Shared.sourceOptions) { Text($0.name).tag($0.code) }
                }
                Image(systemName: "arrow.right")
                Picker("目标语言", selection: $targetCode) {
                    ForEach(Shared.targetOptions) { Text($0.name).tag($0.code) }
                }
            }
            .pickerStyle(.menu)
            Button {
                saveLanguages()
                prepareLanguagePack()
            } label: {
                Label("下载 / 准备语言包", systemImage: "arrow.down.circle")
            }
            .buttonStyle(.borderedProminent)
            if !status.isEmpty {
                Text(status).font(.footnote).foregroundStyle(.secondary)
            }
            Text("第一次用某个语言要先下载语言包（苹果本机翻译，下载后断网也能用）。自动识别时建议也把常用源语言选一次下载。")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    private var broadcastSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("实时屏幕翻译").font(.headline)
            Text("1. 点下面按钮开启屏幕广播，选「屏幕翻译广播」\n2. 点「开启翻译小窗」\n3. 切到游戏、视频或聊天软件（微信 / WhatsApp / Instagram 都行），小窗里显示屏幕画面，译文贴在原文位置")
                .font(.subheadline)
            Picker("翻译区域", selection: $region) {
                Text("全屏").tag("full")
                Text("上半屏").tag("top")
                Text("下半屏").tag("bottom")
            }
            .pickerStyle(.segmented)
            .onChange(of: region) { _, newValue in
                Shared.defaults.set(newValue, forKey: Shared.Key.region)
            }
            Text("聊天时可选下半屏或上半屏，只翻聊天区，识别更快。")
                .font(.footnote).foregroundStyle(.secondary)
            HStack(spacing: 16) {
                BroadcastPickerView()
                    .frame(width: 56, height: 56)
                Text("开启 / 停止屏幕广播").font(.subheadline)
            }
            Button {
                pip.toggle()
            } label: {
                Label(pip.isActive ? "关闭翻译小窗" : "开启翻译小窗",
                      systemImage: pip.isActive ? "pip.exit" : "pip.enter")
            }
            .buttonStyle(.borderedProminent)
            Toggle("语音播报译文（不用小窗）", isOn: Binding(
                get: { background.voiceOn },
                set: { background.setVoice($0) }
            ))
            Toggle("灵动岛显示译文（不用小窗）", isOn: Binding(
                get: { background.islandOn },
                set: { background.setIsland($0) }
            ))
            Text("开广播后打开上面任意一个，切到游戏/聊天即可，不用开小窗。")
                .font(.footnote).foregroundStyle(.secondary)
            if !pip.statusMessage.isEmpty {
                Text(pip.statusMessage).font(.footnote).foregroundStyle(.secondary)
            }
            // Host view for the PiP display layer (kept tiny, in hierarchy).
            PiPHostView(manager: pip)
                .frame(width: 90, height: 195)
                .clipShape(RoundedRectangle(cornerRadius: 8))
        }
    }

    private var latestSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("最新译文").font(.headline)
            if latestTranslation.isEmpty {
                Text("还没有译文。开启广播后，屏幕上的文字会自动识别翻译。")
                    .font(.subheadline).foregroundStyle(.secondary)
            } else {
                Text(latestTranslation)
                    .font(.body)
                    .textSelection(.enabled)
                if !latestOriginal.isEmpty {
                    Text(latestOriginal)
                        .font(.footnote).foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                if history.count > 1 {
                    Divider()
                    Text("最近译文（最新在上）").font(.subheadline).bold()
                    ForEach(Array(history.dropLast().reversed().enumerated()), id: \.offset) { _, item in
                        Text(item)
                            .font(.footnote).foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                }
            }
        }
    }

    private var screenshotSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("截图翻译（兜底）").font(.headline)
            PhotosPicker(selection: $photoItem, matching: .images) {
                Label("选一张截图翻译", systemImage: "photo.on.rectangle")
            }
            .buttonStyle(.bordered)
            if isTranslatingScreenshot {
                ProgressView("识别翻译中…")
            }
            if !screenshotResult.isEmpty {
                Text(screenshotResult).font(.body).textSelection(.enabled)
            }
        }
    }

    private var helpSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("说明").font(.headline)
            Text("识别和翻译都在手机本机完成，免费不限时，画面和聊天内容不上传、不保存。游戏、视频、微信 / WhatsApp / Instagram 聊天都能翻。禁止录屏的 App（银行、部分视频）翻不了。签名时需要 App Group 权限：用 Apple ID 签名，或用带 App Group 的证书，广播扩展才能把译文传给小窗。")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    // MARK: - Logic

    private func saveLanguages() {
        Shared.defaults.set(sourceCode, forKey: Shared.Key.sourceLanguage)
        Shared.defaults.set(targetCode, forKey: Shared.Key.targetLanguage)
    }

    private func prepareLanguagePack() {
        let source: Locale.Language? = sourceCode == "auto"
            ? nil
            : Locale.Language(identifier: sourceCode)
        let target = Locale.Language(identifier: targetCode)
        if var config = translationConfig {
            config.source = source
            config.target = target
            config.invalidate()
            translationConfig = config
        } else {
            translationConfig = TranslationSession.Configuration(source: source, target: target)
        }
        status = "正在准备语言包，如弹出下载请确认…"
    }

    private func pollLatest() {
        let defaults = Shared.defaults
        let translation = defaults.string(forKey: Shared.Key.latestTranslation) ?? ""
        let original = defaults.string(forKey: Shared.Key.latestOriginal) ?? ""
        let newHistory = defaults.stringArray(forKey: Shared.Key.history) ?? []
        if newHistory != history {
            history = newHistory
        }
        if translation != latestTranslation {
            latestTranslation = translation
            latestOriginal = original
            if !translation.isEmpty {
                // PiP shows the newest lines first, with recent history below.
                let recent = Array(newHistory.suffix(3).reversed())
                pip.update(text: recent.joined(separator: "\n———\n"))
            }
        }
    }

    private func translateScreenshot(item: PhotosPickerItem) async {
        isTranslatingScreenshot = true
        defer { isTranslatingScreenshot = false }
        do {
            guard let data = try await item.loadTransferable(type: Data.self),
                  let image = UIImage(data: data),
                  let cgImage = image.cgImage else {
                screenshotResult = "图片读取失败"
                return
            }
            let text = try await Self.recognizeText(
                in: cgImage,
                languages: Shared.ocrLanguages(for: sourceCode)
            )
            guard !text.isEmpty else {
                screenshotResult = "没识别到文字"
                return
            }
            let source = sourceCode == "auto"
                ? Self.detectLanguage(text) ?? "en"
                : sourceCode
            let session = try TranslationSession(
                installedSource: Locale.Language(identifier: source),
                target: Locale.Language(identifier: targetCode)
            )
            let response = try await session.translate(text)
            screenshotResult = response.targetText
        } catch {
            screenshotResult = "翻译失败：\(error.localizedDescription)\n可能语言包还没下载，先在上面选好源语言点「下载 / 准备语言包」。"
        }
    }

    static func recognizeText(in cgImage: CGImage, languages: [String]) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            let request = VNRecognizeTextRequest { request, error in
                if let error {
                    continuation.resume(throwing: error)
                    return
                }
                let lines = (request.results as? [VNRecognizedTextObservation] ?? [])
                    .compactMap { $0.topCandidates(1).first?.string }
                continuation.resume(returning: lines.joined(separator: "\n"))
            }
            request.recognitionLevel = .accurate
            request.recognitionLanguages = languages
            request.usesLanguageCorrection = false
            let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
            do {
                try handler.perform([request])
            } catch {
                continuation.resume(throwing: error)
            }
        }
    }

    static func detectLanguage(_ text: String) -> String? {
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

// MARK: - UIKit bridges

struct BroadcastPickerView: UIViewRepresentable {
    func makeUIView(context: Context) -> RPSystemBroadcastPickerView {
        let view = RPSystemBroadcastPickerView(
            frame: CGRect(x: 0, y: 0, width: 56, height: 56)
        )
        if let bundleID = Bundle.main.bundleIdentifier {
            view.preferredExtension = bundleID + ".broadcast"
        }
        view.showsMicrophoneButton = false
        return view
    }

    func updateUIView(_ uiView: RPSystemBroadcastPickerView, context: Context) {}
}

struct PiPHostView: UIViewRepresentable {
    let manager: PiPManager

    func makeUIView(context: Context) -> UIView {
        manager.makeHostView()
    }

    func updateUIView(_ uiView: UIView, context: Context) {}
}
