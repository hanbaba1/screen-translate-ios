import ActivityKit
import AVFoundation
import Foundation

/// Keeps the app alive in background (silent audio loop) so it can poll
/// the broadcast extension's translations, speak them, and update the
/// Live Activity / Dynamic Island.
@MainActor
final class BackgroundTranslator: ObservableObject {
    static let shared = BackgroundTranslator()
    @Published var voiceOn = false
    @Published var islandOn = false

    private let synthesizer = AVSpeechSynthesizer()
    private var silentPlayer: AVAudioPlayer?
    private var timer: Timer?
    private var lastSpoken = ""
    private var activity: Activity<TranslationActivityAttributes>?

    func setVoice(_ on: Bool) {
        voiceOn = on
        updateRunning()
    }

    func setIsland(_ on: Bool) {
        islandOn = on
        if on { startActivity() } else { endActivity() }
        updateRunning()
    }

    private func updateRunning() {
        if voiceOn || islandOn {
            startKeepAlive()
            timer?.invalidate()
            timer = Timer.scheduledTimer(withTimeInterval: 0.7, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.poll() }
            }
        } else {
            timer?.invalidate(); timer = nil
            silentPlayer?.stop(); silentPlayer = nil
            synthesizer.stopSpeaking(at: .immediate)
        }
    }

    private func startKeepAlive() {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try session.setActive(true)
        } catch {}
        if silentPlayer == nil, let player = try? AVAudioPlayer(data: Self.silentWav()) {
            player.numberOfLoops = -1
            player.volume = 0.01
            player.prepareToPlay()
            player.play()
            silentPlayer = player
        }
    }

    private func poll() {
        let translation = Shared.defaults.string(forKey: Shared.Key.latestTranslation) ?? ""
        guard !translation.isEmpty, translation != lastSpoken else { return }
        lastSpoken = translation
        if voiceOn { speak(translation) }
        if islandOn { updateActivity(translation) }
    }

    private func speak(_ text: String) {
        let target = Shared.defaults.string(forKey: Shared.Key.targetLanguage) ?? "zh-Hans"
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(language: target)
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate
        synthesizer.speak(utterance)
    }

    private func startActivity() {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        let attributes = TranslationActivityAttributes(title: "屏幕翻译")
        let state = TranslationActivityAttributes.ContentState(translation: "等待翻译…")
        activity = try? Activity.request(
            attributes: attributes,
            content: ActivityContent(state: state, staleDate: nil)
        )
    }

    private func updateActivity(_ text: String) {
        guard let activity else { startActivity(); return }
        let state = TranslationActivityAttributes.ContentState(translation: text)
        Task { await activity.update(ActivityContent(state: state, staleDate: nil)) }
    }

    private func endActivity() {
        guard let activity else { return }
        self.activity = nil
        Task { await activity.end(nil, dismissalPolicy: .immediate) }
    }

    private static func silentWav() -> Data {
        // 1 second of 8kHz 16-bit mono silence.
        var data = Data()
        let sampleRate = 8000
        let byteCount = sampleRate * 2
        func append32(_ v: UInt32) { var x = v.littleEndian; data.append(Data(bytes: &x, count: 4)) }
        func append16(_ v: UInt16) { var x = v.littleEndian; data.append(Data(bytes: &x, count: 2)) }
        data.append("RIFF".data(using: .ascii)!); append32(UInt32(36 + byteCount))
        data.append("WAVEfmt ".data(using: .ascii)!); append32(16); append16(1); append16(1)
        append32(UInt32(sampleRate)); append32(UInt32(sampleRate * 2)); append16(2); append16(16)
        data.append("data".data(using: .ascii)!); append32(UInt32(byteCount))
        data.append(Data(count: byteCount))
        return data
    }
}
