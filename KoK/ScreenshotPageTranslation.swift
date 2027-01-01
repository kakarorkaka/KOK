//
//  ScreenshotPageTranslation.swift
//  KoK
//
//  截图「翻译整页」：本机 OCR → 按当前翻译引擎/方向翻译 → 弹出原文/译文面板。
//

import AppKit
import Combine
import CoreGraphics
import Foundation
import ImageIO
import SwiftUI
import Vision

// MARK: - 文本分段

/// 把 OCR 出来的一整页文字拆成适合单次翻译的段，避免长页面被输出 token 上限截断。
enum ScreenshotTextChunker {
    static let defaultMaxCharacters = 1200

    static func chunks(from text: String, maxCharacters: Int = defaultMaxCharacters) -> [String] {
        let limit = max(1, maxCharacters)
        let normalized = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        guard !normalized.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return []
        }

        var atoms: [String] = []
        for line in normalized.components(separatedBy: "\n") {
            if line.count <= limit {
                atoms.append(line)
            } else {
                atoms.append(contentsOf: hardSplit(line, limit: limit))
            }
        }

        var chunks: [String] = []
        var current = ""
        for atom in atoms {
            if current.isEmpty {
                current = atom
            } else if current.count + 1 + atom.count <= limit {
                current += "\n" + atom
            } else {
                chunks.append(current)
                current = atom
            }
        }
        if !current.isEmpty {
            chunks.append(current)
        }
        return chunks.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    private static func hardSplit(_ line: String, limit: Int) -> [String] {
        var pieces: [String] = []
        var start = line.startIndex
        while start < line.endIndex {
            let end = line.index(start, offsetBy: limit, limitedBy: line.endIndex) ?? line.endIndex
            pieces.append(String(line[start..<end]))
            start = end
        }
        return pieces
    }
}

// MARK: - OCR

enum ScreenshotTextRecognizer {
    enum RecognitionError: LocalizedError {
        case noText

        var errorDescription: String? {
            "没有识别到可翻译的文字"
        }
    }

    /// 在后台跑 Vision，避免识别整页时卡住面板。
    nonisolated static func recognizeText(in image: CGImage) async throws -> String {
        let lines = try await Task.detached(priority: .userInitiated) {
            try recognizeSync(in: image)
        }.value

        guard !lines.isEmpty else {
            throw RecognitionError.noText
        }
        return lines.joined(separator: "\n")
    }

    private nonisolated static func recognizeSync(in image: CGImage) throws -> [String] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true

        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        try handler.perform([request])

        let observations = request.results ?? []
        // Vision 的坐标原点在左下角；整页阅读顺序按 y 从大到小、同一行按 x 从小到大。
        let ordered = observations.sorted { lhs, rhs in
            let lhsMidY = lhs.boundingBox.midY
            let rhsMidY = rhs.boundingBox.midY
            if abs(lhsMidY - rhsMidY) > 0.01 {
                return lhsMidY > rhsMidY
            }
            return lhs.boundingBox.minX < rhs.boundingBox.minX
        }

        return ordered.compactMap { observation in
            let text = observation.topCandidates(1).first?.string
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return (text?.isEmpty == false) ? text : nil
        }
    }
}

// MARK: - 翻译流程

enum ScreenshotPageTranslationError: LocalizedError {
    case invalidImage
    case noEngine

    var errorDescription: String? {
        switch self {
        case .invalidImage:
            return "截图图片无法读取"
        case .noEngine:
            return "没有可用的翻译服务，请先在「设置 ▸ AI 服务」里添加或选择一个服务"
        }
    }
}

@MainActor
final class ScreenshotPageTranslationModel: ObservableObject {
    enum Phase: Equatable {
        case idle
        case recognizing
        case translating(current: Int, total: Int)
        case done
        case failed(String)
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var sourceText = ""
    @Published private(set) var translatedText = ""
    @Published private(set) var engineName = ""
    @Published private(set) var targetLanguage = ""

    private let targetProvider: @MainActor (String) -> TranslationTarget
    private let engineProvider: @MainActor () -> EngineConfig?
    private let recognizer: @MainActor (CGImage) async throws -> String
    private let translator: @MainActor (String, TranslationTarget, EngineConfig) async throws -> String

    private var task: Task<Void, Never>?
    private var imageData: Data?

    init(
        targetProvider: @escaping @MainActor (String) -> TranslationTarget = {
            ChatPanelController.shared.viewModel.translationTarget(for: $0)
        },
        engineProvider: @escaping @MainActor () -> EngineConfig? = {
            EngineManager.shared.selectedEngine
        },
        recognizer: @escaping @MainActor (CGImage) async throws -> String = { image in
            try await ScreenshotTextRecognizer.recognizeText(in: image)
        },
        translator: @escaping @MainActor (String, TranslationTarget, EngineConfig) async throws -> String = {
            text, target, engine in
            try await UnifiedTranslationService().translate(
                text: text,
                to: target,
                using: engine
            ).text
        }
    ) {
        self.targetProvider = targetProvider
        self.engineProvider = engineProvider
        self.recognizer = recognizer
        self.translator = translator
    }

    func start(output: ScreenshotRenderedImage) {
        imageData = output.pngData
        start(pngData: output.pngData)
    }

    func retry() {
        guard let imageData else { return }
        start(pngData: imageData)
    }

    func cancel() {
        task?.cancel()
        task = nil
    }

    private func start(pngData: Data) {
        task?.cancel()
        phase = .recognizing
        sourceText = ""
        translatedText = ""
        targetLanguage = ""

        guard let engine = engineProvider() else {
            engineName = ""
            phase = .failed(ScreenshotPageTranslationError.noEngine.localizedDescription)
            return
        }
        engineName = engine.name

        task = Task { [weak self] in
            guard let self else { return }
            do {
                guard let cgImage = Self.makeCGImage(from: pngData) else {
                    throw ScreenshotPageTranslationError.invalidImage
                }

                let recognized = try await recognizer(cgImage)
                try Task.checkCancellation()
                let source = recognized.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !source.isEmpty else {
                    throw ScreenshotTextRecognizer.RecognitionError.noText
                }
                sourceText = source

                let target = targetProvider(source)
                targetLanguage = target.languageName
                let chunks = ScreenshotTextChunker.chunks(from: source)

                var pieces: [String] = []
                for (index, chunk) in chunks.enumerated() {
                    try Task.checkCancellation()
                    phase = .translating(current: index + 1, total: chunks.count)
                    let result = try await translator(chunk, target, engine)
                    try Task.checkCancellation()
                    pieces.append(result.trimmingCharacters(in: .whitespacesAndNewlines))
                    translatedText = pieces.joined(separator: "\n")
                }

                phase = .done
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                phase = .failed(error.localizedDescription)
            }
        }
    }

    private static func makeCGImage(from data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return nil
        }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }
}

// MARK: - 结果窗口

@MainActor
final class ScreenshotPageTranslationWindowController: NSObject, NSWindowDelegate {
    static let shared = ScreenshotPageTranslationWindowController()

    let model = ScreenshotPageTranslationModel()
    private var window: NSWindow?

    private override init() {
        super.init()
    }

    func show(_ output: ScreenshotRenderedImage) {
        let window = ensureWindow()
        model.start(output: output)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func close() {
        window?.close()
    }

    func windowWillClose(_ notification: Notification) {
        model.cancel()
        window = nil
    }

    private func ensureWindow() -> NSWindow {
        if let window {
            return window
        }

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 720, height: 600),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "KoK · 翻译整页"
        window.contentMinSize = NSSize(width: 520, height: 380)
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.tabbingMode = .disallowed
        window.level = .floating
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.hidesOnDeactivate = false
        window.center()
        window.delegate = self
        window.contentView = NSHostingView(
            rootView: ScreenshotPageTranslationView(
                model: model,
                onClose: { [weak self] in self?.close() }
            )
        )

        self.window = window
        return window
    }
}
