#!/usr/bin/env bash
set -euo pipefail

# IPA-Builder 隔离测试与静态/隐私审计脚本
# 铁律：永远使用独立 /tmp DerivedData，绝不污染 Xcode IDE 共享缓存

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../../.." && pwd)"
DERIVED="/tmp/ipabuilder-test-$$"
LOG_FILE="/tmp/ipabuilder-test-$$.log"

cleanup() {
  rm -rf "$DERIVED" "$LOG_FILE"
}
trap cleanup EXIT

echo "==> [1/3] 静态安全与开源命名审计（零强制解包 / 零旧式 Pipe / 零未保护 NSApp / 零版本号命名）..."
python3 - "$REPO_ROOT" <<'PY'
import glob, os, re, sys
root = sys.argv[1]
app_files = glob.glob(f"{root}/IPABuilder/IPABuilder/**/*.swift", recursive=True)
test_files = glob.glob(f"{root}/IPABuilder/IPABuilderTests/**/*.swift", recursive=True)
version_name_re = re.compile(r"(?:^|[+_])V\d+|V\d+(?:Models|Tests|View|Service|Store|Manager|Feature)|DeviceV\d+")
type_decl_re = re.compile(r"^\s*(?:(?:public|internal|private|fileprivate|final|nonisolated|indirect)\s+)*(?:class|struct|enum|protocol|actor)\s+([A-Za-z_]\w*)")
issues = []

for f in sorted(app_files + test_files):
    base = os.path.basename(f)
    if version_name_re.search(base):
        issues.append(f"[NAMING_FILE] 禁止使用版本号命名 Swift 文件: {os.path.relpath(f, root)}")
    with open(f, encoding="utf-8") as fh:
        for i, line in enumerate(fh, 1):
            s = line.strip()
            if s.startswith("//"):
                continue
            m = type_decl_re.match(line)
            if m and version_name_re.search(m.group(1)):
                issues.append(f"[NAMING_TYPE] 禁止使用版本号命名类型 {m.group(1)}: {os.path.relpath(f, root)}:{i}")
            if f in app_files:
                if "as!" in s or "try!" in s or "fatalError(" in s:
                    issues.append(f"[UNSAFE] {f}:{i}: {s}")
                if "readDataToEndOfFile(" in s:
                    issues.append(f"[PIPE] {f}:{i}: {s}")
                if re.search(r"\bNSApp\.", s):
                    issues.append(f"[NSAPP_IUO] {f}:{i}: {s}")
if issues:
    print("\n".join(issues))
    sys.exit(1)
print("STATIC_AUDIT_100_CLEAN")
PY

echo "==> [2/3] 隐私路径泄露审计..."
python3 - "$REPO_ROOT" <<'PY'
import os, re, subprocess, sys
root = sys.argv[1]
home_user = os.path.basename(os.path.expanduser("~"))
# 检查是否意外写入当前开发者真实本机路径（允许测试示例代码中的占位路径 /Users/dev/）
pattern = re.compile(rf"/Users/{re.escape(home_user)}/") if home_user and home_user != "dev" else None
issues = []
if pattern:
    out = subprocess.check_output(["git", "-C", root, "ls-files", "--cached", "--others", "--exclude-standard"], text=True)
    for rel in out.splitlines():
        if rel.startswith("releases/") or rel.endswith((".png", ".jpg", ".dmg", ".xcuserstate", ".icns")):
            continue
        full = os.path.join(root, rel)
        if not os.path.isfile(full):
            continue
        try:
            with open(full, encoding="utf-8", errors="ignore") as fh:
                for i, line in enumerate(fh, 1):
                    if pattern.search(line):
                        issues.append(f"[PRIVACY] {rel}:{i}: {line.strip()}")
        except OSError:
            pass
if issues:
    print("\n".join(issues))
    sys.exit(1)
print("PRIVACY_AUDIT_100_CLEAN")
PY

echo "==> [3/3] 隔离目录编译并执行全量单元测试..."
cd "$REPO_ROOT/IPABuilder"
set +e
xcodebuild test \
  -project IPABuilder.xcodeproj \
  -scheme IPABuilder \
  -destination 'platform=macOS' \
  -derivedDataPath "$DERIVED" \
  -only-testing:IPABuilderTests \
  CODE_SIGNING_ALLOWED=NO \
  > "$LOG_FILE" 2>&1
TEST_EXIT=$?
set -e

grep -E "(Test Case|Test Suite|TEST SUCCEEDED|TEST FAILED|error:)" "$LOG_FILE" || true

SWIFT_WARNINGS=$(grep -E "\.swift:[0-9]+:[0-9]+: warning:" "$LOG_FILE" || true)
if [[ -n "$SWIFT_WARNINGS" ]]; then
  echo "❌ 检测到 Swift 编译警告："
  echo "$SWIFT_WARNINGS"
  exit 1
fi
echo "ZERO_SWIFT_WARNINGS"

if [[ $TEST_EXIT -ne 0 ]]; then
  echo "❌ 单元测试未通过 (exit=$TEST_EXIT)，完整日志摘要："
  tail -n 60 "$LOG_FILE"
  exit $TEST_EXIT
fi

echo "✅ ALL CHECKS PASSED"
