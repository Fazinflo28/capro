import AppKit
@preconcurrency import AVFoundation
@preconcurrency import CoreMedia
@preconcurrency import ScreenCaptureKit

/// A light, low-resolution live view of the display or window you are about to record.
/// It only runs while Capro is idle; it is stopped before recording starts.
final class ScreenPreview: NSObject, SCStreamOutput, SCStreamDelegate {
    struct Info {
        var aspect: CGFloat       // width / height
        var frame: CGRect         // captured area in global screen points
    }

    let displayLayer: AVSampleBufferDisplayLayer = {
        let layer = AVSampleBufferDisplayLayer()
        layer.videoGravity = .resizeAspect
        layer.backgroundColor = NSColor.black.cgColor
        return layer
    }()

    private var stream: SCStream?
    private var generation = 0
    private let queue = DispatchQueue(label: "Capro.preview", qos: .userInitiated)

    /// Starts (or switches) the preview. If another start happens meanwhile, this one cancels itself.
    @MainActor
    func start(source: CaptureSource) async throws -> Info {
        generation += 1
        let myGeneration = generation
        await stopStream()

        let filter: SCContentFilter
        let frame: CGRect
        switch source {
        case .display(let display):
            let content = try await withTimeout(seconds: 10, what: "Listing screens for the preview") {
                try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            }
            // Leave Capro out, otherwise the preview would show itself forever (hall of mirrors).
            let mine = content.applications.filter { $0.bundleIdentifier == Bundle.main.bundleIdentifier }
            filter = SCContentFilter(display: display, excludingApplications: mine, exceptingWindows: [])
            frame = display.frame
        case .window(let window):
            filter = SCContentFilter(desktopIndependentWindow: window)
            frame = window.frame
        }

        let scale = CGFloat(filter.pointPixelScale)
        var width = frame.width * scale
        var height = frame.height * scale
        let maxWidth: CGFloat = 960
        if width > maxWidth {
            height = height * maxWidth / width
            width = maxWidth
        }
        let config = SCStreamConfiguration()
        config.width = max(2, Int(width) / 2 * 2)
        config.height = max(2, Int(height) / 2 * 2)
        config.minimumFrameInterval = CMTime(value: 1, timescale: 10)
        config.showsCursor = false        // moving the mouse no longer forces new preview frames
        config.queueDepth = 3
        config.pixelFormat = kCVPixelFormatType_32BGRA

        let newStream = SCStream(filter: filter, configuration: config, delegate: self)
        try newStream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try await withTimeout(seconds: 10, what: "Starting the live preview") {
            try await newStream.startCapture()
        }
        if myGeneration != generation {
            try? await newStream.stopCapture()
            throw CancellationError()
        }
        stream = newStream
        return Info(aspect: width / max(height, 1), frame: frame)
    }

    @MainActor
    func stop() async {
        generation += 1
        await stopStream()
        displayLayer.flushAndRemoveImage()
    }

    @MainActor
    private func stopStream() async {
        guard let current = stream else { return }
        stream = nil
        _ = try? await withTimeout(seconds: 5, what: "Stopping the live preview") {
            try await current.stopCapture()
        }
    }

    // MARK: Frames

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sampleBuffer.isValid,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let statusRaw = attachments.first?[.status] as? Int,
              SCFrameStatus(rawValue: statusRaw) == .complete
        else { return }
        Self.show(sampleBuffer, on: displayLayer)
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        ErrorLog.shared.log("Live preview stopped: \(error.localizedDescription)", projectFolder: nil)
    }

    /// Puts a frame on a display layer right away (ignoring its timestamp).
    static func show(_ sampleBuffer: CMSampleBuffer, on layer: AVSampleBufferDisplayLayer) {
        if let array = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: true),
           CFArrayGetCount(array) > 0 {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(array, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(dict,
                                 Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        _ = ObjCExceptionCatcher.catching {
            if layer.status == .failed { layer.flush() }
            // A layer that is not on screen stops taking frames; skip instead of piling them up.
            guard layer.isReadyForMoreMediaData else { return }
            layer.enqueue(sampleBuffer)
        }
    }
}
