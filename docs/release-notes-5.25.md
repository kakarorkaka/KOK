# KoK 5.25 (64)

5.24 接入了 Sparkle 自动更新，但 KoK 是菜单栏 App：后台检查到新版本时，
Sparkle 的默认行为会在后台弹窗，用户很可能完全看不到。这一版把它改成温和提醒。

## 更新提醒

- 后台自动检查发现新版本时不再直接弹窗，而是：
  状态栏弹一条轻提示，菜单项从「检查更新…」变成「安装更新 x.y…」；
  用户点开菜单再点这一项，才把更新窗口拿到前台。
- 用户主动点「检查更新…」时行为不变，仍然立即弹窗。
- 自动检查开关仍在「设置 ▸ 通用 ▸ 更新」。

## 公证

- 5.25 的 DMG 已通过 Apple 公证并 staple（`spctl` 判定 `Notarized Developer ID`），
  下载后直接双击即可打开，不再需要右键「打开」。
- 5.24 及更早的 DMG 仍是未公证版本。

## 验证

- macOS 单元测试 247 项通过（2 项 live relay 跳过）。
- 本机安装 5.25 (64)，`spctl --assess` 结果为 `accepted / Notarized Developer ID`。
- 线上 DMG 与本地构建哈希一致，Sparkle 签名与 appcast 一致（`sign_update --verify` 通过）。
