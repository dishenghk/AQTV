import Foundation

/// 夸克网盘 TV 端异步 API 客户端（线程安全 actor，内置签名与 Token 过期自动续期重试）
public actor QuarkAPIClient {
    private let session: URLSession
    private let keychain: KeychainStore

    private var deviceID: String
    private var accessToken: String
    private var refreshToken: String
    private var isDemoMode: Bool = false
    private var activeRefreshTask: Task<Void, Error>?

    public init(keychain: KeychainStore = .shared, session: URLSession = .shared) {
        self.keychain = keychain
        self.session = session

        if let savedDeviceID = keychain.get(key: .deviceID), !savedDeviceID.isEmpty {
            self.deviceID = savedDeviceID
        } else {
            let newID = QuarkSigner.generateDeviceID()
            keychain.set(newID, forKey: .deviceID)
            self.deviceID = newID
        }

        self.accessToken = keychain.get(key: .accessToken) ?? ""
        self.refreshToken = keychain.get(key: .refreshToken) ?? ""
    }

    // MARK: - Session State

    public func hasStoredCredentials() -> Bool {
        !refreshToken.isEmpty || !accessToken.isEmpty
    }

    public func setDemoMode(_ enabled: Bool) {
        isDemoMode = enabled
    }

    public func isInDemoMode() -> Bool {
        isDemoMode
    }

    public func clearCredentials() {
        isDemoMode = false
        accessToken = ""
        refreshToken = ""
        keychain.delete(key: .accessToken)
        keychain.delete(key: .refreshToken)
    }

    // MARK: - OAuth QR Login Flow

    /// 1. 获取扫码登录二维码（Base64 JPEG + query_token）
    public func requestLoginQRCode() async throws -> QuarkQRAuthorizeResponse {
        let extra: [String: String] = [
            "auth_type": "code",
            "client_id": QuarkAPIConfig.clientID,
            "scope": "netdisk",
            "qrcode": "1",
            "qr_width": "460",
            "qr_height": "460"
        ]
        return try await performSignedRequest(
            pathname: "/oauth/authorize",
            method: "GET",
            extraQuery: extra,
            allowRefreshRetry: false
        )
    }

    /// 2. 轮询扫码结果，返回授权 code（若尚未扫码返回 nil）
    public func pollLoginCode(queryToken: String) async throws -> String? {
        let extra: [String: String] = [
            "client_id": QuarkAPIConfig.clientID,
            "scope": "netdisk",
            "query_token": queryToken
        ]
        let resp: QuarkOAuthCodeResponse = try await performSignedRequest(
            pathname: "/oauth/code",
            method: "GET",
            extraQuery: extra,
            allowRefreshRetry: false,
            ignoreAPIError: true
        )

        if let code = resp.code, !code.isEmpty {
            return code
        }

        let info = (resp.errorInfo ?? "").lowercased()
        if info.contains("expired") || info.contains("过期") {
            throw QuarkAPIError.qrCodeExpired
        }
        return nil
    }

    /// 3. 通过授权 code 或 refresh_token 换取 access_token + refresh_token
    public func exchangeToken(codeOrRefreshToken: String, isRefresh: Bool) async throws {
        let pathname = "/token"
        let sig = QuarkSigner.sign(method: "POST", pathname: pathname, deviceID: deviceID)
        guard let url = URL(string: QuarkAPIConfig.tokenHost + pathname) else {
            throw QuarkAPIError.invalidURL
        }

        var body: [String: String] = [
            "req_id": sig.reqID,
            "app_ver": QuarkAPIConfig.appVer,
            "device_id": deviceID,
            "device_brand": QuarkAPIConfig.deviceBrand,
            "platform": QuarkAPIConfig.platform,
            "device_name": QuarkAPIConfig.deviceName,
            "device_model": QuarkAPIConfig.deviceModel,
            "build_device": QuarkAPIConfig.buildDevice,
            "build_product": QuarkAPIConfig.buildProduct,
            "device_gpu": QuarkAPIConfig.deviceGPU,
            "activity_rect": QuarkAPIConfig.activityRect,
            "channel": QuarkAPIConfig.channel
        ]
        if isRefresh {
            body["refresh_token"] = codeOrRefreshToken
        } else {
            body["code"] = codeOrRefreshToken
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(QuarkAPIConfig.userAgent, forHTTPHeaderField: "User-Agent")
        request.httpBody = try JSONEncoder().encode(body)
        request.timeoutInterval = 15

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? -1
            throw QuarkAPIError.httpError(code, "Token 交换失败")
        }

        let decoded = try JSONDecoder().decode(QuarkTokenExchangeResponse.self, from: data)
        guard decoded.code == 200, let tokenData = decoded.data,
              let newAccess = tokenData.accessToken, !newAccess.isEmpty else {
            let msg = decoded.data?.errorInfo ?? decoded.message ?? "获取登录凭证失败"
            throw QuarkAPIError.apiError(code: decoded.code ?? -1, message: msg)
        }

        self.accessToken = newAccess
        keychain.set(newAccess, forKey: .accessToken)

        if let newRefresh = tokenData.refreshToken, !newRefresh.isEmpty {
            self.refreshToken = newRefresh
            keychain.set(newRefresh, forKey: .refreshToken)
        }
    }

    /// Single-flight 刷新 Token，避免首页并发请求同时触发多次 /token 交换
    public func refreshAccessTokenIfNeeded() async throws {
        if let existing = activeRefreshTask {
            try await existing.value
            return
        }
        guard !refreshToken.isEmpty else {
            throw QuarkAPIError.tokenExpired
        }
        let currentRefresh = refreshToken
        let task = Task {
            try await self.exchangeToken(codeOrRefreshToken: currentRefresh, isRefresh: true)
        }
        activeRefreshTask = task
        defer { activeRefreshTask = nil }
        try await task.value
    }

    // MARK: - User Profile

    public func fetchUserInfo() async throws -> QuarkUserProfile {
        if isDemoMode {
            return DemoCatalog.profile
        }
        if accessToken.isEmpty && !refreshToken.isEmpty {
            try await refreshAccessTokenIfNeeded()
        }
        let resp: QuarkUserInfoResponse = try await performSignedRequest(
            pathname: "/user",
            method: "GET",
            extraQuery: ["method": "user_info"],
            allowRefreshRetry: true
        )
        return resp.data ?? QuarkUserProfile(nickname: "夸克用户")
    }

    // MARK: - File Listing

    public func listFiles(
        parentFid: String = "0",
        orderBy: QuarkSortField = .updatedAt,
        descending: Bool = true,
        category: QuarkFileCategory = .all,
        listAll: Bool = false,
        pageIndex: Int = 0,
        pageSize: Int = 100
    ) async throws -> (files: [QuarkFileItem], totalCount: Int64) {
        if isDemoMode {
            let files = DemoCatalog.listFiles(parentFid: parentFid, category: category, listAll: listAll)
            return (files, Int64(files.count))
        }

        let extra: [String: String] = [
            "method": "list",
            "parent_fid": parentFid,
            "order_by": orderBy.rawValue,
            "desc": descending ? "1" : "0",
            "category": category.queryValue,
            "source": "",
            "ex_source": "",
            "list_all": listAll ? "1" : "0",
            "page_size": String(pageSize),
            "page_index": String(pageIndex)
        ]

        let resp: QuarkFileListResponse = try await performSignedRequest(
            pathname: "/file",
            method: "GET",
            extraQuery: extra,
            allowRefreshRetry: true
        )
        return (resp.data?.files ?? [], resp.data?.totalCount ?? 0)
    }

    // MARK: - Streaming & Download Links

    /// 获取多清晰度流媒体播放列表（含 4K / 2K / 超清 / 杜比视界 / 上次播放进度）
    public func fetchStreamingInfo(fid: String) async throws -> QuarkStreamingResponse.StreamingData {
        if isDemoMode {
            return DemoCatalog.streamingData(for: fid)
        }

        let extra: [String: String] = [
            "method": "streaming",
            "group_by": "source",
            "fid": fid,
            "resolution": QuarkAPIConfig.supportedResolutions,
            "support": QuarkAPIConfig.supportedFeatures
        ]
        let resp: QuarkStreamingResponse = try await performSignedRequest(
            pathname: "/file",
            method: "GET",
            extraQuery: extra,
            allowRefreshRetry: true
        )
        guard let data = resp.data else {
            throw QuarkAPIError.emptyStream
        }
        return data
    }

    /// 获取原画视频 / 音频 / 图片 / 外挂字幕直链
    public func fetchDownloadURL(fid: String) async throws -> URL {
        if isDemoMode {
            return DemoCatalog.downloadURL(for: fid)
        }

        let extra: [String: String] = [
            "method": "download",
            "group_by": "source",
            "fid": fid,
            "resolution": QuarkAPIConfig.supportedResolutions,
            "support": QuarkAPIConfig.supportedFeatures
        ]
        let resp: QuarkDownloadResponse = try await performSignedRequest(
            pathname: "/file",
            method: "GET",
            extraQuery: extra,
            allowRefreshRetry: true
        )
        guard let raw = resp.data?.downloadURL, let url = URL(string: raw) else {
            throw QuarkAPIError.emptyStream
        }
        return url
    }

    /// 下载外挂字幕文本内容
    public func fetchTextContent(from url: URL) async throws -> String {
        var req = URLRequest(url: url)
        for (k, v) in QuarkAPIConfig.mediaHTTPHeaders {
            req.setValue(v, forHTTPHeaderField: k)
        }
        req.timeoutInterval = 15
        let (data, _) = try await session.data(for: req)
        if let utf8 = String(data: data, encoding: .utf8) {
            return utf8
        }
        let gbkEncoding = CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
        )
        if let gbk = String(data: data, encoding: String.Encoding(rawValue: gbkEncoding)) {
            return gbk
        }
        return String(decoding: data, as: UTF8.self)
    }

    /// 扫描当前目录及常见字幕子目录（Subs / Subtitles / 字幕）中的外挂字幕文件
    public func discoverSubtitles(parentFid: String, existingSiblings: [QuarkFileItem]) async -> [QuarkFileItem] {
        if isDemoMode {
            return existingSiblings.filter { $0.isPlayableExternalSubtitle }
        }
        var items = existingSiblings
        if items.isEmpty && !parentFid.isEmpty {
            if let res = try? await listFiles(parentFid: parentFid, pageSize: 100) {
                items = res.files
            }
        }
        var subs = items.filter { $0.isPlayableExternalSubtitle }
        let subFolderNames: Set<String> = ["subs", "subtitles", "subtitle", "sub", "字幕"]
        let subFolders = items.filter { $0.isDirectory && subFolderNames.contains($0.filename.lowercased()) }
        for folder in subFolders.prefix(2) {
            if let res = try? await listFiles(parentFid: folder.fid, pageSize: 60) {
                subs.append(contentsOf: res.files.filter { $0.isPlayableExternalSubtitle })
            }
        }
        var seen = Set<String>()
        return subs.filter { seen.insert($0.fid).inserted }
    }

    // MARK: - Share Subscriptions (/open/v1/share/*)

    /// 拉取当前账号下的全部订阅 / 追更记录（直接复用 TV 端 OAuth access_token）
    public func fetchShareUpdateList(pageSize: Int = 50) async throws -> [QuarkShareSubscription] {
        if isDemoMode {
            return DemoCatalog.subscriptions
        }
        if accessToken.isEmpty && !refreshToken.isEmpty {
            try await refreshAccessTokenIfNeeded()
        }
        let payload: [String: Any] = [
            "share_read_statues": [0, 1],
            "fetch_update_files": 1,
            "page_size": pageSize,
            "fetch_total": 1,
            "fetch_max_file_update_pos": 1
        ]
        let body = try JSONSerialization.data(withJSONObject: payload)
        let resp: QuarkShareUpdateListResponse = try await performSignedRequest(
            pathname: "/open/v1/share/update_list",
            method: "POST",
            extraQuery: [
                "fetch_update_files": "1",
                "fetch_total": "1",
                "fetch_max_file_update_pos": "1"
            ],
            jsonBody: body,
            allowRefreshRetry: true
        )
        return resp.data?.shareList ?? []
    }

    /// 拉取某条订阅的增量新增文件列表（含 fid、文件名、大小与视频缩略图）
    public func fetchShareIncUpdateList(
        pwdID: String,
        stoken: String,
        pageSize: Int = 50
    ) async throws -> [QuarkShareIncUpdateFile] {
        if isDemoMode {
            return DemoCatalog.incUpdates(for: pwdID)
        }
        let payload: [String: Any] = [
            "pwd_id": pwdID,
            "stoken": stoken,
            "page": 1,
            "page_size": pageSize,
            "fetch_total": 1,
            "fetch_all": 1
        ]
        let body = try JSONSerialization.data(withJSONObject: payload)
        let resp: QuarkShareIncUpdateResponse = try await performSignedRequest(
            pathname: "/open/v1/share/inc_update_list",
            method: "POST",
            extraQuery: ["page": "1", "page_size": "\(pageSize)"],
            jsonBody: body,
            allowRefreshRetry: true
        )
        return resp.data?.resolvedList ?? []
    }

    /// 将订阅新增文件转存到指定网盘目录
    public func saveShareFilesToDrive(
        pwdID: String,
        stoken: String,
        files: [QuarkShareIncUpdateFile],
        targetParentFid: String
    ) async throws -> QuarkShareSaveAsResponse.SaveAsData {
        if isDemoMode {
            try? await Task.sleep(nanoseconds: 700_000_000)
            return QuarkShareSaveAsResponse.SaveAsData(
                taskID: "demo_task_\(pwdID)",
                finish: true,
                saveAsTopFids: [DemoCatalog.seriesItems.first?.fid ?? "demo_ep_1"]
            )
        }

        let fidList = files.map(\.fid)
        guard !fidList.isEmpty else {
            throw QuarkAPIError.apiError(code: -1, message: "未获取到本次新增文件列表，已中止转存以避免全量重复保存")
        }
        let fidTokens = files.compactMap(\.shareFidToken)
        let shareParentFid = files.first?.pdirFid ?? "0"

        var payload: [String: Any] = [
            "pwd_id": pwdID,
            "stoken": stoken,
            "to_pdir_fid": targetParentFid,
            "pdir_fid": shareParentFid,
            "fid_list": fidList,
            "save_all": false
        ]
        if fidTokens.count == fidList.count && !fidTokens.isEmpty {
            payload["fid_token_list"] = fidTokens
        }

        let body = try JSONSerialization.data(withJSONObject: payload)
        let resp: QuarkShareSaveAsResponse = try await performSignedRequest(
            pathname: "/open/v1/share/saveas",
            method: "POST",
            extraQuery: [:],
            jsonBody: body,
            allowRefreshRetry: true
        )
        guard let data = resp.data else {
            throw QuarkAPIError.apiError(code: resp.errno ?? -1, message: "转存任务创建失败")
        }
        return data
    }

    /// 轮询异步转存任务状态（TV 端开放平台白名单路径：POST /open/v1/task/query）
    public func queryTaskStatus(taskID: String, retryIndex: Int = 0) async throws -> QuarkTaskQueryResponse.TaskData {
        if isDemoMode {
            return QuarkTaskQueryResponse.TaskData(
                taskID: taskID,
                status: 2,
                finished: true,
                saveAsTopFids: [DemoCatalog.seriesItems.first?.fid ?? "demo_ep_1"],
                toPdirFid: "demo_dir_series"
            )
        }
        let payload: [String: Any] = [
            "task_id": taskID,
            "retry_index": retryIndex
        ]
        let body = try JSONSerialization.data(withJSONObject: payload)
        let resp: QuarkTaskQueryResponse = try await performSignedRequest(
            pathname: "/open/v1/task/query",
            method: "POST",
            extraQuery: [:],
            jsonBody: body,
            allowRefreshRetry: true
        )
        return resp.data ?? QuarkTaskQueryResponse.TaskData(taskID: taskID, status: 0, finished: false)
    }

    /// 解析订阅更新的目标保存目录：
    /// 1. 优先自动匹配网盘根目录或「来自：分享」/「夸克订阅」中已存在的同名剧集目录（与手机端更新到原转存目录一致）
    /// 2. 未找到时，使用开放平台真实建目录接口 `POST /open/v1/dir` 在「来自：分享」下自动创建剧集子目录
    /// 3. 绝不静默把零散视频文件倾倒进根目录
    public func ensureSubscriptionFolder(title: String) async -> (fid: String, displayPath: String) {
        if isDemoMode {
            return ("demo_dir_series", "/来自：分享/\(title)")
        }

        let normalizedTarget = Self.normalizeFolderMatchKey(title)
        let rootFolders = ((try? await listFiles(parentFid: "0", pageSize: 100))?.files ?? []).filter(\.isDirectory)

        // 1. 检查根目录是否已有该订阅的同名文件夹
        if let directMatch = rootFolders.first(where: { Self.folderMatches($0.filename, targetRaw: title, targetNorm: normalizedTarget) }) {
            return (directMatch.fid, "/\(directMatch.filename)")
        }

        // 2. 检查「来自：分享」与「夸克订阅」内部是否已有历史转存的同名剧集文件夹
        let containerCandidates = rootFolders.filter {
            $0.filename == "来自：分享" || $0.filename == "来自:分享" || $0.filename == "夸克订阅"
        }
        for container in containerCandidates {
            let subFolders = ((try? await listFiles(parentFid: container.fid, pageSize: 100))?.files ?? []).filter(\.isDirectory)
            if let existing = subFolders.first(where: { Self.folderMatches($0.filename, targetRaw: title, targetNorm: normalizedTarget) }) {
                return (existing.fid, "/\(container.filename)/\(existing.filename)")
            }
        }

        // 3. 未命中历史目录：优先在已有「来自：分享」下建子目录，否则先建「来自：分享」再建子目录
        let parentContainer: (fid: String, name: String)?
        if let shareRoot = containerCandidates.first {
            parentContainer = (shareRoot.fid, shareRoot.filename)
        } else if let createdRoot = await createDirViaOpenAPI(dirPath: "来自：分享", parentFid: nil) {
            parentContainer = (createdRoot, "来自：分享")
        } else {
            parentContainer = nil
        }

        if let parent = parentContainer {
            if let showFid = await createDirViaOpenAPI(dirPath: title, parentFid: parent.fid) {
                return (showFid, "/\(parent.name)/\(title)")
            }
            return (parent.fid, "/\(parent.name)")
        }

        if let showAtRoot = await createDirViaOpenAPI(dirPath: title, parentFid: nil) {
            return (showAtRoot, "/\(title)")
        }
        return ("0", "/根目录")
    }

    private func createDirViaOpenAPI(dirPath: String, parentFid: String?) async -> String? {
        var payload: [String: Any] = ["dir_path": dirPath]
        if let parentFid, !parentFid.isEmpty, parentFid != "0" {
            payload["pdir_fid"] = parentFid
        }
        guard let body = try? JSONSerialization.data(withJSONObject: payload),
              let resp: QuarkCreateFolderResponse = try? await performSignedRequest(
                  pathname: "/open/v1/dir",
                  method: "POST",
                  extraQuery: [:],
                  jsonBody: body,
                  allowRefreshRetry: true
              ),
              let fid = resp.data?.fid, !fid.isEmpty else {
            return nil
        }
        return fid
    }

    private static func normalizeFolderMatchKey(_ raw: String) -> String {
        raw.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .joined()
    }

    private static func folderMatches(_ folderName: String, targetRaw: String, targetNorm: String) -> Bool {
        if folderName.caseInsensitiveCompare(targetRaw) == .orderedSame {
            return true
        }
        let folderNorm = normalizeFolderMatchKey(folderName)
        guard !folderNorm.isEmpty, !targetNorm.isEmpty else { return false }
        return folderNorm == targetNorm
    }

    // MARK: - Core Signed Request Engine

    private func performSignedRequest<T: Decodable>(
        pathname: String,
        method: String,
        extraQuery: [String: String],
        jsonBody: Data? = nil,
        allowRefreshRetry: Bool,
        ignoreAPIError: Bool = false
    ) async throws -> T {
        let sig = QuarkSigner.sign(method: method, pathname: pathname, deviceID: deviceID)

        var components = URLComponents(string: QuarkAPIConfig.apiHost + pathname)
        var queryItems: [URLQueryItem] = [
            URLQueryItem(name: "req_id", value: sig.reqID),
            URLQueryItem(name: "access_token", value: accessToken),
            URLQueryItem(name: "app_ver", value: QuarkAPIConfig.appVer),
            URLQueryItem(name: "device_id", value: deviceID),
            URLQueryItem(name: "device_brand", value: QuarkAPIConfig.deviceBrand),
            URLQueryItem(name: "platform", value: QuarkAPIConfig.platform),
            URLQueryItem(name: "device_name", value: QuarkAPIConfig.deviceName),
            URLQueryItem(name: "device_model", value: QuarkAPIConfig.deviceModel),
            URLQueryItem(name: "build_device", value: QuarkAPIConfig.buildDevice),
            URLQueryItem(name: "build_product", value: QuarkAPIConfig.buildProduct),
            URLQueryItem(name: "device_gpu", value: QuarkAPIConfig.deviceGPU),
            URLQueryItem(name: "activity_rect", value: QuarkAPIConfig.activityRect),
            URLQueryItem(name: "channel", value: QuarkAPIConfig.channel)
        ]
        for (k, v) in extraQuery {
            queryItems.append(URLQueryItem(name: k, value: v))
        }
        components?.queryItems = queryItems

        guard let url = components?.url else {
            throw QuarkAPIError.invalidURL
        }

        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        request.setValue(QuarkAPIConfig.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(sig.timestamp, forHTTPHeaderField: "x-pan-tm")
        request.setValue(sig.xPanToken, forHTTPHeaderField: "x-pan-token")
        request.setValue(QuarkAPIConfig.clientID, forHTTPHeaderField: "x-pan-client-id")
        if let jsonBody {
            request.httpBody = jsonBody
            request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        }
        request.timeoutInterval = 15

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw QuarkAPIError.networkError(error.localizedDescription)
        }

        let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0

        if let errResp = try? JSONDecoder().decode(QuarkAPIErrorResponse.self, from: data) {
            let errLower = (errResp.errorInfo ?? "").lowercased()
            let looksLikePermissionDeny =
                errLower.contains("无权限") ||
                errLower.contains("permission") ||
                errLower.contains("not allowed") ||
                errLower.contains("forbidden")
            let isTokenInvalid = !looksLikePermissionDeny && (
                (errResp.status == -1 && errResp.errno == 11001) ||
                (errResp.status == -1 && errResp.errno == 10001 && (errLower.contains("token") || errLower.contains("登录") || errLower.contains("过期") || errLower.isEmpty)) ||
                errLower.contains("access token") ||
                errLower.contains("access_token") ||
                errLower.contains("token无效") ||
                errLower.contains("token 无效")
            )

            if isTokenInvalid {
                if allowRefreshRetry && !refreshToken.isEmpty {
                    try await refreshAccessTokenIfNeeded()
                    return try await performSignedRequest(
                        pathname: pathname,
                        method: method,
                        extraQuery: extraQuery,
                        jsonBody: jsonBody,
                        allowRefreshRetry: false,
                        ignoreAPIError: ignoreAPIError
                    )
                } else if !ignoreAPIError {
                    throw QuarkAPIError.tokenExpired
                }
            }

            if !ignoreAPIError,
               ((errResp.status ?? 0) >= 400 || (errResp.errno ?? 0) != 0) {
                throw QuarkAPIError.apiError(
                    code: errResp.errno ?? errResp.status ?? -1,
                    message: errResp.errorInfo ?? "请求失败"
                )
            }
        }

        if statusCode >= 400 && !ignoreAPIError {
            throw QuarkAPIError.httpError(statusCode, "服务器返回错误")
        }

        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw QuarkAPIError.decodingError(error.localizedDescription)
        }
    }
}

// MARK: - Demo Catalog (Offline / Simulator Showcase with Official Apple HLS Test Streams)

public enum DemoCatalog {
    public static let profile = QuarkUserProfile(
        nickname: "Apple TV 体验账号",
        avatarURL: nil,
        isVIP: true,
        vipLevelName: "超级会员 SVIP",
        usedCapacity: 1_840_000_000_000,
        totalCapacity: 6_000_000_000_000
    )

    private static let nowMs = Int64(Date().timeIntervalSince1970 * 1000)

    public static let rootItems: [QuarkFileItem] = [
        QuarkFileItem(fid: "demo_dir_movies", parentFid: "0", category: 0, filename: "4K 蓝光电影库", size: 0, isdir: 1, updatedAt: nowMs - 3600_000),
        QuarkFileItem(fid: "demo_dir_series", parentFid: "0", category: 0, filename: "科幻剧集 · 杜比视界", size: 0, isdir: 1, updatedAt: nowMs - 7200_000),
        QuarkFileItem(fid: "demo_dir_music", parentFid: "0", category: 0, filename: "无损音乐收藏", size: 0, isdir: 1, updatedAt: nowMs - 14_400_000),
        QuarkFileItem(fid: "demo_dir_photos", parentFid: "0", category: 0, filename: "家庭相册 2026", size: 0, isdir: 1, updatedAt: nowMs - 28_800_000),
        QuarkFileItem(fid: "demo_vid_bipbop", parentFid: "0", category: 1, filename: "银翼极光.2026.2160p.DV.HEVC.mp4", size: 2_450_000_000, fileType: "mp4", isdir: 0, duration: 1800, updatedAt: nowMs - 1800_000)
    ]

    public static let movieItems: [QuarkFileItem] = [
        QuarkFileItem(fid: "demo_vid_1", parentFid: "demo_dir_movies", category: 1, filename: "星际漫游.2026.2160p.DV.HEVC.mp4", size: 18_500_000_000, fileType: "mp4", isdir: 0, duration: 7620, updatedAt: nowMs - 500_000),
        QuarkFileItem(fid: "demo_vid_2", parentFid: "demo_dir_movies", category: 1, filename: "深海奇观.4K.HDR10.60fps.mkv", size: 12_300_000_000, fileType: "mkv", isdir: 0, duration: 5400, updatedAt: nowMs - 900_000),
        QuarkFileItem(fid: "demo_sub_1", parentFid: "demo_dir_movies", category: 4, filename: "星际漫游.2026.2160p.DV.HEVC.srt", size: 48_200, fileType: "srt", isdir: 0, updatedAt: nowMs - 500_000)
    ]

    public static let seriesItems: [QuarkFileItem] = [
        QuarkFileItem(fid: "demo_ep_1", parentFid: "demo_dir_series", category: 1, filename: "S01E01.启程.2160p.mp4", size: 4_200_000_000, fileType: "mp4", isdir: 0, duration: 2880, updatedAt: nowMs - 1_200_000),
        QuarkFileItem(fid: "demo_ep_2", parentFid: "demo_dir_series", category: 1, filename: "S01E02.星门.2160p.mp4", size: 4_350_000_000, fileType: "mp4", isdir: 0, duration: 2940, updatedAt: nowMs - 1_100_000),
        QuarkFileItem(fid: "demo_ep_3", parentFid: "demo_dir_series", category: 1, filename: "S01E03.回响.2160p.mp4", size: 4_120_000_000, fileType: "mp4", isdir: 0, duration: 2760, updatedAt: nowMs - 1_000_000)
    ]

    public static let musicItems: [QuarkFileItem] = [
        QuarkFileItem(fid: "demo_aud_1", parentFid: "demo_dir_music", category: 2, filename: "01. 午夜交响曲 (Hi-Res).m4a", size: 42_000_000, fileType: "m4a", isdir: 0, duration: 264, updatedAt: nowMs - 2_000_000),
        QuarkFileItem(fid: "demo_aud_2", parentFid: "demo_dir_music", category: 2, filename: "02. 极光之夜.m4a", size: 38_000_000, fileType: "m4a", isdir: 0, duration: 238, updatedAt: nowMs - 2_100_000)
    ]

    public static func listFiles(parentFid: String, category: QuarkFileCategory, listAll: Bool) -> [QuarkFileItem] {
        let pool: [QuarkFileItem]
        if listAll {
            pool = rootItems + movieItems + seriesItems + musicItems
        } else {
            switch parentFid {
            case "demo_dir_movies": pool = movieItems
            case "demo_dir_series": pool = seriesItems
            case "demo_dir_music": pool = musicItems
            case "demo_dir_photos": pool = []
            default: pool = rootItems
            }
        }
        if category == .all {
            return listAll ? pool.filter { !$0.isDirectory } : pool
        }
        return pool.filter { $0.category == category.rawValue }
    }

    public static func streamingData(for fid: String) -> QuarkStreamingResponse.StreamingData {
        // Apple 官方公开的 HLS 测试流，用于演示模式真机/模拟器直接解码播放
        let hls4K = "https://devstreaming-cdn.apple.com/videos/streaming/examples/img_bipbop_adv_example_fmp4/master.m3u8"
        let hls1080 = "https://devstreaming-cdn.apple.com/videos/streaming/examples/bipbop_16x9/bipbop_16x9_variant.m3u8"
        return QuarkStreamingResponse.StreamingData(
            defaultResolution: "4k",
            lastPlayTime: 0,
            videoInfo: [
                QuarkVideoStreamInfo(resolution: "4k", duration: 1800, size: 2_450_000_000, format: "m3u8", width: 3840, height: 2160, url: hls4K, bitrate: 15000),
                QuarkVideoStreamInfo(resolution: "super", duration: 1800, size: 1_200_000_000, format: "m3u8", width: 1920, height: 1080, url: hls1080, bitrate: 6000)
            ]
        )
    }

    public static func downloadURL(for fid: String) -> URL {
        URL(string: "https://media.w3.org/2010/05/sintel/trailer.mp4")!
    }

    public static let subscriptions: [QuarkShareSubscription] = [
        QuarkShareSubscription(
            title: "星际漫游 · 第一季 4K 杜比视界",
            pwdID: "demo_sub_1",
            stoken: "demo_stoken_1",
            size: 18_420_000_000,
            status: 1,
            auditStatus: 1,
            lastFileUpdateAt: nowMs - 1_800_000,
            fileUpdateCount: 2,
            saveAsStatus: 0
        ),
        QuarkShareSubscription(
            title: "凡人修仙传 · 4K 60fps 持续更新",
            pwdID: "demo_sub_2",
            stoken: "demo_stoken_2",
            size: 46_740_000_000,
            status: 1,
            auditStatus: 1,
            lastFileUpdateAt: nowMs - 7_200_000,
            fileUpdateCount: 1,
            saveAsStatus: 0
        ),
        QuarkShareSubscription(
            title: "地球脉动 III · 蓝光原盘合集",
            pwdID: "demo_sub_3",
            stoken: "demo_stoken_3",
            size: 62_100_000_000,
            status: 1,
            auditStatus: 1,
            lastFileUpdateAt: nowMs - 86_400_000,
            fileUpdateCount: 0,
            saveAsStatus: 1
        )
    ]

    public static func incUpdates(for pwdID: String) -> [QuarkShareIncUpdateFile] {
        switch pwdID {
        case "demo_sub_1":
            return [
                QuarkShareIncUpdateFile(fid: "demo_inc_1", pdirFid: "demo_pdir_1", fileName: "S01E03.回响.2160p.DV.mkv", size: 4_120_000_000, updatedAt: nowMs - 1_800_000),
                QuarkShareIncUpdateFile(fid: "demo_inc_2", pdirFid: "demo_pdir_1", fileName: "S01E02.星门.2160p.DV.mkv", size: 4_350_000_000, updatedAt: nowMs - 5_400_000)
            ]
        case "demo_sub_2":
            return [
                QuarkShareIncUpdateFile(fid: "demo_inc_3", pdirFid: "demo_pdir_2", fileName: "第128集.4K.60fps.mkv", size: 1_250_000_000, updatedAt: nowMs - 7_200_000)
            ]
        default:
            return []
        }
    }
}
