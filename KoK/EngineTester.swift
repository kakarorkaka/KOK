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
        name: String,
        type: EngineConfig.EngineType,
        apiURL: String,
        apiKey: String,
        modelName: String,
        modelDisplayName: String
    ) async -> Outcome {
        let config = EngineConfig(
            id: UUID(),
            name: name,
            type: type,
            apiURL: apiURL,
            apiKey: apiKey,
            modelName: modelName,
            isEnabled: true
        )
        
        let started = CFAbsoluteTimeGetCurrent()
        do {
            let summary: String
            if type == .deepL {
                let result = try await UnifiedTranslationService().translate(
                    text: "hello",
                    to: TranslationTarget(code: "ZH", languageName: "Simplified Chinese", sourceName: "English"),
                    using: config
                )
                summary = "翻译正常：\(result.text.prefix(20))"
            } else {
                let text = try await LLMClient().complete(
                    messages: [ChatMessage(role: .user, content: "Reply with the single word: pong")],
                    using: config
                )
                summary = "连接正常：\(text.prefix(20))"
            }
            let ms = Int((CFAbsoluteTimeGetCurrent() - started) * 1000)
            return Outcome(succeeded: true, message: "\(summary) · \(modelDisplayName) · \(ms) ms")
        } catch {
            let ms = Int((CFAbsoluteTimeGetCurrent() - started) * 1000)
            return Outcome(succeeded: false, message: "\(error.localizedDescription)（\(ms) ms）")
        }
    }
}
