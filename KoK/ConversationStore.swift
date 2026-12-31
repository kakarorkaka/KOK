//
//  ConversationStore.swift
//  KoK
//
//  「退出后保留当前对话」——默认关闭的可选项。
//
//  打开后：当前这一轮对话（文字 + 生成结果）会存到
//  ~/Library/Application Support/KoK/conversation.json，下次启动恢复；
//  点「新对话」或关掉开关都会删除它。
//
//  刻意不保存「输入图片」（截图 / 参考图）：它们体积最大、多是临时上下文，
//  存下来收益低、隐私面大。这一点在设置页的说明里写清楚了。
//

import Foundation

@MainActor
final class ConversationStore {
    static let shared = ConversationStore()
    
    /// 存档里的变换卡片收尾状态。
    ///
    /// 刻意把「完整」也写成显式的 `"complete"`，而不是用「字段缺失」表示：
    /// 恢复侧必须能分清「这张卡是完整完成的」和「这是旧版存档、压根没有这个字段」。
    /// 混在一起的话，正常完成的译文卡重启后会被当成旧存档保守降级，
    /// 再也替换不回原文。
    enum StoredTransformState: String, Codable {
        case complete
        case failed
        case aborted
        case truncated
        /// 落盘时这次请求还在跑
        case interrupted
        
        init(_ state: ChatMessage.TransformState?) {
            switch state {
            case .none: self = .complete
            case .some(.failed): self = .failed
            case .some(.aborted): self = .aborted
            case .some(.truncated): self = .truncated
            case .some(.interrupted): self = .interrupted
            }
        }
        
        /// 还原成运行时状态：完整 → nil（完整完成的卡片没有收尾标记）
        var runtimeState: ChatMessage.TransformState? {
            switch self {
            case .complete: return nil
            case .failed: return .failed
            case .aborted: return .aborted
            case .truncated: return .truncated
            case .interrupted: return .interrupted
            }
        }
    }
    
    struct StoredMessage: Codable {
        var role: String
        var text: String
        var hidden: Bool
        var transformSource: String?
        var transformActionId: String?
        /// 变换卡片的收尾状态。完整完成也会显式写成 "complete"；
        /// 只有旧版存档才会缺这个字段（解码为 nil）。
        var transformState: StoredTransformState?
        /// 这条回答不完整（流式中途退出 / 中断）。
        /// 独立字段：transformState 只描述变换卡片，普通问答回答没有它。
        /// 旧版存档缺这个字段，解码为 nil。
        var incomplete: Bool?
        /// 生成结果的图片文件名（images/ 下）
        var generatedImageFile: String?
    }
    
    private let directory: URL
    private let fileURL: URL
    
    private convenience init() {
        let base = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support")
        self.init(directory: base.appendingPathComponent(KoKStorage.folder, isDirectory: true))
    }
    
    /// 指定目录。单元测试用它指向临时目录，不会碰到用户真实保存的对话。
    init(directory: URL) {
        self.directory = directory
        fileURL = directory.appendingPathComponent("conversation.json")
    }
    
    var storedURL: URL { fileURL }
    
    func save(_ messages: [StoredMessage]) {
        guard !messages.isEmpty else {
            delete()
            return
        }
        do {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            try SafeFileStore(url: fileURL).write(encoder.encode(messages))
        } catch {
            Diagnostics.log("conversation: 保存失败 \(error.localizedDescription)")
        }
    }
    
    func load() -> [StoredMessage] {
        let store = SafeFileStore(url: fileURL)
        let result = store.read { data in
            (try? JSONSerialization.jsonObject(with: data) as? [Any]) != nil
        }
        guard let data = result.data,
              let items = try? JSONSerialization.jsonObject(with: data) as? [Any]
        else { return [] }
        if result.recoveredFromBackup {
            Diagnostics.log("conversation: 主文件损坏，已从备份恢复")
        }
        
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        
        // 逐条解码：一条坏的只丢它自己，不能让整份对话凭空消失
        // （整段解码的话，将来新增字段后回退旧版本、或者存档被改坏一条，
        //   启动后对话就清空了，用户再发一条还会被覆盖）
        return items.compactMap { item in
            // 必须先判断是不是容器：JSONSerialization.data(withJSONObject:) 对标量 / null
            // 抛的是 NSInvalidArgumentException（ObjC 异常），不是 Swift error，try? 抓不住，
            // 会直接 abort 进程——存档里混进一条标量元素，App 每次启动都会崩。
            guard JSONSerialization.isValidJSONObject(item) else { return nil }
            guard let itemData = try? JSONSerialization.data(withJSONObject: item) else { return nil }
            return try? decoder.decode(StoredMessage.self, from: itemData)
        }
    }
    
    func delete() {
        SafeFileStore(url: fileURL).remove()
    }
}

// MARK: - 宽容解码

extension ConversationStore.StoredMessage {
    /// 状态字段出现未知值（将来新增状态后回退旧版本、存档被改坏）时降级成 nil，
    /// 恢复侧按旧存档保守处理；不能让整份对话因此解码失败。
    ///
    /// 写在 extension 里是为了保留编译器合成的逐成员初始化器。
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        role = try container.decode(String.self, forKey: .role)
        text = try container.decode(String.self, forKey: .text)
        hidden = try container.decodeIfPresent(Bool.self, forKey: .hidden) ?? false
        transformSource = try container.decodeIfPresent(String.self, forKey: .transformSource)
        transformActionId = try container.decodeIfPresent(String.self, forKey: .transformActionId)
        // 未知值 / 类型不对都降级成 nil，而不是抛错
        transformState = try? container.decodeIfPresent(
            ConversationStore.StoredTransformState.self,
            forKey: .transformState
        )
        incomplete = try? container.decodeIfPresent(Bool.self, forKey: .incomplete)
        generatedImageFile = try container.decodeIfPresent(String.self, forKey: .generatedImageFile)
    }
}
