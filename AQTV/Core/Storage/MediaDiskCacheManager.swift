import CryptoKit
import Foundation

public struct MediaDiskCachePolicy: Equatable, Sendable {
    public var enabled: Bool
    public var maxTotalBytes: Int64
    public var maxVideoCount: Int // 0 表示不限影片数，仅按容量与 TTL 控制
    public var ttlSeconds: TimeInterval
    public var minFreeDiskBytes: Int64

    public init(
        enabled: Bool = true,
        maxTotalBytes: Int64 = 2 * 1024 * 1024 * 1024,
        maxVideoCount: Int = 5,
        ttlSeconds: TimeInterval = 7 * 24 * 3600,
        minFreeDiskBytes: Int64 = 1024 * 1024 * 1024
    ) {
        self.enabled = enabled
        self.maxTotalBytes = max(16 * 1024 * 1024, maxTotalBytes)
        self.maxVideoCount = max(0, maxVideoCount)
        self.ttlSeconds = max(60, ttlSeconds)
        self.minFreeDiskBytes = max(0, minFreeDiskBytes)
    }
}

public struct MediaDiskCacheStats: Equatable, Sendable {
    public let totalBytes: Int64
    public let videoCount: Int
    public let segmentCount: Int
}

public struct CachedMediaSegment: Sendable {
    public let fileURL: URL
    public let contentType: String
    public let byteCount: Int64
}

/// 面向 tvOS `Library/Caches` 的持久化媒体分片磁盘缓存引擎：
/// - 以稳定命名空间 (`fid_resolution`) 隔离每部影片，无视夸克播放链接签名 query 过期；
/// - 原子落盘（`.tmp` -> `moveItem`），绝不产生半截损坏分片；
/// - 完整淘汰策略：TTL 过期 -> 影片数量 LRU -> 总容量 LRU（非活跃影片优先，活跃影片按分片 LRU 裁剪）-> 设备剩余磁盘红线保护。
public final class MediaDiskCacheManager: @unchecked Sendable {
    public static let shared = MediaDiskCacheManager()
    public static let statsDidChangeNotification = Notification.Name("AQTV.MediaDiskCacheStatsDidChange")

    private struct SegmentRecord: Codable {
        let key: String
        let fileName: String
        var contentType: String
        var byteCount: Int64
        var lastAccessedAt: TimeInterval
    }

    private struct NamespaceRecord: Codable {
        let namespace: String
        var fid: String
        var title: String
        var resolution: String
        var createdAt: TimeInterval
        var lastAccessedAt: TimeInterval
        var segments: [String: SegmentRecord]

        var totalBytes: Int64 {
            segments.values.reduce(0) { $0 + $1.byteCount }
        }
    }

    private struct CacheIndex: Codable {
        var version: Int = 1
        var namespaces: [String: NamespaceRecord] = [:]
    }

    public let rootDirectory: URL
    private let indexFileURL: URL
    private let queue = DispatchQueue(label: "com.aqtv.media-disk-cache", qos: .utility)
    private let fileManager = FileManager.default
    private let checkAvailableDiskSpace: () -> Int64?

    private var policy: MediaDiskCachePolicy
    private var index = CacheIndex()
    private var activeNamespace: String?
    private var pendingIndexSave: DispatchWorkItem?

    public init(
        rootDirectory: URL? = nil,
        policy: MediaDiskCachePolicy = MediaDiskCachePolicy(),
        availableDiskSpaceProvider: (() -> Int64?)? = nil
    ) {
        let baseDir: URL
        if let rootDirectory {
            baseDir = rootDirectory
        } else {
            let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            baseDir = caches.appendingPathComponent("QuarkMediaCache", isDirectory: true)
        }
        self.rootDirectory = baseDir
        self.indexFileURL = baseDir.appendingPathComponent("index.json")
        self.policy = policy
        self.checkAvailableDiskSpace = availableDiskSpaceProvider ?? {
            Self.defaultAvailableDiskBytes(at: baseDir)
        }

        queue.sync {
            try? fileManager.createDirectory(at: baseDir, withIntermediateDirectories: true)
            self.loadAndReconcileIndexLocked()
            self.enforceLimitsLocked(now: Date().timeIntervalSince1970)
            self.saveIndexNowLocked()
        }
    }

    // MARK: - Policy & Active Playback Protection

    public var currentPolicy: MediaDiskCachePolicy {
        queue.sync { policy }
    }

    public func updatePolicy(_ newPolicy: MediaDiskCachePolicy) {
        queue.async {
            self.policy = newPolicy
            self.enforceLimitsLocked(now: Date().timeIntervalSince1970)
            self.saveIndexNowLocked()
            self.notifyStatsChanged()
        }
    }

    public func setActiveNamespace(_ namespace: String?, fid: String = "", title: String = "", resolution: String = "") {
        queue.async {
            let safeNS = namespace.map(Self.sanitizeNamespace)
            self.activeNamespace = safeNS
            if let safeNS, var record = self.index.namespaces[safeNS] {
                record.lastAccessedAt = Date().timeIntervalSince1970
                if !title.isEmpty { record.title = title }
                if !fid.isEmpty { record.fid = fid }
                if !resolution.isEmpty { record.resolution = resolution }
                self.index.namespaces[safeNS] = record
                self.scheduleIndexSaveLocked()
            }
        }
    }

    // MARK: - Read / Write Segments

    public func lookupSegment(namespace rawNamespace: String, key: String, now: TimeInterval = Date().timeIntervalSince1970) -> CachedMediaSegment? {
        queue.sync {
            guard policy.enabled else { return nil }
            let ns = Self.sanitizeNamespace(rawNamespace)
            guard var nsRecord = index.namespaces[ns],
                  var seg = nsRecord.segments[key] else {
                return nil
            }
            let fileURL = segmentFileURL(namespace: ns, fileName: seg.fileName)
            guard fileManager.fileExists(atPath: fileURL.path) else {
                nsRecord.segments.removeValue(forKey: key)
                if nsRecord.segments.isEmpty {
                    index.namespaces.removeValue(forKey: ns)
                } else {
                    index.namespaces[ns] = nsRecord
                }
                scheduleIndexSaveLocked()
                return nil
            }

            seg.lastAccessedAt = now
            nsRecord.segments[key] = seg
            nsRecord.lastAccessedAt = now
            index.namespaces[ns] = nsRecord
            scheduleIndexSaveLocked()

            return CachedMediaSegment(
                fileURL: fileURL,
                contentType: seg.contentType,
                byteCount: seg.byteCount
            )
        }
    }

    /// 原子写入分片并在写入后执行容量/数量/TTL 淘汰检查。
    @discardableResult
    public func storeSegment(
        data: Data,
        namespace rawNamespace: String,
        key: String,
        contentType: String,
        fid: String = "",
        title: String = "",
        resolution: String = "",
        now: TimeInterval = Date().timeIntervalSince1970
    ) -> Bool {
        guard !data.isEmpty else { return false }
        return queue.sync {
            guard policy.enabled else { return false }
            let byteCount = Int64(data.count)
            // 单个分片超过总上限直接跳过落盘
            guard byteCount <= policy.maxTotalBytes else { return false }

            // 磁盘剩余空间保护红线：不足时先清理非活跃缓存，仍不足则放弃写入
            if let freeBytes = checkAvailableDiskSpace(), freeBytes - byteCount < policy.minFreeDiskBytes {
                evictInactiveNamespacesLocked()
                if let rechecked = checkAvailableDiskSpace(), rechecked - byteCount < policy.minFreeDiskBytes {
                    return false
                }
            }

            let ns = Self.sanitizeNamespace(rawNamespace)
            let nsDir = rootDirectory.appendingPathComponent(ns, isDirectory: true)
            do {
                try fileManager.createDirectory(at: nsDir, withIntermediateDirectories: true)
            } catch {
                return false
            }

            let fileName = Self.sha256Hex(key) + ".seg"
            let finalURL = nsDir.appendingPathComponent(fileName)
            let tmpURL = nsDir.appendingPathComponent(fileName + "." + UUID().uuidString + ".tmp")

            do {
                try data.write(to: tmpURL, options: .atomic)
                if fileManager.fileExists(atPath: finalURL.path) {
                    try? fileManager.removeItem(at: finalURL)
                }
                try fileManager.moveItem(at: tmpURL, to: finalURL)
            } catch {
                try? fileManager.removeItem(at: tmpURL)
                return false
            }

            var nsRecord = index.namespaces[ns] ?? NamespaceRecord(
                namespace: ns,
                fid: fid,
                title: title,
                resolution: resolution,
                createdAt: now,
                lastAccessedAt: now,
                segments: [:]
            )
            if !fid.isEmpty { nsRecord.fid = fid }
            if !title.isEmpty { nsRecord.title = title }
            if !resolution.isEmpty { nsRecord.resolution = resolution }
            nsRecord.lastAccessedAt = now
            nsRecord.segments[key] = SegmentRecord(
                key: key,
                fileName: fileName,
                contentType: contentType,
                byteCount: byteCount,
                lastAccessedAt: now
            )
            index.namespaces[ns] = nsRecord

            enforceLimitsLocked(now: now)
            scheduleIndexSaveLocked()
            notifyStatsChanged()
            return true
        }
    }

    // MARK: - Stats & Manual Maintenance

    public func currentStats() -> MediaDiskCacheStats {
        queue.sync {
            let totalBytes = index.namespaces.values.reduce(Int64(0)) { $0 + $1.totalBytes }
            let segmentCount = index.namespaces.values.reduce(0) { $0 + $1.segments.count }
            return MediaDiskCacheStats(
                totalBytes: totalBytes,
                videoCount: index.namespaces.count,
                segmentCount: segmentCount
            )
        }
    }

    public func clearAll() {
        queue.sync {
            pendingIndexSave?.cancel()
            pendingIndexSave = nil
            for ns in index.namespaces.keys {
                let dir = rootDirectory.appendingPathComponent(ns, isDirectory: true)
                try? fileManager.removeItem(at: dir)
            }
            if let contents = try? fileManager.contentsOfDirectory(at: rootDirectory, includingPropertiesForKeys: nil) {
                for url in contents where url != indexFileURL {
                    try? fileManager.removeItem(at: url)
                }
            }
            index = CacheIndex()
            saveIndexNowLocked()
            notifyStatsChanged()
        }
    }

    public func flushIndexSync() {
        queue.sync {
            pendingIndexSave?.cancel()
            pendingIndexSave = nil
            saveIndexNowLocked()
        }
    }

    // MARK: - Eviction Engine (TTL -> Video Count LRU -> Total Bytes LRU)

    private func enforceLimitsLocked(now: TimeInterval) {
        // 1. 清理超出 TTL 的过期非活跃影片目录
        let expiredKeys = index.namespaces.values
            .filter { $0.namespace != activeNamespace && (now - $0.lastAccessedAt) > policy.ttlSeconds }
            .map(\.namespace)
        for ns in expiredKeys {
            removeNamespaceLocked(ns)
        }

        // 2. 影片数量上限淘汰（按 lastAccessedAt LRU，保护当前正在播放的影片）
        if policy.maxVideoCount > 0 && index.namespaces.count > policy.maxVideoCount {
            let candidates = index.namespaces.values
                .filter { $0.namespace != activeNamespace }
                .sorted { $0.lastAccessedAt < $1.lastAccessedAt }
            for candidate in candidates where index.namespaces.count > policy.maxVideoCount {
                removeNamespaceLocked(candidate.namespace)
            }
        }

        // 3. 总容量上限淘汰
        var total = index.namespaces.values.reduce(Int64(0)) { $0 + $1.totalBytes }
        if total > policy.maxTotalBytes {
            // 3a. 优先整部淘汰非活跃旧影片
            let inactive = index.namespaces.values
                .filter { $0.namespace != activeNamespace }
                .sorted { $0.lastAccessedAt < $1.lastAccessedAt }
            for candidate in inactive where total > policy.maxTotalBytes {
                total -= candidate.totalBytes
                removeNamespaceLocked(candidate.namespace)
            }
        }

        // 3b. 若仅剩当前播放影片仍超容量上限，按分片 lastAccessedAt LRU 裁剪最旧分片
        if total > policy.maxTotalBytes,
           let active = activeNamespace,
           var activeRecord = index.namespaces[active] {
            let oldestSegments = activeRecord.segments.values.sorted { $0.lastAccessedAt < $1.lastAccessedAt }
            for seg in oldestSegments where total > policy.maxTotalBytes {
                let url = segmentFileURL(namespace: active, fileName: seg.fileName)
                try? fileManager.removeItem(at: url)
                activeRecord.segments.removeValue(forKey: seg.key)
                total -= seg.byteCount
            }
            if activeRecord.segments.isEmpty {
                removeNamespaceLocked(active)
            } else {
                index.namespaces[active] = activeRecord
            }
        }
    }

    private func evictInactiveNamespacesLocked() {
        let inactive = index.namespaces.values
            .filter { $0.namespace != activeNamespace }
            .sorted { $0.lastAccessedAt < $1.lastAccessedAt }
        for candidate in inactive {
            removeNamespaceLocked(candidate.namespace)
        }
    }

    private func removeNamespaceLocked(_ namespace: String) {
        index.namespaces.removeValue(forKey: namespace)
        let dir = rootDirectory.appendingPathComponent(namespace, isDirectory: true)
        try? fileManager.removeItem(at: dir)
    }

    // MARK: - Index Persistence & Self-Healing

    private func loadAndReconcileIndexLocked() {
        if let data = try? Data(contentsOf: indexFileURL),
           let decoded = try? JSONDecoder().decode(CacheIndex.self, from: data) {
            index = decoded
        } else {
            index = CacheIndex()
        }

        // 清理索引中磁盘文件已缺失的条目
        for (ns, var record) in index.namespaces {
            for (segKey, seg) in record.segments {
                let url = segmentFileURL(namespace: ns, fileName: seg.fileName)
                if !fileManager.fileExists(atPath: url.path) {
                    record.segments.removeValue(forKey: segKey)
                }
            }
            if record.segments.isEmpty {
                removeNamespaceLocked(ns)
            } else {
                index.namespaces[ns] = record
            }
        }

        // 清理磁盘上残留的 .tmp 临时文件与未登记的孤儿目录
        if let topEntries = try? fileManager.contentsOfDirectory(at: rootDirectory, includingPropertiesForKeys: [.isDirectoryKey]) {
            for entry in topEntries {
                if entry == indexFileURL { continue }
                let name = entry.lastPathComponent
                if index.namespaces[name] == nil {
                    try? fileManager.removeItem(at: entry)
                } else if let subFiles = try? fileManager.contentsOfDirectory(at: entry, includingPropertiesForKeys: nil) {
                    let validFiles = Set(index.namespaces[name]?.segments.values.map(\.fileName) ?? [])
                    for file in subFiles where file.pathExtension == "tmp" || !validFiles.contains(file.lastPathComponent) {
                        try? fileManager.removeItem(at: file)
                    }
                }
            }
        }
    }

    private func scheduleIndexSaveLocked() {
        pendingIndexSave?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.saveIndexNowLocked()
        }
        pendingIndexSave = work
        queue.asyncAfter(deadline: .now() + 1.0, execute: work)
    }

    private func saveIndexNowLocked() {
        if let data = try? JSONEncoder().encode(index) {
            try? data.write(to: indexFileURL, options: .atomic)
        }
    }

    private func notifyStatsChanged() {
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: Self.statsDidChangeNotification, object: self)
        }
    }

    private func segmentFileURL(namespace: String, fileName: String) -> URL {
        rootDirectory
            .appendingPathComponent(namespace, isDirectory: true)
            .appendingPathComponent(fileName)
    }

    // MARK: - Stable Key Helpers

    public static func makeNamespace(fid: String, resolutionKey: String) -> String {
        sanitizeNamespace("\(fid)_\(resolutionKey)")
    }

    /// 将远程媒体分片 URL 归一化为稳定缓存键：去掉会随每次重签变化的 query 参数（如 auth_key / expires），
    /// 保留 scheme + host + path（以及可选 byte range），确保退出重进后即使重新签发链接仍 100% 命中磁盘缓存。
    public static func stableSegmentKey(for url: URL, byteRange: String? = nil) -> String {
        var base: String
        if var comps = URLComponents(url: url, resolvingAgainstBaseURL: true) {
            comps.query = nil
            comps.fragment = nil
            base = comps.string ?? url.path
        } else {
            base = url.path
        }
        if let byteRange, !byteRange.isEmpty {
            base += "|range=\(byteRange)"
        }
        return base
    }

    private static func sanitizeNamespace(_ raw: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let cleaned = raw.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }
        let result = String(cleaned)
        return result.isEmpty ? "default" : String(result.prefix(96))
    }

    private static func sha256Hex(_ text: String) -> String {
        let digest = SHA256.hash(data: Data(text.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private static func defaultAvailableDiskBytes(at url: URL) -> Int64? {
        guard let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityKey]),
              let regular = values.volumeAvailableCapacity else {
            return nil
        }
        return Int64(regular)
    }
}
