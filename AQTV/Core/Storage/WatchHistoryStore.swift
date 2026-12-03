import Foundation
import Combine

public struct WatchHistoryEntry: Codable, Identifiable, Hashable, Sendable {
    public let fid: String
    public let parentFid: String
    public let filename: String
    public let thumbnailURL: String?
    public let size: Int64
    public var positionSeconds: Double
    public var durationSeconds: Double
    public var lastWatchedAt: Date

    public var id: String { fid }

    public var progress: Double {
        guard durationSeconds > 0 else { return 0 }
        return min(max(positionSeconds / durationSeconds, 0), 1)
    }

    public var isCompleted: Bool {
        durationSeconds > 0 && progress >= 0.95
    }

    public func toFileItem() -> QuarkFileItem {
        QuarkFileItem(
            fid: fid,
            parentFid: parentFid,
            category: 1,
            filename: filename,
            size: size,
            isdir: 0,
            duration: Int(durationSeconds),
            updatedAt: Int64(lastWatchedAt.timeIntervalSince1970 * 1000),
            thumbnailURL: thumbnailURL
        )
    }
}

@MainActor
public final class WatchHistoryStore: ObservableObject {
    public static let shared = WatchHistoryStore()

    @Published public private(set) var entries: [WatchHistoryEntry] = []

    private let storageKey = "com.aqtv.watch_history.v1"
    private let maxEntries = 60

    private init() {
        load()
    }

    public func record(
        file: QuarkFileItem,
        positionSeconds: Double,
        durationSeconds: Double
    ) {
        let duration = durationSeconds.isFinite && durationSeconds > 0 ? durationSeconds : Double(file.duration)
        guard positionSeconds.isFinite,
              positionSeconds >= 3 || (duration > 0 && positionSeconds >= duration) else { return }
        var list = entries.filter { $0.fid != file.fid }
        let entry = WatchHistoryEntry(
            fid: file.fid,
            parentFid: file.parentFid,
            filename: file.filename,
            thumbnailURL: file.thumbnailURL,
            size: file.size,
            positionSeconds: positionSeconds,
            durationSeconds: duration,
            lastWatchedAt: Date()
        )
        list.insert(entry, at: 0)
        if list.count > maxEntries {
            list = Array(list.prefix(maxEntries))
        }
        entries = list
        save()
    }

    public func savedPosition(for fid: String, cloudPosition: Double? = nil) -> Double? {
        if let entry = entry(for: fid) {
            return entry.isCompleted ? nil : entry.positionSeconds
        }
        return cloudPosition.flatMap { $0 > 5 ? $0 : nil }
    }

    public func entry(for fid: String) -> WatchHistoryEntry? {
        entries.first { $0.fid == fid }
    }

    public func remove(fid: String) {
        entries.removeAll { $0.fid == fid }
        save()
    }

    public func clearAll() {
        entries = []
        save()
    }

    private func load() {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode([WatchHistoryEntry].self, from: data) else {
            return
        }
        entries = decoded
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(entries) else { return }
        UserDefaults.standard.set(data, forKey: storageKey)
    }
}
