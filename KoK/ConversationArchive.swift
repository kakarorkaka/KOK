//
//  ConversationArchive.swift
//  KoK
//
//  会话归档的纯转换：ChatMessage ⇄ ConversationStore.StoredMessage。
//  不读写文件、不改动任何状态；生成结果图片按文件名解析由调用方注入。
//

import Foundation

/// 当前会话与 conversation.json 存档之间的纯转换。
///
/// 写入时要把「此刻还在流式输出」的卡片 / 回答标成未完成；
/// 恢复时既要认出旧版存档（没有 transformState 字段），也要保留图片语义。
enum ConversationArchive {

    /// 变换失败时卡片上写的那句说明。
    ///
    /// 旧版存档没有 transformState 字段，恢复时靠同一组文案把失败卡片认出来，
    /// 所以写入与旧档识别共用一处，避免两边各自改字后失配。
    enum FailureNote {
        static let generic = "处理失败"
        static let timeout = "超时中止"
        static let empty = "没有返回内容"
        static let all: Set<String> = [generic, timeout, empty]
    }

    // MARK: - 写入

    /// ChatMessage → 可落盘的形态。刻意丢掉输入图片（截图 / 参考图）；
    /// 生成结果图片只记文件名，由恢复侧到结果目录里去找。
    ///
    /// - Parameters:
    ///   - runningCardId: 此刻还在流式输出的那张变换卡片（没有则为 nil）
    ///   - runningChatId: 此刻还在流式输出的那条问答回答（没有则为 nil）
    static func storedMessage(
        from message: ChatMessage,
        runningCardId: UUID?,
        runningChatId: UUID?
    ) -> ConversationStore.StoredMessage? {
        let text = message.content
        let imageFile = message.parts.compactMap { part -> String? in
            if case .generatedImage(let image) = part { return image.fileURL.lastPathComponent }
            return nil
        }.first

        // 全空的消息没必要存
        guard !text.isEmpty || imageFile != nil else { return nil }

        return ConversationStore.StoredMessage(
            role: message.role.rawValue,
            text: text,
            hidden: message.hidden,
            transformSource: message.transformSource,
            transformActionId: message.transformActionId,
            // 完整完成也写成显式的 .complete：不能靠「字段缺失」表示完整，
            // 否则恢复侧分不清它和旧版存档。
            //
            // 但这次请求还没跑完就落盘（退出 / 强退 / 崩溃）时绝不能写 complete：
            // 重启后这张半截卡片会变回可以替换回原文的完整卡片。
            transformState: message.id == runningCardId
                ? .interrupted
                : ConversationStore.StoredTransformState(message.transformState),
            // 问答回答还在流式输出就落盘（退出 / 强退 / 崩溃）：恢复后要标「内容不完整」
            incomplete: message.incomplete || message.id == runningChatId,
            generatedImageFile: imageFile
        )
    }

    // MARK: - 恢复

    /// 存档 → 运行时消息。逐条转换，一条不合法只丢它自己。
    ///
    /// - Parameter imageLookup: 按存档里的文件名找回生成结果图片；找不到返回 nil（丢图保文）。
    static func restoredMessages(
        from items: [ConversationStore.StoredMessage],
        imageLookup: (String) -> GeneratedImage?
    ) -> [ChatMessage] {
        items.compactMap { restoredMessage(from: $0, imageLookup: imageLookup) }
    }

    /// 单条存档 → 运行时消息。
    /// 角色未知、或没有任何可用内容（文字 / 图片都丢）时返回 nil。
    static func restoredMessage(
        from item: ConversationStore.StoredMessage,
        imageLookup: (String) -> GeneratedImage?
    ) -> ChatMessage? {
        guard let role = ChatMessage.Role(rawValue: item.role) else { return nil }
        var parts: [MessagePart] = []
        if let file = item.generatedImageFile,
           let image = imageLookup(file) {
            parts.append(.generatedImage(image))
        }
        if !item.text.isEmpty {
            parts.append(.text(item.text))
        }
        guard !parts.isEmpty else { return nil }
        return ChatMessage(
            role: role,
            parts: parts,
            hidden: item.hidden,
            transformSource: item.transformSource,
            transformActionId: item.transformActionId,
            transformState: transformState(for: item),
            incomplete: item.incomplete ?? false
        )
    }

    /// 恢复出来的变换卡片必须带着收尾状态。
    ///
    /// 存档里写了状态就照它还原（包括显式的 "complete" → 运行时 nil，仍然可以替换回原文）。
    /// 只有确认是旧版存档（没有这个字段）才跑文本启发式：认得出失败说明的按失败恢复
    /// （不可替换、不可复制），其余一律按「未完成」恢复（不可替换，只给复制和重译）。
    static func transformState(for item: ConversationStore.StoredMessage) -> ChatMessage.TransformState? {
        guard item.transformSource != nil else { return nil }
        if let stored = item.transformState { return stored.runtimeState }

        let trimmed = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("（"), trimmed.hasSuffix("）"), trimmed.count > 2 else {
            return .truncated
        }
        let note = String(trimmed.dropFirst().dropLast())
        return FailureNote.all.contains(note) ? .failed : .truncated
    }
}
