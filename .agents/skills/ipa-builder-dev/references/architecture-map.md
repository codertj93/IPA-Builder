# IPA-Builder 工程真实架构与技术约束

本文件记录当前代码库的**真实物理结构与编译约束**，防止开发过程中因猜测文件位置、Xcode 工程格式或 Swift 并发隔离设置导致的编译失败与幻觉。

---

## 1. Xcode 工程与编译环境事实

- **工程文件**：`IPABuilder/IPABuilder.xcodeproj/project.xcproj`
  - 使用 **Xcode 27 文件夹同步格式**（`{ "kind": "folder", "path": "IPABuilder", "target-membership": [ "IPABuilder" ] }`）。
  - **关键事实**：在 `IPABuilder/IPABuilder/` 下新增 `.swift` 文件会**自动加入编译 Target**，**不需要**也不应该去寻找或手改 `project.pbxproj`！
- **关键 Build Settings**：
  - `MACOSX_DEPLOYMENT_TARGET = 14.0`
  - `ENABLE_APP_SANDBOX = NO`（需要调用本机 `xcodebuild`、`git`、`security`、`xcrun devicectl`、`pod` 等开发工具链）
  - `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`
  - `SWIFT_APPROACHABLE_CONCURRENCY = YES`
  - `SWIFT_UPCOMING_FEATURE_MEMBER_IMPORT_VISIBILITY = YES`
  - `PRODUCT_BUNDLE_IDENTIFIER = com.ipabuilder.mac.IPABuilder`
- **Swift 并发与导入铁律**：
  1. 因为启用了 `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`，所有纯数据模型（`struct` / `enum`）和后台工具服务（`ShellRunner`、`ProjectScanner`、`BuildEngine`、`GitService`、`DistributionService`、`BotNotifierService`、`IPAInspectorService`、`DeviceInstallService`、`KeychainService`）**必须显式标注 `nonisolated`**（且数据模型遵循 `Sendable`）。
  2. 因为启用了 `MemberImportVisibility`，使用系统类型静态成员（如 `.json`、`.fileURL`、`SecItemAdd`、`NSWorkspace`）的每个文件**必须显式导入对应模块**（`import UniformTypeIdentifiers`、`import Security`、`import AppKit`），不可依赖传递导入。
  3. 在 `@Sendable` 回调中弱引用 `@MainActor` 对象时，先 `let weakStore = self` 再进入 `Task { @MainActor in weakStore?.xxx }`，避免 Swift 6 并发捕获警告。
  4. 复杂 SwiftUI 视图若遇到类型检查超时，拆分为独立的私有辅助方法（参考 `BuildWorkbenchView.packagingTypeCard(item:)`）。

---

## 2. 源码目录真实清单（`IPABuilder/IPABuilder/`）

### Models/
- `AppTheme.swift`：浅色/深色/跟随系统主题枚举与应用逻辑。
- `ProjectModels.swift`：`ProjectTechStack`、`PackagingType`、`SigningMode`、`ProvisioningProfileInfo`、`SigningIdentityInfo`、`XcodeDeveloperTeamInfo`、`DependencyStatus`、`GitCommitItem`、`GitRepositoryInfo`、`InfoPlistSummary`、`EntitlementSummary`、`BuildReadinessReport`、`BuildPreset`、`ProjectScanResult`、`IOSProjectRecord`（含向后兼容 `init(from:)`）、`ToolchainEnvironmentInfo`。
- `DistributionModels.swift`：`DistributionPlatform`（含 `supportedPlatforms(for:)` 与 `compatibility(with:)`）、`PgyerInstallType`、`DistributionProfile`（含 `configurationWarning` 与 `isConfigured`）、`BotPlatform`、`BotConfig`、`DistributionOutcome`、`BotNotificationOutcome`、`TeamConfigBundle`。
- `BuildModels.swift`：`IPANamingRule`、`BuildStage`、`BuildLogLevel`、`BuildLogLine`、`BuildStatus`、`BuildRequest`、`BuildRecord`（含 `dsymZipPath`/`dsymSizeBytes` 与向后兼容 `init(from:)`）。

### Services/
- `AppStore.swift`：`@Observable` 全局唯一状态中心（导航历史栈、项目管理、打包/签名/分发/机器人联动、Git 分支与打包前卫士、沙盒产物导出与智能清理、团队配置导入导出、Keychain + `state.json` 持久化）。支持 `AppStore(inMemoryOnly: true)` 供单元测试使用。
- `ShellRunner.swift`：带增强 `PATH`（含 Homebrew/rbenv/Xcode 工具链）、`ProcessCancellationBox` 取消控制、安全 `Pipe` 关闭的 `run` / `runShell` / `stream` 执行器。
- `ProjectScanner.swift`：原生 iOS / Flutter / React Native 全栈扫描、CocoaPods/SPM/本地 Frameworks 检测、`Info.plist` / `.entitlements` 解析、证书/描述文件/Xcode 账号团队读取、打包类型可用性与就绪度评估。
- `GitService.swift`：非交互式超时 `fetch`、工作区脏状态与 Merge/Rebase 中间态检测、本地/远程分支列表、带硬性守卫的 `switchBranch`（含显式 `stashFirst`）与安全 `pull --ff-only`。
- `BuildEngine.swift`：5 阶段打包引擎（环境检查/混编修复 → Pre-Build Hook → `xcodebuild archive` → 极速封装或 `-exportArchive` + `.dSYM.zip` 自动归档 → Post-Build Hook → 云端分发 → 群机器人推送）与 `BuildErrorAdvisor` 报错诊断。
- `DistributionService.swift`：蒲公英 v2、fir.im、TestFlight（`xcrun altool` + `.p8`）、自定义 Multipart HTTP 上传实现。
- `BotNotifierService.swift`：飞书（Interactive Card + HMAC-SHA256）、钉钉（ActionCard/Markdown + HMAC-SHA256）、企业微信、Slack、通用 Webhook 推送与模板渲染。
- `IPAInspectorService.swift`：任意 `.ipa` 静态解包体检（签名、描述文件、UDID 白名单、架构、包体积分布）与双版本 `IPADiffReport` 对比算法。
- `DeviceInstallService.swift`：基于 `xcrun devicectl` 的已连接真机发现与 IPA 直装（兼容 Xcode 15–27 设备 JSON 格式）。
- `KeychainService.swift`：单条目聚合 Keychain 凭证托管（`service: com.ipabuilder.mac.secrets`, `account: vault.v1`）、脱敏提取/回填与团队共享脱敏导出。
- `NotificationService.swift`：macOS 系统通知封装（带 `.app` Bundle 守卫，避免在 XCTest 无 Bundle 宿主下崩溃）。

### Views/
- `DesignComponents.swift`：`AppFont`、`HoverHighlightModifier`、`SurfaceCard`、`StatusPill`、`SectionHeaderRow`、`ProjectAppIconView`、`QRCodeImageView`、`ClipboardHelper`、`FormatHelper`。
- `MainWorkbenchView.swift`：`NavigationSplitView` 主骨架、原生后退/前进工具栏、全局拖拽导入（工程目录或 `.ipa`）、Toast、全局 `PreBuildGitAlertSheet` 挂载。
- `SidebarView.swift`：左侧品牌栏、工程切换列表、工作台导航与底部主题切换。
- `ProjectOverviewView.swift`：工程概览 Hero、就绪度与签名卡片、生态结构卡片、动态权限与能力、Git 提交历史与分支切换入口。
- `BuildWorkbenchView.swift`：左侧 Git 分支状态条 + 快捷方案 + 第一步打包类型 + 编译签名 + 第二步分发与机器人 + 更新说明 + 高级选项（含 Pre/Post Hooks）；右侧 5 阶段进度条 + 成功/失败卡片 + 实时日志控制台。
- `BuildHistoryView.swift`：多维筛选（工程范围/状态/类型）、搜索、智能清理入口、二次确认清空、补传分发弹窗、真机直装与 dSYM 导出。
- `IPAInspectorView.swift`：拖入体检、双版本 IPA Diff 对比卡片、已连接真机 UDID 一键核验、包体积 Top 分布与权限展示。
- `DistributionAndBotsView.swift`：分发渠道与办公群机器人草稿编辑（明确保存/还原/删除闭环 + 缺失项即时提示 + 机器人前置分发渠道引导）。
- `SettingsView.swift`：主题设置、沙盒产物库与智能清理、Keychain 与团队配置导入导出、工具链诊断、动态版本号展示。
- `DeviceInstallSheet.swift`、`VaultPruneSheet.swift`、`GitSheets.swift`：独立功能弹窗。

---

## 3. 持久化与兼容性约定

- 配置文件路径：`~/Library/Application Support/IPABuilder/state.json`
- 产物归档路径：`~/Library/Application Support/IPABuilder/Archives/<ProjectName>/`
- 持久化流程：`AppStore.persist()` 先调用 `KeychainService.extractAndRedact` 提取敏感字段写入 Keychain；若 Keychain 写入失败则自动降级为完整 JSON 原子写入，确保任何环境下用户配置零丢失。
- 单元测试**必须**使用 `AppStore(inMemoryOnly: true)`，禁止污染真实用户 `state.json` 与 Keychain。
