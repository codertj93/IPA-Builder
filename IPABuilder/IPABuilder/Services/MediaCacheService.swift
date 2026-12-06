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
    private let bundledAssetCache = NSCache<NSString, NSImage>()
    private let dominantColorLock = NSLock()
    private var dominantColorCache: [String: (r: Double, g: Double, b: Double)] = [:]
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])
    private let qrLock = NSLock()

    private init() {
        iconCache.countLimit = 80
        qrCache.countLimit = 64
        backdropCache.countLimit = 12
        bundledAssetCache.countLimit = 24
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
        dominantColorLock.lock()
        dominantColorCache.removeValue(forKey: path)
        dominantColorLock.unlock()
    }

    /// 缓存 IPA 体检解析出的内存 PNG 图标，避免 UDID 搜索输入或界面刷新时在主线程反复解码 Data
    func ipaExtractedIcon(data: Data, cacheKey: String) -> NSImage? {
        let key = "ipa-icon:\(cacheKey):\(data.count)" as NSString
        if let cached = iconCache.object(forKey: key) {
            return cached
        }
        guard let image = NSImage(data: data) else { return nil }
        iconCache.setObject(image, forKey: key)
        return image
    }

    /// 加载并缓存内置于 Assets.xcassets 的原创高精壁纸与 3D 工作室插画（同时兼容主 App 与 XCTest 宿主）
    func bundledStudioImage(named name: String) -> NSImage? {
        guard !name.isEmpty else { return nil }
        let key = name as NSString
        if let cached = bundledAssetCache.object(forKey: key) {
            return cached
        }
        let found: NSImage? = NSImage(named: NSImage.Name(name))
            ?? Bundle.main.image(forResource: NSImage.Name(name))
            ?? Bundle(for: MediaCacheService.self).image(forResource: NSImage.Name(name))
        if let found {
            bundledAssetCache.setObject(found, forKey: key)
        }
        return found
    }

    /// 获取已按目标边长预降采样的工作室壁纸缩略图（360px 仅 ~280KB，杜绝设置页 5 张 2K 大图同步缩放拖垮 GPU）
    func bundledStudioThumbnail(named name: String, maxDimension: CGFloat = 360) -> NSImage? {
        guard !name.isEmpty else { return nil }
        let thumbKey = "thumb:\(Int(maxDimension)):\(name)" as NSString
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
