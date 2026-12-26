# KoK 5.26 (65)

## 更新源迁到自己的域名

- 自动更新的 **appcast 地址**从 GitHub raw 迁到 `https://api.openvoice.top/updates/appcast.xml`，
  **DMG 下载地址**从 GitHub Releases 迁到 `https://api.openvoice.top/updates/downloads/`。
  国内访问 GitHub 时好时坏，一旦拉不到 appcast，自动更新会静默失败；现在整条更新链路都在自己的域名上。
- 5.24 / 5.25 的下载地址已经在 appcast 里改成镜像，**已安装的用户不用等这个版本**就会从镜像下载。
- 服务端：`/var/www/kok-updates` 静态目录 + Nginx 两个 location（appcast 用 `application/xml`，
  DMG 支持 Range / HEAD）。
- 新增 `scripts/publish-update.sh`：签名 → 合并 appcast → 上传 GitHub Release → 同步镜像，一条命令发版。

## 关于

- 「设置 ▸ 通用」新增「关于」分组：版本、ICP 备案号（配置后显示）、官网入口。

## 验证

- macOS 单元测试 247 项通过（2 项 live relay 跳过）。
- 本机安装 5.26 (65)，`spctl` 判定 `Notarized Developer ID`。
- 镜像实测：appcast `200 application/xml`，DMG `200` 且 `Range` 返回 `206`，
  线上文件与本地构建哈希一致，Sparkle 签名与公证票据均有效。
