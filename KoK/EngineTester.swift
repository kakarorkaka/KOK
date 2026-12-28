//
//  EngineTester.swift
//  KoK
//
//  引擎连通性测试：服务商详情页的「测试」与添加服务商弹窗里的「测试连接」共用。
//

import Foundation

enum EngineTester {
    
    struct Outcome {
        let succeeded: Bool
        let message: String
    }
    
    /// 发一条测试请求：DeepL 真翻一句，其余发 pong。
    /// 返回的文案里带往返耗时，成功失败都带。
    static func test(
        modelID: UUID = UUID(),
        name: String,
        type: EngineConfig.EngineType,
        apiURL: String,
        apiKey: String,
        modelName: String,
        modelDisplayName: String
    ) async -> Outcome {
        let config = EngineConfig(
            id: modelID,
            name: name,
            type: type,
            apiURL: apiURL,
            apiKey: apiKey,
            modelName: modelName,
            isEnabled: true
        )
        
        return await test(config, displayName: modelDisplayName)
    }

    static func test(_ config: EngineConfig, displayName: String) async -> Outcome {
        let started = CFAbsoluteTimeGetCurrent()
        do {
            let text: String
            if config.type == .deepL {
                let result = try await UnifiedTranslationService().translate(
                    text: "hello",
                    to: TranslationTarget(code: "ZH", languageName: "Simplified Chinese", sourceName: "English"),
                    using: config
                )
                text = result.text
            } else {
                text = try await LLMClient().complete(
                    messages: [ChatMessage(role: .user, content: "Reply with the single word: pong")],
                    using: config
                )
            }
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw ServiceError.emptyResponse(config.name)
            }
            let ms = Int((CFAbsoluteTimeGetCurrent() - started) * 1000)
            return Outcome(succeeded: true, message: "连接正常 · \(displayName) · \(ms) ms")
        } catch {
            let ms = Int((CFAbsoluteTimeGetCurrent() - started) * 1000)
            return Outcome(succeeded: false, message: "\(ServiceError.safeSummary(for: error))（\(ms) ms）")
        }
    }
}
