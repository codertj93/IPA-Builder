<div align="center">

<img src="docs/assets/logo.png" width="124" height="124" alt="IPA Builder Logo" />

# IPA Builder

**轻量、原生、开箱即用的 macOS iOS 工程体检、多类型 IPA 打包与自动分发软件**

[![Download macOS](https://img.shields.io/badge/Download-macOS%20DMG%20v1.0.1-0071E3?style=flat-square&logo=apple&logoColor=white)](https://github.com/codertj93/IPA-Builder/raw/main/releases/IPABuilder-v1.0.1-macOS.dmg)
[![macOS 14.0+](https://img.shields.io/badge/macOS-14.0%2B%20(Universal)-10B981?style=flat-square)](https://github.com/codertj93/IPA-Builder/releases)
[![SwiftUI](https://img.shields.io/badge/SwiftUI-Native-F05138?style=flat-square&logo=swift&logoColor=white)](https://developer.apple.com/xcode/swiftui/)
[![License](https://img.shields.io/badge/License-MIT-6366F1?style=flat-square)](LICENSE)

</div>

---

## 核心能力

- **全栈工程扫描**：拖入工程目录即自动识别 **原生 iOS / Flutter / React Native**，动态展示实际配置的 Schemes、Configurations、依赖生态（CocoaPods / SPM / 本地 Frameworks）、权限能力、签名与 Git 提交记录。
- **自动托管 & 手动签名**：自动识别本机 Xcode 已登录的付费开发者账号云端托管签名；未登录 Apple ID 时也支持切换**手动签名**并一键导入 `.mobileprovision`。
- **多类型打包与前置校验**：支持 **Development（含极速封装）/ Ad-Hoc / TestFlight / Enterprise**，提前校验并锁定本机不支持的类型；支持保存常用「快捷方案」一键切换。
- **进度监控与智能诊断**：5 阶段流水线、百分比进度条、可搜索构建日志、常见报错中文修复建议，并配备顶部菜单栏实时进度监控与 macOS 系统通知。
- **规范命名与 dSYM 沙盒归档**：产物 IPA 与 `.dSYM.zip` 符号表统一归档在软件沙盒目录，不污染代码仓库；支持导出 IPA / dSYM、**连接 iPhone/iPad 一键安装**与**历史 IPA 无需重编直接补传分发**。
- **分发与办公群机器人**：单选互斥对接 **蒲公英 / fir.im / TestFlight / 自定义 HTTP**，打包完成后自动向 **飞书 / 钉钉 / 企业微信 / Slack** 发送富文本卡片；支持**团队配置脱敏导出/导入**。
- **内置 IPA 静态体检仪**：拖入任意 `.ipa` 文件即可查看签名证书、描述文件过期倒计时、**一键检索核验测试设备 UDID**、包体积分布，并可直接推送至已连接真机安装。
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
  👉 [点击下载 IPABuilder-v1.0.1-macOS.dmg](https://github.com/codertj93/IPA-Builder/raw/main/releases/IPABuilder-v1.0.1-macOS.dmg)（或前往 [releases 目录](releases/IPABuilder-v1.0.1-macOS.dmg) / [GitHub Releases](https://github.com/codertj93/IPA-Builder/releases)）
- 下载后双击 `.dmg`，将 **IPA Builder** 拖入 `Applications` 即可使用。
  > 首次打开若 macOS 提示「无法验证开发者」（开源未公证应用正常提示），可在「系统设置 → 隐私与安全性」点击 **仍要打开**，或在终端执行：`xattr -cr "/Applications/IPA Builder.app"`。

### 从源码编译
```bash
git clone https://github.com/codertj93/IPA-Builder.git
cd IPA-Builder
open IPABuilder/IPABuilder.xcodeproj
```

---

## 隐私与开源协议

所有工程配置仅保存在本地 `~/Library/Application Support/IPABuilder/`，敏感 API Key 与机器人加签密钥由 **macOS 钥匙串（Keychain）**加密托管，无任何云端统计或上报。

本项目基于 [MIT License](LICENSE) 开源，欢迎 Star & PR。
