import Foundation
import Security
import CommonCrypto
import Darwin

/// 纯 Swift 内存 ASN.1 DER 编解码与 X.509 v3 叶子证书签发器（零外部依赖、零子进程、零临时文件）。
nonisolated enum ASN1X509Error: LocalizedError, Sendable {
    case invalidPEM(String)
    case unsupportedKeyAlgorithm(String)
    case weakRSAKey(bits: Int)
    case invalidDER(String)
    case keyPairMismatch
    case rootCertificateExpired
    case rootCertificateNotYetValid
    case invalidHost(String)
    case signingFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidPEM(let msg): return "私钥 PEM 格式无效：\(msg)"
        case .unsupportedKeyAlgorithm(let msg): return "不支持的私钥算法：\(msg)"
        case .weakRSAKey(let bits): return "根私钥 RSA 位数不足（\(bits) bit，要求 ≥ 2048 bit）"
        case .invalidDER(let msg): return "证书 DER 结构无效：\(msg)"
        case .keyPairMismatch: return "根证书公钥与根私钥不匹配，已拒绝签发（不会静默换根）"
        case .rootCertificateExpired: return "本机联调根证书已过期，请在设置中手动重置根证书"
        case .rootCertificateNotYetValid: return "本机联调根证书尚未生效，请检查系统时间"
        case .invalidHost(let host): return "无效的主机名或 IP 地址：\(host)"
        case .signingFailed(let msg): return "内存证书签名失败：\(msg)"
        }
    }
}

/// 经过完整算法、长度、公私钥配对及有效期校验的根证书内存材料。
nonisolated final class ValidatedRootCAMaterial: @unchecked Sendable {
    let rootPrivateKey: SecKey
    let rootCertDER: Data
    let subjectTLV: Data
    let subjectKeyIdentifier: Data
    let notBefore: Date
    let notAfter: Date

    init(
        rootPrivateKey: SecKey,
        rootCertDER: Data,
        subjectTLV: Data,
        subjectKeyIdentifier: Data,
        notBefore: Date,
        notAfter: Date
    ) {
        self.rootPrivateKey = rootPrivateKey
        self.rootCertDER = rootCertDER
        self.subjectTLV = subjectTLV
        self.subjectKeyIdentifier = subjectKeyIdentifier
        self.notBefore = notBefore
        self.notAfter = notAfter
    }
}

// MARK: - Minimal Strict ASN.1 DER Reader

nonisolated struct DERNode: Sendable {
    let tag: UInt8
    let rawTLV: Data
    let content: Data
}

nonisolated struct DERReader: Sendable {
    private let bytes: [UInt8]
    private(set) var offset: Int = 0

    init(_ data: Data) {
        self.bytes = Array(data)
    }

    var isAtEnd: Bool { offset >= bytes.count }

    mutating func readNode() throws -> DERNode {
        guard offset < bytes.count else {
            throw ASN1X509Error.invalidDER("数据提前截断")
        }
        let start = offset
        let tag = bytes[offset]
        offset += 1

        guard offset < bytes.count else {
            throw ASN1X509Error.invalidDER("缺少 DER 长度字节")
        }
        let firstLen = bytes[offset]
        offset += 1

        let length: Int
        if firstLen < 0x80 {
            length = Int(firstLen)
        } else if firstLen == 0x80 {
            throw ASN1X509Error.invalidDER("不支持不定长 BER 编码")
        } else {
            let count = Int(firstLen & 0x7F)
            guard count >= 1 && count <= 4 && offset + count <= bytes.count else {
                throw ASN1X509Error.invalidDER("多字节长度越界或非法")
            }
            // DER 最小长度规范：首位不得为 0
            guard bytes[offset] != 0 else {
                throw ASN1X509Error.invalidDER("非最小化 DER 长度编码")
            }
            var value = 0
            for _ in 0..<count {
                value = (value << 8) | Int(bytes[offset])
                offset += 1
            }
            guard value >= 0x80 else {
                throw ASN1X509Error.invalidDER("短长度误用长格式编码")
            }
            length = value
        }

        guard offset + length <= bytes.count else {
            throw ASN1X509Error.invalidDER("节点内容超出缓冲区边界")
        }
        let contentStart = offset
        offset += length
        let rawTLV = Data(bytes[start..<offset])
        let content = Data(bytes[contentStart..<offset])
        return DERNode(tag: tag, rawTLV: rawTLV, content: content)
    }

    mutating func readSequenceChildren() throws -> [DERNode] {
        let seq = try readNode()
        guard seq.tag == 0x30 else {
            throw ASN1X509Error.invalidDER("期望 SEQUENCE (0x30)，实际 0x\(String(seq.tag, radix: 16))")
        }
        var childReader = DERReader(seq.content)
        var children: [DERNode] = []
        while !childReader.isAtEnd {
            children.append(try childReader.readNode())
        }
        return children
    }
}

// MARK: - Minimal Strict ASN.1 DER Writer

nonisolated enum DERWriter {
    static func encodeLength(_ length: Int) -> Data {
        if length < 0x80 {
            return Data([UInt8(length)])
        }
        var temp = length
        var octets: [UInt8] = []
        while temp > 0 {
            octets.insert(UInt8(temp & 0xFF), at: 0)
            temp >>= 8
        }
        var out = Data([UInt8(0x80 | octets.count)])
        out.append(contentsOf: octets)
        return out
    }

    static func tlv(tag: UInt8, content: Data) -> Data {
        var out = Data([tag])
        out.append(encodeLength(content.count))
        out.append(content)
        return out
    }

    static func sequence(_ items: [Data]) -> Data {
        var body = Data()
        for item in items { body.append(item) }
        return tlv(tag: 0x30, content: body)
    }

    static func set(_ items: [Data]) -> Data {
        var body = Data()
        for item in items { body.append(item) }
        return tlv(tag: 0x31, content: body)
    }

    static func explicitTag(_ tagNumber: UInt8, content: Data) -> Data {
        tlv(tag: 0xA0 | tagNumber, content: content)
    }

    static func implicitPrimitiveTag(_ tagNumber: UInt8, content: Data) -> Data {
        tlv(tag: 0x80 | tagNumber, content: content)
    }

    static func integer(positiveBigEndian raw: Data) -> Data {
        var trimmed = Array(raw)
        while trimmed.count > 1 && trimmed[0] == 0x00 {
            trimmed.removeFirst()
        }
        if trimmed.isEmpty {
            trimmed = [0x00]
        }
        if (trimmed[0] & 0x80) != 0 {
            trimmed.insert(0x00, at: 0)
        }
        return tlv(tag: 0x02, content: Data(trimmed))
    }

    static func integer(_ value: UInt8) -> Data {
        integer(positiveBigEndian: Data([value]))
    }

    static func boolean(_ value: Bool) -> Data {
        tlv(tag: 0x01, content: Data([value ? 0xFF : 0x00]))
    }

    static func null() -> Data {
        Data([0x05, 0x00])
    }

    static func octetString(_ data: Data) -> Data {
        tlv(tag: 0x04, content: data)
    }

    static func bitString(_ data: Data, unusedBits: UInt8 = 0) -> Data {
        var body = Data([unusedBits])
        body.append(data)
        return tlv(tag: 0x03, content: body)
    }

    static func utf8String(_ string: String) -> Data {
        tlv(tag: 0x0C, content: Data(string.utf8))
    }

    static func oid(_ components: [UInt32]) -> Data {
        guard components.count >= 2 else { return tlv(tag: 0x06, content: Data()) }
        var body = Data([UInt8(components[0] * 40 + components[1])])
        for comp in components.dropFirst(2) {
            var val = comp
            var chunks: [UInt8] = [UInt8(val & 0x7F)]
            val >>= 7
            while val > 0 {
                chunks.insert(UInt8((val & 0x7F) | 0x80), at: 0)
                val >>= 7
            }
            body.append(contentsOf: chunks)
        }
        return tlv(tag: 0x06, content: body)
    }

    static func x509Time(_ date: Date) -> Data {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        let comps = cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let year = comps.year ?? 2026
        let month = comps.month ?? 1
        let day = comps.day ?? 1
        let hour = comps.hour ?? 0
        let minute = comps.minute ?? 0
        let second = comps.second ?? 0
        if year >= 1950 && year <= 2049 {
            let str = String(format: "%02d%02d%02d%02d%02d%02dZ", year % 100, month, day, hour, minute, second)
            return tlv(tag: 0x17, content: Data(str.utf8))
        } else {
            let str = String(format: "%04d%02d%02d%02d%02d%02dZ", year, month, day, hour, minute, second)
            return tlv(tag: 0x18, content: Data(str.utf8))
        }
    }
}

// MARK: - X.509 v3 Leaf Certificate Builder & Root CA Validator

nonisolated enum ASN1X509CertificateBuilder {
    static let oidRSAEncryption: [UInt32] = [1, 2, 840, 113549, 1, 1, 1]
    static let oidSHA256WithRSA: [UInt32] = [1, 2, 840, 113549, 1, 1, 11]
    static let oidCommonName: [UInt32] = [2, 5, 4, 3]
    static let oidOrganization: [UInt32] = [2, 5, 4, 10]
    static let oidSubjectKeyIdentifier: [UInt32] = [2, 5, 29, 14]
    static let oidKeyUsage: [UInt32] = [2, 5, 29, 15]
    static let oidSubjectAltName: [UInt32] = [2, 5, 29, 17]
    static let oidBasicConstraints: [UInt32] = [2, 5, 29, 19]
    static let oidAuthorityKeyIdentifier: [UInt32] = [2, 5, 29, 35]
    static let oidExtendedKeyUsage: [UInt32] = [2, 5, 29, 37]
    static let oidServerAuth: [UInt32] = [1, 3, 6, 1, 5, 5, 7, 3, 1]

    private static let encodedRSAEncryptionOID = DERWriter.oid(oidRSAEncryption)
    private static let encodedSKIOID = DERWriter.oid(oidSubjectKeyIdentifier)

    /// 严格解析 RSA 私钥 PEM：显式区分 PKCS#1（`BEGIN RSA PRIVATE KEY`）与 PKCS#8（`BEGIN PRIVATE KEY`），
    /// 校验 RSA 算法、密钥长度 ≥ 2048-bit 并加载为纯内存 `SecKey`。
    static func loadRSAPrivateKey(fromPEM pemString: String) throws -> SecKey {
        let normalized = pemString.replacingOccurrences(of: "\r\n", with: "\n")
        if let pkcs1DER = extractPEMBody(normalized, begin: "-----BEGIN RSA PRIVATE KEY-----", end: "-----END RSA PRIVATE KEY-----") {
            return try createValidatedRSAPrivateKey(fromPKCS1DER: pkcs1DER)
        }
        if let pkcs8DER = extractPEMBody(normalized, begin: "-----BEGIN PRIVATE KEY-----", end: "-----END PRIVATE KEY-----") {
            let pkcs1DER = try extractRSAPKCS1FromPKCS8(pkcs8DER)
            return try createValidatedRSAPrivateKey(fromPKCS1DER: pkcs1DER)
        }
        if normalized.contains("BEGIN EC PRIVATE KEY") {
            throw ASN1X509Error.unsupportedKeyAlgorithm("不支持 EC 私钥作为当前 RSA 联调根私钥")
        }
        if normalized.contains("ENCRYPTED") {
            throw ASN1X509Error.invalidPEM("不支持带口令加密的私钥 PEM")
        }
        throw ASN1X509Error.invalidPEM("未找到有效的 PKCS#1 或 PKCS#8 PEM 头尾标记")
    }

    static func encodeRSAPrivateKeyToPKCS1PEM(_ privateKey: SecKey) throws -> String {
        var cfErr: Unmanaged<CFError>?
        guard let derData = SecKeyCopyExternalRepresentation(privateKey, &cfErr) as Data?, !derData.isEmpty else {
            throw ASN1X509Error.invalidPEM("无法导出 RSA 私钥 PKCS#1 DER")
        }
        let b64 = derData.base64EncodedString(options: [.lineLength64Characters, .endLineWithLineFeed])
        return "-----BEGIN RSA PRIVATE KEY-----\n\(b64)\n-----END RSA PRIVATE KEY-----\n"
    }

    static func generateInMemoryRSAPrivateKey(bits: Int = 2048) throws -> SecKey {
        let attrs: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeySizeInBits as String: bits,
            kSecAttrIsPermanent as String: false
        ]
        var cfErr: Unmanaged<CFError>?
        guard let key = SecKeyCreateRandomKey(attrs as CFDictionary, &cfErr) else {
            let msg = cfErr?.takeRetainedValue().localizedDescription ?? "SecKeyCreateRandomKey 失败"
            throw ASN1X509Error.signingFailed(msg)
        }
        return key
    }

    /// 完整校验根私钥与根证书 DER：算法、≥ 2048-bit、公私钥严格匹配、有效期有效，并提取原始 Subject DER 与 SKI。
    static func validateRootCAMaterial(
        rootPrivateKey: SecKey,
        rootCertDER: Data,
        now: Date = Date()
    ) throws -> ValidatedRootCAMaterial {
        try validateRSAKeyStrength(rootPrivateKey)

        guard let rootCert = SecCertificateCreateWithData(nil, rootCertDER as CFData) else {
            throw ASN1X509Error.invalidDER("SecCertificateCreateWithData 无法解析根证书 DER")
        }
        guard let certPubKey = SecCertificateCopyKey(rootCert),
              let privPubKey = SecKeyCopyPublicKey(rootPrivateKey),
              let certPubDER = SecKeyCopyExternalRepresentation(certPubKey, nil) as Data?,
              let privPubDER = SecKeyCopyExternalRepresentation(privPubKey, nil) as Data?,
              certPubDER == privPubDER else {
            throw ASN1X509Error.keyPairMismatch
        }

        let parsed = try parseRootCertificateMetadata(rootCertDER)
        if now > parsed.notAfter {
            throw ASN1X509Error.rootCertificateExpired
        }
        if now < parsed.notBefore {
            throw ASN1X509Error.rootCertificateNotYetValid
        }

        return ValidatedRootCAMaterial(
            rootPrivateKey: rootPrivateKey,
            rootCertDER: rootCertDER,
            subjectTLV: parsed.subjectTLV,
            subjectKeyIdentifier: parsed.ski,
            notBefore: parsed.notBefore,
            notAfter: parsed.notAfter
        )
    }

    /// 仅在纯内存中构建并签发 X.509 v3 SAN 叶子证书 DER（0 子进程、0 临时文件）。
    static func issueLeafCertificateDER(
        forSanitizedHost host: String,
        leafPublicKey: SecKey,
        root: ValidatedRootCAMaterial,
        now: Date = Date()
    ) throws -> Data {
        guard let sanExtensionValue = try buildSANExtensionValue(forSanitizedHost: host) else {
            throw ASN1X509Error.invalidHost(host)
        }
        var pubErr: Unmanaged<CFError>?
        guard let leafPubPKCS1DER = SecKeyCopyExternalRepresentation(leafPublicKey, &pubErr) as Data?,
              !leafPubPKCS1DER.isEmpty else {
            throw ASN1X509Error.signingFailed("无法导出叶子公钥 DER")
        }

        // 1. Version: [0] EXPLICIT INTEGER 2 (X.509 v3)
        let version = DERWriter.explicitTag(0, content: DERWriter.integer(2))

        // 2. SerialNumber: 随机正非零 127-bit 整数
        var serialBytes = [UInt8](repeating: 0, count: 16)
        let randStatus = SecRandomCopyBytes(kSecRandomDefault, serialBytes.count, &serialBytes)
        if randStatus != errSecSuccess {
            for i in serialBytes.indices { serialBytes[i] = UInt8.random(in: 0...255) }
        }
        serialBytes[0] = (serialBytes[0] & 0x7F) | 0x01 // 严格正且非零
        let serialNumber = DERWriter.integer(positiveBigEndian: Data(serialBytes))

        // 3. Signature AlgorithmIdentifier: sha256WithRSAEncryption + NULL
        let sigAlg = DERWriter.sequence([
            DERWriter.oid(oidSHA256WithRSA),
            DERWriter.null()
        ])

        // 4. Issuer: 严格等于根证书原始 Subject TLV DER
        let issuer = root.subjectTLV

        // 5. Validity: now - 5min .. now + 365 days
        let notBefore = now.addingTimeInterval(-300)
        let notAfter = now.addingTimeInterval(365 * 24 * 3600)
        let validity = DERWriter.sequence([
            DERWriter.x509Time(notBefore),
            DERWriter.x509Time(notAfter)
        ])

        // 6. Subject: CN = host, O = IPA Builder Local Dev
        let subject = DERWriter.sequence([
            DERWriter.set([
                DERWriter.sequence([
                    DERWriter.oid(oidCommonName),
                    DERWriter.utf8String(host)
                ])
            ]),
            DERWriter.set([
                DERWriter.sequence([
                    DERWriter.oid(oidOrganization),
                    DERWriter.utf8String("IPA Builder Local Dev")
                ])
            ])
        ])

        // 7. SubjectPublicKeyInfo: rsaEncryption + BIT STRING(PKCS#1 RSAPublicKey)
        let spki = DERWriter.sequence([
            DERWriter.sequence([
                DERWriter.oid(oidRSAEncryption),
                DERWriter.null()
            ]),
            DERWriter.bitString(leafPubPKCS1DER, unusedBits: 0)
        ])

        // 8. Extensions ([3] EXPLICIT SEQUENCE)
        let basicConstraints = DERWriter.sequence([
            DERWriter.oid(oidBasicConstraints),
            DERWriter.boolean(true),
            DERWriter.octetString(DERWriter.sequence([])) // CA:FALSE (DER omits default FALSE)
        ])
        // digitalSignature (bit 0 = 0x80) | keyEncipherment (bit 2 = 0x20) = 0xA0, 5 unused trailing bits
        let keyUsage = DERWriter.sequence([
            DERWriter.oid(oidKeyUsage),
            DERWriter.boolean(true),
            DERWriter.octetString(DERWriter.bitString(Data([0xA0]), unusedBits: 5))
        ])
        let extKeyUsage = DERWriter.sequence([
            DERWriter.oid(oidExtendedKeyUsage),
            DERWriter.octetString(DERWriter.sequence([
                DERWriter.oid(oidServerAuth)
            ]))
        ])
        let sanExt = DERWriter.sequence([
            DERWriter.oid(oidSubjectAltName),
            DERWriter.octetString(sanExtensionValue)
        ])
        let akidValue = DERWriter.sequence([
            DERWriter.implicitPrimitiveTag(0, content: root.subjectKeyIdentifier)
        ])
        let akidExt = DERWriter.sequence([
            DERWriter.oid(oidAuthorityKeyIdentifier),
            DERWriter.octetString(akidValue)
        ])

        let extensions = DERWriter.explicitTag(3, content: DERWriter.sequence([
            basicConstraints,
            keyUsage,
            extKeyUsage,
            sanExt,
            akidExt
        ]))

        let tbsCertificate = DERWriter.sequence([
            version,
            serialNumber,
            sigAlg,
            issuer,
            validity,
            subject,
            spki,
            extensions
        ])

        var signErr: Unmanaged<CFError>?
        guard let signature = SecKeyCreateSignature(
            root.rootPrivateKey,
            .rsaSignatureMessagePKCS1v15SHA256,
            tbsCertificate as CFData,
            &signErr
        ) as Data?, !signature.isEmpty else {
            let msg = signErr?.takeRetainedValue().localizedDescription ?? "SecKeyCreateSignature 失败"
            throw ASN1X509Error.signingFailed(msg)
        }

        return DERWriter.sequence([
            tbsCertificate,
            sigAlg,
            DERWriter.bitString(signature, unusedBits: 0)
        ])
    }

    // MARK: - Private Helpers

    private static func extractPEMBody(_ pem: String, begin: String, end: String) -> Data? {
        guard let startRange = pem.range(of: begin),
              let endRange = pem.range(of: end, range: startRange.upperBound..<pem.endIndex) else {
            return nil
        }
        let body = pem[startRange.upperBound..<endRange.lowerBound]
            .components(separatedBy: .whitespacesAndNewlines)
            .joined()
        guard !body.isEmpty else { return nil }
        return Data(base64Encoded: body)
    }

    /// PKCS#8 PrivateKeyInfo ::= SEQUENCE { version INTEGER, privateKeyAlgorithm AlgorithmIdentifier, privateKey OCTET STRING }
    private static func extractRSAPKCS1FromPKCS8(_ pkcs8DER: Data) throws -> Data {
        var reader = DERReader(pkcs8DER)
        let children = try reader.readSequenceChildren()
        guard children.count >= 3,
              children[0].tag == 0x02,
              children[1].tag == 0x30,
              children[2].tag == 0x04 else {
            throw ASN1X509Error.invalidPEM("PKCS#8 PrivateKeyInfo 结构不完整")
        }
        var algReader = DERReader(children[1].content)
        let algOIDNode = try algReader.readNode()
        guard algOIDNode.rawTLV == encodedRSAEncryptionOID else {
            throw ASN1X509Error.unsupportedKeyAlgorithm("PKCS#8 算法 OID 不是 rsaEncryption")
        }
        return children[2].content
    }

    private static func createValidatedRSAPrivateKey(fromPKCS1DER pkcs1DER: Data) throws -> SecKey {
        // 基本结构校验：RSAPrivateKey 为 SEQUENCE
        var reader = DERReader(pkcs1DER)
        let nodes = try reader.readSequenceChildren()
        guard nodes.count >= 9, nodes[0].tag == 0x02 else {
            throw ASN1X509Error.invalidPEM("PKCS#1 RSA 私钥结构不完整")
        }
        let attrs: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeyClass as String: kSecAttrKeyClassPrivate
        ]
        var cfErr: Unmanaged<CFError>?
        guard let secKey = SecKeyCreateWithData(pkcs1DER as CFData, attrs as CFDictionary, &cfErr) else {
            let msg = cfErr?.takeRetainedValue().localizedDescription ?? "SecKeyCreateWithData 失败"
            throw ASN1X509Error.invalidPEM(msg)
        }
        try validateRSAKeyStrength(secKey)
        return secKey
    }

    private static func validateRSAKeyStrength(_ key: SecKey) throws {
        guard let attrs = SecKeyCopyAttributes(key) as? [String: Any] else {
            throw ASN1X509Error.unsupportedKeyAlgorithm("无法读取私钥属性")
        }
        let keyType = attrs[kSecAttrKeyType as String] as? String
        guard keyType == (kSecAttrKeyTypeRSA as String) else {
            throw ASN1X509Error.unsupportedKeyAlgorithm("密钥类型不是 RSA")
        }
        let bits = (attrs[kSecAttrKeySizeInBits as String] as? NSNumber)?.intValue ?? 0
        guard bits >= 2048 else {
            throw ASN1X509Error.weakRSAKey(bits: bits)
        }
    }

    private struct ParsedRootCertMetadata {
        let subjectTLV: Data
        let ski: Data
        let notBefore: Date
        let notAfter: Date
    }

    private static func parseRootCertificateMetadata(_ certDER: Data) throws -> ParsedRootCertMetadata {
        var topReader = DERReader(certDER)
        let certChildren = try topReader.readSequenceChildren()
        guard certChildren.count >= 3, certChildren[0].tag == 0x30 else {
            throw ASN1X509Error.invalidDER("证书顶层 SEQUENCE 缺少 TBSCertificate")
        }

        var tbsReader = DERReader(certChildren[0].content)
        var tbsChildren: [DERNode] = []
        while !tbsReader.isAtEnd {
            tbsChildren.append(try tbsReader.readNode())
        }

        // TBSCertificate: [0] version (optional), serialNumber, signature, issuer, validity, subject, spki, [3] extensions (optional)
        var idx = 0
        if idx < tbsChildren.count && tbsChildren[idx].tag == 0xA0 {
            idx += 1
        }
        guard idx + 6 <= tbsChildren.count else {
            throw ASN1X509Error.invalidDER("TBSCertificate 字段不足")
        }
        let validityNode = tbsChildren[idx + 3]
        let subjectNode = tbsChildren[idx + 4]
        let spkiNode = tbsChildren[idx + 5]
        guard validityNode.tag == 0x30, subjectNode.tag == 0x30, spkiNode.tag == 0x30 else {
            throw ASN1X509Error.invalidDER("TBSCertificate validity/subject/SPKI 类型错误")
        }

        var valReader = DERReader(validityNode.content)
        let notBeforeNode = try valReader.readNode()
        let notAfterNode = try valReader.readNode()
        let notBefore = try parseX509Time(notBeforeNode)
        let notAfter = try parseX509Time(notAfterNode)

        var extractedSKI: Data? = nil
        for extContainer in tbsChildren[(idx + 6)...] where extContainer.tag == 0xA3 {
            var innerReader = DERReader(extContainer.content)
            let extensions = try innerReader.readSequenceChildren()
            for ext in extensions where ext.tag == 0x30 {
                var eReader = DERReader(ext.content)
                var eParts: [DERNode] = []
                while !eReader.isAtEnd { eParts.append(try eReader.readNode()) }
                guard let first = eParts.first, first.rawTLV == encodedSKIOID,
                      let octNode = eParts.last, octNode.tag == 0x04 else { continue }
                var skiReader = DERReader(octNode.content)
                let skiOctet = try skiReader.readNode()
                if skiOctet.tag == 0x04 && !skiOctet.content.isEmpty {
                    extractedSKI = skiOctet.content
                    break
                }
            }
        }

        let ski: Data
        if let extractedSKI {
            ski = extractedSKI
        } else {
            // 兜底：若历史自建根证书未写 SKI 扩展，按 RFC 5280 §4.2.1.2 计算 SPKI BIT STRING 载荷的 SHA-1
            var spkiReader = DERReader(spkiNode.content)
            _ = try spkiReader.readNode() // algorithm
            let pubBitStr = try spkiReader.readNode()
            let keyPayload = pubBitStr.content.count > 1 ? pubBitStr.content.dropFirst() : Data()
            var digest = [UInt8](repeating: 0, count: Int(CC_SHA1_DIGEST_LENGTH))
            keyPayload.withUnsafeBytes { rawBuf in
                if let base = rawBuf.baseAddress {
                    CC_SHA1(base, CC_LONG(keyPayload.count), &digest)
                }
            }
            ski = Data(digest)
        }

        return ParsedRootCertMetadata(
            subjectTLV: subjectNode.rawTLV,
            ski: ski,
            notBefore: notBefore,
            notAfter: notAfter
        )
    }

    private static func parseX509Time(_ node: DERNode) throws -> Date {
        guard let str = String(data: node.content, encoding: .ascii) else {
            throw ASN1X509Error.invalidDER("无效的证书时间字符串")
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        if node.tag == 0x17 {
            // UTCTime: YYMMDDHHMMSSZ (RFC 5280: >=50 -> 19xx, <50 -> 20xx)
            guard str.count == 13, str.hasSuffix("Z"),
                  let yy = Int(str.prefix(2)) else {
                throw ASN1X509Error.invalidDER("无效 UTCTime：\(str)")
            }
            let fullYear = yy >= 50 ? 1900 + yy : 2000 + yy
            formatter.dateFormat = "yyyyMMddHHmmss'Z'"
            let normalized = String(format: "%04d", fullYear) + str.dropFirst(2)
            guard let date = formatter.date(from: normalized) else {
                throw ASN1X509Error.invalidDER("无法解析 UTCTime：\(str)")
            }
            return date
        } else if node.tag == 0x18 {
            formatter.dateFormat = "yyyyMMddHHmmss'Z'"
            guard let date = formatter.date(from: str) else {
                throw ASN1X509Error.invalidDER("无法解析 GeneralizedTime：\(str)")
            }
            return date
        }
        throw ASN1X509Error.invalidDER("未知证书时间标签 0x\(String(node.tag, radix: 16))")
    }

    private static func buildSANExtensionValue(forSanitizedHost host: String) throws -> Data? {
        if let ipv4 = parseIPv4Bytes(host) {
            return DERWriter.sequence([DERWriter.implicitPrimitiveTag(7, content: ipv4)])
        }
        if let ipv6 = parseIPv6Bytes(host) {
            return DERWriter.sequence([DERWriter.implicitPrimitiveTag(7, content: ipv6)])
        }
        guard isValidStrictDNSHost(host) else {
            return nil
        }
        // 严格单主机 DNS SAN，绝不泛化兄弟域通配符
        return DERWriter.sequence([DERWriter.implicitPrimitiveTag(2, content: Data(host.utf8))])
    }

    static func parseIPv4Bytes(_ host: String) -> Data? {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        for part in parts {
            guard !part.isEmpty, part.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
            if part.count > 1 && part.hasPrefix("0") { return nil }
            guard let v = Int(part), (0...255).contains(v) else { return nil }
        }
        var addr = in_addr()
        guard host.withCString({ inet_pton(AF_INET, $0, &addr) }) == 1 else { return nil }
        return withUnsafeBytes(of: &addr) { Data($0) }
    }

    static func parseIPv6Bytes(_ host: String) -> Data? {
        guard host.contains(":"), !host.contains("%"),
              host.utf8.allSatisfy({ b in
                  (b >= 48 && b <= 57) || (b >= 65 && b <= 70) || (b >= 97 && b <= 102) || b == 58 || b == 46
              }) else {
            return nil
        }
        var addr = in6_addr()
        guard host.withCString({ inet_pton(AF_INET6, $0, &addr) }) == 1 else { return nil }
        return withUnsafeBytes(of: &addr) { Data($0) }
    }

    static func isValidStrictDNSHost(_ host: String) -> Bool {
        guard !host.isEmpty, host.count <= 253, !host.contains(":"), !host.contains("*") else { return false }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard !labels.isEmpty else { return false }
        // RFC 3696 §2：多标签域名的顶级标签不得全为数字（防止将越界 IPv4 如 999.1.1.1 误判为合法 DNS 主机名）
        if labels.count > 1, let lastLabel = labels.last, lastLabel.allSatisfy({ $0.isASCII && $0.isNumber }) {
            return false
        }
        for label in labels {
            guard !label.isEmpty, label.count <= 63 else { return false }
            guard let first = label.first, let last = label.last,
                  first != "-", last != "-" else { return false }
            for ch in label.unicodeScalars {
                let v = ch.value
                let isLowerAlpha = (97...122).contains(v)
                let isDigit = (48...57).contains(v)
                let isHyphen = (v == 45)
                if !(isLowerAlpha || isDigit || isHyphen) { return false }
            }
        }
        return true
    }
}
