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
