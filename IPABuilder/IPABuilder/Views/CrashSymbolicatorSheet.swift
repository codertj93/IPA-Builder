import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// `.dSYM` 崩溃日志 UUID 自动匹配与原生 `atos` 符号化弹窗
struct CrashSymbolicatorSheet: View {
    @Bindable var store: AppStore
    var input: AppStore.CrashInput?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    @State private var inputMode: Int = 0 // 0 = 崩溃日志文件/文本 (.ips/.crash), 1 = 手动地址
    @State private var rawCrashText: String = ""
    @State private var manualLoadAddress: String = "0x100000000"
    @State private var manualAddressesText: String = ""
    @State private var manualArch: String = "arm64"

    @State private var parsedLog: ParsedCrashLog? = nil
    @State private var selectedDSYMPath: String = ""
    @State private var vaultMatch: DSYMVaultMatch? = nil
    @State private var vaultMatchTask: Task<Void, Never>? = nil
    @State private var crashLoadTask: Task<Void, Never>? = nil
    @State private var crashLoadGeneration: UInt64 = 0
    @State private var isMatchingVault = false
    @State private var isSymbolicating = false
    @State private var symbolicatorError: String? = nil
    @State private var showOnlyAppFrames = false
    @State private var isDropTargeted = false

    private var dsymHistoryRecords: [BuildRecord] {
        store.buildHistory.filter { store.fileAvailability.exists(atPath: $0.dsymZipPath) }
    }

    private var displayedFrames: [ParsedCrashFrame] {
        guard let parsedLog else { return [] }
        return showOnlyAppFrames ? parsedLog.frames.filter(\.isAppFrame) : parsedLog.frames
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    inputSection
                    dsymBindingSection
                    if let parsedLog {
                        framesResultSection(log: parsedLog)
                    }
                }
                .padding(18)
            }
        }
        .frame(width: 860, height: 640)
        .background(Color(nsColor: .windowBackgroundColor))
        .environment(\.colorScheme, store.resolvedColorScheme)
        .preferredColorScheme(store.resolvedColorScheme)
        .onAppear {
            if let preferred = input?.dsymPath, !preferred.isEmpty {
                selectedDSYMPath = preferred
            } else if selectedDSYMPath.isEmpty, let first = dsymHistoryRecords.first?.dsymZipPath {
                selectedDSYMPath = first
            }
            if let pendingRaw = input?.rawText, !pendingRaw.isEmpty {
                inputMode = 0
                rawCrashText = pendingRaw
                parseCurrentInput()
            }
        }
        .onDisappear {
            crashLoadGeneration &+= 1
            crashLoadTask?.cancel()
            crashLoadTask = nil
            vaultMatchTask?.cancel()
            vaultMatchTask = nil
        }
        .onChange(of: inputMode) { _, _ in
            crashLoadGeneration &+= 1
            crashLoadTask?.cancel()
            crashLoadTask = nil
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleDroppedFiles(providers)
        }
    }

    private var headerBar: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(store.accentPalette.color.opacity(0.14))
                    .frame(width: 36, height: 36)
                Image(systemName: "ladybug.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(store.accentPalette.color)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text("dSYM 崩溃日志符号化工作台")
                    .font(AppFont.sectionTitle)
                Text("拖入 .ips / .crash 日志自动按 UUID 反查沙盒归档 .dSYM.zip，调用原生 atos 还原源码行号")
                    .font(AppFont.captionRegular)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button("关闭") {
                dismiss()
            }
            .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
    }

    // MARK: - 1. Crash Input

    private var inputSection: some View {
        SurfaceCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Picker("", selection: $inputMode) {
                        Text("崩溃日志 (.ips / .crash)").tag(0)
                        Text("手动堆栈地址").tag(1)
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .fixedSize()

                    Spacer()

                    if inputMode == 0 {
                        if let dev = store.deviceHub.primaryDevice {
                            Button {
                                Task {
                                    let logs = await DeviceHubService.listCrashLogs(device: dev)
                                    guard let newest = logs.first else {
                                        symbolicatorError = "真机「\(dev.name)」未发现新的 .ips 崩溃报告"
                                        return
                                    }
                                    let pulled = await DeviceHubService.pullCrashLog(remotePath: newest.remotePath, from: dev)
                                    if pulled.succeeded {
                                        rawCrashText = pulled.content
                                        parseCurrentInput()
                                        store.showToast("已拉取真机最新崩溃日志：\(newest.fileName)")
                                    } else {
                                        symbolicatorError = pulled.error
                                    }
                                }
                            } label: {
                                Label("从真机直拉", systemImage: "iphone.and.arrow.right.outward")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }

                        Button {
                            chooseCrashLogFile()
                        } label: {
                            Label("选择 .ips / .crash", systemImage: "doc.badge.plus")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Button {
                            if let clip = NSPasteboard.general.string(forType: .string), !clip.isEmpty {
                                rawCrashText = clip
                                parseCurrentInput()
                            }
                        } label: {
                            Label("粘贴剪贴板", systemImage: "doc.on.clipboard")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }

                if inputMode == 0 {
                    ZStack(alignment: .topLeading) {
                        TextEditor(text: $rawCrashText)
                            .font(AppFont.monoSmall)
                            .scrollContentBackground(.hidden)
                            .frame(height: 112)
                            .padding(6)
                        if rawCrashText.isEmpty {
                            Text("在此粘贴 iOS 崩溃日志（.ips JSON 或 .crash 文本），或直接将文件拖入此窗口...")
                                .font(AppFont.secondary)
                                .foregroundStyle(.tertiary)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 12)
                                .allowsHitTesting(false)
                        }
                    }
                    .background(
                        colorScheme == .light ? Color.white.opacity(0.74) : Color.primary.opacity(0.04),
                        in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous)
                            .strokeBorder(
                                isDropTargeted ? Color.accentColor : Color.primary.opacity(0.10),
                                lineWidth: isDropTargeted ? 1.8 : AppStroke.hairline
                            )
                    )
                    .onChange(of: rawCrashText) { _, _ in
                        parseCurrentInput()
                    }
                } else {
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("加载基址（Load Address）")
                                .font(AppFont.caption)
                                .foregroundStyle(.secondary)
                            TextField("0x100000000", text: $manualLoadAddress)
                                .textFieldStyle(.roundedBorder)
                                .font(AppFont.monoSmall)
                        }
                        VStack(alignment: .leading, spacing: 3) {
                            Text("架构")
                                .font(AppFont.caption)
                                .foregroundStyle(.secondary)
                            Picker("", selection: $manualArch) {
                                Text("arm64").tag("arm64")
                                Text("arm64e").tag("arm64e")
                                Text("x86_64").tag("x86_64")
                            }
                            .labelsHidden()
                            .frame(width: 110)
                        }
                    }
                    TextField("粘贴一个或多个崩溃地址（如 0x10004a3b0 0x10004c120）", text: $manualAddressesText)
                        .textFieldStyle(.roundedBorder)
                        .font(AppFont.monoSmall)
                        .onChange(of: manualAddressesText) { _, _ in parseCurrentInput() }
                        .onChange(of: manualLoadAddress) { _, _ in parseCurrentInput() }
                }

                if let log = parsedLog {
                    FlowLayout(spacing: 7) {
                        StatusPill(text: log.format.rawValue, tint: .accentColor)
                        StatusPill(text: log.processName, icon: "app.fill", tint: .blue)
                        if !log.appVersion.isEmpty {
                            StatusPill(text: "v\(log.appVersion)", tint: .secondary)
                        }
                        StatusPill(text: log.architecture, icon: "cpu", tint: .purple)
                        if let uuid = log.mainImage?.uuid, !uuid.isEmpty {
                            StatusPill(text: "UUID \(uuid.prefix(8))...", icon: "number", tint: .teal)
                        }
                        if !log.exceptionSummary.isEmpty {
                            StatusPill(text: log.exceptionSummary, tint: .red)
                        }
                    }
                }
            }
        }
    }

    // MARK: - 2. dSYM Vault Auto-Match & Execute

    private var dsymBindingSection: some View {
        SurfaceCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Text("符号表 (.dSYM / .dSYM.zip)")
                        .font(AppFont.bodyMedium)

                    if isMatchingVault {
                        ProgressView().controlSize(.small)
                        Text("正在按 UUID 反查产物库...")
                            .font(AppFont.captionRegular)
                            .foregroundStyle(.secondary)
                    } else if let match = vaultMatch {
                        StatusPill(text: "已自动命中产物库：\(match.displayTitle)", icon: "checkmark.seal.fill", tint: .green)
                    }

                    Spacer()

                    Button {
                        chooseExternalDSYM()
                    } label: {
                        Label("选择外部 dSYM", systemImage: "folder.badge.plus")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                HStack(spacing: 10) {
                    Picker("", selection: $selectedDSYMPath) {
                        Text("选择 dSYM 归档").tag("")
                        ForEach(dsymHistoryRecords) { rec in
                            if let path = rec.dsymZipPath {
                                let uuidHint = rec.dsymUUIDs.first.map { " · \($0.prefix(8))" } ?? ""
                                Text("\(rec.projectName) v\(rec.version) (\(rec.buildNumber))\(uuidHint)").tag(path)
                            }
                        }
                        if !selectedDSYMPath.isEmpty,
                           !dsymHistoryRecords.contains(where: { $0.dsymZipPath == selectedDSYMPath }) {
                            Text("外部文件：\(URL(fileURLWithPath: selectedDSYMPath).lastPathComponent)").tag(selectedDSYMPath)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(maxWidth: .infinity, alignment: .leading)

                    Button {
                        runSymbolication()
                    } label: {
                        HStack(spacing: 6) {
                            if isSymbolicating {
                                ProgressView().controlSize(.small)
                            } else {
                                Image(systemName: "wand.and.stars")
                            }
                            Text(isSymbolicating ? "符号化中..." : "一键符号化")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.regular)
                    .disabled(isSymbolicating || parsedLog == nil || selectedDSYMPath.isEmpty)
                }

                if let err = symbolicatorError {
                    Text(err)
                        .font(AppFont.caption)
                        .foregroundStyle(.red)
                }
            }
        }
    }

    // MARK: - 3. Symbolicated Frames Table

    private func framesResultSection(log: ParsedCrashLog) -> some View {
        SurfaceCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Text("崩溃线程堆栈（共 \(log.frames.count) 帧，业务帧 \(log.frames.filter(\.isAppFrame).count) 条）")
                        .font(AppFont.bodySemibold)
                    Spacer()
                    Toggle("仅看业务主工程帧", isOn: $showOnlyAppFrames)
                        .toggleStyle(.checkbox)
                        .font(AppFont.captionRegular)
                        .fixedSize()

                    Button {
                        copyMarkdownReport(log: log)
                    } label: {
                        Label("复制排障报告", systemImage: "doc.on.doc")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                Divider()

                VStack(alignment: .leading, spacing: 4) {
                    ForEach(displayedFrames) { frame in
                        HStack(alignment: .top, spacing: 8) {
                            Text("#\(frame.index)")
                                .font(AppFont.code(11, weight: .semibold))
                                .foregroundStyle(frame.isAppFrame ? Color.accentColor : Color.secondary)
                                .frame(width: 28, alignment: .trailing)

                            Text(frame.imageName)
                                .font(AppFont.code(11, weight: frame.isAppFrame ? .semibold : .regular))
                                .foregroundStyle(frame.isAppFrame ? Color.primary : Color.secondary)
                                .frame(width: 118, alignment: .leading)
                                .lineLimit(1)
                                .truncationMode(.tail)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(frame.symbolicatedText ?? frame.rawText)
                                    .font(AppFont.monoSmall)
                                    .foregroundStyle(frame.isAppFrame ? Color.primary : Color.secondary)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                if frame.symbolicatedText != nil {
                                    Text("\(frame.address)  (\(frame.loadAddress) + \(frame.offset))")
                                        .font(AppFont.code(10))
                                        .foregroundStyle(.tertiary)
                                }
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(
                            frame.isAppFrame
                                ? store.accentPalette.color.opacity(colorScheme == .light ? 0.09 : 0.14)
                                : Color.clear,
                            in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                        )
                    }
                }
            }
        }
    }

    // MARK: - Actions

    private func parseCurrentInput() {
        vaultMatchTask?.cancel()
        symbolicatorError = nil
        vaultMatch = nil
        isMatchingVault = false

        if inputMode == 0 {
            parsedLog = CrashSymbolicatorService.parseCrashLog(rawCrashText)
        } else {
            parsedLog = CrashSymbolicatorService.makeManualCrashLog(
                addressesText: manualAddressesText,
                loadAddress: manualLoadAddress,
                arch: manualArch
            )
        }

        if let uuid = parsedLog?.mainImage?.uuid, !uuid.isEmpty {
            isMatchingVault = true
            let historySnapshot = store.buildHistory
            vaultMatchTask = Task {
                let match = await CrashSymbolicatorService.findMatchingDSYM(for: uuid, in: historySnapshot)
                guard !Task.isCancelled else { return }
                self.isMatchingVault = false
                if let match {
                    self.vaultMatch = match
                    self.selectedDSYMPath = match.dsymPath
                }
            }
        }
    }

    private func runSymbolication() {
        guard let log = parsedLog, !selectedDSYMPath.isEmpty else { return }
        isSymbolicating = true
        symbolicatorError = nil
        let dsymPath = selectedDSYMPath
        let arch = inputMode == 1 ? manualArch : log.architecture
        let load = inputMode == 1 ? manualLoadAddress : nil

        Task {
            do {
                let result = try await CrashSymbolicatorService.symbolicate(
                    log: log,
                    dsymPath: dsymPath,
                    archOverride: arch,
                    loadAddressOverride: load
                )
                self.parsedLog = result
                self.isSymbolicating = false
                self.store.showToast("已完成业务帧符号化还原")
            } catch {
                self.isSymbolicating = false
                self.symbolicatorError = error.localizedDescription
            }
        }
    }

    private func loadCrashFileAsync(from url: URL, preallocatedGeneration: UInt64? = nil) {
        crashLoadTask?.cancel()
        let generation: UInt64
        if let preallocatedGeneration {
            guard crashLoadGeneration == preallocatedGeneration else { return }
            generation = preallocatedGeneration
        } else {
            crashLoadGeneration &+= 1
            generation = crashLoadGeneration
        }
        symbolicatorError = nil
        crashLoadTask = Task {
            do {
                let content = try await Task.detached(priority: .userInitiated) {
                    try SafeBoundedTextReader.readUTF8(at: url)
                }.value
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard self.crashLoadGeneration == generation else { return }
                    self.inputMode = 0
                    self.rawCrashText = content
                    self.parseCurrentInput()
                }
            } catch {
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard self.crashLoadGeneration == generation else { return }
                    self.symbolicatorError = error.localizedDescription
                }
            }
        }
    }

    private func chooseCrashLogFile() {
        let panel = NSOpenPanel()
        panel.title = "选择 iOS 崩溃日志文件（.ips / .crash）"
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            loadCrashFileAsync(from: url)
        }
    }

    private func chooseExternalDSYM() {
        let panel = NSOpenPanel()
        panel.title = "选择 .dSYM 符号表或 .dSYM.zip 归档"
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            selectedDSYMPath = url.path
            vaultMatch = nil
        }
    }

    private func handleDroppedFiles(_ providers: [NSItemProvider]) -> Bool {
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                // 在用户拖放瞬间即分配代次，防止早先较慢的拖放回调迟到覆盖较新输入或在关闭后重启任务
                crashLoadGeneration &+= 1
                let dropGen = crashLoadGeneration
                crashLoadTask?.cancel()
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    guard let data = item as? Data,
                          let url = URL(dataRepresentation: data, relativeTo: nil) else { return }
                    let ext = url.pathExtension.lowercased()
                    Task { @MainActor in
                        guard self.crashLoadGeneration == dropGen else { return }
                        if ext == "dsym" || ext == "zip" {
                            selectedDSYMPath = url.path
                            vaultMatch = nil
                        } else {
                            loadCrashFileAsync(from: url, preallocatedGeneration: dropGen)
                        }
                    }
                }
                return true
            }
        }
        return false
    }

    private func copyMarkdownReport(log: ParsedCrashLog) {
        let framesText = displayedFrames.map { f in
            let text = f.symbolicatedText ?? f.rawText
            return "\(f.index)\t\(f.imageName)\t\(text)"
        }.joined(separator: "\n")

        let report = """
        ## 崩溃符号化报告 · \(log.processName) \(log.appVersion)
        - **异常**：\(log.exceptionSummary)
        - **架构 / UUID**：`\(log.architecture)` / `\(log.mainImage?.uuid ?? "--")`
        - **系统版本**：\(log.osVersion.isEmpty ? "--" : log.osVersion)

        ```text
        \(framesText)
        ```
        """
        ClipboardHelper.copy(report)
        store.showToast("已复制 Markdown 崩溃符号化报告")
    }
}
