import AppKit
import UniformTypeIdentifiers

/// 动作定义只保存交互方式。每次调用的原文、参考图、口述补充都留在工作区。
enum GuidedAction: String, Codable, CaseIterable {
    case reply, think, prompt
    // 只兼容旧版存档和已绑定的按键。新截图直接成为通用上下文。
    case screenshot

    static let featured: [Self] = [.reply, .think, .prompt]

    var title: String {
        switch self {
        case .reply: "帮我回复"
        case .think: "帮我想清楚"
        case .prompt: "提示词优化"
        case .screenshot: "截图问 AI"
        }
    }

    var icon: String {
        switch self {
        case .reply: "arrowshape.turn.up.left"
        case .think: "lightbulb"
        case .prompt: "wand.and.stars"
        case .screenshot: "viewfinder"
        }
    }

    var summary: String {
        switch self {
        case .reply: "选中消息或聊天截图，说说你的想法，拟一条回复"
        case .think: "理清零散想法，找出关键取舍和下一步"
        case .prompt: "把一句需求或一张参考图写成可复用的提示词"
        case .screenshot: "框选屏幕或添加图片，针对画面提问"
        }
    }

    var placeholder: String {
        switch self {
        case .reply: "你想怎么回？比如，周五只能交测试版"
        case .think: "最拿不准的是什么？"
        case .prompt: "准备用在哪个工具？有哪些限制？"
        case .screenshot: "想问什么？留空时描述画面内容"
        }
    }

    var example: String {
        switch self {
        case .reply: "客户问：周五之前能交付正式版吗？我们想安排周末上线。"
        case .think: "要赶在周五发布，还是再用两天修复同步问题？客户希望尽早试用，但目前还不知道影响范围。"
        case .prompt: "帮我做一个能搜索和收藏菜谱的网页，手机也要好用。"
        case .screenshot: ""
        }
    }

    var instruction: String {
        switch self {
        case .reply:
            "根据来信或聊天截图，按我补充的立场拟一条自然简短的回复。默认用对方的语言，保留数字和条件。不擅自答应、拒绝、承诺时间或虚构事实。只有来信时给出中性草稿，无法确定发言人时先问清楚。只输出回复正文或必要的澄清问题。"
        case .think:
            "帮我梳理这件事。先用一句话概括真正要解决的问题，区分已知事实和假设。列出最关键的取舍，给一个成本低、能减少不确定性的下一步。缺少关键信息时只问最有价值的一个问题。不要编造背景。"
        case .prompt:
            "把需求整理成可以直接复制给另一个 AI 的提示词。写清目标、输入、必要约束、期望输出和验收标准，保留已有细节。若有参考图，提炼与任务有关的布局、层级、风格或内容，说明哪些要保留、哪些要改变。未知信息用占位符，不虚构要求，不执行任务，只输出提示词。"
        case .screenshot:
            "结合所附图片回答我的问题。没有问题时简要描述画面及关键细节。需要解释原因时区分画面证据和推测。看不清的内容直接指出，避免猜测。"
        }
    }

    var template: KoKAction {
        var action = KoKAction(name: title, instruction: instruction)
        action.guidance = self
        return action
    }
}

/// 只保留本次明确选择的图像。OCR 使用原始像素，网络请求只取重编码后的图，不携带文件地址。
struct ActionReference: Equatable {
    let attachment: ImageAttachment
    let data: Data
    private static let limit = 64 * 1024 * 1024

    init(data: Data) throws {
        guard data.count <= Self.limit, let attachment = ImageEncoder.encode(data: data) else {
            throw ActionProblem("无法读取参考图，请选择 64 MB 以内的图片。")
        }
        self.data = data
        self.attachment = attachment
    }

    init(file: URL) throws {
        guard file.isFileURL,
              let info = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentTypeKey, .isSymbolicLinkKey]),
              info.isRegularFile == true, info.isSymbolicLink != true, info.contentType?.conforms(to: .image) == true,
              let size = info.fileSize, size <= Self.limit else {
            throw ActionProblem("请选择一张 64 MB 以内的本地图片。")
        }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        try self.init(data: handle.read(upToCount: Self.limit + 1) ?? Data())
    }

    /// 同一张图片常带多个格式。首选格式为空或损坏时，继续试其余真实位图。
    static func bitmap(on board: NSPasteboard) -> ActionReference? {
        let types = Set(board.types ?? [])
        for type in ActionImage.bitmapTypes where types.contains(type) {
            if let bytes = board.data(forType: type), !bytes.isEmpty, let ref = try? ActionReference(data: bytes) {
                return ref
            }
        }
        return nil
    }

    static func read(_ board: NSPasteboard) throws -> ActionReference? {
        if let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !urls.isEmpty {
            guard urls.count == 1 else { throw ActionProblem("一次只能使用一张参考图。") }
            return try ActionReference(file: urls[0])
        }
        guard board.types?.contains(where: ActionImage.bitmapTypes.contains) == true else { return nil }
        guard board.pasteboardItems?.count == 1 else { throw ActionProblem("一次只能使用一张参考图。") }
        guard let reference = bitmap(on: board) else { throw ActionProblem("无法读取参考图，请选择 64 MB 以内的图片。") }
        return reference
    }
}
