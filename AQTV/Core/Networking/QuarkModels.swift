import Foundation

// MARK: - Common Response

public struct QuarkAPIErrorResponse: Decodable {
    public let status: Int?
    public let errno: Int?
    public let errorInfo: String?
    public let reqID: String?

    enum CodingKeys: String, CodingKey {
        case status
        case errno
        case errorInfo = "error_info"
        case reqID = "req_id"
    }
}

public enum QuarkAPIError: LocalizedError, Equatable {
    case invalidURL
    case networkError(String)
    case httpError(Int, String)
    case apiError(code: Int, message: String)
    case tokenExpired
    case notLoggedIn
    case qrCodePending
    case qrCodeExpired
    case emptyStream
    case decodingError(String)

    public var errorDescription: String? {
        switch self {
        case .invalidURL: return "无效的请求地址"
        case .networkError(let msg): return "网络请求失败：\(msg)"
        case .httpError(let code, let msg): return "服务异常（HTTP \(code)）：\(msg)"
        case .apiError(let code, let msg): return msg.isEmpty ? "接口错误（\(code)）" : msg
        case .tokenExpired: return "登录状态已过期，请重新扫码登录"
        case .notLoggedIn: return "尚未登录夸克网盘"
        case .qrCodePending: return "等待手机夸克 App 扫码确认"
        case .qrCodeExpired: return "二维码已过期，请刷新"
        case .emptyStream: return "未找到可用的播放地址"
        case .decodingError(let msg): return "数据解析失败：\(msg)"
        }
    }
}

// MARK: - Auth & OAuth

public struct QuarkQRAuthorizeResponse: Decodable, Sendable {
    public let status: Int?
    public let reqID: String?
    public let qrData: String
    public let queryToken: String

    enum CodingKeys: String, CodingKey {
        case status
        case reqID = "req_id"
        case qrData = "qr_data"
        case queryToken = "query_token"
    }
}

public struct QuarkOAuthCodeResponse: Decodable, Sendable {
    public let status: Int?
    public let errno: Int?
    public let errorInfo: String?
    public let code: String?

    enum CodingKeys: String, CodingKey {
        case status
        case errno
        case errorInfo = "error_info"
        case code
    }
}

public struct QuarkTokenExchangeResponse: Decodable, Sendable {
    public let code: Int?
    public let message: String?
    public let data: TokenData?

    public struct TokenData: Decodable, Sendable {
        public let status: Int?
        public let errno: Int?
        public let errorInfo: String?
        public let accessToken: String?
        public let refreshToken: String?
        public let expiresIn: Int?
        public let scope: String?

        enum CodingKeys: String, CodingKey {
            case status
            case errno
            case errorInfo = "error_info"
            case accessToken = "access_token"
            case refreshToken = "refresh_token"
            case expiresIn = "expires_in"
            case scope
        }
    }
}

// MARK: - User Info

public struct QuarkUserInfoResponse: Decodable, Sendable {
    public let status: Int?
    public let data: QuarkUserProfile?
}

public struct QuarkUserProfile: Codable, Sendable, Equatable {
    public let nickname: String
    public let avatarURL: String?
    public let isVIP: Bool
    public let vipLevelName: String
    public let usedCapacity: Int64
    public let totalCapacity: Int64

    enum CodingKeys: String, CodingKey {
        case nickname
        case userName = "user_name"
        case avatarURL = "avatar_url"
        case avatarURI = "avatar_uri"
        case avatar = "avatar"
        case headImg = "head_img"
        case icon = "icon"
        case isVIP = "is_vip"
        case is88VIP = "is_88vip"
        case memberType = "member_type"
        case vipType = "vip_type"
        case memberLevel = "member_level"
        case usedCapacity = "use_capacity"
        case totalCapacity = "total_capacity"
    }

    public init(
        nickname: String,
        avatarURL: String? = nil,
        isVIP: Bool = false,
        vipLevelName: String = "夸克网盘",
        usedCapacity: Int64 = 0,
        totalCapacity: Int64 = 0
    ) {
        self.nickname = nickname
        self.avatarURL = avatarURL
        self.isVIP = isVIP
        self.vipLevelName = vipLevelName
        self.usedCapacity = usedCapacity
        self.totalCapacity = totalCapacity
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let nick = (try? c.decodeIfPresent(String.self, forKey: .nickname))
            ?? (try? c.decodeIfPresent(String.self, forKey: .userName))
            ?? "夸克用户"
        self.nickname = nick.isEmpty ? "夸克用户" : nick
        let rawAvatar = [
            try? c.decodeIfPresent(String.self, forKey: .avatarURL),
            try? c.decodeIfPresent(String.self, forKey: .avatarURI),
            try? c.decodeIfPresent(String.self, forKey: .avatar),
            try? c.decodeIfPresent(String.self, forKey: .headImg),
            try? c.decodeIfPresent(String.self, forKey: .icon)
        ].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty }
        self.avatarURL = rawAvatar
        let memberType = (try? c.decodeIfPresent(String.self, forKey: .memberType)) ?? ""
        let vipType = (try? c.decodeIfPresent(String.self, forKey: .vipType)) ?? ""
        let memberLevel = (try? c.decodeIfPresent(String.self, forKey: .memberLevel)) ?? ""
        let combinedType = "\(memberType) \(vipType) \(memberLevel)".uppercased()
        let vipInt = (try? c.decodeIfPresent(Int.self, forKey: .isVIP)) ?? 0
        let vipBool = (try? c.decodeIfPresent(Bool.self, forKey: .isVIP)) ?? false
        let is88Int = (try? c.decodeIfPresent(Int.self, forKey: .is88VIP)) ?? 0
        let is88Bool = (try? c.decodeIfPresent(Bool.self, forKey: .is88VIP)) ?? false
        let is88 = is88Bool || is88Int > 0 || combinedType.contains("88VIP")
        self.isVIP = is88 || vipBool || vipInt > 0 || combinedType.contains("VIP")
        if is88 {
            self.vipLevelName = "88VIP 会员"
        } else if combinedType.contains("SVIP") || combinedType.contains("SUPER") {
            self.vipLevelName = "超级会员 SVIP"
        } else if self.isVIP {
            self.vipLevelName = "夸克会员 VIP"
        } else {
            self.vipLevelName = "夸克网盘"
        }
        self.usedCapacity = (try? c.decodeIfPresent(Int64.self, forKey: .usedCapacity)) ?? 0
        self.totalCapacity = (try? c.decodeIfPresent(Int64.self, forKey: .totalCapacity)) ?? 0
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(nickname, forKey: .nickname)
        try c.encodeIfPresent(avatarURL, forKey: .avatarURL)
        try c.encode(isVIP, forKey: .isVIP)
        try c.encode(vipLevelName, forKey: .memberType)
        try c.encode(usedCapacity, forKey: .usedCapacity)
        try c.encode(totalCapacity, forKey: .totalCapacity)
    }

    public var capacityProgress: Double {
        guard totalCapacity > 0 else { return 0 }
        return min(max(Double(usedCapacity) / Double(totalCapacity), 0), 1)
    }
}

// MARK: - Files & Media

public enum QuarkFileCategory: Int, Codable, Sendable, CaseIterable, Identifiable {
    case all = 0
    case video = 1
    case audio = 2
    case image = 3
    case document = 4

    public var id: Int { rawValue }

    public var queryValue: String {
        self == .all ? "" : String(rawValue)
    }

    public var title: String {
        switch self {
        case .all: return "全部"
        case .video: return "视频"
        case .audio: return "音频"
        case .image: return "图片"
        case .document: return "文档"
        }
    }

    public var iconName: String {
        switch self {
        case .all: return "square.grid.2x2"
        case .video: return "film"
        case .audio: return "music.note"
        case .image: return "photo"
        case .document: return "doc.text"
        }
    }
}

public enum QuarkSortField: String, Codable, Sendable, CaseIterable, Identifiable {
    case updatedAt = "3"
    case fileName = "1"

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .updatedAt: return "按修改时间"
        case .fileName: return "按文件名称"
        }
    }
}

public struct QuarkFileListResponse: Decodable, Sendable {
    public let status: Int?
    public let reqID: String?
    public let data: FileListData?

    enum CodingKeys: String, CodingKey {
        case status
        case reqID = "req_id"
        case data
    }

    public struct FileListData: Decodable, Sendable {
        public let totalCount: Int64
        public let files: [QuarkFileItem]

        enum CodingKeys: String, CodingKey {
            case totalCount = "total_count"
            case files
        }
    }
}

public struct QuarkFileItem: Identifiable, Codable, Hashable, Sendable {
    public let fid: String
    public let parentFid: String
    public let category: Int
    public let filename: String
    public let size: Int64
    public let fileType: String
    public let subItems: Int?
    public let isdir: Int
    public let duration: Int
    public let createdAt: Int64
    public let updatedAt: Int64
    public let isBackup: Int?
    public let thumbnailURL: String?

    public var id: String { fid }
    public var isDirectory: Bool { isdir == 1 }

    public var fileExtension: String {
        (filename as NSString).pathExtension.lowercased()
    }

    public var isVideo: Bool {
        if isDirectory { return false }
        if category == 1 { return true }
        return ["mp4", "mkv", "mov", "m4v", "avi", "ts", "m2ts", "flv", "wmv", "webm", "rmvb", "mpg", "mpeg", "iso"].contains(fileExtension)
    }

    public var isAudio: Bool {
        if isDirectory { return false }
        if category == 2 { return true }
        return ["mp3", "flac", "aac", "m4a", "wav", "ogg", "alac", "ape", "dsf"].contains(fileExtension)
    }

    public var isImage: Bool {
        if isDirectory { return false }
        if category == 3 { return true }
        return ["jpg", "jpeg", "png", "webp", "heic", "gif", "bmp"].contains(fileExtension)
    }

    public var isPlayableExternalSubtitle: Bool {
        !isDirectory && ["srt", "vtt", "ass", "ssa"].contains(fileExtension)
    }

    public var isSubtitle: Bool {
        !isDirectory && ["srt", "vtt", "ass", "ssa", "sup", "sub", "smi", "lrc"].contains(fileExtension)
    }

    /// AVPlayer 原生直接支持的封装格式（MKV/AVI/RMVB 等将优先或自动回退至夸克 HLS 流）
    public var isNativelyPlayableContainer: Bool {
        ["mp4", "mov", "m4v", "m3u8", "mp3", "m4a", "aac", "wav", "flac"].contains(fileExtension)
    }

    public var updatedDate: Date {
        Date(timeIntervalSince1970: TimeInterval(updatedAt) / 1000.0)
    }

    enum CodingKeys: String, CodingKey {
        case fid
        case parentFid = "parent_fid"
        case category
        case filename
        case size
        case fileType = "file_type"
        case subItems = "sub_items"
        case isdir
        case duration
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case isBackup = "is_backup"
        case thumbnailURL = "thumbnail_url"
    }

    public init(
        fid: String,
        parentFid: String = "0",
        category: Int = 0,
        filename: String,
        size: Int64 = 0,
        fileType: String = "",
        subItems: Int? = nil,
        isdir: Int = 0,
        duration: Int = 0,
        createdAt: Int64 = 0,
        updatedAt: Int64 = 0,
        isBackup: Int? = nil,
        thumbnailURL: String? = nil
    ) {
        self.fid = fid
        self.parentFid = parentFid
        self.category = category
        self.filename = filename
        self.size = size
        self.fileType = fileType
        self.subItems = subItems
        self.isdir = isdir
        self.duration = duration
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.isBackup = isBackup
        self.thumbnailURL = thumbnailURL
    }
}

// MARK: - Streaming & Download

public struct QuarkStreamingResponse: Decodable, Sendable {
    public let status: Int?
    public let reqID: String?
    public let data: StreamingData?

    enum CodingKeys: String, CodingKey {
        case status
        case reqID = "req_id"
        case data
    }

    public struct StreamingData: Decodable, Sendable {
        public let defaultResolution: String?
        public let lastPlayTime: Int?
        public let videoInfo: [QuarkVideoStreamInfo]?

        enum CodingKeys: String, CodingKey {
            case defaultResolution = "default_resolution"
            case lastPlayTime = "last_play_time"
            case videoInfo = "video_info"
        }
    }
}

public struct QuarkVideoStreamInfo: Decodable, Sendable, Identifiable, Hashable {
    public let resolution: String
    public let accessable: Int?
    public let transStatus: String?
    public let duration: Int?
    public let size: Int64?
    public let format: String?
    public let width: Int?
    public let height: Int?
    public let url: String?
    public let bitrate: Double?
    public let dolbyVision: DolbyVisionInfo?

    public var id: String { "\(resolution)_\(url ?? "")" }

    public var displayName: String {
        switch resolution.lowercased() {
        case "original": return "原画"
        case "4k": return dolbyVision != nil ? "4K 杜比视界" : "4K 超清"
        case "2k": return "2K 臻彩"
        case "super": return "1080P 超清"
        case "high": return "720P 高清"
        case "normal": return "480P 标清"
        case "low": return "360P 流畅"
        default: return resolution.uppercased()
        }
    }

    public var sortRank: Int {
        switch resolution.lowercased() {
        case "original": return 100
        case "4k": return 90
        case "2k": return 80
        case "super": return 70
        case "high": return 60
        case "normal": return 50
        case "low": return 40
        default: return 10
        }
    }

    public struct DolbyVisionInfo: Decodable, Sendable, Hashable {
        public let profile: Int?
        public let level: Int?
    }

    enum CodingKeys: String, CodingKey {
        case resolution
        case accessable
        case transStatus = "trans_status"
        case duration
        case size
        case format
        case width
        case height
        case url
        case bitrate
        case dolbyVision = "dolby_vision"
    }

    public init(
        resolution: String,
        accessable: Int? = 1,
        transStatus: String? = "success",
        duration: Int? = nil,
        size: Int64? = nil,
        format: String? = nil,
        width: Int? = nil,
        height: Int? = nil,
        url: String?,
        bitrate: Double? = nil,
        dolbyVision: DolbyVisionInfo? = nil
    ) {
        self.resolution = resolution
        self.accessable = accessable
        self.transStatus = transStatus
        self.duration = duration
        self.size = size
        self.format = format
        self.width = width
        self.height = height
        self.url = url
        self.bitrate = bitrate
        self.dolbyVision = dolbyVision
    }
}

public struct QuarkDownloadResponse: Decodable, Sendable {
    public let status: Int?
    public let reqID: String?
    public let data: DownloadData?

    enum CodingKeys: String, CodingKey {
        case status
        case reqID = "req_id"
        case data
    }

    public struct DownloadData: Decodable, Sendable {
        public let fid: String?
        public let fileName: String?
        public let size: Int64?
        public let downloadURL: String?

        enum CodingKeys: String, CodingKey {
            case fid
            case fileName = "file_name"
            case size
            case downloadURL = "download_url"
        }
    }
}

// MARK: - Share Subscription & Incremental Updates (/open/v1/share/*)

public struct QuarkShareUpdateListResponse: Decodable, Sendable {
    public let status: Int?
    public let errno: Int?
    public let reqID: String?
    public let data: UpdateListData?

    enum CodingKeys: String, CodingKey {
        case status
        case errno
        case reqID = "req_id"
        case data
    }

    public struct UpdateListData: Decodable, Sendable {
        public let total: Int?
        public let shareList: [QuarkShareSubscription]?

        enum CodingKeys: String, CodingKey {
            case total
            case shareList = "share_list"
        }
    }
}

public struct QuarkShareSubscription: Decodable, Sendable, Identifiable, Hashable {
    public let title: String
    public let pwdID: String
    public let stoken: String
    public let shareURL: String?
    public let size: Int64
    public let status: Int
    public let auditStatus: Int
    public let updatedAtText: String?
    public let lastFileUpdateAt: Int64
    public let fileUpdateCount: Int
    public let saveAsStatus: Int
    public let updateFiles: [QuarkShareIncUpdateFile]

    public var id: String { pwdID }

    /// 分享仍有效（未被取消；实测手机端 audit_status == 4 仍可正常展示与转存新增视频）
    public var isAvailable: Bool {
        status == 1
    }

    /// 归一化后的有效文件更新时间戳（毫秒）：
    /// 与手机端排序一致：优先使用 `last_file_update_at`（真正的新增文件上传时间，兼容 10 位秒 / 13 位毫秒），
    /// 缺失时再回退至 `update_files` 最大时间或 `updated_at` 字符串。
    public var effectiveUpdatedAtMillis: Int64 {
        if lastFileUpdateAt > 0 {
            return Self.normalizeToMillis(lastFileUpdateAt)
        }
        if let maxFileTS = updateFiles.map(\.updatedAt).filter({ $0 > 0 }).max() {
            return Self.normalizeToMillis(maxFileTS)
        }
        if let parsed = Self.parseDateString(updatedAtText) {
            return Int64(parsed.timeIntervalSince1970 * 1000.0)
        }
        return 0
    }

    public var effectiveUpdatedDate: Date? {
        let ms = effectiveUpdatedAtMillis
        guard ms > 0 else { return nil }
        return Date(timeIntervalSince1970: Double(ms) / 1000.0)
    }

    /// 更新时间是否在最近 N 天内（夸克服务端 inc_update_list 仅保留近期增量明细）。
    /// 若服务端明确返回了新增集数但未下发任何时间戳，则默认放行避免误吞新更新。
    public func isUpdatedWithinDays(_ days: Int, now: Date = Date()) -> Bool {
        guard let updatedDate = effectiveUpdatedDate else {
            return fileUpdateCount > 0 || !updateFiles.isEmpty
        }
        let cutoff = now.addingTimeInterval(-Double(days) * 86_400.0)
        return updatedDate >= cutoff
    }

    /// 有待同步的新增更新：有效分享且尚未转存 (save_as_status == 0)
    /// 注意：夸克开放平台对部分刚更新的订阅不会下发 `file_update_cnt` 字段（如仅更新了 `last_file_update_at` / `updated_at`），不能以 `fileUpdateCount > 0` 误杀。
    public var hasPendingUpdates: Bool {
        isAvailable && saveAsStatus == 0
    }

    private static func normalizeToMillis(_ ts: Int64) -> Int64 {
        // 10 位秒级时间戳（< 10^11）转为 13 位毫秒级
        ts < 100_000_000_000 ? ts * 1000 : ts
    }

    private static func parseDateString(_ raw: String?) -> Date? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        if let numeric = Int64(raw), numeric > 0 {
            return Date(timeIntervalSince1970: Double(normalizeToMillis(numeric)) / 1000.0)
        }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = iso.date(from: raw) { return d }
        iso.formatOptions = [.withInternetDateTime]
        if let d = iso.date(from: raw) { return d }

        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        for fmt in [
            "yyyy-MM-dd'T'HH:mm:ss.SSSZ",
            "yyyy-MM-dd'T'HH:mm:ssZ",
            "yyyy-MM-dd HH:mm:ss"
        ] {
            df.dateFormat = fmt
            if let d = df.date(from: raw) { return d }
        }
        return nil
    }

    /// 清理掉常见干扰符号后的展示片名
    public var displayTitle: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "未命名订阅" : trimmed
    }

    /// 适合用作网盘文件夹名的安全名称
    public var safeFolderName: String {
        let invalid = CharacterSet(charactersIn: "/\\:*?\"<>|\n\r\t")
        let cleaned = displayTitle.components(separatedBy: invalid).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let limited = String(cleaned.prefix(48)).trimmingCharacters(in: .whitespacesAndNewlines)
        return limited.isEmpty ? "订阅_\(pwdID.prefix(6))" : limited
    }

    enum CodingKeys: String, CodingKey {
        case title
        case pwdID = "pwd_id"
        case stoken
        case shareURL = "share_url"
        case size
        case status
        case auditStatus = "audit_status"
        case updatedAtText = "updated_at"
        case lastFileUpdateAt = "last_file_update_at"
        case fileUpdateCount = "file_update_cnt"
        case saveAsStatus = "save_as_status"
        case updateFiles = "update_files"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        title = (try? c.decode(String.self, forKey: .title)) ?? ""
        pwdID = (try? c.decode(String.self, forKey: .pwdID)) ?? UUID().uuidString
        stoken = (try? c.decode(String.self, forKey: .stoken)) ?? ""
        shareURL = try? c.decode(String.self, forKey: .shareURL)
        size = (try? c.decode(Int64.self, forKey: .size)) ?? 0
        status = (try? c.decode(Int.self, forKey: .status)) ?? 1
        auditStatus = (try? c.decode(Int.self, forKey: .auditStatus)) ?? 1
        updatedAtText = try? c.decode(String.self, forKey: .updatedAtText)
        lastFileUpdateAt = (try? c.decode(Int64.self, forKey: .lastFileUpdateAt)) ?? 0
        fileUpdateCount = (try? c.decode(Int.self, forKey: .fileUpdateCount)) ?? 0
        saveAsStatus = (try? c.decode(Int.self, forKey: .saveAsStatus)) ?? 0
        updateFiles = (try? c.decode([QuarkShareIncUpdateFile].self, forKey: .updateFiles)) ?? []
    }

    public init(
        title: String,
        pwdID: String,
        stoken: String,
        shareURL: String? = nil,
        size: Int64 = 0,
        status: Int = 1,
        auditStatus: Int = 1,
        updatedAtText: String? = nil,
        lastFileUpdateAt: Int64 = 0,
        fileUpdateCount: Int = 0,
        saveAsStatus: Int = 0,
        updateFiles: [QuarkShareIncUpdateFile] = []
    ) {
        self.title = title
        self.pwdID = pwdID
        self.stoken = stoken
        self.shareURL = shareURL
        self.size = size
        self.status = status
        self.auditStatus = auditStatus
        self.updatedAtText = updatedAtText
        self.lastFileUpdateAt = lastFileUpdateAt
        self.fileUpdateCount = fileUpdateCount
        self.saveAsStatus = saveAsStatus
        self.updateFiles = updateFiles
    }
}

public struct QuarkShareIncUpdateResponse: Decodable, Sendable {
    public let status: Int?
    public let errno: Int?
    public let data: IncUpdateData?

    public struct IncUpdateData: Decodable, Sendable {
        public let shareIncUpdate: ShareIncUpdatePayload?
        public let shareIncUpdate2: ShareIncUpdatePayload?
        public let directList: [QuarkShareIncUpdateFile]?
        public let fileList: [QuarkShareIncUpdateFile]?

        public var resolvedList: [QuarkShareIncUpdateFile] {
            if let list = shareIncUpdate?.list, !list.isEmpty { return list }
            if let list = shareIncUpdate2?.list, !list.isEmpty { return list }
            if let list = directList, !list.isEmpty { return list }
            if let list = fileList, !list.isEmpty { return list }
            return []
        }

        enum CodingKeys: String, CodingKey {
            case shareIncUpdate = "share_inc_update"
            case shareIncUpdate2 = "share_inc_update2"
            case directList = "list"
            case fileList = "file_list"
        }
    }

    public struct ShareIncUpdatePayload: Decodable, Sendable {
        public let total: Int?
        public let list: [QuarkShareIncUpdateFile]?
    }
}

public struct QuarkShareIncUpdateFile: Decodable, Sendable, Identifiable, Hashable {
    public let fid: String
    public let pdirFid: String
    public let fileName: String
    public let size: Int64
    public let updatedAt: Int64
    public let fileType: Int
    public let orderID: Int?
    public let thumbnailURL: String?
    public let shareFidToken: String?

    public var id: String { fid }

    public var fileExtension: String {
        (fileName as NSString).pathExtension.lowercased()
    }

    public var isDirectory: Bool {
        fileType == 0
    }

    private static let videoExtensions: Set<String> = [
        "mp4", "mkv", "mov", "m4v", "ts", "m2ts", "avi", "flv", "webm", "wmv", "rmvb", "mpg", "mpeg", "iso"
    ]
    private static let subtitleExtensions: Set<String> = [
        "srt", "ass", "ssa", "vtt", "sub"
    ]

    public var isVideo: Bool {
        !isDirectory && Self.videoExtensions.contains(fileExtension)
    }

    public var isSubtitle: Bool {
        !isDirectory && Self.subtitleExtensions.contains(fileExtension)
    }

    enum CodingKeys: String, CodingKey {
        case fid
        case pdirFid = "pdir_fid"
        case fileName = "file_name"
        case size
        case updatedAt = "updated_at"
        case fileType = "file_type"
        case orderID = "order_id"
        case thumbnailURL = "thumbnail"
        case shareFidToken = "share_fid_token"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        fid = (try? c.decode(String.self, forKey: .fid)) ?? UUID().uuidString
        pdirFid = (try? c.decode(String.self, forKey: .pdirFid)) ?? "0"
        fileName = (try? c.decode(String.self, forKey: .fileName)) ?? ""
        size = (try? c.decode(Int64.self, forKey: .size)) ?? 0
        updatedAt = (try? c.decode(Int64.self, forKey: .updatedAt)) ?? 0
        fileType = (try? c.decode(Int.self, forKey: .fileType)) ?? 1
        orderID = try? c.decode(Int.self, forKey: .orderID)
        thumbnailURL = try? c.decode(String.self, forKey: .thumbnailURL)
        shareFidToken = try? c.decode(String.self, forKey: .shareFidToken)
    }

    public init(
        fid: String,
        pdirFid: String = "0",
        fileName: String,
        size: Int64 = 0,
        updatedAt: Int64 = 0,
        fileType: Int = 1,
        orderID: Int? = nil,
        thumbnailURL: String? = nil,
        shareFidToken: String? = nil
    ) {
        self.fid = fid
        self.pdirFid = pdirFid
        self.fileName = fileName
        self.size = size
        self.updatedAt = updatedAt
        self.fileType = fileType
        self.orderID = orderID
        self.thumbnailURL = thumbnailURL
        self.shareFidToken = shareFidToken
    }
}

public struct QuarkShareSaveAsResponse: Decodable, Sendable {
    public let status: Int?
    public let errno: Int?
    public let data: SaveAsData?

    public struct SaveAsData: Decodable, Sendable {
        public let taskID: String?
        public let finish: Bool?
        public let saveAsTopFids: [String]?

        enum CodingKeys: String, CodingKey {
            case taskID = "task_id"
            case finish
            case saveAs = "save_as"
        }

        enum SaveAsKeys: String, CodingKey {
            case saveAsTopFids = "save_as_top_fids"
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            taskID = try? c.decode(String.self, forKey: .taskID)
            finish = try? c.decode(Bool.self, forKey: .finish)
            if let nested = try? c.nestedContainer(keyedBy: SaveAsKeys.self, forKey: .saveAs) {
                saveAsTopFids = try? nested.decode([String].self, forKey: .saveAsTopFids)
            } else {
                saveAsTopFids = nil
            }
        }

        public init(taskID: String?, finish: Bool? = nil, saveAsTopFids: [String]? = nil) {
            self.taskID = taskID
            self.finish = finish
            self.saveAsTopFids = saveAsTopFids
        }
    }
}

public struct QuarkTaskQueryResponse: Decodable, Sendable {
    public let status: Int?
    public let errno: Int?
    public let data: TaskData?

    public struct TaskData: Decodable, Sendable {
        public let taskID: String?
        public let status: Int?
        public let finished: Bool?
        public let message: String?
        public let saveAsTopFids: [String]?
        public let toPdirFid: String?

        public var isFinished: Bool {
            finished == true || status == 2
        }

        public var isFailed: Bool {
            status == 3
        }

        enum CodingKeys: String, CodingKey {
            case taskID = "task_id"
            case status
            case finished
            case message
            case saveAs = "save_as"
        }

        enum SaveAsKeys: String, CodingKey {
            case saveAsTopFids = "save_as_top_fids"
            case toPdirFid = "to_pdir_fid"
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            taskID = try? c.decode(String.self, forKey: .taskID)
            status = try? c.decode(Int.self, forKey: .status)
            finished = try? c.decode(Bool.self, forKey: .finished)
            message = try? c.decode(String.self, forKey: .message)
            if let nested = try? c.nestedContainer(keyedBy: SaveAsKeys.self, forKey: .saveAs) {
                saveAsTopFids = try? nested.decode([String].self, forKey: .saveAsTopFids)
                toPdirFid = try? nested.decode(String.self, forKey: .toPdirFid)
            } else {
                saveAsTopFids = nil
                toPdirFid = nil
            }
        }

        public init(
            taskID: String? = nil,
            status: Int? = 2,
            finished: Bool? = true,
            message: String? = nil,
            saveAsTopFids: [String]? = nil,
            toPdirFid: String? = nil
        ) {
            self.taskID = taskID
            self.status = status
            self.finished = finished
            self.message = message
            self.saveAsTopFids = saveAsTopFids
            self.toPdirFid = toPdirFid
        }
    }
}

public struct QuarkCreateFolderResponse: Decodable, Sendable {
    public let status: Int?
    public let errno: Int?
    public let data: FolderData?

    public struct FolderData: Decodable, Sendable {
        public let fid: String?
    }
}
