import Foundation

/// Opt in per installation. A matching provider name, URL prefix or model name alone
/// must never change the transport of a custom engine.
enum VoicePolishRoute {
    static let defaultsKey = "voice_builtin_polish_direct"

    static func isDirect(
        config: EngineConfig,
        enabled: Bool = UserDefaults.standard.bool(forKey: defaultsKey)
    ) -> Bool {
        enabled && config.id == KOKBuiltinService.modelID
            && config.type == .openAICompatible
            && config.modelName == KOKBuiltinService.modelName
            && config.apiURL == KOKBuiltinService.productionEndpoint
    }

    nonisolated static func makeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = [:]
        config.urlCache = nil
        config.httpShouldSetCookies = false
        config.waitsForConnectivity = false
        config.timeoutIntervalForRequest = 45
        return URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
    }

    // Even a same-host redirect would leave the one permitted endpoint.
    nonisolated final class NoRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(
            _ session: URLSession, task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
            completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) {
            completionHandler(nil)
        }
    }
}
