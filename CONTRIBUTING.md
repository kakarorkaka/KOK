# 参与 KoK

使用 macOS 15.7+ 与 Xcode 26。首次构建需要联网获取 SwiftPM 依赖。

```sh
git clone https://github.com/kakarorkaka/KOK.git
cd KOK
open KoK.xcodeproj
```

选择 KoK → My Mac，使用 Debug 运行。如需签名，选择本机开发团队，不要提交个人签名配置。先退出已安装的 KoK，避免两个进程争用全局快捷键。

## 本地验证

在仓库根目录按改动范围执行：

```sh
xcodebuild -project KoK.xcodeproj -scheme KoK -configuration Debug -destination 'platform=macOS' -derivedDataPath build/ci CODE_SIGNING_ALLOWED=NO test
node --test server/server.test.mjs
python3 scripts/check-public-pages.py
python3 scripts/build-landing.py --check
python3 scripts/release_info.py
python3 -m http.server 8000 --bind 127.0.0.1 --directory website
```

服务端测试使用 Node.js 22 和本地模拟服务。最后一条命令用于预览官网，访问 http://127.0.0.1:8000 ，按 Ctrl+C 停止。

## 界面与语音回归

CI 的 macOS 测试会上传 `panels-*` 预览，保留 7 天。检查浅色和深色下的 360、408、480 pt 翻译卡片，尤其是只读来源、可编辑来源和追问。截图使用固定示例，不能用真实工作内容替代。语音延迟、首字与中英混排的实机检查见[语音质量](docs/voice-quality.md)。

## 提交改动

从 main 创建分支。一个 PR 解决一个问题，说明如何复现、改前改后行为和验证结果。界面改动附上脱敏截图；影响选区时请在可编辑和只读应用各试一次。行为变化同时更新使用指南和相应测试。不要提交个人密钥、录音或真实对话。

[代码导览](docs/architecture.md) · [安全问题](SECURITY.md) · [维护者发布指南](docs/release.md) · [官网预览与部署](website/README.md)
