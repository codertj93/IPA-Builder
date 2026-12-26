import Foundation
import SwiftUI
import AppKit

// MARK: - AppKit NSTableView 多列虚拟化网络请求瀑布流

private final class SubtleSelectionRowView: NSTableRowView {
    override var isEmphasized: Bool {
        get { false }
        set {}
    }

    override func drawSelection(in dirtyRect: NSRect) {
        guard selectionHighlightStyle != .none else { return }
        let inset = bounds.insetBy(dx: 4, dy: 1)
        let path = NSBezierPath(roundedRect: inset, xRadius: 6, yRadius: 6)
        NSColor.controlAccentColor.withAlphaComponent(0.18).setFill()
        path.fill()
        NSColor.controlAccentColor.withAlphaComponent(0.32).setStroke()
        path.lineWidth = 0.75
        path.stroke()
    }
}

private final class WaterfallEntryCellView: NSTableCellView {
    let statusLabel = NSTextField(labelWithString: "")
    let methodLabel = NSTextField(labelWithString: "")
    let pathLabel = NSTextField(labelWithString: "")
    let hostLabel = NSTextField(labelWithString: "")
    let durationLabel = NSTextField(labelWithString: "")
    let heatTrack = NSView()
    let heatFill = NSView()
    let sizeLabel = NSTextField(labelWithString: "")

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier

        pathLabel.lineBreakMode = .byTruncatingTail
        hostLabel.lineBreakMode = .byTruncatingMiddle
        durationLabel.alignment = .right
        sizeLabel.alignment = .right

        heatTrack.wantsLayer = true
        heatTrack.layer?.cornerRadius = 1.5
        heatFill.wantsLayer = true
        heatFill.layer?.cornerRadius = 1.5
        heatTrack.addSubview(heatFill)

        for v in [statusLabel, methodLabel, pathLabel, hostLabel, durationLabel, heatTrack, sizeLabel] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }

        let compact = identifier.rawValue == "CompactEntryCell"
        sizeLabel.isHidden = compact
        durationLabel.isHidden = compact
        heatTrack.isHidden = compact
        NSLayoutConstraint.activate([
            statusLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            statusLabel.widthAnchor.constraint(equalToConstant: 48),
            statusLabel.centerYAnchor.constraint(equalTo: centerYAnchor),

            methodLabel.leadingAnchor.constraint(equalTo: statusLabel.trailingAnchor, constant: 8),
            methodLabel.widthAnchor.constraint(equalToConstant: 44),
            methodLabel.centerYAnchor.constraint(equalTo: centerYAnchor),

            sizeLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            sizeLabel.widthAnchor.constraint(equalToConstant: compact ? 0 : 56),
            sizeLabel.centerYAnchor.constraint(equalTo: centerYAnchor),

            durationLabel.trailingAnchor.constraint(equalTo: sizeLabel.leadingAnchor, constant: compact ? 0 : -8),
            durationLabel.widthAnchor.constraint(equalToConstant: compact ? 0 : 54),
            durationLabel.topAnchor.constraint(equalTo: topAnchor, constant: 8),

            heatTrack.trailingAnchor.constraint(equalTo: durationLabel.trailingAnchor),
            heatTrack.widthAnchor.constraint(equalToConstant: 46),
            heatTrack.heightAnchor.constraint(equalToConstant: 3),
            heatTrack.topAnchor.constraint(equalTo: durationLabel.bottomAnchor, constant: 4),

            pathLabel.leadingAnchor.constraint(equalTo: methodLabel.trailingAnchor, constant: 8),
            pathLabel.trailingAnchor.constraint(lessThanOrEqualTo: durationLabel.leadingAnchor, constant: -8),
            pathLabel.topAnchor.constraint(equalTo: topAnchor, constant: 5),

            hostLabel.leadingAnchor.constraint(equalTo: pathLabel.leadingAnchor),
            hostLabel.trailingAnchor.constraint(lessThanOrEqualTo: durationLabel.leadingAnchor, constant: -8),
            hostLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -5)
        ])
    }

    required init?(coder: NSCoder) {
        return nil
    }
}

struct NetworkWaterfallTableView: NSViewRepresentable {
    let compact: Bool
    let suspended: Bool
    let entries: [NetworkCaptureEntry]
    let selectedID: UUID?
    let starredIDs: Set<UUID>
    let diffBaselineID: UUID?
    let autoScrollToLatest: Bool
    let onSelect: (UUID?) -> Void
    let onDoubleClick: (UUID) -> Void
    let onToggleStar: (UUID) -> Void
    let onSetDiffBaseline: (NetworkCaptureEntry) -> Void
    let onCompareWithBaseline: (NetworkCaptureEntry) -> Void
    let onCreateMock: (NetworkCaptureEntry) -> Void
    let onCreateMapRemote: (NetworkCaptureEntry) -> Void
    let onEditReplay: (NetworkCaptureEntry) -> Void
    let onPinHost: (String) -> Void
    let onMuteHost: (String) -> Void
    let onBypassHost: (String) -> Void
    let onCopyCurl: (NetworkCaptureEntry) -> Void
    let onCopyQABug: (NetworkCaptureEntry) -> Void
    var onCreateBreakpoint: ((NetworkCaptureEntry, Bool, Bool) -> Void)? = nil
    var onPushAnomalyToBot: ((NetworkCaptureEntry) -> Void)? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.automaticallyAdjustsContentInsets = false
        scroll.clipsToBounds = true

        let table = NSTableView()
        table.style = .plain
        table.headerView = nil
        table.backgroundColor = .clear
        table.rowHeight = 42
        table.intercellSpacing = NSSize(width: 0, height: 1)
        table.selectionHighlightStyle = .regular
        table.usesAlternatingRowBackgroundColors = false
        table.allowsEmptySelection = true

        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("request"))
        col.resizingMask = .autoresizingMask
        table.addTableColumn(col)

        table.delegate = context.coordinator
        table.dataSource = context.coordinator
        table.target = context.coordinator
        table.doubleAction = #selector(Coordinator.handleDoubleClick)
        table.menu = context.coordinator.buildContextMenu()

        scroll.documentView = table
        context.coordinator.tableView = table
        return scroll
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        guard !suspended else { return }
        let coordinator = context.coordinator
        let enabledFollowing = !coordinator.parent.autoScrollToLatest && autoScrollToLatest
        let layoutChanged = coordinator.parent.compact != compact
        coordinator.parent = self
        guard let table = coordinator.tableView else { return }
        let previous = coordinator.entries
        let atBottom = table.visibleRect.maxY >= table.bounds.maxY - 2
        let visible = table.rows(in: table.visibleRect)
        let anchor = previous.indices.contains(visible.location) ? previous[visible.location].id : nil
        let delta = anchor == nil ? 0 : table.visibleRect.minY - table.rect(ofRow: visible.location).minY
        let metadataChanged = coordinator.lastStarredIDs != starredIDs || coordinator.lastDiffBaselineID != diffBaselineID
        let appendOnly = entries.count > previous.count && zip(previous, entries).allSatisfy { $0.id == $1.id }
        let changed = previous.count != entries.count || !zip(previous, entries).allSatisfy { $0.id == $1.id }
        let oldMaximum = coordinator.maxDurationMs
        coordinator.entries = entries
        coordinator.lastStarredIDs = starredIDs
        coordinator.lastDiffBaselineID = diffBaselineID
        coordinator.applyingUpdates = true
        defer { coordinator.applyingUpdates = false }
        if appendOnly && !layoutChanged {
            coordinator.maxDurationMs = entries.dropFirst(previous.count).reduce(oldMaximum) { max($0, $1.durationMs) }
            table.insertRows(at: IndexSet(integersIn: previous.count..<entries.count), withAnimation: [])
        } else if changed || layoutChanged {
            coordinator.maxDurationMs = entries.reduce(500) { max($0, $1.durationMs) }
            table.reloadData()
            if !atBottom, let anchor, let index = entries.firstIndex(where: { $0.id == anchor }) {
                table.scroll(NSPoint(x: 0, y: table.rect(ofRow: index).minY + delta))
            }
        }
        if metadataChanged || coordinator.maxDurationMs != oldMaximum {
            let rows = table.rows(in: table.visibleRect)
            if rows.length > 0 {
                table.reloadData(forRowIndexes: IndexSet(integersIn: rows.location..<NSMaxRange(rows)),
                                 columnIndexes: IndexSet(integersIn: 0..<table.numberOfColumns))
            }
        }
        if !entries.isEmpty && (enabledFollowing || (autoScrollToLatest && changed && atBottom && selectedID == nil)) {
            table.scrollRowToVisible(entries.count - 1)
        }
        if let selID = selectedID, let idx = entries.firstIndex(where: { $0.id == selID }) {
            if table.selectedRow != idx {
                table.selectRowIndexes(IndexSet(integer: idx), byExtendingSelection: false)
            }
        } else if table.selectedRow != -1 {
            table.deselectAll(nil)
        }
    }

    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSMenuItemValidation {
        func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
            guard let entry = targetEntry() else { return false }
            return menuItem.action != #selector(handleEditReplay) || entry.canReplay
        }

        var parent: NetworkWaterfallTableView
        var entries: [NetworkCaptureEntry] = []
        var lastStarredIDs: Set<UUID> = []
        var lastDiffBaselineID: UUID? = nil
        var applyingUpdates = false
        var maxDurationMs: Int = 500
        weak var tableView: NSTableView?

        init(parent: NetworkWaterfallTableView) {
            self.parent = parent
            self.entries = parent.entries
            self.maxDurationMs = parent.entries.reduce(500) { max($0, $1.durationMs) }
            self.lastStarredIDs = parent.starredIDs
            self.lastDiffBaselineID = parent.diffBaselineID
        }

        func numberOfRows(in tableView: NSTableView) -> Int {
            entries.count
        }

        func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
            let id = NSUserInterfaceItemIdentifier("SubtleRow")
            if let existing = tableView.makeView(withIdentifier: id, owner: self) as? SubtleSelectionRowView {
                return existing
            }
            let v = SubtleSelectionRowView()
            v.identifier = id
            return v
        }

        func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
            guard row < entries.count else { return 42 }
            return entries[row].isMarker ? 26 : 42
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard row < entries.count else { return nil }
            let item = entries[row]
            let cellID = NSUserInterfaceItemIdentifier(item.isMarker ? "MarkerCell" : (parent.compact ? "CompactEntryCell" : "MultiColumnEntryCell"))

            if item.isMarker {
                let cell = (tableView.makeView(withIdentifier: cellID, owner: self) as? NSTableCellView) ?? {
                    let c = NSTableCellView()
                    c.identifier = cellID
                    let label = NSTextField(labelWithString: "")
                    label.translatesAutoresizingMaskIntoConstraints = false
                    label.tag = 10
                    c.addSubview(label)
                    NSLayoutConstraint.activate([
                        label.leadingAnchor.constraint(equalTo: c.leadingAnchor, constant: 12),
                        label.trailingAnchor.constraint(equalTo: c.trailingAnchor, constant: -12),
                        label.centerYAnchor.constraint(equalTo: c.centerYAnchor)
                    ])
                    return c
                }()
                let label = cell.viewWithTag(10) as? NSTextField
                label?.stringValue = "⚑  \(item.markerLabel ?? "")"
                label?.font = NSFont.systemFont(ofSize: 11, weight: .semibold)
                label?.textColor = .systemIndigo
                return cell
            }

            let cell = (tableView.makeView(withIdentifier: cellID, owner: self) as? WaterfallEntryCellView)
                ?? WaterfallEntryCellView(identifier: cellID)

            let kindBadge = item.kind.badgeText
            let statusText: String = {
                if item.kind == .mocked { return "MOCK" }
                if item.kind == .mappedRemote { return item.statusCode.map { "\($0)" } ?? "MAP" }
                if let code = item.statusCode { return "\(code)" }
                return kindBadge
            }()
            cell.statusLabel.stringValue = statusText
            cell.statusLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .bold)
            let statusNSColor: NSColor = {
                if item.kind == .mocked || item.kind == .mappedRemote { return NSColor.systemPurple }
                if item.kind == .websocket { return NSColor.systemTeal }
                if item.isError { return NSColor.systemRed }
                if let code = item.statusCode, (200..<300).contains(code) { return NSColor.systemGreen }
                return NSColor.secondaryLabelColor
            }()
            cell.statusLabel.textColor = statusNSColor

            cell.methodLabel.stringValue = item.method
            cell.methodLabel.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .semibold)
            let methodNSColor: NSColor = {
                switch item.method.uppercased() {
                case "GET": return NSColor.systemBlue
                case "POST": return NSColor.systemGreen
                case "PUT", "PATCH": return NSColor.systemOrange
                case "DELETE": return NSColor.systemRed
                case "WS": return NSColor.systemTeal
                default: return NSColor.secondaryLabelColor
                }
            }()
            cell.methodLabel.textColor = methodNSColor

            let isStarred = parent.starredIDs.contains(item.id)
            let isDiffBase = parent.diffBaselineID == item.id
            let prefixMarks = (isStarred ? "★ " : "") + (isDiffBase ? "⇄ " : "")
            let fullPath = item.query.isEmpty ? item.path : "\(item.path)?\(item.query)"
            cell.toolTip = fullPath + " · \(item.durationMs) ms · " + item.formattedSize
            cell.pathLabel.stringValue = prefixMarks + fullPath
            cell.pathLabel.font = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .medium)
            cell.pathLabel.textColor = item.isError ? NSColor.systemRed : (isStarred ? NSColor.systemOrange : NSColor.labelColor)

            let subtitleSuffix = item.mappedRemoteRuleName.map { "映射→\($0)" } ?? kindBadge
            cell.hostLabel.stringValue = "\(item.host) · \(subtitleSuffix)"
            cell.hostLabel.font = NSFont.systemFont(ofSize: 10.5)
            cell.hostLabel.textColor = item.kind == .mappedRemote ? NSColor.systemPurple : NSColor.secondaryLabelColor

            cell.durationLabel.stringValue = item.durationMs >= 1000
                ? String(format: "%.2fs", Double(item.durationMs) / 1000.0)
                : "\(item.durationMs)ms"
            cell.durationLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: item.durationMs >= 1000 ? .semibold : .regular)
            cell.durationLabel.textColor = item.durationMs >= 3000 ? NSColor.systemRed : (item.durationMs >= 1000 ? NSColor.systemOrange : NSColor.secondaryLabelColor)

            let ratio = max(0.08, min(1.0, CGFloat(item.durationMs) / CGFloat(max(maxDurationMs, 1))))
            let heatColor: NSColor = item.durationMs >= 3000
                ? NSColor.systemRed
                : (item.durationMs >= 1000 ? NSColor.systemOrange : NSColor.systemTeal)
            cell.heatTrack.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.08).cgColor
            cell.heatFill.layer?.backgroundColor = heatColor.withAlphaComponent(0.75).cgColor
            cell.heatFill.frame = NSRect(x: 0, y: 0, width: max(3, floor(46.0 * ratio)), height: 3)

            cell.sizeLabel.stringValue = item.formattedSize
            cell.sizeLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
            cell.sizeLabel.textColor = NSColor.tertiaryLabelColor

            return cell
        }

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard !applyingUpdates, let table = tableView else { return }
            let row = table.selectedRow
            if row >= 0 && row < entries.count {
                parent.onSelect(entries[row].id)
            } else {
                parent.onSelect(nil)
            }
        }

        func buildContextMenu() -> NSMenu {
            let menu = NSMenu()
            menu.addItem(NSMenuItem(title: "标星 / 取消收藏", action: #selector(handleToggleStar), keyEquivalent: ""))
            menu.addItem(NSMenuItem(title: "设为 Diff 对比基准", action: #selector(handleSetDiffBase), keyEquivalent: ""))
            menu.addItem(NSMenuItem(title: "与基准执行 Diff 对比…", action: #selector(handleCompareDiff), keyEquivalent: ""))
            menu.addItem(.separator())
            menu.addItem(NSMenuItem(title: "Mock 此接口响应…", action: #selector(handleCreateMock), keyEquivalent: ""))
            menu.addItem(NSMenuItem(title: "Map Remote 环境映射…", action: #selector(handleCreateMapRemote), keyEquivalent: ""))
            let bpParent = NSMenuItem(title: "设为断点（拦截改包）", action: nil, keyEquivalent: "")
            let bpSub = NSMenu()
            let bpBoth = NSMenuItem(title: "请求 + 响应双向断点", action: #selector(handleCreateBreakpointBoth), keyEquivalent: "")
            let bpReq = NSMenuItem(title: "仅拦截请求", action: #selector(handleCreateBreakpointRequest), keyEquivalent: "")
            let bpRes = NSMenuItem(title: "仅拦截响应", action: #selector(handleCreateBreakpointResponse), keyEquivalent: "")
            for sub in [bpBoth, bpReq, bpRes] {
                sub.target = self
                bpSub.addItem(sub)
            }
            bpParent.submenu = bpSub
            menu.addItem(bpParent)
            menu.addItem(NSMenuItem(title: "修改参数并重发…", action: #selector(handleEditReplay), keyEquivalent: ""))
            menu.addItem(.separator())
            menu.addItem(NSMenuItem(title: "复制为 cURL 命令", action: #selector(handleCopyCurl), keyEquivalent: ""))
            menu.addItem(NSMenuItem(title: "复制 QA 缺陷单（自动脱敏）", action: #selector(handleCopyQABug), keyEquivalent: ""))
            menu.addItem(NSMenuItem(title: "推送脱敏异常摘要至办公群…", action: #selector(handlePushAnomalyToBot), keyEquivalent: ""))
            menu.addItem(.separator())
            menu.addItem(NSMenuItem(title: "置顶关注此域名", action: #selector(handlePinHost), keyEquivalent: ""))
            menu.addItem(NSMenuItem(title: "静音隐藏此域名（过滤噪音）", action: #selector(handleMuteHost), keyEquivalent: ""))
            menu.addItem(NSMenuItem(title: "将此域名设为「直连放行」", action: #selector(handleBypassHost), keyEquivalent: ""))
            for item in menu.items {
                item.target = self
            }
            return menu
        }

        @objc func handleDoubleClick() {
            guard let table = tableView else { return }
            let row = table.clickedRow
            guard row >= 0, row < entries.count, !entries[row].isMarker else { return }
            parent.onDoubleClick(entries[row].id)
        }

        private func targetEntry() -> NetworkCaptureEntry? {
            guard let table = tableView else { return nil }
            let row = table.clickedRow >= 0 ? table.clickedRow : table.selectedRow
            guard row >= 0, row < entries.count, !entries[row].isMarker else { return nil }
            return entries[row]
        }

        @objc private func handleToggleStar() {
            if let entry = targetEntry() { parent.onToggleStar(entry.id) }
        }
        @objc private func handleSetDiffBase() {
            if let entry = targetEntry() { parent.onSetDiffBaseline(entry) }
        }
        @objc private func handleCompareDiff() {
            if let entry = targetEntry() { parent.onCompareWithBaseline(entry) }
        }
        @objc private func handleCreateMock() {
            if let entry = targetEntry() { parent.onCreateMock(entry) }
        }
        @objc private func handleCreateMapRemote() {
            if let entry = targetEntry() { parent.onCreateMapRemote(entry) }
        }
        @objc private func handleCreateBreakpointBoth() {
            if let entry = targetEntry() { parent.onCreateBreakpoint?(entry, true, true) }
        }
        @objc private func handleCreateBreakpointRequest() {
            if let entry = targetEntry() { parent.onCreateBreakpoint?(entry, true, false) }
        }
        @objc private func handleCreateBreakpointResponse() {
            if let entry = targetEntry() { parent.onCreateBreakpoint?(entry, false, true) }
        }
        @objc private func handleEditReplay() {
            if let entry = targetEntry() { parent.onEditReplay(entry) }
        }
        @objc private func handleCopyCurl() {
            if let entry = targetEntry() { parent.onCopyCurl(entry) }
        }
        @objc private func handleCopyQABug() {
            if let entry = targetEntry() { parent.onCopyQABug(entry) }
        }
        @objc private func handlePushAnomalyToBot() {
            if let entry = targetEntry() { parent.onPushAnomalyToBot?(entry) }
        }
        @objc private func handlePinHost() {
            if let entry = targetEntry() { parent.onPinHost(entry.host) }
        }
        @objc private func handleMuteHost() {
            if let entry = targetEntry() { parent.onMuteHost(entry.host) }
        }
        @objc private func handleBypassHost() {
            if let entry = targetEntry() { parent.onBypassHost(entry.host) }
        }
    }
}
