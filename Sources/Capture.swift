import AppKit
import CoreMedia
import CoreVideo
import ScreenCaptureKit

final class Capture: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    let windowID: CGWindowID
    let pid: pid_t
    let rule: Rule
    let scale: CGFloat
    let fps: Int
    private(set) var cropRect: CGRect
    private(set) var windowSize: CGSize
    private var stream: SCStream!
    private let queue = DispatchQueue(label: "presenter.capture")
    private var updating = false

    var onFrame: (@MainActor (IOSurface, Capture) -> Void)?
    var onStop: (@MainActor (Capture) -> Void)?

    init(filter: SCContentFilter, windowID: CGWindowID, pid: pid_t, rule: Rule,
         crop: CGRect, windowSize: CGSize, fps: Int) {
        self.windowID = windowID
        self.pid = pid
        self.rule = rule
        self.scale = CGFloat(filter.pointPixelScale)
        self.fps = fps
        self.cropRect = crop
        self.windowSize = windowSize
        super.init()
        stream = SCStream(filter: filter, configuration: makeConfig(), delegate: self)
    }

    private func makeConfig() -> SCStreamConfiguration {
        let c = SCStreamConfiguration()
        c.sourceRect = cropRect
        c.width = max(2, Int((cropRect.width * scale).rounded()))
        c.height = max(2, Int((cropRect.height * scale).rounded()))
        c.pixelFormat = kCVPixelFormatType_32BGRA
        c.colorSpaceName = CGColorSpace.sRGB
        c.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(max(1, fps)))
        c.queueDepth = 5
        c.showsCursor = true
        // A full-screen window's toolbar is a child window parked above it; captured along, it shifts the picture down.
        if #available(macOS 14.2, *) { c.includeChildWindows = false }
        return c
    }

    func start() async throws {
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try await stream.startCapture()
    }

    func stop() {
        guard let s = stream else { return }
        Task {
            try? await s.stopCapture()
            // The stream keeps a strong reference to its output; remove it so stopped captures are freed.
            try? s.removeStreamOutput(self, type: .screen)
        }
    }

    @MainActor func update(crop: CGRect, windowSize: CGSize) {
        guard !updating else { return }
        cropRect = crop
        self.windowSize = windowSize
        updating = true
        let cfg = makeConfig()
        let s = stream
        Task { @MainActor in
            try? await s?.updateConfiguration(cfg)
            self.updating = false
        }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sb.isValid,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
              let raw = attachments.first?[.status] as? Int,
              SCFrameStatus(rawValue: raw) == .complete,
              let pb = sb.imageBuffer,
              let surfRef = CVPixelBufferGetIOSurface(pb)?.takeUnretainedValue()
        else { return }
        let surface = unsafeBitCast(surfRef, to: IOSurface.self)
        Task { @MainActor in self.onFrame?(surface, self) }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        NSLog("Presenter: stream stopped: \(error.localizedDescription)")
        Task { @MainActor in self.onStop?(self) }
    }
}
