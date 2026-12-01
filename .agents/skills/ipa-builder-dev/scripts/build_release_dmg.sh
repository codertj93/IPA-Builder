#!/usr/bin/env bash
set -euo pipefail

# IPA-Builder Universal (arm64 + x86_64) Release DMG 构建与校验脚本
# 用法：bash .agents/skills/ipa-builder-dev/scripts/build_release_dmg.sh <version>
# 示例：bash .agents/skills/ipa-builder-dev/scripts/build_release_dmg.sh 1.0.4

if [[ $# -ne 1 ]]; then
  echo "用法: $0 <version>  (例如: 1.0.4)"
  exit 1
fi

VERSION="$1"
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../../.." && pwd)"
DERIVED="/tmp/ipabuilder-release-$$"
STAGING="/tmp/ipabuilder-dmg-staging-$$"
LOG_FILE="/tmp/ipabuilder-release-$$.log"
DMG_OUT="$REPO_ROOT/releases/IPABuilder-v${VERSION}-macOS.dmg"

cleanup() {
  rm -rf "$DERIVED" "$STAGING" "$LOG_FILE"
}
trap cleanup EXIT

mkdir -p "$REPO_ROOT/releases"
rm -f "$DMG_OUT"

echo "==> [1/4] 在隔离 DerivedData 中编译 Universal Release (arm64 + x86_64)..."
cd "$REPO_ROOT/IPABuilder"
xcodebuild -project IPABuilder.xcodeproj \
  -scheme IPABuilder \
  -configuration Release \
  -destination 'generic/platform=macOS' \
  -derivedDataPath "$DERIVED" \
  ARCHS="arm64 x86_64" \
  ONLY_ACTIVE_ARCH=NO \
  CODE_SIGN_IDENTITY="-" \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGNING_ALLOWED=YES \
  build > "$LOG_FILE" 2>&1

APP_PATH="$DERIVED/Build/Products/Release/IPABuilder.app"
if [[ ! -d "$APP_PATH" ]]; then
  echo "❌ 未生成 IPABuilder.app，请检查编译日志"
  tail -n 60 "$LOG_FILE"
  exit 1
fi

echo "==> [2/4] 校验版本号、双架构与深度代码签名..."
ACTUAL_VER=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP_PATH/Contents/Info.plist")
ACTUAL_BUILD=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$APP_PATH/Contents/Info.plist")
echo "Bundle Version: v${ACTUAL_VER} (Build ${ACTUAL_BUILD})"
if [[ "$ACTUAL_VER" != "$VERSION" ]]; then
  echo "❌ Info.plist 版本号 ($ACTUAL_VER) 与传入发版版本号 ($VERSION) 不一致，请先更新 project.xcproj"
  exit 1
fi

ARCH_INFO=$(lipo -info "$APP_PATH/Contents/MacOS/IPABuilder")
echo "$ARCH_INFO"
if [[ "$ARCH_INFO" != *"arm64"* || "$ARCH_INFO" != *"x86_64"* ]]; then
  echo "❌ 未生成完整 arm64 + x86_64 通用二进制"
  exit 1
fi

codesign --force --deep --sign - "$APP_PATH"
codesign --verify --deep --strict --verbose=2 "$APP_PATH"

echo "==> [3/4] 封装 DMG 安装包..."
mkdir -p "$STAGING"
cp -R "$APP_PATH" "$STAGING/IPA Builder.app"
ln -s /Applications "$STAGING/Applications"

hdiutil create \
  -volname "IPA Builder v${VERSION}" \
  -srcfolder "$STAGING" \
  -ov -format UDZO \
  "$DMG_OUT"

echo "==> [4/4] 校验 DMG 完整性 (CRC32)..."
hdiutil verify "$DMG_OUT"
ls -lh "$DMG_OUT"
echo "✅ RELEASE DMG READY: $DMG_OUT"
