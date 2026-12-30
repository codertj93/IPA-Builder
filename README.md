<div align="center">

<img src="docs/assets/logo.png" width="124" height="124" alt="IPA Builder Logo" />

# IPA Builder

**原生 macOS SwiftUI 工艺 · 面向 iOS 工程师的代码仓库、工程体检、多类型 IPA 打包分发、真机调试与网络抓包一体化工作台**

[![Download macOS](https://img.shields.io/badge/Download-macOS%20DMG%20v1.9.0-0071E3?style=flat-square&logo=apple&logoColor=white)](https://github.com/codertj93/IPA-Builder/releases/download/v1.9.0/IPABuilder-v1.9.0-macOS.dmg)
[![macOS 14.0+](https://img.shields.io/badge/macOS-14.0%2B%20(Universal)-10B981?style=flat-square)](https://github.com/codertj93/IPA-Builder/releases/latest)
[![SwiftUI](https://img.shields.io/badge/SwiftUI-Native-F05138?style=flat-square&logo=swift&logoColor=white)](https://developer.apple.com/xcode/swiftui/)
[![License](https://img.shields.io/badge/License-MIT-6366F1?style=flat-square)](LICENSE)

</div>

---

## 产品演示（1080p）

https://github.com/user-attachments/assets/90930d11-b890-4b6a-bdad-ea338010eefb

---

## 核心能力

- **原生「代码仓库（Git）」工作台（`⌘2`）**
  覆盖「变更与提交 / 分支与远端 / 提交历史 / 贮藏与标签」四大视图。支持文件级与 Hunk 代码块级暂存、双行号红绿 Diff、冲突就地裁决（Ours / Theirs）、HTTPS & SSH 同步、安全切分支自动重扫工程，以及选择任意提交区间一键生成打包更新说明。
- **一站式 iOS 工程体检与自动化打包分发（`⌘3`）**
  支持原生 iOS / Flutter / React Native 工程与多 App Extensions 签名预检，采用独立隔离缓存（不触碰 Xcode 共享 DerivedData）与多任务批量队列（`⌘⇧Q`）。一键打通 **Archive → IPA 导出 → 云端分发（蒲公英 / fir.im / TestFlight / S3 OTA / 自定义 HTTP）→ 5 平台 dSYM 上传 → 群机器人与邮件通知**，并支持保留 `.xcarchive` 仅重签导出与历史产物补传。
- **TestFlight 云端驾驶舱**
  接入 App Store Connect API，无需打开网页即可追踪构建处理状态、同步测试说明（What's New）、处理出口合规并关联 Beta 测试组。
- **真机工作台与 USB 原生实况（`⌘⇧D`）**
  基于 IOKit 硬件热插拔零轮询识别多台真机，支持 **USB 原生实况投屏与有线桌面操控（iOS 17+）**、批量直装 IPA、UDID 云端授权、沙盒文件浏览、应用管理、截屏灯箱与 `.ips` 崩溃日志。
- **独立「网络抓包工作台」（`⌘⇧N`）与 17 语言模型生成器**
  纯 Swift 原生代理引擎，支持免 USB 扫码抓包、HTTPS 明文解码、实时断点、本地 Mock、Map Remote、弱网限速、会话对比与脱敏 HAR 导出；内置支持 JSON / XML 的 17 语言 × 40 框架模型生成器。
- **IPA 体检仪 2.0 与深度重签名（`⌘5`）**
  5 页签深度分析（总览 / 包体分析 / 提审与安全 / 签名与 SDK / 包内探索），支持真机装机兼容预检、Treemap 体积分布、`Assets.car` 图集与隐私清单自检、敏感密钥扫描及多扩展一键重签名。

---

## 界面预览

<table>
  <tr>
    <td width="50%" align="center">
      <b>原生代码仓库（Git）工作台 · 块级暂存与红绿 Diff（夜间）</b><br/><br/>
      <img src="docs/assets/screenshot_git_dark.png" alt="代码仓库工作台" width="100%" />
    </td>
    <td width="50%" align="center">
      <b>代码仓库提交历史 · 单文件差异与区间发版日志（白天）</b><br/><br/>
      <img src="docs/assets/screenshot_git_history_light.png" alt="代码仓库提交历史" width="100%" />
    </td>
  </tr>
  <tr>
    <td width="50%" align="center">
      <b>网络抓包工作台 · HTTPS / 实时断点 / Mock / 会话 Diff（夜间）</b><br/><br/>
      <img src="docs/assets/screenshot_network_dark.png" alt="网络抓包工作台" width="100%" />
    </td>
    <td width="50%" align="center">
      <b>多语言模型生成器 · JSON 与 XML（夜间）</b><br/><br/>
      <img src="docs/assets/screenshot_model_generator_dark.png" alt="多语言 JSON 模型生成器" width="100%" />
    </td>
  </tr>
  <tr>
    <td width="50%" align="center">
      <b>工程概览（白天 · 全宽对称 Bento 布局）</b><br/><br/>
      <img src="docs/assets/screenshot_overview_light.png" alt="工程概览" width="100%" />
    </td>
    <td width="50%" align="center">
      <b>打包与实时日志工作台（夜间 · 曜石暖瓷）</b><br/><br/>
      <img src="docs/assets/screenshot_build_dark.png" alt="打包与实时日志" width="100%" />
    </td>
  </tr>
  <tr>
    <td width="50%" align="center">
      <b>真机工作台 · 硬件热插拔与直装排障（夜间）</b><br/><br/>
      <img src="docs/assets/screenshot_devices_dark.png" alt="真机工作台" width="100%" />
    </td>
    <td width="50%" align="center">
      <b>IPA 体检仪 2.0 · 5 页签深度审计（白天）</b><br/><br/>
      <img src="docs/assets/screenshot_inspector_light.png" alt="IPA 体检仪 2.0" width="100%" />
    </td>
  </tr>
  <tr>
    <td width="50%" align="center">
      <b>IPA 产物库 · 日期/版本分组与趋势图表（夜间）</b><br/><br/>
      <img src="docs/assets/screenshot_history_dark.png" alt="产物库与构建趋势" width="100%" />
    </td>
    <td width="50%" align="center">
      <b>证书与描述文件管家 + 悬浮控制条（夜间）</b><br/><br/>
      <img src="docs/assets/screenshot_signing_dark.png" alt="证书与描述文件管家" width="100%" />
    </td>
  </tr>
  <tr>
    <td width="50%" align="center">
      <b>小白 3 步打包向导 · 零门槛交付体验（白天）</b><br/><br/>
      <img src="docs/assets/screenshot_wizard_light.png" alt="小白 3 步打包向导" width="100%" />
    </td>
    <td width="50%" align="center">
      <b>外观主题与 2K 工作室壁纸画廊（白天）</b><br/><br/>
      <img src="docs/assets/screenshot_settings_light.png" alt="外观与主题设置" width="100%" />
    </td>
  </tr>
</table>

---

## 下载与使用

### 安装包下载（macOS 14.0+ · Apple Silicon & Intel 通用版）
- 前往 [GitHub Releases](https://github.com/codertj93/IPA-Builder/releases/latest) 下载，或直接获取 [IPABuilder-v1.9.0-macOS.dmg](https://github.com/codertj93/IPA-Builder/releases/download/v1.9.0/IPABuilder-v1.9.0-macOS.dmg) / [IPABuilder-v1.9.0-macOS.zip](https://github.com/codertj93/IPA-Builder/releases/download/v1.9.0/IPABuilder-v1.9.0-macOS.zip)。
- 双击 `.dmg` 将 **IPA Builder** 拖入 `Applications` 即可使用。
  > 开源未公证应用首次打开若提示「无法验证开发者」，可在「系统设置 → 隐私与安全性」点击 **仍要打开**，或执行：`xattr -cr "/Applications/IPA Builder.app"`。

### 命令行集成（`ipabuilder` CLI）
在「环境与设置」中一键安装命令行工具后，可直接从终端触发常用工作流：

```bash
ipabuilder build [--project <name>] [--preset <lane>]   # 触发指定工程/构建方案打包
ipabuilder inspect <path/to/app.ipa>                    # 打开 IPA 体检仪分析安装包
ipabuilder resign <path/to/app.ipa>                     # 打开重签名工作台
ipabuilder devices                                      # 打开真机工作台
ipabuilder theme <system|light|dark>                    # 切换外观主题
```

### 从源码编译
```bash
git clone https://github.com/codertj93/IPA-Builder.git
cd IPA-Builder
open IPABuilder/IPABuilder.xcodeproj
```

---

## 更新日志

- **[v1.9.0 (Build 19)](docs/release-notes/v1.9.0.md)**：彻底移除启动升级弹窗与 v1.8.x 冗余审批阻断，全面恢复一键「构建 → 分发 → dSYM → 通知」与 CLI 自动化闭环，并重塑推出原生一级「代码仓库（Git）」工作台。
- **[v1.8.1 (Build 18)](docs/release-notes/v1.8.1.md)**：修复 v1.8.0 旧配置升级启动崩溃问题。
- **[v1.8.0 (Build 17)](docs/release-notes/v1.8.0.md)**：升级本机 AES-256-GCM 凭据加密保险箱（`0700`/`0600` 原子落盘、全链路日志脱敏）与工程高危编译覆盖参数自检。
- **[v1.7.0 (Build 16)](docs/release-notes/v1.7.0.md)**：新增 Build 号递增预览，优化签名预检、历史归档重导、产物校验与窄窗口操作体验。

<details>
<summary>查看早期版本历史（v1.0.0 – v1.6.0）</summary>

- **v1.6.0 (Build 15)**：网络抓包引擎性能优化，新增实时断点、会话快照 Diff、三态持久化隔离构建缓存、编译耗时同比与「编完即装 + 聚焦抓包」快捷流。
- **v1.5.1 (Build 14)**：优化抓包详情排版与握手异常提示，模型生成器新增 XML 支持与 Objective-C 双文件预览。
- **v1.5.0 (Build 13)**：新增原生「网络抓包工作台」（`⌘⇧N`）与 17 语言 × 40 框架模型生成器，新增 TestFlight 驾驶舱与真机 UDID 云端授权。
- **v1.4.0 (Build 12)**：真机操控状态机重构，优化历史列表与缓存切页性能，加固加密配置防覆盖与弹窗深浅色一致性。
- **v1.3.0 (Build 11)**：真机工作台新增 USB 原生实况画面（VideoToolbox 零拷贝）与有线桌面操控（iOS 17+），重构原生 AppKit 应用列表与日志终端。
- **v1.2.0 (Build 10)**：新增全页式「真机工作台」、IPA 体检仪 2.0、小白 3 步打包向导、私有云 S3 OTA 分发与 CLI/URL Scheme 集成。
- **v1.1.0 (Build 9)**：落地 Obsidian Glass × Warm Ceramic 双模式液态玻璃设计系统、8 张 2K 工作室壁纸、产物库日期/版本分组与分离式 Tab 缓存架构。
- **v1.0.7 (Build 8)**：新增 5 平台 dSYM 自动上传与历史补传、结构化构建失败诊断、原生深度 IPA 重签名与崩溃日志符号化。
- **v1.0.6 (Build 7)**：新增多任务批量打包队列、全局悬浮构建条、证书与描述文件管家与单工程包体/耗时趋势图。
- **v1.0.5 (Build 6)**：新增多邮箱 SMTP 通知、真机 6 维准入直装、本机 AES-256-GCM 独立加密保险箱、智能变更说明与 `⌘K` 命令面板。
- **v1.0.4 (Build 5)**：增强多 Target App Extensions 手动签名匹配、生成式 `INFOPLIST_KEY_*` 解析与 DerivedData 锁冲突自愈。
- **v1.0.3 (Build 4)**：新增 Git 分支安全切换（未提交阻断 / Stash 暂存）与打包前代码卫士。
- **v1.0.2 (Build 3)**：新增双版本 IPA 体积与权限 Diff、UDID 白名单核验、Pre/Post-Build 脚本钩子与沙盒智能清理。
- **v1.0.1 (Build 2)**：新增 dSYM 归档导出、历史 IPA 补传分发、`devicectl` 真机直装与团队配置脱敏导入导出。
- **v1.0.0 (Build 1)**：首个正式版本，支持原生/Flutter/RN 工程体检、签名配置、多类型 IPA 打包分发与群机器人通知。

</details>

---

## 隐私与开源协议

所有配置仅保存在本地 `~/Library/Application Support/IPABuilder/`（目录 `0700` / 文件 `0600`），敏感凭据统一托管于本机硬件绑定密钥的 **AES-256-GCM 加密保险箱**，日志与团队配置导出全程自动脱敏，无任何云端统计或数据上报。

本项目源码遵循 [MIT License](LICENSE) 开源；内置开源字体遵循 SIL OFL 1.1，详见 [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md)。
