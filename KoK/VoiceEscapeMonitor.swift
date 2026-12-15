//
//  VoiceEscapeMonitor.swift
//  KoK
//
//  按住说话期间监听全局 Esc。
//
//  录音时面板刻意不抢焦点、不成为 key window（否则模拟 ⌘C 抓不到原 App 的选中内容），
//  PanelController 的本地 keyDown 监听收不到按键——Esc 会落到原来的 App 上。
//  所以语音进行期间临时装一个全局 keyDown 监听，专收 Esc。
//

import AppKit

@MainActor
final class VoiceEscapeMonitor {
    /// Esc 的虚拟键码
    static let escapeKeyCode: UInt16 = 53

    private let install: (@escaping (NSEvent) -> Void) -> Any?
    private let remove: (Any) -> Void
    private var token: Any?
    private var handler: (() -> Void)?

    /// 现在是不是装着监听
    var isMonitoring: Bool { token != nil }

    /// 默认装真正的全局 keyDown 监听；单元测试注入假的，避免真的装系统监听。
    init(
        install: @escaping (@escaping (NSEvent) -> Void) -> Any? = { handler in
            NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { event in
                handler(event)
            }
        },
        remove: @escaping (Any) -> Void = { NSEvent.removeMonitor($0) }
    ) {
        self.install = install
        self.remove = remove
    }

    /// 开始监听 Esc。重复调用会先卸掉旧的。
    func start(onEscape: @escaping () -> Void) {
        stop()
        handler = onEscape
        token = install { [weak self] event in
            guard let self else { return }
            // 全局监听的 handler 不保证在主线程
            if Thread.isMainThread {
                self.handle(event)
            } else {
                DispatchQueue.main.async { [weak self] in self?.handle(event) }
            }
        }
    }

    /// 卸载监听
    func stop() {
        if let token { remove(token) }
        token = nil
        handler = nil
    }

    /// 处理一个按键：只认 Esc，命中后回调一次并自动停止监听
    func handle(_ event: NSEvent) {
        guard event.keyCode == Self.escapeKeyCode else { return }
        let callback = handler
        stop()
        callback?()
    }
}
