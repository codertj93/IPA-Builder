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

struct SelectableCodeTextView: NSViewRepresentable {
    let contentID: String
    let text: String
    let isJSON: Bool
    let isHex: Bool
    var isSourceCode: Bool = false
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

    func updateNSView(_ nsView: NSView, context: Context) {
        guard let host = nsView as? CodeEditorContainerView,
              let textView = context.coordinator.textView else { return }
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

        // 2. 仅当条目 / 正文 / 字号 / 配色 / 换行 / 搜索词变化时才重建富文本，避免 60ms 抓包刷帧时重置用户鼠标选中区域！
        let trimmedQuery = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveFontSize = max(10, min(22, fontSize))
        let isDifferentEntry = coord.lastContentID != contentID
        let signature = "\(contentID)-\(text.hashValue)-\(text.utf8.count)-\(isJSON)-\(isHex)-\(isSourceCode)-\(wrapLines)-\(effectiveFontSize)-\(colorScheme == .dark ? 1 : 0)-\(trimmedQuery)"
        let contentChanged = coord.lastSignature != signature

        if contentChanged {
            coord.lastSignature = signature
            coord.lastContentID = contentID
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

            let savedScroll = isDifferentEntry ? NSPoint.zero : scroll.contentView.bounds.origin
            textView.textStorage?.setAttributedString(attributed)
            let lineCount = text.isEmpty ? 1 : text.utf8.reduce(1) { $1 == 0x0A ? $0 + 1 : $0 }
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
                DispatchQueue.main.async {
                    onMatchCountChange(count)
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
        var lastWrapLines: Bool?
        var lastActiveMatchIndex: Int = 0
        var matchRanges: [NSRange] = []

        deinit {
            if let obs = boundsObserver {
                NotificationCenter.default.removeObserver(obs)
            }
        }
    }

    // MARK: - 静态预编译高亮与搜索着色引擎

    private static let stringRegex = try? NSRegularExpression(pattern: #":\s*("(?:\\.|[^"\\])*")"#)
    private static let keyRegex = try? NSRegularExpression(pattern: #"("(?:\\.|[^"\\])*")\s*:"#)
    private static let numberRegex = try? NSRegularExpression(pattern: #"(?<=[:,\[\s])(-?\d+(?:\.\d+)?(?:[eE][+-]?\d+)?)"#)
    private static let boolRegex = try? NSRegularExpression(pattern: #"\b(true|false|null)\b"#)

    // 多语言源码高亮正则（覆盖 17 种语言与 40 种框架/协议）
    private static let codeKeywordRegex = try? NSRegularExpression(
        pattern: #"\b(import|from|package|use|using|namespace|export|public|private|protected|internal|final|static|const|let|var|val|struct|class|interface|type|enum|typealias|data|record|implements|extends|factory|required|return|if|else|for|in|case|pub|fn|def|end|pass|self|this|super|new|nil|null|None|true|false|True|False|YES|NO|part|void|constructor|mutating|readonly|partial|inline|virtual|override|function|array|strict_types|declare|require_relative|attr_reader|module|syntax|message|repeated|optional|with|switch|default)\b"#
    )
    private static let codeTypeRegex = try? NSRegularExpression(
        pattern: #"\b(String|Int|Int64|Double|Float|Bool|NSString|NSInteger|NSArray|NSDictionary|NSObject|BOOL|Long|Boolean|List|Map|Any|Object|Optional|Vec|Option|BaseModel|Codable|Sendable|SmartCodable|HandyJSON|Convertible|Mappable|JSON|JSONModel|Serializable|string|number|boolean|unknown|int64|int64_t|float64|bool|int|long|double|str|float|i64|f64|dynamic|mixed|std|nlohmann|Record|Hash|Array|HelpingMapper|Property|ModelPropertyKey)\b"#
    )
    private static let codeAttrRegex = try? NSRegularExpression(pattern: #"(@[A-Za-z_][A-Za-z0-9_]*|#\[[^\]]+\]|\[JsonProperty(?:Name)?\([^\]]+\)\]|#(?:import|include|pragma|nullable)\b|NS_ASSUME_NONNULL_BEGIN|NS_ASSUME_NONNULL_END)"#)
    // 先匹配完整字面量，避免 URL 中的双斜杠被当作行注释。
    private static let sourceTokenRegex = try? NSRegularExpression(
        pattern: ##"(@?"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'|`[^`]*`)|(//[^\n]*|/\*[\s\S]*?\*/|(?m)^\s*#(?!(?:import|\[))[^\n]*)"##
    )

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
        let mutable = NSMutableAttributedString(string: text, attributes: attrs)
        let nsText = text as NSString
        let fullRange = NSRange(location: 0, length: nsText.length)

        func apply(_ regex: NSRegularExpression?, color: NSColor, captureGroup: Int = 1) {
            guard let regex else { return }
            for match in regex.matches(in: text, range: fullRange) {
                let r = match.numberOfRanges > captureGroup ? match.range(at: captureGroup) : match.range
                if r.location != NSNotFound && NSMaxRange(r) <= fullRange.length {
                    mutable.addAttribute(.foregroundColor, value: color, range: r)
                }
            }
        }

        if isJSON && text.utf8.count <= 200_000 {
            let keyColor = colorScheme == .dark
                ? NSColor(calibratedRed: 0.48, green: 0.76, blue: 1.0, alpha: 1.0)
                : NSColor(calibratedRed: 0.05, green: 0.36, blue: 0.78, alpha: 1.0)
            let strColor = colorScheme == .dark
                ? NSColor(calibratedRed: 0.56, green: 0.88, blue: 0.62, alpha: 1.0)
                : NSColor(calibratedRed: 0.08, green: 0.50, blue: 0.24, alpha: 1.0)
            let numColor = colorScheme == .dark
                ? NSColor(calibratedRed: 0.80, green: 0.64, blue: 1.0, alpha: 1.0)
                : NSColor(calibratedRed: 0.52, green: 0.20, blue: 0.74, alpha: 1.0)
            let boolColor = colorScheme == .dark
                ? NSColor(calibratedRed: 1.0, green: 0.66, blue: 0.38, alpha: 1.0)
                : NSColor(calibratedRed: 0.80, green: 0.32, blue: 0.05, alpha: 1.0)

            apply(stringRegex, color: strColor)
            apply(keyRegex, color: keyColor)
            apply(numberRegex, color: numColor)
            apply(boolRegex, color: boolColor)
        } else if isSourceCode && text.utf8.count <= 200_000 {
            let kwColor = colorScheme == .dark
                ? NSColor(calibratedRed: 0.98, green: 0.47, blue: 0.70, alpha: 1.0)
                : NSColor(calibratedRed: 0.68, green: 0.12, blue: 0.54, alpha: 1.0)
            let typeColor = colorScheme == .dark
                ? NSColor(calibratedRed: 0.44, green: 0.82, blue: 0.98, alpha: 1.0)
                : NSColor(calibratedRed: 0.04, green: 0.42, blue: 0.68, alpha: 1.0)
            let attrColor = colorScheme == .dark
                ? NSColor(calibratedRed: 1.0, green: 0.72, blue: 0.42, alpha: 1.0)
                : NSColor(calibratedRed: 0.74, green: 0.34, blue: 0.04, alpha: 1.0)
            let strColor = colorScheme == .dark
                ? NSColor(calibratedRed: 0.58, green: 0.88, blue: 0.58, alpha: 1.0)
                : NSColor(calibratedRed: 0.10, green: 0.52, blue: 0.22, alpha: 1.0)
            let commentColor = colorScheme == .dark
                ? NSColor(calibratedWhite: 0.52, alpha: 1.0)
                : NSColor(calibratedWhite: 0.48, alpha: 1.0)

            apply(codeTypeRegex, color: typeColor)
            apply(codeKeywordRegex, color: kwColor)
            apply(codeAttrRegex, color: attrColor)
            for token in sourceTokenRegex?.matches(in: text, range: fullRange) ?? [] {
                let color = token.range(at: 1).location == NSNotFound ? commentColor : strColor
                mutable.addAttribute(.foregroundColor, value: color, range: token.range)
            }
        }

        var matchRanges: [NSRange] = []
        if !searchQuery.isEmpty {
            var searchStart = 0
            while searchStart < nsText.length && matchRanges.count < 500 {
                let remaining = NSRange(location: searchStart, length: nsText.length - searchStart)
                let found = nsText.range(of: searchQuery, options: [.caseInsensitive], range: remaining)
                if found.location == NSNotFound || found.length == 0 { break }
                matchRanges.append(found)
                searchStart = NSMaxRange(found)
            }
            if !matchRanges.isEmpty {
                let safeIdx = ((activeMatchIndex % matchRanges.count) + matchRanges.count) % matchRanges.count
                let normalBg = NSColor.systemYellow.withAlphaComponent(colorScheme == .dark ? 0.34 : 0.45)
                let activeBg = NSColor.systemOrange.withAlphaComponent(colorScheme == .dark ? 0.72 : 0.78)
                for (i, r) in matchRanges.enumerated() {
                    mutable.addAttribute(.backgroundColor, value: i == safeIdx ? activeBg : normalBg, range: r)
                }
            }
        }

        return (mutable, matchRanges)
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
                        let childPath = path == "$" ? "$.\(k)" : "\(path).\(k)"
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
                                onCopyToast: onCopyToast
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
                        onCopyToast: onCopyToast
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

struct CapturedImageInspectorView: View {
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
                    Button("转换为 PNG 保存...") { saveAsPNG() }
                    Button("在系统「预览」中打开") { openInPreviewApp() }
                    Divider()
                    Button("复制图片 URL") {
                        ClipboardHelper.copy(entry.fullURL)
                        onToast("已复制图片链接")
                    }
                }
                .help("支持直接拖拽此图片到桌面 / Finder / 微信，双击放大，右键更多操作")

                Text("\(pixelDimensionsText) · \(entry.responseContentType.isEmpty ? "image" : entry.responseContentType) · \(entry.formattedSize) · 可直接拖拽图片到桌面保存")
                    .font(AppFont.code(11))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)

                AppFlowLayout(spacing: 6) {
                    Button {
                        copyImageToPasteboard()
                    } label: {
                        Label("复制图片", systemImage: "doc.on.doc")
                            .font(AppFont.caption)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)

                    Button {
                        onSaveOriginal()
                    } label: {
                        Label("保存原图", systemImage: "square.and.arrow.down")
                            .font(AppFont.caption)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button {
                        saveAsPNG()
                    } label: {
                        Label("转 PNG 保存", systemImage: "photo")
                            .font(AppFont.caption)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button {
                        openInPreviewApp()
                    } label: {
                        Label("系统预览", systemImage: "eye")
                            .font(AppFont.caption)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button {
                        ClipboardHelper.copy(entry.fullURL)
                        onToast("已复制图片链接")
                    } label: {
                        Label("复制链接", systemImage: "link")
                            .font(AppFont.caption)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(6)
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
        pb.writeObjects([image])
        onToast("已复制图片到剪贴板，可直接粘贴到微信 / Figma / 文档")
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
            try? png.write(to: url, options: .atomic)
            onToast("已保存 PNG 图片：\(url.lastPathComponent)")
        }
    }

    private func openInPreviewApp() {
        let ext: String = {
            let ct = entry.responseContentType.lowercased()
            if ct.contains("png") { return "png" }
            if ct.contains("webp") { return "webp" }
            if ct.contains("heif") || ct.contains("heic") { return "heic" }
            if ct.contains("gif") { return "gif" }
            return "jpg"
        }()
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("ipabuilder-preview-\(entry.id.uuidString.prefix(8)).\(ext)")
        try? imageData.write(to: tmp, options: .atomic)
        NSWorkspace.shared.open(tmp)
    }

    private func makeDraggableImageProvider() -> NSItemProvider {
        let png = pngDataFromImage()
        let ext = png != nil ? "png" : "bin"
        let baseName = URL(fileURLWithPath: entry.path).deletingPathExtension().lastPathComponent
        let cleanName = baseName.isEmpty ? "captured-image" : String(baseName.prefix(32))
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(cleanName)-\(entry.id.uuidString.prefix(6)).\(ext)")
        try? (png ?? imageData).write(to: tmp, options: .atomic)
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

// MARK: - 多语言 JSON 模型代码生成工作台（对标 JSONConverter：10 种主流语言 · 17 种生态框架 · OC .h/.m 双栏 · 配置记忆 · 一键导出文件）

typealias SwiftCodableGeneratorSheet = JSONModelGeneratorSheet

struct JSONModelGeneratorSheet: View {
    let jsonText: String
    let suggestedRootName: String
    let onCopyToast: (String) -> Void
    let onClose: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    // 自动记忆开发者的语言、框架、前缀与属性习惯
    @AppStorage("modelGenLanguage") private var storedLanguageRaw: String = ModelTargetLanguage.swift.rawValue
    @AppStorage("modelGenFramework") private var storedFrameworkRaw: String = ModelSerializationStyle.swiftCodableStruct.rawValue
    @AppStorage("modelGenClassPrefix") private var classPrefix: String = ""
    @AppStorage("modelGenParentClass") private var parentClassName: String = ""
    @AppStorage("modelGenAllOptional") private var allOptional: Bool = true
    @AppStorage("modelGenCamelCase") private var camelCaseProperties: Bool = true
    @AppStorage("modelGenPublicAccess") private var includePublicAccess: Bool = false
    @AppStorage("modelGenFileHeader") private var includeFileHeader: Bool = true
    @AppStorage("modelGenSwiftSendable") private var swiftIncludeSendable: Bool = true
    @AppStorage("modelGenSwiftVar") private var swiftMutableVar: Bool = false
    @AppStorage("modelGenSwiftUseClass") private var swiftUseClass: Bool = false
    @AppStorage("modelGenGoOmitEmpty") private var goOmitEmpty: Bool = true
    @AppStorage("modelGenReuseNestedTypes") private var reuseNestedTypes = false
    @AppStorage("modelGenSplitFiles") private var splitByType = false
    @AppStorage("modelGenGoPointers") private var goUsePointers: Bool = false
    @AppStorage("modelGenCodeFontSize") private var codeFontSize: Double = 13.5
    @AppStorage("modelGenWrapLines") private var wrapLines: Bool = false

    @State private var editableJSON: String
    @State private var rootName: String
    @State private var showJSONEditorPane: Bool = false
    @State private var ocDualPaneMode: Bool = true
    @State private var selectedFileIndex: Int = 0

    private var clampedFontSize: CGFloat {
        CGFloat(min(max(codeFontSize, 11.0), 20.0))
    }

    init(
        jsonText: String,
        suggestedRootName: String,
        onCopyToast: @escaping (String) -> Void,
        onClose: @escaping () -> Void
    ) {
        self.jsonText = jsonText
        self.suggestedRootName = suggestedRootName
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
            parentClassName: parentClassName,
            allOptional: allOptional,
            camelCaseProperties: camelCaseProperties,
            includePublicAccess: includePublicAccess,
            includeFileHeader: includeFileHeader,
            swiftIncludeSendable: swiftIncludeSendable,
            swiftMutableVar: swiftMutableVar,
            swiftUseClass: swiftUseClass,
            goOmitEmpty: goOmitEmpty,
            goUsePointersForOptional: goUsePointers,
            reuseNestedTypes: reuseNestedTypes,
            splitByType: splitByType
        )
    }

    private var generatedOutput: GeneratedModelOutput? {
        JSONModelGenerator.generate(fromJSONText: editableJSON, options: currentOptions)
    }

    private var isMultipleFileExport: Bool {
        splitByType || selectedLanguage == .objectiveC
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            headerBar
            languagePickerStrip
            configurationToolbar

            // 主内容区：可自由拖拽分隔线的源 JSON 编辑区 + 单栏/双栏（OC .h/.m）语法高亮代码预览区
            Group {
                if showJSONEditorPane {
                    HSplitView {
                        sourceJSONEditorPane
                            .frame(minWidth: 280, idealWidth: 360, maxWidth: 520, maxHeight: .infinity)
                        outputPreviewArea
                            .frame(minWidth: 560, maxWidth: .infinity, maxHeight: .infinity)
                    }
                } else {
                    outputPreviewArea
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            footerBar
        }
        .padding(22)
        .frame(minWidth: 980, idealWidth: 1260, maxWidth: 1560, minHeight: 660, idealHeight: 840, maxHeight: 1080)
    }

    // MARK: - 顶部标题与主操作栏

    private var headerBar: some View {
        HStack(spacing: 12) {
            QuietGlyphBadge(icon: "curlybraces.square.fill", tint: .orange, size: 40)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 9) {
                    Text("多语言 JSON 模型生成器")
                        .font(AppFont.display(17, weight: .bold))
                    if let output = generatedOutput {
                        StatusPill(text: "\(output.entityCount) 个模型 · \(output.propertyCount) 字段", tint: .green)
                    } else {
                        StatusPill(text: "JSON 格式无效", tint: .red)
                    }
                }
                Text("\(ModelTargetLanguage.allCases.count) 种主流开发语言 · \(ModelTargetLanguage.totalFrameworkCount) 种框架与协议 · 协议化构建器，自动合并数组全量字段并记忆偏好")
                    .font(AppFont.secondary)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 12)

            Button {
                showJSONEditorPane.toggle()
            } label: {
                Label(showJSONEditorPane ? "隐藏源 JSON" : "编辑源 JSON", systemImage: "sidebar.left")
                    .font(AppFont.bodyMedium)
            }
            .buttonStyle(.bordered)
            .tint(showJSONEditorPane ? .accentColor : nil)
            .controlSize(.regular)
            .fixedSize()

            Button {
                exportGeneratedFiles()
            } label: {
                Label(isMultipleFileExport ? "导出到目录…" : "导出文件…", systemImage: "square.and.arrow.down")
                    .font(AppFont.bodyMedium)
            }
            .buttonStyle(.bordered)
            .controlSize(.regular)
            .fixedSize()
            .disabled(generatedOutput == nil)

            Button {
                copyAllGeneratedCode()
            } label: {
                Label("复制全部代码", systemImage: "doc.on.doc")
                    .font(AppFont.bodySemibold)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7.5)
            }
            .buttonStyle(TactilePrimaryButtonStyle())
            .fixedSize()
            .disabled(generatedOutput == nil)
        }
    }

    // MARK: - 分组多语言快捷矩阵（17 种语言全部一屏直达，无需横向滚动寻找）

    private var languagePickerStrip: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(ModelLanguageGroup.allCases) { group in
                HStack(alignment: .center, spacing: 10) {
                    Text(group.title)
                        .font(AppFont.ui(11.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 72, alignment: .leading)

                    AppFlowLayout(horizontalSpacing: 7, verticalSpacing: 6) {
                        ForEach(group.languages) { lang in
                            let active = selectedLanguage == lang
                            Button {
                                storedLanguageRaw = lang.rawValue
                                storedFrameworkRaw = lang.defaultFramework.rawValue
                                selectedFileIndex = 0
                            } label: {
                                Text(lang.displayName)
                                    .font(active ? AppFont.ui(12.5, weight: .semibold) : AppFont.ui(12.5, weight: .medium))
                                    .foregroundStyle(active ? .white : .primary)
                                    .padding(.horizontal, 11.5)
                                    .padding(.vertical, 6)
                                    .background(
                                        active ? Color.accentColor : Color.primary.opacity(0.055),
                                        in: RoundedRectangle(cornerRadius: AppRadius.control, style: .continuous)
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: AppRadius.control, style: .continuous)
                                            .strokeBorder(active ? Color.white.opacity(0.24) : AppBorder.innerWell(for: colorScheme), lineWidth: AppStroke.hairline)
                                    )
                            }
                            .buttonStyle(.plain)
                            .fixedSize()
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color.primary.opacity(0.025), in: RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous)
                .strokeBorder(AppBorder.innerWell(for: colorScheme), lineWidth: AppStroke.hairline)
        )
    }

    // MARK: - 规则与类结构配置栏

    private var configurationToolbar: some View {
        VStack(alignment: .leading, spacing: 11) {
            AppFlowLayout(horizontalSpacing: 14, verticalSpacing: 8) {
                HStack(spacing: 7) {
                    Text("框架")
                        .font(AppFont.bodyMedium)
                        .foregroundStyle(.secondary)
                    Picker("", selection: Binding(
                        get: { selectedFramework },
                        set: { storedFrameworkRaw = $0.rawValue }
                    )) {
                        ForEach(selectedLanguage.availableFrameworks) { fw in
                            Text(fw.rawValue).tag(fw)
                        }
                    }
                    .labelsHidden()
                    .controlSize(.regular)
                    .frame(width: 210)
                }

                HStack(spacing: 7) {
                    Text("根类名")
                        .font(AppFont.bodyMedium)
                        .foregroundStyle(.secondary)
                    TextField("APIResponse", text: $rootName)
                        .textFieldStyle(.roundedBorder)
                        .font(AppFont.code(13))
                        .controlSize(.regular)
                        .frame(width: 176)
                }

                HStack(spacing: 7) {
                    Text("类前缀")
                        .font(AppFont.bodyMedium)
                        .foregroundStyle(.secondary)
                    TextField("如 CF / App", text: $classPrefix)
                        .textFieldStyle(.roundedBorder)
                        .font(AppFont.code(13))
                        .controlSize(.regular)
                        .frame(width: 118)
                }

                if selectedLanguage.supportsParentClass {
                    HStack(spacing: 7) {
                        Text("父类")
                            .font(AppFont.bodyMedium)
                            .foregroundStyle(.secondary)
                        TextField(
                            selectedLanguage == .objectiveC
                                ? (selectedFramework == .objcJSONModel ? "默认 JSONModel" : "默认 NSObject")
                                : "可选基类",
                            text: $parentClassName
                        )
                        .textFieldStyle(.roundedBorder)
                        .font(AppFont.code(13))
                        .controlSize(.regular)
                        .frame(width: 152)
                    }
                }

                Spacer(minLength: 0)
            }

            AppFlowLayout(horizontalSpacing: 14, verticalSpacing: 8) {
                Toggle("复用相同结构", isOn: $reuseNestedTypes)
                Toggle("按类型拆分文件", isOn: $splitByType)
                Toggle("全部属性可选", isOn: $allOptional)
                if selectedLanguage != .jsonSchema {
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
                } else if selectedLanguage == .objectiveC {
                    Toggle("并排预览 .h / .m", isOn: $ocDualPaneMode)
                }

                Toggle("自动换行", isOn: $wrapLines)
            }
            .toggleStyle(.checkbox)
            .controlSize(.regular)
            .font(AppFont.secondary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous)
                .strokeBorder(AppBorder.innerWell(for: colorScheme), lineWidth: AppStroke.hairline)
        )
    }

    // MARK: - 左侧可编辑源 JSON 面板（可选展开）

    private var sourceJSONEditorPane: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("源 JSON（实时编辑同步）")
                    .font(AppFont.bodyMedium)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("格式化") {
                    if let data = editableJSON.data(using: .utf8),
                       let obj = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]),
                       let pretty = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]),
                       let str = String(data: pretty, encoding: .utf8) {
                        editableJSON = str
                    } else {
                        onCopyToast("当前 JSON 语法存在错误，无法格式化")
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
                Button("粘贴") {
                    if let str = NSPasteboard.general.string(forType: .string), !str.isEmpty {
                        editableJSON = str
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
            }

            TextEditor(text: $editableJSON)
                .font(AppFont.code(clampedFontSize - 0.5))
                .scrollContentBackground(.hidden)
                .padding(8)
                .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous)
                        .strokeBorder(
                            generatedOutput == nil ? Color.red.opacity(0.55) : AppBorder.innerWell(for: colorScheme),
                            lineWidth: AppStroke.hairline
                        )
                )
        }
        .padding(.trailing, 6)
    }

    // MARK: - 右侧代码输出区（单文件全宽 / Objective-C .h + .m 可调双栏）

    @ViewBuilder
    private var outputPreviewArea: some View {
        if let output = generatedOutput, !output.files.isEmpty {
            if selectedLanguage == .objectiveC && output.files.count == 2 && ocDualPaneMode {
                HSplitView {
                    codeFilePane(file: output.files[0], idSuffix: "dual-0")
                        .frame(minWidth: 360, maxWidth: .infinity, maxHeight: .infinity)
                        .padding(.trailing, 5)
                    codeFilePane(file: output.files[1], idSuffix: "dual-1")
                        .frame(minWidth: 360, maxWidth: .infinity, maxHeight: .infinity)
                        .padding(.leading, 5)
                }
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    if output.files.count > 1 {
                        Picker("", selection: $selectedFileIndex) {
                            ForEach(Array(output.files.enumerated()), id: \.offset) { idx, file in
                                Text(file.label).tag(idx)
                            }
                        }
                        .pickerStyle(.menu)
                        .labelsHidden()
                        .frame(maxWidth: 400, alignment: .leading)
                    }
                    let safeIndex = min(selectedFileIndex, output.files.count - 1)
                    codeFilePane(file: output.files[safeIndex], idSuffix: "single-\(safeIndex)")
                }
            }
        } else {
            VStack(spacing: 12) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 32))
                    .foregroundStyle(.orange)
                Text("无法解析当前 JSON 内容")
                    .font(AppFont.sectionTitle)
                Text("请确保源 JSON 为合法的对象 `{ ... }` 或数组 `[ ... ]`，可点击右上角「编辑源 JSON」排查或粘贴新数据。")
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

    private func codeFilePane(file: GeneratedModelFile, idSuffix: String) -> some View {
        let lineCount = file.content.utf8.reduce(1) { $1 == 0x0A ? $0 + 1 : $0 }
        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "doc.text")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                Text(file.label)
                    .font(AppFont.code(12.5, weight: .semibold))
                    .lineLimit(1)
                Text("· \(lineCount) 行")
                    .font(AppFont.captionRegular)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("复制此文件") {
                    ClipboardHelper.copy(file.content)
                    onCopyToast("已复制 \(file.fileName)")
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color.primary.opacity(0.035))

            AppDivider()

            SelectableCodeTextView(
                contentID: "model-\(selectedLanguage.rawValue)-\(selectedFramework.rawValue)-\(idSuffix)-\(file.fileName)",
                text: file.content,
                isJSON: selectedLanguage == .jsonSchema,
                isHex: false,
                isSourceCode: selectedLanguage != .jsonSchema,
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
            Text("选中任意代码支持 ⌘C 自由复制 · 可拖动窗口边缘或双栏分隔线自由缩放")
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

            Button("完成") { onClose() }
                .buttonStyle(.bordered)
                .controlSize(.regular)
                .keyboardShortcut(.cancelAction)
        }
    }

    // MARK: - 复制与文件导出动作

    private func copyAllGeneratedCode() {
        guard let output = generatedOutput, !output.files.isEmpty else { return }
        if output.files.count == 1 {
            ClipboardHelper.copy(output.files[0].content)
            onCopyToast("已复制 \(selectedLanguage.displayName) 模型代码（\(output.files[0].fileName)）")
        } else {
            let merged = output.files.map { "// MARK: - \($0.fileName)\n\n\($0.content)" }.joined(separator: "\n\n")
            ClipboardHelper.copy(merged)
            onCopyToast("已复制全部 \(output.files.count) 个文件代码（\(output.files.map(\.fileName).joined(separator: " + "))）")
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
                    onCopyToast("已导出模型文件：\(url.lastPathComponent)")
                } catch {
                    onCopyToast("导出失败：\(error.localizedDescription)")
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
                    onCopyToast("已导出 \(output.files.count) 个文件至 \(directory.lastPathComponent)")
                } catch let nsError as NSError where nsError.domain == NSCocoaErrorDomain && nsError.code == NSFileWriteFileExistsError {
                    onCopyToast("导出失败：目标目录已存在 Models 文件夹，请更换目录或先清理旧文件")
                } catch {
                    onCopyToast("导出失败：\(error.localizedDescription)")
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
