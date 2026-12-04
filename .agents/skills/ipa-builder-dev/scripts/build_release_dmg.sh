#!/usr/bin/env bash
set -euo pipefail

# IPA-Builder Universal (arm64 + x86_64) Release 三件套构建与校验脚本 (.dmg + .zip + SHA256SUMS.txt)
# 用法：bash .agents/skills/ipa-builder-dev/scripts/build_release_dmg.sh <version>
# 示例：bash .agents/skills/ipa-builder-dev/scripts/build_release_dmg.sh 1.0.6

if [[ $# -ne 1 ]]; then
  echo "用法: $0 <version>  (例如: 1.0.6)"
  exit 1
fi

VERSION="$1"
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../../.." && pwd)"
DERIVED="/tmp/ipabuilder-release-$$"
STAGING="/tmp/ipabuilder-dmg-staging-$$"
ZIP_VERIFY="/tmp/ipabuilder-zip-verify-$$"
LOG_FILE="/tmp/ipabuilder-release-$$.log"
DMG_NAME="IPABuilder-v${VERSION}-macOS.dmg"
ZIP_NAME="IPABuilder-v${VERSION}-macOS.zip"
DMG_OUT="$REPO_ROOT/releases/$DMG_NAME"
ZIP_OUT="$REPO_ROOT/releases/$ZIP_NAME"
SHA_OUT="$REPO_ROOT/releases/SHA256SUMS.txt"

cleanup() {
  rm -rf "$DERIVED" "$STAGING" "$ZIP_VERIFY" "$LOG_FILE"
}
trap cleanup EXIT

mkdir -p "$REPO_ROOT/releases"
rm -f "$DMG_OUT" "$ZIP_OUT" "$SHA_OUT"

echo "==> [1/5] 在隔离 DerivedData 中编译 Universal Release (arm64 + x86_64)..."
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

echo "==> [2/5] 校验版本号、双架构与深度代码签名..."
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

echo "==> [3/5] 封装 DMG 安装包与原生 ditto ZIP 便携包..."
mkdir -p "$STAGING" "$ZIP_VERIFY"
cp -R "$APP_PATH" "$STAGING/IPA Builder.app"
ln -s /Applications "$STAGING/Applications"

hdiutil create \
  -volname "IPA Builder v${VERSION}" \
  -srcfolder "$STAGING" \
  -ov -format UDZO \
  "$DMG_OUT"

ditto -c -k --sequesterRsrc --keepParent "$STAGING/IPA Builder.app" "$ZIP_OUT"

echo "==> [4/5] 校验 DMG CRC32 与 ZIP 解压回环签名完整性..."
hdiutil verify "$DMG_OUT"
ditto -x -k "$ZIP_OUT" "$ZIP_VERIFY"
codesign --verify --deep --strict --verbose=2 "$ZIP_VERIFY/IPA Builder.app"

echo "==> [5/5] 清理旧版产物并生成校验 SHA256SUMS.txt..."
find "$REPO_ROOT/releases" -maxdepth 1 -type f \( -name 'IPABuilder-v*-macOS.dmg' -o -name 'IPABuilder-v*-macOS.zip' \) \
  ! -name "$DMG_NAME" ! -name "$ZIP_NAME" -delete

(
  cd "$REPO_ROOT/releases"
  shasum -a 256 "$DMG_NAME" "$ZIP_NAME" > SHA256SUMS.txt
  shasum -a 256 -c SHA256SUMS.txt
)

ls -lh "$DMG_OUT" "$ZIP_OUT" "$SHA_OUT"
cat "$SHA_OUT"
echo "✅ RELEASE ASSETS READY: $DMG_OUT & $ZIP_OUT"
