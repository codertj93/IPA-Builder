# macOS UI / HIG 布局规范与视觉验收清单

本规范总结自 `IPA-Builder` 在 macOS 14–27（含 Liquid Glass 侧边栏与最小窗口 `1060×700`）下的真实视觉踩坑记录，修改任意 View 时必须逐条核对。

---

## 1. 窗口与侧边栏规范

- 窗口最小尺寸：`minWidth: 1060, minHeight: 700`；默认尺寸：`1280×820`。
- `NavigationSplitView` 侧边栏：
  - 使用 `.navigationSplitViewColumnWidth(min: 244, ideal: 266, max: 320)`，**不要**给侧边栏子视图强加固定或最大宽度导致拖拽拉宽时出现“居中孤岛”。
  - `SidebarView` 以 `ScrollView` 为根并配合 `.safeAreaInset(edge: .bottom)` 固定底部主题切换栏，自然避开左上角红绿灯安全区。
- 导航栏标题使用原生 `.navigationTitle` / `.navigationSubtitle`，后退/前进使用原生图标按钮（`chevron.left` / `chevron.right`），避免自定义文字胶囊产生突兀的 Liquid Glass 边框。

---

## 2. 控件尺寸、防溢出与防截断铁律

1. **禁止在窄列中把超过 4 个控件硬塞进单行 `HStack`**
   - 典型反例：构建日志头部若单行同时放标题、行数、搜索框、2 个 Checkbox、3 个图标按钮，在 `1060px` 下会撑破 `SurfaceCard` 导致左右内容被裁切！
   - 正确做法：拆分为两行（第一行标题 + 右侧操作图标；第二行全宽搜索框 + 开关），多按钮操作栏统一使用 `FlowLayout`。
2. **双列卡片内禁止让英文长标题与中文状态胶囊同行竞争宽度**
   - 典型反例：`Development` 与 `已匹配`、或 `Enterprise` 与 `🔒 不可用` 同行放在 2 列卡片中，窄屏下标题会被截断成 `Devel...` 且 `不可用` 会竖排折成 3 行！
   - 正确做法：采用三段式卡片（顶行左图标 + 右状态胶囊、中行全宽完整标题、底行 2 行说明），并且所有状态胶囊必须加 `.lineLimit(1).fixedSize(horizontal: true, vertical: false)`。
3. **5 阶段进度胶囊使用“上图标 + 下文字”居中布局**
   - 避免水平 `HStack` 在右侧分栏变窄时把 4 字中文阶段压成 `环... / 编...`。
4. **Segmented Picker 绝不写死过宽的 `.frame(width:)`**
   - macOS 分段选择器在超出内容宽度的固定 frame 中会自动居中，导致左侧出现突兀大片空白；应统一使用 `.labelsHidden().pickerStyle(.segmented).fixedSize()`。
5. **Toggle 开关放入 `SectionHeaderRow` 的 `trailing` 闭包中**
   - 不要放在外层 `HStack` 里和 `SectionHeaderRow` 抢空间；且统一使用 `.toggleStyle(.switch).controlSize(.small).fixedSize()`。
6. **多列指标摘要必须基线对齐**
   - 每列标签保持等长且加 `.lineLimit(1)` + `.fixedSize(horizontal: true, vertical: false)`，父容器使用 `HStack(alignment: .top, spacing: 18)`，防止某一列标题换行把下方数值整体顶歪。
7. **禁止在中文界面出现英文 `"Zero KB"` 或孤立 `"v"`**
   - 磁盘占用统一使用 `FormatHelper.bytes(_:)`（0 字节显示 `0 MB`）；工具版本号为空时显示 `"已安装"` 而非 `"v"`。
8. **破坏性操作必须二次确认**
   - 删除分发渠道、删除群机器人、清空历史记录、Stash 暂存切换分支、智能清理旧产物，均需 `.confirmationDialog` 或带精确释放空间预览的确认弹窗。
9. **字体层级统一使用 `AppFont`**
   - 杜绝 10pt 及以下难以阅读的微小字号，保持清晰的字重与明暗对比。

---

## 3. UI 改动验收流程

1. 所有新增页面或弹窗必须加入 `IPABuilderTests.testAllViewsRenderWithoutCrashing()` 做 `NSHostingView` 布局烟雾测试。
2. 若修改了卡片排版、头部工具栏或分栏宽度，务必在 `1060×740`（最小窗口）和 `1280×820`（标准窗口）下渲染真实 PNG 截图并**目视核查**，确认零溢出、零竖排折字、零按钮截断与零基线错位后再提交。
