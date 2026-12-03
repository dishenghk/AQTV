import Foundation

/// API 与设备上下文配置（凭据从本地未入库的 `QuarkSecrets.plist` 或环境变量加载）。
public enum QuarkAPIConfig {
    private static let secrets: [String: String] = {
        var loaded: [String: String] = [:]
        if let url = Bundle.main.url(forResource: "QuarkSecrets", withExtension: "plist"),
           let data = try? Data(contentsOf: url),
           let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
            for (k, v) in dict {
                if let str = v as? String, !str.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    loaded[k] = str.trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
        }
        return loaded
    }()

    private static func secretValue(for key: String, fallback: String = "") -> String {
        if let env = ProcessInfo.processInfo.environment[key], !env.isEmpty {
            return env
        }
        if let val = secrets[key], !val.isEmpty {
            return val
        }
        return fallback
    }

    public static var apiHost: String {
        secretValue(for: "QUARK_API_HOST", fallback: "https://open-api-drive.quark.cn")
    }

    public static var tokenHost: String {
        secretValue(for: "QUARK_TOKEN_HOST")
    }

    public static var clientID: String {
        secretValue(for: "QUARK_CLIENT_ID")
    }

    public static var signKey: String {
        secretValue(for: "QUARK_SIGN_KEY")
    }

    /// 是否已提供有效的本地 API 凭据配置（未配置时仍可完整体验演示影院与单元测试）
    public static var isConfigured: Bool {
        !tokenHost.isEmpty
            && !clientID.isEmpty
            && !signKey.isEmpty
            && !clientID.contains("YOUR_")
            && !signKey.contains("YOUR_")
    }

    public static let appVer = "1.8.2.2"
    public static let channel = "GENERAL"

    /// TV 端播放与接口设备上下文参数
    public static let userAgent = "Mozilla/5.0 (Linux; U; Android 13; zh-cn; M2004J7AC Build/UKQ1.231108.001) AppleWebKit/533.1 (KHTML, like Gecko) Mobile Safari/533.1"
    public static let deviceBrand = "Apple"
    public static let platform = "tv"
    public static let deviceName = "AppleTV"
    public static let deviceModel = "AppleTV14,1"
    public static let buildDevice = "AppleTV"
    public static let buildProduct = "AppleTV"
    public static let deviceGPU = "Apple GPU"
    public static let activityRect = "{\"left\":0,\"top\":0,\"right\":1920,\"bottom\":1080}"

    public static let supportedResolutions = "low,normal,high,super,2k,4k"
    public static let supportedFeatures = "dolby_vision"

    /// 媒体播放请求头（直链 / HLS / 字幕下载共用）
    public static var mediaHTTPHeaders: [String: String] {
        [
            "User-Agent": userAgent,
            "Referer": "https://pan.quark.cn/",
            "Accept": "*/*"
        ]
    }
}
