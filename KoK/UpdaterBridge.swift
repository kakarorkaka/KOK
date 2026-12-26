//
//  UpdaterBridge.swift
//  KoK
//
//  更新检查的桥：设置页和状态栏菜单都通过它发起「检查更新」。
//
//  真正的更新器是 Sparkle，只在 KoKApp.swift 里引用（测试 target 不链接 Sparkle）。
//  这里刻意不 import Sparkle，只发通知，避免把依赖带进测试 target。
//

import Foundation

enum UpdaterBridge {
    /// 请求立即检查一次更新。
    static let checkRequested = Notification.Name("kok.updater.checkRequested")
    /// 「自动检查更新」开关变化。
    static let automaticChecksChanged = Notification.Name("kok.updater.automaticChecksChanged")

    static let automaticChecksKey = "kok_updater_automatic_checks"

    /// 默认开启自动检查：用户不该为了拿到安全更新而先去设置里翻开关。
    static var automaticChecksEnabled: Bool {
        get { UserDefaults.standard.object(forKey: automaticChecksKey) as? Bool ?? true }
        set {
            UserDefaults.standard.set(newValue, forKey: automaticChecksKey)
            NotificationCenter.default.post(name: automaticChecksChanged, object: nil)
        }
    }

    static func requestCheck() {
        NotificationCenter.default.post(name: checkRequested, object: nil)
    }
}
