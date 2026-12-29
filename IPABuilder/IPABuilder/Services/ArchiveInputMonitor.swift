import Foundation
import Darwin

/// 直接保留内核 vnode 事件至归档退出，捕获改后还原和目录替换。有限描述符不能作为完整覆盖证明。
nonisolated final class ArchiveInputMonitor {
    private let queue: Int32
    private var descriptors = [Int32]()
    private(set) var complete = false
    private var observedChange = false
    var count: Int { descriptors.count }

    init(root: String, limit: Int = 1024) {
        queue = kqueue()
        guard queue >= 0 else { return }
        _ = fcntl(queue, F_SETFD, FD_CLOEXEC)
        let available = min(limit, max(0, Int(getdtablesize()) / 3))
        do {
            try observe(URL(fileURLWithPath: root), limit: available)
            complete = true
        } catch { complete = false }
    }

    deinit {
        if queue >= 0 { close(queue) }
        for fd in descriptors { close(fd) }
    }

    private func observe(_ url: URL, limit: Int) throws {
        guard descriptors.count < limit, !Task.isCancelled else { throw RepositoryIssue("监测范围不完整") }
        let fd = open(url.path, O_EVTONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw RepositoryIssue("输入不可监测") }
        descriptors.append(fd)
        var event = kevent64_s()
        event.ident = UInt64(fd)
        event.filter = Int16(EVFILT_VNODE)
        event.flags = UInt16(EV_ADD | EV_ENABLE)
        event.fflags = UInt32(NOTE_DELETE | NOTE_WRITE | NOTE_EXTEND | NOTE_ATTRIB | NOTE_LINK | NOTE_RENAME | NOTE_REVOKE)
        guard kevent64(queue, &event, 1, nil, 0, 0, nil) == 0 else { throw RepositoryIssue("无法注册输入监测") }
        let type = try url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey])
        if type.isDirectory == true {
            for child in try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil) where child.lastPathComponent != ".git" {
                try observe(child, limit: limit)
            }
        } else if type.isRegularFile != true { throw RepositoryIssue("特殊文件无法核验") }
    }

    /// 无事件仅表明受监测的文件未触发变化，外部依赖仍需独立证据。
    func changed() -> Bool {
        var event = kevent64_s()
        var timeout = timespec()
        guard queue >= 0 else { return false }
        let result = kevent64(queue, nil, 0, &event, 1, 0, &timeout)
        if result < 0 { complete = false }
        observedChange = observedChange || result > 0
        return observedChange
    }
}
