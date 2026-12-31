---
name: ipa-builder-dev
description: >-
  Authoritative development, debugging, UI audit, and release runbook for the
  IPA-Builder macOS SwiftUI repository. Use this skill for ANY code change,
  feature iteration, UI/layout fix, Git/signing/distribution logic update,
  unit test run, or version release (.dmg packaging) in IPA-Builder to prevent
  AI hallucinations, regressions, Xcode DerivedData conflicts, and product
  logic contradictions.
---

# IPA-Builder 工程开发与迭代规范

本 Skill 是 `IPA-Builder`（原生 macOS SwiftUI iOS 工程体检、多类型打包与分发工作台）的**唯一事实来源（Source of Truth）**。在修改代码、排查问题、优化 UI 或发布新版本前，必须先遵循本规范，严禁凭空猜测工程结构、API 或产品因果逻辑。

---

## 一、不可违背的工程铁律（Iron Laws）

1. **严禁污染 Xcode IDE 共享 DerivedData**
   - 任何 CLI `xcodebuild` 命令**必须**传入隔离的 `-derivedDataPath /tmp/ipabuilder-...`，并在结束后立即 `rm -rf` 清理。
   - 否则会与用户打开的 Xcode IDE 冲突并引发 `error: invalid reuse after initialization failure`。
   - 优先直接执行封装脚本：[run_tests.sh](./scripts/run_tests.sh)。
2. **零崩溃与资源安全底线**
   - 主工程代码（`IPABuilder/IPABuilder/**/*.swift`）严禁出现 `as!`、`try!`、`fatalError(`、旧式 `readDataToEndOfFile()`、未保护的 `NSApp.`（必须使用可选链 `NSApp?.`）。
   - 子进程 `Pipe` 必须清空 `readabilityHandler`、使用 `try? readToEnd()` 并显式 `close()` 读写文件描述符。
   - 涉及 Git 远端命令（`fetch`/`pull`）必须注入 `GIT_TERMINAL_PROMPT=0` 与超时取消保护，离线时绝不阻塞主线程或卡死界面。
3. **版本迭代 100% 向后兼容与加密持久化防竞态**
   - 新增持久化字段（`IOSProjectRecord`、`BuildRecord`、`BuildPreset`、`GitRepositoryInfo`、`DistributionProfile`、`BotConfig`、`EmailNotificationConfig`、`TeamConfigBundle`）**必须**提供默认值并在自定义 `init(from decoder:)` 中使用 `decodeIfPresent`，确保旧版 `state.json` 无损平滑升级。
   - 敏感凭证通过 [KeychainService.swift](../../../IPABuilder/IPABuilder/Services/KeychainService.swift) 写入本机硬件绑定密钥的 `AES-256-GCM` 独立加密文件（`.secrets.vault`，`chmod 0600`，彻底免除 macOS 钥匙串反复弹窗），且在单元测试模式（`AppStore(inMemoryOnly: true)`）下完全跳过磁盘读写。
   - **`loadPersistedState()` 必须全程持有 `isLoadingPersistedState` 保护锁**，禁止任何属性 `didSet`（如 `themeMode`）在加载中途触发 `persist()` 反向清空未还原的配置或密钥库。
4. **开源仓库零隐私泄露**
   - 严禁在源码、测试、截图、文档或提交记录中出现个人本机路径、私有公司工程名、真实 API Key、Webhook Token、SMTP 授权码或 `.p8` 私钥。
5. **先验证通过，再提交发布；推送远端与发版必须经用户明确同意**
   - **严禁自主推送或擅自发版**：任何 `git push`（包含推送分支、推送标签）以及发布新版本（升级正式版本号、打发版 Tag、更新远端 `.dmg`）的操作，**都必须先向用户汇报变更摘要与测试验收结果，获得用户明确同意和确认后才能执行**，绝不可在未经确认的情况下自行 push 代码到远程仓库。
   - **Git 提交信息必须极致精简（≤ 40 字）**：使用 `<type>: <简明摘要>` 格式（如 `release: v1.0.5 (Build 6)`、`docs: 修复 README 截图等宽排版`、`fix: 修复钉钉消息换行与重启丢配置`），严禁将冗长更新明细塞进 Commit 标题导致提交历史臃肿。
   - **发版前必过 3 轮深度巡检**：任何版本在向用户申请发版确认前，必须完成下文「三.3 发版前强制 3 轮深度巡检机制」并交付验收报告，绝不可跳过直接提请发版。
   - 获得确认正式发版时，必须同步更新 `MARKETING_VERSION`、`CURRENT_PROJECT_VERSION`、`SettingsView` 回退版本号、Universal 完整三件套产物（`releases/` 中仅保留最新版 `.dmg` + 原生 `ditto` `.zip` + `SHA256SUMS.txt`，旧版永久留在对应 git tag 与 GitHub Releases）以及精简清晰的 `README.md` 更新日志。
6. **README 截图排版与 macOS 26/27 实战约束**
   - **`README.md` 多图并排必须等宽**：使用单个 HTML `<table>` + 显式 `<td width="50%" align="center">` 且保证每张截图像素尺寸完全一致（如 `1260×780`），严禁拆成多个 Markdown 表格，避免 GitHub `table-layout: auto` 按表头字数或加载时序把左右图拉成不同大小。
   - **macOS 26/27 `NavigationSplitView` 布局防顶穿**：`NavigationSplitView` 必须作为根视图，Toast / Loading HUD 一律用 `.overlay` 挂载，各详情主视图必须补齐 `.frame(maxWidth: .infinity, maxHeight: .infinity)`，避免详情页撑爆窗口高度顶穿红绿灯。
   - **真机安装与多渠道通知第一性原理**：`devicectl` 列表必须过滤 Xcode 27 模拟器并执行 6 维准入前置校验；群机器人与多邮箱 SMTP 均强依赖云端分发渠道（发送在线安装链接 + 内嵌二维码，不发大体积 `.ipa` 附件）；钉钉 Markdown 必须使用 `  \n`（两空格+换行）硬换行符。
7. **100% 原创矢量资产与开源版权合规红线**
   - 严禁从 `iconfont.cn` 或其他第三方素材站搬运来源不明或非 MIT 兼容的图标、插画、Lottie 文件；严禁直接抄录第三方商业商标 Logo 矢量路径。
   - 所有渠道徽章、技术栈徽章、空状态插画与微动效必须使用本项目 **100% 原创 SwiftUI 几何矢量 / `Canvas` 资产**（集中维护于 [OriginalArtwork.swift](../../../IPABuilder/IPABuilder/Views/OriginalArtwork.swift)）搭配苹果原生 SF Symbols；内置第三方开源字体（如 Google Fonts `SIL OFL 1.1`）必须使用官方未修改原版，在根目录 [THIRD_PARTY_LICENSES.md](../../../THIRD_PARTY_LICENSES.md) 明确与 MIT 协议边界分离，并将完整版权声明与协议全文（`OFL-LICENSES.txt`）随 `.app/Contents/Resources/` 一并分发。
   - 性能底线：编译日志必须经由 [BuildLogStore.swift](../../../IPABuilder/IPABuilder/Services/BuildLogStore.swift) 80ms 后台合帧入队；图标与二维码必须经 [MediaCacheService.swift](../../../IPABuilder/IPABuilder/Services/MediaCacheService.swift) 内存缓存；严禁在 SwiftUI 列表 `body` 渲染期同步调用 `FileManager.default.fileExists`（统一走 `FileAvailabilityCache`）。
8. **第一性原理逐元素逻辑自检（杜绝拍脑袋堆砌）**
   - 每一个图标、徽章、按钮、数据图表与交互动作都必须有**真实事实依据**且**逻辑自洽**：
     - 严禁把「原生 iOS」等同于「Swift」（纯 Objective-C 工程绝不显示 Swift 图标），仅在扫描真实检出 `SWIFT_VERSION` 时才展示 Swift 徽章，且避免与相邻标签语义重复；
     - 趋势图表仅对**同一工程**的可比构建样本生效，严禁把多个不同 App 混在同一条包体曲线里算出假增幅；
     - 批量队列编排应先入队后由用户显式触发或跟在运行任务之后，绝不在空闲态绕过 Git 代码卫士静默开打；
     - 在全局资产管家（如删除/导入描述文件）变更本机环境后，必须实时同步关联工程的缓存状态，确保跨页面所见即真实磁盘状态。
9. **开源级工程命名、架构与代码品质规范（Open-Source Craft Standards）**
   - **严禁以版本号或里程碑编号命名源码文件、类型与测试类**：
     - 任何 `.swift` 文件名、扩展文件名（`AppStore+...`）、结构体/类/枚举名与 `XCTestCase` 子类名，**一律严禁**出现 `V12*`、`V13*`、`V15*`、`*V2*`、`M1*`、`Phase2*` 等版本号或迭代编号前缀/后缀；
     - 必须始终以**清晰、持久的业务领域职责**命名，例如：`NetworkDebuggerModels.swift`、`ReleaseAutomationModels.swift`、`DeliveryWorkflowModels.swift`、`AppStore+AppStoreConnect.swift`、`AppStore+BuildAutomation.swift`、`BuildGovernanceTests.swift`、`MultiDeviceHotSwapTests.swift`。
     - 该规则已写入 [run_tests.sh](./scripts/run_tests.sh) 自动化静态审计红线，触发即拦截构建。
   - **高内聚、低耦合的领域模块化拆分**：
     - 按业务域组织 `Models/`、`Services/`、`Views/` 与 `IPABuilderTests/`；单个文件只承载单一清晰职责，禁止将多个无关迭代功能混写进按版本号命名的「大杂烩」文件。
   - **源码注释「去流水账化」与专业文档风格**：
     - 文件头与类型文档注释只阐述「组件职责、核心不变量、并发隔离模型与安全边界」，严禁在类型或方法旁堆砌 `// v1.2.0 新增`、`// v1.5.0 改造` 等流水账式版本号标签（版本演进统一由 Git Commit 与 `docs/release-notes/` 承载）。
   - **Swift 6 严格并发、资源边界与零警告交付**：
     - 纯数据模型与无状态计算/解析服务必须显式标注 `nonisolated` + `Sendable`；所有网络、子进程与文件 I/O 均须具备超时、取消与内存上限边界；严禁编译警告、死代码或调试遗留语句。
   - **测试即规范（Domain-Driven Test Suites）**：
     - 单元测试按业务域分文件组织，与主工程服务/模型一一对应；所有核心解析器、状态机、向后兼容 `Codable` 解码与高危回归缺陷都必须具备确定性、离线可复现的单元测试。

---

## 二、按需查阅的深度参考文档（Progressive Disclosure）

按当前任务类型阅读对应的参考文档，避免遗漏约束或产生幻觉：

- **修改打包、签名、分发、群机器人、Git 逻辑前**，必读：
  → [产品领域因果规则与不变量](./references/domain-invariants.md)
- **新增文件、排查编译/并发错误、修改持久化或扫描逻辑前**，必读：
  → [工程真实架构与 Swift 6 / Xcode 27 约束](./references/architecture-map.md)
- **修改任意 SwiftUI 视图、控件尺寸、间距、主题或弹窗前**，必读：
  → [macOS UI/HIG 布局规范与视觉验收清单](./references/ui-hig-checklist.md)

---

## 三、标准开发与发版工作流

### 1. 日常功能开发与缺陷修复
1. **先读真实源码再改**：先用文件读取工具确认目标文件与调用方，不要凭记忆假设结构体字段名或参数标签。
2. **核对因果不变量**：检查改动是否触及「打包类型 → 签名 → 分发 → 群机器人」或「Git 脏工作区 / 切分支重扫」规则（见 [domain-invariants.md](./references/domain-invariants.md)）。
3. **补充回归单测**：在 `IPABuilder/IPABuilderTests/IPABuilderTests.swift` 中为新功能、新兼容性字段或已修复的逻辑 Bug 增加针对性断言（涉及 UI 新页面/弹窗时纳入 `testAllViewsRenderWithoutCrashing`）。
4. **执行一键验证脚本**：
   ```bash
   bash .agents/skills/ipa-builder-dev/scripts/run_tests.sh
   ```
   确认输出包含 `TEST SUCCEEDED`、`ZERO_SWIFT_WARNINGS`、`STATIC_AUDIT_100_CLEAN` 与 `PRIVACY_AUDIT_100_CLEAN`。

### 2. UI 交互与布局精修验收
1. 对照 [ui-hig-checklist.md](./references/ui-hig-checklist.md) 检查窄屏（`1060×740`）与标准屏（`1280×820`）布局。
2. 如有视觉结构变动，渲染实际截图（白天 + 夜间、窄窗 + 标准窗）并用图片查看能力逐屏目视验收，确保零溢出、零竖排折字、零异常截断；验收后清理所有 `/tmp` 临时文件。

### 3. 发版前强制 3 轮深度巡检机制（Pre-Release 3-Round QA Gate）
凡进入版本迭代收尾准备发版前，**必须完整执行以下 3 轮递进巡检**（严禁仅重复跑一遍脚本敷衍过关），全部通过后再向用户提交验收报告并申请发版确认：
1. **第 1 轮 · 逻辑、状态机与并发边界巡检**
   - 通读本次迭代所有变更的 `Models/`、`Services/` 与关键交互视图，重点排查：跨页状态同步、队列/缓存/移除工程清理、弹窗 Sheet 叠加冲突、旧版 `state.json` 向后兼容、以及线程安全（严禁已废弃非线程安全 API）。
   - 每发现一处隐患即根治，并在 `IPABuilderTests.swift` 补齐针对性回归单测后跑通 `run_tests.sh`。
2. **第 2 轮 · 全视图 UI、双模式光学与命中区巡检**
   - 启用 `/tmp/ipabuilder_ui_audit` 渲染全部页面与弹窗，覆盖 **白天 + 夜间**、**`1060×740` 窄窗 + `1280×820` 标准窗**、**空态 + 满载态**。
   - 逐屏目视核查：连续曲率圆角与描边一致性、文案截断/异常折行、白天/夜间毛玻璃与控件对比度、以及 `.aspectRatio(contentMode: .fill)` 图片是否用 `Color.clear.overlay(...).clipped().allowsHitTesting(false)` 隔离防止遮挡相邻按钮命中区。
   - 修复全部 UI 瑕疵后二次截图复查，验收后清理 `/tmp/ipabuilder_ui_audit`。
3. **第 3 轮 · 隔离 Release 编译、产物资源与法务合规巡检**
   - 在隔离目录执行 `xcodebuild -project IPABuilder/IPABuilder.xcodeproj -scheme IPABuilder -configuration Release -derivedDataPath /tmp/ipabuilder-release-qa CODE_SIGNING_ALLOWED=NO build` 并立刻清理 `/tmp/ipabuilder-release-qa`，确认 **`Release (-O)` 零编译警告**。
   - 实测核验 `IPABuilder.app/Contents/Resources/` 内置字体与 `OFL-LICENSES.txt` 等协议文件完整无漏打包，核查 `git status -s` 无临时/隐私文件。
   - 纯净复跑最终 `bash .agents/skills/ipa-builder-dev/scripts/run_tests.sh`，确认全量单测绿灯 + `ZERO_SWIFT_WARNINGS` + `STATIC_AUDIT_100_CLEAN` + `PRIVACY_AUDIT_100_CLEAN`，汇总交付验收报告给用户拍板。

### 4. 正式版本发布流程（Release Runbook）
**硬性前置条件**：必须先完成上述 **3 轮深度巡检**、向用户汇报验收报告，并**获得用户明确同意确认后**，才可执行以下步骤（严禁自主 push 或自主发版）：
1. **升级版本号**：在 `IPABuilder/IPABuilder.xcodeproj/project.xcproj` 同步更新全部 3 个 Target 的 `MARKETING_VERSION`（如 `1.0.4`）与 `CURRENT_PROJECT_VERSION`（递增整数，如 `5`），并同步 `SettingsView.swift` 中的 `appVersionLabel` 回退值。
2. **运行全量测试与审计**：
   ```bash
   bash .agents/skills/ipa-builder-dev/scripts/run_tests.sh
   ```
3. **构建并校验通用版三件套（`.dmg` + 原生 `ditto` `.zip` + `SHA256SUMS.txt`）**：
   ```bash
   bash .agents/skills/ipa-builder-dev/scripts/build_release_dmg.sh 1.0.6
   ```
   脚本将在隔离目录编译 Apple Silicon + Intel 通用包，完成深度代码签名（`codesign --verify --deep --strict`）、DMG CRC32 校验（`hdiutil verify`）、ZIP 解压回环签名复验与 `SHA256SUMS.txt` 校验，并自动清理 `releases/` 中的旧版本产物（旧版本已永久保存在对应 git tag 与 GitHub Releases 中）。
4. **编写 Release Notes 与同步最新 `README.md` / 截图**：
   - 新增 `docs/release-notes/v<ver>.md` 中文版本发布说明（供 GitHub Actions 自动写入 GitHub Release 正文）：**内容必须正确、精简、直击用户可感知的变更，严禁废话文学与冗余堆砌**。
   - **同步保持 `README.md` 与 `docs/assets/` 截图为最新版本**：
     - README 正文、截图和开发者工具默认全部展开，长页面使用页内导航。顶部主链接直达稳定版 DMG，另保留 GitHub `/releases/latest` 发布页入口。准备稳定版时同步版本号、Build 号及 DMG、ZIP 和 SHA-256 链接，发布后逐项核对最新稳定版的实际附件名称与下载地址。预发布版不替换稳定版入口。
     - `## 更新日志` 只保留最新稳定版。每次整体替换为版本说明链接和 1–3 条用户可感知的变化，保留 GitHub Releases 历史入口。旧版说明保存在 `docs/release-notes/` 和 GitHub Releases，README 不追加或折叠历史条目。
     - 每次发版如涉及界面/视觉/新增核心页面改动，**必须**用 `touch /tmp/ipabuilder_render_docs` 配合 `testGenerateDocsScreenshotsWhenRequested` 刷新 `docs/assets/` 全部等宽截图（统一 `1260×780`）并逐张目视确认后删除临时标记文件。
5. **提交与推送（须已获用户明确确认）**：
   - 检查 `git status -s` 确认无临时文件、无隐私泄露。
   - 仅在用户明确确认同意推送/发版后，使用极简规范的提交信息（≤ 40 字，如 `release: v<ver> (Build <n>)`）提交，创建带注释标签 `git tag -a v<ver> -m "IPA Builder v<ver>"`，推送 `origin main` 与 `origin v<ver>`。
   - 推送 `v<ver>` Tag 后，`.github/workflows/release.yml` 在 **`ubuntu-latest`** 上秒级启动（**严禁改为 `macos-latest`**，避免 GitHub 免费 macOS ARM64 Runner 算力池拥堵导致排队 15 分钟被取消），复核 `sha256sum -c SHA256SUMS.txt` 后自动创建 GitHub Release 并挂载 `IPABuilder-v<ver>-macOS.dmg`、`IPABuilder-v<ver>-macOS.zip` 与 `SHA256SUMS.txt` 完整三件套 Assets。
