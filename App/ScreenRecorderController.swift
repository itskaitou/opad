import AVFoundation
import CoreImage
import CoreMedia
import CoreVideo
import Foundation
import QuartzCore
import ReplayKit
import UIKit
import WebKit

/// Routes `window.webkit.messageHandlers.opadWebMediaRec` events from any `BrowserTile` to the active recorder.
@MainActor final class WebMediaRecorderRouter {
    static let shared = WebMediaRecorderRouter()
    weak var activeRecorder: ScreenRecorderController?

    func receive(_ body: Any) {
        guard let event = WebMediaRecorder.parse(body) else { return }
        activeRecorder?.handleWebMediaEvent(event)
    }
}

/// Native on-iPad H.264 screen recorder writing faststart `.mp4` into `Documents/Captures/`.
///
/// Primary backend (physical iPad when `RPScreenRecorder.shared().isAvailable`):
/// - ReplayKit (`startCapture`) captures the real iPadOS GPU compositor at up to 60 fps — including
///   out-of-process `WKWebView` WebRTC video layers (Xbox Cloud Gaming, GeForce NOW, YouTube), Metal
///   120Hz GameStream, and stereo in-app game audio (`.audioApp`) plus optional mic (`.audioMic`).
///
/// Fallback backend (iOS Simulator or when ReplayKit cannot start):
/// - `CADisplayLink` -> recycled `CVPixelBufferPool` -> off-MainActor `AVAssetWriter` H.264 faststart `.mp4`.
@MainActor
final class ScreenRecorderController: ObservableObject {
    @Published private(set) var state: ScreenRecorderState = .idle
    @Published private(set) var elapsedText: String = "00:00"
    @Published private(set) var recordingMicActive: Bool = false
    @Published private(set) var activeCropRect: CGRect? = nil
    @Published private(set) var activeBackend: String = "idle"
    private(set) var lastReplayKitError: String? = nil

    var isRecording: Bool { state.isRecording }
    var startedAt: Date? { state.startedAt }

    /// Called on `@MainActor` when a recording starts or stops (drives floating corner Recording Pill).
    var onRecordingStateChanged: ((Bool, Date?) -> Void)?
    /// Called on `@MainActor` when a recording finishes writing a valid `.mp4`.
    var onFinished: ((CapturedMedia) -> Void)?
    /// Called on `@MainActor` when a recording cannot start or encounters an error.
    var onError: ((String) -> Void)?

    // MARK: - ReplayKit GPU + Audio Writer

    private final class ReplayKitWriterBox: @unchecked Sendable {
        let queue = DispatchQueue(label: "org.omarchypad.screenrecorder.replaykit", qos: .userInitiated)
        let outputURL: URL
        let fileName: String
        let includeMic: Bool
        /// Optional normalized crop rect in top-left UIKit coordinates (`0...1` along each axis).
        let normalizedCrop: CGRect?

        private let ciContext = CIContext(options: [.useSoftwareRenderer: false])
        private let lock = NSLock()
        private var closed = false
        private var writer: AVAssetWriter?
        private var videoInput: AVAssetWriterInput?
        private var adaptor: AVAssetWriterInputPixelBufferAdaptor?
        private var appAudioInput: AVAssetWriterInput?
        private var micAudioInput: AVAssetWriterInput?
        private var sessionStarted = false
        private var outWidth: Int = 0
        private var outHeight: Int = 0
        private var needsTransform = false
        private var lastVideoPTS: CMTime = .invalid
        private var lastAppAudioPTS: CMTime = .invalid
        private var lastMicAudioPTS: CMTime = .invalid
        private var frameCount: Int = 0
        private var setupError: Error?

        init(outputURL: URL, fileName: String, includeMic: Bool, normalizedCrop: CGRect?) {
            self.outputURL = outputURL
            self.fileName = fileName
            self.includeMic = includeMic
            self.normalizedCrop = normalizedCrop
        }

        func handle(_ sampleBuffer: CMSampleBuffer, type: RPSampleBufferType) {
            guard CMSampleBufferDataIsReady(sampleBuffer) else { return }
            lock.lock()
            let isClosed = closed
            lock.unlock()
            guard !isClosed else { return }

            queue.sync {
                self.lock.lock()
                let closedNow = self.closed
                self.lock.unlock()
                guard !closedNow else { return }

                switch type {
                case .video:
                    self.appendVideo(sampleBuffer)
                case .audioApp:
                    self.appendAudio(sampleBuffer, isMic: false)
                case .audioMic:
                    if self.includeMic { self.appendAudio(sampleBuffer, isMic: true) }
                @unknown default:
                    break
                }
            }
        }

        private func ensureWriter(for pixelBuffer: CVPixelBuffer) -> Bool {
            if writer != nil { return true }
            if setupError != nil { return false }

            let srcW = CVPixelBufferGetWidth(pixelBuffer)
            let srcH = CVPixelBufferGetHeight(pixelBuffer)
            guard srcW >= 2, srcH >= 2 else { return false }

            let cropPixelW: CGFloat
            let cropPixelH: CGFloat
            if let norm = normalizedCrop {
                cropPixelW = max(2, CGFloat(srcW) * norm.width)
                cropPixelH = max(2, CGFloat(srcH) * norm.height)
            } else {
                cropPixelW = CGFloat(srcW)
                cropPixelH = CGFloat(srcH)
            }

            let dims = ScreenRecorderPolicy.outputDimensions(
                sourceWidth: cropPixelW,
                sourceHeight: cropPixelH,
                scale: 1,
                maxLongEdge: ScreenRecorderPolicy.maxLongEdge
            )
            self.outWidth = dims.width
            self.outHeight = dims.height
            self.needsTransform = (normalizedCrop != nil) || (dims.width != srcW) || (dims.height != srcH)

            do {
                let w = try AVAssetWriter(outputURL: outputURL, fileType: .mp4)
                w.shouldOptimizeForNetworkUse = true

                let videoSettings: [String: Any] = [
                    AVVideoCodecKey: AVVideoCodecType.h264,
                    AVVideoWidthKey: dims.width,
                    AVVideoHeightKey: dims.height,
                    AVVideoCompressionPropertiesKey: [
                        AVVideoAverageBitRateKey: 12_000_000,
                        AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                        AVVideoMaxKeyFrameIntervalKey: 120
                    ]
                ]
                let vIn = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
                vIn.expectsMediaDataInRealTime = true
                guard w.canAdd(vIn) else {
                    throw NSError(domain: "OPadScreenRecorder", code: 10, userInfo: [NSLocalizedDescriptionKey: "Cannot attach ReplayKit H.264 input"])
                }
                w.add(vIn)

                var pxAdaptor: AVAssetWriterInputPixelBufferAdaptor? = nil
                if self.needsTransform {
                    let attrs: [String: Any] = [
                        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                        kCVPixelBufferWidthKey as String: dims.width,
                        kCVPixelBufferHeightKey as String: dims.height,
                        kCVPixelBufferIOSurfacePropertiesKey as String: [:]
                    ]
                    pxAdaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: vIn, sourcePixelBufferAttributes: attrs)
                }

                let appAudioSettings: [String: Any] = [
                    AVFormatIDKey: kAudioFormatMPEG4AAC,
                    AVSampleRateKey: 44100.0,
                    AVNumberOfChannelsKey: 2,
                    AVEncoderBitRateKey: 128_000
                ]
                let aIn = AVAssetWriterInput(mediaType: .audio, outputSettings: appAudioSettings)
                aIn.expectsMediaDataInRealTime = true
                if w.canAdd(aIn) {
                    w.add(aIn)
                    self.appAudioInput = aIn
                }

                if includeMic {
                    let micSettings: [String: Any] = [
                        AVFormatIDKey: kAudioFormatMPEG4AAC,
                        AVSampleRateKey: 44100.0,
                        AVNumberOfChannelsKey: 1,
                        AVEncoderBitRateKey: 96_000
                    ]
                    let mIn = AVAssetWriterInput(mediaType: .audio, outputSettings: micSettings)
                    mIn.expectsMediaDataInRealTime = true
                    if w.canAdd(mIn) {
                        w.add(mIn)
                        self.micAudioInput = mIn
                    }
                }

                guard w.startWriting() else {
                    throw w.error ?? NSError(domain: "OPadScreenRecorder", code: 11, userInfo: [NSLocalizedDescriptionKey: "ReplayKit AVAssetWriter failed to start"])
                }
                self.writer = w
                self.videoInput = vIn
                self.adaptor = pxAdaptor
                return true
            } catch {
                self.setupError = error
                return false
            }
        }

        private func appendVideo(_ sampleBuffer: CMSampleBuffer) {
            guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
            guard ensureWriter(for: pixelBuffer),
                  let writer, let videoInput,
                  writer.status == .writing,
                  videoInput.isReadyForMoreMediaData else { return }

            let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
            guard pts.isValid else { return }
            if sessionStarted && lastVideoPTS.isValid && CMTimeCompare(pts, lastVideoPTS) <= 0 {
                return
            }

            if !sessionStarted {
                writer.startSession(atSourceTime: pts)
                sessionStarted = true
            }

            if !needsTransform {
                if videoInput.append(sampleBuffer) {
                    lastVideoPTS = pts
                    frameCount += 1
                }
                return
            }

            guard let adaptor, let outBuf = createPixelBuffer(adaptor: adaptor) else { return }
            let srcW = CGFloat(CVPixelBufferGetWidth(pixelBuffer))
            let srcH = CGFloat(CVPixelBufferGetHeight(pixelBuffer))
            var img = CIImage(cvPixelBuffer: pixelBuffer)

            if let norm = normalizedCrop {
                // Convert UIKit top-left normalized rect to CIImage bottom-left pixel rect.
                let cropX = norm.minX * srcW
                let cropW = max(2, norm.width * srcW)
                let cropH = max(2, norm.height * srcH)
                let cropY = max(0, srcH - (norm.minY + norm.height) * srcH)
                let cropPixelRect = CGRect(x: cropX, y: cropY, width: cropW, height: cropH)
                img = img.cropped(to: cropPixelRect)
                    .transformed(by: CGAffineTransform(translationX: -cropPixelRect.minX, y: -cropPixelRect.minY))
            }

            let curExtent = img.extent
            let sx = CGFloat(outWidth) / max(1, curExtent.width)
            let sy = CGFloat(outHeight) / max(1, curExtent.height)
            if abs(sx - 1) > 0.001 || abs(sy - 1) > 0.001 {
                img = img.transformed(by: CGAffineTransform(scaleX: sx, y: sy))
            }
            ciContext.render(img, to: outBuf)

            if adaptor.append(outBuf, withPresentationTime: pts) {
                lastVideoPTS = pts
                frameCount += 1
            }
        }

        private func createPixelBuffer(adaptor: AVAssetWriterInputPixelBufferAdaptor) -> CVPixelBuffer? {
            if let pool = adaptor.pixelBufferPool {
                var buf: CVPixelBuffer?
                if CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &buf) == kCVReturnSuccess, let buf {
                    return buf
                }
            }
            var fallback: CVPixelBuffer?
            let attrs: [CFString: Any] = [kCVPixelBufferIOSurfacePropertiesKey: [:]]
            if CVPixelBufferCreate(kCFAllocatorDefault, outWidth, outHeight, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &fallback) == kCVReturnSuccess {
                return fallback
            }
            return nil
        }

        private func appendAudio(_ sampleBuffer: CMSampleBuffer, isMic: Bool) {
            guard sessionStarted,
                  let writer, writer.status == .writing,
                  let input = isMic ? micAudioInput : appAudioInput,
                  input.isReadyForMoreMediaData else { return }

            let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
            guard pts.isValid else { return }
            let lastPTS = isMic ? lastMicAudioPTS : lastAppAudioPTS
            if lastPTS.isValid && CMTimeCompare(pts, lastPTS) <= 0 { return }
            if lastVideoPTS.isValid && CMTimeCompare(pts, lastVideoPTS) < 0 && !lastPTS.isValid {
                // Drop stale pre-roll audio buffers earlier than session start.
                return
            }

            if input.append(sampleBuffer) {
                if isMic { lastMicAudioPTS = pts } else { lastAppAudioPTS = pts }
            }
        }

        func finish(completion: @escaping @Sendable (Result<(URL, Int, Int, String, Int), Error>) -> Void) {
            lock.lock()
            if closed {
                lock.unlock()
                return
            }
            closed = true
            lock.unlock()

            queue.async {
                if let err = self.setupError {
                    try? FileManager.default.removeItem(at: self.outputURL)
                    completion(.failure(err))
                    return
                }
                guard let writer = self.writer, self.sessionStarted else {
                    self.writer?.cancelWriting()
                    try? FileManager.default.removeItem(at: self.outputURL)
                    completion(.failure(NSError(
                        domain: "OPadScreenRecorder",
                        code: 3,
                        userInfo: [NSLocalizedDescriptionKey: "No video frames were captured"]
                    )))
                    return
                }
                self.videoInput?.markAsFinished()
                self.appAudioInput?.markAsFinished()
                self.micAudioInput?.markAsFinished()
                writer.finishWriting {
                    if writer.status == .completed {
                        completion(.success((self.outputURL, self.outWidth, self.outHeight, self.fileName, self.frameCount)))
                    } else {
                        let err = writer.error ?? NSError(
                            domain: "OPadScreenRecorder",
                            code: 4,
                            userInfo: [NSLocalizedDescriptionKey: "MP4 export failed"]
                        )
                        try? FileManager.default.removeItem(at: self.outputURL)
                        completion(.failure(err))
                    }
                }
            }
        }
    }

    // MARK: - Fallback CADisplayLink Writer (Simulator / ReplayKit Unavailable)

    private final class WriterBox: @unchecked Sendable {
        let queue = DispatchQueue(label: "org.omarchypad.screenrecorder.writer", qos: .userInitiated)
        let writer: AVAssetWriter
        let input: AVAssetWriterInput
        let adaptor: AVAssetWriterInputPixelBufferAdaptor
        let audioInput: AVAssetWriterInput?
        let outputURL: URL
        let width: Int
        let height: Int
        let fileName: String
        private let lock = NSLock()
        private var busy = false
        private var closed = false
        private var sessionStarted = false
        private var lastPTS: CMTime = .invalid
        private var lastAudioPTS: CMTime = .invalid
        private var frameCount: Int = 0

        init(outputURL: URL, fileName: String, width: Int, height: Int, includeAudio: Bool = false) throws {
            self.outputURL = outputURL
            self.fileName = fileName
            self.width = width
            self.height = height
            let writer = try AVAssetWriter(outputURL: outputURL, fileType: .mp4)
            writer.shouldOptimizeForNetworkUse = true

            let compression: [String: Any] = [
                AVVideoAverageBitRateKey: ScreenRecorderPolicy.targetBitrate,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                AVVideoMaxKeyFrameIntervalKey: ScreenRecorderPolicy.targetFPS * 2
            ]
            let settings: [String: Any] = [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: width,
                AVVideoHeightKey: height,
                AVVideoCompressionPropertiesKey: compression
            ]
            let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
            input.expectsMediaDataInRealTime = true

            let attrs: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
                kCVPixelBufferCGImageCompatibilityKey as String: true,
                kCVPixelBufferCGBitmapContextCompatibilityKey as String: true
            ]
            let adaptor = AVAssetWriterInputPixelBufferAdaptor(
                assetWriterInput: input,
                sourcePixelBufferAttributes: attrs
            )
            guard writer.canAdd(input) else {
                throw NSError(domain: "OPadScreenRecorder", code: 1, userInfo: [NSLocalizedDescriptionKey: "Cannot attach H.264 writer input"])
            }
            writer.add(input)

            var attachedAudio: AVAssetWriterInput?
            if includeAudio {
                let audioSettings: [String: Any] = [
                    AVFormatIDKey: kAudioFormatMPEG4AAC,
                    AVSampleRateKey: 44100.0,
                    AVNumberOfChannelsKey: 1,
                    AVEncoderBitRateKey: 96_000
                ]
                let aInput = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
                aInput.expectsMediaDataInRealTime = true
                if writer.canAdd(aInput) {
                    writer.add(aInput)
                    attachedAudio = aInput
                }
            }

            guard writer.startWriting() else {
                throw writer.error ?? NSError(domain: "OPadScreenRecorder", code: 2, userInfo: [NSLocalizedDescriptionKey: "AVAssetWriter failed to start"])
            }
            self.writer = writer
            self.input = input
            self.adaptor = adaptor
            self.audioInput = attachedAudio
        }

        func canAcceptFrame() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            return !closed && !busy && input.isReadyForMoreMediaData
        }

        func markBusy() {
            lock.lock()
            busy = true
            lock.unlock()
        }

        func createPixelBuffer() -> CVPixelBuffer? {
            if let pool = adaptor.pixelBufferPool {
                var buf: CVPixelBuffer?
                if CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &buf) == kCVReturnSuccess, let buf {
                    return buf
                }
            }
            var fallback: CVPixelBuffer?
            let attrs: [CFString: Any] = [
                kCVPixelBufferCGImageCompatibilityKey: true,
                kCVPixelBufferCGBitmapContextCompatibilityKey: true
            ]
            if CVPixelBufferCreate(
                kCFAllocatorDefault,
                width,
                height,
                kCVPixelFormatType_32BGRA,
                attrs as CFDictionary,
                &fallback
            ) == kCVReturnSuccess {
                return fallback
            }
            return nil
        }

        func append(_ buffer: CVPixelBuffer, pts: CMTime) {
            queue.async { [weak self] in
                guard let self else { return }
                defer {
                    self.lock.lock()
                    self.busy = false
                    self.lock.unlock()
                }
                self.lock.lock()
                let isClosed = self.closed
                self.lock.unlock()
                guard !isClosed, self.writer.status == .writing, self.input.isReadyForMoreMediaData else { return }

                var effectivePTS = pts
                if !self.sessionStarted {
                    self.writer.startSession(atSourceTime: effectivePTS)
                    self.sessionStarted = true
                } else if self.lastPTS.isValid && CMTimeCompare(effectivePTS, self.lastPTS) <= 0 {
                    effectivePTS = CMTimeAdd(self.lastPTS, CMTime(value: 1, timescale: 600))
                }
                if self.adaptor.append(buffer, withPresentationTime: effectivePTS) {
                    self.lastPTS = effectivePTS
                    self.frameCount += 1
                }
            }
        }

        func appendAudio(_ sampleBuffer: CMSampleBuffer) {
            queue.async { [weak self] in
                guard let self, let audioInput = self.audioInput else { return }
                self.lock.lock()
                let isClosed = self.closed
                self.lock.unlock()
                guard !isClosed,
                      self.sessionStarted,
                      self.writer.status == .writing,
                      audioInput.isReadyForMoreMediaData else { return }
                let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
                guard pts.isValid else { return }
                if self.lastAudioPTS.isValid && CMTimeCompare(pts, self.lastAudioPTS) <= 0 {
                    return
                }
                if audioInput.append(sampleBuffer) {
                    self.lastAudioPTS = pts
                }
            }
        }

        func finish(completion: @escaping @Sendable (Result<(URL, Int, Int, String, Int), Error>) -> Void) {
            lock.lock()
            if closed {
                lock.unlock()
                return
            }
            closed = true
            lock.unlock()

            queue.async {
                if !self.sessionStarted {
                    self.writer.cancelWriting()
                    try? FileManager.default.removeItem(at: self.outputURL)
                    completion(.failure(NSError(
                        domain: "OPadScreenRecorder",
                        code: 3,
                        userInfo: [NSLocalizedDescriptionKey: "No video frames were captured"]
                    )))
                    return
                }
                self.input.markAsFinished()
                self.audioInput?.markAsFinished()
                self.writer.finishWriting {
                    if self.writer.status == .completed {
                        completion(.success((self.outputURL, self.width, self.height, self.fileName, self.frameCount)))
                    } else {
                        let err = self.writer.error ?? NSError(
                            domain: "OPadScreenRecorder",
                            code: 4,
                            userInfo: [NSLocalizedDescriptionKey: "MP4 export failed"]
                        )
                        try? FileManager.default.removeItem(at: self.outputURL)
                        completion(.failure(err))
                    }
                }
            }
        }
    }

    // MARK: - Direct Web MediaRecorder File Writer (Guided Access WebRTC / WebGL)

    private final class WebMediaWriterBox: @unchecked Sendable {
        let queue = DispatchQueue(label: "org.omarchypad.screenrecorder.webmedia", qos: .userInitiated)
        let sessionID: String
        let outputURL: URL
        let fileName: String
        private let handle: FileHandle
        private let lock = NSLock()
        private var closed = false
        private var bytesWritten: Int = 0
        private var chunkCount: Int = 0
        private var reportedWidth: Int = 0
        private var reportedHeight: Int = 0

        init(sessionID: String, outputURL: URL, fileName: String) throws {
            self.sessionID = sessionID
            self.outputURL = outputURL
            self.fileName = fileName
            FileManager.default.createFile(atPath: outputURL.path, contents: nil)
            self.handle = try FileHandle(forWritingTo: outputURL)
        }

        func setDimensions(width: Int, height: Int) {
            lock.lock()
            if width > 0 { reportedWidth = width }
            if height > 0 { reportedHeight = height }
            lock.unlock()
        }

        var hasWrittenChunks: Bool {
            lock.lock()
            defer { lock.unlock() }
            return bytesWritten > 0
        }

        func append(_ data: Data) {
            guard !data.isEmpty else { return }
            queue.async { [self] in
                self.lock.lock()
                let isClosed = self.closed
                self.lock.unlock()
                guard !isClosed else { return }
                do {
                    try self.handle.write(contentsOf: data)
                    self.lock.lock()
                    self.bytesWritten += data.count
                    self.chunkCount += 1
                    self.lock.unlock()
                } catch {
                    ServiceLog.write("screen-recorder web-media write error: \(error.localizedDescription)")
                }
            }
        }

        func discard() {
            queue.async { [self] in
                self.lock.lock()
                let already = self.closed
                self.closed = true
                self.lock.unlock()
                if !already { try? self.handle.close() }
                try? FileManager.default.removeItem(at: self.outputURL)
            }
        }

        func finish(
            fallbackWidth: Int,
            fallbackHeight: Int,
            completion: @escaping @Sendable (Result<(URL, Int, Int, String, Int), Error>) -> Void
        ) {
            queue.async { [self] in
                self.lock.lock()
                let already = self.closed
                self.closed = true
                let totalBytes = self.bytesWritten
                let chunks = self.chunkCount
                var w = self.reportedWidth
                var h = self.reportedHeight
                self.lock.unlock()

                if !already {
                    try? self.handle.synchronize()
                    try? self.handle.close()
                }
                guard totalBytes > 1024 else {
                    try? FileManager.default.removeItem(at: self.outputURL)
                    completion(.failure(NSError(
                        domain: "OPadScreenRecorder",
                        code: 11,
                        userInfo: [NSLocalizedDescriptionKey: "Web media recording captured no data"]
                    )))
                    return
                }
                if w <= 0 { w = max(2, fallbackWidth) }
                if h <= 0 { h = max(2, fallbackHeight) }
                let asset = AVURLAsset(url: self.outputURL)
                if let track = asset.tracks(withMediaType: .video).first {
                    let size = track.naturalSize.applying(track.preferredTransform)
                    let tw = Int(abs(size.width).rounded())
                    let th = Int(abs(size.height).rounded())
                    if tw >= 2 && th >= 2 { w = tw; h = th }
                }
                completion(.success((self.outputURL, w, h, self.fileName, max(1, chunks))))
            }
        }
    }

    private struct WebMediaFallbackContext {
        weak var window: UIWindow?
        let capturesDir: URL
        let clampedCrop: CGRect?
        let recordMic: Bool
    }

    // MARK: - Controller State

    private weak var targetWindow: UIWindow?
    private weak var webMediaView: WKWebView?
    private var displayLink: CADisplayLink?
    private var writerBox: WriterBox?
    private var replayWriterBox: ReplayKitWriterBox?
    private var webMediaBox: WebMediaWriterBox?
    private var webMediaFallback: WebMediaFallbackContext?
    private var webMediaStartTimeout: Task<Void, Never>?
    private var webMediaStopTimeout: Task<Void, Never>?
    private var awaitingWebMediaStart = false
    private var replayElapsedTimer: Task<Void, Never>?
    private var awaitingReplayKitStart = false
    private var audioEngine: AVAudioEngine?
    private var audioStartWallTime: CFAbsoluteTime = 0
    private var firstTickTimestamp: CFTimeInterval?
    private var lastElapsedSecond: Int = -1
    private var stopCompletions: [(CapturedMedia?) -> Void] = []

    /// Toggles screen recording: starts if idle, stops & finalizes if recording.
    func toggle(
        window: UIWindow?,
        documents: URL,
        cropRect: CGRect? = nil,
        recordMic: Bool = false,
        focusedWebView: WKWebView? = nil
    ) {
        switch state {
        case .idle:
            start(window: window, documents: documents, cropRect: cropRect, recordMic: recordMic, focusedWebView: focusedWebView)
        case .recording:
            stop()
        case .finalizing:
            break
        }
    }

    /// Called by `sceneWillResignActive`: do NOT abort ReplayKit while iOS displays the one-time
    /// ReplayKit permission sheet or transient system overlays; `sceneDidEnterBackground` still stops cleanly.
    func handleWillResignActive() {
        if awaitingReplayKitStart || replayWriterBox != nil || webMediaBox != nil {
            return
        }
        stop()
    }

    /// Starts recording `window` (optionally cropped to `cropRect` in window points, with optional mic audio)
    /// into `Documents/Captures/recording-YYYYMMDD-HHMMSS.mp4`.
    @discardableResult
    func start(
        window: UIWindow?,
        documents: URL,
        cropRect: CGRect? = nil,
        recordMic: Bool = false,
        focusedWebView: WKWebView? = nil
    ) -> Bool {
        guard state == .idle else { return false }
        guard let window, window.bounds.width >= 2, window.bounds.height >= 2 else {
            onError?("Screen recording unavailable: no active window")
            return false
        }

        let capturesDir = ScreenRecorderPolicy.capturesDirectory(in: documents)
        do {
            try FileManager.default.createDirectory(at: capturesDir, withIntermediateDirectories: true)
        } catch {
            onError?("Could not create Captures folder: \(error.localizedDescription)")
            return false
        }

        guard ScreenRecorderPolicy.hasSufficientDiskSpace(at: capturesDir) else {
            onError?("Not enough free disk space to start screen recording")
            return false
        }

        let bounds = window.bounds
        let clampedCrop: CGRect? = cropRect.flatMap { rect in
            let r = rect.intersection(bounds).standardized
            return (r.width >= 8 && r.height >= 8) ? r : nil
        }

        // Under iPadOS Guided Access, ReplayKit is always blocked by Apple (-5801, system alert suppressed).
        // Route directly to zero-dialog Web MediaRecorder (for live WebRTC/WebGL streams like GeForce NOW / Xbox Cloud)
        // with automatic fallback to native DisplayLink + AVAssetWriter for all other tiles.
        if UIAccessibility.isGuidedAccessEnabled {
            if let web = focusedWebView, clampedCrop == nil {
                return startWebMediaRecorder(
                    webView: web,
                    window: window,
                    capturesDir: capturesDir,
                    clampedCrop: clampedCrop,
                    recordMic: recordMic
                )
            }
            return startDisplayLinkFallback(window: window, capturesDir: capturesDir, clampedCrop: clampedCrop, recordMic: recordMic)
        }

        #if !targetEnvironment(simulator)
        if RPScreenRecorder.shared().isAvailable {
            return startReplayKit(
                window: window,
                capturesDir: capturesDir,
                clampedCrop: clampedCrop,
                recordMic: recordMic,
                focusedWebView: focusedWebView
            )
        }
        #endif

        return startDisplayLinkFallback(window: window, capturesDir: capturesDir, clampedCrop: clampedCrop, recordMic: recordMic)
    }

    private func startWebMediaRecorder(
        webView: WKWebView,
        window: UIWindow,
        capturesDir: URL,
        clampedCrop: CGRect?,
        recordMic: Bool
    ) -> Bool {
        let name = ScreenRecorderPolicy.fileName()
        let outputURL = capturesDir.appendingPathComponent(name)
        try? FileManager.default.removeItem(at: outputURL)
        let sessionID = UUID().uuidString
        let box: WebMediaWriterBox
        do {
            box = try WebMediaWriterBox(sessionID: sessionID, outputURL: outputURL, fileName: name)
        } catch {
            return startDisplayLinkFallback(window: window, capturesDir: capturesDir, clampedCrop: clampedCrop, recordMic: recordMic)
        }

        let started = Date()
        self.targetWindow = window
        self.webMediaView = webView
        self.webMediaBox = box
        self.webMediaFallback = WebMediaFallbackContext(
            window: window,
            capturesDir: capturesDir,
            clampedCrop: clampedCrop,
            recordMic: recordMic
        )
        self.awaitingWebMediaStart = true
        self.activeCropRect = clampedCrop
        self.activeBackend = "web-media"
        self.lastReplayKitError = nil
        self.recordingMicActive = false
        self.lastElapsedSecond = 0
        self.elapsedText = "00:00"
        self.state = .recording(startedAt: started)
        self.onRecordingStateChanged?(true, started)

        WebMediaRecorderRouter.shared.activeRecorder = self
        webView.evaluateJavaScript(WebMediaRecorder.startJS(sessionID: sessionID), in: nil, in: .page) { [weak self] result in
            if case .failure(let err) = result {
                Task { @MainActor [weak self] in
                    self?.fallbackFromWebMediaStart(reason: "eval-failed: \(err.localizedDescription)")
                }
            }
        }

        // If the page doesn't confirm a live MediaStream within 1.5s, fall through seamlessly to DisplayLink capture.
        webMediaStartTimeout?.cancel()
        webMediaStartTimeout = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1500))
            guard !Task.isCancelled, let self, self.awaitingWebMediaStart, self.webMediaBox?.sessionID == sessionID else { return }
            self.fallbackFromWebMediaStart(reason: "start-timeout")
        }
        return true
    }

    private func fallbackFromWebMediaStart(reason: String) {
        guard awaitingWebMediaStart else { return }
        awaitingWebMediaStart = false
        webMediaStartTimeout?.cancel()
        webMediaStartTimeout = nil
        let ctx = webMediaFallback
        webMediaFallback = nil
        webMediaBox?.discard()
        webMediaBox = nil
        webMediaView = nil
        lastReplayKitError = "web-media skipped (\(reason))"
        ServiceLog.write("screen-recorder web-media unavailable (\(reason)), switching to DisplayLink fallback")

        state = .idle
        activeBackend = "idle"
        recordingMicActive = false
        onRecordingStateChanged?(false, nil)

        if let ctx, let win = ctx.window {
            _ = startDisplayLinkFallback(
                window: win,
                capturesDir: ctx.capturesDir,
                clampedCrop: ctx.clampedCrop,
                recordMic: ctx.recordMic
            )
        }
    }

    func handleWebMediaEvent(_ event: WebMediaRecorder.Event) {
        switch event {
        case .started(let id, let mime, let w, let h, let hasAudio):
            guard let box = webMediaBox, box.sessionID == id else { return }
            awaitingWebMediaStart = false
            webMediaStartTimeout?.cancel()
            webMediaStartTimeout = nil
            webMediaFallback = nil
            box.setDimensions(width: w, height: h)
            lastReplayKitError = nil
            ServiceLog.write("screen-recorder started (web-media) \(box.fileName) mime=\(mime) \(w)x\(h) audio=\(hasAudio)")
            if case .recording(let startedAt) = state {
                startReplayElapsedTimer(startedAt: startedAt)
            }

        case .unavailable(let id, let reason):
            guard webMediaBox?.sessionID == id else { return }
            fallbackFromWebMediaStart(reason: reason)

        case .chunk(let id, let data):
            guard let box = webMediaBox, box.sessionID == id else { return }
            box.append(data)

        case .done(let id, let w, let h):
            guard let box = webMediaBox, box.sessionID == id else { return }
            finalizeWebMediaBox(box, width: w, height: h)

        case .error(let id, let message):
            guard let box = webMediaBox, box.sessionID == id else { return }
            if awaitingWebMediaStart || !box.hasWrittenChunks {
                fallbackFromWebMediaStart(reason: message)
            } else {
                lastReplayKitError = "web-media error: \(message)"
                finalizeWebMediaBox(box, width: 0, height: 0)
            }
        }
    }

    private func finalizeWebMediaBox(_ box: WebMediaWriterBox, width: Int, height: Int) {
        guard webMediaBox === box else { return }
        webMediaBox = nil
        webMediaView = nil
        webMediaFallback = nil
        awaitingWebMediaStart = false
        webMediaStartTimeout?.cancel()
        webMediaStartTimeout = nil
        webMediaStopTimeout?.cancel()
        webMediaStopTimeout = nil
        replayElapsedTimer?.cancel()
        replayElapsedTimer = nil
        let fallbackW = Int((targetWindow?.bounds.width ?? 1280).rounded())
        let fallbackH = Int((targetWindow?.bounds.height ?? 720).rounded())
        box.setDimensions(width: width, height: height)
        box.finish(fallbackWidth: fallbackW, fallbackHeight: fallbackH) { [weak self] result in
            Task { @MainActor [weak self] in
                self?.deliverFinished(result)
            }
        }
    }

    private func startReplayKit(
        window: UIWindow,
        capturesDir: URL,
        clampedCrop: CGRect?,
        recordMic: Bool,
        focusedWebView: WKWebView? = nil
    ) -> Bool {
        let name = ScreenRecorderPolicy.fileName()
        let outputURL = capturesDir.appendingPathComponent(name)
        try? FileManager.default.removeItem(at: outputURL)

        let bounds = window.bounds
        let normalizedCrop: CGRect? = clampedCrop.map { r in
            CGRect(
                x: max(0, min(1, r.minX / max(1, bounds.width))),
                y: max(0, min(1, r.minY / max(1, bounds.height))),
                width: max(0.01, min(1, r.width / max(1, bounds.width))),
                height: max(0.01, min(1, r.height / max(1, bounds.height)))
            )
        }

        let rBox = ReplayKitWriterBox(
            outputURL: outputURL,
            fileName: name,
            includeMic: recordMic,
            normalizedCrop: normalizedCrop
        )

        let started = Date()
        self.targetWindow = window
        self.activeCropRect = clampedCrop
        self.replayWriterBox = rBox
        self.awaitingReplayKitStart = true
        self.activeBackend = "replaykit"
        self.lastReplayKitError = nil
        self.recordingMicActive = recordMic
        self.lastElapsedSecond = 0
        self.elapsedText = "00:00"
        self.state = .recording(startedAt: started)
        self.onRecordingStateChanged?(true, started)

        let recorder = RPScreenRecorder.shared()
        recorder.isMicrophoneEnabled = recordMic
        recorder.isCameraEnabled = false

        recorder.startCapture(handler: { sampleBuffer, sampleType, error in
            if let error {
                ServiceLog.write("screen-recorder replaykit sample error: \(error.localizedDescription)")
                return
            }
            rBox.handle(sampleBuffer, type: sampleType)
        }, completionHandler: { [weak self] error in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.awaitingReplayKitStart = false
                if let error {
                    let nsErr = error as NSError
                    self.lastReplayKitError = "code=\(nsErr.code): \(nsErr.localizedDescription)"
                    ServiceLog.write("screen-recorder replaykit startCapture failed: \(self.lastReplayKitError ?? "")")
                    self.replayWriterBox = nil
                    try? FileManager.default.removeItem(at: outputURL)

                    if nsErr.code == RPRecordingErrorCode.userDeclined.rawValue && !UIAccessibility.isGuidedAccessEnabled {
                        self.state = .idle
                        self.activeBackend = "idle"
                        self.recordingMicActive = false
                        self.activeCropRect = nil
                        self.targetWindow = nil
                        self.onRecordingStateChanged?(false, nil)
                        self.onError?("Screen recording cancelled")
                        return
                    }

                    // Fallback to direct web MediaRecorder (if a web stream is focused) or DisplayLink capture.
                    self.state = .idle
                    self.activeBackend = "idle"
                    self.recordingMicActive = false
                    self.onRecordingStateChanged?(false, nil)
                    if let web = focusedWebView, clampedCrop == nil {
                        _ = self.startWebMediaRecorder(
                            webView: web,
                            window: window,
                            capturesDir: capturesDir,
                            clampedCrop: clampedCrop,
                            recordMic: recordMic
                        )
                    } else {
                        _ = self.startDisplayLinkFallback(
                            window: window,
                            capturesDir: capturesDir,
                            clampedCrop: clampedCrop,
                            recordMic: recordMic
                        )
                    }
                    return
                }

                guard case .recording(let startedAt) = self.state, self.replayWriterBox === rBox else {
                    RPScreenRecorder.shared().stopCapture { _ in }
                    return
                }
                ServiceLog.write("screen-recorder started (replaykit) \(name) mic=\(recordMic)")
                self.startReplayElapsedTimer(startedAt: startedAt)
            }
        })
        return true
    }

    private func startReplayElapsedTimer(startedAt: Date) {
        replayElapsedTimer?.cancel()
        replayElapsedTimer = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled, let self, case .recording = self.state else { return }
                let elapsed = Date().timeIntervalSince(startedAt)
                let sec = max(0, Int(elapsed))
                if sec != self.lastElapsedSecond {
                    self.lastElapsedSecond = sec
                    self.elapsedText = ScreenRecorderPolicy.formatElapsed(TimeInterval(sec))
                }
                if elapsed >= ScreenRecorderPolicy.maxDurationSeconds {
                    self.stop()
                    return
                }
            }
        }
    }

    private func startDisplayLinkFallback(
        window: UIWindow,
        capturesDir: URL,
        clampedCrop: CGRect?,
        recordMic: Bool
    ) -> Bool {
        let bounds = window.bounds
        let sourceSize = clampedCrop?.size ?? bounds.size
        let dims = ScreenRecorderPolicy.outputDimensions(
            sourceWidth: sourceSize.width,
            sourceHeight: sourceSize.height,
            scale: window.screen.scale
        )
        let name = ScreenRecorderPolicy.fileName()
        let outputURL = capturesDir.appendingPathComponent(name)
        try? FileManager.default.removeItem(at: outputURL)

        let micAllowed = recordMic && (AVAudioSession.sharedInstance().recordPermission == .granted)
        let box: WriterBox
        do {
            box = try WriterBox(
                outputURL: outputURL,
                fileName: name,
                width: dims.width,
                height: dims.height,
                includeAudio: micAllowed
            )
        } catch {
            onError?("Could not start recorder: \(error.localizedDescription)")
            return false
        }

        var micActive = false
        if micAllowed {
            micActive = startMicCapture(box: box)
        }

        let started = Date()
        self.targetWindow = window
        self.activeCropRect = clampedCrop
        self.writerBox = box
        self.activeBackend = "drawHierarchy"
        self.recordingMicActive = micActive
        self.firstTickTimestamp = nil
        self.lastElapsedSecond = 0
        self.elapsedText = "00:00"
        self.state = .recording(startedAt: started)

        let link = CADisplayLink(target: self, selector: #selector(handleTick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(
            minimum: Float(max(15, ScreenRecorderPolicy.targetFPS / 2)),
            maximum: Float(ScreenRecorderPolicy.targetFPS),
            preferred: Float(ScreenRecorderPolicy.targetFPS)
        )
        link.add(to: .main, forMode: .common)
        self.displayLink = link

        onRecordingStateChanged?(true, started)
        ServiceLog.write("screen-recorder started (drawHierarchy) \(name) \(dims.width)x\(dims.height)@\(ScreenRecorderPolicy.targetFPS)fps mic=\(micActive)")
        return true
    }

    private func startMicCapture(box: WriterBox) -> Bool {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playAndRecord, mode: .default, options: [.mixWithOthers, .defaultToSpeaker, .allowBluetooth])
            try session.setActive(true, options: [])
        } catch {
            ServiceLog.write("screen-recorder mic audio session failed: \(error.localizedDescription)")
            return false
        }
        let engine = AVAudioEngine()
        let inputNode = engine.inputNode
        let hwFormat = inputNode.outputFormat(forBus: 0)
        guard hwFormat.sampleRate > 0, hwFormat.channelCount > 0 else {
            return false
        }
        guard let targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 44100.0,
            channels: 1,
            interleaved: false
        ), let converter = AVAudioConverter(from: hwFormat, to: targetFormat) else {
            return false
        }

        let startWall = CFAbsoluteTimeGetCurrent()
        self.audioStartWallTime = startWall
        inputNode.installTap(onBus: 0, bufferSize: 2048, format: hwFormat) { buffer, _ in
            let ratio = targetFormat.sampleRate / hwFormat.sampleRate
            let outFrames = AVAudioFrameCount(max(1, ceil(Double(buffer.frameLength) * ratio)))
            guard let converted = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: outFrames) else { return }
            var supplied = false
            var convErr: NSError?
            let status = converter.convert(to: converted, error: &convErr) { _, outStatus in
                if supplied {
                    outStatus.pointee = .noDataNow
                    return nil
                }
                supplied = true
                outStatus.pointee = .haveData
                return buffer
            }
            guard status != .error, converted.frameLength > 0 else { return }
            let elapsed = max(0, CFAbsoluteTimeGetCurrent() - startWall)
            let pts = CMTime(seconds: elapsed, preferredTimescale: 44100)
            if let sb = Self.makeSampleBuffer(from: converted, pts: pts) {
                box.appendAudio(sb)
            }
        }
        do {
            try engine.start()
            self.audioEngine = engine
            return true
        } catch {
            inputNode.removeTap(onBus: 0)
            ServiceLog.write("screen-recorder mic engine failed: \(error.localizedDescription)")
            return false
        }
    }

    private func stopMicCapture() {
        if let engine = audioEngine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
            audioEngine = nil
        }
    }

    private nonisolated static func makeSampleBuffer(from pcm: AVAudioPCMBuffer, pts: CMTime) -> CMSampleBuffer? {
        let frameCount = CMItemCount(pcm.frameLength)
        guard frameCount > 0 else { return nil }
        var formatDesc: CMAudioFormatDescription?
        let asbd = pcm.format.streamDescription
        guard CMAudioFormatDescriptionCreate(
            allocator: kCFAllocatorDefault,
            asbd: asbd,
            layoutSize: 0,
            layout: nil,
            magicCookieSize: 0,
            magicCookie: nil,
            extensions: nil,
            formatDescriptionOut: &formatDesc
        ) == noErr, let formatDesc else { return nil }

        var sampleBuffer: CMSampleBuffer?
        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: Int32(pcm.format.sampleRate)),
            presentationTimeStamp: pts,
            decodeTimeStamp: .invalid
        )
        guard CMSampleBufferCreate(
            allocator: kCFAllocatorDefault,
            dataBuffer: nil,
            dataReady: false,
            makeDataReadyCallback: nil,
            refcon: nil,
            formatDescription: formatDesc,
            sampleCount: frameCount,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleSizeEntryCount: 0,
            sampleSizeArray: nil,
            sampleBufferOut: &sampleBuffer
        ) == noErr, let sb = sampleBuffer else { return nil }

        guard CMSampleBufferSetDataBufferFromAudioBufferList(
            sb,
            blockBufferAllocator: kCFAllocatorDefault,
            blockBufferMemoryAllocator: kCFAllocatorDefault,
            flags: 0,
            bufferList: pcm.audioBufferList
        ) == noErr else { return nil }
        return sb
    }

    /// Stops recording and finalizes the faststart `.mp4` atomically. Safe to call on background.
    func stop(completion: ((CapturedMedia?) -> Void)? = nil) {
        if let completion {
            stopCompletions.append(completion)
        }
        guard case .recording = state else {
            if state == .idle {
                let cbs = stopCompletions
                stopCompletions.removeAll()
                cbs.forEach { $0(nil) }
            }
            return
        }
        state = .finalizing
        awaitingReplayKitStart = false
        replayElapsedTimer?.cancel()
        replayElapsedTimer = nil
        displayLink?.invalidate()
        displayLink = nil
        stopMicCapture()
        targetWindow = nil
        activeCropRect = nil
        recordingMicActive = false
        onRecordingStateChanged?(false, nil)

        if let wBox = webMediaBox {
            awaitingWebMediaStart = false
            webMediaStartTimeout?.cancel()
            webMediaStartTimeout = nil
            webMediaFallback = nil
            if let web = webMediaView {
                web.evaluateJavaScript(WebMediaRecorder.stopJS(sessionID: wBox.sessionID), in: nil, in: .page) { _ in }
                webMediaStopTimeout?.cancel()
                webMediaStopTimeout = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(6))
                    guard !Task.isCancelled, let self, self.webMediaBox === wBox else { return }
                    self.finalizeWebMediaBox(wBox, width: 0, height: 0)
                }
            } else {
                finalizeWebMediaBox(wBox, width: 0, height: 0)
            }
            return
        }

        if let rBox = replayWriterBox {
            replayWriterBox = nil
            RPScreenRecorder.shared().stopCapture { [weak self] _ in
                rBox.finish { result in
                    Task { @MainActor [weak self] in
                        self?.deliverFinished(result)
                    }
                }
            }
            return
        }

        guard let box = writerBox else {
            state = .idle
            activeBackend = "idle"
            elapsedText = "00:00"
            let cbs = stopCompletions
            stopCompletions.removeAll()
            cbs.forEach { $0(nil) }
            return
        }
        writerBox = nil

        box.finish { [weak self] result in
            Task { @MainActor [weak self] in
                self?.deliverFinished(result)
            }
        }
    }

    private func deliverFinished(_ result: Result<(URL, Int, Int, String, Int), Error>) {
        self.state = .idle
        self.activeBackend = "idle"
        self.elapsedText = "00:00"
        self.firstTickTimestamp = nil
        self.lastElapsedSecond = -1

        let cbs = self.stopCompletions
        self.stopCompletions.removeAll()

        switch result {
        case .success(let (url, width, height, name, frames)):
            do {
                let data = try Data(contentsOf: url, options: .mappedIfSafe)
                let media = CapturedMedia(
                    kind: .video,
                    data: data,
                    width: width,
                    height: height,
                    name: name,
                    fileURL: url
                )
                ServiceLog.write("screen-recorder finished \(name) frames=\(frames) bytes=\(data.count)")
                self.onFinished?(media)
                cbs.forEach { $0(media) }
            } catch {
                self.onError?("Could not read finished recording: \(error.localizedDescription)")
                cbs.forEach { $0(nil) }
            }
        case .failure(let err):
            ServiceLog.write("screen-recorder failed: \(err.localizedDescription)")
            self.onError?(err.localizedDescription)
            cbs.forEach { $0(nil) }
        }
    }

    @objc private func handleTick(_ link: CADisplayLink) {
        guard case .recording(let startedAt) = state,
              let window = targetWindow,
              let box = writerBox else {
            return
        }

        let ts = link.timestamp
        if firstTickTimestamp == nil {
            firstTickTimestamp = ts
        }
        let elapsed = max(0, ts - (firstTickTimestamp ?? ts))
        let sec = Int(Date().timeIntervalSince(startedAt))
        if sec != lastElapsedSecond {
            lastElapsedSecond = sec
            elapsedText = ScreenRecorderPolicy.formatElapsed(TimeInterval(sec))
        }

        if elapsed >= ScreenRecorderPolicy.maxDurationSeconds {
            stop()
            return
        }

        captureFrame(window: window, box: box, elapsed: elapsed)
    }

    private func captureFrame(window: UIWindow, box: WriterBox, elapsed: TimeInterval) {
        guard box.canAcceptFrame() else { return }
        guard let pixelBuffer = box.createPixelBuffer() else { return }

        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else {
            CVPixelBufferUnlockBaseAddress(pixelBuffer, [])
            return
        }
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let ctx = CGContext(
            data: base,
            width: box.width,
            height: box.height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            CVPixelBufferUnlockBaseAddress(pixelBuffer, [])
            return
        }

        let bounds = window.bounds
        let crop = activeCropRect ?? bounds
        ctx.translateBy(x: 0, y: CGFloat(box.height))
        ctx.scaleBy(x: CGFloat(box.width) / max(1, crop.width), y: -CGFloat(box.height) / max(1, crop.height))
        ctx.translateBy(x: -crop.minX, y: -crop.minY)

        UIGraphicsPushContext(ctx)
        window.drawHierarchy(in: bounds, afterScreenUpdates: false)
        UIGraphicsPopContext()

        CVPixelBufferUnlockBaseAddress(pixelBuffer, [])

        box.markBusy()
        let pts = CMTime(seconds: elapsed, preferredTimescale: 600)
        box.append(pixelBuffer, pts: pts)
    }
}
