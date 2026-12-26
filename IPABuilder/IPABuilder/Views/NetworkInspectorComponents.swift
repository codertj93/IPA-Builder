import SwiftUI
import AppKit
import UniformTypeIdentifiers

// MARK: - 原生 AppKit 可鼠标自由划选/复制/原地高亮搜索的代码查看器（彻底解决 SwiftUI Text 划选失灵问题）

// MARK: - 原生 AppKit 自适应完整高度滚动容器（彻底攻克响应体截断/不完整/Resize 不同步问题）

fileprivate final class ResponsiveCodeScrollView: NSScrollView {
    var wrapLines: Bool = true
    weak var codeTextView: NSTextView?
    private var isSyncingGeometry = false

    override func layout() {
        super.layout()
        syncTextViewGeometry()
    }

    func syncTextViewGeometry() {
        guard !isSyncingGeometry,
              let textView = codeTextView,
              let container = textView.textContainer,
              let layoutManager = textView.layoutManager else { return }

        let visibleSize = contentSize
        guard visibleSize.width > 10 else { return }

        isSyncingGeometry = true
        defer { isSyncingGeometry = false }

        let insetH = textView.textContainerInset.width * 2
        let insetV = textView.textContainerInset.height * 2

        if wrapLines {
            let targetWidth = max(visibleSize.width, 120)
            container.widthTracksTextView = false
            let desiredContainerWidth = max(targetWidth - insetH, 80)
            if abs(container.containerSize.width - desiredContainerWidth) > 0.5 || container.containerSize.height < 1_000_000 {
                container.containerSize = NSSize(
                    width: desiredContainerWidth,
                    height: CGFloat.greatestFiniteMagnitude
                )
            }
            textView.isHorizontallyResizable = false
            textView.minSize = NSSize(width: targetWidth, height: visibleSize.height)
            textView.maxSize = NSSize(width: targetWidth, height: CGFloat.greatestFiniteMagnitude)
            layoutManager.ensureLayout(for: container)
            let usedRect = layoutManager.usedRect(for: container)
            let targetHeight = max(ceil(usedRect.height + insetV + 24), visibleSize.height)
            if abs(textView.frame.width - targetWidth) > 0.5 || abs(textView.frame.height - targetHeight) > 0.5 {
                textView.setFrameSize(NSSize(width: targetWidth, height: targetHeight))
                reflectScrolledClipView(contentView)
            }
        } else {
            container.widthTracksTextView = false
            container.containerSize = NSSize(
                width: CGFloat.greatestFiniteMagnitude,
                height: CGFloat.greatestFiniteMagnitude
            )
            textView.isHorizontallyResizable = true
            textView.minSize = NSSize(width: visibleSize.width, height: visibleSize.height)
            textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
            layoutManager.ensureLayout(for: container)
            let usedRect = layoutManager.usedRect(for: container)
            let targetWidth = max(ceil(usedRect.width + insetH + 24), visibleSize.width)
            let targetHeight = max(ceil(usedRect.height + insetV + 24), visibleSize.height)
            if abs(textView.frame.width - targetWidth) > 0.5 || abs(textView.frame.height - targetHeight) > 0.5 {
                textView.setFrameSize(NSSize(width: targetWidth, height: targetHeight))
                reflectScrolledClipView(contentView)
            }
        }
    }
}

/// 严格自裁切的独立行号槽视图（替代旧式 NSRulerView）：
/// 彻底根治 macOS 14+/26+ 下 NSRulerView 跟随 NSScrollView safeArea / contentInsets 向上溢出并穿透上方工具栏绘制垂直分割线的 AppKit 缺陷。
fileprivate final class CodeLineNumberGutterView: NSView {
    weak var scrollView: NSScrollView?
    weak var codeTextView: NSTextView?
    var isDarkMode: Bool = true {
        didSet { needsDisplay = true }
    }
    var lineFontSize: CGFloat = 11.0 {
        didSet { needsDisplay = true }
    }

    override var isFlipped: Bool { true }

    init(scrollView: NSScrollView, textView: NSTextView) {
        self.scrollView = scrollView
        self.codeTextView = textView
        super.init(frame: .zero)
        self.wantsLayer = true
        self.clipsToBounds = true
        self.layer?.masksToBounds = true
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        self.wantsLayer = true
        self.clipsToBounds = true
        self.layer?.masksToBounds = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let clipRect = dirtyRect.intersection(bounds)
        guard !clipRect.isEmpty else { return }

        let bgColor = isDarkMode
            ? NSColor.white.withAlphaComponent(0.025)
            : NSColor.black.withAlphaComponent(0.025)
        bgColor.setFill()
        clipRect.fill()

        let sepColor = isDarkMode
            ? NSColor.white.withAlphaComponent(0.08)
            : NSColor.black.withAlphaComponent(0.08)
        sepColor.setFill()
        NSRect(x: bounds.width - 0.5, y: clipRect.minY, width: 0.5, height: clipRect.height).fill()

        guard let textView = codeTextView,
              let layoutManager = textView.layoutManager,
              let container = textView.textContainer else { return }

        let nsString = textView.string as NSString
        guard nsString.length > 0 else { return }

        let visibleRect = scrollView?.contentView.bounds ?? textView.visibleRect
        let textInset = textView.textContainerInset
        let visibleGlyphRange = layoutManager.glyphRange(forBoundingRect: visibleRect, in: container)
        guard visibleGlyphRange.length > 0 else { return }

        let visibleCharRange = layoutManager.characterRange(forGlyphRange: visibleGlyphRange, actualGlyphRange: nil)

        var lineNumber = 1
        var scanIdx = 0
        while scanIdx < visibleCharRange.location {
            let lineRange = nsString.lineRange(for: NSRange(location: scanIdx, length: 0))
            if NSMaxRange(lineRange) <= scanIdx { break }
            lineNumber += 1
            scanIdx = NSMaxRange(lineRange)
        }

        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: max(9.5, lineFontSize - 2.0), weight: .regular),
            .foregroundColor: isDarkMode
                ? NSColor(calibratedWhite: 0.52, alpha: 1.0)
                : NSColor(calibratedWhite: 0.48, alpha: 1.0)
        ]

        var charIndex = visibleCharRange.location
        let maxChar = NSMaxRange(visibleCharRange)
        while charIndex < maxChar {
            let lineRange = nsString.lineRange(for: NSRange(location: charIndex, length: 0))
            let glyphIdx = layoutManager.glyphIndexForCharacter(at: lineRange.location)
            var lineRect = layoutManager.lineFragmentRect(forGlyphAt: glyphIdx, effectiveRange: nil, withoutAdditionalLayout: true)
            lineRect.origin.y += textInset.height - visibleRect.origin.y

            let label = "\(lineNumber)" as NSString
            let labelSize = label.size(withAttributes: attrs)
            let drawY = lineRect.minY + max(0, (lineRect.height - labelSize.height) * 0.45)
            if drawY + labelSize.height >= 0 && drawY <= bounds.height {
                let drawX = bounds.width - labelSize.width - 8
                label.draw(at: NSPoint(x: drawX, y: drawY), withAttributes: attrs)
            }

            lineNumber += 1
            let nextIdx = NSMaxRange(lineRange)
            if nextIdx <= charIndex { break }
            charIndex = nextIdx
        }
    }
}

/// 严格裁切边界的代码编辑器宿主容器：左槽行号 + 右侧滚动文本区并行排布，杜绝任何像素越界渗透到父视图。
fileprivate final class CodeEditorContainerView: NSView {
    let gutterView: CodeLineNumberGutterView
    let scrollView: ResponsiveCodeScrollView

    var showsGutter: Bool = true {
        didSet {
            guard oldValue != showsGutter else { return }
            needsLayout = true
            layoutSubtreeIfNeeded()
        }
    }

    var gutterWidth: CGFloat = 40 {
        didSet {
            guard abs(oldValue - gutterWidth) > 0.5 else { return }
            needsLayout = true
            layoutSubtreeIfNeeded()
        }
    }

    override var isFlipped: Bool { true }

    init(scrollView: ResponsiveCodeScrollView, gutterView: CodeLineNumberGutterView) {
        self.scrollView = scrollView
        self.gutterView = gutterView
        super.init(frame: .zero)
        self.wantsLayer = true
        self.clipsToBounds = true
        self.layer?.masksToBounds = true
        addSubview(gutterView)
        addSubview(scrollView)
    }

    required init?(coder: NSCoder) {
        return nil
    }

    override func layout() {
        super.layout()
        let gw: CGFloat = showsGutter ? gutterWidth : 0
        gutterView.isHidden = !showsGutter
        gutterView.frame = NSRect(x: 0, y: 0, width: gw, height: bounds.height)
        scrollView.frame = NSRect(x: gw, y: 0, width: max(0, bounds.width - gw), height: bounds.height)
        scrollView.syncTextViewGeometry()
        gutterView.needsDisplay = true
    }
}

/// 纯值语法高亮令牌类型（绝不跨线程构造或传递 `NSAttributedString` / `NSColor`）。
nonisolated enum HighlightTokenKind: UInt8, Sendable {
    case jsonKey
    case jsonString
    case jsonNumber
    case jsonBool
    case codeKeyword
    case codeType
    case codeAttr
    case codeString
    case codeComment
}

nonisolated struct HighlightTokenSpan: Sendable, Equatable {
    let location: Int
    let length: Int
    let kind: HighlightTokenKind
}

nonisolated struct HighlightRangeSpan: Sendable, Equatable {
    let location: Int
    let length: Int
}

nonisolated struct HighlightComputationResult: Sendable {
    let tokens: [HighlightTokenSpan]
    let matchRanges: [HighlightRangeSpan]
    let utf16Length: Int
}

struct SelectableCodeTextView: NSViewRepresentable {
    nonisolated static let asyncHighlightThresholdBytes = 8 * 1024
    nonisolated static let maxSyntaxHighlightBytes = 200_000
    let contentID: String
    let text: String
    let isJSON: Bool
    let isHex: Bool
    var isSourceCode: Bool = false
    var knownLineCount: Int? = nil
    let wrapLines: Bool
    let fontSize: CGFloat
    var showLineNumbers: Bool = true
    let searchQuery: String
    let activeMatchIndex: Int
    let colorScheme: ColorScheme
    let onMatchCountChange: ((Int) -> Void)?

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> NSView {
        let scroll = ResponsiveCodeScrollView()
        scroll.wrapLines = wrapLines
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = !wrapLines
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.automaticallyAdjustsContentInsets = false
        scroll.clipsToBounds = true
        scroll.wantsLayer = true
        scroll.layer?.masksToBounds = true

        // 显式构建 TextKit 1 栈（NSTextStorage + NSLayoutManager + NSTextContainer），
        // 彻底避免 macOS 运行时从 TextKit 2 降级时偶发的文本高度计算不全或末尾裁切问题。
        let storage = NSTextStorage()
        let layoutManager = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(
            width: wrapLines ? 420 : CGFloat.greatestFiniteMagnitude,
            height: CGFloat.greatestFiniteMagnitude
        ))
        container.widthTracksTextView = false
        container.lineFragmentPadding = 2
        layoutManager.addTextContainer(container)
        storage.addLayoutManager(layoutManager)

        let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 444, height: 320), textContainer: container)
        textView.isEditable = false
        textView.isSelectable = true
        textView.drawsBackground = false
        textView.isRichText = true
        textView.importsGraphics = false
        textView.allowsUndo = false
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.textContainerInset = NSSize(width: 12, height: 12)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = !wrapLines
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)

        scroll.codeTextView = textView
        scroll.documentView = textView

        let gutter = CodeLineNumberGutterView(scrollView: scroll, textView: textView)
        gutter.isDarkMode = colorScheme == .dark
        gutter.lineFontSize = fontSize

        let host = CodeEditorContainerView(scrollView: scroll, gutterView: gutter)
        host.showsGutter = showLineNumbers && !isHex

        scroll.contentView.postsBoundsChangedNotifications = true
        let token = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification,
            object: scroll.contentView,
            queue: .main
        ) { [weak gutter] _ in
            gutter?.needsDisplay = true
        }

        context.coordinator.textView = textView
        context.coordinator.scrollView = scroll
        context.coordinator.gutterView = gutter
        context.coordinator.containerView = host
        context.coordinator.boundsObserver = token
        return host
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.highlightTask?.cancel()
        coordinator.highlightTask = nil
        coordinator.renderGeneration &+= 1
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        guard let host = nsView as? CodeEditorContainerView,
              let textView = context.coordinator.textView else { return }
        if textView.isSelectable != context.environment.isEnabled {
            textView.isSelectable = context.environment.isEnabled
        }
        let scroll = host.scrollView
        let gutter = host.gutterView
        let coord = context.coordinator

        let wantGutter = showLineNumbers && !isHex
        if host.showsGutter != wantGutter {
            host.showsGutter = wantGutter
        }
        gutter.isDarkMode = colorScheme == .dark
        gutter.lineFontSize = max(10, min(22, fontSize))

        // 1. 换行模式同步
        var needsRelayout = false
        if coord.lastWrapLines != wrapLines {
            coord.lastWrapLines = wrapLines
            scroll.wrapLines = wrapLines
            scroll.hasHorizontalScroller = !wrapLines
            needsRelayout = true
        }

        // 2. 轻量内容变化判定，避免 60ms 抓包刷帧时重置用户鼠标选中区域或反复 O(N) 比大字符串
        let trimmedQuery = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveFontSize = max(10, min(22, fontSize))
        let isDifferentEntry = coord.lastContentID != contentID
        let byteCount = text.utf8.count
        let signature = "\(contentID)-\(isJSON)-\(isHex)-\(isSourceCode)-\(wrapLines)-\(effectiveFontSize)-\(colorScheme == .dark ? 1 : 0)-\(trimmedQuery)-\(byteCount)"
        let contentChanged: Bool = {
            if coord.lastSignature != signature { return true }
            if coord.lastTextByteCount != byteCount { return true }
            if byteCount <= 1024 {
                return coord.lastText != text
            }
            return coord.lastTextPrefix != String(text.prefix(128)) || coord.lastTextSuffix != String(text.suffix(128))
        }()

        if contentChanged {
            coord.lastSignature = signature
            coord.lastText = byteCount <= 1024 ? text : ""
            coord.lastTextByteCount = byteCount
            coord.lastTextPrefix = byteCount <= 1024 ? "" : String(text.prefix(128))
            coord.lastTextSuffix = byteCount <= 1024 ? "" : String(text.suffix(128))
            coord.lastContentID = contentID
            coord.highlightTask?.cancel()
            coord.highlightTask = nil
            coord.renderGeneration &+= 1
            let generation = coord.renderGeneration

            let shouldUseTwoStageAsync = byteCount > Self.asyncHighlightThresholdBytes
                && (isJSON || isSourceCode || !trimmedQuery.isEmpty)

            let savedScroll = isDifferentEntry ? NSPoint.zero : scroll.contentView.bounds.origin
            let savedSelection = isDifferentEntry ? [] : textView.selectedRanges

            if shouldUseTwoStageAsync {
                // 阶段一（主线程同步提交）：零正则纯等宽文本立即上屏，稳定保 120Hz 帧预算（≤ 8ms）
                let plainAttr = Self.buildPlainAttributedText(
                    text: text,
                    isHex: isHex,
                    wrapLines: wrapLines,
                    fontSize: effectiveFontSize,
                    colorScheme: colorScheme
                )
                coord.matchRanges = []
                coord.lastActiveMatchIndex = activeMatchIndex
                textView.textStorage?.setAttributedString(plainAttr)
                let lineCount = knownLineCount ?? text.utf8.reduce(1) { $1 == 0x0A ? $0 + 1 : $0 }
                let digits = max(2, String(lineCount).count)
                host.gutterWidth = CGFloat(digits) * 7.5 + 18
                scroll.syncTextViewGeometry()
                gutter.needsDisplay = true
                if scroll.contentSize.width <= 10 {
                    DispatchQueue.main.async { [weak scroll, weak gutter] in
                        scroll?.syncTextViewGeometry()
                        gutter?.needsDisplay = true
                    }
                }
                scroll.contentView.scroll(to: savedScroll)
                scroll.reflectScrolledClipView(scroll.contentView)
                if !savedSelection.isEmpty, let storageLen = textView.textStorage?.length {
                    let safeSelection = savedSelection.filter { NSMaxRange($0.rangeValue) <= storageLen }
                    if !safeSelection.isEmpty { textView.selectedRanges = safeSelection }
                }

                // 阶段二（后台计算纯值令牌 → 主线程按代次合并属性并保持选区与滚动偏移）
                let snapshotText = text
                let snapshotIsJSON = isJSON
                let snapshotIsSource = isSourceCode
                let snapshotQuery = trimmedQuery
                let snapshotScheme = colorScheme
                let snapshotActiveIdx = activeMatchIndex
                let matchCallback = onMatchCountChange

                coord.highlightTask = Task.detached(priority: .userInitiated) {
                    let computed = Self.computeHighlightTokens(
                        text: snapshotText,
                        isJSON: snapshotIsJSON,
                        isSourceCode: snapshotIsSource,
                        searchQuery: snapshotQuery
                    )
                    guard !Task.isCancelled else { return }
                    await MainActor.run { [weak coord, weak textView, weak scroll] in
                        guard let coord,
                              let textView,
                              let scroll,
                              coord.renderGeneration == generation,
                              let storage = textView.textStorage,
                              storage.length == computed.utf16Length else {
                            return
                        }
                        let currentScroll = scroll.contentView.bounds.origin
                        let currentSelection = textView.selectedRanges

                        Self.applyHighlightTokens(
                            computed,
                            to: storage,
                            colorScheme: snapshotScheme,
                            activeMatchIndex: snapshotActiveIdx
                        )
                        let ranges = computed.matchRanges.map { NSRange(location: $0.location, length: $0.length) }
                        coord.matchRanges = ranges
                        coord.lastActiveMatchIndex = snapshotActiveIdx

                        if !currentSelection.isEmpty {
                            let safeSelection = currentSelection.filter { NSMaxRange($0.rangeValue) <= storage.length }
                            if !safeSelection.isEmpty { textView.selectedRanges = safeSelection }
                        }
                        if snapshotQuery.isEmpty {
                            scroll.contentView.scroll(to: currentScroll)
                            scroll.reflectScrolledClipView(scroll.contentView)
                        } else if !ranges.isEmpty {
                            let safeIdx = ((snapshotActiveIdx % ranges.count) + ranges.count) % ranges.count
                            textView.scrollRangeToVisible(ranges[safeIdx])
                        }
                        matchCallback?(ranges.count)
                    }
                }
            } else {
                // 小文本（≤ 8 KiB）直接同步渲染（< 0.3ms，无闪屏）
                let (attributed, ranges) = Self.buildAttributedText(
                    text: text,
                    isJSON: isJSON,
                    isHex: isHex,
                    isSourceCode: isSourceCode,
                    wrapLines: wrapLines,
                    fontSize: effectiveFontSize,
                    colorScheme: colorScheme,
                    searchQuery: trimmedQuery,
                    activeMatchIndex: activeMatchIndex
                )
                coord.matchRanges = ranges
                coord.lastActiveMatchIndex = activeMatchIndex
                textView.textStorage?.setAttributedString(attributed)
                let lineCount = knownLineCount ?? text.utf8.reduce(1) { $1 == 0x0A ? $0 + 1 : $0 }
                let digits = max(2, String(lineCount).count)
                host.gutterWidth = CGFloat(digits) * 7.5 + 18
                scroll.syncTextViewGeometry()
                gutter.needsDisplay = true
                if scroll.contentSize.width <= 10 {
                    DispatchQueue.main.async { [weak scroll, weak gutter] in
                        scroll?.syncTextViewGeometry()
                        gutter?.needsDisplay = true
                    }
                }

                if trimmedQuery.isEmpty {
                    scroll.contentView.scroll(to: savedScroll)
                    scroll.reflectScrolledClipView(scroll.contentView)
                } else if !ranges.isEmpty {
                    let safeIdx = ((activeMatchIndex % ranges.count) + ranges.count) % ranges.count
                    textView.scrollRangeToVisible(ranges[safeIdx])
                }

                let count = ranges.count
                if let onMatchCountChange {
                    DispatchQueue.main.async { [weak coord] in
                        guard coord?.renderGeneration == generation else { return }
                        onMatchCountChange(count)
                    }
                }
            }
        } else {
            if needsRelayout {
                scroll.syncTextViewGeometry()
                gutter.needsDisplay = true
            }
            if !trimmedQuery.isEmpty && coord.lastActiveMatchIndex != activeMatchIndex && !coord.matchRanges.isEmpty {
                // 仅切换「上一个 / 下一个」高亮命中项
                let prevIdx = ((coord.lastActiveMatchIndex % coord.matchRanges.count) + coord.matchRanges.count) % coord.matchRanges.count
                let nextIdx = ((activeMatchIndex % coord.matchRanges.count) + coord.matchRanges.count) % coord.matchRanges.count
                coord.lastActiveMatchIndex = activeMatchIndex

                if let storage = textView.textStorage {
                    let normalBg = NSColor.systemYellow.withAlphaComponent(colorScheme == .dark ? 0.34 : 0.45)
                    let activeBg = NSColor.systemOrange.withAlphaComponent(colorScheme == .dark ? 0.72 : 0.78)
                    storage.beginEditing()
                    if NSMaxRange(coord.matchRanges[prevIdx]) <= storage.length {
                        storage.addAttribute(.backgroundColor, value: normalBg, range: coord.matchRanges[prevIdx])
                    }
                    if NSMaxRange(coord.matchRanges[nextIdx]) <= storage.length {
                        storage.addAttribute(.backgroundColor, value: activeBg, range: coord.matchRanges[nextIdx])
                    }
                    storage.endEditing()
                }
                textView.scrollRangeToVisible(coord.matchRanges[nextIdx])
            }
        }
    }

    final class Coordinator {
        weak var textView: NSTextView?
        fileprivate weak var scrollView: ResponsiveCodeScrollView?
        fileprivate weak var gutterView: CodeLineNumberGutterView?
        fileprivate weak var containerView: CodeEditorContainerView?
        var boundsObserver: NSObjectProtocol?
        var lastContentID: String = ""
        var lastSignature: String = ""
        var lastText = ""
        var lastTextByteCount: Int = -1
        var lastTextPrefix = ""
        var lastTextSuffix = ""
        var lastWrapLines: Bool?
        var lastActiveMatchIndex: Int = 0
        var matchRanges: [NSRange] = []
        var renderGeneration: UInt64 = 0
        var highlightTask: Task<Void, Never>?

        deinit {
            highlightTask?.cancel()
            if let obs = boundsObserver {
                NotificationCenter.default.removeObserver(obs)
            }
        }
    }

    // MARK: - 静态预编译高亮与搜索着色引擎（纯值后台令牌计算 + 主线程原子合并）

    private nonisolated static let stringRegex = try? NSRegularExpression(pattern: #":\s*("(?:\\.|[^"\\])*")"#)
    private nonisolated static let keyRegex = try? NSRegularExpression(pattern: #"("(?:\\.|[^"\\])*")\s*:"#)
    private nonisolated static let numberRegex = try? NSRegularExpression(pattern: #"(?<=[:,\[\s])(-?\d+(?:\.\d+)?(?:[eE][+-]?\d+)?)"#)
    private nonisolated static let boolRegex = try? NSRegularExpression(pattern: #"\b(true|false|null)\b"#)

    // 多语言源码高亮正则（覆盖 17 种语言与 40 种框架/协议）
    private nonisolated static let codeKeywordRegex = try? NSRegularExpression(
        pattern: #"\b(import|from|package|use|using|namespace|export|public|private|protected|internal|final|static|const|let|var|val|struct|class|interface|type|enum|typealias|data|record|implements|extends|factory|required|return|if|else|for|in|case|pub|fn|def|end|pass|self|this|super|new|nil|null|None|true|false|True|False|YES|NO|part|void|constructor|mutating|readonly|partial|inline|virtual|override|function|array|strict_types|declare|require_relative|attr_reader|module|syntax|message|repeated|optional|with|switch|default)\b"#
    )
    private nonisolated static let codeTypeRegex = try? NSRegularExpression(
        pattern: #"\b(String|Int|Int64|Double|Float|Bool|NSString|NSInteger|NSArray|NSDictionary|NSObject|BOOL|Long|Boolean|List|Map|Any|Object|Optional|Vec|Option|BaseModel|Codable|Sendable|SmartCodable|HandyJSON|Convertible|Mappable|JSON|JSONModel|Serializable|string|number|boolean|unknown|int64|int64_t|float64|bool|int|long|double|str|float|i64|f64|dynamic|mixed|std|nlohmann|Record|Hash|Array|HelpingMapper|Property|ModelPropertyKey)\b"#
    )
    private nonisolated static let codeAttrRegex = try? NSRegularExpression(pattern: #"(@[A-Za-z_][A-Za-z0-9_]*|#\[[^\]]+\]|\[JsonProperty(?:Name)?\([^\]]+\)\]|#(?:import|include|pragma|nullable)\b|NS_ASSUME_NONNULL_BEGIN|NS_ASSUME_NONNULL_END)"#)
    // 先匹配完整字面量，避免 URL 中的双斜杠被当作行注释。
    private nonisolated static let sourceTokenRegex = try? NSRegularExpression(
        pattern: ##"(@?"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'|`[^`]*`)|(//[^\n]*|/\*[\s\S]*?\*/|(?m)^\s*#(?!(?:import|\[))[^\n]*)"##
    )

    /// 后台线程纯值令牌计算（严格按 UTF-16 `NSString` 长度校验边界，响应 `Task.isCancelled`，绝不触碰 AppKit）。
    nonisolated static func computeHighlightTokens(
        text: String,
        isJSON: Bool,
        isSourceCode: Bool,
        searchQuery: String
    ) -> HighlightComputationResult {
        let nsText = text as NSString
        let utf16Len = nsText.length
        let fullRange = NSRange(location: 0, length: utf16Len)
        var tokens: [HighlightTokenSpan] = []

        func collect(_ regex: NSRegularExpression?, kind: HighlightTokenKind, captureGroup: Int = 1) {
            guard let regex, !Task.isCancelled else { return }
            let matches = regex.matches(in: text, range: fullRange)
            tokens.reserveCapacity(tokens.count + matches.count)
            for match in matches {
                let r = match.numberOfRanges > captureGroup ? match.range(at: captureGroup) : match.range
                if r.location != NSNotFound && r.length > 0 && r.location >= 0 && NSMaxRange(r) <= utf16Len {
                    tokens.append(HighlightTokenSpan(location: r.location, length: r.length, kind: kind))
                }
            }
        }

        if isJSON && text.utf8.count <= maxSyntaxHighlightBytes {
            collect(stringRegex, kind: .jsonString)
            collect(keyRegex, kind: .jsonKey)
            collect(numberRegex, kind: .jsonNumber)
            collect(boolRegex, kind: .jsonBool)
        } else if isSourceCode && text.utf8.count <= maxSyntaxHighlightBytes {
            collect(codeTypeRegex, kind: .codeType)
            collect(codeKeywordRegex, kind: .codeKeyword)
            collect(codeAttrRegex, kind: .codeAttr)
            if !Task.isCancelled, let matches = sourceTokenRegex?.matches(in: text, range: fullRange) {
                tokens.reserveCapacity(tokens.count + matches.count)
                for token in matches {
                    let r = token.range
                    if r.location != NSNotFound && r.length > 0 && r.location >= 0 && NSMaxRange(r) <= utf16Len {
                        let kind: HighlightTokenKind = token.range(at: 1).location == NSNotFound ? .codeComment : .codeString
                        tokens.append(HighlightTokenSpan(location: r.location, length: r.length, kind: kind))
                    }
                }
            }
        }

        var matchRanges: [HighlightRangeSpan] = []
        if !searchQuery.isEmpty && !Task.isCancelled {
            var searchStart = 0
            while searchStart < utf16Len && matchRanges.count < 500 {
                let remaining = NSRange(location: searchStart, length: utf16Len - searchStart)
                let found = nsText.range(of: searchQuery, options: [.caseInsensitive], range: remaining)
                if found.location == NSNotFound || found.length == 0 { break }
                if found.location >= 0 && NSMaxRange(found) <= utf16Len {
                    matchRanges.append(HighlightRangeSpan(location: found.location, length: found.length))
                }
                searchStart = NSMaxRange(found)
            }
        }

        return HighlightComputationResult(tokens: tokens, matchRanges: matchRanges, utf16Length: utf16Len)
    }

    static func buildPlainAttributedText(
        text: String,
        isHex: Bool,
        wrapLines: Bool,
        fontSize: CGFloat,
        colorScheme: ColorScheme
    ) -> NSMutableAttributedString {
        let resolvedSize: CGFloat = isHex ? max(11.0, fontSize - 1.5) : fontSize
        let font = NSFont.monospacedSystemFont(ofSize: resolvedSize, weight: .regular)
        let baseColor: NSColor = colorScheme == .dark
            ? NSColor(calibratedWhite: 0.92, alpha: 1.0)
            : NSColor(calibratedWhite: 0.13, alpha: 1.0)

        let para = NSMutableParagraphStyle()
        para.lineSpacing = 3.2
        para.lineBreakMode = wrapLines ? .byCharWrapping : .byClipping

        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: baseColor,
            .paragraphStyle: para
        ]
        return NSMutableAttributedString(string: text, attributes: attrs)
    }

    private static func color(for kind: HighlightTokenKind, colorScheme: ColorScheme) -> NSColor {
        let isDark = colorScheme == .dark
        switch kind {
        case .jsonKey:
            return isDark ? NSColor(calibratedRed: 0.48, green: 0.76, blue: 1.0, alpha: 1.0) : NSColor(calibratedRed: 0.05, green: 0.36, blue: 0.78, alpha: 1.0)
        case .jsonString:
            return isDark ? NSColor(calibratedRed: 0.56, green: 0.88, blue: 0.62, alpha: 1.0) : NSColor(calibratedRed: 0.08, green: 0.50, blue: 0.24, alpha: 1.0)
        case .jsonNumber:
            return isDark ? NSColor(calibratedRed: 0.80, green: 0.64, blue: 1.0, alpha: 1.0) : NSColor(calibratedRed: 0.52, green: 0.20, blue: 0.74, alpha: 1.0)
        case .jsonBool:
            return isDark ? NSColor(calibratedRed: 1.0, green: 0.66, blue: 0.38, alpha: 1.0) : NSColor(calibratedRed: 0.80, green: 0.32, blue: 0.05, alpha: 1.0)
        case .codeKeyword:
            return isDark ? NSColor(calibratedRed: 0.98, green: 0.47, blue: 0.70, alpha: 1.0) : NSColor(calibratedRed: 0.68, green: 0.12, blue: 0.54, alpha: 1.0)
        case .codeType:
            return isDark ? NSColor(calibratedRed: 0.44, green: 0.82, blue: 0.98, alpha: 1.0) : NSColor(calibratedRed: 0.04, green: 0.42, blue: 0.68, alpha: 1.0)
        case .codeAttr:
            return isDark ? NSColor(calibratedRed: 1.0, green: 0.72, blue: 0.42, alpha: 1.0) : NSColor(calibratedRed: 0.74, green: 0.34, blue: 0.04, alpha: 1.0)
        case .codeString:
            return isDark ? NSColor(calibratedRed: 0.58, green: 0.88, blue: 0.58, alpha: 1.0) : NSColor(calibratedRed: 0.10, green: 0.52, blue: 0.22, alpha: 1.0)
        case .codeComment:
            return isDark ? NSColor(calibratedWhite: 0.52, alpha: 1.0) : NSColor(calibratedWhite: 0.48, alpha: 1.0)
        }
    }

    static func applyHighlightTokens(
        _ computed: HighlightComputationResult,
        to storage: NSMutableAttributedString,
        colorScheme: ColorScheme,
        activeMatchIndex: Int
    ) {
        let len = storage.length
        guard len == computed.utf16Length else { return }
        if let textStorage = storage as? NSTextStorage {
            textStorage.beginEditing()
        }
        defer {
            if let textStorage = storage as? NSTextStorage {
                textStorage.endEditing()
            }
        }
        for span in computed.tokens {
            guard span.location >= 0 && span.location + span.length <= len else { continue }
            storage.addAttribute(
                .foregroundColor,
                value: color(for: span.kind, colorScheme: colorScheme),
                range: NSRange(location: span.location, length: span.length)
            )
        }
        if !computed.matchRanges.isEmpty {
            let safeIdx = ((activeMatchIndex % computed.matchRanges.count) + computed.matchRanges.count) % computed.matchRanges.count
            let normalBg = NSColor.systemYellow.withAlphaComponent(colorScheme == .dark ? 0.34 : 0.45)
            let activeBg = NSColor.systemOrange.withAlphaComponent(colorScheme == .dark ? 0.72 : 0.78)
            for (i, span) in computed.matchRanges.enumerated() {
                guard span.location >= 0 && span.location + span.length <= len else { continue }
                storage.addAttribute(
                    .backgroundColor,
                    value: i == safeIdx ? activeBg : normalBg,
                    range: NSRange(location: span.location, length: span.length)
                )
            }
        }
    }

    private static func buildAttributedText(
        text: String,
        isJSON: Bool,
        isHex: Bool,
        isSourceCode: Bool,
        wrapLines: Bool,
        fontSize: CGFloat,
        colorScheme: ColorScheme,
        searchQuery: String,
        activeMatchIndex: Int
    ) -> (NSAttributedString, [NSRange]) {
        let mutable = buildPlainAttributedText(
            text: text,
            isHex: isHex,
            wrapLines: wrapLines,
            fontSize: fontSize,
            colorScheme: colorScheme
        )
        let computed = computeHighlightTokens(
            text: text,
            isJSON: isJSON,
            isSourceCode: isSourceCode,
            searchQuery: searchQuery
        )
        applyHighlightTokens(
            computed,
            to: mutable,
            colorScheme: colorScheme,
            activeMatchIndex: activeMatchIndex
        )
        let ranges = computed.matchRanges.map { NSRange(location: $0.location, length: $0.length) }
        return (mutable, ranges)
    }
}

// MARK: - 交互式 JSON 树状查看器（对标 Proxyman / Charles：折叠展开 + 悬停一键复制值与 JSONPath）

struct JSONTreeNode: Identifiable {
    enum ValueKind {
        case object(Int)
        case array(Int)
        case string(String)
        case number(String)
        case bool(Bool)
        case null
    }

    let id: String
    let key: String
    let jsonPath: String
    let kind: ValueKind
    let copyValue: String
    let children: [JSONTreeNode]

    var isContainer: Bool { !children.isEmpty }

    static func parse(fromJSONText text: String, maxNodes: Int = 2500) -> [JSONTreeNode]? {
        guard let data = text.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else {
            return nil
        }
        var count = 0
        let root = buildNode(key: "$", path: "$", value: obj, count: &count, maxNodes: maxNodes)
        return root.isContainer ? root.children : [root]
    }

    private static func buildNode(
        key: String,
        path: String,
        value: Any,
        count: inout Int,
        maxNodes: Int
    ) -> JSONTreeNode {
        count += 1
        if let dict = value as? [String: Any] {
            var kids: [JSONTreeNode] = []
            if count < maxNodes {
                for k in dict.keys.sorted() {
                    if count >= maxNodes { break }
                    if let v = dict[k] {
                        let simple = k.first?.isLetter == true && k.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" }
                        let quoted = (try? JSONEncoder().encode(k)).map { String(decoding: $0, as: UTF8.self) }
                        let childPath = simple ? "\(path).\(k)" : "\(path)[\(quoted ?? k)]"
                        kids.append(buildNode(key: k, path: childPath, value: v, count: &count, maxNodes: maxNodes))
                    }
                }
            }
            let rawJSON = serializeFragment(dict)
            return JSONTreeNode(id: path, key: key, jsonPath: path, kind: .object(dict.count), copyValue: rawJSON, children: kids)
        }
        if let arr = value as? [Any] {
            var kids: [JSONTreeNode] = []
            if count < maxNodes {
                for (idx, v) in arr.enumerated() {
                    if count >= maxNodes { break }
                    let childPath = "\(path)[\(idx)]"
                    kids.append(buildNode(key: "[\(idx)]", path: childPath, value: v, count: &count, maxNodes: maxNodes))
                }
            }
            let rawJSON = serializeFragment(arr)
            return JSONTreeNode(id: path, key: key, jsonPath: path, kind: .array(arr.count), copyValue: rawJSON, children: kids)
        }
        if let str = value as? String {
            return JSONTreeNode(id: path, key: key, jsonPath: path, kind: .string(str), copyValue: str, children: [])
        }
        if let num = value as? NSNumber {
            if CFGetTypeID(num) == CFBooleanGetTypeID() {
                let b = num.boolValue
                return JSONTreeNode(id: path, key: key, jsonPath: path, kind: .bool(b), copyValue: b ? "true" : "false", children: [])
            }
            let s = num.stringValue
            return JSONTreeNode(id: path, key: key, jsonPath: path, kind: .number(s), copyValue: s, children: [])
        }
        return JSONTreeNode(id: path, key: key, jsonPath: path, kind: .null, copyValue: "null", children: [])
    }

    private static func serializeFragment(_ obj: Any) -> String {
        guard JSONSerialization.isValidJSONObject(obj),
              let data = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]),
              let s = String(data: data, encoding: .utf8) else {
            return ""
        }
        return s
    }
}

struct JSONTreeInspectorView: View {
    let nodes: [JSONTreeNode]
    let searchQuery: String
    let fontSize: CGFloat
    let onCopyToast: (String) -> Void
    var onGenerate: ((JSONTreeNode) -> Void)? = nil

    @Environment(\.colorScheme) private var colorScheme
    @State private var expandedIDs: Set<String> = []
    @State private var didSeedExpansion = false
    @State private var onlyShowMatches = false

    private static func collectAllContainerIDs(in list: [JSONTreeNode]) -> Set<String> {
        var result = Set<String>()
        for n in list where n.isContainer {
            result.insert(n.id)
            result.formUnion(collectAllContainerIDs(in: n.children))
        }
        return result
    }

    private static func filterMatching(_ list: [JSONTreeNode], query: String) -> [JSONTreeNode] {
        guard !query.isEmpty else { return list }
        var out: [JSONTreeNode] = []
        for n in list {
            let selfMatches = n.key.localizedCaseInsensitiveContains(query)
                || n.copyValue.localizedCaseInsensitiveContains(query)
            let filteredKids = filterMatching(n.children, query: query)
            if selfMatches || !filteredKids.isEmpty {
                out.append(JSONTreeNode(
                    id: n.id,
                    key: n.key,
                    jsonPath: n.jsonPath,
                    kind: n.kind,
                    copyValue: n.copyValue,
                    children: selfMatches ? n.children : filteredKids
                ))
            }
        }
        return out
    }

    var body: some View {
        let trimmedQuery = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayedNodes = (onlyShowMatches && !trimmedQuery.isEmpty)
            ? Self.filterMatching(nodes, query: trimmedQuery)
            : nodes

        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Text("共 \(nodes.count) 个顶层字段")
                    .font(AppFont.micro)
                    .foregroundStyle(.secondary)
                Spacer()
                if !trimmedQuery.isEmpty {
                    Toggle("仅看匹配", isOn: $onlyShowMatches)
                        .toggleStyle(.checkbox)
                        .controlSize(.small)
                        .font(AppFont.micro)
                }
                Button("全部展开") {
                    expandedIDs = Self.collectAllContainerIDs(in: nodes)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button("全部折叠") {
                    expandedIDs.removeAll()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color.primary.opacity(0.02))

            AppDivider()

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 3) {
                    if displayedNodes.isEmpty {
                        Text("未在 JSON 树中匹配到「\(trimmedQuery)」")
                            .font(AppFont.captionRegular)
                            .foregroundStyle(.tertiary)
                            .padding(16)
                    } else {
                        ForEach(displayedNodes) { node in
                            JSONTreeRowView(
                                node: node,
                                depth: 0,
                                fontSize: fontSize,
                                searchQuery: trimmedQuery,
                                expandedIDs: $expandedIDs,
                                onCopyToast: onCopyToast, onGenerate: onGenerate
                            )
                        }
                    }
                }
                .padding(12)
            }
        }
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous)
                .strokeBorder(AppBorder.innerWell(for: colorScheme), lineWidth: AppStroke.hairline)
        )
        .onAppear {
            if !didSeedExpansion {
                didSeedExpansion = true
                for n in nodes where n.isContainer {
                    expandedIDs.insert(n.id)
                }
            }
        }
        .onChange(of: searchQuery) { _, newVal in
            if !newVal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                expandedIDs = Self.collectAllContainerIDs(in: nodes)
            }
        }
    }
}

private struct JSONTreeRowView: View {
    let node: JSONTreeNode
    let depth: Int
    let fontSize: CGFloat
    let searchQuery: String
    @Binding var expandedIDs: Set<String>
    let onCopyToast: (String) -> Void
    var onGenerate: ((JSONTreeNode) -> Void)? = nil

    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered = false

    private var isExpanded: Bool {
        expandedIDs.contains(node.id)
    }

    private var isHighlighted: Bool {
        guard !searchQuery.isEmpty else { return false }
        return node.key.localizedCaseInsensitiveContains(searchQuery)
            || node.copyValue.localizedCaseInsensitiveContains(searchQuery)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 1.5) {
            HStack(spacing: 6) {
                if node.isContainer {
                    Button {
                        if isExpanded {
                            expandedIDs.remove(node.id)
                        } else {
                            expandedIDs.insert(node.id)
                        }
                    } label: {
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 16, height: 16)
                    }
                    .buttonStyle(.plain)
                } else {
                    Color.clear.frame(width: 16, height: 16)
                }

                Text(node.key)
                    .font(AppFont.code(fontSize, weight: .semibold))
                    .foregroundStyle(colorScheme == .dark ? Color(red: 0.48, green: 0.76, blue: 1.0) : Color(red: 0.05, green: 0.36, blue: 0.78))
                    .textSelection(.enabled)

                Text(":")
                    .font(AppFont.code(fontSize))
                    .foregroundStyle(.tertiary)

                valueTextView
                    .textSelection(.enabled)

                Spacer(minLength: 4)

                if isHovered {
                    HStack(spacing: 5) {
                        Button("复制值") {
                            ClipboardHelper.copy(node.copyValue)
                            onCopyToast("已复制字段「\(node.key)」的值")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Button("路径") {
                            ClipboardHelper.copy(node.jsonPath)
                            onCopyToast("已复制路径 \(node.jsonPath)")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
            }
            .padding(.leading, CGFloat(depth) * 16)
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(
                        isHighlighted
                            ? Color.yellow.opacity(colorScheme == .dark ? 0.22 : 0.34)
                            : (isHovered ? Color.primary.opacity(0.055) : Color.clear)
                    )
            )
            .onHover { isHovered = $0 }
            .contextMenu {
                if node.isContainer, let onGenerate {
                    Button("从此节点生成模型…") { onGenerate(node) }
                    Divider()
                }
                Button("复制该字段值") {
                    ClipboardHelper.copy(node.copyValue)
                    onCopyToast("已复制字段值")
                }
                Button("复制 JSONPath (\(node.jsonPath))") {
                    ClipboardHelper.copy(node.jsonPath)
                    onCopyToast("已复制路径 \(node.jsonPath)")
                }
                Button("复制 Key: Value") {
                    ClipboardHelper.copy("\(node.key): \(node.copyValue)")
                    onCopyToast("已复制 Key: Value")
                }
            }

            if node.isContainer && isExpanded {
                ForEach(node.children) { child in
                    JSONTreeRowView(
                        node: child,
                        depth: depth + 1,
                        fontSize: fontSize,
                        searchQuery: searchQuery,
                        expandedIDs: $expandedIDs,
                        onCopyToast: onCopyToast, onGenerate: onGenerate
                    )
                }
            }
        }
    }

    @ViewBuilder
    private var valueTextView: some View {
        switch node.kind {
        case .object(let n):
            Text("{ \(n) 项 }")
                .font(AppFont.code(max(11, fontSize - 1)))
                .foregroundStyle(.secondary)
        case .array(let n):
            Text("[ \(n) 项 ]")
                .font(AppFont.code(max(11, fontSize - 1)))
                .foregroundStyle(.secondary)
        case .string(let s):
            Text("\"\(s)\"")
                .font(AppFont.code(fontSize))
                .foregroundStyle(colorScheme == .dark ? Color(red: 0.56, green: 0.88, blue: 0.62) : Color(red: 0.08, green: 0.50, blue: 0.24))
                .lineLimit(3)
        case .number(let n):
            Text(n)
                .font(AppFont.code(fontSize))
                .foregroundStyle(colorScheme == .dark ? Color(red: 0.80, green: 0.64, blue: 1.0) : Color(red: 0.52, green: 0.20, blue: 0.74))
        case .bool(let b):
            Text(b ? "true" : "false")
                .font(AppFont.code(fontSize, weight: .semibold))
                .foregroundStyle(colorScheme == .dark ? Color(red: 1.0, green: 0.66, blue: 0.38) : Color(red: 0.80, green: 0.32, blue: 0.05))
        case .null:
            Text("null")
                .font(AppFont.code(fontSize, weight: .semibold))
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: - 捕获图片资源专业预览器（支持鼠标拖拽到桌面/Finder、复制图片、保存原图/转 PNG、系统预览与放大）

extension NetworkCaptureEntry {
    /// 仅采用系统识别的图片扩展名，避免服务器提供的参数进入文件路径。
    var previewImageExtension: String {
        let mime = responseContentType.prefix { $0 != ";" }.trimmingCharacters(in: .whitespaces).lowercased()
        guard let type = UTType(mimeType: mime), type.conforms(to: .image) else { return "bin" }
        return type.preferredFilenameExtension ?? "bin"
    }
}

/// 固定图片操作栏，短窗口只滚动预览内容。
struct CapturedImageInspectorView<ModePicker: View>: View {
    let modePicker: ModePicker
    let imageData: Data
    let image: NSImage
    let entry: NetworkCaptureEntry
    let onSaveOriginal: () -> Void
    let onToast: (String) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var showFullPreview = false

    private var pixelDimensionsText: String {
        if let rep = image.representations.first, rep.pixelsWide > 0, rep.pixelsHigh > 0 {
            return "\(rep.pixelsWide) × \(rep.pixelsHigh) px"
        }
        return "\(Int(image.size.width)) × \(Int(image.size.height)) px"
    }

    var body: some View {
        VStack(spacing: 8) {
            AppFlowLayout(spacing: 6, trailingLast: true) {
                modePicker
                HStack(spacing: 6) {
                    Button {
                        copyImageToPasteboard()
                    } label: {
                        Text("复制图片")
                            .font(AppFont.caption)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)

                    Button {
                        onSaveOriginal()
                    } label: {
                        Text("保存原图")
                            .font(AppFont.caption)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Menu("更多") { extraImageActions }
                        .controlSize(.small)
                        .fixedSize()
                }.fixedSize()
            }
            ScrollView {
                VStack(spacing: 12) {
                    ZStack {
                        CheckerboardBackdrop(colorScheme: colorScheme)
                        Image(nsImage: image)
                            .resizable()
                            .scaledToFit()
                            .frame(maxHeight: 340)
                            .padding(10)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous)
                            .strokeBorder(AppBorder.innerWell(for: colorScheme), lineWidth: AppStroke.hairline)
                    )
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) {
                        showFullPreview = true
                    }
                    .onDrag {
                        makeDraggableImageProvider()
                    }
                    .contextMenu {
                        Button("复制图片到剪贴板") { copyImageToPasteboard() }
                        Button("另存为原图...") { onSaveOriginal() }
                        extraImageActions
                    }
                    .help("支持直接拖拽此图片到桌面 / Finder / 微信，双击放大，右键更多操作")

                    Text("\(pixelDimensionsText) · \(entry.responseContentType.isEmpty ? "image" : entry.responseContentType) · \(entry.formattedSize) · 可直接拖拽图片到桌面保存")
                        .font(AppFont.code(11))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(6)
            }
        }
        .sheet(isPresented: $showFullPreview) {
            VStack(spacing: 12) {
                HStack {
                    Text("\(pixelDimensionsText) · \(entry.formattedSize)")
                        .font(AppFont.bodySemibold)
                    Spacer()
                    Button("复制图片") { copyImageToPasteboard() }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    Button("转 PNG 保存") { saveAsPNG() }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    Button("关闭") { showFullPreview = false }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .keyboardShortcut(.cancelAction)
                }
                ScrollView([.vertical, .horizontal]) {
                    Image(nsImage: image)
                        .padding(16)
                }
                .background(CheckerboardBackdrop(colorScheme: colorScheme))
                .clipShape(RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))
            }
            .padding(16)
            .frame(minWidth: 640, minHeight: 520)
        }
    }

    private func pngDataFromImage() -> Data? {
        guard let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .png, properties: [:])
    }

    private func copyImageToPasteboard() {
        let pb = NSPasteboard.general
        pb.clearContents()
        if let png = pngDataFromImage() {
            pb.setData(png, forType: .png)
        }
        onToast(pb.writeObjects([image]) || pb.data(forType: .png) != nil ? "已复制图片" : "复制图片失败")
    }

    @ViewBuilder
    private var extraImageActions: some View {
        Button("转换为 PNG 保存...") { saveAsPNG() }
        Button("在系统「预览」中打开") { openInPreviewApp() }
        Divider()
        Button("复制图片 URL") {
            ClipboardHelper.copy(entry.fullURL)
            onToast("已复制图片链接")
        }
    }

    private func saveAsPNG() {
        guard let png = pngDataFromImage() else {
            onToast("无法转换当前图片为 PNG")
            return
        }
        let panel = NSSavePanel()
        let baseName = URL(fileURLWithPath: entry.path).deletingPathExtension().lastPathComponent
        panel.nameFieldStringValue = "\(baseName.isEmpty ? "captured-image" : baseName).png"
        if panel.runModal() == .OK, let url = panel.url {
            do {
                try png.write(to: url, options: .atomic)
                onToast("已保存 PNG 图片：\(url.lastPathComponent)")
            } catch {
                onToast("保存失败：\(error.localizedDescription)")
            }
        }
    }

    private func openInPreviewApp() {
        let ext = entry.previewImageExtension
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("ipabuilder-preview-\(entry.id.uuidString.prefix(8)).\(ext)")
        do {
            try imageData.write(to: tmp, options: .atomic)
            if !NSWorkspace.shared.open(tmp) { onToast("无法打开图片预览") }
        } catch {
            onToast("预览失败：\(error.localizedDescription)")
        }
    }

    private func makeDraggableImageProvider() -> NSItemProvider {
        let png = pngDataFromImage()
        let ext = png != nil ? "png" : "bin"
        let baseName = URL(fileURLWithPath: entry.path).deletingPathExtension().lastPathComponent
        let cleanName = baseName.isEmpty ? "captured-image" : String(baseName.prefix(32))
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(cleanName)-\(entry.id.uuidString.prefix(6)).\(ext)")
        do {
            try (png ?? imageData).write(to: tmp, options: .atomic)
        } catch {
            return NSItemProvider(object: image)
        }
        return NSItemProvider(contentsOf: tmp) ?? NSItemProvider(object: image)
    }
}

private struct CheckerboardBackdrop: View {
    let colorScheme: ColorScheme

    var body: some View {
        Canvas { ctx, size in
            let cell: CGFloat = 10
            let light = colorScheme == .dark ? Color.white.opacity(0.06) : Color.black.opacity(0.04)
            let dark = colorScheme == .dark ? Color.white.opacity(0.11) : Color.black.opacity(0.09)
            let cols = Int(ceil(size.width / cell))
            let rows = Int(ceil(size.height / cell))
            for r in 0..<rows {
                for c in 0..<cols {
                    let rect = CGRect(x: CGFloat(c) * cell, y: CGFloat(r) * cell, width: cell, height: cell)
                    ctx.fill(Path(rect), with: .color((r + c).isMultiple(of: 2) ? light : dark))
                }
            }
        }
    }
}

// MARK: - 多语言 JSON 模型代码生成工作台

/// 模型草稿只存在于窗口生命周期内，不写入系统窗口恢复数据。
@MainActor
final class ModelWorkspace: NSObject, NSWindowDelegate {
    private static var openDrafts: [UUID: ModelWorkspace] = [:]
    private let id = UUID()
    private var window: NSWindow?
    private var dirty = false

    /// - Parameters:
    ///   - jsonText: 独立的请求或响应快照。
    ///   - suggestedRootName: 根据路径提供的初始名称。
    ///   - store: 主题及应用状态。
    static func open(jsonText: String = "", suggestedRootName: String = "APIResponse", store: AppStore, snapshot: CaptureModelDraft? = nil) {
        let draft = ModelWorkspace()
        let frame = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 820)
        let size = NSSize(width: min(1440, frame.width * 0.9), height: min(900, frame.height * 0.9))
        let panel = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable],
                             backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.isRestorable = false
        panel.collectionBehavior = .fullScreenPrimary
        panel.title = "模型生成器"
        let page = JSONModelGeneratorSheet(jsonText: jsonText, suggestedRootName: suggestedRootName,
            onCopyToast: { _ in }, onClose: { [weak panel] in panel?.performClose(nil) }, workspaceStore: store, captureDraft: snapshot,
            onEdit: { [weak draft] changed in
                draft?.dirty = changed
                draft?.window?.isDocumentEdited = changed
            })
        panel.contentView = NSHostingView(rootView: page.preferredColorScheme(store.resolvedColorScheme))
        panel.contentMinSize = NSSize(width: min(960, frame.width), height: min(580, frame.height - 40))
        panel.setContentSize(size)
        panel.center()
        if openDrafts.isEmpty {
            panel.setFrameAutosaveName("ModelWorkspace")
        } else if let other = openDrafts.values.first?.window {
            panel.cascadeTopLeft(from: NSPoint(x: other.frame.minX, y: other.frame.maxY))
        }
        panel.delegate = draft
        draft.window = panel
        openDrafts[draft.id] = draft
        panel.makeKeyAndOrderFront(nil)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard dirty else { return true }
        let alert = NSAlert()
        alert.messageText = "放弃当前模型草稿的修改？"
        alert.informativeText = "关闭后不会保留这份草稿，原始数据不受影响。"
        alert.addButton(withTitle: "继续编辑")
        alert.addButton(withTitle: "放弃修改")
        return alert.runModal() == .alertSecondButtonReturn
    }

    func windowWillClose(_ notification: Notification) {
        Self.openDrafts[id] = nil
    }
}

/// 视图仅消费与当前输入一致的快照，旧任务完成后不可覆盖新编辑。
private struct ModelInput: Equatable, Sendable {
    let sourceID: UUID
    let text: String
    let options: JSONModelGenerator.Options
    let format: ModelSample.Format
    let path: [ModelSample.Step]
}

/// 只展示会话元数据，用户选定后才按需解码一份正文。
struct ModelCapturePicker: View {
    let capture: NetworkCaptureStore
    let hasDraft: Bool
    let allowMerge: Bool
    var inPlace = false
    let select: (NetworkCaptureEntry, Bool, Bool) -> Void
    @State private var merge = false
    @State private var request = false
    @State private var query = ""

    private var matches: [NetworkCaptureEntry] {
        capture.entries.reversed().filter { entry in
            guard entry.hasModelCandidate(request: request) else { return false }
            return query.isEmpty || entry.host.localizedCaseInsensitiveContains(query)
                || entry.path.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("从抓包选取").font(AppFont.bodySemibold)
                Spacer()
                Picker("数据来源", selection: $request) {
                    Text("响应体").tag(false)
                    Text("请求体").tag(true)
                }.labelsHidden().pickerStyle(.segmented).fixedSize()
            }
            TextField("搜索域名或路径", text: $query).textFieldStyle(.roundedBorder)
            if hasDraft {
                if allowMerge {
                    Picker("选取后", selection: $merge) {
                        Text(inPlace ? "在此打开" : "新窗口打开").tag(false)
                        Text("合并为对象数组").tag(true)
                    }.pickerStyle(.segmented).fixedSize()
                } else {
                    Text(inPlace ? "在当前浮层中打开所选样本" : "选中的样本将在新窗口打开").font(AppFont.secondary)
                }
            }
            let records = matches
            if records.isEmpty {
                Text(query.isEmpty ? "暂无可选正文。请在网络抓包中保留完整的 JSON、XML 或 Plist 数据。" : "没有匹配的接口")
                    .font(AppFont.secondary).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(records) { entry in
                            Button { select(entry, request, merge && allowMerge) } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack {
                                        Text(entry.method).font(AppFont.code(12, weight: .semibold))
                                        Text(verbatim: entry.host).lineLimit(1)
                                        Spacer()
                                        if !request, let code = entry.statusCode {
                                            Text(String(code)).font(AppFont.code(11))
                                        }
                                        Text(entry.timestamp, style: .time).foregroundStyle(.secondary)
                                    }
                                    Text(verbatim: entry.path).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                                }.padding(8).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                            Divider()
                        }
                    }
                }
                .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: AppRadius.input))
            }
            Text("仅复制选中的正文，不导入请求头或查询参数。").font(AppFont.captionRegular).foregroundStyle(.secondary)
        }.padding().frame(width: 410, height: 360)
    }
}

/// 只在生成器所在窗口处理打开命令，避免多个草稿同时弹出文件选择器。
struct ModelFileCommand: NSViewRepresentable {
    final class Receiver: NSView {
        static let receivers = NSMapTable<NSWindow, Receiver>.weakToWeakObjects()
        var action: (() -> Void)?
        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if let window { Self.receivers.removeObject(forKey: window) }
            super.viewWillMove(toWindow: newWindow)
            if let newWindow { Self.receivers.setObject(self, forKey: newWindow) }
        }
    }
    let open: () -> Void
    func makeNSView(context: Context) -> Receiver { Receiver() }
    func updateNSView(_ view: Receiver, context: Context) { view.action = open }
    static func dismantleNSView(_ view: Receiver, coordinator: ()) { view.action = nil }
    static func openIfActive() -> Bool {
        guard let window = NSApp?.keyWindow, let receiver = Receiver.receivers.object(forKey: window),
              receiver.window === window, let action = receiver.action else { return false }
        action()
        return true
    }
}

typealias SwiftCodableGeneratorSheet = JSONModelGeneratorSheet

/// 源数据与生成文件共用可调整的原生分栏。
struct JSONModelGeneratorSheet: View {
    private let onEdit: (Bool) -> Void
    private let workspaceStore: AppStore?
    @State private var format = ModelSample.Format.automatic
    @State private var path: [ModelSample.Step] = []
    @State private var sample: ModelSample?
    @State private var loadedProfile = false
    @State private var importing = false
    @State private var inputError: String?
    @State private var showStructure = false
    @State private var showNodes = false
    @State private var showCapture = false
    @State private var confirmRestore = false
    @State private var nodeQuery = ""
    @FocusState private var editingSource: Bool
    @State private var completedInput: ModelInput?
    @State private var result: GeneratedModelOutput?
    @State private var showOptions = true
    @State private var optionsPopover = false
    @State private var search = ""
    @AppStorage("modelWorkspaceRecent") private var recent = ""
    @AppStorage("modelWorkspaceFavorites") private var favorites = ""
    @State private var message = ""
    @State private var diagnostic = ""
    @State private var showFields = false
    @State private var fieldSearch = ""
    @State private var edits: [ModelFieldKey: ModelFieldEdit] = [:]
    @State private var fileSearch = ""
    @State private var showFiles = false


    @State private var jsonText: String
    @State private var suggestedRootName: String
    @State private var sourceID = UUID()
    @State private var confirmClear = false
    let onCopyToast: (String) -> Void
    let onClose: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    // 自动记忆开发者的语言、框架、前缀与属性习惯
    @State private var storedLanguageRaw: String = ModelTargetLanguage.swift.rawValue
    @State private var storedFrameworkRaw: String = ModelSerializationStyle.swiftCodableStruct.rawValue
    @State private var classPrefix: String = ""
    @State private var parentClassName: String = ""
    @State private var allOptional: Bool = true
    @State private var camelCaseProperties: Bool = true
    @State private var includePublicAccess: Bool = false
    @State private var includeFileHeader: Bool = true
    @State private var swiftIncludeSendable: Bool = true
    @State private var swiftMutableVar: Bool = false
    @State private var swiftUseClass: Bool = false
    @State private var goOmitEmpty: Bool = true
    @State private var reuseNestedTypes: Bool = false
    @State private var splitByType: Bool = false
    @State private var goUsePointers: Bool = false
    @AppStorage("modelGenCodeFontSize") private var codeFontSize: Double = 13.5
    @AppStorage("modelGenWrapLines") private var wrapLines: Bool = false

    @State private var editableJSON: String
    @State private var rootName: String
    @State private var showJSONEditorPane: Bool = true
    private let preferences: UserDefaults
    @State private var objcPreview = ObjCPreview.both
    private enum ObjCPreview: String, CaseIterable {
        case both = "双文件"
        case header = ".h"
        case implementation = ".m"
    }
    @State private var selectedFileIndex: Int = 0

    private var clampedFontSize: CGFloat {
        CGFloat(min(max(codeFontSize, 11.0), 20.0))
    }

    init(
        jsonText: String,
        suggestedRootName: String,
        onCopyToast: @escaping (String) -> Void,
        onClose: @escaping () -> Void,
        preferences: UserDefaults = .standard,
        workspaceStore: AppStore? = nil,
        captureDraft: CaptureModelDraft? = nil,
        hostSize: CGSize? = nil,
        saveCapture: ((CaptureModelDraft?) -> Void)? = nil,
        onEdit: @escaping (Bool) -> Void = { _ in }
    ) {
        self.workspaceStore = workspaceStore
        self.preferences = preferences
        self.onEdit = onEdit
        self.hostSize = hostSize
        self.saveCapture = saveCapture
        _context = State(initialValue: captureDraft)
        _format = State(initialValue: captureDraft?.format ?? .automatic)
        _path = State(initialValue: captureDraft?.path ?? [])
        _edits = State(initialValue: captureDraft?.edits ?? [:])
        _jsonText = State(initialValue: jsonText)
        _suggestedRootName = State(initialValue: suggestedRootName)
        self.onCopyToast = onCopyToast
        self.onClose = onClose
        _editableJSON = State(initialValue: jsonText)
        _rootName = State(initialValue: suggestedRootName)
    }

    private var selectedLanguage: ModelTargetLanguage {
        ModelTargetLanguage(rawValue: storedLanguageRaw) ?? .swift
    }

    private var selectedFramework: ModelSerializationStyle {
        if let f = ModelSerializationStyle(rawValue: storedFrameworkRaw),
           selectedLanguage.availableFrameworks.contains(f) {
            return f
        }
        return selectedLanguage.defaultFramework
    }

    private var currentOptions: JSONModelGenerator.Options {
        JSONModelGenerator.Options(
            language: selectedLanguage,
            framework: selectedFramework,
            rootName: rootName,
            classPrefix: classPrefix,
            parentClassName: selectedLanguage.supportsParentClass ? parentClassName : "",
            allOptional: allOptional,
            camelCaseProperties: camelCaseProperties,
            includePublicAccess: selectedLanguage.supportsPublicAccess && includePublicAccess,
            includeFileHeader: includeFileHeader,
            swiftIncludeSendable: swiftIncludeSendable,
            swiftMutableVar: swiftMutableVar,
            swiftUseClass: swiftUseClass,
            goOmitEmpty: goOmitEmpty,
            goUsePointersForOptional: goUsePointers,
            reuseNestedTypes: reuseNestedTypes,
            splitByType: splitByType, edits: edits
        )
    }

    private var input: ModelInput { ModelInput(sourceID: sourceID, text: editableJSON, options: currentOptions, format: format, path: path) }
    private var generatedOutput: GeneratedModelOutput? { completedInput == input ? result : nil }
    @State private var unresolvedEdits = false
    // 编辑防抖期间保留已排版的只读预览，避免每次按键重建分栏和文本视图。
    private var previewOutput: GeneratedModelOutput? {
        guard completedInput?.options.language == selectedLanguage, !editableJSON.isEmpty else { return nil }
        return result
    }
    private var isMultipleFileExport: Bool { (previewOutput?.files.count ?? 0) > 1 || splitByType }

    private let hostSize: CGSize?
    private let saveCapture: ((CaptureModelDraft?) -> Void)?
    @State private var context: CaptureModelDraft?
    @State private var expanded = false
    @State private var confirmFinish = false
    @State private var replacement: CaptureModelDraft?
    @State private var switching: Task<Void, Never>?

    @ViewBuilder
    var body: some View {
        if let hostSize {
            let size = CaptureModelDraft.size(in: hostSize, expanded: expanded)
            VStack(spacing: 0) {
                captureHeader
                Divider()
                editorBody
            }
            .frame(width: size.width, height: size.height)
            .onDisappear { switching?.cancel() }
            .confirmationDialog("替换当前编辑内容？", isPresented: Binding(
                get: { replacement != nil }, set: { if !$0 { replacement = nil } }
            ), titleVisibility: .visible, presenting: replacement) { next in
                Button("替换并继续", role: .destructive) { applyCapture(next) }
                Button("取消", role: .cancel) {}
            } message: { _ in Text("当前样本和字段调整将被替换，抓包记录不受影响。") }
        } else {
            editorBody
        }
    }

    private var currentDraft: CaptureModelDraft {
        var draft = CaptureModelDraft(text: editableJSON, root: rootName,
                                      origin: context?.origin ?? .manual, entry: context?.entry)
        draft.edits = edits
        draft.path = path
        draft.format = format
        draft.resumed = true
        return draft
    }

    private var captureHeader: some View {
        HStack(spacing: 10) {
            Text("模型生成器").font(AppFont.bodySemibold)
            Divider().frame(height: 16)
            if let entry = context?.entry {
                Text(entry.method).font(AppFont.code(12, weight: .semibold)).fixedSize()
                Text(verbatim: entry.path).font(AppFont.code(12)).lineLimit(1).truncationMode(.middle)
                    .help(entry.host + entry.path)
                if let code = entry.statusCode {
                    Text(String(code)).font(AppFont.code(12)).foregroundStyle(.secondary).fixedSize()
                }
                Spacer(minLength: 0)
                if context?.origin == .node { Text("JSON 节点").font(AppFont.caption) }
                ForEach([CaptureModelDraft.Origin.request, .response], id: \.self) { kind in
                    let request = kind == .request
                    Button {
                        if context?.origin != kind { switchSource(entry, request: request) }
                    } label: {
                        HStack(spacing: 4) {
                            if context?.origin == kind { Image(systemName: "checkmark") }
                            Text(kind.rawValue)
                        }
                    }
                        .disabled(!entry.hasModelCandidate(request: request) || importing)
                        .tint(context?.origin == kind ? Color.accentColor : nil)
                        .help(entry.hasModelCandidate(request: request) ? "使用这份正文" : "没有可用的完整正文")
                }
            } else {
                Text("手动输入").font(AppFont.secondary).foregroundStyle(.secondary)
                Spacer()
            }
            Menu("更换来源") {
                Button("从抓包选取…") { showCapture = true }
                Button("打开文件…", action: chooseFile)
                Button("粘贴数据") { pasteSource(merge: false) }
                Button("手动输入") {
                    if hasEdits || context?.resumed == true { replacement = CaptureModelDraft() }
                    else { applyCapture(CaptureModelDraft()) }
                }
            }.fixedSize().disabled(importing)
            if let workspaceStore {
                Button {
                    var copy = CaptureModelDraft(text: editableJSON, root: rootName)
                    copy.edits = edits
                    copy.path = path
                    copy.format = format
                    ModelWorkspace.open(jsonText: editableJSON, suggestedRootName: rootName, store: workspaceStore, snapshot: copy)
                } label: {
                    Image(systemName: "macwindow.badge.plus")
                }.help("在独立窗口继续编辑副本").accessibilityLabel("在独立窗口打开副本").disabled(editableJSON.isEmpty || importing)
            }
            Button { expanded.toggle() } label: {
                Image(systemName: expanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
            }.help(expanded ? "恢复尺寸" : "展开至窗口大小")
            Button("完成") {
                if hasEdits || importing || context?.resumed == true { confirmFinish = true }
                else { onClose() }
            }
            .keyboardShortcut(.cancelAction)
            .buttonStyle(.borderedProminent)
            .confirmationDialog("如何处理当前模型草稿？", isPresented: $confirmFinish, titleVisibility: .visible) {
                Button("保留草稿并关闭") {
                    saveCapture?(currentDraft)
                    onClose()
                }
                Button("放弃修改并关闭", role: .destructive) {
                    if context?.resumed == true { saveCapture?(nil) }
                    onClose()
                }
                Button("继续编辑", role: .cancel) {}
            } message: {
                Text("每个抓包窗口仅保留一份临时草稿，再次保存将替换上一份。")
            }
        }
        .controlSize(.small).padding(.horizontal, 16).frame(height: 46)
    }

    private func applyCapture(_ draft: CaptureModelDraft) {
        resetSample(draft)
        editingSource = draft.text.isEmpty
    }

    /// 先转换成功再询问是否替换。转换期间的编辑也受保护。
    private func switchSource(_ entry: NetworkCaptureEntry, request: Bool) {
        guard !importing else { return }
        importing = true
        let token = sourceID
        switching = Task {
            defer { if token == sourceID { importing = false } }
            do {
                let job = Task.detached(priority: .userInitiated) { try entry.modelSnapshot(request: request) }
                let text = try await withTaskCancellationHandler { try await job.value } onCancel: { job.cancel() }
                guard !Task.isCancelled, token == sourceID else { return }
                let next = CaptureModelDraft(text: text, root: CaptureModelDraft.name(for: entry.path, request: request),
                                             origin: request ? .request : .response, entry: entry)
                if hasEdits || context?.resumed == true { replacement = next }
                else { applyCapture(next) }
            } catch {
                if !Task.isCancelled && token == sourceID { inputError = error.localizedDescription }
            }
        }
    }

    private var editorBody: some View {
        GeometryReader { area in
            let compact = area.size.width < 1160
            let hasSidebar = !compact && showOptions
            let paired = selectedLanguage == .objectiveC && objcPreview == .both
            let remaining = area.size.width - (hasSidebar ? 298 : 28)
            let sourceLimit = max(310, remaining * (paired ? 0.36 : 0.48))
            VStack(spacing: 10) {
                header(compact: compact, narrow: area.size.width < 940)
                Divider()
                HSplitView {
                    if hasSidebar {
                        optionsPanel.frame(minWidth: 250, idealWidth: 266, maxWidth: 288)
                    }
                    if showJSONEditorPane {
                        sourceJSONEditorPane
                            .padding(.horizontal, 10)
                            .frame(minWidth: 310, idealWidth: min(420, sourceLimit), maxWidth: sourceLimit)
                            .frame(width: paired ? min(470, sourceLimit) : nil)
                    }
                    GeometryReader { space in
                        outputPreviewArea(wide: space.size.width >= 700)
                    }
                    .padding(.leading, 10)
                    .frame(minWidth: 360, maxWidth: .infinity)
                }
                Divider()
                footerBar
            }
            .padding(14)
            .popover(isPresented: $showCapture) {
                if let workspaceStore {
                    ModelCapturePicker(capture: workspaceStore.networkCapture,
                                       hasDraft: hasDraftContent, allowMerge: canMerge, inPlace: hostSize != nil) { entry, request, merge in
                        showCapture = false
                        if hostSize != nil && !merge {
                            switchSource(entry, request: request)
                            return
                        }
                        let current = sample
                        transformSource(replace: merge) {
                            let source = try entry.modelSnapshot(request: request)
                            if merge, let current { return try current.merging(ModelSample.parse(source)) }
                            return source
                        }
                    }
                }
            }
        }
        .background(ModelFileCommand(open: chooseFile).frame(width: 0, height: 0))
        .dropDestination(for: URL.self) { urls, _ in
            guard urls.count == 1, let url = urls.first, url.isFileURL else {
                inputError = "请一次拖入一个本地文件"
                return false
            }
            importFile(url)
            return true
        }
        .confirmationDialog("恢复原始样本将替换已编辑的源数据", isPresented: $confirmRestore, titleVisibility: .visible) {
            Button("恢复原始样本", role: .destructive) {
                editableJSON = jsonText
                path.removeAll()
                format = .automatic
            }
            Button("取消", role: .cancel) {}
        }
        .alert("无法使用这份样本", isPresented: Binding(get: { inputError != nil }, set: { if !$0 { inputError = nil } })) {
            Button("知道了") { inputError = nil }
        } message: { Text(verbatim: inputError ?? "") }
        .onAppear {
            guard !loadedProfile else { return }
            loadedProfile = true
            editingSource = editableJSON.isEmpty
            let defaults = preferences
            let saved = defaults.string(forKey: "models.lastLanguage") ?? defaults.string(forKey: "modelGenLanguage")
            loadProfile(saved.flatMap(ModelTargetLanguage.init(rawValue:)) ?? .swift)
        }
        .onChange(of: currentOptions) { previous, current in
            var relevant = previous
            relevant.rootName = current.rootName
            relevant.edits = current.edits
            if relevant != current { rememberProfile() }
        }
        .onChange(of: editableJSON) { _, new in
            if new.isEmpty { path.removeAll(); showJSONEditorPane = true }
            updateDirtyState()
        }
        .onChange(of: edits) { _, _ in updateDirtyState() }
        .onChange(of: rootName) { _, _ in updateDirtyState() }
        .onChange(of: path) { _, _ in updateDirtyState() }
        .task(id: input) {
            let request = input
            guard request != completedInput else { return }
            message = ""
            if completedInput != nil {
                do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
            }
            let cached = completedInput.flatMap { old in
                old.text == request.text && old.format == request.format && old.path == request.path ? sample : nil
            }
            let job = Task.detached(priority: .userInitiated) { () -> (GeneratedModelOutput?, String, ModelSample?, Bool) in
                guard !request.text.isEmpty else { return (nil, "", nil, false) }
                do {
                    let parsed = try cached ?? ModelSample.parse(request.text, format: request.format, path: request.path)
                    try Task.checkCancellation()
                    let output = JSONModelGenerator.generate(fromJSONText: parsed.json, options: request.options)
                    var missing = false
                    if let output, !request.options.edits.isEmpty {
                        let keys = Set(output.fields.map(\.id))
                        missing = request.options.edits.keys.contains { !keys.contains($0) }
                    }
                    return (output, output == nil ? "请选择包含字段的对象或数组" : "", parsed, missing)
                } catch {
                    return (nil, (error as NSError).userInfo[NSDebugDescriptionErrorKey] as? String ?? error.localizedDescription, nil, false)
                }
            }
            let outcome = await withTaskCancellationHandler { await job.value } onCancel: { job.cancel() }
            guard !Task.isCancelled, request == input else { return }
            let previousName = result?.files.indices.contains(selectedFileIndex) == true ? result?.files[selectedFileIndex].fileName : nil
            unresolvedEdits = outcome.3
            sample = outcome.2
            diagnostic = outcome.1
            result = outcome.0
            completedInput = request
            selectedFileIndex = outcome.0?.files.firstIndex { $0.fileName == previousName } ?? 0
        }
    }

    private func header(compact: Bool, narrow: Bool) -> some View {
        HStack(spacing: 12) {
            Button {
                if compact { optionsPopover.toggle() } else { showOptions.toggle() }
            } label: { Label("配置", systemImage: "sidebar.left") }
            .popover(isPresented: $optionsPopover) { optionsPanel.frame(width: 270, height: 520).padding() }
            Button { showJSONEditorPane.toggle() } label: {
                Label(showJSONEditorPane ? "隐藏源数据" : "显示源数据", systemImage: "rectangle.split.2x1")
            }
            .disabled(editableJSON.isEmpty)
            Button { showFields.toggle() } label: {
                Label(edits.isEmpty ? "字段" : "字段 · \(edits.count)", systemImage: "list.bullet.indent")
            }
            .disabled(generatedOutput == nil)
            .popover(isPresented: $showFields) { fieldEditor }
            if !narrow {
                Text(selectedLanguage.displayName + " · " + selectedFramework.rawValue)
                    .font(AppFont.bodyMedium).foregroundStyle(.secondary).lineLimit(1)
            }
            Button { confirmClear = true } label: {
                Label("清空", systemImage: "trash")
            }
            .disabled(!hasDraftContent && !importing && rootName == "APIResponse")
            .help("清空本次样本和生成结果，保留生成配置")
            .confirmationDialog("清空当前样本和生成结果？", isPresented: $confirmClear, titleVisibility: .visible) {
                Button("清空", role: .destructive) { resetSample(nil) }
                Button("取消", role: .cancel) {}
            } message: {
                Text("将同时清除字段调整。语言和框架设置、原始文件及抓包记录不受影响。")
            }
            if hostSize == nil, let workspaceStore {
                Button { ModelWorkspace.open(store: workspaceStore) } label: {
                    Image(systemName: "plus.rectangle.on.rectangle")
                }.help("在新窗口新建模型草稿").accessibilityLabel("新建模型窗口")
            }
            Spacer()
            if let output = previewOutput, output.files.count > 1 {
                Button("复制全部文本") { copyAllGeneratedCode() }.disabled(generatedOutput == nil)
            }
            Button { exportGeneratedFiles() } label: {
                Label(isMultipleFileExport ? "导出到目录…" : "导出文件…", systemImage: "square.and.arrow.up")
            }
            .buttonStyle(.borderedProminent)
            .disabled(generatedOutput == nil || unresolvedEdits)
        }
        .controlSize(.regular)
    }

    private var fieldEditor: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("字段调整").font(AppFont.sectionTitle)
                Spacer()
                Button("恢复全部") { edits.removeAll() }.disabled(edits.isEmpty)
                Button("完成") { showFields = false }
            }
            TextField("查找模型、原始键或属性名", text: $fieldSearch).textFieldStyle(.roundedBorder)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach((result?.fields ?? []).filter {
                        fieldSearch.isEmpty || "\($0.id.entity) \($0.id.rawKey) \($0.property)".localizedCaseInsensitiveContains(fieldSearch)
                    }) { field in
                        fieldRow(field)
                        Divider()
                    }
                }
            }
        }.padding().frame(width: 620, height: 480)
    }

    private func fieldRow(_ field: ModelFieldSummary) -> some View {
        let edit = Binding<ModelFieldEdit>(
            get: { edits[field.id] ?? ModelFieldEdit() },
            set: { edits[field.id] = $0 == ModelFieldEdit() ? nil : $0 }
        )
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(field.id.entity).foregroundStyle(.secondary)
                Text(verbatim: field.id.rawKey).font(AppFont.code(12)).lineLimit(1)
                Spacer()
                Text(field.inferred).foregroundStyle(.secondary)
                Button("恢复") { edits[field.id] = nil }.disabled(edits[field.id] == nil)
            }
            HStack {
                TextField(field.property, text: edit.name).textFieldStyle(.roundedBorder)
                    .disabled([.openAPI, .jsonSchema].contains(selectedLanguage))
                Picker("类型", selection: edit.scalar) {
                    ForEach(ModelFieldEdit.Scalar.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.labelsHidden().frame(width: 110).disabled(field.container)
                Picker("可选性", selection: edit.nullable) {
                    Text(field.nullable ? "默认可选" : "默认必填").tag(Bool?.none)
                    Text("可选").tag(Bool?.some(true))
                    Text("必填").tag(Bool?.some(false))
                }.labelsHidden().frame(width: 110)
                Toggle("忽略", isOn: edit.ignored)
            }
        }
    }

    private func rememberProfile() {
        let defaults = preferences
        let prefix = "models." + selectedLanguage.rawValue + "."
        defaults.set(storedLanguageRaw, forKey: "models.lastLanguage")
        defaults.set(storedFrameworkRaw, forKey: prefix + "modelGenFramework")
        defaults.set(classPrefix, forKey: prefix + "modelGenClassPrefix")
        defaults.set(parentClassName, forKey: prefix + "modelGenParentClass")
        defaults.set(allOptional, forKey: prefix + "modelGenAllOptional")
        defaults.set(camelCaseProperties, forKey: prefix + "modelGenCamelCase")
        defaults.set(includePublicAccess, forKey: prefix + "modelGenPublicAccess")
        defaults.set(includeFileHeader, forKey: prefix + "modelGenFileHeader")
        defaults.set(swiftIncludeSendable, forKey: prefix + "modelGenSwiftSendable")
        defaults.set(swiftMutableVar, forKey: prefix + "modelGenSwiftVar")
        defaults.set(swiftUseClass, forKey: prefix + "modelGenSwiftUseClass")
        defaults.set(goOmitEmpty, forKey: prefix + "modelGenGoOmitEmpty")
        defaults.set(reuseNestedTypes, forKey: prefix + "modelGenReuseNestedTypes")
        defaults.set(splitByType, forKey: prefix + "modelGenSplitFiles")
        defaults.set(goUsePointers, forKey: prefix + "modelGenGoPointers")
    }

    private func loadProfile(_ language: ModelTargetLanguage) {
        let defaults = preferences
        let prefix = "models." + language.rawValue + "."
        let legacy = (defaults.string(forKey: "modelGenLanguage") ?? "swift") == language.rawValue
        storedLanguageRaw = language.rawValue
        storedFrameworkRaw = defaults.object(forKey: prefix + "modelGenFramework") as? String
            ?? (legacy ? defaults.object(forKey: "modelGenFramework") as? String : nil) ?? ModelSerializationStyle.swiftCodableStruct.rawValue
        classPrefix = defaults.object(forKey: prefix + "modelGenClassPrefix") as? String
            ?? (legacy ? defaults.object(forKey: "modelGenClassPrefix") as? String : nil) ?? ""
        parentClassName = defaults.object(forKey: prefix + "modelGenParentClass") as? String
            ?? (legacy ? defaults.object(forKey: "modelGenParentClass") as? String : nil) ?? ""
        allOptional = defaults.object(forKey: prefix + "modelGenAllOptional") as? Bool
            ?? (legacy ? defaults.object(forKey: "modelGenAllOptional") as? Bool : nil) ?? true
        camelCaseProperties = defaults.object(forKey: prefix + "modelGenCamelCase") as? Bool
            ?? (legacy ? defaults.object(forKey: "modelGenCamelCase") as? Bool : nil) ?? true
        includePublicAccess = defaults.object(forKey: prefix + "modelGenPublicAccess") as? Bool
            ?? (legacy ? defaults.object(forKey: "modelGenPublicAccess") as? Bool : nil) ?? false
        includeFileHeader = defaults.object(forKey: prefix + "modelGenFileHeader") as? Bool
            ?? (legacy ? defaults.object(forKey: "modelGenFileHeader") as? Bool : nil) ?? true
        swiftIncludeSendable = defaults.object(forKey: prefix + "modelGenSwiftSendable") as? Bool
            ?? (legacy ? defaults.object(forKey: "modelGenSwiftSendable") as? Bool : nil) ?? true
        swiftMutableVar = defaults.object(forKey: prefix + "modelGenSwiftVar") as? Bool
            ?? (legacy ? defaults.object(forKey: "modelGenSwiftVar") as? Bool : nil) ?? false
        swiftUseClass = defaults.object(forKey: prefix + "modelGenSwiftUseClass") as? Bool
            ?? (legacy ? defaults.object(forKey: "modelGenSwiftUseClass") as? Bool : nil) ?? false
        goOmitEmpty = defaults.object(forKey: prefix + "modelGenGoOmitEmpty") as? Bool
            ?? (legacy ? defaults.object(forKey: "modelGenGoOmitEmpty") as? Bool : nil) ?? true
        reuseNestedTypes = defaults.object(forKey: prefix + "modelGenReuseNestedTypes") as? Bool
            ?? (legacy ? defaults.object(forKey: "modelGenReuseNestedTypes") as? Bool : nil) ?? false
        splitByType = defaults.object(forKey: prefix + "modelGenSplitFiles") as? Bool
            ?? (legacy ? defaults.object(forKey: "modelGenSplitFiles") as? Bool : nil) ?? false
        goUsePointers = defaults.object(forKey: prefix + "modelGenGoPointers") as? Bool
            ?? (legacy ? defaults.object(forKey: "modelGenGoPointers") as? Bool : nil) ?? false
    }

    private func choose(_ language: ModelTargetLanguage, style: ModelSerializationStyle? = nil) {
        rememberProfile()
        loadProfile(language)
        if let style { storedFrameworkRaw = style.rawValue }
        let previous = recent.split(separator: ",").map(String.init).filter { $0 != language.rawValue }
        recent = ([language.rawValue] + previous.prefix(3)).joined(separator: ",")
        search = ""
    }

    private var optionsPanel: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("生成配置").font(AppFont.sectionTitle)
                    Spacer()
                    let items = favorites.split(separator: ",").map(String.init)
                    let isFavorite = items.contains(selectedLanguage.rawValue)
                    Button {
                        favorites = (isFavorite ? items.filter { $0 != selectedLanguage.rawValue } : items + [selectedLanguage.rawValue]).joined(separator: ",")
                    } label: { Image(systemName: isFavorite ? "star.fill" : "star") }
                    .buttonStyle(.plain).help(isFavorite ? "取消收藏当前语言" : "收藏当前语言")
                }
                TextField("搜索语言、框架或扩展名", text: $search)
                    .textFieldStyle(.roundedBorder)
                if !search.isEmpty {
                    ForEach(ModelTargetLanguage.allCases) { lang in
                        ForEach(lang.availableFrameworks.filter {
                            "\(lang.displayName) .\(lang.fileExtension) \($0.rawValue)".localizedCaseInsensitiveContains(search)
                        }) { style in
                            Button("\(lang.displayName) · \(style.rawValue)") { choose(lang, style: style) }
                                .buttonStyle(.link)
                        }
                    }
                    Divider()
                }
                optionRow("语言") {
                    Menu {
                        ForEach(["收藏", "最近使用"], id: \.self) { label in
                            let list = (label == "收藏" ? favorites : recent).split(separator: ",").compactMap { ModelTargetLanguage(rawValue: String($0)) }
                            if !list.isEmpty {
                                Section(label) {
                                    ForEach(list) { lang in Button(lang.displayName) { choose(lang) } }
                                }
                            }
                        }
                        ForEach(ModelLanguageGroup.allCases) { group in
                            Section(group.title) {
                                ForEach(group.languages) { lang in Button(lang.displayName) { choose(lang) } }
                            }
                        }
                    } label: {
                        Text(selectedLanguage.displayName).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .menuStyle(.borderlessButton)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 7)
                    .frame(height: 26)
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
                    .accessibilityLabel("开发语言")
                }
                configurationToolbar
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
        }
    }

    private func optionRow<Content: View>(_ title: String, @ViewBuilder control: () -> Content) -> some View {
        HStack(spacing: 8) {
            Text(title).font(AppFont.secondary).foregroundStyle(.secondary)
                .frame(width: 48, alignment: .leading)
            control().frame(maxWidth: .infinity, alignment: .leading)
        }
        .controlSize(.regular)
    }

    private var configurationToolbar: some View {
        VStack(alignment: .leading, spacing: 12) {
            optionRow("框架") {
                Menu {
                    ForEach(selectedLanguage.availableFrameworks) { style in
                        Button(style.rawValue) { storedFrameworkRaw = style.rawValue }
                    }
                } label: {
                    Text(selectedFramework.rawValue).lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .help(selectedFramework.rawValue)
                .menuStyle(.borderlessButton)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 7)
                .frame(height: 26)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
                .accessibilityLabel("序列化框架")
            }
            optionRow("根类名") { TextField("APIResponse", text: $rootName) }
            optionRow("前缀") { TextField("可选", text: $classPrefix) }
            if selectedLanguage.supportsParentClass {
                optionRow("父类") {
                    TextField(selectedLanguage == .objectiveC
                              ? (selectedFramework == .objcJSONModel ? "默认 JSONModel" : "默认 NSObject")
                              : "可选", text: $parentClassName)
                }
            }
            Divider()
            Text("模型结构").font(AppFont.bodyMedium)
            VStack(alignment: .leading, spacing: 9) {
                Toggle("复用相同结构", isOn: $reuseNestedTypes)
                Toggle("全部属性可选", isOn: $allOptional)
                if ![.jsonSchema, .openAPI, .graphQL, .scala].contains(selectedLanguage) {
                    Toggle("蛇形转驼峰", isOn: $camelCaseProperties)
                    Toggle("文件头注释", isOn: $includeFileHeader)
                }
                if selectedLanguage.supportsPublicAccess {
                    Toggle("public 修饰", isOn: $includePublicAccess)
                }
                if selectedLanguage == .swift {
                    if selectedFramework.supportsSwiftClassToggle {
                        Toggle("使用 Class", isOn: $swiftUseClass)
                    }
                    if selectedFramework == .swiftCodableStruct || (!swiftUseClass && (selectedFramework == .swiftSmartCodable || selectedFramework == .swiftSwiftyJSON)) {
                        Toggle("Sendable", isOn: $swiftIncludeSendable)
                    }
                    if selectedFramework == .swiftCodableStruct || selectedFramework == .swiftSwiftyJSON {
                        Toggle("使用 var", isOn: $swiftMutableVar)
                    }
                } else if selectedLanguage == .go {
                    Toggle("omitempty", isOn: $goOmitEmpty)
                    Toggle("指针可选 (*T)", isOn: $goUsePointers)
                }
                Divider().padding(.vertical, 3)
                Text("文件与预览").font(AppFont.bodyMedium)
                Toggle("按类型拆分文件", isOn: $splitByType)
                Toggle("代码自动换行", isOn: $wrapLines)
            }
            .toggleStyle(.checkbox)
            .controlSize(.regular)
            .font(AppFont.secondary)
        }
        .textFieldStyle(.roundedBorder)
    }

    // MARK: - 左侧可编辑源 JSON 面板（可选展开）

    private var hasDraftContent: Bool { !editableJSON.isEmpty || !jsonText.isEmpty || !edits.isEmpty }

    private var hasEdits: Bool {
        editableJSON != jsonText || !edits.isEmpty || rootName != suggestedRootName || !path.isEmpty
    }

    private func updateDirtyState() { onEdit(hasEdits) }

    /// 重建源编辑器以隔离撤销栈。保留语言配置，原始样本与衍生状态一起失效。
    private func resetSample(_ next: CaptureModelDraft?) {
        switching?.cancel()
        if context?.resumed == true { saveCapture?(nil) }
        context = next
        sourceID = UUID()
        importing = false
        jsonText = next?.text ?? ""
        suggestedRootName = next?.root ?? "APIResponse"
        editableJSON = jsonText
        rootName = suggestedRootName
        format = .automatic
        path.removeAll()
        edits.removeAll()
        selectedFileIndex = 0
        unresolvedEdits = false
        nodeQuery = ""
        fieldSearch = ""
        fileSearch = ""
        sample = nil
        completedInput = nil
        diagnostic = ""
        message = ""
        result = nil
        showJSONEditorPane = true
        editingSource = next == nil
        onEdit(false)
    }

    private func chooseFile() {
        guard !importing else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json, .xml, .propertyList, .plainText]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.prompt = "打开"
        if panel.runModal() == .OK, let url = panel.url { importFile(url) }
    }

    private func importFile(_ url: URL) {
        transformSource {
            let authorized = url.startAccessingSecurityScopedResource()
            defer { if authorized { url.stopAccessingSecurityScopedResource() } }
            return try ModelSample.read(url)
        }
    }

    /// 文件读取或转换期间仍可编辑。晚到的结果不得覆盖已修改的内容。
    private func transformSource(replace: Bool = false, operation: @escaping @Sendable () throws -> String) {
        guard !importing else { return }
        importing = true
        let original = input
        let token = sourceID
        Task {
            defer { if token == sourceID { importing = false } }
            do {
                let text = try await Task.detached(priority: .userInitiated, operation: operation).value
                guard sourceID == token else { return }
                guard input == original else { throw ModelSample.Failure("草稿已变化，请重试") }
                guard !text.isEmpty, text.utf8.count <= ModelSample.limit else {
                    throw ModelSample.Failure("请提供非空且不超过 8 MiB 的样本")
                }
                if !replace, hostSize != nil {
                    let next = CaptureModelDraft(text: text)
                    if hasDraftContent { replacement = next }
                    else { editableJSON = text; showJSONEditorPane = true }
                    return
                }
                if !replace, hasDraftContent, let workspaceStore {
                    ModelWorkspace.open(jsonText: text, store: workspaceStore)
                    return
                }
                if !replace { path.removeAll() }
                editableJSON = text
                showJSONEditorPane = true
            } catch { if sourceID == token { inputError = error.localizedDescription } }
        }
    }

    private var canMerge: Bool {
        completedInput == input && sample?.format == .json && path.isEmpty
    }

    private func pasteSource(merge: Bool) {
        guard let text = NSPasteboard.general.string(forType: .string), !text.isEmpty else {
            inputError = "剪贴板中没有文本"
            return
        }
        if merge, let sample, canMerge {
            transformSource(replace: true) { try sample.merging(ModelSample.parse(text)) }
        } else {
            transformSource { text }
        }
    }

    private func formatJSON(pretty: Bool) {
        let original = editableJSON
        transformSource(replace: true) {
            let object = try JSONSerialization.jsonObject(with: Data(JSONModelGenerator.preprocessJSONText(original).utf8))
            let options: JSONSerialization.WritingOptions = pretty ? [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes] : [.withoutEscapingSlashes]
            let data = try JSONSerialization.data(withJSONObject: object, options: options)
            return String(decoding: data, as: UTF8.self)
        }
    }

    private var welcome: some View {
        VStack(spacing: 16) {
            Image(systemName: "curlybraces.square").font(.system(size: 38)).foregroundStyle(.secondary)
            Text("从数据生成模型").font(AppFont.sectionTitle)
            Text("在左侧输入数据，或拖入 JSON、XML、Plist 文件。")
                .font(AppFont.secondary).foregroundStyle(.secondary).multilineTextAlignment(.center)
            HStack(spacing: 10) {
                Button("粘贴数据") { pasteSource(merge: false) }.buttonStyle(.borderedProminent)
                Button("打开文件…", action: chooseFile)
            }
            if workspaceStore != nil && hostSize == nil {
                Button { showCapture = true } label: {
                    Label("从抓包选取…", systemImage: "antenna.radiowaves.left.and.right")
                }.buttonStyle(.link)
            }
            HStack(spacing: 12) {
                Text("试用示例").foregroundStyle(.secondary)
                Button("JSON") { format = .automatic; editableJSON = #"{ "items": [{ "id": 1, "name": "Sample" }] }"# }
                Button("XML") { format = .automatic; editableJSON = #"<feed><item id="1">A</item><item id="2">B</item></feed>"# }
                Button("Plist") { format = .automatic; editableJSON = #"<plist version="1.0"><dict><key>count</key><integer>2</integer></dict></plist>"# }
            }.font(AppFont.secondary).buttonStyle(.link)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: AppRadius.input))
    }

    private var nodePicker: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("选择模型根节点").font(AppFont.bodyMedium)
            TextField("搜索当前层级", text: $nodeQuery).textFieldStyle(.roundedBorder)
            List {
                ForEach(sample?.children.filter { nodeQuery.isEmpty || $0.title.localizedCaseInsensitiveContains(nodeQuery) } ?? [], id: \.self) { step in
                    Button {
                        path.append(step)
                        showNodes = false
                        nodeQuery = ""
                    } label: {
                        HStack {
                            Text(verbatim: step.title).lineLimit(1)
                            Spacer()
                            Image(systemName: "chevron.right")
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }
        }.padding().frame(width: 310, height: 330)
    }

    private var sourceActions: some View {
        Menu {
            if workspaceStore != nil && hostSize == nil {
                Button("从抓包选取…") { showCapture = true }
            }
            if !editableJSON.isEmpty {
                Button("合并剪贴板样本为对象数组") { pasteSource(merge: true) }
                    .disabled(!canMerge)
                Divider()
                if sample?.format == .json {
                    Button("格式化 JSON") { formatJSON(pretty: true) }
                    Button("压缩 JSON") { formatJSON(pretty: false) }
                }
                if !jsonText.isEmpty {
                    Button("恢复原始样本…") { confirmRestore = true }
                        .disabled(editableJSON == jsonText && path.isEmpty)
                }
            }
        } label: { Image(systemName: "ellipsis.circle") }
        .fixedSize().accessibilityLabel("样本操作").help("打开文件、粘贴、合并样本或格式化")
    }

    private var sourceJSONEditorPane: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Picker("源数据格式", selection: $format) {
                    ForEach(ModelSample.Format.allCases, id: \.self) { type in
                        Text(type.rawValue).tag(type)
                    }
                }.labelsHidden().fixedSize().onChange(of: format) { _, _ in path.removeAll() }
                Spacer(minLength: 0)
                if editableJSON.isEmpty {
                    Text("源数据").font(AppFont.caption).foregroundStyle(.secondary)
                } else {
                    Button(action: chooseFile) { Image(systemName: "folder") }
                        .accessibilityLabel("打开文件").help(hostSize == nil ? "在新窗口打开文件（⌘O）" : "打开文件（⌘O）")
                    Button { pasteSource(merge: false) } label: { Image(systemName: "doc.on.clipboard") }
                        .accessibilityLabel("粘贴数据").help(hostSize == nil ? "粘贴到新窗口" : "粘贴数据")
                    sourceActions
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 38)
            .controlSize(.small)
            .background(Color.primary.opacity(0.035))
            AppDivider()
            if !path.isEmpty || sample != nil {
                HStack(spacing: 6) {
                    if !path.isEmpty {
                        Button { path.removeAll() } label: { Image(systemName: "house") }.help("返回根节点")
                        Button { _ = path.popLast() } label: { Image(systemName: "chevron.left") }.help("返回上一级")
                    }
                    Text(verbatim: path.last?.title ?? "根节点").lineLimit(1)
                        .help(path.map(\.title).joined(separator: " › "))
                    Spacer(minLength: 0)
                    if sample?.children.isEmpty == false {
                        Button("选择节点") { showNodes = true }
                            .disabled(completedInput != input)
                            .popover(isPresented: $showNodes) { nodePicker }
                    }
                }.padding(.horizontal, 10).frame(height: 32).controlSize(.small).font(AppFont.caption)
                if let sample, sample.format != .json {
                    Button("预览转换结果 · 模型按 JSON 结构生成") { showStructure = true }
                        .disabled(completedInput != input)
                        .buttonStyle(.link).font(AppFont.caption).padding(.horizontal, 10).padding(.bottom, 8)
                        .popover(isPresented: $showStructure) {
                            VStack(alignment: .leading) {
                                Text("模型对应以下 JSON 结构，不包含原格式解码器。")
                                TextEditor(text: .constant(sample.json)).font(AppFont.code(13))
                                Button("复制 JSON") { ClipboardHelper.copy(sample.json) }
                            }.padding().frame(width: 460, height: 340)
                        }
                }
                AppDivider()
            }
            TextEditor(text: $editableJSON)
                .id(sourceID)
                .focused($editingSource)
                .overlay(alignment: .topLeading) {
                    if editableJSON.isEmpty {
                        Text("粘贴或拖入 JSON、XML、Plist")
                            .font(AppFont.secondary).foregroundStyle(.secondary)
                            .padding(.horizontal, 6).padding(.top, 3).allowsHitTesting(false)
                    }
                }
                .font(AppFont.code(clampedFontSize))
                .scrollContentBackground(.hidden)
                .padding(8)
        }
        .background(Color.primary.opacity(0.025))
        .clipShape(RoundedRectangle(cornerRadius: AppRadius.input))
        .overlay {
            RoundedRectangle(cornerRadius: AppRadius.input)
                .strokeBorder(completedInput == input && result == nil && !editableJSON.isEmpty
                    ? Color.red.opacity(0.55) : AppBorder.innerWell(for: colorScheme), lineWidth: AppStroke.hairline)
        }
    }

    // MARK: - 右侧代码输出区（单文件全宽 / Objective-C .h + .m 可调双栏）

    @ViewBuilder
    private func outputPreviewArea(wide: Bool) -> some View {
        if editableJSON.isEmpty {
            welcome
        } else if let output = previewOutput, !output.files.isEmpty {
            let index = min(selectedFileIndex, output.files.count - 1)
            let pair = selectedLanguage == .objectiveC ? output.objectiveCPair(at: index) : nil
            VStack(alignment: .leading, spacing: 8) {
                if let pair {
                    HStack(spacing: 8) {
                        if output.files.count > 2 { fileBrowser(output, paired: true) }
                        Spacer(minLength: 0)
                        Picker("预览", selection: $objcPreview) {
                            ForEach(ObjCPreview.allCases, id: \.self) { mode in
                                Text(mode.rawValue).tag(mode)
                            }
                        }
                        .pickerStyle(.segmented).labelsHidden().fixedSize()
                        .help("双文件模式会根据输出区宽度自动左右或上下排列")
                    }
                    switch objcPreview {
                    case .both:
                        if wide {
                            HSplitView {
                                codeFilePane(file: pair.header, idSuffix: "header")
                                    .frame(minWidth: 320).padding(.trailing, 6)
                                codeFilePane(file: pair.implementation, idSuffix: "implementation")
                                    .frame(minWidth: 320).padding(.leading, 6)
                            }
                        } else {
                            VSplitView {
                                codeFilePane(file: pair.header, idSuffix: "header")
                                    .frame(minHeight: 168).padding(.bottom, 6)
                                codeFilePane(file: pair.implementation, idSuffix: "implementation")
                                    .frame(minHeight: 168).padding(.top, 6)
                            }
                        }
                    case .header: codeFilePane(file: pair.header, idSuffix: "header")
                    case .implementation: codeFilePane(file: pair.implementation, idSuffix: "implementation")
                    }
                } else {
                    if output.files.count > 1 { fileBrowser(output, paired: false) }
                    codeFilePane(file: output.files[index], idSuffix: "single-\(index)")
                }
            }
            .disabled(generatedOutput == nil)
            .allowsHitTesting(generatedOutput != nil)
            .overlay(alignment: .top) {
                if generatedOutput == nil {
                    Text("正在更新预览…").font(AppFont.caption)
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(.regularMaterial, in: Capsule()).padding(.top, 6)
                }
            }
        } else {
            VStack(spacing: 12) {
                if completedInput != input {
                    ProgressView("正在生成…")
                } else {
                    Image(systemName: editableJSON.isEmpty ? "curlybraces" : "exclamationmark.triangle")
                        .font(.largeTitle).foregroundStyle(.secondary)
                }
                Text(completedInput == input ? diagnostic : "")
                    .font(AppFont.secondary)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 460)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous)
                    .strokeBorder(AppBorder.innerWell(for: colorScheme), lineWidth: AppStroke.hairline)
            )
        }
    }

    private func fileBrowser(_ output: GeneratedModelOutput, paired: Bool) -> some View {
        Button { showFiles.toggle() } label: {
            Label(paired ? "切换模型" : "浏览文件", systemImage: "folder")
        }
        .popover(isPresented: $showFiles) {
            VStack {
                TextField("搜索生成文件", text: $fileSearch).textFieldStyle(.roundedBorder)
                List {
                    ForEach(Array(output.files.enumerated()), id: \.offset) { idx, file in
                        if (!paired || file.fileName.hasSuffix(".h")) &&
                            (fileSearch.isEmpty || file.fileName.localizedCaseInsensitiveContains(fileSearch)) {
                            Button {
                                selectedFileIndex = idx
                                showFiles = false
                                fileSearch = ""
                            } label: {
                                HStack {
                                    Text(verbatim: paired ? String(file.fileName.dropLast(2)) : file.fileName)
                                    Spacer()
                                    if idx == selectedFileIndex { Image(systemName: "checkmark") }
                                }.contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }
                    }
                }
            }.padding().frame(width: 340, height: 340)
        }
    }

    private func codeFilePane(file: GeneratedModelFile, idSuffix: String) -> some View {
        let lineCount = file.lineCount
        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "doc.text")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                Text(verbatim: file.fileName)
                    .help(file.fileName)
                    .truncationMode(.middle)
                    .font(AppFont.code(12.5, weight: .semibold))
                    .lineLimit(1)
                Spacer(minLength: 0)
                Text("\(lineCount) 行").font(AppFont.captionRegular).foregroundStyle(.secondary).fixedSize()
                Button {
                    ClipboardHelper.copy(file.content)
                    notify("已复制 \(file.fileName)")
                } label: {
                    Label("复制", systemImage: "doc.on.doc")
                }
                .controlSize(.small).fixedSize().help("复制 \(file.fileName)")
            }
            .padding(.horizontal, 10)
            .frame(height: 38)
            .background(Color.primary.opacity(0.035))

            AppDivider()

            SelectableCodeTextView(
                contentID: "model-\(selectedLanguage.rawValue)-\(selectedFramework.rawValue)-\(idSuffix)-\(file.fileName)",
                text: file.content,
                isJSON: selectedLanguage == .jsonSchema || selectedLanguage == .openAPI,
                isHex: false,
                isSourceCode: selectedLanguage != .jsonSchema && selectedLanguage != .openAPI,
                knownLineCount: file.lineCount,
                wrapLines: wrapLines,
                fontSize: clampedFontSize,
                showLineNumbers: true,
                searchQuery: "",
                activeMatchIndex: 0,
                colorScheme: colorScheme,
                onMatchCountChange: nil
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color.primary.opacity(0.025), in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous)
                .strokeBorder(AppBorder.innerWell(for: colorScheme), lineWidth: AppStroke.hairline)
        )
    }

    private var footerBar: some View {
        HStack(spacing: 12) {
            if importing { ProgressView().controlSize(.small) }
            if let sample, completedInput == input {
                Text(sample.format.rawValue).font(AppFont.caption).foregroundStyle(.secondary)
            }
            Text(unresolvedEdits ? "字段已变化，请在字段面板恢复调整后再导出" : !message.isEmpty ? message : generatedOutput.map {
                "\($0.entityCount) 个模型   ·   \($0.propertyCount) 个字段   ·   \($0.files.count) 个文件"
            } ?? "模型生成器").lineLimit(1)
                .font(AppFont.captionRegular)
                .foregroundStyle(.secondary)

            Spacer()

            HStack(spacing: 4) {
                Button {
                    codeFontSize = max(11.0, codeFontSize - 1.0)
                } label: {
                    Text("A-")
                        .font(AppFont.code(11.5, weight: .semibold))
                        .frame(width: 24, height: 22)
                }
                .buttonStyle(.plain)
                .help("缩小代码字号")

                Text(String(format: "%.1f", clampedFontSize))
                    .font(AppFont.code(11.5, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 32)

                Button {
                    codeFontSize = min(20.0, codeFontSize + 1.0)
                } label: {
                    Text("A+")
                        .font(AppFont.code(11.5, weight: .semibold))
                        .frame(width: 24, height: 22)
                }
                .buttonStyle(.plain)
                .help("放大代码字号")
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: AppRadius.control, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: AppRadius.control, style: .continuous)
                    .strokeBorder(AppBorder.innerWell(for: colorScheme), lineWidth: AppStroke.hairline)
            )


        }
    }

    // MARK: - 复制与文件导出动作

    private func notify(_ text: String) {
        message = text
        onCopyToast(text)
    }

    private func copyAllGeneratedCode() {
        guard let output = generatedOutput, !output.files.isEmpty else { return }
        if output.files.count == 1 {
            ClipboardHelper.copy(output.files[0].content)
            notify("已复制 \(selectedLanguage.displayName) 模型代码（\(output.files[0].fileName)）")
        } else {
            let merged = output.files.map { "// MARK: - \($0.fileName)\n\n\($0.content)" }.joined(separator: "\n\n")
            ClipboardHelper.copy(merged)
            notify("已复制全部 \(output.files.count) 个文件代码（\(output.files.map(\.fileName).joined(separator: " + "))）")
        }
    }

    private func exportGeneratedFiles() {
        guard let output = generatedOutput, !output.files.isEmpty else { return }
        if !splitByType, output.files.count == 1, let file = output.files.first {
            let panel = NSSavePanel()
            panel.title = "导出 \(selectedLanguage.displayName) 模型文件"
            panel.nameFieldStringValue = file.fileName
            if panel.runModal() == .OK, let url = panel.url {
                do {
                    try file.content.write(to: url, atomically: true, encoding: .utf8)
                    notify("已导出模型文件：\(url.lastPathComponent)")
                } catch {
                    notify("导出失败：\(error.localizedDescription)")
                }
            }
        } else {
            let panel = NSOpenPanel()
            panel.title = "选择保存模型文件的目录"
            panel.canChooseFiles = false
            panel.canChooseDirectories = true
            panel.canCreateDirectories = true
            panel.prompt = "导出到此目录"
            if panel.runModal() == .OK, let dirURL = panel.url {
                do {
                    let directory = try JSONModelGenerator.export(output, to: dirURL)
                    notify("已导出 \(output.files.count) 个文件至 \(directory.lastPathComponent)")
                } catch let nsError as NSError where nsError.domain == NSCocoaErrorDomain && nsError.code == NSFileWriteFileExistsError {
                    notify("导出失败：目标目录已存在 Models 文件夹，请更换目录或先清理旧文件")
                } catch {
                    notify("导出失败：\(error.localizedDescription)")
                }
            }
        }
    }
}

// MARK: - 纯本地 JWT Token 解码弹窗

struct JWTInspectorSheet: View {
    let tokens: [DecodedJWTToken]
    let onCopyToast: (String) -> Void
    let onClose: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var selectedIndex = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("JWT 令牌本地解码（零联网）")
                        .font(AppFont.sectionTitle)
                    Text("纯本地解析 Base64URL Header 与 Payload，绝不将 Token 上传至任何外部网站")
                        .font(AppFont.captionRegular)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("完成") { onClose() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .keyboardShortcut(.cancelAction)
            }

            if tokens.count > 1 {
                Picker("选择令牌", selection: $selectedIndex) {
                    ForEach(Array(tokens.enumerated()), id: \.offset) { idx, tk in
                        Text(tk.sourceLabel).tag(idx)
                    }
                }
                .pickerStyle(.segmented)
                .controlSize(.small)
            }

            if tokens.indices.contains(selectedIndex) {
                let tk = tokens[selectedIndex]
                HStack(spacing: 8) {
                    StatusPill(text: tk.sourceLabel, tint: .blue)
                    StatusPill(text: "算法 \(tk.algorithm)", tint: .secondary)
                    StatusPill(text: tk.expirySummary, tint: tk.isExpired ? .red : .green)
                    Spacer()
                    Button("复制 Payload") {
                        ClipboardHelper.copy(tk.payloadPrettyJSON)
                        onCopyToast("已复制 JWT Payload JSON")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("Header")
                        .font(AppFont.caption)
                        .foregroundStyle(.secondary)
                    SelectableCodeTextView(
                        contentID: "jwt-h-\(tk.id.uuidString)",
                        text: tk.headerPrettyJSON,
                        isJSON: true,
                        isHex: false,
                        wrapLines: true,
                        fontSize: 12.5,
                        showLineNumbers: false,
                        searchQuery: "",
                        activeMatchIndex: 0,
                        colorScheme: colorScheme,
                        onMatchCountChange: nil
                    )
                    .frame(height: 92)
                    .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous)
                            .strokeBorder(AppBorder.innerWell(for: colorScheme), lineWidth: AppStroke.hairline)
                    )
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("Payload 载荷")
                        .font(AppFont.caption)
                        .foregroundStyle(.secondary)
                    SelectableCodeTextView(
                        contentID: "jwt-p-\(tk.id.uuidString)",
                        text: tk.payloadPrettyJSON,
                        isJSON: true,
                        isHex: false,
                        wrapLines: true,
                        fontSize: 13.0,
                        showLineNumbers: true,
                        searchQuery: "",
                        activeMatchIndex: 0,
                        colorScheme: colorScheme,
                        onMatchCountChange: nil
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous)
                            .strokeBorder(AppBorder.innerWell(for: colorScheme), lineWidth: AppStroke.hairline)
                    )
                }
            }
        }
        .padding(18)
        .frame(width: 640, height: 520)
    }
}

// MARK: - 双请求结构化 Diff 对比视图

struct NetworkRequestDiffSheet: View {
    let baseline: NetworkCaptureEntry
    let target: NetworkCaptureEntry
    let maskSensitiveHeaders: Bool
    let onClose: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var diffScope: DiffScope = .responseBody
    @State private var onlyShowDifferences = false

    private enum DiffScope: String, CaseIterable, Identifiable {
        case responseBody = "响应正文"
        case requestBody = "请求正文"
        case headers = "请求与响应头"
        var id: String { rawValue }
    }

    private func formattedPair() -> (left: String, right: String) {
        switch diffScope {
        case .responseBody:
            let l = NetworkCaptureStore.decodeBodyPayload(data: baseline.responseBodyData, contentType: baseline.responseContentType).prettyText
            let r = NetworkCaptureStore.decodeBodyPayload(data: target.responseBodyData, contentType: target.responseContentType).prettyText
            return (l, r)
        case .requestBody:
            let lCT = baseline.requestHeaders.first(where: { $0.key.caseInsensitiveCompare("Content-Type") == .orderedSame })?.value ?? ""
            let rCT = target.requestHeaders.first(where: { $0.key.caseInsensitiveCompare("Content-Type") == .orderedSame })?.value ?? ""
            let l = NetworkCaptureStore.decodeBodyPayload(data: baseline.requestBodyData, contentType: lCT).prettyText
            let r = NetworkCaptureStore.decodeBodyPayload(data: target.requestBodyData, contentType: rCT).prettyText
            return (l, r)
        case .headers:
            func renderHeaders(_ e: NetworkCaptureEntry) -> String {
                let req = e.requestHeaders.sorted { $0.key < $1.key }.map {
                    "[REQ] \($0.key): \(NetworkCaptureStore.displayHeaderValue(name: $0.key, value: $0.value, maskSensitive: maskSensitiveHeaders))"
                }
                let resp = e.responseHeaders.sorted { $0.key < $1.key }.map {
                    "[RESP] \($0.key): \(NetworkCaptureStore.displayHeaderValue(name: $0.key, value: $0.value, maskSensitive: maskSensitiveHeaders))"
                }
                return (req + [""] + resp).joined(separator: "\n")
            }
            return (renderHeaders(baseline), renderHeaders(target))
        }
    }

    var body: some View {
        let pair = formattedPair()
        let result = StructuredDiffEngine.diff(baseline: pair.left, target: pair.right)
        let visibleLines = onlyShowDifferences ? result.lines.filter { $0.kind != .unchanged } : result.lines

        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("双请求结构化 Diff 对比")
                        .font(AppFont.sectionTitle)
                    Text("快速定位两次接口调用之间的参数、请求头与 JSON 返回字段差异")
                        .font(AppFont.captionRegular)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("完成") { onClose() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .keyboardShortcut(.cancelAction)
            }

            HStack(spacing: 10) {
                diffEntryCard(label: "基准 (旧)", tint: .red, entry: baseline)
                Image(systemName: "arrow.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                diffEntryCard(label: "对比目标 (新)", tint: .green, entry: target)
            }

            HStack(spacing: 10) {
                Picker("", selection: $diffScope) {
                    ForEach(DiffScope.allCases) { scope in
                        Text(scope.rawValue).tag(scope)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                .frame(width: 280)

                Toggle("仅看差异行", isOn: $onlyShowDifferences)
                    .toggleStyle(.checkbox)
                    .controlSize(.small)
                    .font(AppFont.caption)

                Spacer()

                if result.hasDifferences {
                    HStack(spacing: 6) {
                        StatusPill(text: "+\(result.addedCount) 新增", tint: .green)
                        StatusPill(text: "-\(result.removedCount) 删除", tint: .red)
                    }
                } else {
                    StatusPill(text: "内容完全一致", tint: .blue)
                }
            }

            ScrollView([.vertical, .horizontal]) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if visibleLines.isEmpty {
                        Text(result.hasDifferences ? "无匹配差异行" : "两条记录的「\(diffScope.rawValue)」完全一致，未检测到差异。")
                            .font(AppFont.secondary)
                            .foregroundStyle(.secondary)
                            .padding(24)
                    } else {
                        ForEach(visibleLines) { line in
                            HStack(spacing: 0) {
                                Text(line.leftLineNumber.map(String.init) ?? "")
                                    .frame(width: 38, alignment: .trailing)
                                    .foregroundStyle(.tertiary)
                                Text(line.rightLineNumber.map(String.init) ?? "")
                                    .frame(width: 38, alignment: .trailing)
                                    .foregroundStyle(.tertiary)
                                Text(line.kind == .added ? "+" : (line.kind == .removed ? "-" : " "))
                                    .frame(width: 20, alignment: .center)
                                    .foregroundStyle(line.kind == .added ? .green : (line.kind == .removed ? .red : .secondary))
                                Text(line.text)
                                    .foregroundStyle(.primary)
                                    .textSelection(.enabled)
                                Spacer(minLength: 16)
                            }
                            .font(AppFont.code(12))
                            .padding(.vertical, 2.5)
                            .padding(.horizontal, 6)
                            .background(diffLineBackground(line.kind))
                        }
                    }
                }
                .frame(minWidth: 740, alignment: .leading)
            }
            .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous)
                    .strokeBorder(AppBorder.innerWell(for: colorScheme), lineWidth: AppStroke.hairline)
            )
        }
        .padding(18)
        .frame(width: 820, height: 600)
    }

    private func diffLineBackground(_ kind: StructuredDiffLine.Kind) -> Color {
        switch kind {
        case .added:
            return Color.green.opacity(colorScheme == .dark ? 0.16 : 0.12)
        case .removed:
            return Color.red.opacity(colorScheme == .dark ? 0.16 : 0.12)
        case .unchanged:
            return Color.clear
        }
    }

    private func diffEntryCard(label: String, tint: Color, entry: NetworkCaptureEntry) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                StatusPill(text: label, tint: tint)
                StatusPill(text: entry.method, tint: .blue)
                if let code = entry.statusCode {
                    StatusPill(text: "\(code)", tint: code >= 400 ? .red : .green)
                }
                Spacer()
                Text("\(entry.durationMs)ms · \(entry.formattedSize)")
                    .font(AppFont.code(10.5))
                    .foregroundStyle(.secondary)
            }
            Text("\(entry.host)\(entry.path)")
                .font(AppFont.code(11))
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous)
                .strokeBorder(AppBorder.innerWell(for: colorScheme), lineWidth: AppStroke.hairline)
        )
    }
}
