# KoK 5.5

## 这一版修了什么

修复 **Developer ID 发布包的语音权限**：

- 5.4 的 DMG 使用 Hardened Runtime 签名，但缺少 `com.apple.security.device.audio-input`
  和 `com.apple.security.personal-information.speech-recognition` 两个 entitlement。
- 结果：系统设置里可能显示 KoK 已授权，App 仍被 macOS 拒绝麦克风，报「没有麦克风权限」。
- 5.5 的发布脚本和 Xcode 工程都补上了这两个 entitlement，并在签名后校验。

同时处理了升级时的权限匹配问题：5.4 之前系统里的麦克风授权可能属于旧的
Apple Development 开发签名；换到 Developer ID 签名后需要重新授权一次。

## 升级

1. 退出 KoK。
2. 用 5.5 替换 `/Applications/KoK.app`。
3. 首次语音前，若系统设置里还留着旧的 KoK 权限项：
   - 到「系统设置 ▸ 隐私与安全性 ▸ 麦克风 / 语音识别」把它关掉再打开；
   - 或把 KoK 从列表移除，然后回到 KoK 重新触发一次语音。
4. 按住 `⌘3` 说话，系统会重新弹出麦克风（和语音识别）授权提示，点「允许」。

需要 **macOS 15.7 及以上**。

## 其它

- 功能与 v5.4 相同（失败路径保护、首次引导、语音主链路、截图独立等）。
- 当前包使用 Developer ID 签名，尚未公证；首次打开若被 Gatekeeper 拦下，
  右键 `KoK.app` →「打开」。
