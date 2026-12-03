import Foundation
import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import Observation

/// 统一内存媒体缓存服务：
/// 1. 缓存已解码的 iOS App 图标，杜绝 SwiftUI 每次重绘都在主线程同步读盘解码 PNG；
/// 2. 复用单个共享 CIContext + NSCache 缓存生成的二维码图片，杜绝每次重绘重建 GPU Context 导致掉帧。
nonisolated final class MediaCacheService: @unchecked Sendable {
    static let shared = MediaCacheService()

    private let iconCache = NSCache<NSString, NSImage>()
    private let qrCache = NSCache<NSString, NSImage>()
    private let backdropCache = NSCache<NSString, NSImage>()
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])
    private let qrLock = NSLock()

    private init() {
        iconCache.countLimit = 80
        qrCache.countLimit = 64
        backdropCache.countLimit = 12
    }

    /// 读取并缓存本地 App Icon（带路径键，极速命中内存）
    func appIcon(atPath path: String) -> NSImage? {
        guard !path.isEmpty else { return nil }
        let key = path as NSString
        if let cached = iconCache.object(forKey: key) {
            return cached
        }
        guard let image = NSImage(contentsOfFile: path) else { return nil }
        iconCache.setObject(image, forKey: key)
        return image
    }

    func invalidateAppIcon(atPath path: String) {
        iconCache.removeObject(forKey: path as NSString)
    }

    /// 缓存高精原创背景图或用户自定义壁纸（自动按最长边 <= 1920px 降采样，确保 120fps 零显存抖动）
    func customBackdropImage(atPath path: String, maxDimension: CGFloat = 1920) -> NSImage? {
        guard !path.isEmpty else { return nil }
        let key = "custom:\(path)" as NSString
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
        let cacheKey = "proc:\(key)" as NSString
        if let cached = backdropCache.object(forKey: cacheKey) {
            return cached
        }
        guard let img = generator() else { return nil }
        backdropCache.setObject(img, forKey: cacheKey)
        return img
    }

    func invalidateCustomBackdrop(atPath path: String) {
        backdropCache.removeObject(forKey: "custom:\(path)" as NSString)
    }

    /// 生成并缓存高清二维码图像（共享 CIContext + NSCache，60/120fps 零卡顿）
    func qrCodeImage(for content: String) -> NSImage? {
        guard !content.isEmpty else { return nil }
        let key = content as NSString
        if let cached = qrCache.object(forKey: key) {
            return cached
        }

        qrLock.lock()
        defer { qrLock.unlock() }

        if let cached = qrCache.object(forKey: key) {
            return cached
        }

        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(content.utf8)
        filter.correctionLevel = "M"
        guard let outputImage = filter.outputImage else { return nil }
        let scaled = outputImage.transformed(by: CGAffineTransform(scaleX: 10, y: 10))
        guard let cgImage = ciContext.createCGImage(scaled, from: scaled.extent) else { return nil }
        let image = NSImage(cgImage: cgImage, size: NSSize(width: scaled.extent.width, height: scaled.extent.height))
        qrCache.setObject(image, forKey: key)
        return image
    }
}

/// 异步磁盘文件存在性缓存：
/// 彻底剥离 BuildHistoryView / BuildWorkbenchView / IPAInspectorView 在 SwiftUI body 渲染期同步调用 FileManager.fileExists 的卡顿隐患。
@Observable
final class FileAvailabilityCache {
    private(set) var statuses: [String: Bool] = [:]
    @ObservationIgnored private var inFlightPaths: Set<String> = []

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
        statuses[path] = exists
    }

    func invalidate(paths: [String]) {
        for p in paths where !p.isEmpty {
            statuses.removeValue(forKey: p)
        }
    }

    func invalidateAll() {
        statuses.removeAll()
    }

    private func scheduleProbe(paths: [String], forceRefresh: Bool = false) {
        let targets: [String]
        if forceRefresh {
            targets = paths
        } else {
            targets = paths.filter { statuses[$0] == nil && !inFlightPaths.contains($0) }
        }
        guard !targets.isEmpty else { return }
        for path in targets {
            inFlightPaths.insert(path)
        }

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
            for (path, exists) in results {
                self.inFlightPaths.remove(path)
                if self.statuses[path] != exists {
                    self.statuses[path] = exists
                }
            }
        }
    }
}
