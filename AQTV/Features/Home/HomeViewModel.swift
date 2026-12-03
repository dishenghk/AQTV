import Foundation

@MainActor
final class HomeViewModel: ObservableObject {
    @Published var recentVideos: [QuarkFileItem] = []
    @Published var rootFolders: [QuarkFileItem] = []
    @Published var recentFiles: [QuarkFileItem] = []
    @Published var isLoading = false
    @Published var errorMessage: String?

    private let apiClient: QuarkAPIClient

    init(apiClient: QuarkAPIClient) {
        self.apiClient = apiClient
    }

    func loadDashboard() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        do {
            async let videosReq = apiClient.listFiles(
                parentFid: "0",
                orderBy: .updatedAt,
                descending: true,
                category: .video,
                listAll: true,
                pageIndex: 0,
                pageSize: 20
            )
            async let rootReq = apiClient.listFiles(
                parentFid: "0",
                orderBy: .updatedAt,
                descending: true,
                category: .all,
                listAll: false,
                pageIndex: 0,
                pageSize: 30
            )

            let (videosRes, rootRes) = try await (videosReq, rootReq)
            self.recentVideos = videosRes.files.filter { $0.isVideo }
            self.rootFolders = rootRes.files.filter { $0.isDirectory }
            self.recentFiles = rootRes.files.filter { !$0.isDirectory }
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
