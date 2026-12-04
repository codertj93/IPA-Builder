<div align="center">

<img src="docs/assets/logo.png" width="124" height="124" alt="IPA Builder Logo" />

# IPA Builder

**轻量、原生、开箱即用的 macOS iOS 工程体检、多类型 IPA 打包与自动分发软件**

[![Download macOS](https://img.shields.io/badge/Download-macOS%20DMG%20v1.0.7-0071E3?style=flat-square&logo=apple&logoColor=white)](https://github.com/codertj93/IPA-Builder/releases/download/v1.0.7/IPABuilder-v1.0.7-macOS.dmg)
[![macOS 14.0+](https://img.shields.io/badge/macOS-14.0%2B%20(Universal)-10B981?style=flat-square)](https://github.com/codertj93/IPA-Builder/releases/latest)
[![SwiftUI](https://img.shields.io/badge/SwiftUI-Native-F05138?style=flat-square&logo=swift&logoColor=white)](https://developer.apple.com/xcode/swiftui/)
[![License](https://img.shields.io/badge/License-MIT-6366F1?style=flat-square)](LICENSE)

</div>

---

## 核心能力

- **全栈工程扫描与 Git 安全流**：自动识别原生 iOS、Flutter、React Native 工程，解析多 Target / App Extensions、生成式 `INFOPLIST_KEY_*`、依赖生态（CocoaPods / SPM / 本地 Frameworks）与签名状态；支持安全切分支（未提交强阻断 / Stash 暂存切换）、打包前未拉取/未提交代码卫士与智能增量更新说明。
- **自动托管 & 手动签名 + 资产管家（`⌘5`）**：支持 Xcode 账号自动云端签名及离线手动签名（自动匹配主 App 与 Extensions 描述文件）；内置「证书与描述文件资产管家」，提供 14 天临期/过期预警、导入、删除与一键清理过期描述文件。
- **多类型打包、诊断与批量队列（`⌘⇧Q`）**：支持 Development（含极速封装）、Ad-Hoc、TestFlight、Enterprise 前置门禁校验与批量排队打包；内置 12 类结构化构建失败诊断（`xed --line` 源码精准定位）、5 阶段耗时轨道、快捷命令面板（`⌘K`）、液态玻璃顶部菜单栏控制台与 Pre/Post-Build 脚本钩子。
- **分发、多渠道通知与 5 平台 dSYM 符号表上传**：按打包类型严格过滤分发渠道（蒲公英 / fir.im / TestFlight / 自定义 HTTP）并联动飞书/钉钉/企业微信/Slack/多邮箱 SMTP；独立支持 **Bugly / Firebase Crashlytics / Sentry / 友盟+ U-APM / 自定义 HTTP** 符号表自动上传与历史补传，严格按工程 `Bundle ID` 隔离且同工程同平台唯一。
- **产物趋势、真机直装、重签与崩溃符号化**：IPA 与 `.dSYM.zip` 统一归档并自动提取 DWARF UUID，内置包体/耗时趋势图、`devicectl` 物理真机直装、**原生深度 IPA 重签工作台**、**`.dSYM` 崩溃日志 UUID 自动匹配与 `atos` 符号化**、App Store 提审防拒审计及双版本 Diff 对比。
- **原生 Liquid Glass 桌面体验**：通透毛玻璃与 60fps 流体极光背景（支持 3 套内置流光壁纸 + 自定义图片 + 5 套强调色 + 白天/夜间/跟随系统）、开源 Google Fonts 混排（`Plus Jakarta Sans` / `Inter` / `JetBrains Mono` + 苹方级联）与软件内检查更新。

---

## 界面预览

<table>
  <tr>
    <td width="50%" align="center">
      <b>工程概览（白天 · 霜白毛玻璃）</b><br/><br/>
      <img src="docs/assets/screenshot_overview_light.png" alt="工程概览" width="100%" />
    </td>
    <td width="50%" align="center">
      <b>打包与实时日志工作台（夜间 · 极光毛玻璃）</b><br/><br/>
      <img src="docs/assets/screenshot_build_dark.png" alt="打包与实时日志" width="100%" />
    </td>
  </tr>
  <tr>
    <td width="50%" align="center">
      <b>IPA 产物库与构建趋势图表（夜间）</b><br/><br/>
      <img src="docs/assets/screenshot_history_dark.png" alt="产物库与构建趋势" width="100%" />
    </td>
    <td width="50%" align="center">
      <b>证书与描述文件管家 + 悬浮控制条（夜间）</b><br/><br/>
      <img src="docs/assets/screenshot_signing_dark.png" alt="证书与描述文件管家" width="100%" />
    </td>
  </tr>
  <tr>
    <td width="50%" align="center">
      <b>IPA 静态体检仪（白天）</b><br/><br/>
      <img src="docs/assets/screenshot_inspector_light.png" alt="IPA 静态体检仪" width="100%" />
    </td>
    <td width="50%" align="center">
      <b>外观主题与流光壁纸设置（白天）</b><br/><br/>
      <img src="docs/assets/screenshot_settings_light.png" alt="外观与主题设置" width="100%" />
    </td>
  </tr>
</table>

---

## 下载与使用

### 直接下载安装包（推荐）
- **macOS 通用版（Apple Silicon & Intel，macOS 14.0+）**：
  👉 前往 [GitHub Releases（含 `.dmg` / `.zip` 与 `SHA256SUMS.txt`）](https://github.com/codertj93/IPA-Builder/releases/latest) 下载，或直接获取 [IPABuilder-v1.0.7-macOS.dmg](https://github.com/codertj93/IPA-Builder/releases/download/v1.0.7/IPABuilder-v1.0.7-macOS.dmg) / [IPABuilder-v1.0.7-macOS.zip](https://github.com/codertj93/IPA-Builder/releases/download/v1.0.7/IPABuilder-v1.0.7-macOS.zip)
- 双击 `.dmg` 将 **IPA Builder** 拖入 `Applications` 即可使用。
  > 首次打开如提示「无法验证开发者」（开源未公证应用正常提示），可在「系统设置 → 隐私与安全性」点击 **仍要打开**，或在终端执行：`xattr -cr "/Applications/IPA Builder.app"`。

### 从源码编译
```bash
git clone https://github.com/codertj93/IPA-Builder.git
cd IPA-Builder
open IPABuilder/IPABuilder.xcodeproj
```

---

## 更新日志

- **v1.0.7 (Build 8)**：新增 5 平台 dSYM 符号表自动上传与历史补传（Bugly / Firebase / Sentry / 友盟+ U-APM / 自定义 HTTP，按工程 `Bundle ID` 严格隔离且同平台唯一）、结构化构建失败诊断与 5 阶段耗时轨道、原生深度 IPA 重签工作台、`.dSYM` 崩溃日志 UUID 自动匹配与 `atos` 符号化、App Store 提审防拒审计与液态玻璃菜单栏控制台；完成零子进程描述文件解析、GPU 后台休眠、防抖加密落盘 4 项深度性能优化，并全面重构全站光学对比度与等宽控件排版。
- **v1.0.6 (Build 7)**：新增多任务批量打包队列（`⌘⇧Q`）、全局悬浮迷你构建条、签名与描述文件资产管家（`⌘5`）、单工程包体/耗时趋势图、5 套强调色与 60fps 流体毛玻璃背景（支持自定义壁纸）；重构打包与日志工作台，全站升级通透毛玻璃（优化白天模式光学对比度）、连续曲率圆角描边与开源 Google Fonts 混排字体（`Plus Jakarta Sans` / `Inter` / `JetBrains Mono`），并升级日志合帧与缓存性能引擎。
- **v1.0.5 (Build 6)**：新增多邮箱 SMTP 发版通知、物理真机 6 维准入直装、本机 AES-256-GCM 独立加密保险箱、智能增量更新说明、全局快捷命令面板（`⌘K`）、软件内检查更新、构建 ETA 预测与孤立沙盒文件清理；加固 5 大群机器人协议并修复重启持久化竞态。
- **v1.0.4 (Build 5)**：增强异构工程兼容性，支持多 Target App Extensions 自动匹配手动签名、多容器与环境切换热刷新、生成式 `INFOPLIST_KEY_*` 解析、通用版本号写回、全版本工具链 PATH 自动发现与 DerivedData 锁冲突自愈重试。
- **v1.0.3 (Build 4)**：新增 Git 分支安全切换（未提交强阻断 / Stash 暂存）、打包前未拉取/未提交代码卫士，重构打包类型→分发渠道→群机器人联动逻辑并优化窄屏布局。
- **v1.0.2 (Build 3)**：新增双版本 IPA 体积与权限 Diff 对比、真机 UDID 白名单核验、Pre/Post-Build 自定义脚本钩子与沙盒产物智能清理。
- **v1.0.1 (Build 2)**：新增 dSYM 符号表归档导出、历史 IPA 一键补传分发、`devicectl` 真机直装与团队配置脱敏导入导出。
- **v1.0.0 (Build 1)**：首个正式版本，支持原生/Flutter/RN 工程体检、自动/手动签名、多类型打包分发、群机器人通知与 IPA 静态体检仪。

---

## 隐私与开源协议

所有工程配置均保存在本地 `~/Library/Application Support/IPABuilder/`，敏感凭据采用本机硬件绑定密钥的 **AES-256-GCM 独立加密文件（`chmod 0600`）**安全托管，团队导出默认自动脱敏，无任何云端统计或上报。

本项目源码基于 [MIT License](LICENSE) 开源；内置开源字体遵循 SIL Open Font License 1.1，详见 [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md)。
