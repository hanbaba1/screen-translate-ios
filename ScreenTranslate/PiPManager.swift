import AVFoundation
import AVKit
import CoreMedia
import CoreImage
import UIKit

/// Floating picture-in-picture window, Loupe-style: shows the shared screen
/// frame itself with each translation drawn over its original position.
/// Polls the App Group container every 0.3s and only redraws when the
/// frame or the overlay lines actually changed.
@MainActor
final class PiPManager: NSObject, ObservableObject {
    @Published var isActive = false
    @Published var statusMessage = ""

    private let displayLayer = AVSampleBufferDisplayLayer()
    private let ciContext = CIContext(options: [.cacheIntermediates: false])
    private var pipController: AVPictureInPictureController?
    private var hostView: UIView?
    private var fallbackText = "等待翻译…\n开启屏幕广播后切到游戏，画面和译文会出现在这里。"
    private var refreshTimer: Timer?

    private var frameImage: UIImage?
    private var overlayLines: [Shared.OverlayLine] = []
    private var lastFrameStamp: TimeInterval = 0
    private var lastOverlayData: Data?
    private var canvasSize = CGSize(width: 720, height: 1560)

    /// A small host view that must be in the view hierarchy for PiP to start.
    /// Portrait, phone-shaped, so the PiP window matches the screen.
    func makeHostView() -> UIView {
        if let hostView { return hostView }
        let view = UIView(frame: CGRect(x: 0, y: 0, width: 130, height: 282))
        view.backgroundColor = .black
        displayLayer.frame = view.bounds
        displayLayer.videoGravity = .resizeAspectFill
        displayLayer.backgroundColor = UIColor.black.cgColor
        var timebase: CMTimebase?
        CMTimebaseCreateWithSourceClock(allocator: kCFAllocatorDefault, sourceClock: CMClockGetHostTimeClock(), timebaseOut: &timebase)
        if let timebase {
            CMTimebaseSetTime(timebase, time: .zero)
            CMTimebaseSetRate(timebase, rate: 1.0)
            displayLayer.controlTimebase = timebase
        }
        view.layer.addSublayer(displayLayer)
        hostView = view
        pollSharedContainer(force: true)
        return view
    }

    /// Fallback text (status / latest translation) shown until frames arrive.
    func update(text: String) {
        guard text != fallbackText else { return }
        fallbackText = text
        if frameImage == nil { enqueueFrame() }
    }

    func toggle() {
        if isActive {
            pipController?.stopPictureInPicture()
        } else {
            start()
        }
    }

    private func start() {
        guard AVPictureInPictureController.isPictureInPictureSupported() else {
            statusMessage = "这台设备不支持画中画"
            return
        }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .moviePlayback, options: [.mixWithOthers])
            try session.setActive(true)
        } catch {
            // PiP may still work; keep going.
        }

        if pipController == nil {
            let source = AVPictureInPictureController.ContentSource(
                sampleBufferDisplayLayer: displayLayer,
                playbackDelegate: self
            )
            let controller = AVPictureInPictureController(contentSource: source)
            controller.delegate = self
            controller.canStartPictureInPictureAutomaticallyFromInline = false
            controller.requiresLinearPlayback = false
            pipController = controller
        }
        pollSharedContainer(force: true)
        pipController?.startPictureInPicture()

        refreshTimer?.invalidate()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.pollSharedContainer() }
        }
    }

    // MARK: - Shared container polling

    private func pollSharedContainer(force: Bool = false) {
        var changed = force

        let stamp = Shared.defaults.double(forKey: Shared.Key.frameUpdatedAt)
        if stamp != lastFrameStamp, let url = Shared.frameFileURL,
           let data = try? Data(contentsOf: url),
           let image = UIImage(data: data) {
            lastFrameStamp = stamp
            frameImage = image
            changed = true
            updateCanvas(for: image.size)
        }

        let overlayData = Shared.defaults.data(forKey: Shared.Key.overlayLines)
        if overlayData != lastOverlayData {
            lastOverlayData = overlayData
            overlayLines = Shared.loadOverlayLines()
            changed = true
        }

        if changed { enqueueFrame() }
    }

    private func updateCanvas(for imageSize: CGSize) {
        guard imageSize.width > 0, imageSize.height > 0 else { return }
        let width: CGFloat = 720
        let height = (width * imageSize.height / imageSize.width).rounded()
        let newSize = CGSize(width: width, height: max(360, min(1560, height)))
        guard abs(newSize.height - canvasSize.height) > 8 else { return }
        canvasSize = newSize
        // Keep the PiP window aspect in sync with the content.
        let hostWidth: CGFloat = 130
        let hostHeight = (hostWidth * newSize.height / newSize.width).rounded()
        displayLayer.frame = CGRect(x: 0, y: 0, width: hostWidth, height: hostHeight)
        hostView?.frame = displayLayer.frame
    }

    // MARK: - Frame rendering

    private func enqueueFrame() {
        guard let pixelBuffer = renderFrame(),
              let sampleBuffer = makeSampleBuffer(from: pixelBuffer) else { return }
        if displayLayer.status == .failed || displayLayer.requiresFlushToResumeDecoding {
            displayLayer.flush()
        }
        displayLayer.enqueue(sampleBuffer)
    }

    private func renderFrame() -> CVPixelBuffer? {
        let size = canvasSize
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        let image = renderer.image { _ in
            UIColor.black.setFill()
            UIRectFill(CGRect(origin: .zero, size: size))

            guard let frameImage else {
                let paragraph = NSMutableParagraphStyle()
                paragraph.lineSpacing = 10
                let attributes: [NSAttributedString.Key: Any] = [
                    .font: UIFont.systemFont(ofSize: 40, weight: .semibold),
                    .foregroundColor: UIColor.white,
                    .paragraphStyle: paragraph,
                ]
                let rect = CGRect(x: 36, y: 48, width: size.width - 72, height: size.height - 96)
                (fallbackText as NSString).draw(
                    with: rect, options: [.usesLineFragmentOrigin],
                    attributes: attributes, context: nil)
                return
            }

            // Screen frame fills the window.
            frameImage.draw(in: CGRect(origin: .zero, size: size))
            // Blurred translucent patch over bottom-right (PiP corner) to break recursion.
            let patch = CGRect(x: size.width * 0.62, y: size.height * 0.55, width: size.width * 0.38, height: size.height * 0.45)
            if let cg = frameImage.cgImage, let crop = cg.cropping(to: CGRect(x: CGFloat(cg.width) * 0.62, y: CGFloat(cg.height) * 0.55, width: CGFloat(cg.width) * 0.38, height: CGFloat(cg.height) * 0.45)) {
                UIImage(cgImage: crop).draw(in: patch, blendMode: .normal, alpha: 0.35)
            }
            UIColor.white.withAlphaComponent(0.45).setFill()
            UIRectFill(patch)

            // Translation labels pasted over the original text positions.
            for line in overlayLines {
                // Vision box: normalized, origin bottom-left -> flip Y.
                let rect = CGRect(
                    x: line.x * size.width,
                    y: (1 - line.y - line.h) * size.height,
                    width: line.w * size.width,
                    height: line.h * size.height
                )
                drawLabel(line.translation, in: rect, canvas: size)
            }
        }
        guard let cgImage = image.cgImage else { return nil }
        var pixelBuffer: CVPixelBuffer?
        let attrs: [String: Any] = [
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
            kCVPixelBufferMetalCompatibilityKey as String: true,
        ]
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault, Int(size.width), Int(size.height),
            kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, attrs as CFDictionary, &pixelBuffer
        )
        guard status == kCVReturnSuccess, let buffer = pixelBuffer else { return nil }
        let ciImage = CIImage(cgImage: cgImage)
        ciContext.render(ciImage, to: buffer,
                         bounds: CGRect(origin: .zero, size: size),
                         colorSpace: CGColorSpaceCreateDeviceRGB())
        return buffer
    }

    /// Small white text on a translucent black rounded chip, sized to the
    /// original text box, wrapping to at most 3 lines and shrinking to fit.
    private func drawLabel(_ text: String, in rect: CGRect, canvas: CGSize) {
        let maxWidth = min(canvas.width - 16, max(rect.width * 1.15, 120))
        var fontSize = min(44, max(22, rect.height * 0.92))
        var textRect = CGRect.zero
        var attributes: [NSAttributedString.Key: Any] = [:]

        while fontSize >= 18 {
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineBreakMode = .byWordWrapping
            attributes = [
                .font: UIFont.systemFont(ofSize: fontSize, weight: .semibold),
                .foregroundColor: UIColor.white,
                .paragraphStyle: paragraph,
            ]
            let bound = (text as NSString).boundingRect(
                with: CGSize(width: maxWidth - 16, height: fontSize * 3.6),
                options: [.usesLineFragmentOrigin],
                attributes: attributes, context: nil)
            textRect = bound
            if bound.height <= fontSize * 3.4 { break }
            fontSize -= 4
        }

        let chipWidth = min(maxWidth, textRect.width + 16)
        let chipHeight = textRect.height + 10
        var chipX = rect.origin.x - 4
        var chipY = rect.origin.y - 3
        chipX = max(4, min(chipX, canvas.width - chipWidth - 4))
        chipY = max(4, min(chipY, canvas.height - chipHeight - 4))
        let chip = CGRect(x: chipX, y: chipY, width: chipWidth, height: chipHeight)

        UIColor.black.withAlphaComponent(0.72).setFill()
        UIBezierPath(roundedRect: chip, cornerRadius: 8).fill()
        (text as NSString).draw(
            with: chip.insetBy(dx: 8, dy: 5),
            options: [.usesLineFragmentOrigin],
            attributes: attributes, context: nil)
    }

    private func makeSampleBuffer(from pixelBuffer: CVPixelBuffer) -> CMSampleBuffer? {
        var formatDescription: CMVideoFormatDescription?
        let status = CMVideoFormatDescriptionCreateForImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: pixelBuffer,
            formatDescriptionOut: &formatDescription
        )
        guard status == noErr, let formatDescription else { return nil }

        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: 2),
            presentationTimeStamp: displayLayer.controlTimebase.map { CMTimebaseGetTime($0) } ?? CMClockGetTime(CMClockGetHostTimeClock()),
            decodeTimeStamp: .invalid
        )
        var sampleBuffer: CMSampleBuffer?
        let createStatus = CMSampleBufferCreateReadyWithImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: pixelBuffer,
            formatDescription: formatDescription,
            sampleTiming: &timing,
            sampleBufferOut: &sampleBuffer
        )
        guard createStatus == noErr, let sampleBuffer else { return nil }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(dict, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(), Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        return sampleBuffer
    }
}

extension PiPManager: AVPictureInPictureControllerDelegate {
    nonisolated func pictureInPictureControllerDidStartPictureInPicture(
        _ pictureInPictureController: AVPictureInPictureController
    ) {
        Task { @MainActor in
            self.isActive = true
            self.statusMessage = "小窗已开启，切到游戏即可"
        }
    }

    nonisolated func pictureInPictureControllerDidStopPictureInPicture(
        _ pictureInPictureController: AVPictureInPictureController
    ) {
        Task { @MainActor in
            self.isActive = false
            self.refreshTimer?.invalidate()
            self.refreshTimer = nil
        }
    }

    nonisolated func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        failedToStartPictureInPictureWithError error: Error
    ) {
        Task { @MainActor in
            self.isActive = false
            self.statusMessage = "小窗开启失败：\(error.localizedDescription)"
        }
    }
}

extension PiPManager: AVPictureInPictureSampleBufferPlaybackDelegate {
    nonisolated func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        setPlaying playing: Bool
    ) {}

    nonisolated func pictureInPictureControllerTimeRangeForPlayback(
        _ pictureInPictureController: AVPictureInPictureController
    ) -> CMTimeRange {
        CMTimeRange(start: .negativeInfinity, duration: .positiveInfinity)
    }

    nonisolated func pictureInPictureControllerIsPlaybackPaused(
        _ pictureInPictureController: AVPictureInPictureController
    ) -> Bool { false }

    nonisolated func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        didTransitionToRenderSize newRenderSize: CMVideoDimensions
    ) {}

    nonisolated func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        skipByInterval skipInterval: CMTime,
        completion: @escaping @Sendable () -> Void
    ) {
        completion()
    }
}
