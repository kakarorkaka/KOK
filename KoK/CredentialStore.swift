//
//  CredentialStore.swift
//  KoK
//
//  凭据的安全存储：API Key、腾讯云 SecretKey 等不再明文躺在 UserDefaults 里。
//
//  分三层：
//  - `CredentialStoring`：最小存储协议。生产用 Keychain，测试用内存实现，
//    未签名 / 无钥匙串权限的环境（单元测试 bundle）会安全地退化成「写不进去」。
//  - `SecureCredentials`：带「明文迁移」语义的统一入口。读的时候如果安全存储
//    没有、而 UserDefaults 里还有旧明文，就迁一次；写失败时保留明文，绝不丢用户
//    刚填好的 Key。
//  - `CredentialAccount`：账户名集中在这里，避免各处拼字符串。
//

import Foundation
import Security

// MARK: - 账户名

enum CredentialAccount {
    static func provider(_ id: UUID) -> String { "provider.\(id.uuidString)" }
    static let tencentAppID = "voice.tencent.appID"
    static let tencentSecretID = "voice.tencent.secretID"
    static let tencentSecretKey = "voice.tencent.secretKey"
    static let imageGeneration = "image.generation.apiKey"
}

// MARK: - 存储协议

protocol CredentialStoring {
    func value(for account: String) -> String?
    @discardableResult func setValue(_ value: String, for account: String) -> Bool
    @discardableResult func removeValue(for account: String) -> Bool
}

// MARK: - Keychain 实现

/// 钥匙串实现：service 用 bundle id，账户名见 `CredentialAccount`。
/// 不指定 access group，因此只有本 App 能读；升级签名不变时条目继续有效。
///
/// 刻意用 struct：值类型没有 deinit，避免 MainActor 隔离类在释放时走
/// isolated-deinit 路径（Swift 6.3 运行时在这条路径上有已知的释放崩溃）。
struct KeychainCredentialStore: CredentialStoring {
    private let service: String

    init(service: String = Bundle.main.bundleIdentifier ?? "Translator-App.KoK") {
        self.service = service
    }
    func value(for account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    func setValue(_ value: String, for account: String) -> Bool {
        guard let data = value.data(using: .utf8) else { return false }

        // 先删后加：不同版本写过的属性（可访问性、标签）可能不一致，
        // 用 update 需要先命中旧条目，命中不了就会静默失败。
        removeValue(for: account)

        let attributes: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            // 语音输入可能在锁屏后继续收尾；AfterFirstUnlock 才能在后台读到。
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
            kSecValueData as String: data,
        ]
        return SecItemAdd(attributes as CFDictionary, nil) == errSecSuccess
    }

    @discardableResult
    func removeValue(for account: String) -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let status = SecItemDelete(query as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }

    /// 探测钥匙串是否真的可写：未签名的测试 bundle 会拿不到授权，
    /// 这时所有调用方都必须能退化成明文，而不是把用户凭据弄丢。
    var isWritable: Bool {
        let probe = "kok.keychain.probe.\(UUID().uuidString)"
        guard setValue("1", for: probe) else { return false }
        removeValue(for: probe)
        return true
    }
}

// MARK: - 内存实现（测试 / 降级）

struct InMemoryCredentialStore: CredentialStoring {
    /// 用 ObjC 容器承载可变状态：既有引用语义，又不引入 Swift 隔离类的 deinit
    /// （Swift 6.3 的 isolated deinit 在 XCTest 环境下有释放崩溃）。
    private let storage: NSMutableDictionary
    private let lock: NSLock
    /// 模拟「钥匙串写不进去」的场景，用来验证明文不会被误删。
    let allowsWrites: Bool

    init(storage: [String: String] = [:], allowsWrites: Bool = true) {
        self.storage = NSMutableDictionary(dictionary: storage)
        self.lock = NSLock()
        self.allowsWrites = allowsWrites
    }

    func value(for account: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return storage[account] as? String
    }

    @discardableResult
    func setValue(_ value: String, for account: String) -> Bool {
        guard allowsWrites else { return false }
        lock.lock()
        defer { lock.unlock() }
        storage[account] = value
        return true
    }

    @discardableResult
    func removeValue(for account: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        storage.removeObject(forKey: account)
        return true
    }

    var accounts: [String] {
        lock.lock()
        defer { lock.unlock() }
        return storage.allKeys.compactMap { $0 as? String }
    }
}

// MARK: - 统一入口

/// 带明文迁移语义的凭据入口。
///
/// 读：`安全存储 → 旧明文（迁移一次）→ nil`。
/// 写：先写安全存储，成功才清掉旧明文；失败则退回明文，保证不丢数据。
struct SecureCredentials {
    static let shared = SecureCredentials()

    let store: CredentialStoring
    let defaults: UserDefaults

    init(store: CredentialStoring = KeychainCredentialStore(), defaults: UserDefaults = .standard) {
        self.store = store
        self.defaults = defaults
    }
    var isSecureStoreAvailable: Bool {
        (store as? KeychainCredentialStore)?.isWritable ?? true
    }
    func value(for account: String, legacyKey: String? = nil) -> String? {
        if let stored = store.value(for: account), !stored.isEmpty {
            return stored
        }
        guard let legacyKey, let legacy = defaults.string(forKey: legacyKey), !legacy.isEmpty else {
            return nil
        }
        if store.setValue(legacy, for: account) {
            defaults.removeObject(forKey: legacyKey)
        }
        // 迁移失败时返回明文，让功能继续可用；下次启动再试一次。
        return legacy
    }
    func setValue(_ value: String, for account: String, legacyKey: String? = nil) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            store.removeValue(for: account)
            if let legacyKey { defaults.removeObject(forKey: legacyKey) }
            return
        }
        if store.setValue(trimmed, for: account) {
            if let legacyKey { defaults.removeObject(forKey: legacyKey) }
        } else if let legacyKey {
            // 钥匙串不可用时退回明文：宁可安全性弱一点，也不能把用户填的 Key 丢掉。
            defaults.set(trimmed, forKey: legacyKey)
        }
    }
    func removeValue(for account: String, legacyKey: String? = nil) {
        store.removeValue(for: account)
        if let legacyKey { defaults.removeObject(forKey: legacyKey) }
    }
}
