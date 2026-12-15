#!/usr/bin/env bash
#
# 构建可下载的 KoK DMG。
#
# 默认使用本机已有的 Developer ID 证书签名；没有证书时退化为 ad-hoc，
# 但 ad-hoc 包在别人机器上会被 Gatekeeper 拦下，只适合本地测试。
#
# 公证（可选）：
#   xcrun notarytool store-credentials KoKNotary \
#     --apple-id "you@example.com" \
#     --team-id "KXWXY96P85" \
#     --password "<app-specific-password>"
#   NOTARY_PROFILE=KoKNotary ./scripts/build-dmg.sh
#
# 产物：build/release/KoK-<version>.dmg（build/ 已在 .gitignore）
#
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

# 注意：项目里现在还有 KoKTests target，pbxproj 里第一个 MARKETING_VERSION 是测试 target 的 1.0。
# 必须从 scheme 的 Build Settings 取 App target 的真实版本/构建号。
SETTINGS="$(xcodebuild -project KoK.xcodeproj -scheme KoK -configuration Release -showBuildSettings 2>/dev/null || true)"
VERSION="$(printf '%s\n' "$SETTINGS" | awk -F' = ' '/^[[:space:]]*MARKETING_VERSION = / {print $2; exit}')"
BUILD="$(printf '%s\n' "$SETTINGS" | awk -F' = ' '/^[[:space:]]*CURRENT_PROJECT_VERSION = / {print $2; exit}')"
if [ -z "$VERSION" ] || [ -z "$BUILD" ]; then
  echo "!! Could not read MARKETING_VERSION / CURRENT_PROJECT_VERSION from build settings"
  exit 1
fi
DERIVED="$ROOT/build/release-dd"
OUT_DIR="$ROOT/build/release"
STAGE="$OUT_DIR/dmg"
APP="$DERIVED/Build/Products/Release/KoK.app"
DMG="$OUT_DIR/KoK-$VERSION.dmg"
IDENTITY="${DEVELOPER_ID_IDENTITY:-Developer ID Application: Kakar Zhang (KXWXY96P85)}"
ENTITLEMENTS="$ROOT/Config/KoK.entitlements"

echo "==> KoK $VERSION ($BUILD)"
if [ ! -f "$ENTITLEMENTS" ]; then
  echo "!! Missing entitlements file: $ENTITLEMENTS"
  exit 1
fi
rm -rf "$DERIVED" "$STAGE"
mkdir -p "$OUT_DIR" "$STAGE"

echo "==> Building universal Release"
xcodebuild \
  -project KoK.xcodeproj \
  -scheme KoK \
  -configuration Release \
  -derivedDataPath "$DERIVED" \
  -destination 'generic/platform=macOS' \
  ARCHS="arm64 x86_64" \
  ONLY_ACTIVE_ARCH=NO \
  CODE_SIGNING_ALLOWED=NO \
  build

test -d "$APP"

echo "==> Architectures"
lipo -info "$APP/Contents/MacOS/KoK"

if security find-identity -v -p codesigning | grep -Fq "$IDENTITY"; then
  echo "==> Signing with: $IDENTITY"
  codesign \
    --force \
    --options runtime \
    --timestamp \
    --entitlements "$ENTITLEMENTS" \
    --sign "$IDENTITY" \
    "$APP"
else
  echo "!! Developer ID identity not found; using ad-hoc signature."
  echo "!! Downloaded copies will be blocked by Gatekeeper until signed with Developer ID."
  codesign --force --options runtime --entitlements "$ENTITLEMENTS" --sign - "$APP"
fi

echo "==> Verifying signature"
codesign --verify --deep --strict --verbose=2 "$APP"

# Hardened Runtime 下，麦克风/语音识别必须带这两个 entitlement；
# 否则 TCC 会静默拒绝，系统设置里看起来却像已经授权。
ENTITLEMENTS_OUT="$(codesign -d --entitlements :- "$APP" 2>&1 || true)"
for key in com.apple.security.device.audio-input com.apple.security.personal-information.speech-recognition; do
  if ! printf "%s" "$ENTITLEMENTS_OUT" | grep -Fq "$key"; then
    echo "!! Missing entitlement: $key"
    exit 1
  fi
done
if ! spctl --assess --type execute --verbose=4 "$APP"; then
  echo "!! Gatekeeper assessment failed (normal before notarization/stapling)."
fi

echo "==> Staging DMG"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"

hdiutil create \
  -volname "KoK" \
  -srcfolder "$STAGE" \
  -ov \
  -format UDZO \
  "$DMG"

# DMG 本身也签名，便于后续公证 / staple。
if security find-identity -v -p codesigning | grep -Fq "$IDENTITY"; then
  codesign --force --sign "$IDENTITY" "$DMG"
fi

if [ -n "${NOTARY_PROFILE:-}" ]; then
  echo "==> Notarizing with keychain profile: $NOTARY_PROFILE"
  xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "$DMG"
  xcrun stapler validate "$DMG"
else
  echo "!! NOTARY_PROFILE not set: DMG is signed but NOT notarized."
  echo "!! Users may need to right-click the app and choose Open."
fi

echo "==> Done"
du -h "$DMG"
echo "$DMG"
