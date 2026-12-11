import Foundation

@MainActor
public final class SubscriptionStore: ObservableObject {
    public struct FolderBinding: Codable, Equatable {
        public let fid: String
        public let displayPath: String

        public init(fid: String, displayPath: String) {
            self.fid = fid
            self.displayPath = displayPath
        }
    }

    public enum SyncState: Equatable {
        case idle
        case saving(String)
        case synced(savedVideos: [QuarkFileItem], targetPath: String)
        case failed(String)
    }

    @Published private(set) var subscriptions: [QuarkShareSubscription] = []
    @Published private(set) var isLoading = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var incFilesByPwdID: [String: [QuarkShareIncUpdateFile]] = [:]
    @Published private(set) var incErrorByPwdID: [String: String] = [:]
    @Published private(set) var loadingIncPwdIDs: Set<String> = []
    @Published private(set) var syncStateByPwdID: [String: SyncState] = [:]
    @Published private(set) var folderBindings: [String: FolderBinding] = [:]
    /// 记录服务端 `inc_update_list` 明确返回空数组（已转存/无新增文件）的订阅，避免假待更新干扰
    @Published private(set) var emptyIncPwdIDs: Set<String> = []

    private let apiClient: QuarkAPIClient
    private let defaultsKey = "AQTV.SubscriptionFolderBindings.v1"
    /// 记录本会话已转存时的订阅更新时间戳；若该剧之后又更新了新一集（时间戳变新），自动重新触发待更新
    private var syncedTimestampByPwdID: [String: Int64] = [:]
    private var activeRefreshTask: Task<Void, Never>?

    public init(apiClient: QuarkAPIClient) {
        self.apiClient = apiClient
        self.folderBindings = Self.loadBindings(key: defaultsKey)
    }

    /// 供左侧导航栏角标使用的待更新订阅数
    var pendingUpdateCount: Int {
        subscriptions.filter { isPending($0) }.count
    }

    private func isSyncedForCurrentVersion(_ sub: QuarkShareSubscription) -> Bool {
        guard let syncedTS = syncedTimestampByPwdID[sub.pwdID] else { return false }
        return sub.effectiveUpdatedAtMillis <= syncedTS
    }

    /// 仅统计 7 天内、尚未在本会话转存、且服务端仍有未同步新增文件的真实待更新订阅
    func isPending(_ sub: QuarkShareSubscription) -> Bool {
        sub.hasPendingUpdates
            && sub.isUpdatedWithinDays(7)
            && !isSyncedForCurrentVersion(sub)
            && !emptyIncPwdIDs.contains(sub.pwdID)
    }

    /// 订阅页主列表可见项：近 7 天有更新的订阅（本会话刚转存的保留在列表内，方便直接按确认键播放）
    func isVisibleInRecentList(_ sub: QuarkShareSubscription) -> Bool {
        isPending(sub) || (isSyncedForCurrentVersion(sub) && sub.isUpdatedWithinDays(7))
    }

    func binding(for sub: QuarkShareSubscription) -> FolderBinding? {
        folderBindings[sub.pwdID]
    }

    func targetPathDisplay(for sub: QuarkShareSubscription) -> String {
        if let bound = folderBindings[sub.pwdID] {
            return bound.displayPath
        }
        return "/夸克订阅/\(sub.safeFolderName)"
    }

    func bindFolder(fid: String, displayPath: String, for pwdID: String) {
        folderBindings[pwdID] = FolderBinding(fid: fid, displayPath: displayPath)
        Self.saveBindings(folderBindings, key: defaultsKey)
    }

    func resetForLogout() {
        subscriptions = []
        incFilesByPwdID = [:]
        incErrorByPwdID = [:]
        emptyIncPwdIDs = []
        loadingIncPwdIDs = []
        syncStateByPwdID = [:]
        syncedTimestampByPwdID = [:]
        errorMessage = nil
    }

    // MARK: - Refresh List & Lazy Inc Updates

    func refresh() async {
        if let activeRefreshTask {
            await activeRefreshTask.value
            return
        }
        let task = Task { [weak self] in
            guard let self else { return }
            self.isLoading = true
            self.errorMessage = nil
            defer {
                self.isLoading = false
                self.activeRefreshTask = nil
            }
            do {
                let list = try await self.apiClient.fetchShareUpdateList(pageSize: 50)
                let previousTimestamps = Dictionary(uniqueKeysWithValues: self.subscriptions.map { ($0.pwdID, $0.effectiveUpdatedAtMillis) })
                for item in list {
                    let prevTS = previousTimestamps[item.pwdID] ?? 0
                    if prevTS > 0 && item.effectiveUpdatedAtMillis > prevTS {
                        self.incFilesByPwdID.removeValue(forKey: item.pwdID)
                        self.syncStateByPwdID.removeValue(forKey: item.pwdID)
                        self.emptyIncPwdIDs.remove(item.pwdID)
                    }
                    if let syncedTS = self.syncedTimestampByPwdID[item.pwdID],
                       item.effectiveUpdatedAtMillis > syncedTS {
                        self.syncedTimestampByPwdID.removeValue(forKey: item.pwdID)
                        self.incFilesByPwdID.removeValue(forKey: item.pwdID)
                        self.syncStateByPwdID.removeValue(forKey: item.pwdID)
                        self.emptyIncPwdIDs.remove(item.pwdID)
                    }
                }
                self.subscriptions = list.sorted { lhs, rhs in
                    let lp = self.isPending(lhs)
                    let rp = self.isPending(rhs)
                    if lp != rp { return lp }
                    if lhs.isAvailable != rhs.isAvailable { return lhs.isAvailable }
                    return lhs.effectiveUpdatedAtMillis > rhs.effectiveUpdatedAtMillis
                }

                // 并发预检近 7 天候选订阅的真实增量明细：
                // 1) 剔除在手机端已转存导致服务端 inc_update_list 为空的假待更新，使角标与手机端 100% 对齐；
                // 2) 预热右侧文件列表与缩略图，遥控器切换焦点零延迟。
                let candidates = self.subscriptions.filter {
                    $0.hasPendingUpdates && $0.isUpdatedWithinDays(7) && !self.isSyncedForCurrentVersion($0)
                }.prefix(15)
                await self.prefetchIncUpdates(for: Array(candidates))
            } catch {
                self.errorMessage = error.localizedDescription
            }
        }
        activeRefreshTask = task
        await task.value
    }

    private func prefetchIncUpdates(for items: [QuarkShareSubscription]) async {
        guard !items.isEmpty else { return }
        let client = apiClient
        let results: [(String, [QuarkShareIncUpdateFile]?)] = await withTaskGroup(of: (String, [QuarkShareIncUpdateFile]?).self) { group in
            for sub in items {
                group.addTask {
                    do {
                        let fetched = try await client.fetchShareIncUpdateList(
                            pwdID: sub.pwdID,
                            stoken: sub.stoken,
                            pageSize: 50
                        )
                        let files = fetched.isEmpty ? sub.updateFiles : fetched
                        return (sub.pwdID, files)
                    } catch {
                        // 网络异常时不误判为空，交由单条聚焦重试
                        return (sub.pwdID, nil)
                    }
                }
            }
            var collected: [(String, [QuarkShareIncUpdateFile]?)] = []
            for await r in group {
                collected.append(r)
            }
            return collected
        }

        for (pwdID, files) in results {
            guard let files else { continue }
            if files.isEmpty {
                emptyIncPwdIDs.insert(pwdID)
                incFilesByPwdID[pwdID] = []
            } else {
                emptyIncPwdIDs.remove(pwdID)
                incFilesByPwdID[pwdID] = files.sorted { lhs, rhs in
                    if lhs.updatedAt != rhs.updatedAt {
                        return lhs.updatedAt > rhs.updatedAt
                    }
                    return lhs.fileName.localizedStandardCompare(rhs.fileName) == .orderedDescending
                }
            }
        }
    }

    func loadIncUpdatesIfNeeded(for sub: QuarkShareSubscription, force: Bool = false) async {
        guard sub.isAvailable else { return }
        if !force, let existing = incFilesByPwdID[sub.pwdID], !existing.isEmpty {
            return
        }
        guard !loadingIncPwdIDs.contains(sub.pwdID) else { return }

        loadingIncPwdIDs.insert(sub.pwdID)
        incErrorByPwdID[sub.pwdID] = nil
        defer { loadingIncPwdIDs.remove(sub.pwdID) }

        do {
            let fetched = try await apiClient.fetchShareIncUpdateList(
                pwdID: sub.pwdID,
                stoken: sub.stoken,
                pageSize: 50
            )
            let files = fetched.isEmpty ? sub.updateFiles : fetched
            if files.isEmpty {
                emptyIncPwdIDs.insert(sub.pwdID)
            } else {
                emptyIncPwdIDs.remove(sub.pwdID)
            }
            incFilesByPwdID[sub.pwdID] = files.sorted { lhs, rhs in
                if lhs.updatedAt != rhs.updatedAt {
                    return lhs.updatedAt > rhs.updatedAt
                }
                return lhs.fileName.localizedStandardCompare(rhs.fileName) == .orderedDescending
            }
        } catch {
            if !sub.updateFiles.isEmpty {
                incFilesByPwdID[sub.pwdID] = sub.updateFiles
            } else {
                incErrorByPwdID[sub.pwdID] = error.localizedDescription
            }
        }
    }

    // MARK: - Save To Drive & Poll Task

    func syncToDrive(subscription sub: QuarkShareSubscription) async {
        guard sub.isAvailable else { return }
        if case .saving = syncStateByPwdID[sub.pwdID] { return }

        syncStateByPwdID[sub.pwdID] = .saving("正在准备保存目录…")

        // 1. 若增量文件尚未加载，先补拉一次
        if incFilesByPwdID[sub.pwdID] == nil {
            await loadIncUpdatesIfNeeded(for: sub, force: true)
        }
        let incFiles = incFilesByPwdID[sub.pwdID] ?? []

        // 2. 解析已有目录或自动匹配/创建 `/来自：分享/<片名>`（忽略历史异常回退的根目录 "0" 绑定）
        let target: FolderBinding
        if let existing = folderBindings[sub.pwdID], existing.fid != "0" {
            target = existing
        } else {
            let ensured = await apiClient.ensureSubscriptionFolder(title: sub.safeFolderName)
            target = FolderBinding(fid: ensured.fid, displayPath: ensured.displayPath)
            if target.fid != "0" {
                bindFolder(fid: target.fid, displayPath: target.displayPath, for: sub.pwdID)
            }
        }

        // 3. 提交异步转存任务并轮询完成
        syncStateByPwdID[sub.pwdID] = .saving("正在转存到 \(target.displayPath)…")
        do {
            let saveResp = try await apiClient.saveShareFilesToDrive(
                pwdID: sub.pwdID,
                stoken: sub.stoken,
                files: incFiles,
                targetParentFid: target.fid
            )

            if saveResp.finish != true, let taskID = saveResp.taskID, !taskID.isEmpty {
                var finished = false
                for retry in 0 ..< 30 {
                    try await Task.sleep(nanoseconds: 1_000_000_000)
                    let taskState = try await apiClient.queryTaskStatus(taskID: taskID, retryIndex: retry)
                    if taskState.isFinished {
                        finished = true
                        break
                    }
                    if taskState.isFailed {
                        throw QuarkAPIError.apiError(code: -1, message: taskState.message ?? "转存任务执行失败")
                    }
                }
                if !finished {
                    throw QuarkAPIError.apiError(code: -1, message: "转存超时，请稍后在「全部文件」查看")
                }
            }

            // 4. 拉取目标目录中的最新视频清单，供一键直达播放
            let listed = try? await apiClient.listFiles(parentFid: target.fid, orderBy: .updatedAt, descending: true, pageSize: 100)
            let videos = (listed?.files ?? []).filter(\.isVideo)
            syncedTimestampByPwdID[sub.pwdID] = max(sub.effectiveUpdatedAtMillis, Int64(Date().timeIntervalSince1970 * 1000.0))
            syncStateByPwdID[sub.pwdID] = .synced(savedVideos: videos, targetPath: target.displayPath)
        } catch {
            syncStateByPwdID[sub.pwdID] = .failed(error.localizedDescription)
        }
    }

    /// 供已绑定目录的订阅直接拉取目录内最新视频起播
    func loadBoundFolderVideos(for sub: QuarkShareSubscription) async -> [QuarkFileItem] {
        guard let bound = folderBindings[sub.pwdID] else { return [] }
        let listed = try? await apiClient.listFiles(parentFid: bound.fid, orderBy: .updatedAt, descending: true, pageSize: 100)
        return (listed?.files ?? []).filter(\.isVideo)
    }

    // MARK: - Persistence Helpers

    static func loadBindings(key: String, defaults: UserDefaults = .standard) -> [String: FolderBinding] {
        guard let data = defaults.data(forKey: key),
              let decoded = try? JSONDecoder().decode([String: FolderBinding].self, from: data) else {
            return [:]
        }
        return decoded
    }

    static func saveBindings(_ bindings: [String: FolderBinding], key: String, defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(bindings) {
            defaults.set(data, forKey: key)
        }
    }
}
