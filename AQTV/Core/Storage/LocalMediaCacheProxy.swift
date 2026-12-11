import Foundation
import Network

/// 本地回环 HTTP 媒体缓存代理（`127.0.0.1:<port>`）：
/// - HLS（`.m3u8`）：实时拉取最新播放列表并重写子清单、分片（`.ts`/`.m4s`）、`EXT-X-MAP`、`EXT-X-KEY`、`EXT-X-MEDIA` 指向本地代理；
///   分片以去签名的稳定 Key 查询 `MediaDiskCacheManager`，退出重进即使夸克重新签发链接仍 100% 命中磁盘缓存。
/// - 原画直链（MP4/MKV/MOV）：完整透传 `Range` 请求，对分块请求（<= 16 MB）按 Range 稳定键落盘缓存，超大直通不阻塞。
public final class LocalMediaCacheProxy: @unchecked Sendable {
    public static let shared = LocalMediaCacheProxy()

    private struct ProxySession {
        let id: String
        let remoteURL: URL
        let namespace: String
        let fid: String
        let title: String
        let resolution: String
        let headers: [String: String]
        let createdAt: Date
    }

    private let cacheManager: MediaDiskCacheManager
    private let stateQueue = DispatchQueue(label: "com.aqtv.local-cache-proxy.state")
    private let networkQueue = DispatchQueue(label: "com.aqtv.local-cache-proxy.net", attributes: .concurrent)
    private let urlSession: URLSession

    private var listener: NWListener?
    private var listeningPort: UInt16?
    private var sessions: [String: ProxySession] = [:]

    /// 单个 Range 请求允许落盘的最大字节数（16 MB），避免单次整文件下载撑爆内存
    private let maxCacheableSingleResponseBytes: Int64 = 16 * 1024 * 1024

    public init(cacheManager: MediaDiskCacheManager = .shared) {
        self.cacheManager = cacheManager
        let config = URLSessionConfiguration.ephemeral
        config.httpMaximumConnectionsPerHost = 6
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 120
        config.urlCache = nil
        self.urlSession = URLSession(configuration: config)
    }

    deinit {
        stop()
    }

    // MARK: - Lifecycle

    @discardableResult
    public func startIfNeeded() -> UInt16? {
        if let existing = stateQueue.sync(execute: { listeningPort }) {
            return existing
        }

        let semaphore = DispatchSemaphore(value: 0)
        var resolvedPort: UInt16?

        stateQueue.sync {
            if let existing = self.listeningPort {
                resolvedPort = existing
                semaphore.signal()
                return
            }

            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: .any)

            guard let newListener = try? NWListener(using: params) else {
                semaphore.signal()
                return
            }

            newListener.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    if let port = newListener.port?.rawValue {
                        self.stateQueue.async {
                            self.listeningPort = port
                            resolvedPort = port
                            semaphore.signal()
                        }
                    } else {
                        semaphore.signal()
                    }
                case .failed, .cancelled:
                    self.stateQueue.async {
                        self.listeningPort = nil
                        self.listener = nil
                    }
                    semaphore.signal()
                default:
                    break
                }
            }

            newListener.newConnectionHandler = { [weak self] connection in
                self?.handleConnection(connection)
            }

            self.listener = newListener
            newListener.start(queue: networkQueue)
        }

        _ = semaphore.wait(timeout: .now() + 2.0)
        return stateQueue.sync { listeningPort }
    }

    public func stop() {
        stateQueue.sync {
            listener?.cancel()
            listener = nil
            listeningPort = nil
            sessions.removeAll()
        }
    }

    // MARK: - Public URL Wrapping

    /// 为指定远端播放地址生成本地缓存代理 URL；
    /// - 仅对 HLS 流（`.m3u8` / 转码流）启用分片落盘代理（每片 2~10MB，退出重进秒命中）；
    /// - 原画大文件直链（MKV/MP4 等）直连 CDN，避免 FFmpeg 长连接与本地代理冲突；
    /// - 若磁盘缓存关闭或代理不可用，自动无缝降级返回原 URL。
    public func proxiedURL(
        for remoteURL: URL,
        fid: String,
        title: String,
        resolutionKey: String,
        isHLSStream: Bool? = nil,
        headers: [String: String]
    ) -> URL {
        guard cacheManager.currentPolicy.enabled else { return remoteURL }
        guard let scheme = remoteURL.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            return remoteURL
        }
        let treatAsHLS = isHLSStream ?? Self.looksLikeHLS(url: remoteURL)
        guard treatAsHLS else { return remoteURL }
        guard let port = startIfNeeded() else { return remoteURL }

        let namespace = MediaDiskCacheManager.makeNamespace(fid: fid, resolutionKey: resolutionKey)
        cacheManager.setActiveNamespace(namespace, fid: fid, title: title, resolution: resolutionKey)

        let sessionID = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let session = ProxySession(
            id: sessionID,
            remoteURL: remoteURL,
            namespace: namespace,
            fid: fid,
            title: title,
            resolution: resolutionKey,
            headers: headers,
            createdAt: Date()
        )

        stateQueue.sync {
            sessions[sessionID] = session
            // 保留最近 24 个会话映射，避免无限增长
            if sessions.count > 24 {
                let oldest = sessions.values.sorted { $0.createdAt < $1.createdAt }.prefix(sessions.count - 24)
                for item in oldest {
                    sessions.removeValue(forKey: item.id)
                }
            }
        }

        let encodedRemote = Self.base64URLEncode(remoteURL.absoluteString)
        return URL(string: "http://127.0.0.1:\(port)/hls/\(sessionID)/index.m3u8?u=\(encodedRemote)") ?? remoteURL
    }

    // MARK: - Connection & HTTP Handling

    private func handleConnection(_ connection: NWConnection) {
        connection.start(queue: networkQueue)
        receiveHTTPHeader(on: connection, buffer: Data())
    }

    private func receiveHTTPHeader(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else {
                connection.cancel()
                return
            }
            if error != nil {
                connection.cancel()
                return
            }
            var accumulated = buffer
            if let data, !data.isEmpty {
                accumulated.append(data)
            }
            if let headerRange = accumulated.range(of: Data("\r\n\r\n".utf8)) {
                let headerData = accumulated.subdata(in: 0 ..< headerRange.lowerBound)
                if let req = Self.parseHTTPRequest(headerData) {
                    Task {
                        await self.routeRequest(req, on: connection)
                    }
                } else {
                    self.sendErrorResponse(status: "400 Bad Request", on: connection)
                }
            } else if isComplete || accumulated.count > 128 * 1024 {
                connection.cancel()
            } else {
                self.receiveHTTPHeader(on: connection, buffer: accumulated)
            }
        }
    }

    private func routeRequest(_ req: ParsedHTTPRequest, on connection: NWConnection) async {
        guard let components = URLComponents(string: "http://127.0.0.1" + req.target) else {
            sendErrorResponse(status: "400 Bad Request", on: connection)
            return
        }

        let pathParts = components.path.split(separator: "/").map(String.init)
        guard pathParts.count >= 2 else {
            sendErrorResponse(status: "404 Not Found", on: connection)
            return
        }

        let mode = pathParts[0]
        let sessionID = pathParts[1]
        guard let session = stateQueue.sync(execute: { sessions[sessionID] }),
              let port = stateQueue.sync(execute: { listeningPort }) else {
            sendErrorResponse(status: "404 Not Found", on: connection)
            return
        }

        let remoteURL: URL
        if let uParam = components.queryItems?.first(where: { $0.name == "u" })?.value,
           let decoded = Self.base64URLDecode(uParam),
           let parsed = URL(string: decoded) {
            remoteURL = parsed
        } else {
            remoteURL = session.remoteURL
        }

        switch mode {
        case "hls":
            await handleHLSPlaylist(remoteURL: remoteURL, session: session, port: port, method: req.method, on: connection)
        case "seg":
            await handleCachedSegment(
                remoteURL: remoteURL,
                session: session,
                method: req.method,
                rangeHeader: req.headers["range"],
                on: connection
            )
        case "raw":
            await handleRawRangeMedia(
                remoteURL: remoteURL,
                session: session,
                method: req.method,
                rangeHeader: req.headers["range"],
                on: connection
            )
        default:
            sendErrorResponse(status: "404 Not Found", on: connection)
        }
    }

    // MARK: - HLS Playlist Rewrite

    private func handleHLSPlaylist(
        remoteURL: URL,
        session: ProxySession,
        port: UInt16,
        method: String,
        on connection: NWConnection
    ) async {
        var request = URLRequest(url: remoteURL)
        request.httpMethod = "GET"
        for (k, v) in session.headers {
            request.setValue(v, forHTTPHeaderField: k)
        }

        do {
            let (data, response) = try await urlSession.data(for: request)
            guard let http = response as? HTTPURLResponse, (200 ..< 300).contains(http.statusCode) else {
                sendErrorResponse(status: "502 Bad Gateway", on: connection)
                return
            }

            let effectiveBase = http.url ?? remoteURL
            let rawText = String(data: data, encoding: .utf8) ?? ""
            if rawText.contains("#EXTM3U") {
                let rewritten = Self.rewriteM3U8(
                    content: rawText,
                    baseURL: effectiveBase,
                    sessionID: session.id,
                    port: port
                )
                let outData = Data(rewritten.utf8)
                sendHTTPResponse(
                    status: "200 OK",
                    headers: [
                        "Content-Type": "application/vnd.apple.mpegurl",
                        "Content-Length": "\(outData.count)",
                        "Cache-Control": "no-cache",
                        "Connection": "close"
                    ],
                    body: method == "HEAD" ? Data() : outData,
                    on: connection
                )
            } else {
                sendHTTPResponse(
                    status: "200 OK",
                    headers: [
                        "Content-Type": http.value(forHTTPHeaderField: "Content-Type") ?? "application/octet-stream",
                        "Content-Length": "\(data.count)",
                        "Accept-Ranges": "bytes",
                        "Connection": "close"
                    ],
                    body: method == "HEAD" ? Data() : data,
                    on: connection
                )
            }
        } catch {
            sendErrorResponse(status: "502 Bad Gateway", on: connection)
        }
    }

    // MARK: - HLS Segment (Disk Cache First -> Network + Write-Through)

    private func handleCachedSegment(
        remoteURL: URL,
        session: ProxySession,
        method: String,
        rangeHeader: String?,
        on connection: NWConnection
    ) async {
        let stableKey = MediaDiskCacheManager.stableSegmentKey(for: remoteURL)

        // 1. 优先命中磁盘缓存（忽略签名 query，退出重进秒级命中）
        if let cached = cacheManager.lookupSegment(namespace: session.namespace, key: stableKey),
           let fileData = try? Data(contentsOf: cached.fileURL, options: .mappedIfSafe) {
            sendSliceableResponse(
                data: fileData,
                contentType: cached.contentType,
                method: method,
                rangeHeader: rangeHeader,
                cacheHit: true,
                on: connection
            )
            return
        }

        // 2. 未命中则向夸克 CDN 拉取并原子落盘
        var request = URLRequest(url: remoteURL)
        request.httpMethod = "GET"
        for (k, v) in session.headers {
            request.setValue(v, forHTTPHeaderField: k)
        }

        do {
            let (data, response) = try await urlSession.data(for: request)
            guard let http = response as? HTTPURLResponse, (200 ..< 300).contains(http.statusCode) else {
                sendErrorResponse(status: "502 Bad Gateway", on: connection)
                return
            }
            let contentType = http.value(forHTTPHeaderField: "Content-Type") ?? "video/MP2T"

            // 先立刻响应播放器，零额外延迟；同时异步落盘供下次重进秒开
            sendSliceableResponse(
                data: data,
                contentType: contentType,
                method: method,
                rangeHeader: rangeHeader,
                cacheHit: false,
                on: connection
            )

            if Int64(data.count) <= maxCacheableSingleResponseBytes {
                cacheManager.storeSegment(
                    data: data,
                    namespace: session.namespace,
                    key: stableKey,
                    contentType: contentType,
                    fid: session.fid,
                    title: session.title,
                    resolution: session.resolution
                )
            }
        } catch {
            sendErrorResponse(status: "502 Bad Gateway", on: connection)
        }
    }

    // MARK: - Raw Media (Original MP4/MKV Range Caching)

    private func handleRawRangeMedia(
        remoteURL: URL,
        session: ProxySession,
        method: String,
        rangeHeader: String?,
        on connection: NWConnection
    ) async {
        // 对于带明确小范围 Range 的请求，使用去签名 key + range 命中磁盘缓存
        if let rangeHeader, method == "GET" {
            let stableKey = MediaDiskCacheManager.stableSegmentKey(for: remoteURL, byteRange: rangeHeader)
            if let cached = cacheManager.lookupSegment(namespace: session.namespace, key: stableKey),
               let fileData = try? Data(contentsOf: cached.fileURL, options: .mappedIfSafe) {
                var headers: [String: String] = [
                    "Content-Type": cached.contentType,
                    "Content-Length": "\(fileData.count)",
                    "Accept-Ranges": "bytes",
                    "X-AQTV-Cache": "HIT",
                    "Connection": "close"
                ]
                if let parsed = Self.parseSingleByteRange(rangeHeader, totalLength: nil) {
                    headers["Content-Range"] = "bytes \(parsed.start)-\(parsed.start + Int64(fileData.count) - 1)/*"
                }
                sendHTTPResponse(status: "206 Partial Content", headers: headers, body: fileData, on: connection)
                return
            }
        }

        var request = URLRequest(url: remoteURL)
        request.httpMethod = method
        for (k, v) in session.headers {
            request.setValue(v, forHTTPHeaderField: k)
        }
        if let rangeHeader {
            request.setValue(rangeHeader, forHTTPHeaderField: "Range")
        }

        do {
            let (asyncBytes, response) = try await urlSession.bytes(for: request)
            guard let http = response as? HTTPURLResponse else {
                sendErrorResponse(status: "502 Bad Gateway", on: connection)
                return
            }

            let statusText = http.statusCode == 206 ? "206 Partial Content" : "\(http.statusCode) OK"
            var outHeaders: [String: String] = [
                "Content-Type": http.value(forHTTPHeaderField: "Content-Type") ?? "application/octet-stream",
                "Accept-Ranges": "bytes",
                "X-AQTV-Cache": "MISS",
                "Connection": "close"
            ]
            if let contentLength = http.value(forHTTPHeaderField: "Content-Length") {
                outHeaders["Content-Length"] = contentLength
            }
            if let contentRange = http.value(forHTTPHeaderField: "Content-Range") {
                outHeaders["Content-Range"] = contentRange
            }

            let headerBlock = Self.formatHTTPHeader(status: statusText, headers: outHeaders)
            try await sendRawData(headerBlock, on: connection)

            if method == "HEAD" {
                connection.cancel()
                return
            }

            let expectedLen = http.expectedContentLength
            let shouldCache = (http.statusCode == 206 || http.statusCode == 200)
                && rangeHeader != nil
                && expectedLen > 0
                && expectedLen <= maxCacheableSingleResponseBytes

            var cacheBuffer = shouldCache ? Data(capacity: Int(expectedLen)) : Data()
            var chunk = Data()
            chunk.reserveCapacity(64 * 1024)

            for try await byte in asyncBytes {
                chunk.append(byte)
                if chunk.count >= 64 * 1024 {
                    try await sendRawData(chunk, on: connection)
                    if shouldCache { cacheBuffer.append(chunk) }
                    chunk.removeAll(keepingCapacity: true)
                }
            }
            if !chunk.isEmpty {
                try await sendRawData(chunk, on: connection)
                if shouldCache { cacheBuffer.append(chunk) }
            }

            if shouldCache, let rangeHeader, !cacheBuffer.isEmpty, Int64(cacheBuffer.count) == expectedLen {
                let stableKey = MediaDiskCacheManager.stableSegmentKey(for: remoteURL, byteRange: rangeHeader)
                cacheManager.storeSegment(
                    data: cacheBuffer,
                    namespace: session.namespace,
                    key: stableKey,
                    contentType: outHeaders["Content-Type"] ?? "application/octet-stream",
                    fid: session.fid,
                    title: session.title,
                    resolution: session.resolution
                )
            }
            connection.cancel()
        } catch {
            connection.cancel()
        }
    }

    // MARK: - HTTP Response Helpers

    private func sendSliceableResponse(
        data: Data,
        contentType: String,
        method: String,
        rangeHeader: String?,
        cacheHit: Bool,
        on connection: NWConnection
    ) {
        let total = Int64(data.count)
        if let rangeHeader, let range = Self.parseSingleByteRange(rangeHeader, totalLength: total) {
            let lower = Int(range.start)
            let upper = Int(range.end)
            let slice = data.subdata(in: lower ..< (upper + 1))
            sendHTTPResponse(
                status: "206 Partial Content",
                headers: [
                    "Content-Type": contentType,
                    "Content-Length": "\(slice.count)",
                    "Content-Range": "bytes \(lower)-\(upper)/\(total)",
                    "Accept-Ranges": "bytes",
                    "X-AQTV-Cache": cacheHit ? "HIT" : "MISS",
                    "Connection": "close"
                ],
                body: method == "HEAD" ? Data() : slice,
                on: connection
            )
        } else {
            sendHTTPResponse(
                status: "200 OK",
                headers: [
                    "Content-Type": contentType,
                    "Content-Length": "\(total)",
                    "Accept-Ranges": "bytes",
                    "X-AQTV-Cache": cacheHit ? "HIT" : "MISS",
                    "Connection": "close"
                ],
                body: method == "HEAD" ? Data() : data,
                on: connection
            )
        }
    }

    private func sendHTTPResponse(
        status: String,
        headers: [String: String],
        body: Data,
        on connection: NWConnection
    ) {
        var payload = Self.formatHTTPHeader(status: status, headers: headers)
        payload.append(body)
        // 使用 finalMessage + isComplete: true 优雅发送 TCP FIN，
        // 避免直接 connection.cancel() 发出 TCP RST 掐断 AVPlayer / FFmpeg 尚未读完的响应体。
        connection.send(
            content: payload,
            contentContext: .finalMessage,
            isComplete: true,
            completion: .contentProcessed { _ in
                connection.cancel()
            }
        )
    }

    private func sendErrorResponse(status: String, on connection: NWConnection) {
        sendHTTPResponse(
            status: status,
            headers: ["Content-Length": "0", "Connection": "close"],
            body: Data(),
            on: connection
        )
    }

    private func sendRawData(_ data: Data, on connection: NWConnection) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            })
        }
    }

    // MARK: - Pure Helpers (Unit-Tested)

    public struct ParsedHTTPRequest: Equatable {
        public let method: String
        public let target: String
        public let headers: [String: String]
    }

    public static func parseHTTPRequest(_ headerData: Data) -> ParsedHTTPRequest? {
        guard let text = String(data: headerData, encoding: .utf8) else { return nil }
        let lines = text.components(separatedBy: "\r\n")
        guard let first = lines.first else { return nil }
        let parts = first.split(separator: " ")
        guard parts.count >= 2 else { return nil }

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[key] = value
        }
        return ParsedHTTPRequest(method: String(parts[0]), target: String(parts[1]), headers: headers)
    }

    public static func rewriteM3U8(
        content: String,
        baseURL: URL,
        sessionID: String,
        port: UInt16
    ) -> String {
        let lines = content.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var output: [String] = []
        output.reserveCapacity(lines.count)

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                output.append(line)
                continue
            }

            if trimmed.hasPrefix("#") {
                // 重写带 URI="..." 属性的标签（EXT-X-MAP / EXT-X-KEY / EXT-X-MEDIA / EXT-X-I-FRAME-STREAM-INF）
                if trimmed.contains("URI=\"") {
                    output.append(rewriteTagURI(line: line, baseURL: baseURL, sessionID: sessionID, port: port))
                } else {
                    output.append(line)
                }
                continue
            }

            if let absolute = URL(string: trimmed, relativeTo: baseURL)?.absoluteURL {
                output.append(localProxyURLString(for: absolute, sessionID: sessionID, port: port))
            } else {
                output.append(line)
            }
        }
        return output.joined(separator: "\n")
    }

    private static func rewriteTagURI(
        line: String,
        baseURL: URL,
        sessionID: String,
        port: UInt16
    ) -> String {
        guard let uriRange = line.range(of: "URI=\"") else { return line }
        let afterStart = line[uriRange.upperBound...]
        guard let endQuote = afterStart.firstIndex(of: "\"") else { return line }
        let rawURI = String(afterStart[..<endQuote])
        guard let absolute = URL(string: rawURI, relativeTo: baseURL)?.absoluteURL else { return line }

        let rewritten = localProxyURLString(for: absolute, sessionID: sessionID, port: port)
        return String(line[..<uriRange.upperBound]) + rewritten + String(afterStart[endQuote...])
    }

    private static func localProxyURLString(for remoteURL: URL, sessionID: String, port: UInt16) -> String {
        let encoded = base64URLEncode(remoteURL.absoluteString)
        if looksLikeHLS(url: remoteURL) {
            return "http://127.0.0.1:\(port)/hls/\(sessionID)/sub.m3u8?u=\(encoded)"
        }
        let ext = remoteURL.pathExtension.isEmpty ? "ts" : remoteURL.pathExtension
        return "http://127.0.0.1:\(port)/seg/\(sessionID)/chunk.\(ext)?u=\(encoded)"
    }

    public static func looksLikeHLS(url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        if ext == "m3u8" || ext == "m3u" { return true }
        return url.path.lowercased().contains(".m3u8")
    }

    public static func parseSingleByteRange(_ header: String, totalLength: Int64?) -> (start: Int64, end: Int64)? {
        let trimmed = header.trimmingCharacters(in: .whitespaces).lowercased()
        guard trimmed.hasPrefix("bytes=") else { return nil }
        let spec = String(trimmed.dropFirst("bytes=".count)).split(separator: ",").first.map(String.init) ?? ""
        let parts = spec.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 2 else { return nil }

        if let totalLength, totalLength > 0 {
            if parts[0].isEmpty, let suffix = Int64(parts[1]), suffix > 0 {
                let start = max(0, totalLength - suffix)
                return (start, totalLength - 1)
            }
            guard let start = Int64(parts[0]), start >= 0, start < totalLength else { return nil }
            let end = parts[1].isEmpty ? (totalLength - 1) : min(totalLength - 1, Int64(parts[1]) ?? (totalLength - 1))
            guard end >= start else { return nil }
            return (start, end)
        } else {
            guard let start = Int64(parts[0]), start >= 0 else { return nil }
            let end = Int64(parts[1]) ?? start
            return (start, max(start, end))
        }
    }

    private static func formatHTTPHeader(status: String, headers: [String: String]) -> Data {
        var lines = ["HTTP/1.1 \(status)"]
        for (k, v) in headers {
            lines.append("\(k): \(v)")
        }
        lines.append("")
        lines.append("")
        return Data(lines.joined(separator: "\r\n").utf8)
    }

    public static func base64URLEncode(_ text: String) -> String {
        Data(text.utf8)
            .base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    public static func base64URLDecode(_ encoded: String) -> String? {
        var s = encoded
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let rem = s.count % 4
        if rem > 0 {
            s += String(repeating: "=", count: 4 - rem)
        }
        guard let data = Data(base64Encoded: s) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
