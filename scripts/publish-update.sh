#!/usr/bin/env bash
# 默认只预检。显式 --publish 才向已创建的 GitHub Release 和更新镜像上传。
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

DMG="${1:?用法: scripts/publish-update.sh <DMG> <版本> <构建号> [--publish]}"
VERSION="${2:?缺少版本号}"
BUILD="${3:?缺少构建号}"
MODE="${4:---check}"
[[ $# -le 4 && ( "$MODE" == --check || "$MODE" == --publish ) ]] || exit 2
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?$ && "$BUILD" =~ ^[1-9][0-9]*$ ]] || exit 2
[[ -f "$DMG" && "${DMG##*/}" == "KoK-$VERSION.dmg" ]] || { echo 'DMG 文件名与版本不一致'; exit 1; }
test -x "${SPARKLE_TOOLS:?请指定 Sparkle bin 目录}/sign_update"
APPCAST="$ROOT/docs/appcast.xml"
DOWNLOAD_BASE="https://api.openvoice.top/updates/downloads"
python3 scripts/release_info.py
python3 scripts/check-public-pages.py
python3 scripts/build-landing.py --check
codesign --verify --strict --verbose=2 "$DMG"
xcrun stapler validate "$DMG"

# 从最终 DMG 检查版本、架构与嵌套签名，不能只检查可能已经过时的编译目录。
mkdir -p "$ROOT/build"
TMP="$(mktemp -d "$ROOT/build/kok-publish.XXXXXXXX")"
MOUNT="$TMP/mount"
mkdir "$MOUNT"
mounted=0
cleanup() {
  if [[ "$mounted" == 1 ]]; then hdiutil detach "$MOUNT" || return; fi
  [[ "$TMP" == "$ROOT"/build/kok-publish.???????? ]] && rm -rf "$TMP"
}
trap cleanup EXIT
hdiutil attach -readonly -nobrowse -noautoopen -mountpoint "$MOUNT" "$DMG"
mounted=1
APP="$MOUNT/KoK.app"
PLIST="$APP/Contents/Info.plist"
test "$(plutil -extract CFBundleIdentifier raw "$PLIST")" = 'Translator-App.KoK'
test "$(plutil -extract CFBundleShortVersionString raw "$PLIST")" = "$VERSION"
test "$(plutil -extract CFBundleVersion raw "$PLIST")" = "$BUILD"
MINIMUM="$(plutil -extract LSMinimumSystemVersion raw "$PLIST")"
lipo "$APP/Contents/MacOS/KoK" -verify_arch arm64 x86_64
codesign --verify --deep --strict "$APP"
spctl --assess --type execute "$APP"
hdiutil detach "$MOUNT"
mounted=0

CANDIDATE="$TMP/appcast.xml"
cp "$APPCAST" "$CANDIDATE"
if [[ -n "${SPARKLE_SIGNING_KEY:-}" ]]; then
  ATTRS="$("$SPARKLE_TOOLS/sign_update" "$DMG" -f "$SPARKLE_SIGNING_KEY")"
else
  ATTRS="$("$SPARKLE_TOOLS/sign_update" "$DMG")"
fi
python3 scripts/merge_appcast.py "$CANDIDATE" "$VERSION" "$BUILD" "$DOWNLOAD_BASE" "$ATTRS" "$MINIMUM"
python3 scripts/release_info.py --candidate "$CANDIDATE" --dmg "$DMG"
if [[ "$MODE" == --check ]]; then
  echo '预检通过。未上传，未更改公开版本。'
  exit 0
fi

HOST="${UPDATE_MIRROR_HOST:?请设置镜像 SSH 目标}"
MIRROR_DIR="${UPDATE_MIRROR_DIR:-/var/www/kok-updates}"
[[ "$MIRROR_DIR" =~ ^/[a-zA-Z0-9_./-]+$ && "$MIRROR_DIR" != *..* ]] || exit 2
SSH_OPTS=(-o BatchMode=yes)
if [[ -n "${SSH_IDENTITY_FILE:-}" ]]; then SSH_OPTS+=(-i "$SSH_IDENTITY_FILE"); fi
ASSET="KoK-$VERSION.dmg"
TAG="v$VERSION"
test "$(git rev-parse "$TAG^{commit}")" = "$(git rev-parse HEAD)"
test -z "$(git status --porcelain)" || { echo '请在干净的发布提交上执行'; exit 1; }
curl -fsS --retry 3 'https://api.openvoice.top/updates/appcast.xml' -o "$TMP/before.xml"
cmp "$TMP/before.xml" "$APPCAST" || { echo '线上已有不同的 appcast，请先核对。'; exit 1; }
# 不覆盖已经存在的资产。若上次在上传后中断，核对相同字节才允许继续。
ASSETS="$(gh release view "$TAG" --json assets --jq '.assets[].name')"
if ! grep -Fxq "$ASSET" <<< "$ASSETS"; then
  gh release upload "$TAG" "$DMG"
fi
gh release download "$TAG" --pattern "$ASSET" --dir "$TMP"
cmp "$TMP/$ASSET" "$DMG"
test "$(gh release view "$TAG" --json isDraft,isPrerelease --jq '.isDraft or .isPrerelease')" = false || { echo '请确认正式 Release 已公开后再同步更新。'; exit 1; }

# 先确认用户能下载完全相同的 DMG，再切换更新源。远端同一目录内原子替换。
mirror_put() {
  local src="$1" relative="$2" tmp
  tmp="$(ssh "${SSH_OPTS[@]}" "$HOST" 'mktemp /tmp/kok-publish.XXXXXXXX')"
  [[ "$tmp" =~ ^/tmp/kok-publish\.[A-Za-z0-9]+$ ]] || return 1
  scp "${SSH_OPTS[@]}" "$src" "$HOST:$tmp"
  ssh "${SSH_OPTS[@]}" "$HOST" "sudo install -m 644 '$tmp' '$MIRROR_DIR/$relative.new' && sudo mv '$MIRROR_DIR/$relative.new' '$MIRROR_DIR/$relative' && rm '$tmp'"
}
mirror_put "$DMG" "downloads/$ASSET"
curl -fsS --retry 3 "$DOWNLOAD_BASE/$ASSET" -o "$TMP/mirror.dmg"
cmp "$TMP/mirror.dmg" "$DMG"
mirror_put "$CANDIDATE" appcast.xml
curl -fsS --retry 3 'https://api.openvoice.top/updates/appcast.xml' -o "$TMP/live.xml"
cmp "$TMP/live.xml" "$CANDIDATE"
cp "$CANDIDATE" "$APPCAST"
python3 scripts/release_info.py --write
python3 scripts/release_info.py
python3 scripts/build-landing.py --check
python3 scripts/check-public-pages.py
echo '镜像、更新源和页面已同步。请审核并提交本地改动，再部署官网。'
