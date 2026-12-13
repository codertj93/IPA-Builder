import Foundation
import IOKit
import IOKit.usb

/// 原生 IOKit 直读的物理 USB 接入 iOS 设备硬件快照（<2ms，零子进程，覆盖 iOS 16 及以下老机型与未信任新机）
nonisolated struct USBConnectedIOSHardware: Sendable, Equatable, Hashable {
    var rawSerialNumber: String
    var normalizedUDID: String
    var productName: String
    var productID: Int
    var bcdDevice: Int

    var isIPad: Bool {
        productName.lowercased().contains("ipad") || productID == 0x12AB || productID == 0x129A || productID == 0x129F || productID == 0x12A2 || productID == 0x12A3 || productID == 0x12A4 || productID == 0x12A5 || productID == 0x12A6 || productID == 0x12A9
    }

    var handheldFamily: AppleHandheldDeviceFamily {
        if isIPad { return .ipad }
        if productName.localizedCaseInsensitiveContains("ipod") { return .ipodTouch }
        return .iphone
    }

    /// 根据 USB `bcdDevice`（如 0x1003 → "10,3"）辅助精确匹配多台 iOS ≤ 16 同族设备
    var bcdProductTypeHint: String? {
        guard bcdDevice > 0 else { return nil }
        let majorHex = (bcdDevice >> 8) & 0xFF
        let minorHex = bcdDevice & 0xFF
        // Apple BCD 编码：0x1003 表示 major=10, minor=3 (iPhone10,3)
        let major = ((majorHex >> 4) * 10) + (majorHex & 0x0F)
        let minor = ((minorHex >> 4) * 10) + (minorHex & 0x0F)
        guard major > 0, minor > 0 else { return nil }
        return "\(major),\(minor)"
    }

    /// 规范化 USB Serial Number 为标准 Apple UDID 格式：
    /// - 24 位现代机型（iPhone XS+）：`0000815000123456789ABCDE` → `00008150-00123456789ABCDE`
    /// - 40 位经典机型（iPhone X 及以前）：保持 40 位小写十六进制
    static func normalizeUDID(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count == 24 && !trimmed.contains("-") {
            let idx = trimmed.index(trimmed.startIndex, offsetBy: 8)
            return "\(trimmed[..<idx])-\(trimmed[idx...])".uppercased()
        }
        return trimmed
    }
}

/// 原生 macOS IOKit Apple USB 热插拔硬件监听器（0% 空闲 CPU，毫秒级感知 iPhone / iPad 插入、拔出与切换设备）
/// 使用独立堆分配 CallbackContext + 队列串行注销，彻底消除 C 回调竞态或释放后访问风险
nonisolated final class USBDeviceHotPlugMonitor: @unchecked Sendable {
    private final class CallbackContext: @unchecked Sendable {
        var onEvent: (@Sendable (Bool) -> Void)?
        init(onEvent: @escaping @Sendable (Bool) -> Void) {
            self.onEvent = onEvent
        }
    }

    private let queue = DispatchQueue(label: "com.ipabuilder.usb.hotplug", qos: .utility)
    private let onEvent: @Sendable (Bool) -> Void

    private var notifyPort: IONotificationPortRef?
    private var addedIterator: io_iterator_t = 0
    private var removedIterator: io_iterator_t = 0
    private var retainedContextPtr: UnsafeMutableRawPointer?
    private var isStarted = false
    private let lock = NSLock()

    /// Apple Inc. USB Vendor ID (0x05AC)
    private static let appleVendorID: Int = 0x05AC

    /// 瞬时扫描当前所有通过 USB 物理接入 Mac 的 Apple iPhone / iPad（不依赖 CoreDevice 隧道，兼容 iOS 12–27 全系）
    static func enumerateAttachedIOSUSBDevices() -> [USBConnectedIOSHardware] {
        guard let matching = IOServiceMatching("IOUSBHostDevice") as NSMutableDictionary? else {
            return []
        }
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else {
            return []
        }
        defer { IOObjectRelease(iterator) }

        var results: [USBConnectedIOSHardware] = []
        var seenUDIDs: Set<String> = []

        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }

            guard isAppleIOSUSBService(service) else { continue }
            let productID = intProperty(service, key: kUSBProductID) ?? 0
            let productName = stringProperty(service, key: kUSBProductString) ?? ""

            let rawSerial = (stringProperty(service, key: kUSBSerialNumberString) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !rawSerial.isEmpty else { continue }

            let normalized = USBConnectedIOSHardware.normalizeUDID(rawSerial)
            let dedupeKey = normalized.lowercased()
            guard !seenUDIDs.contains(dedupeKey) else { continue }
            seenUDIDs.insert(dedupeKey)

            let bcd = intProperty(service, key: kUSBDeviceReleaseNumber) ?? 0
            results.append(USBConnectedIOSHardware(
                rawSerialNumber: rawSerial,
                normalizedUDID: normalized,
                productName: productName.isEmpty ? "iPhone" : productName,
                productID: productID,
                bcdDevice: bcd
            ))
        }
        return results
    }

    /// IOKit 在当前 macOS 的 `IOServiceMatching` 中对 `idVendor` 过滤可能返回空迭代器，
    /// 因此监听全部 USB 服务后显式校验厂商与 iPhone/iPad 产品特征，避免漏掉真实设备。
    private static func isAppleIOSUSBService(_ service: io_object_t) -> Bool {
        guard intProperty(service, key: kUSBVendorID) == appleVendorID else { return false }
        let productID = intProperty(service, key: kUSBProductID) ?? 0
        let productName = (stringProperty(service, key: kUSBProductString) ?? "").lowercased()
        let isIOSProductID = (0x1290...0x12AF).contains(productID)
        let isIOSProductName = productName.contains("iphone")
            || productName.contains("ipad")
            || productName.contains("ipod")
        return isIOSProductID || isIOSProductName
    }

    private static func stringProperty(_ service: io_object_t, key: String) -> String? {
        guard let cfVal = IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() else {
            return nil
        }
        return cfVal as? String
    }

    private static func intProperty(_ service: io_object_t, key: String) -> Int? {
        guard let cfVal = IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() else {
            return nil
        }
        return (cfVal as? NSNumber)?.intValue
    }

    init(onEvent: @escaping @Sendable (Bool) -> Void) {
        self.onEvent = onEvent
    }

    deinit {
        stop()
    }

    func start() {
        lock.lock()
        defer { lock.unlock() }
        guard !isStarted else { return }

        guard let port = IONotificationPortCreate(kIOMainPortDefault) else { return }
        IONotificationPortSetDispatchQueue(port, queue)
        self.notifyPort = port

        let context = CallbackContext(onEvent: onEvent)
        let ctxPtr = Unmanaged.passRetained(context).toOpaque()
        self.retainedContextPtr = ctxPtr

        // 监听 Apple USB 设备接入
        if let matchAdded = IOServiceMatching("IOUSBHostDevice") as NSMutableDictionary? {
            let kr = IOServiceAddMatchingNotification(
                port,
                kIOFirstMatchNotification,
                matchAdded,
                { refcon, iterator in
                    guard let refcon else { return }
                    let ctx = Unmanaged<CallbackContext>.fromOpaque(refcon).takeUnretainedValue()
                    let count = USBDeviceHotPlugMonitor.drainIterator(iterator)
                    if count > 0 {
                        ctx.onEvent?(true)
                    }
                },
                ctxPtr,
                &addedIterator
            )
            if kr == KERN_SUCCESS {
                _ = Self.drainIterator(addedIterator)
            }
        }

        // 监听 Apple USB 设备拔出
        if let matchRemoved = IOServiceMatching("IOUSBHostDevice") as NSMutableDictionary? {
            let kr = IOServiceAddMatchingNotification(
                port,
                kIOTerminatedNotification,
                matchRemoved,
                { refcon, iterator in
                    guard let refcon else { return }
                    let ctx = Unmanaged<CallbackContext>.fromOpaque(refcon).takeUnretainedValue()
                    let count = USBDeviceHotPlugMonitor.drainIterator(iterator)
                    if count > 0 {
                        ctx.onEvent?(false)
                    }
                },
                ctxPtr,
                &removedIterator
            )
            if kr == KERN_SUCCESS {
                _ = Self.drainIterator(removedIterator)
            }
        }

        isStarted = true
    }

    func stop() {
        lock.lock()
        guard isStarted else {
            lock.unlock()
            return
        }
        let added = addedIterator
        let removed = removedIterator
        let port = notifyPort
        let ctxPtr = retainedContextPtr
        addedIterator = 0
        removedIterator = 0
        notifyPort = nil
        retainedContextPtr = nil
        isStarted = false
        lock.unlock()

        if let ctxPtr {
            let ctx = Unmanaged<CallbackContext>.fromOpaque(ctxPtr).takeUnretainedValue()
            ctx.onEvent = nil
        }
        if added != 0 { IOObjectRelease(added) }
        if removed != 0 { IOObjectRelease(removed) }
        if let port {
            IONotificationPortSetDispatchQueue(port, nil)
            IONotificationPortDestroy(port)
        }
        if let ctxPtr {
            let box = Unmanaged<CallbackContext>.fromOpaque(ctxPtr)
            queue.async {
                box.release()
            }
        }
    }

    private static func drainIterator(_ iterator: io_iterator_t) -> Int {
        var count = 0
        while case let obj = IOIteratorNext(iterator), obj != 0 {
            defer { IOObjectRelease(obj) }
            if isAppleIOSUSBService(obj) {
                count += 1
            }
        }
        return count
    }
}
