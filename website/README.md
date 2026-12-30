# KoK 静态站

在仓库根目录预览：

```sh
python3 scripts/release_info.py
python3 scripts/check-public-pages.py
python3 scripts/build-landing.py --check
python3 -m http.server 8000 --directory website --bind 127.0.0.1
```

打开 <http://127.0.0.1:8000/>。检查小屏和桌面、深浅外观、键盘焦点顺序、方向键切换四种动作、动作包下载、问答展开及视频播放和暂停。原生播放器不自动播放。线上 CSP 禁止脚本；首页仅用 HTML 与 CSS，不依赖第三方字体或分析服务。

## 页面内容

- 首页、仓库首页与入门指南共用[已发布版本信息](../docs/appcast.xml)。不要把开发版版本号当成稳定下载，详见[发布手册](../docs/release.md)。
- 首屏项目消息为固定情境示意，不请求 AI 服务或麦克风。`assets/actions-60.css` 控制四个模式，`assets/dawn-60*.webp` 是原创山景，`assets/actions-share-60.jpg` 用于社交预览。`assets/editor-60-*.webp` 使用应用的合成示例数据渲染。`assets/kok-starter-v1.json` 是 6 个可导入动作，保留停用、无快捷键的默认值。
- 视频 `assets/demo.mp4` 为 1280 × 800、12 秒、静音。示例不使用真实用户文档或账号内容。
- 首页的 Mac 按钮与[专题页](landing/README.md)下载入口直链正式版 DMG。Mac 发布后运行 `python3 scripts/release_info.py --write` 同步。首页 Windows 预览版按钮独立直链已发布的 GitHub Release x64 ZIP，更新时手动核对标签、大小和系统要求，再运行上述三项检查。

## 重新生成演示

在配备 Xcode 26、Retina 显示器和 FFmpeg（libx264）的 Mac 上，从仓库根目录运行。测试使用本地响应替身，输出的图片来自实际 SwiftUI 视图。脚本根据这些画面制作静音分步演示，不是屏幕录像。先检查临时目录里的成品，再同步到网站。

```sh
mkdir -p build/showcase
TEST_RUNNER_KOK_PREVIEW_DIR="$PWD/build/showcase" xcodebuild -scheme KoK -project KoK.xcodeproj \
  -configuration Debug -destination platform=macOS -derivedDataPath build/dd \
  CODE_SIGNING_ALLOWED=NO -only-testing:KoKTests/ProductDemoTests test
swift scripts/render-demo.swift build/showcase
ffmpeg -y -f concat -safe 1 -i build/showcase/demo.ffconcat -vf 'fps=24,format=yuv420p' \
  -c:v libx264 -crf 16 -preset fast -movflags +faststart -t 12 -an build/showcase/demo.mp4
cp build/showcase/{translation.png,ask.png,demo.mp4} website/assets/
python3 scripts/check-public-pages.py
```

## 静态部署

仅上传 `index.html`、`assets/` 和需要保留的 `landing/<id>.html` 成品。保留相对路径，不同步维护文档、模板、配置和源数据。让服务器以 `video/mp4` 和 `image/png` 提供媒体，视频支持字节分段请求。若更新同名素材，发布时一并刷新缓存。

切换前保留上一份站点。在临时目录确认本地引用检查、下载链接、GitHub 备用入口与默认版本一致后再切换。切换后检查首页、视频可播放、安装包大小和专题页回链；有问题先还原上一份站点。官网与更新源独立部署，不用网站部署覆盖更新源。
