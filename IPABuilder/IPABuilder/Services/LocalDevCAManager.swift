import Foundation
import Security

/// 本地开发者联调根证书与纯 Swift 内存动态域名证书管理器
/// 严格合规声明：仅在本机用户目录生成唯一私有开发 CA，遵循 iOS 系统设置显式信任机制，
/// 绝不硬编码共享私钥，绝不进行二进制注入或绕过 SSL Pinning；
/// 叶子证书全部基于纯 Swift ASN.1 DER + Security.framework 在内存签发（零 openssl 子进程、零临时文件、零 Keychain 污染）。
actor LocalDevCAManager {
    enum CAError: LocalizedError {
        case invalidHost(String)
        case openSSLFailed(String)
        case identityImportFailed(OSStatus)
        case rootCAUnavailable
        case rootValidationFailed(String)

        var errorDescription: String? {
            switch self {
            case .invalidHost(let h): return "无效的证书域名：\(h)"
            case .openSSLFailed(let msg): return "本机证书签发失败：\(msg)"
            case .identityImportFailed(let status): return "载入本地证书身份失败（OSStatus \(status)）"
            case .rootCAUnavailable: return "尚未生成本机联调根证书"
            case .rootValidationFailed(let msg): return msg
            }
        }
    }

    private let baseDirectory: URL
    private let inMemoryOnly: Bool
    private var cachedIdentities: [String: SecIdentity] = [:]
    private var identityLRUOrder: [String] = []
    private var inFlightIdentities: [String: Task<SecIdentity, Error>] = [:]
    private var inFlightRootCA: Task<(certDERData: Data, certPath: String), Error>?
    private var cachedRootMaterial: ValidatedRootCAMaterial?
    private var cachedLeafSecKey: SecKey?
    private var cachedLeafPublicKey: SecKey?
    private var inFlightLeafKey: Task<(secKey: SecKey, publicKey: SecKey), Error>?
    private var injectedRootMaterial: ValidatedRootCAMaterial?
    private var injectedLeafKey: (secKey: SecKey, publicKey: SecKey)?
    private var caGeneration: UInt64 = 0
    private let maxCachedHosts = 256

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

    /// 供离线验签单测与 Release 微基准注入匹配的测试根私钥/根证书与共享叶子私钥（严格经由完整校验，绝不落盘）。
    func injectTestMaterial(
        rootPrivateKeyPEM: String,
        rootCertDER: Data,
        leafPrivateKey: SecKey? = nil,
        now: Date = Date()
    ) throws {
        let rootPriv = try ASN1X509CertificateBuilder.loadRSAPrivateKey(fromPEM: rootPrivateKeyPEM)
        let validatedRoot = try ASN1X509CertificateBuilder.validateRootCAMaterial(
            rootPrivateKey: rootPriv,
            rootCertDER: rootCertDER,
            now: now
        )
        let leafPriv = try leafPrivateKey ?? ASN1X509CertificateBuilder.generateInMemoryRSAPrivateKey(bits: 2048)
        guard let leafPub = SecKeyCopyPublicKey(leafPriv) else {
            throw CAError.identityImportFailed(errSecInvalidKeyRef)
        }
        caGeneration &+= 1
        for (_, task) in inFlightIdentities { task.cancel() }
        inFlightIdentities.removeAll()
        cachedIdentities.removeAll()
        identityLRUOrder.removeAll()
        injectedRootMaterial = validatedRoot
        cachedRootMaterial = validatedRoot
        injectedLeafKey = (leafPriv, leafPub)
        cachedLeafSecKey = leafPriv
        cachedLeafPublicKey = leafPub
    }

    /// 严格清洗主机名：仅允许合法 RFC 1123 DNS 标签、合法 IPv4 或合法 IPv6 字面量，
    /// 绝不接受通配符、非法标签或注入字符，绝不泛化兄弟域通配符。
    nonisolated static func sanitizedHostForCert(_ raw: String) -> String? {
        guard !raw.unicodeScalars.contains(where: { $0.value == 0 }) else { return nil }
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if trimmed.hasPrefix("[") && trimmed.hasSuffix("]") && trimmed.count > 2 {
            trimmed = String(trimmed.dropFirst().dropLast())
        }
        guard !trimmed.isEmpty, trimmed.count <= 253 else { return nil }
        if ASN1X509CertificateBuilder.parseIPv4Bytes(trimmed) != nil {
            return trimmed
        }
        if ASN1X509CertificateBuilder.parseIPv6Bytes(trimmed) != nil {
            return trimmed
        }
        if ASN1X509CertificateBuilder.isValidStrictDNSHost(trimmed) {
            return trimmed
        }
        return nil
    }

    nonisolated static func isIPv4Address(_ host: String) -> Bool {
        ASN1X509CertificateBuilder.parseIPv4Bytes(host) != nil
    }

    /// 确保本机唯一联调根证书已生成，并发调用自动复用同一签发任务，返回供 iPhone Safari 下载的 DER 数据与路径。
    func ensureRootCA() async throws -> (certDERData: Data, certPath: String) {
        if let injected = injectedRootMaterial {
            return (injected.rootCertDER, "")
        }
        if inMemoryOnly {
            throw CAError.rootCAUnavailable
        }
        let fm = FileManager.default
        let hasKey = fm.fileExists(atPath: rootKeyURL.path)
        let hasPEM = fm.fileExists(atPath: rootCertPEMURL.path)
        let hasDER = fm.fileExists(atPath: rootCertDERURL.path)
        if hasKey && hasDER,
           let der = try? Data(contentsOf: rootCertDERURL),
           !der.isEmpty {
            return (der, rootCertDERURL.path)
        }
        // 严禁在已有部分或损坏根证书文件时静默换根，防止破坏手机已信任的根证书锚点
        if hasKey || hasPEM || hasDER {
            throw CAError.rootValidationFailed("检测到本机联调根证书文件不完整或不可读（不会自动换根，请检查权限或手动重置根证书）")
        }
        let gen = caGeneration
        if let pending = inFlightRootCA {
            let result = try await pending.value
            guard caGeneration == gen else { throw CancellationError() }
            return result
        }
        let task = Task<(certDERData: Data, certPath: String), Error> {
            try await self.generateRootCAOnDisk()
        }
        inFlightRootCA = task
        defer {
            if caGeneration == gen {
                inFlightRootCA = nil
            }
        }
        let result = try await task.value
        guard caGeneration == gen else { throw CancellationError() }
        return result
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
        try Task.checkCancellation()
        let genKey = await ShellRunner.inspect(
            executable: "/usr/bin/openssl",
            arguments: ["genrsa", "-out", rootKeyURL.path, "2048"],
            timeout: .seconds(15)
        )
        try Task.checkCancellation()
        guard genKey.succeeded else {
            throw CAError.openSSLFailed("无法生成根私钥（退出码 \(genKey.exitCode)）")
        }
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: rootKeyURL.path)

        // 2. 签发 10 年期 X.509 v3 Root CA 证书（含 basicConstraints=critical,CA:TRUE 与 SKI 符合 iOS 13+ 要求）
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
        try Task.checkCancellation()
        guard genCert.succeeded else {
            throw CAError.openSSLFailed("无法签发本地根证书")
        }

        // 3. 导出 DER 格式供 iPhone Safari 一键下载安装描述文件
        let toDER = await ShellRunner.inspect(
            executable: "/usr/bin/openssl",
            arguments: ["x509", "-in", rootCertPEMURL.path, "-outform", "DER", "-out", rootCertDERURL.path],
            timeout: .seconds(10)
        )
        try Task.checkCancellation()
        guard toDER.succeeded,
              let derData = try? Data(contentsOf: rootCertDERURL),
              !derData.isEmpty else {
            throw CAError.openSSLFailed("无法导出 iPhone 证书文件")
        }

        return (derData, rootCertDERURL.path)
    }

    /// 重新生成本机联调根证书（清空旧密钥、取消在途签发任务并推进代际号防止旧代结果回写或返回给新连接）
    func resetRootCA() async throws -> (certDERData: Data, certPath: String) {
        caGeneration &+= 1
        let gen = caGeneration
        for (_, task) in inFlightIdentities { task.cancel() }
        inFlightIdentities.removeAll()
        let oldLeafTask = inFlightLeafKey
        oldLeafTask?.cancel()
        inFlightLeafKey = nil
        let oldRootTask = inFlightRootCA
        oldRootTask?.cancel()
        inFlightRootCA = nil
        cachedIdentities.removeAll()
        identityLRUOrder.removeAll()
        cachedRootMaterial = nil
        injectedRootMaterial = nil
        injectedLeafKey = nil
        cachedLeafSecKey = nil
        cachedLeafPublicKey = nil
        // 等待旧在途磁盘写任务收敛后再删除旧文件并重建，避免并发写穿破坏根私钥与根证书配对
        _ = try? await oldRootTask?.value
        _ = try? await oldLeafTask?.value
        guard caGeneration == gen else { throw CancellationError() }
        let fm = FileManager.default
        for url in [rootKeyURL, rootCertPEMURL, rootCertDERURL, sharedLeafKeyURL] {
            if fm.fileExists(atPath: url.path) {
                try? fm.removeItem(at: url)
            }
        }
        return try await ensureRootCA()
    }

    /// 为指定域名纯内存签发 365 天 X.509 v3 SAN 叶子证书并组装为 SecIdentity（0 子进程、0 临时文件、256 域 LRU + 并发去重 + 代次防串）
    func identity(forHost rawHost: String) async throws -> SecIdentity {
        guard let host = Self.sanitizedHostForCert(rawHost) else {
            throw CAError.invalidHost(rawHost)
        }
        let gen = caGeneration
        if let existing = cachedIdentities[host] {
            touchLRU(host)
            return existing
        }
        if let existingTask = inFlightIdentities[host] {
            let result = try await existingTask.value
            guard caGeneration == gen else {
                throw CancellationError()
            }
            return result
        }
        let task = Task<SecIdentity, Error> {
            try await self.issueLeafIdentityInMemory(forSanitizedHost: host)
        }
        inFlightIdentities[host] = task
        defer {
            if caGeneration == gen {
                inFlightIdentities.removeValue(forKey: host)
            }
        }
        let identity = try await task.value
        guard caGeneration == gen else {
            // 重置 CA 后严禁将旧代签发结果返回给新连接或写回缓存
            throw CancellationError()
        }
        storeInLRU(host: host, identity: identity)
        return identity
    }

    /// 供离线单测直接获取当前签发出的叶子证书 DER（用于 `SecTrust` / `openssl x509` 交叉核验），同样零子进程。
    func issueLeafCertificateDERForVerification(forHost rawHost: String, now: Date = Date()) async throws -> Data {
        guard let host = Self.sanitizedHostForCert(rawHost) else {
            throw CAError.invalidHost(rawHost)
        }
        let root = try await ensureValidatedRootMaterial(now: now)
        let leaf = try await ensureSharedLeafKey()
        return try ASN1X509CertificateBuilder.issueLeafCertificateDER(
            forSanitizedHost: host,
            leafPublicKey: leaf.publicKey,
            root: root,
            now: now
        )
    }

    /// 加载并严格校验本机根私钥与根证书（显式区分 PKCS#1 / PKCS#8，校验 RSA ≥ 2048、公私钥匹配与有效期；失败严禁静默换根）。
    private func ensureValidatedRootMaterial(now: Date = Date()) async throws -> ValidatedRootCAMaterial {
        if let injected = injectedRootMaterial {
            if now > injected.notAfter { throw CAError.rootValidationFailed(ASN1X509Error.rootCertificateExpired.localizedDescription) }
            if now < injected.notBefore { throw CAError.rootValidationFailed(ASN1X509Error.rootCertificateNotYetValid.localizedDescription) }
            return injected
        }
        if let cached = cachedRootMaterial {
            if now <= cached.notAfter && now >= cached.notBefore {
                return cached
            }
            cachedRootMaterial = nil
        }

        let gen = caGeneration
        let (rootDER, _) = try await ensureRootCA()
        guard caGeneration == gen else { throw CancellationError() }
        guard let pemString = try? String(contentsOf: rootKeyURL, encoding: .utf8), !pemString.isEmpty else {
            throw CAError.rootValidationFailed("无法读取本机根私钥文件（不会自动换根，请检查权限或手动重置根证书）")
        }
        do {
            let rootPrivKey = try ASN1X509CertificateBuilder.loadRSAPrivateKey(fromPEM: pemString)
            let material = try ASN1X509CertificateBuilder.validateRootCAMaterial(
                rootPrivateKey: rootPrivKey,
                rootCertDER: rootDER,
                now: now
            )
            guard caGeneration == gen else { throw CancellationError() }
            cachedRootMaterial = material
            return material
        } catch {
            throw CAError.rootValidationFailed(error.localizedDescription)
        }
    }

    /// 确保共享 2048-bit 叶子私钥已就绪并载入纯内存 SecKey（纯 Swift PEM 解析 / SecKeyCreateRandomKey，零 openssl 子进程、零 Keychain 污染）。
    private func ensureSharedLeafKey() async throws -> (secKey: SecKey, publicKey: SecKey) {
        if let injected = injectedLeafKey {
            return injected
        }
        if let secKey = cachedLeafSecKey, let pubKey = cachedLeafPublicKey {
            return (secKey, pubKey)
        }
        let gen = caGeneration
        if let pending = inFlightLeafKey {
            let loaded = try await pending.value
            guard caGeneration == gen else { throw CancellationError() }
            return loaded
        }
        let task = Task<(secKey: SecKey, publicKey: SecKey), Error> {
            try self.loadOrCreateSharedLeafKeyInMemory()
        }
        inFlightLeafKey = task
        defer {
            if caGeneration == gen {
                inFlightLeafKey = nil
            }
        }
        let loaded = try await task.value
        guard caGeneration == gen else { throw CancellationError() }
        cachedLeafSecKey = loaded.secKey
        cachedLeafPublicKey = loaded.publicKey
        return loaded
    }

    private func loadOrCreateSharedLeafKeyInMemory() throws -> (secKey: SecKey, publicKey: SecKey) {
        if inMemoryOnly {
            let secKey = try ASN1X509CertificateBuilder.generateInMemoryRSAPrivateKey(bits: 2048)
            guard let pubKey = SecKeyCopyPublicKey(secKey) else {
                throw CAError.identityImportFailed(errSecInvalidKeyRef)
            }
            return (secKey, pubKey)
        }

        let fm = FileManager.default
        try fm.createDirectory(at: baseDirectory, withIntermediateDirectories: true)

        if fm.fileExists(atPath: sharedLeafKeyURL.path),
           let pem = try? String(contentsOf: sharedLeafKeyURL, encoding: .utf8),
           let existingKey = try? ASN1X509CertificateBuilder.loadRSAPrivateKey(fromPEM: pem),
           let existingPub = SecKeyCopyPublicKey(existingKey) {
            return (existingKey, existingPub)
        }

        let newKey = try ASN1X509CertificateBuilder.generateInMemoryRSAPrivateKey(bits: 2048)
        guard let newPub = SecKeyCopyPublicKey(newKey) else {
            throw CAError.identityImportFailed(errSecInvalidKeyRef)
        }
        let pem = try ASN1X509CertificateBuilder.encodeRSAPrivateKeyToPKCS1PEM(newKey)
        try pem.write(to: sharedLeafKeyURL, atomically: true, encoding: .utf8)
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: sharedLeafKeyURL.path)
        return (newKey, newPub)
    }

    private func issueLeafIdentityInMemory(forSanitizedHost host: String) async throws -> SecIdentity {
        let root = try await ensureValidatedRootMaterial()
        let leafKey = try await ensureSharedLeafKey()
        let certData = try ASN1X509CertificateBuilder.issueLeafCertificateDER(
            forSanitizedHost: host,
            leafPublicKey: leafKey.publicKey,
            root: root
        )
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
