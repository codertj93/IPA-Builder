import Foundation
import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import Observation

/// 线程安全有界 LRU 图像缓存：
/// 避免在 macOS 内存压力较高（如同时运行 Xcode + 模拟器）时被 NSCache 激进全量清空导致每帧反复重绘卡顿，
/// 同时严格控制条目上限，杜绝内存无界增长。
nonisolated private final class BoundedImageCache: @unchecked Sendable {
    private let lock = NSLock()
    private let countLimit: Int
    private var storage: [String: NSImage] = [:]
    private var order: [String] = []

    init(countLimit: Int) {
        self.countLimit = max(1, countLimit)
    }

    func object(forKey key: String) -> NSImage? {
        lock.lock()
        defer { lock.unlock() }
        guard let img = storage[key] else { return nil }
        if let idx = order.firstIndex(of: key) {
            order.remove(at: idx)
            order.append(key)
        }
        return img
    }

    func setObject(_ obj: NSImage, forKey key: String) {
        lock.lock()
        defer { lock.unlock() }
        if storage[key] != nil, let idx = order.firstIndex(of: key) {
            order.remove(at: idx)
        }
        storage[key] = obj
        order.append(key)
        while order.count > countLimit {
            let evicted = order.removeFirst()
            storage.removeValue(forKey: evicted)
        }
    }

    func removeObject(forKey key: String) {
        lock.lock()
        defer { lock.unlock() }
        storage.removeValue(forKey: key)
        if let idx = order.firstIndex(of: key) {
            order.remove(at: idx)
        }
    }
}

/// 统一内存媒体缓存服务：
/// 1. 缓存已解码的 iOS App 图标，杜绝 SwiftUI 每次重绘都在主线程同步读盘解码 PNG；
/// 2. 复用单个共享 CIContext + 有界 LRU 缓存生成的二维码与壁纸图片，杜绝内存压力下缓存抖动掉帧。
nonisolated final class MediaCacheService: @unchecked Sendable {
    static let shared = MediaCacheService()

    private let iconCache = BoundedImageCache(countLimit: 260)
    private let qrCache = BoundedImageCache(countLimit: 64)
    private let backdropCache = BoundedImageCache(countLimit: 16)
    private let bundledAssetCache = BoundedImageCache(countLimit: 24)
    private let screenshotCache = BoundedImageCache(countLimit: 24)
    private let dominantColorLock = NSLock()
    private var dominantColorCache: [String: (r: Double, g: Double, b: Double)] = [:]
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])
    private let qrLock = NSLock()

    private init() {}

    /// 读取并缓存本地 App Icon（带路径键，极速命中内存）
    func appIcon(atPath path: String) -> NSImage? {
        guard !path.isEmpty else { return nil }
        if let cached = iconCache.object(forKey: path) {
            return cached
        }
        guard let image = NSImage(contentsOfFile: path) else { return nil }
        iconCache.setObject(image, forKey: path)
        return image
    }

    func invalidateAppIcon(atPath path: String) {
        iconCache.removeObject(forKey: path)
        dominantColorLock.lock()
        dominantColorCache.removeValue(forKey: path)
        dominantColorLock.unlock()
    }

    /// 缓存 IPA 体检解析出的内存 PNG 图标，避免 UDID 搜索输入或界面刷新时在主线程反复解码 Data
    func ipaExtractedIcon(data: Data, cacheKey: String) -> NSImage? {
        let key = "ipa-icon:\(cacheKey):\(data.count)"
        if let cached = iconCache.object(forKey: key) {
            return cached
        }
        guard let image = NSImage(data: data) else { return nil }
        iconCache.setObject(image, forKey: key)
        return image
    }

    /// 读取或写入从真机官方 `devicectl device info appIcon` 获取的真实应用图标（0 联网、LRU 内存缓存）
    func cachedDeviceAppOfficialIcon(forBundleID bundleID: String) -> NSImage? {
        guard !bundleID.isEmpty else { return nil }
        return iconCache.object(forKey: "dev-official-icon:\(bundleID)")
    }

    func storeDeviceAppOfficialIcon(_ image: NSImage, forBundleID bundleID: String) {
        guard !bundleID.isEmpty else { return }
        iconCache.setObject(image, forKey: "dev-official-icon:\(bundleID)")
    }

    /// 生成并缓存真机第三方应用的 34×34@2x 彩色首字徽章图标（100% 离线零隐私外泄，滚动期直接 GPU 贴图 0 重绘）
    func deviceAppMonogramIcon(
        name: String,
        bundleID: String,
        isCurrentProject: Bool,
        isDeveloperApp: Bool
    ) -> NSImage {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let firstChar = trimmedName.first.map { String($0).uppercased() } ?? "A"
        let roleKey = isCurrentProject ? "cur" : (isDeveloperApp ? "dev" : "usr")
        let cacheKey = "monogram:\(roleKey):\(bundleID):\(firstChar)"
        if let cached = iconCache.object(forKey: cacheKey) {
            return cached
        }

        // 确定性 FNV-1a 哈希映射到 8 组苹果感高质感渐变色盘
        var hash: UInt64 = 14695981039346656037
        for b in bundleID.utf8 {
            hash ^= UInt64(b)
            hash &*= 1099511628211
        }
        let palettes: [(NSColor, NSColor)] = [
            (NSColor(srgbRed: 0.24, green: 0.54, blue: 0.98, alpha: 1), NSColor(srgbRed: 0.14, green: 0.36, blue: 0.86, alpha: 1)), // Ocean Blue
            (NSColor(srgbRed: 0.16, green: 0.74, blue: 0.56, alpha: 1), NSColor(srgbRed: 0.08, green: 0.54, blue: 0.42, alpha: 1)), // Emerald
            (NSColor(srgbRed: 0.58, green: 0.40, blue: 0.98, alpha: 1), NSColor(srgbRed: 0.40, green: 0.24, blue: 0.84, alpha: 1)), // Indigo Purple
            (NSColor(srgbRed: 0.96, green: 0.56, blue: 0.22, alpha: 1), NSColor(srgbRed: 0.84, green: 0.36, blue: 0.14, alpha: 1)), // Amber Orange
            (NSColor(srgbRed: 0.94, green: 0.34, blue: 0.48, alpha: 1), NSColor(srgbRed: 0.76, green: 0.18, blue: 0.34, alpha: 1)), // Crimson Rose
            (NSColor(srgbRed: 0.14, green: 0.68, blue: 0.82, alpha: 1), NSColor(srgbRed: 0.08, green: 0.48, blue: 0.68, alpha: 1)), // Teal Cyan
            (NSColor(srgbRed: 0.36, green: 0.48, blue: 0.96, alpha: 1), NSColor(srgbRed: 0.24, green: 0.30, blue: 0.80, alpha: 1)), // Cobalt
            (NSColor(srgbRed: 0.86, green: 0.44, blue: 0.78, alpha: 1), NSColor(srgbRed: 0.66, green: 0.26, blue: 0.62, alpha: 1))  // Orchid
        ]
        let pair: (NSColor, NSColor)
        if isCurrentProject {
            pair = palettes[1]
        } else if isDeveloperApp {
            pair = palettes[0]
        } else {
            pair = palettes[Int(hash % UInt64(palettes.count))]
        }

        let px = 68 // 34pt @2x Retina
        let size = NSSize(width: 34, height: 34)
        let image = NSImage(size: size)
        if let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: px,
            pixelsHigh: px,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) {
            rep.size = size
            if let ctx = NSGraphicsContext(bitmapImageRep: rep) {
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = ctx
                let rect = NSRect(origin: .zero, size: size)
                let path = NSBezierPath(roundedRect: rect, xRadius: 8.5, yRadius: 8.5)
                path.addClip()
                if let gradient = NSGradient(starting: pair.0, ending: pair.1) {
                    gradient.draw(in: rect, angle: -55)
                }
                // 柔和顶光边缘
                NSColor.white.withAlphaComponent(0.22).setStroke()
                let border = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 8.0, yRadius: 8.0)
                border.lineWidth = 0.8
                border.stroke()

                // 居中首字
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.systemFont(ofSize: 16, weight: .bold),
                    .foregroundColor: NSColor.white
                ]
                let attrStr = NSAttributedString(string: firstChar, attributes: attrs)
                let strSize = attrStr.size()
                let drawPoint = NSPoint(
                    x: (size.width - strSize.width) / 2.0,
                    y: (size.height - strSize.height) / 2.0 + 0.5
                )
                attrStr.draw(at: drawPoint)
                NSGraphicsContext.restoreGraphicsState()
            }
            image.addRepresentation(rep)
        }

        iconCache.setObject(image, forKey: cacheKey)
        return image
    }

    /// 加载并缓存内置于 Assets.xcassets 的原创高精壁纸与 3D 工作室插画（同时兼容主 App 与 XCTest 宿主）
    func bundledStudioImage(named name: String) -> NSImage? {
        guard !name.isEmpty else { return nil }
        if let cached = bundledAssetCache.object(forKey: name) {
            return cached
        }
        let found: NSImage? = NSImage(named: NSImage.Name(name))
            ?? Bundle.main.image(forResource: NSImage.Name(name))
            ?? Bundle(for: MediaCacheService.self).image(forResource: NSImage.Name(name))
        if let found {
            bundledAssetCache.setObject(found, forKey: name)
        }
        return found
    }

    /// 获取已按目标边长预降采样的工作室壁纸缩略图（360px 仅 ~280KB，杜绝设置页 5 张 2K 大图同步缩放拖垮 GPU）
    func bundledStudioThumbnail(named name: String, maxDimension: CGFloat = 360) -> NSImage? {
        guard !name.isEmpty else { return nil }
        let thumbKey = "thumb:\(Int(maxDimension)):\(name)"
        if let cached = bundledAssetCache.object(forKey: thumbKey) {
            return cached
        }
        guard let raw = bundledStudioImage(named: name) else { return nil }
        let origSize = raw.size
        guard origSize.width > 0, origSize.height > 0 else { return raw }
        let longest = max(origSize.width, origSize.height)
        guard longest > maxDimension else {
            bundledAssetCache.setObject(raw, forKey: thumbKey)
            return raw
        }
        let scale = maxDimension / longest
        let targetW = max(1, Int(floor(origSize.width * scale)))
        let targetH = max(1, Int(floor(origSize.height * scale)))
        let targetSize = NSSize(width: targetW, height: targetH)
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: targetW,
            pixelsHigh: targetH,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ), let ctx = NSGraphicsContext(bitmapImageRep: rep) else {
            return raw
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ctx
        ctx.imageInterpolation = .medium
        raw.draw(in: NSRect(origin: .zero, size: targetSize), from: NSRect(origin: .zero, size: origSize), operation: .copy, fraction: 1.0)
        NSGraphicsContext.restoreGraphicsState()
        let resized = NSImage(size: targetSize)
        resized.addRepresentation(rep)
        bundledAssetCache.setObject(resized, forKey: thumbKey)
        return resized
    }

    /// 从 iOS App 图标中高速采样最具表现力的品牌主色（8×8 降采样 + 饱和度加权 + 内存缓存，供工程概览环境光晕使用）
    func dominantAccentRGB(forIconPath path: String?) -> (r: Double, g: Double, b: Double)? {
        guard let path, !path.isEmpty else { return nil }
        dominantColorLock.lock()
        if let cached = dominantColorCache[path] {
            dominantColorLock.unlock()
            return cached
        }
        dominantColorLock.unlock()

        guard let image = appIcon(atPath: path),
              let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return nil
        }

        let sampleSize = 8
        var pixels = [UInt8](repeating: 0, count: sampleSize * sampleSize * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &pixels,
            width: sampleSize,
            height: sampleSize,
            bitsPerComponent: 8,
            bytesPerRow: sampleSize * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        ctx.interpolationQuality = .medium
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: sampleSize, height: sampleSize))

        var sumR = 0.0, sumG = 0.0, sumB = 0.0, totalWeight = 0.0
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let a = Double(pixels[i + 3]) / 255.0
            guard a > 0.25 else { continue }
            let r = Double(pixels[i]) / 255.0 / a
            let g = Double(pixels[i + 1]) / 255.0 / a
            let b = Double(pixels[i + 2]) / 255.0 / a
            let maxC = max(r, max(g, b))
            let minC = min(r, min(g, b))
            let sat = maxC > 0.001 ? (maxC - minC) / maxC : 0.0
            let lum = 0.2126 * r + 0.7152 * g + 0.0722 * b
            // 优先采样饱和度适中且不过黑/过白的像素，避免白底图标抽出死灰
            let weight = a * (0.15 + sat * sat * 3.0) * (lum > 0.08 && lum < 0.94 ? 1.0 : 0.15)
            sumR += min(1.0, max(0.0, r)) * weight
            sumG += min(1.0, max(0.0, g)) * weight
            sumB += min(1.0, max(0.0, b)) * weight
            totalWeight += weight
        }

        guard totalWeight > 0.01 else { return nil }
        let rgb = (r: sumR / totalWeight, g: sumG / totalWeight, b: sumB / totalWeight)
        dominantColorLock.lock()
        dominantColorCache[path] = rgb
        dominantColorLock.unlock()
        return rgb
    }

    /// 缓存高精原创背景图或用户自定义壁纸（自动按最长边 <= 1920px 降采样，确保 120fps 零显存抖动）
    func customBackdropImage(atPath path: String, maxDimension: CGFloat = 1920) -> NSImage? {
        guard !path.isEmpty else { return nil }
        let key = "custom:\(path)"
        if let cached = backdropCache.object(forKey: key) {
            return cached
        }
        guard let raw = NSImage(contentsOfFile: path) else { return nil }
        let origSize = raw.size
        guard origSize.width > 0 && origSize.height > 0 else { return nil }

        let finalImage: NSImage
        let longest = max(origSize.width, origSize.height)
        if longest > maxDimension {
            let scale = maxDimension / longest
            let targetW = max(1, Int(floor(origSize.width * scale)))
            let targetH = max(1, Int(floor(origSize.height * scale)))
            let targetSize = NSSize(width: targetW, height: targetH)
            if let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: targetW,
                pixelsHigh: targetH,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            ), let ctx = NSGraphicsContext(bitmapImageRep: rep) {
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = ctx
                ctx.imageInterpolation = .high
                raw.draw(in: NSRect(origin: .zero, size: targetSize), from: NSRect(origin: .zero, size: origSize), operation: .copy, fraction: 1.0)
                NSGraphicsContext.restoreGraphicsState()
                let resized = NSImage(size: targetSize)
                resized.addRepresentation(rep)
                finalImage = resized
            } else {
                finalImage = raw
            }
        } else {
            finalImage = raw
        }
        backdropCache.setObject(finalImage, forKey: key)
        return finalImage
    }

    func cachedProceduralBackdrop(key: String, generator: () -> NSImage?) -> NSImage? {
        let cacheKey = "proc:\(key)"
        if let cached = backdropCache.object(forKey: cacheKey) {
            return cached
        }
        guard let img = generator() else { return nil }
        backdropCache.setObject(img, forKey: cacheKey)
        return img
    }

    func invalidateCustomBackdrop(atPath path: String) {
        backdropCache.removeObject(forKey: "custom:\(path)")
    }

    /// 缓存真机截屏原图（用于预览大图与灯箱 1:1 像素放大，避免 SwiftUI body 重绘时主线程反复解码数 MB PNG）
    func deviceScreenshotImage(atPath path: String) -> NSImage? {
        guard !path.isEmpty else { return nil }
        let key = "shot:full:\(path)"
        if let cached = screenshotCache.object(forKey: key) {
            return cached
        }
        guard let img = NSImage(contentsOfFile: path) else { return nil }
        screenshotCache.setObject(img, forKey: key)
        return img
    }

    /// 预降采样真机截屏缩略图（用于底部画廊胶片条，彻底杜绝 12 张 1206×2622 大图挤爆主线程与显存）
    func deviceScreenshotThumbnail(atPath path: String, maxDimension: CGFloat = 260) -> NSImage? {
        guard !path.isEmpty else { return nil }
        let key = "shot:thumb:\(Int(maxDimension)):\(path)"
        if let cached = screenshotCache.object(forKey: key) {
            return cached
        }
        guard let raw = deviceScreenshotImage(atPath: path) else { return nil }
        let origSize = raw.size
        guard origSize.width > 0, origSize.height > 0 else { return raw }
        let longest = max(origSize.width, origSize.height)
        guard longest > maxDimension else {
            screenshotCache.setObject(raw, forKey: key)
            return raw
        }
        let scale = maxDimension / longest
        let targetW = max(1, Int(floor(origSize.width * scale)))
        let targetH = max(1, Int(floor(origSize.height * scale)))
        let targetSize = NSSize(width: targetW, height: targetH)
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: targetW,
            pixelsHigh: targetH,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ), let ctx = NSGraphicsContext(bitmapImageRep: rep) else {
            return raw
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ctx
        ctx.imageInterpolation = .medium
        raw.draw(in: NSRect(origin: .zero, size: targetSize), from: NSRect(origin: .zero, size: origSize), operation: .copy, fraction: 1.0)
        NSGraphicsContext.restoreGraphicsState()
        let resized = NSImage(size: targetSize)
        resized.addRepresentation(rep)
        screenshotCache.setObject(resized, forKey: key)
        return resized
    }

    func invalidateDeviceScreenshot(atPath path: String) {
        screenshotCache.removeObject(forKey: "shot:full:\(path)")
        screenshotCache.removeObject(forKey: "shot:thumb:260:\(path)")
    }

    /// 生成并缓存高清二维码图像（共享 CIContext + 有界 LRU 缓存，60/120fps 零卡顿）
    func qrCodeImage(for content: String) -> NSImage? {
        guard !content.isEmpty else { return nil }
        if let cached = qrCache.object(forKey: content) {
            return cached
        }

        qrLock.lock()
        defer { qrLock.unlock() }

        if let cached = qrCache.object(forKey: content) {
            return cached
        }

        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(content.utf8)
        filter.correctionLevel = "M"
        guard let outputImage = filter.outputImage else { return nil }
        let scaled = outputImage.transformed(by: CGAffineTransform(scaleX: 10, y: 10))
        guard let cgImage = ciContext.createCGImage(scaled, from: scaled.extent) else { return nil }
        let image = NSImage(cgImage: cgImage, size: NSSize(width: scaled.extent.width, height: scaled.extent.height))
        qrCache.setObject(image, forKey: content)
        return image
    }
}

/// 异步磁盘文件存在性缓存：
/// 彻底剥离 BuildHistoryView / BuildWorkbenchView / IPAInspectorView 在 SwiftUI body 渲染期同步调用 FileManager.fileExists 的卡顿隐患。
@Observable
final class FileAvailabilityCache {
    private(set) var statuses: [String: Bool] = [:]
    @ObservationIgnored private var activeProbes: [String: UUID] = [:]

    /// 读取缓存中的文件存在状态；若尚未探测则在后台轻量探测并异步回填，绝不阻塞主线程渲染
    func exists(atPath path: String?) -> Bool {
        guard let path, !path.isEmpty else { return false }
        if let cached = statuses[path] {
            return cached
        }
        scheduleProbe(paths: [path])
        return false
    }

    /// 批量预热一组文件路径（如载入构建历史、打开历史页或完成清理后调用）
    func prime(paths: [String]) {
        let unique = Array(Set(paths.filter { !$0.isEmpty }))
        guard !unique.isEmpty else { return }
        scheduleProbe(paths: unique, forceRefresh: true)
    }

    /// 已知状态即时写入（例如刚成功归档 IPA/dSYM 或刚删除文件时，免等待即刻同步 UI）
    func setKnown(_ exists: Bool, forPath path: String?) {
        guard let path, !path.isEmpty else { return }
        activeProbes[path] = nil
        if statuses[path] != exists { statuses[path] = exists }
    }

    func invalidate(paths: [String]) {
        for p in paths where !p.isEmpty {
            activeProbes[p] = nil
            statuses.removeValue(forKey: p)
        }
    }

    func invalidateAll() {
        activeProbes.removeAll()
        statuses.removeAll()
    }

    private func scheduleProbe(paths: [String], forceRefresh: Bool = false) {
        let targets = paths.filter { activeProbes[$0] == nil && (forceRefresh || statuses[$0] == nil) }
        guard !targets.isEmpty else { return }
        let ticket = UUID()
        for path in targets { activeProbes[path] = ticket }

        Task { [weak self] in
            let results = await Task.detached(priority: .utility) { () -> [String: Bool] in
                let fm = FileManager.default
                var map: [String: Bool] = [:]
                map.reserveCapacity(targets.count)
                for p in targets {
                    map[p] = fm.fileExists(atPath: p)
                }
                return map
            }.value

            guard let self else { return }
            // 已知状态或缓存失效优先于旧磁盘查询，一批文件只发布一次变化。
            var changes: [String: Bool] = [:]
            for (path, exists) in results where self.activeProbes[path] == ticket {
                self.activeProbes[path] = nil
                if self.statuses[path] != exists { changes[path] = exists }
            }
            if !changes.isEmpty { self.statuses.merge(changes) { _, new in new } }
        }
    }
}
