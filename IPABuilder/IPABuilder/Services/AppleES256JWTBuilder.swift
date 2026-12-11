import Foundation
import CryptoKit

/// 纯 Swift CryptoKit ES256 (P-256) JWT 签发工具（供 App Store Connect API 实时追踪 TestFlight 构建状态使用，零外部依赖）
nonisolated enum AppleES256JWTBuilder {
    enum JWTError: LocalizedError {
        case invalidPEMKey
        case missingCredentials
        case encodingFailed

        var errorDescription: String? {
            switch self {
            case .invalidPEMKey:
                return "无法解析 .p8 私钥文件，请确认文件为 Apple 官方下载的 PKCS#8 ES256 PEM 格式。"
            case .missingCredentials:
                return "缺少 Key ID、Issuer ID 或 .p8 私钥路径。"
            case .encodingFailed:
                return "JWT 载荷序列化失败。"
            }
        }
    }

    static func base64URLEncode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// 生成 ES256 (P-256) JWT（签名输出为 Apple 要求的 64 字节 raw r||s 格式）
    static func makeToken(
        keyID: String,
        issuerID: String,
        audience: String? = nil,
        privateKeyPEM: String,
        issuedAt: Date = Date().addingTimeInterval(-30),
        ttlSeconds: TimeInterval? = nil
    ) throws -> String {
        let trimmedKeyID = keyID.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedIssuer = issuerID.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedPEM = privateKeyPEM.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKeyID.isEmpty, !trimmedIssuer.isEmpty, !trimmedPEM.isEmpty else {
            throw JWTError.missingCredentials
        }

        let privateKey: P256.Signing.PrivateKey
        do {
            privateKey = try P256.Signing.PrivateKey(pemRepresentation: trimmedPEM)
        } catch {
            throw JWTError.invalidPEMKey
        }

        let header: [String: String] = [
            "alg": "ES256",
            "kid": trimmedKeyID,
            "typ": "JWT"
        ]
        let iat = Int(issuedAt.timeIntervalSince1970)
        var payload: [String: Any] = [
            "iss": trimmedIssuer,
            "iat": iat
        ]
        if let ttl = ttlSeconds {
            payload["exp"] = iat + Int(ttl)
        }
        if let aud = audience, !aud.isEmpty {
            payload["aud"] = aud
        }

        guard let headerData = try? JSONSerialization.data(withJSONObject: header, options: [.sortedKeys]),
              let payloadData = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]) else {
            throw JWTError.encodingFailed
        }

        let signingInput = "\(base64URLEncode(headerData)).\(base64URLEncode(payloadData))"
        guard let inputData = signingInput.data(using: .utf8) else {
            throw JWTError.encodingFailed
        }

        let signature = try privateKey.signature(for: inputData)
        return "\(signingInput).\(base64URLEncode(signature.rawRepresentation))"
    }
}
