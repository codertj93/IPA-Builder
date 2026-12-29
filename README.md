<div align="center">

<img src="docs/assets/logo.png" width="124" height="124" alt="IPA Builder Logo" />

# IPA Builder

**原生 macOS 工艺 · 为 iOS 工程师打造的原生 Git 安全管理、工程体检、多类型 IPA 打包、真机调试与网络抓包一体化工作台**

[![Download macOS](https://img.shields.io/badge/Download-macOS%20DMG%20v1.8.1-0071E3?style=flat-square&logo=apple&logoColor=white)](https://github.com/codertj93/IPA-Builder/releases/download/v1.8.1/IPABuilder-v1.8.1-macOS.dmg)
[![macOS 14.0+](https://img.shields.io/badge/macOS-14.0%2B%20(Universal)-10B981?style=flat-square)](https://github.com/codertj93/IPA-Builder/releases/latest)
[![SwiftUI](https://img.shields.io/badge/SwiftUI-Native-F05138?style=flat-square&logo=swift&logoColor=white)](https://developer.apple.com/xcode/swiftui/)
[![License](https://img.shields.io/badge/License-MIT-6366F1?style=flat-square)](LICENSE)

</div>

---

## 产品功能演示（1080p · 配乐版）

https://github.com/user-attachments/assets/90930d11-b890-4b6a-bdad-ea338010eefb

---

## 核心能力

> **v1.8.1 启动修复**　若 v1.8.0 在升级旧配置时闪退，请直接安装 [v1.8.1](docs/release-notes/v1.8.1.md)，无需删除配置或保险箱。
>
> **v1.8.0 升级与安全提示**：本版本起，本地构建与云端上传/通知彻底解耦，CLI 与 URL Scheme 请求仅创建桌面待审工作台，构建、分发与通知均需在桌面逐项确认；首次从旧版本升级时自动创建同代受限备份以支持安全回退。详见 [v1.8.0 发布说明与回退指南](docs/release-notes/v1.8.0.md)。

- **原生 Git 源码安全管理面板**：完整覆盖仓库初始化与克隆（信任预览、独占暂存目录、磁盘空间检查与受限残留清理）、远端读写端核验（HTTPS 与受控 SSH 均支持只读/Fetch/克隆，生产原子推送要求支持 `--receive-pack` 约束的受控 SSH 远端，当前版本不启用 HTTPS 推送）、多 worktree 占用租约锁、工作区/暂存区双栏逐文件与按块暂存、标签与按 OID 精准贮藏管理、反向提交、冲突备份与双确认中止恢复；推送前执行唯一写端校验、`--force-with-lease` 旧值原子比较与快进双约束，丢回执时保留待核对账本并支持「核对写端」与双确认人工结案。
- **工程环境预检、多工程有序构建模板与队列（`⌘⇧Q`）**：支持原生 iOS / Flutter / React Native 工程扫描与主应用/扩展（含嵌套扩展与 `project.xcproj`）手动签名能力核验，拦截高危 `xcodebuild` 覆盖参数并支持就地修复；支持跨工程有序构建模板（副本预检、差异提示、失效重绑、按序入队）与批量队列（入队/出队双核输入与工具链摘要、失败还原、中断恢复）。
- **构建隔离缓存、「交付核验」模式与历史归档重导**：日常增量采用三态持久化隔离缓存，不触碰 Xcode 共享 DerivedData；交付前可切换「交付核验」模式，以只读工程副本、独立生成目录与全新 DerivedData 隔离构建并输出可审计的来源与产物摘要；支持保留 `.xcarchive` 仅重新签名导出（严格父记录与摘要继承），按工程隔离保存并校验产物。
- **多渠道独立基线、旧记录受控补传与 TestFlight 驾驶舱**：v1.8.0 将本地构建与外部外发彻底解耦，对**新归档及重导产物（带来源证据记录）**当前保守暂停自动上传、IPA 补传与 dSYM 上传（待真实环境归档读取闭包与外发专项验证完成后开放）；**升级前既有的历史旧记录**支持经桌面逐目标审批补传至蒲公英 / fir.im / **私有云 HTTPS OTA（OSS / COS / R2 / S3 SigV4 自动生成 `manifest.plist`）** / 自定义 HTTP（TestFlight 新包上传当前暂停），并支持补发 5 大群机器人与多邮箱 SMTP 通知及旧记录 5 平台 dSYM 上传；按渠道维护独立比较基线与手选提交范围草稿，**TestFlight 驾驶舱**用于经桌面逐项审批管理 App Store Connect 中**已有云端构建**（账号/Bundle ID 代次隔离、完整分页与逐组可用性只读对账、出口合规声明、逐语言测试说明与外测审核），与新包上传分属两条独立链路。
- **独立「网络抓包工作台」（`⌘⇧N`）与 17 语言模型生成器**：纯 Swift `Network.framework` 共享异步连接池 + 背压流控代理引擎，内存 DER 零子进程签发单域名 X.509 证书（零钥匙串弹窗），支持局域网真机免 USB 扫码配置、本机/模拟器系统代理一键托管、HTTPS 明文解码、实时断点（Breakpoints）、本地 Mock、Map Remote、弱网限速、会话快照与批量接口 Diff、SSE/WebSocket 解析、请求重发、纯本地 JWT 解码与脱敏 HAR 1.2 导入导出；内置支持 JSON/XML 的 17 语言 × 40 框架模型生成器。
- **全页式「真机工作台」（`⌘⇧D`）、USB 原生实况与有线桌面操控**：基于原生 IOKit Apple USB 硬件热插拔零轮询监听，内置 **USB 原生实况画面（VideoToolbox 零拷贝 + 全屏查看 + 按需 Mac 音频回放）** 与 **有线桌面操控（iOS 17+）**；支持多机快切、并发批量装机、UDID 云端授权与准入矩阵、沙盒文件浏览、纯 AppKit `NSTableView` 应用管理、截屏灯箱、`.ips` 崩溃日志、描述文件管理与设备登记表导出。
- **IPA 体检仪 2.0 与深度重签名工作台（`⌘4`）**：5 页签深度剖析（总览 / 包体分析 / 提审与安全 / 签名与 SDK / 包内探索），支持真机装机兼容预检、Treemap 体积分布、`Assets.car` 图集穿透、`PlugIns/*.appex` 与 `PrivacyInfo.xcprivacy` 提审自检、敏感密钥扫描、`codesign --verify --strict` 验签、资产提取与多扩展一键重签名。
- **Apple 精工液态玻璃美学、安全凭据托管与原生 CLI 集成**：**Obsidian Glass Studio × Warm Ceramic** 双模式设计系统、8 张 2K Retina 原创工作室壁纸、小白 3 步打包向导（`⌘⇧W`）、全局快捷命令面板（`⌘K`）、演示隐私遮蔽（`⌘⇧P`）与本机 AES-256-GCM 独立加密保险箱（`0700`/`0600` 原子落盘、零明文临时凭据文件、日志全链路脱敏）。

---

## 界面预览

<table>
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

### 直接下载安装包（推荐）
- **macOS 通用版（Apple Silicon & Intel，macOS 14.0+）**：
  👉 前往 [GitHub Releases（含 `.dmg` / `.zip` 与 `SHA256SUMS.txt`）](https://github.com/codertj93/IPA-Builder/releases/latest) 下载，或直接获取 [IPABuilder-v1.8.1-macOS.dmg](https://github.com/codertj93/IPA-Builder/releases/download/v1.8.1/IPABuilder-v1.8.1-macOS.dmg) / [IPABuilder-v1.8.1-macOS.zip](https://github.com/codertj93/IPA-Builder/releases/download/v1.8.1/IPABuilder-v1.8.1-macOS.zip)
- 双击 `.dmg` 将 **IPA Builder** 拖入 `Applications` 即可使用。
  > 首次打开如提示「无法验证开发者」（开源未公证应用正常提示），可在「系统设置 → 隐私与安全性」点击 **仍要打开**，或在终端执行：`xattr -cr "/Applications/IPA Builder.app"`。

### 命令行集成（`ipabuilder` CLI）
可在应用设置中安装 `ipabuilder` 命令行包装脚本（所有构建、分发与通知均在桌面逐项确认执行）：

```bash
ipabuilder build [--project <name>] [--preset <lane>]   # 打开桌面待审构建工作台
ipabuilder inspect <existing/path/to/app.ipa>           # 在 IPA 体检仪中打开指定安装包
ipabuilder resign <existing/path/to/app.ipa>            # 打开指定安装包的重签名工作台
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

- **[v1.8.1 (Build 18)](docs/release-notes/v1.8.1.md)**　修复旧配置启动崩溃，保留升级确认和同代备份，避免确认并成功保存后重复提示。
- **[v1.8.0 (Build 17)](docs/release-notes/v1.8.0.md)**：新增原生 Git 源码安全管理面板（初始化/克隆、双栏按块暂存、多 worktree 租约锁、冲突备份与双确认中止、原子推送与丢回执对账结案）、跨工程有序构建模板与队列输入/工具链双核校验、「交付核验」只读副本隔离构建与历史来源摘要、多渠道独立基线与手选提交范围草稿、TestFlight 驾驶舱代次隔离与逐组对账、本地构建与外发解耦的桌面分段审批，并全面升级凭据托管（Webhook URL 与 ASC Issuer ID 入加密库、`0700`/`0600` 原子落盘、匿名管道/内存流式上传、全链路日志脱敏）及主线程并发 I/O 隔离。
- **[v1.7.0 (Build 16)](docs/release-notes/v1.7.0.md)**：预览 Build 号策略，改进签名预检、历史归档重导、产物校验和失败重试，优化窄窗口操作与长日志刷新。
- **v1.6.0 (Build 15)**：全局性能与稳定性架构重构——以共享异步背压代理池、纯 Swift 内存 X.509 叶子证书、2,000 条记忆化缓存与两阶段异步语法高亮全面提速网络抓包；新增**实时请求/响应断点（Breakpoints）**、**四步连通性实证诊断**、**纯内存会话快照与批量接口 Diff**及**严格白名单异常摘要直推办公群**；落地**三态持久化隔离构建缓存**（租约锁保护且不触碰 Xcode 共享 DerivedData）与**双层内容摘要热扫描缓存**；新增**「编完即装 + 聚焦抓包」快捷流**、**编译耗时同条件同比洞察与就地自愈**、签名三态防误改投、构建长日志脱敏外置归档与保险箱跨代配对校验，并升级 `⌘K` 全域中枢与侧边栏辅助工具精简定制。
- **v1.5.1 (Build 14)** 改进抓包详情布局和握手异常提示，支持就地生成模型、粘贴 JSON 或 XML、保留草稿和同时预览 Objective-C 双文件。
- **v1.5.0 (Build 13)**：新增独立原生 **「网络抓包工作台」（`⌘⇧N`）**（纯 Swift `Network.framework` 代理引擎、扫码免 USB 配置、纯内存 `SecIdentity` 零弹窗 HTTPS 解码、本机/模拟器系统代理一键托管与退出自动还原、本地 API Mock / Map Remote / 弱网限速 / SSE 流式转发 / WebSocket 帧解析 / 请求重发 / 双请求 Diff / 纯本地 JWT 解码 / 脱敏 HAR 1.2 导入导出）与 **17 语言 × 40 框架 JSON 模型生成器**（协议化 Builder 引擎，覆盖 Swift 7 大框架、OC 4 大框架双文件预览、Kotlin、Flutter/Freezed、鸿蒙 ArkTS、TS/Zod、Java/FastJSON2/Record、Go、Python、Rust、C#、C++、PHP、Ruby、Protobuf 与 JSON Schema，支持同构类去重与按类型拆分导出）；新增多工程批量导入与有界侧边栏快切浮层、全局活动中心、TestFlight 驾驶舱与真机 UDID 一键云端授权、Universal Links 校验、多受众发版说明与版本增量归因报告，并完成全站 UI 细节精修、文案规范化与开源领域化模块重构。
- **v1.4.0 (Build 12)**：全面聚焦性能与稳定性深度治理——修复现代 USB 真机空闲隧道误判锁屏问题，拆分「待确认 / 已锁屏 / 就绪」状态并精简为单一「操控手机 / 退出操控」开关，杜绝丢回执手势重复执行；优化历史分组（3,000 条 P95 降至 17.6 ms）、缓存页热切页（Release 中位数提速 18.3%）并根治系统外观通知高 CPU 重复重绘；沙盒智能清理改异步预览并保护共享产物，加固 `state.json` 与 `.secrets.vault` 防覆盖回滚、`BotConfig` 弹性解码、删除工程草稿隔离、子进程管道与临时钥匙串安全清理，以及全站弹窗深浅色一致性。
- **v1.3.0 (Build 11)**：新增真机工作台 **USB 原生实况画面（VideoToolbox 零拷贝、全屏查看与按需 Mac 音频回放）** 及 **有线桌面操控（持久长连接、点按/拖动/触控板滚动/Mac 键盘输入/多任务与音量键）**；升级设备概览 2.0、多设备搜索目录、本机工程 UDID 准入矩阵与沙盒浏览器，彻底修复热插拔换机与多机隔离串数问题；以纯 AppKit `NSTableView` 与原生 `NSTextView` 重写应用列表与 50,000 行日志终端，全面落地响应式构建布局、统一高级构建选项与全站主题/无障碍细节精修。
- **v1.2.0 (Build 10)**：新增全页式「真机工作台」（IOKit USB 硬件热插拔零轮询监听、多机独立切换与并发批量装机、应用管理、全屏 1:1 截屏灯箱、`.ips` 崩溃日志、描述文件管理与 Apple 设备登记表 TSV 导出）、IPA 体检仪 2.0（5 页签深度分析、真机装机兼容预检、Treemap 体积分布、`Assets.car` 穿透与可量化瘦身清单、`PlugIns/*.appex` 与隐私清单/密钥防泄露扫描、资产一键提取及重签 2.0）、小白 3 步打包向导与专家工程治理（多 Xcode 绑定、环境色标、内测角标水印、`.ipabuilder.json` 构建配方）、私有云 S3 SigV4 HTTPS OTA 分发、TestFlight 云端状态追踪、AES-256-GCM 团队签名保险箱与 CLI/URL Scheme 自动化；全面落地全宽对称 Bento 布局、白天/夜间原子主题同步与有界 LRU 图像缓存引擎。
- **v1.1.0 (Build 9)**：里程碑级视觉重塑与 120Hz 原生性能架构升级——全面落地 **Obsidian Glass Studio × Warm Ceramic** 双模式设计系统、内置 8 张 2K Retina 原创工作室壁纸（默认旗舰「曜石暖瓷」0% GPU 静帧）与 3×2 壁纸画廊、全站 Apple 精工立体风图标体系与 3D 磨砂玻璃主视觉、5 阶段流光连接轨流水线、居中 `⌘K` 工具栏胶囊、App Icon 主色环境光晕与流光骨架屏；**产物与历史新增按日期 / 语义化版本号智能折叠分组**（默认按日期分组）；重构原生 AppKit 分离式 Tab 缓存宿主（`AppKitDetachedTabHost`）并严格隔离主窗口/工具栏/侧边栏状态与异步磁盘 I/O，侧边栏切页速度提升 5×～12×。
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

所有工程配置均保存在本地 `~/Library/Application Support/IPABuilder/`（目录权限 `0700`，状态与保险箱文件权限 `0600`），敏感凭据（含群机器人完整 Webhook URL、App Store Connect Issuer ID、各平台 API Key/Token 与 SMTP 密码）采用本机硬件绑定密钥的 **AES-256-GCM 独立加密文件**安全托管，团队导出默认自动脱敏，实时/归档/导出日志全链路清洗，无任何云端统计或上报。

本项目源码基于 [MIT License](LICENSE) 开源；内置开源字体遵循 SIL Open Font License 1.1，详见 [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md)。
