import Foundation
import Security

/// 本地开发者联调根证书与动态域名证书管理器
/// 严格合规声明：仅在本机用户目录生成唯一私有开发 CA，使用 macOS 自带 /usr/bin/openssl（零 Homebrew / Python 依赖），
/// 遵循 iOS 系统设置显式信任机制，绝不硬编码共享私钥，绝不进行二进制注入或绕过 SSL Pinning。
actor LocalDevCAManager {
    enum CAError: LocalizedError {
        case invalidHost(String)
        case openSSLFailed(String)
        case identityImportFailed(OSStatus)
        case rootCAUnavailable

        var errorDescription: String? {
            switch self {
            case .invalidHost(let h): return "无效的证书域名：\(h)"
            case .openSSLFailed(let msg): return "本机证书签发失败：\(msg)"
            case .identityImportFailed(let status): return "载入本地证书身份失败（OSStatus \(status)）"
            case .rootCAUnavailable: return "尚未生成本机联调根证书"
            }
        }
    }

    private let baseDirectory: URL
    private let inMemoryOnly: Bool
    private var cachedIdentities: [String: SecIdentity] = [:]
    private var identityLRUOrder: [String] = []
    private var inFlightIdentities: [String: Task<SecIdentity, Error>] = [:]
    private var inFlightRootCA: Task<(certDERData: Data, certPath: String), Error>?
    private var cachedLeafSecKey: SecKey?
    private var inFlightLeafKey: Task<(url: URL, secKey: SecKey), Error>?
    private var caGeneration: UInt64 = 0
    private let maxCachedHosts = 64

    init(baseDirectory: URL? = nil, inMemoryOnly: Bool = false) {
        self.inMemoryOnly = inMemoryOnly
        if let baseDirectory {
            self.baseDirectory = baseDirectory
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
            self.baseDirectory = appSupport.appendingPathComponent("IPABuilder/DevCA", isDirectory: true)
        }
    }

    var rootKeyURL: URL { baseDirectory.appendingPathComponent("rootCA.key") }
    var rootCertPEMURL: URL { baseDirectory.appendingPathComponent("rootCA.crt") }
    var rootCertDERURL: URL { baseDirectory.appendingPathComponent("rootCA.cer") }
    var sharedLeafKeyURL: URL { baseDirectory.appendingPathComponent("leafShared.key") }

    /// 严格清洗主机名，仅允许字母、数字、点、横线与 IPv6 字符，防止 OpenSSL 配置注入
    static func sanitizedHostForCert(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty, trimmed.count <= 253 else { return nil }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789.-:")
        guard trimmed.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return nil }
        guard !trimmed.hasPrefix("-"), !trimmed.hasPrefix("."), !trimmed.contains("..") else { return nil }
        return trimmed
    }

    static func isIPv4Address(_ host: String) -> Bool {
        let parts = host.split(separator: ".")
        guard parts.count == 4 else { return false }
        return parts.allSatisfy { part in
            guard let num = Int(part), (0...255).contains(num) else { return false }
            return String(num) == String(part)
        }
    }

    /// 确保本机唯一联调根证书已生成，并发调用自动复用同一签发任务，返回供 iPhone Safari 下载的 DER 数据与路径
    func ensureRootCA() async throws -> (certDERData: Data, certPath: String) {
        if inMemoryOnly {
            throw CAError.rootCAUnavailable
        }
        let fm = FileManager.default
        if fm.fileExists(atPath: rootKeyURL.path),
           fm.fileExists(atPath: rootCertPEMURL.path),
           fm.fileExists(atPath: rootCertDERURL.path),
           let der = try? Data(contentsOf: rootCertDERURL),
           !der.isEmpty {
            return (der, rootCertDERURL.path)
        }
        if let pending = inFlightRootCA {
            return try await pending.value
        }
        let task = Task<(certDERData: Data, certPath: String), Error> {
            try await self.generateRootCAOnDisk()
        }
        inFlightRootCA = task
        defer { inFlightRootCA = nil }
        return try await task.value
    }

    private func generateRootCAOnDisk() async throws -> (certDERData: Data, certPath: String) {
        let fm = FileManager.default

        try fm.createDirectory(at: baseDirectory, withIntermediateDirectories: true)

        let asciiAllowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
        let hostTag = (Host.current().localizedName ?? "Mac")
            .components(separatedBy: asciiAllowed.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: "-")
        let cnName = "IPA Builder Dev CA (\(hostTag.isEmpty ? "Local" : String(hostTag.prefix(24))))"

        // 1. 生成 2048-bit RSA 私钥（0600 仅当前用户可读）
        let genKey = await ShellRunner.inspect(
            executable: "/usr/bin/openssl",
            arguments: ["genrsa", "-out", rootKeyURL.path, "2048"],
            timeout: .seconds(15)
        )
        guard genKey.succeeded else {
            throw CAError.openSSLFailed("无法生成根私钥（退出码 \(genKey.exitCode)）")
        }
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: rootKeyURL.path)

        // 2. 签发 10 年期 X.509 v3 Root CA 证书（含 basicConstraints=critical,CA:TRUE 符合 iOS 13+ 要求）
        let extConfigPath = baseDirectory.appendingPathComponent("root_ext.cnf")
        let rootConf = """
        [req]
        distinguished_name = dn
        x509_extensions = v3_ca
        prompt = no

        [dn]
        CN = \(cnName)
        O = IPA Builder Local Dev

        [v3_ca]
        subjectKeyIdentifier = hash
        authorityKeyIdentifier = keyid:always,issuer
        basicConstraints = critical,CA:true
        keyUsage = critical,digitalSignature,cRLSign,keyCertSign
        """
        try rootConf.write(to: extConfigPath, atomically: true, encoding: .utf8)
        defer { try? fm.removeItem(at: extConfigPath) }

        let genCert = await ShellRunner.inspect(
            executable: "/usr/bin/openssl",
            arguments: [
                "req", "-x509", "-new", "-nodes",
                "-key", rootKeyURL.path,
                "-sha256", "-days", "3650",
                "-config", extConfigPath.path,
                "-out", rootCertPEMURL.path
            ],
            timeout: .seconds(15)
        )
        guard genCert.succeeded else {
            throw CAError.openSSLFailed("无法签发本地根证书")
        }

        // 3. 导出 DER 格式供 iPhone Safari 一键下载安装描述文件
        let toDER = await ShellRunner.inspect(
            executable: "/usr/bin/openssl",
            arguments: ["x509", "-in", rootCertPEMURL.path, "-outform", "DER", "-out", rootCertDERURL.path],
            timeout: .seconds(10)
        )
        guard toDER.succeeded,
              let derData = try? Data(contentsOf: rootCertDERURL),
              !derData.isEmpty else {
            throw CAError.openSSLFailed("无法导出 iPhone 证书文件")
        }

        return (derData, rootCertDERURL.path)
    }

    /// 重新生成本机联调根证书（清空旧密钥、取消在途签发任务并推进代际号防止旧缓存回写）
    func resetRootCA() async throws -> (certDERData: Data, certPath: String) {
        caGeneration &+= 1
        for (_, task) in inFlightIdentities { task.cancel() }
        inFlightIdentities.removeAll()
        inFlightLeafKey?.cancel()
        inFlightLeafKey = nil
        inFlightRootCA?.cancel()
        inFlightRootCA = nil
        cachedIdentities.removeAll()
        identityLRUOrder.removeAll()
        cachedLeafSecKey = nil
        let fm = FileManager.default
        for url in [rootKeyURL, rootCertPEMURL, rootCertDERURL, sharedLeafKeyURL] {
            if fm.fileExists(atPath: url.path) {
                try? fm.removeItem(at: url)
            }
        }
        return try await ensureRootCA()
    }

    /// 为指定域名动态签发 365 天 SAN 叶子证书并导入为内存 SecIdentity（并发去重 + LRU 缓存）
    func identity(forHost rawHost: String) async throws -> SecIdentity {
        guard let host = Self.sanitizedHostForCert(rawHost) else {
            throw CAError.invalidHost(rawHost)
        }
        if let existing = cachedIdentities[host] {
            touchLRU(host)
            return existing
        }
        if let existingTask = inFlightIdentities[host] {
            return try await existingTask.value
        }
        let gen = caGeneration
        let task = Task<SecIdentity, Error> {
            try await self.issueLeafIdentity(forSanitizedHost: host)
        }
        inFlightIdentities[host] = task
        defer {
            if caGeneration == gen {
                inFlightIdentities.removeValue(forKey: host)
            }
        }
        let identity = try await task.value
        if caGeneration == gen {
            storeInLRU(host: host, identity: identity)
        }
        return identity
    }

    /// 确保共享 2048-bit 叶子私钥已生成并载入纯内存 SecKey（绝不写入 macOS 登录钥匙串，彻底杜绝系统密码授权弹窗！）
    private func ensureSharedLeafKey() async throws -> (url: URL, secKey: SecKey) {
        let fm = FileManager.default
        if let cached = cachedLeafSecKey, fm.fileExists(atPath: sharedLeafKeyURL.path) {
            return (sharedLeafKeyURL, cached)
        }
        if let pending = inFlightLeafKey {
            return try await pending.value
        }
        let task = Task<(url: URL, secKey: SecKey), Error> {
            try await self.loadOrCreateSharedLeafKey()
        }
        inFlightLeafKey = task
        defer { inFlightLeafKey = nil }
        let loaded = try await task.value
        cachedLeafSecKey = loaded.secKey
        return loaded
    }

    private func loadOrCreateSharedLeafKey() async throws -> (url: URL, secKey: SecKey) {
        let fm = FileManager.default
        try fm.createDirectory(at: baseDirectory, withIntermediateDirectories: true)

        if !fm.fileExists(atPath: sharedLeafKeyURL.path) {
            let genKey = await ShellRunner.inspect(
                executable: "/usr/bin/openssl",
                arguments: ["genrsa", "-out", sharedLeafKeyURL.path, "2048"],
                timeout: .seconds(15)
            )
            guard genKey.succeeded else {
                throw CAError.openSSLFailed("无法生成叶子证书私钥")
            }
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: sharedLeafKeyURL.path)
        }

        // 将本地 PEM 私钥转为标准 PKCS#1 DER 并以纯内存 SecKeyCreateWithData 载入（零 Keychain 触碰）
        let tempDER = fm.temporaryDirectory.appendingPathComponent("ipabuilder-leafkey-\(UUID().uuidString).der")
        defer { try? fm.removeItem(at: tempDER) }

        let derRes = await ShellRunner.inspect(
            executable: "/usr/bin/openssl",
            arguments: ["rsa", "-in", sharedLeafKeyURL.path, "-outform", "DER", "-out", tempDER.path],
            timeout: .seconds(10)
        )
        guard derRes.succeeded, let keyDER = try? Data(contentsOf: tempDER), !keyDER.isEmpty else {
            throw CAError.openSSLFailed("无法读取本地叶子私钥")
        }

        let keyAttrs: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeyClass as String: kSecAttrKeyClassPrivate,
            kSecAttrKeySizeInBits as String: 2048
        ]
        var cfErr: Unmanaged<CFError>?
        guard let secKey = SecKeyCreateWithData(keyDER as CFData, keyAttrs as CFDictionary, &cfErr) else {
            throw CAError.identityImportFailed(errSecInvalidKeyRef)
        }
        return (sharedLeafKeyURL, secKey)
    }

    private func issueLeafIdentity(forSanitizedHost host: String) async throws -> SecIdentity {
        _ = try await ensureRootCA()
        let leafKey = try await ensureSharedLeafKey()

        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("ipabuilder-leaf-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        let leafCSR = tempDir.appendingPathComponent("leaf.csr")
        let leafCertDER = tempDir.appendingPathComponent("leaf.der")
        let leafExt = tempDir.appendingPathComponent("leaf.ext")

        let isIPAddress = Self.isIPv4Address(host) || host.contains(":")
        let sanLine = isIPAddress ? "IP:\(host)" : "DNS:\(host)"
        let extBody = """
        authorityKeyIdentifier=keyid,issuer
        basicConstraints=CA:FALSE
        keyUsage=digitalSignature,keyEncipherment
        extendedKeyUsage=serverAuth
        subjectAltName=\(sanLine)
        """
        try extBody.write(to: leafExt, atomically: true, encoding: .utf8)

        let reqRes = await ShellRunner.inspect(
            executable: "/usr/bin/openssl",
            arguments: [
                "req", "-new",
                "-key", leafKey.url.path,
                "-subj", "/CN=\(host)/O=IPA Builder Local Dev",
                "-out", leafCSR.path
            ],
            timeout: .seconds(12)
        )
        guard reqRes.succeeded else {
            throw CAError.openSSLFailed("无法生成域名 CSR")
        }

        // 使用无状态严格正数 63-bit 随机序列号并直接输出 DER，配合 SecIdentityCreate 纯内存组装：
        // 1. 彻底消除 macOS SecPKCS12Import 向「登录」钥匙串写入 "Imported Private Key" 引发的反复授权密码弹窗；
        // 2. 零钥匙串污染、省去 pkcs12 打包子进程，签发耗时更低。
        let randomSerial = String(format: "0x%016llx", UInt64.random(in: 1...UInt64(Int64.max)))
        let signRes = await ShellRunner.inspect(
            executable: "/usr/bin/openssl",
            arguments: [
                "x509", "-req",
                "-in", leafCSR.path,
                "-CA", rootCertPEMURL.path,
                "-CAkey", rootKeyURL.path,
                "-set_serial", randomSerial,
                "-outform", "DER",
                "-out", leafCertDER.path,
                "-days", "365",
                "-sha256",
                "-extfile", leafExt.path
            ],
            timeout: .seconds(12)
        )
        guard signRes.succeeded,
              let certData = try? Data(contentsOf: leafCertDER),
              !certData.isEmpty else {
            throw CAError.openSSLFailed("无法签发域名证书（\(host)）")
        }

        guard let secCert = SecCertificateCreateWithData(nil, certData as CFData) else {
            throw CAError.identityImportFailed(errSecInvalidData)
        }
        guard let identity = SecIdentityCreate(nil, secCert, leafKey.secKey) else {
            throw CAError.identityImportFailed(errSecItemNotFound)
        }
        return identity
    }

    private func touchLRU(_ host: String) {
        identityLRUOrder.removeAll { $0 == host }
        identityLRUOrder.append(host)
    }

    private func storeInLRU(host: String, identity: SecIdentity) {
        cachedIdentities[host] = identity
        touchLRU(host)
        while identityLRUOrder.count > maxCachedHosts {
            let evicted = identityLRUOrder.removeFirst()
            cachedIdentities.removeValue(forKey: evicted)
        }
    }
}
