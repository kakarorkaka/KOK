# KoK 标识更新：录音红 → 原生石墨（2026-12-24）

> 用户反馈：旧的红橙渐变 K 标识不够高级。
> 本次保留 K 的轮廓和录音点负形，只换品牌色；与方案 A 的交互石墨保持同一族。

## 1. 结论

App 图标、设置侧栏和首次引导里的 K 标识，从 **红橙渐变底 + 白色 K** 改为 **原生石墨底 + 白色 K**。K 的轮廓、圆角、切割和负形录音点都不变；品牌不再使用红色，红色只作为语音 / 录制 / 错误的原始信号。

![KoK 标识旧与新](assets/2026-12-24-logo/before-after.png)

## 2. 品牌 token

| Token | 值 | 用途 |
|---|---|---|
| `KOKColor.brandStart` | `#5A5D64` | 图标左上高光 |
| `KOKColor.brandMid` | `#2A2C31` | 过渡中间色（45%） |
| `KOKColor.brandEnd` | `#0D0E10` | 右下深底 |
| `KOKColor.brandShadow` | 黑色 32% | 标识投影 |

- App 图标在石墨底上加了约 12% 的细高光边，深色桌面和 Dock 里仍能看清轮廓。
- 界面内的 `KOKBrandMark` 使用同一组三色渐变和细边；白色 K 仍来自 `KOKMark.imageset`。
- 保留负形圆点，不额外加红色或其它强调色。

## 3. 资产

- `KoK/Assets.xcassets/AppIcon.appiconset` 的 10 个尺寸全部用 1024 母版重新生成；外轮廓沿用旧图标的 alpha 形状，K 沿用同一 `KOKMark` 轮廓。
- `windows/src/KoK.Windows/Resources/kok.ico` 同步更新为 16 / 32 / 48 / 256 四档。Windows 端的界面强调色这次没动，只同步了品牌图标。
- 历史文档里的旧红色图标保留为记录；本文档和 [方案 A 落地](2026-12-24-theme-a.md) 描述当前状态。

## 4. 实际画面

![设置窗口 · 浅色 · 新标识](assets/2026-12-24-theme-a/actual-light.png)
![设置窗口 · 深色 · 新标识](assets/2026-12-24-theme-a/actual-dark.png)

> 截图仍是真实设置窗口，窗口后放了一张合成壁纸以观察玻璃；标题栏保持原生。

## 5. 验证

- Debug / Release 构建通过；单元测试 197 个执行、2 个联网跳过、0 失败。
- 重新生成了全部 macOS 图标尺寸并检查了 128 / 64 / 32 / 16px 的可读性。
- 已替换本机 `/Applications/KoK.app`；替换前的版本已备份到废纸篓。

## 6. 没改的事

- K 的轮廓、切角与负形圆点不变，App 名称和菜单栏图标不变。
- 录音红 `#FF3B30 / #FF453A`、错误 / 危险色和截图标注色不变。
- 方案 A 的界面交互强调色仍是石墨 `#1F1F21 / #E6E6EA`。
