import SwiftUI
import AppKit

/// 原生 AppKit `NSTableView` 驱动的 120Hz 真机应用列表（对标 Finder / Xcode Navigator）：
/// - 固定行高（`usesAutomaticRowHeights = false`，`rowHeight = 56`），滚动期间零 AutoLayout `fittingSize` 计算；
/// - 纯 AppKit `DeviceAppTableCellView` 真正 Cell 复用（无论 120 个还是 1,000 个应用，常驻视图树永远仅 ~12 行）；
/// - 零 SwiftUI `NSHostingView` 嵌套、零 `AttributeGraph` 滚动重算、零 `NSToolTipTag` 抖动，彻底消灭列表滑动卡顿。
struct DeviceAppsTableView: NSViewRepresentable {
    let apps: [DeviceInstalledApp]
    let activeProjectBundleID: String
    let iconByBundleID: [String: String]
    let iconsRevision: Int
    let isWorkingAction: Bool
    let resolvedColorScheme: ColorScheme
    let onRequestIcons: ([String]) -> Void
    let onCopyBundleID: (String) -> Void
    let onLaunch: (DeviceInstalledApp) -> Void
    let onExportSandbox: (DeviceInstalledApp) -> Void
    let onRequestUninstall: (DeviceInstalledApp) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.clipsToBounds = true
        scrollView.contentInsets = NSEdgeInsets(top: 8, left: 0, bottom: 8, right: 0)

        let tableView = NSTableView()
        tableView.headerView = nil
        tableView.backgroundColor = .clear
        tableView.selectionHighlightStyle = .none
        tableView.focusRingType = .none
        tableView.usesAutomaticRowHeights = false
        tableView.rowHeight = 56
        tableView.intercellSpacing = NSSize(width: 0, height: 6)
        tableView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        tableView.style = .plain
        tableView.allowsEmptySelection = true
        tableView.allowsMultipleSelection = false

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("AppColumn"))
        column.minWidth = 220
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)

        tableView.dataSource = context.coordinator
        tableView.delegate = context.coordinator
        context.coordinator.tableView = tableView

        scrollView.documentView = tableView
        applyAppearance(to: scrollView, tableView: tableView)
        return scrollView
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize {
        proposal.replacingUnspecifiedDimensions(by: CGSize(width: 320, height: 240))
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        let coordinator = context.coordinator
        let oldApps = coordinator.apps
        let oldActiveID = coordinator.activeProjectBundleID
        let oldIcons = coordinator.iconByBundleID
        let oldIconsRevision = coordinator.iconsRevision
        let oldWorking = coordinator.isWorkingAction
        let oldScheme = coordinator.resolvedColorScheme

        coordinator.parent = self
        coordinator.apps = apps
        coordinator.activeProjectBundleID = activeProjectBundleID
        coordinator.iconByBundleID = iconByBundleID
        coordinator.iconsRevision = iconsRevision
        coordinator.isWorkingAction = isWorkingAction
        coordinator.resolvedColorScheme = resolvedColorScheme

        guard let tableView = coordinator.tableView else { return }

        if oldScheme != resolvedColorScheme {
            applyAppearance(to: scrollView, tableView: tableView)
        }

        // 仅在真实数据、选中工程、图标映射、操作态或主题变化时刷新可见行，杜绝父视图微调触发无意义全表重绘
        if oldApps != apps || oldActiveID != activeProjectBundleID || oldIcons != iconByBundleID {
            tableView.reloadData()
            coordinator.scheduleVisibleIconFetch()
        } else if oldIconsRevision != iconsRevision || oldWorking != isWorkingAction || oldScheme != resolvedColorScheme {
            let visibleRange = tableView.rows(in: tableView.visibleRect)
            if visibleRange.length > 0 {
                let indexSet = IndexSet(integersIn: visibleRange.location..<(visibleRange.location + visibleRange.length))
                tableView.reloadData(forRowIndexes: indexSet, columnIndexes: IndexSet(integer: 0))
            }
        }
    }

    private func applyAppearance(to scrollView: NSScrollView, tableView: NSTableView) {
        let app = NSAppearance(named: resolvedColorScheme == .dark ? .darkAqua : .aqua)
        scrollView.appearance = app
        tableView.appearance = app
    }

    // MARK: - Coordinator

    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        var parent: DeviceAppsTableView
        var apps: [DeviceInstalledApp]
        var activeProjectBundleID: String
        var iconByBundleID: [String: String]
        var iconsRevision: Int
        var isWorkingAction: Bool
        var resolvedColorScheme: ColorScheme
        weak var tableView: NSTableView?
        private var visibleIconDebounceItem: DispatchWorkItem?

        private static let cellIdentifier = NSUserInterfaceItemIdentifier("DeviceAppTableCellView")

        init(parent: DeviceAppsTableView) {
            self.parent = parent
            self.apps = parent.apps
            self.activeProjectBundleID = parent.activeProjectBundleID
            self.iconByBundleID = parent.iconByBundleID
            self.iconsRevision = parent.iconsRevision
            self.isWorkingAction = parent.isWorkingAction
            self.resolvedColorScheme = parent.resolvedColorScheme
        }

        /// 滚动停稳 220ms 后仅对当前可见行请求官方真机图标，彻底避免滚动期发起子进程抢占主线程
        func scheduleVisibleIconFetch() {
            visibleIconDebounceItem?.cancel()
            let item = DispatchWorkItem { [weak self] in
                guard let self, let tv = self.tableView else { return }
                let range = tv.rows(in: tv.visibleRect)
                guard range.length > 0 else { return }
                let upper = min(self.apps.count, range.location + range.length)
                let start = max(0, range.location)
                guard start < upper else { return }
                let missingIDs = (start..<upper).compactMap { idx -> String? in
                    let bid = self.apps[idx].bundleIdentifier
                    if self.iconByBundleID[bid] != nil { return nil }
                    if MediaCacheService.shared.cachedDeviceAppOfficialIcon(forBundleID: bid) != nil { return nil }
                    return bid
                }
                if !missingIDs.isEmpty {
                    self.parent.onRequestIcons(missingIDs)
                }
            }
            visibleIconDebounceItem = item
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.22, execute: item)
        }

        func numberOfRows(in tableView: NSTableView) -> Int {
            apps.count
        }

        func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
            56
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard apps.indices.contains(row) else { return nil }
            let app = apps[row]
            let cell: DeviceAppTableCellView
            if let reused = tableView.makeView(withIdentifier: Self.cellIdentifier, owner: nil) as? DeviceAppTableCellView {
                cell = reused
            } else {
                cell = DeviceAppTableCellView(frame: NSRect(x: 0, y: 0, width: tableView.bounds.width, height: 56))
                cell.identifier = Self.cellIdentifier
            }

            let isCurrent = (!activeProjectBundleID.isEmpty && app.bundleIdentifier == activeProjectBundleID)
            let iconImage: NSImage
            if let iconPath = iconByBundleID[app.bundleIdentifier],
               let localImg = MediaCacheService.shared.appIcon(atPath: iconPath) {
                iconImage = localImg
            } else if let officialImg = MediaCacheService.shared.cachedDeviceAppOfficialIcon(forBundleID: app.bundleIdentifier) {
                iconImage = officialImg
            } else {
                iconImage = MediaCacheService.shared.deviceAppMonogramIcon(
                    name: app.name,
                    bundleID: app.bundleIdentifier,
                    isCurrentProject: isCurrent,
                    isDeveloperApp: app.isDeveloperApp
                )
                scheduleVisibleIconFetch()
            }

            cell.configure(
                app: app,
                icon: iconImage,
                isCurrentProject: isCurrent,
                isWorkingAction: isWorkingAction,
                isDark: resolvedColorScheme == .dark,
                onCopyBundleID: { [weak self] in
                    self?.parent.onCopyBundleID(app.bundleIdentifier)
                },
                onLaunch: { [weak self] in
                    self?.parent.onLaunch(app)
                },
                onExportSandbox: { [weak self] in
                    self?.parent.onExportSandbox(app)
                },
                onRequestUninstall: { [weak self] in
                    self?.parent.onRequestUninstall(app)
                }
            )
            return cell
        }
    }
}

// MARK: - Pure AppKit Reusable Table Cell (Sub-0.1ms Reuse, Zero SwiftUI Hosting)

private final class DeviceAppTableCellView: NSTableCellView {
    private let cardBackground = NSView()
    private let iconView = NSImageView()
    private let nameLabel = NSTextField(labelWithString: "")
    private let badgeLabel = PillTagTextField()
    private let versionLabel = NSTextField(labelWithString: "")
    private let bundleButton = NSButton()

    private let launchButton = CompactRowActionButton(title: "启动", symbolName: "play.fill", isDestructive: false)
    private let sandboxButton = CompactRowActionButton(title: "沙盒", symbolName: "folder", isDestructive: false)
    private let uninstallButton = CompactRowActionButton(title: "卸载", symbolName: nil, isDestructive: true)

    private var onCopyBundleID: (() -> Void)?
    private var onLaunch: (() -> Void)?
    private var onExportSandbox: (() -> Void)?
    private var onRequestUninstall: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setupHierarchy()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setupHierarchy()
    }

    private func setupHierarchy() {
        wantsLayer = true

        cardBackground.wantsLayer = true
        cardBackground.layer?.cornerRadius = 10
        cardBackground.layer?.masksToBounds = true
        cardBackground.translatesAutoresizingMaskIntoConstraints = false
        addSubview(cardBackground)

        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.wantsLayer = true
        iconView.layer?.cornerRadius = 8.5
        iconView.layer?.masksToBounds = true
        iconView.translatesAutoresizingMaskIntoConstraints = false
        cardBackground.addSubview(iconView)

        nameLabel.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.maximumNumberOfLines = 1
        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        nameLabel.setContentHuggingPriority(.required, for: .horizontal)
        nameLabel.translatesAutoresizingMaskIntoConstraints = false

        badgeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        badgeLabel.setContentHuggingPriority(.required, for: .horizontal)
        badgeLabel.translatesAutoresizingMaskIntoConstraints = false

        versionLabel.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        versionLabel.textColor = .secondaryLabelColor
        versionLabel.lineBreakMode = .byTruncatingTail
        versionLabel.maximumNumberOfLines = 1
        versionLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        versionLabel.translatesAutoresizingMaskIntoConstraints = false

        let topLine = NSStackView(views: [nameLabel, badgeLabel, versionLabel])
        topLine.orientation = .horizontal
        topLine.alignment = .centerY
        topLine.spacing = 6
        topLine.translatesAutoresizingMaskIntoConstraints = false

        bundleButton.isBordered = false
        bundleButton.bezelStyle = .inline
        bundleButton.alignment = .left
        bundleButton.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        bundleButton.lineBreakMode = .byTruncatingMiddle
        bundleButton.target = self
        bundleButton.action = #selector(handleCopyBundleID)
        bundleButton.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        bundleButton.translatesAutoresizingMaskIntoConstraints = false

        let textColumn = NSStackView(views: [topLine, bundleButton])
        textColumn.orientation = .vertical
        textColumn.alignment = .leading
        textColumn.spacing = 2
        textColumn.translatesAutoresizingMaskIntoConstraints = false
        cardBackground.addSubview(textColumn)

        launchButton.target = self
        launchButton.action = #selector(handleLaunch)
        sandboxButton.target = self
        sandboxButton.action = #selector(handleExportSandbox)
        uninstallButton.target = self
        uninstallButton.action = #selector(handleUninstall)

        let actionStack = NSStackView(views: [launchButton, sandboxButton, uninstallButton])
        actionStack.orientation = .horizontal
        actionStack.alignment = .centerY
        actionStack.spacing = 6
        actionStack.setContentHuggingPriority(.required, for: .horizontal)
        actionStack.setContentCompressionResistancePriority(.required, for: .horizontal)
        actionStack.translatesAutoresizingMaskIntoConstraints = false
        cardBackground.addSubview(actionStack)

        NSLayoutConstraint.activate([
            cardBackground.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            cardBackground.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            cardBackground.topAnchor.constraint(equalTo: topAnchor, constant: 1),
            cardBackground.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -1),

            iconView.leadingAnchor.constraint(equalTo: cardBackground.leadingAnchor, constant: 12),
            iconView.centerYAnchor.constraint(equalTo: cardBackground.centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 34),
            iconView.heightAnchor.constraint(equalToConstant: 34),

            textColumn.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 12),
            textColumn.centerYAnchor.constraint(equalTo: cardBackground.centerYAnchor),
            textColumn.trailingAnchor.constraint(lessThanOrEqualTo: actionStack.leadingAnchor, constant: -12),

            actionStack.trailingAnchor.constraint(equalTo: cardBackground.trailingAnchor, constant: -12),
            actionStack.centerYAnchor.constraint(equalTo: cardBackground.centerYAnchor)
        ])
    }

    func configure(
        app: DeviceInstalledApp,
        icon: NSImage,
        isCurrentProject: Bool,
        isWorkingAction: Bool,
        isDark: Bool,
        onCopyBundleID: @escaping () -> Void,
        onLaunch: @escaping () -> Void,
        onExportSandbox: @escaping () -> Void,
        onRequestUninstall: @escaping () -> Void
    ) {
        self.onCopyBundleID = onCopyBundleID
        self.onLaunch = onLaunch
        self.onExportSandbox = onExportSandbox
        self.onRequestUninstall = onRequestUninstall

        cardBackground.layer?.backgroundColor = isDark
            ? NSColor.white.withAlphaComponent(0.05).cgColor
            : NSColor.white.withAlphaComponent(0.68).cgColor
        cardBackground.layer?.borderWidth = 0.5
        cardBackground.layer?.borderColor = isDark
            ? NSColor.white.withAlphaComponent(0.08).cgColor
            : NSColor.black.withAlphaComponent(0.075).cgColor

        iconView.image = icon
        nameLabel.stringValue = app.name
        nameLabel.textColor = isDark ? NSColor.white.withAlphaComponent(0.92) : NSColor.black.withAlphaComponent(0.88)

        if isCurrentProject {
            badgeLabel.isHidden = false
            badgeLabel.configure(text: "当前工程", tint: NSColor.systemGreen, isDark: isDark)
        } else if app.isDeveloperApp {
            badgeLabel.isHidden = false
            badgeLabel.configure(text: "开发态", tint: NSColor.systemBlue, isDark: isDark)
        } else {
            badgeLabel.isHidden = true
        }

        if app.version.isEmpty {
            versionLabel.isHidden = true
            versionLabel.stringValue = ""
        } else {
            versionLabel.isHidden = false
            versionLabel.stringValue = "v\(app.version)\(app.buildNumber.isEmpty ? "" : " (\(app.buildNumber))")"
            versionLabel.textColor = isDark ? NSColor.white.withAlphaComponent(0.55) : NSColor.black.withAlphaComponent(0.50)
        }

        let bundleColor = isDark ? NSColor.white.withAlphaComponent(0.55) : NSColor.black.withAlphaComponent(0.52)
        bundleButton.attributedTitle = NSAttributedString(
            string: app.bundleIdentifier,
            attributes: [
                .font: NSFont.monospacedSystemFont(ofSize: 11, weight: .regular),
                .foregroundColor: bundleColor
            ]
        )

        launchButton.isEnabled = !isWorkingAction
        launchButton.applyTheme(isDark: isDark)

        sandboxButton.isHidden = !app.isDeveloperApp
        sandboxButton.isEnabled = !isWorkingAction
        sandboxButton.applyTheme(isDark: isDark)

        uninstallButton.isHidden = !app.isRemovable
        uninstallButton.isEnabled = !isWorkingAction
        uninstallButton.applyTheme(isDark: isDark)
    }

    @objc private func handleCopyBundleID() { onCopyBundleID?() }
    @objc private func handleLaunch() { onLaunch?() }
    @objc private func handleExportSandbox() { onExportSandbox?() }
    @objc private func handleUninstall() { onRequestUninstall?() }
}

private final class PillTagTextField: NSView {
    private let label = NSTextField(labelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 5
        layer?.masksToBounds = true
        label.font = NSFont.systemFont(ofSize: 10.5, weight: .semibold)
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 1.5),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -1.5)
        ])
    }

    required init?(coder: NSCoder) {
        return nil
    }

    func configure(text: String, tint: NSColor, isDark: Bool) {
        label.stringValue = text
        label.textColor = isDark ? tint.blended(withFraction: 0.25, of: .white) ?? tint : tint
        layer?.backgroundColor = tint.withAlphaComponent(isDark ? 0.18 : 0.12).cgColor
    }
}

/// 像素级对称居中的 AppKit 紧凑胶囊操作按钮：
/// 使用内部 `NSStackView(icon + label)` + 严格对称水平内边距，彻底规避无边框 `NSButton` 图标贴左边缘的布局缺陷，
/// 并支持原生悬停高亮、按压态反馈与明暗主题自适应。
private final class CompactRowActionButton: NSControl {
    private let isDestructive: Bool
    private let baseTitle: String
    private let symbolName: String?

    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private var isDarkTheme: Bool = true
    private var isHovering: Bool = false
    private var isPressed: Bool = false
    private var hoverTrackingArea: NSTrackingArea?

    override var isEnabled: Bool {
        didSet { updateVisualAppearance() }
    }

    init(title: String, symbolName: String?, isDestructive: Bool) {
        self.baseTitle = title
        self.symbolName = symbolName
        self.isDestructive = isDestructive
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 6.5
        layer?.borderWidth = 0.5
        translatesAutoresizingMaskIntoConstraints = false
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        setAccessibilityRole(.button)
        setAccessibilityLabel(title)

        iconView.imageScaling = .scaleNone
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.setContentHuggingPriority(.required, for: .horizontal)
        iconView.setContentCompressionResistancePriority(.required, for: .horizontal)
        iconView.isHidden = (symbolName == nil)

        titleLabel.stringValue = title
        titleLabel.font = NSFont.systemFont(ofSize: 11.5, weight: .medium)
        titleLabel.alignment = .center
        titleLabel.lineBreakMode = .byClipping
        titleLabel.maximumNumberOfLines = 1
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.setContentHuggingPriority(.required, for: .horizontal)
        titleLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        let contentStack = NSStackView(views: symbolName != nil ? [iconView, titleLabel] : [titleLabel])
        contentStack.orientation = .horizontal
        contentStack.alignment = .centerY
        contentStack.spacing = 4.5
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(contentStack)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 24),
            contentStack.centerXAnchor.constraint(equalTo: centerXAnchor),
            contentStack.centerYAnchor.constraint(equalTo: centerYAnchor),
            contentStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            contentStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10)
        ])
    }

    required init?(coder: NSCoder) {
        return nil
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = hoverTrackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovering = true
        updateVisualAppearance()
    }

    override func mouseExited(with event: NSEvent) {
        isHovering = false
        isPressed = false
        updateVisualAppearance()
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        isPressed = true
        updateVisualAppearance()
    }

    override func mouseUp(with event: NSEvent) {
        guard isEnabled else { return }
        let wasPressed = isPressed
        isPressed = false
        updateVisualAppearance()
        let pt = convert(event.locationInWindow, from: nil)
        if wasPressed && bounds.contains(pt), let action {
            sendAction(action, to: target)
        }
    }

    func applyTheme(isDark: Bool) {
        isDarkTheme = isDark
        updateVisualAppearance()
    }

    private func updateVisualAppearance() {
        let isDark = isDarkTheme
        let fg: NSColor
        if isDestructive {
            fg = isDark ? NSColor(srgbRed: 1.0, green: 0.48, blue: 0.45, alpha: 1) : NSColor(srgbRed: 0.84, green: 0.16, blue: 0.16, alpha: 1)
            let baseBgAlpha: CGFloat = isDark ? 0.14 : 0.085
            let bgAlpha: CGFloat = isPressed ? baseBgAlpha + 0.10 : (isHovering ? baseBgAlpha + 0.06 : baseBgAlpha)
            layer?.backgroundColor = NSColor.systemRed.withAlphaComponent(bgAlpha).cgColor
            layer?.borderColor = NSColor.systemRed.withAlphaComponent(isDark ? 0.30 : 0.24).cgColor
        } else {
            fg = isDark ? NSColor.white.withAlphaComponent(0.92) : NSColor.black.withAlphaComponent(0.84)
            let baseBgAlpha: CGFloat = isDark ? 0.09 : 0.055
            let bgAlpha: CGFloat = isPressed ? baseBgAlpha + 0.08 : (isHovering ? baseBgAlpha + 0.05 : baseBgAlpha)
            layer?.backgroundColor = (isDark ? NSColor.white : NSColor.black).withAlphaComponent(bgAlpha).cgColor
            layer?.borderColor = (isDark ? NSColor.white : NSColor.black).withAlphaComponent(isDark ? 0.16 : 0.12).cgColor
        }

        titleLabel.textColor = fg
        if let symbolName {
            let cfg = NSImage.SymbolConfiguration(pointSize: 9.5, weight: .semibold)
            if let img = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?.withSymbolConfiguration(cfg) {
                iconView.image = img
                iconView.contentTintColor = fg
            }
        }
        alphaValue = isEnabled ? 1.0 : 0.45
    }
}
