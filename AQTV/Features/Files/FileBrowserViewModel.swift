import Foundation

@MainActor
final class FileBrowserViewModel: ObservableObject {
    enum DisplayMode: String, CaseIterable {
        case grid
        case list
    }

    @Published var files: [QuarkFileItem] = []
    @Published var category: QuarkFileCategory = .all
    @Published var sortField: QuarkSortField = .updatedAt
    @Published var descending: Bool = true
    @Published var displayMode: DisplayMode = .grid
    @Published var isLoading = false
    @Published var hasMore = false
    @Published var errorMessage: String?

    let parentFid: String
    let folderTitle: String
    private let apiClient: QuarkAPIClient
    private var pageIndex = 0
    private let pageSize = 80

    init(parentFid: String = "0", folderTitle: String = "全部文件", apiClient: QuarkAPIClient) {
        self.parentFid = parentFid
        self.folderTitle = folderTitle
        self.apiClient = apiClient
    }

    func reload() async {
        pageIndex = 0
        files = []
        await loadPage(reset: true)
    }

    func loadMoreIfNeeded(currentItem: QuarkFileItem) async {
        guard hasMore, !isLoading, let last = files.last, last.fid == currentItem.fid else {
            return
        }
        pageIndex += 1
        await loadPage(reset: false)
    }

    private func loadPage(reset: Bool) async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        do {
            let res = try await apiClient.listFiles(
                parentFid: parentFid,
                orderBy: sortField,
                descending: descending,
                category: category,
                listAll: false,
                pageIndex: pageIndex,
                pageSize: pageSize
            )
            let combined = reset ? res.files : (files + res.files)
            files = sortItems(combined)
            hasMore = Int64(files.count) < res.totalCount && !res.files.isEmpty
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// 文件夹置顶，同类内严格按当前 sortField + descending 排序（避免服务端忽略排序参数导致乱序）
    private func sortItems(_ items: [QuarkFileItem]) -> [QuarkFileItem] {
        items.sorted { a, b in
            if a.isDirectory != b.isDirectory {
                return a.isDirectory
            }
            switch sortField {
            case .updatedAt:
                let ta = a.updatedAt > 0 ? a.updatedAt : a.createdAt
                let tb = b.updatedAt > 0 ? b.updatedAt : b.createdAt
                if ta != tb {
                    return descending ? (ta > tb) : (ta < tb)
                }
                return a.filename.localizedStandardCompare(b.filename) == .orderedAscending
            case .fileName:
                let cmp = a.filename.localizedStandardCompare(b.filename)
                if cmp != .orderedSame {
                    return descending ? (cmp == .orderedDescending) : (cmp == .orderedAscending)
                }
                return a.updatedAt > b.updatedAt
            }
        }
    }
}
