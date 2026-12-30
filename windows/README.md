# KoK for Windows（6.0.0 Preview 2）

这是 KoK 的独立 Windows 客户端：**.NET 8 + WPF**。macOS 的 SwiftUI / AppKit 不被搬到
Windows；两端共享核心契约——内置服务、服务商/模型结构、提示词变量、OpenAI 兼容 / Gemini /
DeepL 请求与 SSE 解析、错误分类、结果历史字段——而不是共享视图代码。

## 当前可用

- **KoK Actions**：在「设置 → 动作 → 打开示例」试用，打开不会读取选区或发送请求。内置 5 个动作、14 个模板，支持自建、置顶、最近使用、搜索、方向键和回车执行，也可把临时要求另存为动作。
  - 托盘或自定义菜单快捷键打开后，点选动作才把原文和要求发给当前提问服务，可能消耗额度。**独立动作快捷键会立即发送核实过的选区**。默认不绑定；点击快捷键框后按组合键或手动填写。
  - 支持输入、粘贴或口述原文和要求；语音只生成草稿。译文、听写历史、截图 OCR 原文也可带入。以上来源不能替换原处。
  - 流式预览可停止，限时 90 秒；完整结果可复制或继续处理，继续处理后不能写回。要求服务支持 SSE 并正常结束；异常中断不重发。动作不读聊天历史，不自动保存处理的原文或结果。
  - 可导入 [官网动作包](../website/assets/kok-starter-v1.json) 或 macOS 导出的 JSON。导入后先停用且不带快捷键；核对要求后再开启。导出含名称和要求，不含快捷键和使用记录。
- **`Ctrl+2` 翻译选中文字**：通过 Windows UI Automation 读取选区，无法核实时可手动输入或粘贴并翻译。译文可复制、重译、追问或交给动作，切换方向不立即重发。
- **`Ctrl+3` 提问**：打开文字对话；有选区时自动带上选中内容作为上下文。
  流式回答，可停止、新对话。会保留最近 20 条消息作为上下文。
- **语音输入 / 语音提问**（Windows 原生）：
  - `Ctrl+Shift+2`：按一次开始，再按一次结束并**插入当前光标**；最长 60 秒，Esc 取消。
  - `Ctrl+Shift+3`：按一次开始，再按一次结束并发送；可在「设置 → 语音与听写」关闭自动发送，先核对文字。听写历史须主动开启，最多 100 条，与翻译记录分别搜索、删除和清空。
  - 新安装默认使用 **混元 ASR 3.0（KoK 内置）**：无需填凭证，用安装 UUID 向
    `api.openvoice.top/v1/asr/hy/sign` 换短时签名 URL，再由本机直连腾讯云实时
    WebSocket；支持个人热词和内置技术词。个人热词会发给腾讯云，内置模式还经过 KoK 签名服务；请勿填敏感信息。
  - 可在「设置 ▸ 语音与听写 ▸ 语音识别引擎」切回 Windows 自带的桌面语音识别
    （`System.Speech`，需要语音识别语言包），或填自己的腾讯云 AppID / SecretID /
    SecretKey。混元模式只需要麦克风，不需要 Windows 语音识别语言包。底部 HUD 显示实时转写。
  - 结束的语音文字如果无法插入目标窗口，会放进提问输入框，不丢内容。
- **截图**（默认 `Alt+C`）：
  - 冻结整个虚拟屏幕并拖选区域；可标注**矩形 / 椭圆 / 箭头 / 画笔 / 马赛克 / 文字**，
    支持撤销 / 重做、颜色和线宽；文字直接在选区输入，Enter 确认、Shift+Enter 换行、Esc 取消编辑。确认后复制到剪贴板，或保存 PNG。
  - **翻译整页**：用 Windows 自带的 `Windows.Media.Ocr` 在本机识别文字，
    按段落拆分后调用所选翻译引擎；结果窗口分别显示原文和译文，可复制、重试。
  - **长截图**：在截图上点「长截图」后向下滚动页面，KoK 自动检测重叠并拼接；
    `Enter` 完成、`Esc` 取消。完成后可预览、复制或保存 PNG。
  - 截图选区和长截图只读取屏幕像素；不会上传截图本身。OCR 得到的文字才会发给你选择的
    翻译/提问服务商。
- **服务商**：开箱即用的「KoK 内置」服务，以及自定义 OpenAI 兼容 / Gemini / DeepL；
  支持预设、模型列表、编辑/删除、默认翻译/提问引擎。
- **设置**：翻译/提问提示词、五个可配置全局快捷键、语音识别引擎/语言/腾讯云凭证、开机自启。
- **托盘**、单实例、最近 100 条翻译历史、剪贴板恢复、错误提示。
- 启动失败与网络错误会写到 `%LOCALAPPDATA%\KoK\logs\koke.log`；**不会记录选中的正文、
  语音文字或 API Key**。

默认快捷键一览：

| 动作 | 默认快捷键 |
|---|---|
| 翻译选中文字 | `Ctrl+2` |
| 打开提问（可带选区） | `Ctrl+3` |
| 语音输入（切换开始 / 结束并插入） | `Ctrl+Shift+2` |
| 语音提问（切换开始 / 结束并发送） | `Ctrl+Shift+3` |
| 截图 / 长截图 / 图片文字翻译 | `Alt+C` |

## 与 macOS 版的差异 / 暂不包含

- 听写仍直接插入识别文字，未实现 macOS 的 AI 整理力度和术语校验。需要先确认时可用动作面板口述。
- 语音可选择混元 ASR 3.0（KoK 内置，免配置）或系统识别；自备腾讯云凭证的路径也保留。
  系统识别依赖 Windows 安装的桌面语音识别语言包；混元 ASR 的录音会发送到腾讯云。
- 截图**不作为图片上下文**送给提问（没有「作为上下文」动作）；目前只有标注 / 复制 / 保存、
  OCR 翻译和长截图。
- 长截图只处理**向下滚动**的垂直拼接；没有向上滚动 / 横向长图。滚动太快导致两帧没有
  重叠时会等待下一帧，不会强行猜测。受内存保护限制，高度有上限（单张最多 18000 px，
  总像素约 3200 万）。
- 不支持 UI Automation 单选区的应用需要手动粘贴；写回只支持符合下述条件的经典 Win32 Edit 控件。
- 对话不持久化、没有生图、没有安装器 / 代码签名 / 自动更新。
- 多显示器按 Windows 虚拟屏幕取一整块画面；混合不同缩放 DPI 的多屏布局未作为稳定承诺。

## 获取与运行

前往 [Windows 预览版发布列表](https://github.com/kakarorkaka/KOK/releases?q=windows)，选择对应版本，在 Assets 中下载 `KoK-Windows-x64.zip`，不要下载源码压缩包。
Windows CI 每次构建也会产出 **`KoK-Windows-x64`** artifact（即
`windows-dist/KoK-Windows-x64.zip`）。下载、解压后运行 `KoK.exe` 即可。构建是
**win-x64 自包含**，目标机器不需要安装 .NET。

需要 **Windows 10 2004（build 19041）+ x64**（Windows OCR 的 Windows SDK 目标）。
预览构建未签名，SmartScreen 可能提示未知发布者，请先核对来源和 SHA-256。

数据位置（当前用户）：

| 内容 | 路径 |
|---|---|
| 设置、服务商、API Key | `%LOCALAPPDATA%\KoK\settings.json` |
| 最近翻译记录 | `%LOCALAPPDATA%\KoK\results.json` |
| 听写记录（默认关闭） | `%LOCALAPPDATA%\KoK\dictations.json` |
| 动作、快捷键和最近使用顺序 | `%LOCALAPPDATA%\KoK\actions.json` |
| 诊断日志 | `%LOCALAPPDATA%\KoK\logs\koke.log` |

API Key 和 macOS 端的 `UserDefaults` 一样以本机明文保存；请只在可信账户里使用。

## 构建与测试

```powershell
# 需要 .NET SDK 8+
dotnet restore windows/KoK.Windows.sln
dotnet test  windows/tests/KoK.Windows.Core.Tests/KoK.Windows.Core.Tests.csproj -c Release
dotnet build windows/src/KoK.Windows/KoK.Windows.csproj -c Release

# 自包含发布（CI 使用同样命令）
dotnet publish windows/src/KoK.Windows/KoK.Windows.csproj -c Release -r win-x64 `
  --self-contained true -p:DebugType=None -p:DebugSymbols=false `
  -o windows-dist/KoK-win-x64

# 窗口 smoke test（不写真实配置、不注册全局热键）
windows\src\KoK.Windows\bin\Release\net8.0-windows10.0.19041.0\KoK.exe --smoke-test
```

macOS 开发机也能用 .NET 8 SDK 编译这两个工程（`EnableWindowsTargeting`），但真正运行、
剪贴板和截图 smoke 由 `.github/workflows/windows-ci.yml` 的
`windows-latest` runner 完成。跨平台搬运的核心逻辑在 `KoK.Windows.Core`，单元测试也在
macOS 和 Windows 两边跑。Windows CI 的 smoke 会检查：所有 WPF 窗口（含图片预览和语音
HUD）能创建、剪贴板能往返恢复、GDI 截屏覆盖层能打开、长截图匹配算法能识别合成的 37 px
滚动，以及（runner 有 OCR 语言包时）Windows OCR 能读出生成图片里的文字。

## 热键与安全边界

- 全局热键用 Win32 `RegisterHotKey`；默认 `Ctrl+2` / `Ctrl+3` / `Ctrl+Shift+2` /
  `Ctrl+Shift+3` / `Alt+C`。注册失败不会静默：托盘会提示并在设置里保留可改的入口。
  语音和长截图期间会临时注册 `Esc`（长截图另注册 `Enter`），结束后注销。
- 选区读取不模拟复制，拒绝密码框、KoK 自身、多选区和超过 20,000 个 UTF-16 单元的选区。
- 替换原处：须主动点击，动作还须开启允许替换。只向原生 Edit 控件发送 `EM_REPLACESEL`，复核窗口、进程、焦点、选区、全文及容量，不使用剪贴板。浏览器、RichEdit、现代记事本等只提供手动复制。若提示无法确认，请先核对目标窗口再决定是否粘贴。
- 语音麦克风只在语音会话期间使用，音频不落盘；截图和 OCR 不上传图片。
  **选混元 ASR 时录音会直接发到腾讯云**（KoK 内置模式只向 `api.openvoice.top`
  换签名 URL，音频不经过该中转）；系统识别则录音不出设备。被识别出的文字才会发送给
  已配置的翻译引擎。

## 发布前 Windows 实机复核

1. 在无敏感内容的测试桌面运行 `KoK.exe --smoke-test` 并核对退出码 0。它会临时操作剪贴板和捕获屏幕，不覆盖正式设置。
2. 验证示例、导入后的停用状态、快捷键冲突与录制隔离；确认停止、断网或达到输出上限后不能写回。
3. 用经典 Edit 验证替换和撤销，变更选区、编辑全文、切换到其他应用后确认拒绝；密码框和不支持的控件不得自动发出文字。
4. 实测麦克风、Esc 取消、听写保留开关、OCR 及译文转动作，并核对动作口述不会进入听写记录。

## 不包含 / 后续

截图标注 / 长截图 / OCR 翻译是 Windows 原生第二批实现（GDI 虚拟屏冻结、WinForms 标注层、
本机像素重叠匹配、Windows.Media.Ocr）。语音默认是混元 ASR 3.0 实时 WebSocket，
也可切回系统桌面识别。
若需要 macOS 的 AI 语音整理、截图作为上下文、完整标注编辑体验，仍需后续实现。
详见仓库的 `docs/windows-port.md`。
