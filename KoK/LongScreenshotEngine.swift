//
//  LongScreenshotEngine.swift
//  KoK
//
//  长截图的抓帧引擎：用 ScreenCaptureKit 定向抓取选区，排除 KoK 自己的窗口，
//  在后台把连续帧交给 LongScreenshotAssembler 增量拼接。
//

import CoreGraphics
import Foundation
import ScreenCaptureKit

nonisolated struct LongScreenshotCaptureSpec: Sendable {
    let displayID: CGDirectDisplayID
    let sourceRect: CGRect
    let pixelWidth: Int
    let pixelHeight: Int
    let interval: TimeInterval
}

nonisolated struct LongScreenshotProgress: @unchecked Sendable {
    let frameCount: Int
    let acceptedShiftCount: Int
    let warning: String?
    let previewImage: CGImage?
    let pixelWidth: Int
    let pixelHeight: Int
}

nonisolated struct LongScreenshotCaptureResult: @unchecked Sendable {
    let previewImage: CGImage
    let pngData: Data
    let pixelWidth: Int
    let pixelHeight: Int
    let frameCount: Int
    let acceptedShiftCount: Int
    let hadGap: Bool
    let stoppedAtLimit: Bool
}

nonisolated final class LongScreenshotEngine: @unchecked Sendable {
    private static let previewMaxWidth: CGFloat = 760
    private static let previewMaxHeight: CGFloat = 600
    private static let previewMinInterval: TimeInterval = 0.2

    private enum StopMode {
        case running
        case finishing
        case cancelling
    }

    private let spec: LongScreenshotCaptureSpec
    private let progress: @MainActor @Sendable (LongScreenshotProgress) -> Void
    private let completion: @MainActor @Sendable (Result<LongScreenshotCaptureResult, LongScreenshotError>) -> Void

    private let lock = NSLock()
    private var mode: StopMode = .running
    private var task: Task<Void, Never>?

    init(
        spec: LongScreenshotCaptureSpec,
        progress: @escaping @MainActor @Sendable (LongScreenshotProgress) -> Void,
        completion: @escaping @MainActor @Sendable (Result<LongScreenshotCaptureResult, LongScreenshotError>) -> Void
    ) {
        self.spec = spec
        self.progress = progress
        self.completion = completion
    }

    func start() {
        lock.lock()
        let alreadyStarted = task != nil
        lock.unlock()
        guard !alreadyStarted else { return }

        let task = Task.detached(priority: .userInitiated) { [self] in
            await run()
        }
        lock.lock()
        self.task = task
        lock.unlock()
    }

    func finish() {
        setMode(.finishing)
    }

    func cancel() {
        setMode(.cancelling)
    }

    private func setMode(_ mode: StopMode) {
        lock.lock()
        self.mode = mode
        lock.unlock()
    }

    private func currentMode() -> StopMode {
        lock.lock()
        defer { lock.unlock() }
        return mode
    }

    private struct CaptureContext {
        let filter: SCContentFilter
    }

    private func run() async {
        do {
            let context = try await prepareCapture()
            let assembler = LongScreenshotAssembler()

            var frameCount = 0
            var captureFailures = 0
            var consecutiveRejections = 0
            var warning: String?
            var stoppedAtLimit = false
            var lastPreviewTime: TimeInterval = 0

            // 让截图浮层彻底消失、原 App 重新拿到焦点后再开始抓帧。
            try? await Task.sleep(nanoseconds: 200_000_000)

            while currentMode() == .running {
                let frame: CGImage
                do {
                    frame = try await captureFrame(context: context)
                    captureFailures = 0
                } catch {
                    captureFailures += 1
                    if captureFailures >= 10 {
                        throw LongScreenshotError.captureFailed
                    }
                    await publishProgress(
                        frameCount: frameCount,
                        acceptedCount: assembler.acceptedShiftCount,
                        warning: "采集画面暂时失败，正在重试…",
                        previewImage: nil,
                        pixelWidth: assembler.baseline?.width ?? 0,
                        pixelHeight: assembler.totalHeight
                    )
                    try? await Task.sleep(nanoseconds: 180_000_000)
                    continue
                }

                frameCount += 1
                let addResult = assembler.add(frame)
                switch addResult {
                case .baseline, .unchanged, .appended:
                    consecutiveRejections = 0
                    if warning != "有画面未能对齐，长图可能缺少一段" {
                        warning = nil
                    }
                case .rejected:
                    consecutiveRejections += 1
                    if consecutiveRejections >= 3 {
                        warning = "滚动太快或画面变化太大，请慢一点滚动"
                    }
                case .reset:
                    consecutiveRejections = 0
                    warning = "有画面未能对齐，长图可能缺少一段"
                case .limitReached:
                    stoppedAtLimit = true
                    warning = "长图已达到长度上限，已自动结束"
                }

                if assembler.hadGap, warning == nil {
                    warning = "长图可能缺少一段（之前有帧未能对齐）"
                }

                var previewImage: CGImage?
                let now = Date().timeIntervalSinceReferenceDate
                let shouldPreview: Bool
                switch addResult {
                case .baseline, .limitReached:
                    shouldPreview = true
                case .appended:
                    shouldPreview = now - lastPreviewTime >= Self.previewMinInterval
                default:
                    shouldPreview = false
                }
                if shouldPreview {
                    previewImage = assembler.makePreview(
                        maxWidth: Self.previewMaxWidth,
                        maxHeight: Self.previewMaxHeight
                    )
                    lastPreviewTime = now
                }

                await publishProgress(
                    frameCount: frameCount,
                    acceptedCount: assembler.acceptedShiftCount,
                    warning: warning,
                    previewImage: previewImage,
                    pixelWidth: assembler.baseline?.width ?? 0,
                    pixelHeight: assembler.totalHeight
                )

                if case .limitReached = addResult {
                    break
                }
                if currentMode() != .running {
                    break
                }

                let nanoseconds = UInt64(spec.interval * 1_000_000_000)
                try? await Task.sleep(nanoseconds: max(20_000_000, nanoseconds))
            }

            if currentMode() == .cancelling {
                await complete(.failure(.cancelled))
                return
            }

            let image = try assembler.finish()
            guard let pngData = LongScreenshotImageOutput.pngData(for: image),
                  let previewImage = LongScreenshotImageOutput.previewImage(from: image)
            else {
                await complete(.failure(.composeFailed))
                return
            }
            let result = LongScreenshotCaptureResult(
                previewImage: previewImage,
                pngData: pngData,
                pixelWidth: image.width,
                pixelHeight: image.height,
                frameCount: frameCount,
                acceptedShiftCount: assembler.acceptedShiftCount,
                hadGap: assembler.hadGap,
                stoppedAtLimit: stoppedAtLimit
            )
            await complete(.success(result))
        } catch let error as LongScreenshotError {
            await complete(.failure(error))
        } catch {
            await complete(.failure(.captureFailed))
        }
    }

    private func prepareCapture() async throws -> CaptureContext {
        guard spec.pixelWidth > 0, spec.pixelHeight > 0 else {
            throw LongScreenshotError.captureFailed
        }

        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(
                false,
                onScreenWindowsOnly: true
            )
        } catch {
            throw LongScreenshotError.captureFailed
        }

        guard let display = content.displays.first(where: { $0.displayID == spec.displayID }) else {
            throw LongScreenshotError.noDisplay
        }

        let ownBundleIdentifier = Bundle.main.bundleIdentifier
        let ownApplications = content.applications.filter {
            $0.bundleIdentifier == ownBundleIdentifier
        }
        let ownWindows = content.windows.filter {
            $0.owningApplication?.bundleIdentifier == ownBundleIdentifier
        }

        let filter: SCContentFilter
        if !ownApplications.isEmpty {
            filter = SCContentFilter(
                display: display,
                excludingApplications: ownApplications,
                exceptingWindows: []
            )
        } else if !ownWindows.isEmpty {
            // 极端情况下 SCShareableContent 没有列出 KoK 本体，退而按窗口排除。
            filter = SCContentFilter(
                display: display,
                excludingWindows: ownWindows
            )
        } else {
            filter = SCContentFilter(
                display: display,
                excludingApplications: [],
                exceptingWindows: []
            )
        }
        return CaptureContext(filter: filter)
    }

    private func captureFrame(context: CaptureContext) async throws -> CGImage {
        let configuration = SCStreamConfiguration()
        configuration.showsCursor = false
        configuration.sourceRect = spec.sourceRect
        configuration.width = spec.pixelWidth
        configuration.height = spec.pixelHeight
        do {
            return try await SCScreenshotManager.captureImage(
                contentFilter: context.filter,
                configuration: configuration
            )
        } catch {
            throw LongScreenshotError.captureFailed
        }
    }

    private func publishProgress(
        frameCount: Int,
        acceptedCount: Int,
        warning: String?,
        previewImage: CGImage?,
        pixelWidth: Int,
        pixelHeight: Int
    ) async {
        let progress = self.progress
        let update = LongScreenshotProgress(
            frameCount: frameCount,
            acceptedShiftCount: acceptedCount,
            warning: warning,
            previewImage: previewImage,
            pixelWidth: pixelWidth,
            pixelHeight: pixelHeight
        )
        await MainActor.run {
            progress(update)
        }
    }

    private func complete(
        _ result: Result<LongScreenshotCaptureResult, LongScreenshotError>
    ) async {
        let completion = self.completion
        await MainActor.run {
            completion(result)
        }
    }
}
