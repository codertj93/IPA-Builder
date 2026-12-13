import Foundation

/// 真机快捷物理/系统操作。
nonisolated enum DeviceSystemButton: String, Equatable, Sendable {
    case appSwitcher
    case volumeUp
    case volumeDown
}

/// 预览区域的输入事件。坐标从画面左上角起算，取值范围为零到一。
nonisolated enum DeviceInputEvent: Equatable, Sendable {
    case press(CGPoint, CGSize)
    case move(CGPoint)
    case release(CGPoint)
    case scroll(start: CGPoint, end: CGPoint, size: CGSize, duration: Double)
    case text(String)
    case systemButton(DeviceSystemButton)
    case cancel
    case home
}

/// 输入通道负责确认目标设备和会话状态，不能仅凭设备声明的能力接受事件。
@MainActor
protocol DeviceInputChannel: AnyObject {
    func acceptsInput(for identity: String) -> Bool
    func receive(_ event: DeviceInputEvent)
}

/// 在一次手势期间固定目标及画面尺寸，防止窗口缩放或换机造成误触。
@MainActor
final class DeviceInputService {
    enum Phase { case press, move, release }
    private let channel: any DeviceInputChannel
    private var contact: (identity: String, size: CGSize)?

    init(channel: any DeviceInputChannel) {
        self.channel = channel
    }

    /// 只有按下时允许建立新触点，避免忙碌期间开始的拖动在中途变成点击。
    /// - Parameters:
    ///   - phase: 鼠标事件所处阶段。
    ///   - point: 相对实际画面区域的位置。
    ///   - size: 实际画面尺寸，不含边框和黑边。
    ///   - identity: 预览对应的物理设备标识。
    func pointer(_ phase: Phase, at point: CGPoint, size: CGSize, for identity: String) {
        guard !identity.isEmpty, channel.acceptsInput(for: identity),
              point.x.isFinite, point.y.isFinite, size.width.isFinite, size.height.isFinite,
              size.width > 0, size.height > 0 else { cancel(); return }
        let position = CGPoint(x: min(1, max(0, point.x / size.width)),
                               y: min(1, max(0, point.y / size.height)))
        if phase == .press {
            cancel()
            guard (0...size.width).contains(point.x), (0...size.height).contains(point.y) else { return }
            contact = (identity, size)
            channel.receive(.press(position, size))
            return
        }
        guard contact?.identity == identity, contact?.size == size else { cancel(); return }
        if phase == .release {
            contact = nil
            channel.receive(.release(position))
        } else {
            channel.receive(.move(position))
        }
    }

    func home(for identity: String) {
        guard !identity.isEmpty, contact == nil, channel.acceptsInput(for: identity) else { return }
        channel.receive(.home)
    }

    func systemButton(_ button: DeviceSystemButton, for identity: String) {
        guard !identity.isEmpty, contact == nil, channel.acceptsInput(for: identity) else { return }
        channel.receive(.systemButton(button))
    }

    /// 将 Mac 键盘输入的文本转发至真机当前焦点输入框（限制单次长度避免超大负载）。
    func text(_ value: String, for identity: String) {
        guard !identity.isEmpty, !value.isEmpty, value.count <= 512,
              contact == nil, channel.acceptsInput(for: identity) else { return }
        channel.receive(.text(value))
    }

    /// 将 Mac 触控板/滚轮滚动映射为真机画面内的平滑滑动手势。
    func scroll(at point: CGPoint, deltaX: CGFloat, deltaY: CGFloat, size: CGSize, for identity: String) {
        guard !identity.isEmpty, contact == nil, channel.acceptsInput(for: identity),
              point.x.isFinite, point.y.isFinite, deltaX.isFinite, deltaY.isFinite,
              size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else { return }
        let distance = hypot(deltaX, deltaY)
        guard distance >= 12 else { return }
        let clampedStartX = min(0.85, max(0.15, point.x / size.width))
        let clampedStartY = min(0.85, max(0.15, point.y / size.height))
        // 按视口比例限制单次滚动位移在合理范围内，模拟自然手指滑动。
        let normDX = max(-0.55, min(0.55, deltaX / size.width))
        let normDY = max(-0.55, min(0.55, deltaY / size.height))
        let endX = min(0.95, max(0.05, clampedStartX + normDX))
        let endY = min(0.95, max(0.05, clampedStartY + normDY))
        guard hypot((endX - clampedStartX) * size.width, (endY - clampedStartY) * size.height) >= 8 else { return }
        let duration = min(0.32, max(0.14, Double(distance) / 1400.0))
        channel.receive(.scroll(
            start: CGPoint(x: clampedStartX, y: clampedStartY),
            end: CGPoint(x: endX, y: endY),
            size: size,
            duration: duration
        ))
    }

    func cancel() {
        guard contact != nil else { return }
        contact = nil
        channel.receive(.cancel)
    }
}
