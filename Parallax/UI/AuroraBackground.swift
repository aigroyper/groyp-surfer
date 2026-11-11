import AVFoundation
import CoreImage
import SwiftUI

/// The Umbra new-tab ambient layer: aurora video, a center veil, and fine grain.
/// The clip plays forward, then a pre-rendered reverse copy, also played forward.
/// CSS equivalent in umbra-newtab: `object-fit: cover`, `brightness(1.35) saturate(1.25)`,
/// a 25% black radial veil, and grain at 5% opacity. Reduced motion shows the still poster.
struct AuroraBackground: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Color(hex: 0x08080A)
            if let poster = AuroraMedia.poster {
                Image(nsImage: poster)
                    .resizable()
                    .scaledToFill()
            }
            if let url = AuroraMedia.videoURL, !reduceMotion {
                AuroraVideo(forward: url, reverse: AuroraMedia.reverseVideoURL)
            }
            veil
            grain
        }
        .clipped()
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// `radial-gradient(70% 60% at 50% 50%, rgb(0 0 0 / .25), transparent)`.
    private var veil: some View {
        GeometryReader { geo in
            RadialGradient(
                colors: [Color.black.opacity(0.25), Color.black.opacity(0)],
                center: .center,
                startRadius: 0,
                endRadius: max(geo.size.width, geo.size.height) * 0.42
            )
        }
    }

    private var grain: some View {
        Image(nsImage: AuroraGrain.image)
            .resizable(resizingMode: .tile)
            .opacity(0.05)
    }
}

enum AuroraMedia {
    static let videoURL = Bundle.main.url(forResource: "aurora", withExtension: "mp4")
    /// Same frames as `aurora.mp4`, stored last-to-first so playback never decodes backward.
    static let reverseVideoURL = Bundle.main.url(forResource: "aurora-reverse", withExtension: "mp4")

    /// Poster with the same grade as the moving video, so reduced motion matches a paused frame.
    static let poster: NSImage? = {
        guard let url = Bundle.main.url(forResource: "aurora-poster", withExtension: "png"),
              let image = NSImage(contentsOf: url) else { return nil }
        return AuroraGrade.still(from: image)
    }()
}

/// CSS `brightness(1.35) saturate(1.25)`, as one matrix. Brightness scales the channels,
/// then the SVG/CSS saturate matrix mixes toward luminance.
enum AuroraGrade {
    static let brightness = 1.35
    static let saturation = 1.25
    static let context = CIContext(options: [.cacheIntermediates: false])

    static func apply(_ source: CIImage) -> CIImage {
        let filter = CIFilter(name: "CIColorMatrix")!
        filter.setValue(source, forKey: kCIInputImageKey)
        filter.setValue(CIVector(x: coeff(0.213, 0.787), y: coeff(0.715, -0.715), z: coeff(0.072, -0.072), w: 0), forKey: "inputRVector")
        filter.setValue(CIVector(x: coeff(0.213, -0.213), y: coeff(0.715, 0.285), z: coeff(0.072, -0.072), w: 0), forKey: "inputGVector")
        filter.setValue(CIVector(x: coeff(0.213, -0.213), y: coeff(0.715, -0.715), z: coeff(0.072, 0.928), w: 0), forKey: "inputBVector")
        filter.setValue(CIVector(x: 0, y: 0, z: 0, w: 1), forKey: "inputAVector")
        filter.setValue(CIVector(x: 0, y: 0, z: 0, w: 0), forKey: "inputBiasVector")
        return filter.outputImage ?? source
    }

    static func still(from image: NSImage) -> NSImage {
        guard let tiff = image.tiffRepresentation, let source = CIImage(data: tiff) else { return image }
        let graded = apply(source)
        guard let cg = context.createCGImage(graded, from: graded.extent) else { return image }
        return NSImage(cgImage: cg, size: image.size)
    }

    private static func coeff(_ luma: Double, _ delta: Double) -> CGFloat {
        CGFloat((luma + delta * saturation) * brightness)
    }

    static func composition(for asset: AVAsset) async -> AVVideoComposition? {
        await withCheckedContinuation { continuation in
            AVVideoComposition.videoComposition(with: asset, applyingCIFiltersWithHandler: { request in
                request.finish(with: apply(request.sourceImage), context: context)
            }, completionHandler: { composition, _ in
                continuation.resume(returning: composition)
            })
        }
    }
}

/// Forward clip followed by the reversed clip. One frame is dropped at each join
/// because that frame is already the last frame of the other half.
enum AuroraReel {
    static func make(forward: AVURLAsset, reverse: AVURLAsset) async throws -> AVMutableComposition {
        let composition = AVMutableComposition()
        guard let compositionTrack = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
              let forwardTrack = try await forward.loadTracks(withMediaType: .video).first,
              let reverseTrack = try await reverse.loadTracks(withMediaType: .video).first else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let forwardDuration = try await forwardTrack.load(.timeRange).duration
        let reverseDuration = try await reverseTrack.load(.timeRange).duration
        try compositionTrack.insertTimeRange(CMTimeRange(start: .zero, duration: forwardDuration), of: forwardTrack, at: .zero)
        let frame = CMTime(value: 1, timescale: 30)
        let trimmed = CMTimeRange(start: frame, end: CMTimeSubtract(reverseDuration, frame))
        if trimmed.duration > .zero {
            try compositionTrack.insertTimeRange(trimmed, of: reverseTrack, at: forwardDuration)
        }
        return composition
    }
}

private enum AuroraGrain {
    static let image: NSImage = {
        let noise = CIFilter(name: "CIRandomGenerator")!.outputImage!
            .cropped(to: CGRect(x: 0, y: 0, width: 160, height: 160))
        let gray = CIFilter(name: "CIColorControls", parameters: [
            kCIInputImageKey: noise,
            kCIInputSaturationKey: 0,
            kCIInputBrightnessKey: 0,
            kCIInputContrastKey: 1,
        ])!.outputImage ?? noise
        let cg = AuroraGrade.context.createCGImage(gray, from: gray.extent)!
        return NSImage(cgImage: cg, size: NSSize(width: 160, height: 160))
    }()
}

/// Full-bleed video, cropped the way CSS `object-fit: cover` crops.
/// The reverse half is a separate file played forward. Decoding backward is choppy.
private struct AuroraVideo: NSViewRepresentable {
    let forward: URL
    let reverse: URL?

    func makeNSView(context: Context) -> AuroraVideoHost {
        let host = AuroraVideoHost()
        host.play(forward: forward, reverse: reverse)
        return host
    }

    func updateNSView(_ nsView: AuroraVideoHost, context: Context) {}

    static func dismantleNSView(_ nsView: AuroraVideoHost, coordinator: ()) {
        nsView.stop()
    }
}

private final class AuroraVideoHost: NSView {
    private let playerLayer = AVPlayerLayer()
    private var player: AVQueuePlayer?
    private var looper: AVPlayerLooper?
    private var stopped = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        playerLayer.videoGravity = .resizeAspectFill
        playerLayer.backgroundColor = NSColor.clear.cgColor
        layer?.addSublayer(playerLayer)
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playerLayer.frame = bounds
        CATransaction.commit()
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func play(forward: URL, reverse: URL?) {
        let forwardAsset = AVURLAsset(url: forward)
        let reverseAsset = reverse.map(AVURLAsset.init(url:))
        Task {
            let reel: AVAsset
            if let reverseAsset, let composed = try? await AuroraReel.make(forward: forwardAsset, reverse: reverseAsset) {
                reel = composed
            } else {
                reel = forwardAsset
            }
            let grade = await AuroraGrade.composition(for: reel)
            let host = self
            await MainActor.run {
                host.start(asset: reel, grade: grade)
            }
        }
    }

    func stop() {
        stopped = true
        player?.pause()
        looper?.disableLooping()
        playerLayer.player = nil
        player?.removeAllItems()
        player = nil
        looper = nil
    }

    private func start(asset: AVAsset, grade: AVVideoComposition?) {
        guard !stopped else { return }
        let item = AVPlayerItem(asset: asset)
        item.videoComposition = grade
        let queue = AVQueuePlayer()
        queue.isMuted = true
        queue.preventsDisplaySleepDuringVideoPlayback = false
        let looper = AVPlayerLooper(player: queue, templateItem: item)
        self.player = queue
        self.looper = looper
        playerLayer.player = queue
        queue.play()
    }
}
