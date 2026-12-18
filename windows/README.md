# KoK for Windows（Preview / MVP）

这是 KoK 的独立 Windows 客户端：**.NET 8 + WPF**。macOS 的 SwiftUI / AppKit 不被搬到
Windows；两端共享核心契约——内置服务、服务商/模型结构、提示词变量、OpenAI 兼容 / Gemini /
DeepL 请求与 SSE 解析、错误分类、结果历史字段——而不是共享视图代码。

## 当前可用

- **`Ctrl+2` 翻译选中文字**：模拟 `Ctrl+C` 读取前台窗口的选区（读取后恢复原剪贴板），
  显示流式译文；可复制、替换回原处、重译，并写入最近翻译记录。
- **`Ctrl+3` 提问**：打开文字对话；有选区时自动带上选中内容作为上下文。
  流式回答，可停止、新对话。会保留最近 20 条消息作为上下文。
- **服务商**：开箱即用的「KoK 内置」服务，以及自定义 OpenAI 兼容 / Gemini / DeepL；
  支持预设、模型列表、编辑/删除、默认翻译/提问引擎。
- **设置**：翻译/提问提示词、快捷键（默认 `Ctrl+2` / `Ctrl+3`）、开机自启。
- **托盘**、单实例、最近 100 条翻译历史、剪贴板恢复、错误提示。
- 启动失败与网络错误会写到 `%LOCALAPPDATA%\KoK\logs\koke.log`；**不会记录选中的正文或 API Key**。

## Windows MVP 暂不包含

以下能力仍只在 macOS 版里，Windows 首版不假装支持：

- 语音输入 / 语音提问 / 语音整理
- 截图标注、长截图、截图 OCR 翻译、作为上下文截图
- 生图、对话持久化
- UI Automation 选区读取（目前只走模拟 `Ctrl+C`；终端窗口会主动跳过，避免 `Ctrl+C`
  给正在运行的命令发送中断信号）
- 代码签名、自动更新、安装器

## 获取与运行

可以直接下载
[KoK 5.20 Windows Preview (MVP)](https://github.com/kakarorkaka/KOK/releases/tag/v5.20.0-windows-preview.1)；
Windows CI 每次构建也会产出 **`KoK-Windows-x64`** artifact（即
`windows-dist/KoK-Windows-x64.zip`）。下载、解压后运行 `KoK.exe` 即可。构建是
**win-x64 自包含**，目标机器不需要安装 .NET。

需要 **Windows 10 1809+ x64**。首版是未签名构建，SmartScreen 可能提示未知发布者：
「更多信息」→「仍要运行」。

数据位置（当前用户）：

| 内容 | 路径 |
|---|---|
| 设置、服务商、API Key | `%LOCALAPPDATA%\KoK\settings.json` |
| 最近翻译记录 | `%LOCALAPPDATA%\KoK\results.json` |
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
windows\src\KoK.Windows\bin\Release\net8.0-windows\KoK.exe --smoke-test
```

macOS 开发机也能用 .NET 8 SDK 编译这两个工程（`EnableWindowsTargeting`），但真正运行、
剪贴板 / 热键和窗口 smoke test 由 `.github/workflows/windows-ci.yml` 的
`windows-latest` runner 完成。跨平台搬运的核心逻辑在 `KoK.Windows.Core`，单元测试也在
macOS 和 Windows 两边跑。

## 热键与安全边界

- 全局热键用 Win32 `RegisterHotKey`；默认 `Ctrl+2` / `Ctrl+3`。注册失败不会静默：
  托盘会提示并在设置里保留可改的入口。
- 选区读取模拟 `Ctrl+C`，只有在剪贴板序号确实变化时才接受内容；读取后恢复原剪贴板。
  终端类窗口不模拟 `Ctrl+C`（避免中断命令），需用其他可复制的窗口。
- 替换原处：先保存剪贴板，写入译文并激活来源窗口，模拟 `Ctrl+V`，随后在剪贴板未被别人
  改动时恢复。找不到来源窗口或激活失败时，改为把译文复制到剪贴板并明确提示。

## 不包含 / 后续

Windows MVP 先把「选中 → 翻译 → 替换」和「提问」链路做稳。语音、截图是第二批工作，
需要 Windows 原生实现（Windows.Media.SpeechRecognition / WASAPI 与
Windows.Graphics.Capture / 区域选择浮层），不在本次 Windows Preview 的稳定承诺内。
详见仓库的 `docs/windows-port.md`。
