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

    let day: String
    let model: String
    let install: Amount
    let ip: Amount
    let global: Amount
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
}
