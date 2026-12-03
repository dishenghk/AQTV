import Foundation
import CryptoKit

/// 夸克网盘 TV 端请求签名器
public enum QuarkSigner {
    public struct Signature: Sendable, Equatable {
        public let timestamp: String
        public let xPanToken: String
        public let reqID: String
    }

    /// 生成 x-pan-tm / x-pan-token / req_id
    /// - Parameters:
    ///   - method: 大写 HTTP 方法（如 "GET" / "POST"）
    ///   - pathname: 接口路径（如 "/oauth/authorize"、"/file"、"/user"）
    ///   - deviceID: 设备唯一标识（32 位 hex）
    ///   - signKey: 签名密钥
    ///   - nowMillis: 13 位毫秒时间戳（便于单元测试注入）
    public static func sign(
        method: String,
        pathname: String,
        deviceID: String,
        signKey: String = QuarkAPIConfig.signKey,
        nowMillis: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    ) -> Signature {
        let tm = String(nowMillis)
        let reqID = md5Hex(deviceID + tm)
        let tokenPayload = "\(method.uppercased())&\(pathname)&\(tm)&\(signKey)"
        let xPanToken = sha256Hex(tokenPayload)
        return Signature(timestamp: tm, xPanToken: xPanToken, reqID: reqID)
    }

    public static func generateDeviceID() -> String {
        md5Hex(UUID().uuidString + String(Date().timeIntervalSince1970))
    }

    public static func md5Hex(_ input: String) -> String {
        let digest = Insecure.MD5.hash(data: Data(input.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    public static func sha256Hex(_ input: String) -> String {
        let digest = SHA256.hash(data: Data(input.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}
