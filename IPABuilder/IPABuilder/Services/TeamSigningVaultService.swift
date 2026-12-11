import Foundation
import CryptoKit

nonisolated struct TeamVaultFileItem: Codable, Sendable, Equatable {
    var fileName: String
    var kind: String // "mobileprovision" | "p12"
    var base64Data: String
}

nonisolated struct TeamVaultPayload: Codable, Sendable, Equatable {
    var schemaVersion: Int = 1
    var createdAt: Date = Date()
    var note: String = ""
    var items: [TeamVaultFileItem] = []
}

nonisolated struct TeamVaultEnvelope: Codable, Sendable {
    var magic: String = "IPABUILDER-VAULT-V1"
    var saltBase64: String
    var iterations: Int
    var combinedCiphertextBase64: String
}

nonisolated enum TeamVaultError: LocalizedError, Sendable {
    case emptyPassphrase
    case emptySelection
    case invalidVaultFormat
    case wrongPassphraseOrCorrupted

    var errorDescription: String? {
        switch self {
        case .emptyPassphrase: return "请输入至少 6 位加密口令"
        case .emptySelection: return "请至少选择一个描述文件或 .p12 证书"
        case .invalidVaultFormat: return "不是有效的 .ipabuilder-vault 团队签名包文件"
        case .wrongPassphraseOrCorrupted: return "口令错误或签名包已损坏，无法解密"
        }
    }
}

/// v1.2.0 团队加密签名资产包 (.ipabuilder-vault)：AES-256-GCM + 迭代加盐口令派生，让新同事 10 秒配齐描述文件与签名环境
nonisolated enum TeamSigningVaultService {
    private static let kdfIterations = 100_000

    static func deriveSymmetricKey(passphrase: String, salt: Data, iterations: Int = kdfIterations) -> SymmetricKey {
        let passData = Data(passphrase.utf8)
        var block = Data()
        block.append(salt)
        block.append(passData)
        var digest = Data(SHA256.hash(data: block))
        // 迭代拉伸口令熵，避免弱口令暴力破解
        for _ in 0..<max(1000, min(iterations, 200_000)) {
            var next = Data()
            next.append(digest)
            next.append(salt)
            digest = Data(SHA256.hash(data: next))
        }
        return SymmetricKey(data: digest)
    }

    static func exportVault(
        profilePaths: [String],
        p12Paths: [String] = [],
        passphrase: String,
        note: String = "",
        destinationURL: URL
    ) throws -> Int {
        guard passphrase.count >= 6 else { throw TeamVaultError.emptyPassphrase }
        var items: [TeamVaultFileItem] = []

        for path in profilePaths {
            let url = URL(fileURLWithPath: path)
            if let data = try? Data(contentsOf: url) {
                items.append(TeamVaultFileItem(
                    fileName: url.lastPathComponent,
                    kind: "mobileprovision",
                    base64Data: data.base64EncodedString()
                ))
            }
        }
        for path in p12Paths {
            let url = URL(fileURLWithPath: path)
            if let data = try? Data(contentsOf: url) {
                items.append(TeamVaultFileItem(
                    fileName: url.lastPathComponent,
                    kind: "p12",
                    base64Data: data.base64EncodedString()
                ))
            }
        }
        guard !items.isEmpty else { throw TeamVaultError.emptySelection }

        let payload = TeamVaultPayload(note: note, items: items)
        let plainData = try JSONEncoder().encode(payload)

        var saltBytes = [UInt8](repeating: 0, count: 16)
        for i in 0..<saltBytes.count { saltBytes[i] = UInt8.random(in: 0...255) }
        let salt = Data(saltBytes)
        let key = deriveSymmetricKey(passphrase: passphrase, salt: salt)
        let sealed = try AES.GCM.seal(plainData, using: key)
        guard let combined = sealed.combined else { throw TeamVaultError.invalidVaultFormat }

        let envelope = TeamVaultEnvelope(
            saltBase64: salt.base64EncodedString(),
            iterations: kdfIterations,
            combinedCiphertextBase64: combined.base64EncodedString()
        )
        let encoded = try JSONEncoder().encode(envelope)
        try encoded.write(to: destinationURL, options: .atomic)
        return items.count
    }

    static func decryptVault(at vaultURL: URL, passphrase: String) throws -> TeamVaultPayload {
        guard !passphrase.isEmpty else { throw TeamVaultError.emptyPassphrase }
        let raw = try Data(contentsOf: vaultURL)
        guard let envelope = try? JSONDecoder().decode(TeamVaultEnvelope.self, from: raw),
              envelope.magic == "IPABUILDER-VAULT-V1",
              let salt = Data(base64Encoded: envelope.saltBase64),
              let combined = Data(base64Encoded: envelope.combinedCiphertextBase64) else {
            throw TeamVaultError.invalidVaultFormat
        }
        let key = deriveSymmetricKey(passphrase: passphrase, salt: salt, iterations: envelope.iterations)
        do {
            let box = try AES.GCM.SealedBox(combined: combined)
            let plain = try AES.GCM.open(box, using: key)
            return try JSONDecoder().decode(TeamVaultPayload.self, from: plain)
        } catch {
            throw TeamVaultError.wrongPassphraseOrCorrupted
        }
    }

    /// 解密并安装描述文件至本机 Xcode 目录，.p12 证书解压到指定安全目录供导入钥匙串
    static func installVault(at vaultURL: URL, passphrase: String, p12ExportDir: URL? = nil) throws -> (profilesInstalled: Int, p12Extracted: Int) {
        let payload = try decryptVault(at: vaultURL, passphrase: passphrase)
        let fm = FileManager.default
        let profilesDir = fm.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Developer/Xcode/UserData/Provisioning Profiles")
        try fm.createDirectory(at: profilesDir, withIntermediateDirectories: true)

        var profileCount = 0
        var p12Count = 0
        for item in payload.items {
            guard let data = Data(base64Encoded: item.base64Data) else { continue }
            if item.kind == "mobileprovision" {
                let dest = profilesDir.appendingPathComponent(item.fileName)
                try data.write(to: dest, options: .atomic)
                profileCount += 1
            } else if item.kind == "p12", let outDir = p12ExportDir {
                try fm.createDirectory(at: outDir, withIntermediateDirectories: true)
                let dest = outDir.appendingPathComponent(item.fileName)
                try data.write(to: dest, options: .atomic)
                p12Count += 1
            }
        }
        return (profileCount, p12Count)
    }
}
