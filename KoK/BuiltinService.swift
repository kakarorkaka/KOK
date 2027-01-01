//
//  BuiltinService.swift
//  KoK
//
//  开箱即用的内置模型服务。
//  客户端不保存上游模型的 Key；请求通过 api.openvoice.top 转发，服务端拿 Key。
//  安装 UUID 只用于按设备限流，不是密钥。
//

import Foundation

enum KOKBuiltinService {
    /// 固定的 ProviderModel.id：一旦发布就不能改，否则已保存的默认引擎会丢。
    static let providerID = UUID(uuidString: "EA55ED3A-DE25-4025-80CD-A62E36509D8E")!
    static let modelID = UUID(uuidString: "D6A12F84-CC08-4710-A99F-DD70905F94ED")!

    static let providerName = "KoK 内置"
    static let modelDisplayName = "KoK 闪速"
    static let modelName = "kok-flash"
    static let installIDKey = "kok_relay_install_id"
    static let productionEndpoint = "https://api.openvoice.top/v1/chat/completions"

    static var endpoint: String {
        #if DEBUG
        if let override = ProcessInfo.processInfo.environment["KOK_RELAY_ENDPOINT"],
           !override.isEmpty {
            return override
        }
        #endif
        return productionEndpoint
    }

    /// 由对话接口推出额度查询地址，兼容 /v1/... 和带前缀的部署。
    static var usageEndpoint: String {
        endpoint.replacingOccurrences(of: "/chat/completions", with: "/usage")
    }

    /// 混元 ASR 的签名地址：服务器只签一次性的 WebSocket URL，音频仍由客户端直连腾讯云。
    static var asrSignEndpoint: String {
        endpoint.replacingOccurrences(of: "/chat/completions", with: "/asr/hy/sign")
    }

    /// 兑换码（现阶段不接支付，用人工发的码开通 Pro）。
    static var redeemEndpoint: String {
        endpoint.replacingOccurrences(of: "/chat/completions", with: "/redeem")
    }

    static func installID(defaults: UserDefaults = .standard) -> String {
        if let existing = defaults.string(forKey: installIDKey),
           !existing.isEmpty {
            return existing
        }
        let id = UUID().uuidString
        defaults.set(id, forKey: installIDKey)
        return id
    }

    static func makeProvider(installID: String) -> Provider {
        Provider(
            id: providerID,
            name: providerName,
            type: .openAICompatible,
            apiURL: endpoint,
            apiKey: installID,
            isEnabled: true,
            models: [
                ProviderModel(
                    id: modelID,
                    name: modelDisplayName,
                    modelName: modelName,
                    isEnabled: true
                )
            ],
            note: "免配置"
        )
    }
}

extension Provider {
    var isBuiltIn: Bool {
        id == KOKBuiltinService.providerID
    }
}

struct BuiltinServiceUsage: Decodable, Equatable {
    struct Amount: Decodable, Equatable {
        let limit: Int
        let used: Int
        let remaining: Int?
    }

    struct CreditAmount: Decodable, Equatable {
        let limit: Int
        let remaining: Int
    }

    struct Credits: Decodable, Equatable {
        let chat: CreditAmount
        let asr: CreditAmount
    }

    let day: String
    let model: String
    let install: Amount
    var asrInstall: Amount? = nil
    let ip: Amount
    let global: Amount
    /// 下面这些是加了「credits」之后服务端才返回的；老服务端没有，所以都可选。
    let month: String?
    let plan: String?
    let proUntil: String?
    let credits: Credits?

    var isPro: Bool { plan == "pro" }
}

struct BuiltinRedeemResult: Decodable, Equatable {
    let ok: Bool
    let plan: String
    let proUntil: String?
    let label: String?
    let credits: BuiltinServiceUsage.Credits?
}

/// 服务端的错误回应：{ "error": { "message": "...", "type": "...", "code": "..." } }
private struct BuiltinServiceErrorEnvelope: Decodable {
    struct Payload: Decodable { let message: String }
    let error: Payload
}

struct BuiltinRedeemError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

enum BuiltinServiceClient {
    static func fetchUsage() async throws -> BuiltinServiceUsage {
        guard let url = URL(string: KOKBuiltinService.usageEndpoint) else {
            throw URLError(.badURL)
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 8
        request.setValue(
            "Bearer \(KOKBuiltinService.installID())",
            forHTTPHeaderField: "Authorization"
        )
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw URLError(.badServerResponse)
        }
        return try JSONDecoder().decode(BuiltinServiceUsage.self, from: data)
    }

    static func redeem(code: String) async throws -> BuiltinRedeemResult {
        guard let url = URL(string: KOKBuiltinService.redeemEndpoint) else {
            throw URLError(.badURL)
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 12
        request.setValue(
            "Bearer \(KOKBuiltinService.installID())",
            forHTTPHeaderField: "Authorization"
        )
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONEncoder().encode(["code": code])

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }
        guard (200..<300).contains(http.statusCode) else {
            let message = (try? JSONDecoder().decode(BuiltinServiceErrorEnvelope.self, from: data))?.error.message
            throw BuiltinRedeemError(message: message ?? "兑换没有成功（\(http.statusCode)）")
        }
        return try JSONDecoder().decode(BuiltinRedeemResult.self, from: data)
    }
}
