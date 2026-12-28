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
if [[ ! "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "版本号必须为三个数字段，例如 1.7.0" >&2
  exit 1
fi
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../../.." && pwd)"
WORK="$(mktemp -d /tmp/ipabuilder-release-XXXXXX)"
DERIVED="$WORK/DerivedData"
STAGING="$WORK/staging"
ZIP_VERIFY="$WORK/zip"
LOG_FILE="$WORK/build.log"
DMG_NAME="IPABuilder-v${VERSION}-macOS.dmg"
ZIP_NAME="IPABuilder-v${VERSION}-macOS.zip"
PENDING=""

cleanup() {
  rm -rf "$WORK"
  if [[ -n "$PENDING" && -d "$PENDING" ]]; then
    # 交换后这里是旧目录，只移除发布脚本管理的产物。
    find "$PENDING" -maxdepth 1 -type f \( -name 'IPABuilder-v*-macOS.dmg' -o -name 'IPABuilder-v*-macOS.zip' -o -name SHA256SUMS.txt \) -delete
    rmdir "$PENDING" || echo "保留未识别文件所在目录 $PENDING" >&2
  fi
}
trap cleanup EXIT

PENDING="$(mktemp -d "$REPO_ROOT/.release-pending-XXXXXX")"
DMG_OUT="$PENDING/$DMG_NAME"
ZIP_OUT="$PENDING/$ZIP_NAME"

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
  build > "$LOG_FILE" 2>&1 || { tail -n 60 "$LOG_FILE" >&2; exit 1; }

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

echo "==> [5/5] 核对 SHA256SUMS.txt 并整体替换发布目录..."
(
  cd "$PENDING"
  shasum -a 256 "$DMG_NAME" "$ZIP_NAME" > SHA256SUMS.txt
  shasum -a 256 -c SHA256SUMS.txt
)

# 同卷原子交换可避免构建失败或中断时混用两版安装包和清单。
swift - "$PENDING" "$REPO_ROOT/releases" <<'SWIFT'
import Foundation

let pending = CommandLine.arguments[1]
let current = CommandLine.arguments[2]
let fm = FileManager.default
let destination = URL(fileURLWithPath: current)
if fm.fileExists(atPath: current) {
    let values = try destination.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
    guard values.isDirectory == true, values.isSymbolicLink != true else {
        throw CocoaError(.fileWriteInvalidFileName)
    }
    for item in try fm.contentsOfDirectory(at: destination, includingPropertiesForKeys: nil) {
        let attributes = try item.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard attributes.isRegularFile == true, attributes.isSymbolicLink != true,
              item.lastPathComponent == "SHA256SUMS.txt" ||
              item.lastPathComponent.wholeMatch(of: #/IPABuilder-v[0-9]+\.[0-9]+\.[0-9]+-macOS\.(dmg|zip)/#) != nil else {
            NSLog("发布目录包含其他文件，已停止替换：%@", item.lastPathComponent)
            exit(1)
        }
    }
    guard renamex_np(pending, current, UInt32(RENAME_SWAP)) == 0 else {
        perror("发布目录交换失败")
        exit(1)
    }
} else {
    guard renamex_np(pending, current, UInt32(RENAME_EXCL)) == 0 else {
        perror("发布目录创建失败")
        exit(1)
    }
}
SWIFT

cd "$REPO_ROOT/releases"
ls -lh "$DMG_NAME" "$ZIP_NAME" SHA256SUMS.txt
cat SHA256SUMS.txt
echo "✅ RELEASE ASSETS READY: $PWD/$DMG_NAME & $PWD/$ZIP_NAME"
