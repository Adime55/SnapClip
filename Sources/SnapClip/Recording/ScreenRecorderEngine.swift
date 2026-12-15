import AppKit
import AVFoundation
import CoreMedia
import Foundation
import ScreenCaptureKit
import VideoToolbox

enum ScreenRecorderError: LocalizedError {
    case permissionDenied
    case displayNotFound
    case writerInitFailed(String)
    case noVideoFramesCaptured
    case streamInterrupted(String)

    var errorDescription: String? {
        switch self {
        case .permissionDenied:
            return "未获得录屏与系统音频录制权限，请在「系统设置 -> 隐私与安全性 -> 录屏与系统音频录制」中勾选「轻匣」后重试。"
        case .displayNotFound:
            return "未找到目标显示器，请重新发起录屏。"
        case .writerInitFailed(let detail):
            return "录屏编码器初始化失败：\(detail)"
        case .noVideoFramesCaptured:
            return "录制时间过短，未采集到有效视频画面。"
        case .streamInterrupted(let detail):
            return "录屏流意外中断：\(detail)"
        }
    }
}

struct RecordingResult {
    let fileURL: URL
    let pixelWidth: Int
    let pixelHeight: Int
    let fps: Int
    let quality: RecordingQuality
    let durationSeconds: TimeInterval
    var targetTitle: String = "屏幕录制"
}

/// 录屏采集与硬件编码参数配置（供单元测试锁定全档位 NV12 / RealTime / 低显存深度不变量）
struct RecordingEncoderProfile: Equatable {
    let pixelFormat: OSType
    let queueDepth: Int
    let sampleQueueQoS: DispatchQoS
    let realTimeEncoding: Bool
    let allowFrameReordering: Bool
    let maxKeyFrameIntervalDuration: Double
    let colorSpaceName: String
    let colorMatrix: String

    static func make(for quality: RecordingQuality) -> RecordingEncoderProfile {
        RecordingEncoderProfile(
            pixelFormat: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            queueDepth: 3,
            sampleQueueQoS: .userInitiated,
            realTimeEncoding: true,
            allowFrameReordering: false,
            maxKeyFrameIntervalDuration: 2.0,
            colorSpaceName: CGColorSpace.sRGB as String,
            colorMatrix: kCVImageBufferYCbCrMatrix_ITU_R_709_2 as String
        )
    }
}

/// 单在途视频帧背压闸门：
/// 若上一帧仍在 VideoToolbox 编码中，新到达的视频帧在采集回调线程微秒级当场丢弃，
/// 立即归还 WindowServer GPU IOSurface，彻底杜绝 60fps/30fps 下显存池枯竭引发的鼠标卡顿。
final class RecordingBackpressureGate: @unchecked Sendable {
    private let lock = NSLock()
    private var inFlight = false
    private(set) var droppedFrameCount: Int = 0

    func tryAcquire() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if inFlight {
            droppedFrameCount += 1
            return false
        }
        inFlight = true
        return true
    }

    func release() {
        lock.lock()
        inFlight = false
        lock.unlock()
    }

    func reset() {
        lock.lock()
        inFlight = false
        droppedFrameCount = 0
        lock.unlock()
    }
}

/// 原生 ScreenCaptureKit + VideoToolbox H.264 硬件录屏引擎：
/// - 全档位（60/30/24fps）统一使用苹果硬件原生 NV12 + BT.709 + RealTime 实时编码，砍掉 62.5% 显存带宽与 BGRA->YUV 色彩转换开销
/// - 采集/音频/写入三队列分离且均为 .userInitiated（绝不与 .userInteractive 的系统 HID 鼠标线程争抢 CPU）
/// - 单在途帧背压闸门 + autoreleasepool，彻底杜绝 IOSurface 堆积拖卡鼠标
/// - 自动排除红框与控制胶囊，支持无音画漂移的实时暂停/继续
final class ScreenRecorderEngine: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let writerQueue = DispatchQueue(label: "local.adime.SnapClip.recorder.writer", qos: .userInitiated)
    private let videoSampleQueue = DispatchQueue(label: "local.adime.SnapClip.recorder.videoSample", qos: .userInitiated)
    private let audioSampleQueue = DispatchQueue(label: "local.adime.SnapClip.recorder.audioSample", qos: .userInitiated)
    private let videoBackpressureGate = RecordingBackpressureGate()

    private var stream: SCStream?
    private var assetWriter: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var audioInput: AVAssetWriterInput?

    private var outputURL: URL?
    private var activePixelWidth: Int = 0
    private var activePixelHeight: Int = 0
    private var activeFPS: Int = 30
    private var activeQuality: RecordingQuality = .balanced
    private var activeTargetTitle: String = "屏幕录制"

    // 以下状态严格只在 writerQueue 内读写
    private var isWriting = false
    private var isStopping = false
    private var isPaused = false
    private var hasStartedSession = false
    private var writtenVideoFrameCount = 0
    private var totalPausedDuration: CMTime = .zero
    private var pauseStartPTS: CMTime?
    private var lastRawVideoPTS: CMTime = .invalid
    private var lastWrittenVideoPTS: CMTime = .invalid
    private var lastWrittenAudioPTS: CMTime = .invalid
    private var firstAdjustedVideoPTS: CMTime = .invalid

    var onStreamError: ((Error) -> Void)?

    var currentOutputURL: URL? {
        outputURL
    }

    /// 可单元测试的精准录屏排除计算：仅排除录屏红框与悬浮控制胶囊，完整放行轻匣剪贴板/短语/翻译/截图/设置等窗口以便录制教程
    static func selectExcludedWindowIDs(
        availableWindowIDs: [CGWindowID],
        chromeWindowIDs: Set<CGWindowID>
    ) -> Set<CGWindowID> {
        Set(availableWindowIDs.filter { chromeWindowIDs.contains($0) })
    }

    func start(
        target: RecordingTarget,
        quality: RecordingQuality,
        captureSystemAudio: Bool,
        showCursor: Bool = true,
        excludedWindowIDs: Set<CGWindowID> = []
    ) async throws {
        if !CGPreflightScreenCaptureAccess() {
            let granted = CGRequestScreenCaptureAccess()
            PermissionsService.shared.refresh()
            if !granted {
                throw ScreenRecorderError.permissionDenied
            }
        }

        // excludingDesktopWindows: false 保证录全屏/透明窗时完整保留壁纸与桌面图标；
        // 仅按窗口 ID 精准排除红框与录制控制胶囊，完整放行剪贴板/快捷短语/翻译/截图/设置页以便录制演示教程！
        var shareable: SCShareableContent
        do {
            shareable = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            if !excludedWindowIDs.isEmpty {
                let matched = Self.selectExcludedWindowIDs(
                    availableWindowIDs: shareable.windows.map(\.windowID),
                    chromeWindowIDs: excludedWindowIDs
                )
                if matched.count < excludedWindowIDs.count {
                    try? await Task.sleep(nanoseconds: 35_000_000)
                    shareable = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                }
            }
        } catch {
            PermissionsService.shared.refresh()
            throw ScreenRecorderError.streamInterrupted(error.localizedDescription)
        }

        guard let scDisplay = shareable.displays.first(where: { $0.displayID == target.displayID }) else {
            throw ScreenRecorderError.displayNotFound
        }

        let excludedWindows = shareable.windows.filter { excludedWindowIDs.contains($0.windowID) }
        let filter = SCContentFilter(display: scDisplay, excludingWindows: excludedWindows)

        let clampedSourceRect = RecordingGeometry.clampSourceRect(
            target.localCaptureRect,
            displaySize: target.screenFrame.size
        )
        let (pxW, pxH) = RecordingGeometry.computeEncoderPixelSize(
            logicalSize: clampedSourceRect.size,
            backingScale: target.backingScale,
            quality: quality
        )

        let profile = RecordingEncoderProfile.make(for: quality)
        let config = SCStreamConfiguration()
        config.sourceRect = clampedSourceRect
        config.width = pxW
        config.height = pxH
        config.scalesToFit = true
        config.showsCursor = showCursor
        config.pixelFormat = profile.pixelFormat
        config.colorSpaceName = CGColorSpace.sRGB
        config.colorMatrix = kCVImageBufferYCbCrMatrix_ITU_R_709_2
        config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(quality.fps))
        config.queueDepth = profile.queueDepth
        config.capturesAudio = captureSystemAudio
        if captureSystemAudio {
            config.sampleRate = 48_000
            config.channelCount = 2
            config.excludesCurrentProcessAudio = true
        }

        let tempURL = TempRecordingCleanupManager.shared.makeNewTempRecordingURL()
        try? FileManager.default.removeItem(at: tempURL)

        let writer: AVAssetWriter
        do {
            writer = try AVAssetWriter(outputURL: tempURL, fileType: .mp4)
        } catch {
            throw ScreenRecorderError.writerInitFailed(error.localizedDescription)
        }

        let bitrate = quality.targetBitrate(pixelWidth: pxW, pixelHeight: pxH)
        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: pxW,
            AVVideoHeightKey: pxH,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2
            ],
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: bitrate,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                AVVideoExpectedSourceFrameRateKey: quality.fps,
                AVVideoMaxKeyFrameIntervalKey: quality.fps * 2,
                AVVideoMaxKeyFrameIntervalDurationKey: profile.maxKeyFrameIntervalDuration,
                AVVideoAllowFrameReorderingKey: profile.allowFrameReordering,
                kVTCompressionPropertyKey_RealTime as String: profile.realTimeEncoding
            ]
        ]

        let vInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        vInput.expectsMediaDataInRealTime = true
        guard writer.canAdd(vInput) else {
            throw ScreenRecorderError.writerInitFailed("无法添加 H.264 视频轨道")
        }
        writer.add(vInput)

        var aInput: AVAssetWriterInput?
        if captureSystemAudio {
            let audioSettings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVNumberOfChannelsKey: 2,
                AVSampleRateKey: 48_000,
                AVEncoderBitRateKey: 128_000
            ]
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
            input.expectsMediaDataInRealTime = true
            if writer.canAdd(input) {
                writer.add(input)
                aInput = input
            }
        }

        guard writer.startWriting() else {
            throw ScreenRecorderError.writerInitFailed(writer.error?.localizedDescription ?? "startWriting 返回失败")
        }

        let scStream = SCStream(filter: filter, configuration: config, delegate: self)
        try scStream.addStreamOutput(self, type: .screen, sampleHandlerQueue: videoSampleQueue)
        if captureSystemAudio && aInput != nil {
            try scStream.addStreamOutput(self, type: .audio, sampleHandlerQueue: audioSampleQueue)
        }

        videoBackpressureGate.reset()
        writerQueue.sync {
            self.assetWriter = writer
            self.videoInput = vInput
            self.audioInput = aInput
            self.outputURL = tempURL
            self.activePixelWidth = pxW
            self.activePixelHeight = pxH
            self.activeFPS = quality.fps
            self.activeQuality = quality
            self.activeTargetTitle = target.historyTitle
            self.isWriting = true
            self.isStopping = false
            self.isPaused = false
            self.hasStartedSession = false
            self.writtenVideoFrameCount = 0
            self.totalPausedDuration = .zero
            self.pauseStartPTS = nil
            self.lastRawVideoPTS = .invalid
            self.lastWrittenVideoPTS = .invalid
            self.lastWrittenAudioPTS = .invalid
            self.firstAdjustedVideoPTS = .invalid
        }

        do {
            try await scStream.startCapture()
            self.stream = scStream
        } catch {
            writerQueue.sync {
                self.isWriting = false
                self.assetWriter?.cancelWriting()
                self.cleanupWriterReferencesLocked()
            }
            TempRecordingCleanupManager.shared.deleteImmediately(tempURL)
            throw ScreenRecorderError.streamInterrupted(error.localizedDescription)
        }
    }

    func setPaused(_ paused: Bool) {
        writerQueue.async { [weak self] in
            guard let self, self.isWriting, !self.isStopping else { return }
            if paused && !self.isPaused {
                self.isPaused = true
                if self.lastRawVideoPTS.isValid {
                    self.pauseStartPTS = self.lastRawVideoPTS
                }
            } else if !paused && self.isPaused {
                self.isPaused = false
            }
        }
    }

    func currentFileSizeBytes() -> Int64 {
        guard let url = outputURL else { return 0 }
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        return (attrs?[.size] as? NSNumber)?.int64Value ?? 0
    }

    func stop(discard: Bool = false) async throws -> RecordingResult? {
        let activeStream = self.stream
        self.stream = nil

        if let activeStream {
            try? await activeStream.stopCapture()
        }

        return try await withCheckedThrowingContinuation { continuation in
            writerQueue.async { [weak self] in
                guard let self else {
                    continuation.resume(returning: nil)
                    return
                }
                guard self.isWriting, !self.isStopping else {
                    continuation.resume(returning: nil)
                    return
                }
                self.isStopping = true
                self.isWriting = false

                guard let writer = self.assetWriter, let url = self.outputURL else {
                    self.cleanupWriterReferencesLocked()
                    continuation.resume(returning: nil)
                    return
                }

                let frames = self.writtenVideoFrameCount
                let hasSession = self.hasStartedSession
                let pxW = self.activePixelWidth
                let pxH = self.activePixelHeight
                let fps = self.activeFPS
                let quality = self.activeQuality
                let targetTitle = self.activeTargetTitle

                let computedDuration: TimeInterval
                if self.firstAdjustedVideoPTS.isValid && self.lastWrittenVideoPTS.isValid {
                    computedDuration = max(0, CMTimeGetSeconds(CMTimeSubtract(self.lastWrittenVideoPTS, self.firstAdjustedVideoPTS)))
                } else {
                    computedDuration = 0
                }

                if discard || !hasSession || frames == 0 {
                    writer.cancelWriting()
                    self.cleanupWriterReferencesLocked()
                    TempRecordingCleanupManager.shared.deleteImmediately(url)
                    if discard {
                        continuation.resume(returning: nil)
                    } else {
                        continuation.resume(throwing: ScreenRecorderError.noVideoFramesCaptured)
                    }
                    return
                }

                self.videoInput?.markAsFinished()
                self.audioInput?.markAsFinished()

                writer.finishWriting { [weak self] in
                    let status = writer.status
                    let writerErr = writer.error
                    self?.writerQueue.async {
                        self?.cleanupWriterReferencesLocked()
                    }
                    if status == .completed {
                        continuation.resume(returning: RecordingResult(
                            fileURL: url,
                            pixelWidth: pxW,
                            pixelHeight: pxH,
                            fps: fps,
                            quality: quality,
                            durationSeconds: computedDuration,
                            targetTitle: targetTitle
                        ))
                    } else {
                        TempRecordingCleanupManager.shared.deleteImmediately(url)
                        continuation.resume(throwing: ScreenRecorderError.writerInitFailed(writerErr?.localizedDescription ?? "finishWriting 未完成"))
                    }
                }
            }
        }
    }

    private func cleanupWriterReferencesLocked() {
        videoBackpressureGate.reset()
        assetWriter = nil
        videoInput = nil
        audioInput = nil
        outputURL = nil
        hasStartedSession = false
        writtenVideoFrameCount = 0
        isPaused = false
        pauseStartPTS = nil
        totalPausedDuration = .zero
        lastRawVideoPTS = .invalid
        lastWrittenVideoPTS = .invalid
        lastWrittenAudioPTS = .invalid
        firstAdjustedVideoPTS = .invalid
    }

    // MARK: - SCStreamOutput

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard CMSampleBufferIsValid(sampleBuffer), CMSampleBufferDataIsReady(sampleBuffer) else { return }

        if type == .screen {
            guard Self.isCompleteScreenFrame(sampleBuffer),
                  CMSampleBufferGetImageBuffer(sampleBuffer) != nil else {
                return
            }
            // 背压丢帧：上一帧若仍在硬件编码，当前帧立刻在采集线程丢弃，0 延迟归还 GPU IOSurface 给 WindowServer
            guard videoBackpressureGate.tryAcquire() else {
                return
            }
            writerQueue.async { [weak self] in
                guard let self else { return }
                defer { self.videoBackpressureGate.release() }
                autoreleasepool {
                    self.appendSampleBufferLocked(sampleBuffer, type: .screen)
                }
            }
            return
        }

        writerQueue.async { [weak self] in
            guard let self else { return }
            autoreleasepool {
                self.appendSampleBufferLocked(sampleBuffer, type: type)
            }
        }
    }

    private func appendSampleBufferLocked(_ sampleBuffer: CMSampleBuffer, type: SCStreamOutputType) {
        guard isWriting, !isStopping, let writer = assetWriter, writer.status == .writing else { return }

        let rawPTS = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        guard rawPTS.isValid else { return }

        if isPaused {
            if type == .screen, pauseStartPTS == nil {
                pauseStartPTS = rawPTS
            }
            return
        }

        if type == .screen {
            if let pauseStart = pauseStartPTS {
                let delta = CMTimeSubtract(rawPTS, pauseStart)
                if delta.isValid && CMTimeCompare(delta, .zero) > 0 {
                    totalPausedDuration = CMTimeAdd(totalPausedDuration, delta)
                }
                pauseStartPTS = nil
            }
            lastRawVideoPTS = rawPTS
        } else if pauseStartPTS != nil {
            // 恢复录制后等第一帧视频完成暂停偏移结算再恢复音频写入，防音画错位
            return
        }

        let bufferToWrite: CMSampleBuffer
        let effectivePTS: CMTime
        if CMTimeCompare(totalPausedDuration, .zero) > 0 {
            guard let shifted = Self.shiftSampleBufferTiming(sampleBuffer, bySubtracting: totalPausedDuration) else {
                return
            }
            bufferToWrite = shifted
            effectivePTS = CMSampleBufferGetPresentationTimeStamp(shifted)
        } else {
            bufferToWrite = sampleBuffer
            effectivePTS = rawPTS
        }

        switch type {
        case .screen:
            guard let vInput = videoInput else { return }
            if !hasStartedSession {
                writer.startSession(atSourceTime: effectivePTS)
                hasStartedSession = true
                firstAdjustedVideoPTS = effectivePTS
            }
            if lastWrittenVideoPTS.isValid && CMTimeCompare(effectivePTS, lastWrittenVideoPTS) <= 0 {
                return
            }
            if vInput.isReadyForMoreMediaData {
                if vInput.append(bufferToWrite) {
                    lastWrittenVideoPTS = effectivePTS
                    writtenVideoFrameCount += 1
                }
            }

        case .audio:
            guard hasStartedSession, let aInput = audioInput else { return }
            if firstAdjustedVideoPTS.isValid && CMTimeCompare(effectivePTS, firstAdjustedVideoPTS) < 0 {
                return
            }
            if lastWrittenAudioPTS.isValid && CMTimeCompare(effectivePTS, lastWrittenAudioPTS) <= 0 {
                return
            }
            if aInput.isReadyForMoreMediaData {
                if aInput.append(bufferToWrite) {
                    lastWrittenAudioPTS = effectivePTS
                }
            }

        default:
            break
        }
    }

    // MARK: - SCStreamDelegate

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        DispatchQueue.main.async { [weak self] in
            self?.onStreamError?(error)
        }
    }

    // MARK: - Helpers

    private static func isCompleteScreenFrame(_ sampleBuffer: CMSampleBuffer) -> Bool {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let statusRaw = attachments.first?[.status] as? Int,
              let status = SCFrameStatus(rawValue: statusRaw) else {
            return false
        }
        return status == .complete
    }

    private static func shiftSampleBufferTiming(_ sampleBuffer: CMSampleBuffer, bySubtracting offset: CMTime) -> CMSampleBuffer? {
        var count: CMItemCount = 0
        guard CMSampleBufferGetSampleTimingInfoArray(sampleBuffer, entryCount: 0, arrayToFill: nil, entriesNeededOut: &count) == noErr,
              count > 0 else {
            return nil
        }

        var timings = [CMSampleTimingInfo](repeating: CMSampleTimingInfo(), count: count)
        guard CMSampleBufferGetSampleTimingInfoArray(sampleBuffer, entryCount: count, arrayToFill: &timings, entriesNeededOut: &count) == noErr else {
            return nil
        }

        for i in 0..<timings.count {
            if timings[i].presentationTimeStamp.isValid {
                timings[i].presentationTimeStamp = CMTimeSubtract(timings[i].presentationTimeStamp, offset)
            }
            if timings[i].decodeTimeStamp.isValid {
                timings[i].decodeTimeStamp = CMTimeSubtract(timings[i].decodeTimeStamp, offset)
            }
        }

        var copyOut: CMSampleBuffer?
        let status = CMSampleBufferCreateCopyWithNewTiming(
            allocator: kCFAllocatorDefault,
            sampleBuffer: sampleBuffer,
            sampleTimingEntryCount: timings.count,
            sampleTimingArray: &timings,
            sampleBufferOut: &copyOut
        )
        return status == noErr ? copyOut : nil
    }
}
