# KoK 静态站

## 在仓库根目录预览

```sh
python3 scripts/release_info.py
python3 scripts/check-public-pages.py
python3 scripts/build-landing.py --check
python3 -m http.server 8000 --directory website --bind 127.0.0.1
```

打开 <http://127.0.0.1:8000/>。用 Tab 聚焦首屏示例，方向键切换「划词回复」「指图提问」和「语音听写」。检查窄屏、桌面、深浅外观、减少动态效果、动作包下载、问答展开及视频播放和暂停。

## 内容和版本

- 首页介绍 Mac 和 Windows 的 7.1 正式版，视频沿用 7.0 的 Mac 演示。基础操作为语音输入与指令、划词翻译、选中提问。截图作为提问材料，优先展示微信、QQ 或系统工具复制一张截图后直接提问的用法。首屏是固定示例，不调用麦克风、剪贴板或 AI 服务。页面只用 HTML 和 CSS，兼容禁用脚本的 CSP，不加载第三方字体或分析服务。
- [下载区](index.html#download)与[专题页](landing/README.md)的 Mac 下载地址来自[正式版更新源](../docs/appcast.xml)。按[发布手册](../docs/release.md)发布后运行 `python3 scripts/release_info.py --write` 同步，并核对首屏、问答和下载区的版本说明。Windows 使用同一 GitHub Release 中的 x64 安装包和 ZIP，更新时核对标签、大小、系统要求及 scripts/check-public-pages.py 中的 Windows 版本号。
- `assets/kok-70.css` 控制布局和首屏示例，`dawn-60*.webp`、`ridge.webp` 为原有山景插画。`assets/kok-starter-v1.json` 含 6 个可导入的动作，默认停用、不占快捷键。保留旧的 `demo.mp4` 供其他文档引用。

## 重新生成 7.0 演示

使用有 Xcode 26、苹方字体、Python 3、Pillow 和 FFmpeg（libx264）的 Mac。在仓库根目录运行两个合成数据测试，再把 SwiftUI 画面与示例文档、指针和字幕合成为三段 8 秒、1280 × 800 的无声分步演示。脚本还会更新对应的 WebP 封面和社交预览图 `share-70.jpg`。整个流程无需录屏。

```sh
mkdir -p build/showcase
TEST_RUNNER_KOK_PREVIEW_DIR="$PWD/build/showcase" xcodebuild -scheme KoK -project KoK.xcodeproj \
  -configuration Debug -destination platform=macOS -derivedDataPath build/dd \
  CODE_SIGNING_ALLOWED=NO \
  -only-testing:KoKTests/DesignContrastTests/testFlowPreviewsWithSyntheticContent \
  -only-testing:KoKTests/DesignContrastTests/testActionSurfacesWithSyntheticText test
python3 -m pip install Pillow
python3 website/render-70.py build/showcase
python3 scripts/check-public-pages.py
```

如需指定 FFmpeg，可追加 `--ffmpeg /path/to/ffmpeg`。渲染仅使用上述两个测试生成的指定文件。发布前逐段检查字幕、动作编辑框位置和示例信息，避免引入真实用户文档、账号或设置页。

## 静态部署

仅上传 `index.html`、`assets/` 和需要保留的 `landing/<id>.html` 成品。保留相对路径，跳过维护文档、渲染脚本、模板、配置和测试数据。服务器需要为 MP4 支持字节分段请求，并以 `video/mp4`、`image/webp` 和 `image/jpeg` 提供对应媒体。若更新同名素材，发布时一并刷新缓存。

切换前保留上一份站点。先在临时目录确认本地引用、下载链接和 GitHub 备用入口。切换后检查首页、视频、安装包大小和专题页回链，有问题先还原上一份站点。官网和更新源应独立部署。
