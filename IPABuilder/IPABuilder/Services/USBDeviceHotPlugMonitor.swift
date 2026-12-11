import Foundation
import IOKit
import IOKit.usb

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
            matchAdded[kUSBVendorID] = Self.appleVendorID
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
            matchRemoved[kUSBVendorID] = Self.appleVendorID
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
            count += 1
            IOObjectRelease(obj)
        }
        return count
    }
}
