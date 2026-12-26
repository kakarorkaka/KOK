#!/usr/bin/env bash
#
# 发布一个已经构建好的 KoK DMG：Sparkle 签名 → 合并 appcast → 上传 GitHub Release → 同步到自己的镜像。
#
# 前置：先用 scripts/build-dmg.sh 构建并公证（NOTARY_PROFILE=...）。
#
# 用法：
#   SPARKLE_TOOLS=/path/to/Sparkle/bin \
#   UPDATE_MIRROR_HOST=ubuntu@119.29.76.84 \
#   SSH_IDENTITY_FILE=~/.ssh/kaikou_deploy_ed25519 \
#   ./scripts/publish-update.sh build/release/KoK-5.26.dmg 5.26 64
#
# 可选环境变量：
#   SPARKLE_TOOLS        Sparkle 发布包里的 bin/（含 sign_update），不设则跳过签名
#   UPDATE_MIRROR_HOST   镜像服务器（ssh 目标），不设则只更新仓库里的 appcast
#   UPDATE_MIRROR_DIR    镜像目录，默认 /var/www/kok-updates
#   SSH_IDENTITY_FILE    镜像服务器的私钥（等价于 ssh -i）
#   SKIP_GITHUB=1        不上传 GitHub Release
#
# appcast 的下载地址统一指向自己的镜像（已备案、国内访问稳定）；
# GitHub Release 只作为给人下载的备份入口。
#
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

DMG="${1:?用法: publish-update.sh <dmg 路径> <版本 5.26> <构建号 64>}"
VERSION="${2:?缺少版本号}"
BUILD="${3:?缺少构建号}"
APPCAST="$ROOT/docs/appcast.xml"
MIRROR_DIR="${UPDATE_MIRROR_DIR:-/var/www/kok-updates}"
DOWNLOAD_BASE="https://api.openvoice.top/updates/downloads"

[ -f "$DMG" ] || { echo "!! 找不到 DMG: $DMG"; exit 1; }

echo "==> 校验 DMG"
if codesign --verify --verbose=2 "$DMG" >/dev/null 2>&1; then
  echo "    代码签名 OK"
else
  echo "    !! DMG 未签名（先跑 build-dmg.sh）"
fi
if xcrun stapler validate "$DMG" >/dev/null 2>&1; then
  echo "    公证票据 OK"
else
  echo "    !! 没有公证票据：别人首次打开需要右键「打开」"
fi

SIGNATURE_ATTRS=""
if [ -n "${SPARKLE_TOOLS:-}" ] && [ -x "$SPARKLE_TOOLS/sign_update" ]; then
  echo "==> 生成 Sparkle 签名"
  SIGNATURE_ATTRS="$("$SPARKLE_TOOLS/sign_update" "$DMG" | tr '\n' ' ')"
  echo "    $SIGNATURE_ATTRS"
else
  echo "!! SPARKLE_TOOLS 未设置：不会生成签名，appcast 里这一项将是无效的"
fi

echo "==> 合并 appcast"
python3 "$ROOT/scripts/merge_appcast.py" \
  "$APPCAST" "$VERSION" "$BUILD" "$DOWNLOAD_BASE" "$SIGNATURE_ATTRS"

echo "==> 上传 GitHub Release"
if [ "${SKIP_GITHUB:-0}" = "1" ]; then
  echo "    SKIP_GITHUB=1，跳过"
elif gh release view "v$VERSION" >/dev/null 2>&1; then
  gh release upload "v$VERSION" "$DMG" --clobber && echo "    已替换 v$VERSION 的资产"
else
  echo "    !! Release v$VERSION 不存在：先执行"
  echo "       gh release create v$VERSION \"$DMG\" --title \"KoK $VERSION\" --notes-file docs/release-notes-$VERSION.md"
fi

echo "==> 同步到镜像"
if [ -n "${UPDATE_MIRROR_HOST:-}" ]; then
  SSH_OPTS=()
  if [ -n "${SSH_IDENTITY_FILE:-}" ]; then SSH_OPTS=(-i "$SSH_IDENTITY_FILE"); fi
  scp "${SSH_OPTS[@]}" "$DMG" "$UPDATE_MIRROR_HOST:/tmp/KoK-$VERSION.dmg" >/dev/null
  scp "${SSH_OPTS[@]}" "$APPCAST" "$UPDATE_MIRROR_HOST:/tmp/appcast.xml" >/dev/null
  ssh "${SSH_OPTS[@]}" "$UPDATE_MIRROR_HOST" "sudo mv /tmp/KoK-$VERSION.dmg $MIRROR_DIR/downloads/ && sudo mv /tmp/appcast.xml $MIRROR_DIR/appcast.xml && sudo chmod 644 $MIRROR_DIR/appcast.xml $MIRROR_DIR/downloads/KoK-$VERSION.dmg && ls -l $MIRROR_DIR/downloads/KoK-$VERSION.dmg"
  echo "    已同步到 $UPDATE_MIRROR_HOST:$MIRROR_DIR"
else
  echo "    UPDATE_MIRROR_HOST 未设置：只改了仓库里的 appcast，记得手动同步镜像"
fi

echo "==> 自检"
echo "    appcast: https://api.openvoice.top/updates/appcast.xml"
echo "    下载:    $DOWNLOAD_BASE/KoK-$VERSION.dmg"
echo "    确认:    curl -sI $DOWNLOAD_BASE/KoK-$VERSION.dmg | head -3"
echo "==> 完成"
