<div align="center">

<img src="docs/assets/logo.png" width="124" height="124" alt="IPA Builder Logo" />

# IPA Builder

**轻量、原生、开箱即用的 macOS iOS 工程体检、多类型 IPA 打包与自动分发软件**

[![Download macOS](https://img.shields.io/badge/Download-macOS%20DMG%20v1.0.4-0071E3?style=flat-square&logo=apple&logoColor=white)](https://github.com/codertj93/IPA-Builder/releases/download/v1.0.4/IPABuilder-v1.0.4-macOS.dmg)
[![macOS 14.0+](https://img.shields.io/badge/macOS-14.0%2B%20(Universal)-10B981?style=flat-square)](https://github.com/codertj93/IPA-Builder/releases/latest)
[![SwiftUI](https://img.shields.io/badge/SwiftUI-Native-F05138?style=flat-square&logo=swift&logoColor=white)](https://developer.apple.com/xcode/swiftui/)
[![License](https://img.shields.io/badge/License-MIT-6366F1?style=flat-square)](LICENSE)

</div>

---

## 核心能力

- **全栈工程扫描与 Git 安全切换**：拖入工程目录即自动识别 **原生 iOS / Flutter / React Native**，动态展示 Schemes、Configurations、依赖生态（CocoaPods / SPM / 本地 Frameworks）、权限与签名；支持**安全切换 Git 分支**（未提交代码强阻断、支持 Stash 暂存切换与切分支全量重扫）及**打包前未拉取/未提交代码实时提醒**。
- **自动托管 & 手动签名**：自动识别本机 Xcode 已登录的付费开发者账号云端托管签名；未登录 Apple ID 时也支持切换**手动签名**并按打包类型自动匹配本地证书与 `.mobileprovision`。
- **多类型打包与扩展钩子**：支持 **Development（含极速封装）/ Ad-Hoc / TestFlight / Enterprise**，前置校验并锁定不可用类型；支持「快捷方案」一键切换与 **Pre-Build / Post-Build 自定义脚本钩子**（支持注入 `$IPA_BUILDER_IPA_PATH` / `$IPA_BUILDER_DSYM_PATH` 自动上传符号表）。
- **严谨的分发与群机器人联动**：按所选打包类型严格过滤兼容分发渠道（TestFlight 仅出 TestFlight，内测/企业仅出蒲公英 / fir.im / 自定义 HTTP），始终允许「仅本地打包（不上传）」；**飞书 / 钉钉 / 企业微信 / Slack** 群机器人推送带在线安装链接的富文本卡片，与云端分发渠道精准联动。
- **进度监控与智能诊断**：5 阶段动态流水线、百分比进度条、可搜索/可导出构建日志（支持暂停自动滚动）、常见报错中文修复建议与一键复制诊断，并配备菜单栏常驻监控与系统通知。
- **沙盒归档与智能清理**：IPA 与 `.dSYM.zip` 符号表统一归档在软件沙盒目录，支持按策略智能清理旧产物释放空间、**连接 iPhone/iPad 一键安装**与**历史 IPA 无需重编直接补传分发**。
- **IPA 静态体检与双版本对比**：拖入 `.ipa` 即可透视签名证书、描述文件倒计时、包体积分布，支持**双版本 IPA 体积与权限 Diff 对比**、**一键核验已连接真机 UDID 白名单**并直接安装到真机。
- **原生桌面交互**：左侧工作台导航、后退/前进历史栈（`⌘[` / `⌘]`），支持 **白天 / 夜间 / 跟随系统** 主题切换。

---

## 界面预览

| 工程概览（白天模式） | 多类型打包与实时日志（夜间模式） |
| :---: | :---: |
| <img src="docs/assets/screenshot_overview_light.png" alt="工程概览" width="100%" /> | <img src="docs/assets/screenshot_build_dark.png" alt="打包与日志" width="100%" /> |

<p align="center">
  <img src="docs/assets/screenshot_inspector_light.png" alt="IPA 静态体检仪" width="88%" />
</p>

---

## 下载与使用

### 直接下载安装包（推荐）
- **macOS 通用版（Apple Silicon & Intel，macOS 14.0+）**：
  👉 前往 [GitHub Releases（推荐，含 `.dmg` / `.zip` 与 `SHA256SUMS.txt`）](https://github.com/codertj93/IPA-Builder/releases/latest) 下载，或直接下载 [IPABuilder-v1.0.4-macOS.dmg](https://github.com/codertj93/IPA-Builder/releases/download/v1.0.4/IPABuilder-v1.0.4-macOS.dmg) / [IPABuilder-v1.0.4-macOS.zip](https://github.com/codertj93/IPA-Builder/releases/download/v1.0.4/IPABuilder-v1.0.4-macOS.zip)
- 下载后双击 `.dmg`，将 **IPA Builder** 拖入 `Applications` 即可使用。
  > 首次打开若 macOS 提示「无法验证开发者」（开源未公证应用正常提示），可在「系统设置 → 隐私与安全性」点击 **仍要打开**，或在终端执行：`xattr -cr "/Applications/IPA Builder.app"`。

### 从源码编译
```bash
git clone https://github.com/codertj93/IPA-Builder.git
cd IPA-Builder
open IPABuilder/IPABuilder.xcodeproj
```

---

## 更新日志

- **v1.0.4 (Build 5)**：全面提升异构 iOS 工程兼容性与打包自愈容错能力——重构按 Target 分块的 BuildSettings 精准解析与 App Extensions（Widget/推送/分享/App Clip/Watch）多 Target 手动签名闭环；新增多环境 Scheme/Configuration 切换即时热刷新、多容器（`.xcworkspace`/`.xcodeproj`）切换、生成式 `INFOPLIST_KEY_*` 解析与通用版本号写回（兼容 `pbxproj` / `xcproj` / `Info.plist`）；新增 Finder 启动全版本工具链 PATH 自动发现（nvm/volta/fvm/rbenv/asdf/mise）、Xcode IDE DerivedData 锁冲突自动隔离重试、旧版 Xcode `app-store` 导出标识自动回退与 Bundler-aware `pod install`；优化新 Mac 云端自动托管防误拦、非 iOS 平台与 `xcode-select` 精准引导及 16 类常见编译报错中文诊断。
- **v1.0.3 (Build 4)**：新增 Git 分支安全切换（未提交代码强阻断、支持显式 Stash 暂存切换及切分支全量重扫）、打包前实时「未拉取远端提交 / 未提交修改」代码卫士与安全快进拉取；重构打包类型→分发模式→群机器人因果逻辑（严格过滤不兼容平台、默认安全仅本地打包、群机器人强依赖云端分发链接、手动签名自动匹配证书与描述文件）；全面排查并修复窄屏下日志溢出裁切、卡片文字截断、多列基线错位等 UI 控件尺寸与间距问题。
- **v1.0.2 (Build 3)**：新增双版本 IPA 体积与权限 Diff 对比、已连接真机 UDID 一键白名单核验、Pre/Post-Build 自定义脚本钩子、沙盒产物库按策略智能清理、历史记录多维筛选与清空二次确认、日志导出与自动滚底开关、构建失败诊断一键复制。
- **v1.0.1 (Build 2)**：新增 dSYM 符号表自动归档与导出、历史 IPA 无需重编一键补传分发、基于 `xcrun devicectl` 的已连接 iPhone/iPad 真机直装、macOS Keychain 凭证加密托管与团队配置脱敏导入/导出。
- **v1.0.0 (Build 1)**：首个正式版本，涵盖原生/Flutter/RN 工程动态体检、自动与手动签名、多类型打包与前置门禁、蒲公英/fir.im/TestFlight 分发、飞书/钉钉/企微/Slack 群机器人、IPA 静态体检仪与浅/深色主题。

---

## 隐私与开源协议

所有工程配置仅保存在本地 `~/Library/Application Support/IPABuilder/`，敏感 API Key 与机器人加签密钥由 **macOS 钥匙串（Keychain）**加密托管，无任何云端统计或上报。

本项目基于 [MIT License](LICENSE) 开源，欢迎 Star & PR。
