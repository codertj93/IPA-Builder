# IPA-Builder 产品领域因果规则与不变量

以下规则是经过多轮深度产品复盘确立的**硬性领域不变量**，任何迭代都不得破坏。

---

## 1. 核心因果链：打包类型 → 签名要求 → 分发模式 → 群机器人

整个打包工作台严格遵循单向因果逻辑，杜绝选项矛盾与“点了打包最后才失败”：

### 1.1 打包类型（第一步）与前置门禁
- 支持 4 种严格单选类型：`Development`、`Ad-Hoc`、`TestFlight`、`Enterprise`。
- 可用性由 `ProjectScanner.evaluatePackagingTypes(...)` 基于以下来源实时判定：
  - 本机钥匙串有效证书（`security find-identity -v -p codesigning`）
  - 本地描述文件（`~/Library/Developer/Xcode/UserData/Provisioning Profiles` 与 `~/Library/MobileDevice/Provisioning Profiles`）
  - Xcode 已登录开发者团队（`~/Library/Preferences/com.apple.dt.Xcode.plist` 中的 `IDEProvisioningTeamByIdentifier` / `IDEProvisioningTeams`）：**Xcode 13+ 付费开发者账号在 Automatic 模式下支持云端自动托管签名（Cloud Managed Signing），即使本机钥匙串暂无 Apple Distribution 私钥，也应判定为支持 `Ad-Hoc` 与 `TestFlight`；个人免费账号（`isFreeProvisioningTeam == true`）仅支持 `Development`，严禁开放 `Ad-Hoc` / `TestFlight`。**
- **强门禁**：若当前选中的打包类型不可用（`canPackage == false`）或工程存在其他阻断项（`!readiness.canBuild`），**「开始打包」按钮必须严格禁用**，并在打包类型卡片下方展示清晰原因与一键修复/切回操作。
- **手动签名自动匹配**：切换至手动签名或切换打包类型时，`AppStore.autoMatchManualSigning` 必须按目标类型（`Development` 配开发证书与 Development 描述文件；其余配 Distribution 证书与对应类型描述文件）并校验 `bundleIdentifier` 匹配度自动挑选最佳本地证书与未过期描述文件。

### 1.2 分发模式（第二步，完全可选）
- **打包与分发必须解耦**：无论选择哪种打包类型、无论是否配置了分发渠道，**「仅本地打包（不上传）」始终可用且为安全默认态**，绝不阻断本地打包。
- **严格按打包类型过滤分发平台**（`DistributionPlatform.supportedPlatforms(for:)`）：
  - `TestFlight` 打包：**仅允许且仅展示**「仅本地打包（不上传）」与 `TestFlight`（App Store Connect API），**严禁出现**蒲公英、fir.im、自定义 HTTP。
  - `Development` / `Ad-Hoc` / `Enterprise` 打包：**仅允许且仅展示**「仅本地打包（不上传）」与 `蒲公英` / `fir.im` / `自定义 HTTP`，**严禁出现** `TestFlight`。
- **单选互斥**：单次打包产物仅对应唯一分发目标（`selectedDistributionID: UUID?`），禁止同时勾选多个云端上传平台。
- **绝不擅自替用户勾选云端上传**：
  - 跨体系切换打包类型（如 `Ad-Hoc + 蒲公英` → `TestFlight`，或 `TestFlight + TF` → `Ad-Hoc`）时，**必须安全回退为 `nil`（「仅本地打包（不上传）」）**，由用户按需主动勾选上传。
  - 若原本就是「仅本地打包」，切换任何打包类型都继续保持「仅本地打包」。
  - 仅在同属内测体系切换（如 `Development` ↔ `Ad-Hoc`）且原渠道兼容时保留原渠道。
- **防幽灵状态**：分发渠道被停用、删除或参数不再完整时，立即通过 `sanitizeDistributionSelection` 从关联工程解绑，确保界面永远不会出现“所有单选项都未高亮”的幽灵状态。
- **配置项深度校验（`DistributionProfile.configurationWarning`）**：
  - 蒲公英：校验非空 API Key；若选「密码安装」，**必须校验密码非空**。
  - TestFlight：校验 Key ID、Issuer ID、`.p8` 路径非空且 **`.p8` 文件在磁盘真实存在**；勾选 TestFlight 上传时，打包前同步校验本机 `xcrun altool` 存在。
  - 自定义 HTTP：校验合法 `http(s)` URL 与有效 `host`。

### 1.3 群机器人通知（强依赖云端分发渠道）
- **核心原理**：iOS 系统无法通过飞书 / 钉钉 / 企业微信聊天附件直接安装 `.ipa`，群机器人推送的是**「富文本通知卡片 + 分发平台生成的 iOS 在线安装链接」**（或 TestFlight 提审通知）。
- **强依赖约束**：
  - 打包工作台：当选「仅本地打包（不上传）」时，群机器人选项必须锁定禁用并说明原因；`AppStore.effectiveSelectedBots(for:)` 返回空数组，绝不向群里发送无安装链接的残缺卡片。
  - 分发与机器人配置页：允许提前配置机器人 Webhook，但若尚未配置任何有效分发渠道，顶部必须展示醒目前置说明并提供「先去配置分发渠道 →」一键跳转。
  - 构建历史页：仅对已成功上传至云端分发平台（有下载链接或 TestFlight 成功记录）的历史记录启用「群通知」重发；仅本地归档记录禁用并引导点击「补传分发」。

---

## 2. Git 分支管理与打包前代码卫士不变量

1. **切换分支强阻断（UI + `GitService` 服务层双重防线）**
   - 存在任何未提交代码（`git status --porcelain` 非空，含已修改、已暂存与未跟踪文件）时，**严禁直接切换分支**。
   - 仓库处于 `MERGE_HEAD` / `rebase-merge` / `rebase-apply` / `CHERRY_PICK_HEAD` / `REVERT_HEAD` 中间态，或当前工程正在打包中时，**全面锁定分支切换**。
   - 安全出口：仅支持「打开终端处理」或由用户显式二次确认「暂存修改并切换」（执行 `git stash push -u` 并在切换前复检工作区干净，绝不静默丢弃代码）。
2. **切分支 / 拉取后必须全量重扫**
   - 切换分支或拉取最新代码成功后，**必须**调用 `rescanProject(id:afterBranchChange: true)`：不带旧分支 Scheme/Configuration 假设重新扫描工程，重算打包类型可用性、Scheme、Configuration、按新 Bundle ID 匹配手动签名、清洗分发渠道，并清空旧分支残留的更新说明草稿与旧报错状态。
3. **打包前实时代码卫士**
   - 点击「开始打包」或 `⌘B` 时，对 Git 仓库自动执行 `GitService.preBuildCheck`（带 `GIT_TERMINAL_PROMPT=0` 与 4.5s 超时保护的 `git fetch --prune` + 实时工作区检查）。
   - 检测到**远端未拉取提交（`behindCount > 0`）**、**本地未提交修改**或 **Merge/Rebase 中间态**时，必须弹出 `PreBuildGitAlertSheet` 提醒，支持工作区干净时一键安全快进拉取（`git pull --ff-only`，绝不做脏合并），或由用户明确知情后点击「仍按当前本地代码继续打包」。

---

## 3. 真机安装与产物库不变量

- **真机安装**：基于 Xcode 原生 `xcrun devicectl`（同时兼容 Xcode 27+ `properties.{hardware,device,connection}` 与 Xcode 15–26 旧版 JSON 字段）；对 App Store / TestFlight 签名包主动警告并禁止侧载安装。
- **沙盒产物归档**：IPA 与同名 `.dSYM.zip` 统一归档在 `~/Library/Application Support/IPABuilder/Archives/<Project>/`，绝不污染业务源码仓库；删除记录并清理文件或执行智能清理（`VaultPrunePolicy`）时同步清理 `.ipa` 与 `.dSYM.zip`。
- **自定义脚本钩子**：`preBuildScript` 失败中止编译；`postBuildScript` 在 IPA 与 dSYM 归档后执行（注入 `$IPA_BUILDER_IPA_PATH`、`$IPA_BUILDER_DSYM_PATH` 等环境变量），后置脚本失败仅警告，**绝不丢弃已成功归档的 IPA 与 dSYM**。

---

## 4. dSYM 符号表上传：严格 Bundle ID 应用级隔离不变量

与账号级分发渠道（蒲公英 / TestFlight）或团队级机器人不同，主流崩溃监控 SDK（Bugly App ID / Sentry Project / 友盟 AppKey / Firebase `GoogleService-Info.plist`）均与**单个 iOS App 的 `Bundle ID` 一一绑定**，绝不允许将 A 应用的 `.dSYM` 上传到 B 应用的符号表通道：

1. **配置层强约束与同工程同平台唯一性（`DSYMUploadConfig`）**：
   - 严禁让用户手打 `Bundle ID`：配置页必须通过**直接关联已导入的 iOS 工程**自动锁定 `boundProjectID` 与 `boundBundleID`（`bugly` / `sentry` / `umeng` 及指定 plist 的 `firebase` 均强制要求关联工程）。
   - **同工程同平台唯一性**：同一个工程（或同一 `Bundle ID` / 全局槽位）下，同一种符号表上传平台（如腾讯 Bugly）**最多只能存在 1 份配置**；在新建菜单、下拉切换、`AppStore.addDSYMUploadConfig`/`updateDSYMUploadConfig` 以及团队配置合并全链路强制去重，绝不允许同一工程出现多份 Bugly 配置。
   - 仅「自动探测当前工程 plist 的 `firebase`」与「按 `bundleId` 路由的 `customHTTP`」允许选择全局通用模式；Firebase 选择本地 plist 文件时自动解析其中 `BUNDLE_ID` 并关联对应工程。
2. **UI 与状态层严格过滤（`AppStore.compatibleDSYMUploadConfigs(for:)`）**：
   - 打包工作台 Step 3 与历史页「补传 dSYM」**只展示与当前工程/历史产物 `bundleIdentifier` 匹配的配置**，自动屏蔽其他应用的符号表配置并明确提示已隔离数量。
   - 切换 Git 分支、切换多 Flavor Scheme/Configuration 导致生效 `bundleIdentifier` 变化时，`sanitizeDSYMSelection(for:)` 自动清理不再匹配的旧勾选。
3. **执行层硬性纵深拦截（`DSYMUploadService.upload`）**：
   - 发起任何网络请求或 CLI 调用前，强制校验 `config.matches(bundleID: context.bundleID)`，不匹配立即安全拦截并返回错误。
   - Firebase 通道额外实时解析最终使用的 `GoogleService-Info.plist` 内 `BUNDLE_ID` 字段，与产物 `context.bundleID` 不一致时直接中止上传。
4. **与 IPA 云端分发完全解耦**：
   - 即使选择「仅本地打包（不上传）」，已勾选且匹配当前 `Bundle ID` 的 dSYM 上传通道依然生效，并在编译阶段自动注入 `DEBUG_INFORMATION_FORMAT=dwarf-with-dsym`；上传失败仅告警，绝不丢弃已归档的本地 IPA 与 `.dSYM.zip`。

---

## 5. 产品第一性原理与防倒退红线（v1.8.0 复盘沉淀）

以下红线源自 `v1.8.0` 过度工程化与反 UX 设计的惨痛教训，任何后续迭代严禁触碰：

1. **启动零弹窗、零阻断、零闪退**：
   - 严禁在 `AppStore.init()` 或首屏启动阶段弹出同步 `NSAlert` 或阻塞式配置升级确认窗口（如 `MigrationReviewView`）；旧版 `state.json` 必须通过 `decodeIfPresent` 静默无损兼容升级。
   - **发版前必做真实二进制启动冒烟**：每次正式发版前，除单元测试外，必须编译真实 `Release` `.app` 并在独立 `HOME` 沙盒中实测启动 4 类磁盘场景（全新安装 / 旧版配置 / 上代配置 / 损坏 JSON），确保零早退、零闪退。
2. **绝不以“安全审批”名义割裂用户主动勾选的主流程**：
   - 用户在工作台已明确勾选的分发渠道、群机器人、邮件通知、dSYM 上传与 CLI 指令，点击「开始打包」后必须端到端自动流转完成，严禁额外套壳二次 `NSAlert` 逐项审批或静默丢弃用户已勾选的交付配置。
   - 仅在真正的破坏性或不可逆风险动作（删除渠道/清空历史/丢弃本地修改/带脏工作区切分支）上使用原生 `.confirmationDialog` 二次确认。
3. **Git 工具必须服务于日常真实开发，严禁反人类限制**：
   - 必须同时原生支持 **HTTPS 与 SSH** 读写推送（严禁人为禁用 HTTPS 推送或要求特殊 `--receive-pack` 服务端）；
   - 严禁以“核验”为由在后台静默复制整份 iOS 工程只读副本导致磁盘暴涨和构建失效；
   - 「代码仓库」切页复用（`AppKitDetachedTabHost`）时必须自动刷新最新状态，切换工程时必须清空上一个工程的视图级 `@State`，防止跨工程串态。
4. **文档与界面恪守克制与清晰**：
   - `README.md` 与 Release Notes 只写用户可感知的真实价值，严禁堆砌内部实现黑话与长篇流水账。
