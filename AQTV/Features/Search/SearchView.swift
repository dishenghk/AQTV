import SwiftUI

struct SearchView: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var historyStore: WatchHistoryStore
    @State private var query: String = ""
    @State private var selectedCategory: QuarkFileCategory = .all
    @State private var indexedFiles: [QuarkFileItem] = []
    private static let mediaCategories: [QuarkFileCategory] = [.video, .audio, .image]
    @State private var nextPage: [QuarkFileCategory: Int] = [.video: 0, .audio: 0, .image: 0]
    @State private var loadedCount: [QuarkFileCategory: Int] = [:]
    @State private var failedCategories: Set<QuarkFileCategory> = []
    @State private var retryID = 0
    @FocusState private var isSearchFieldFocused: Bool

    let apiClient: QuarkAPIClient

    private let columns = Array(
        repeating: GridItem(.flexible(), spacing: 36, alignment: .topLeading),
        count: 3
    )

    private var filteredFiles: [QuarkFileItem] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return indexedFiles.filter { item in
            let matchesCategory = selectedCategory == .all || item.category == selectedCategory.rawValue
            if trimmed.isEmpty {
                return matchesCategory
            }
            return matchesCategory && item.filename.localizedCaseInsensitiveContains(trimmed)
        }
    }

    var body: some View {
        let results = filteredFiles
        let scope = selectedCategory == .all ? Self.mediaCategories : [selectedCategory]
        let failures = scope.filter { failedCategories.contains($0) }
        let isLoading = scope.contains { nextPage[$0] != nil && !failedCategories.contains($0) }

        return NavigationStack {
            ZStack {
                TVTheme.appBackground

                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 32) {
                        // 顶部搜索栏：与下方筛选、结果卡片严格同轴对齐（leading 136 / trailing 80）
                        HStack(spacing: 18) {
                            HStack(spacing: 16) {
                                Image(systemName: "magnifyingglass")
                                    .font(.system(size: 24, weight: .medium))
                                    .foregroundStyle(isSearchFieldFocused ? TVTheme.focusInk : Color.white.opacity(0.55))

                                TextField("搜索视频、音频或图片名称", text: $query)
                                    .textFieldStyle(.plain)
                                    .font(.system(size: 24, weight: .medium))
                                    .foregroundStyle(isSearchFieldFocused ? TVTheme.focusInk : Color.white)
                                    .focused($isSearchFieldFocused)
                            }
                            .padding(.horizontal, 26)
                            .padding(.vertical, 16)
                            .background {
                                let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
                                if isSearchFieldFocused {
                                    shape.fill(TVTheme.surfaceFocused)
                                } else {
                                    TVSmokedGlassSurface(shape: shape, darkOpacity: 0.56, borderOpacity: 0.14)
                                }
                            }
                            .animation(.spring(response: 0.22, dampingFraction: 0.84), value: isSearchFieldFocused)

                            if !query.isEmpty {
                                Button("清空") {
                                    query = ""
                                }
                                .buttonStyle(TVPillButtonStyle(isSelected: false))
                            }
                        }
                        .focusSection()

                        // 分类筛选与检索计数行
                        HStack(spacing: 14) {
                            ForEach([QuarkFileCategory.all] + Self.mediaCategories) { cat in
                                Button {
                                    selectedCategory = cat
                                } label: {
                                    Label(cat == .all ? "全部媒体" : cat.title, systemImage: cat.iconName)
                                }
                                .buttonStyle(TVPillButtonStyle(isSelected: selectedCategory == cat))
                            }

                            Spacer()

                            HStack(spacing: 12) {
                                if isLoading {
                                    ProgressView()
                                        .tint(.white.opacity(0.75))
                                }
                                Text(isLoading ? "正在检索 · \(results.count) 项" : "共 \(results.count) 项")
                                    .font(.system(size: 20, weight: .medium))
                                    .foregroundStyle(.white.opacity(0.55))
                            }
                        }
                        .focusSection()

                        if !failures.isEmpty {
                            HStack(spacing: 20) {
                                Text("\(failures.map(\.title).joined(separator: "、"))未检索完整")
                                    .font(.system(size: 20))
                                    .foregroundStyle(.white.opacity(0.68))
                                Button("重试") { retryID += 1 }
                                    .buttonStyle(TVPillButtonStyle())
                            }
                        }

                        if results.isEmpty && !isLoading && failures.isEmpty {
                            VStack(spacing: 16) {
                                Image(systemName: "magnifyingglass")
                                    .font(.system(size: 56, weight: .light))
                                    .foregroundStyle(.white.opacity(0.30))
                                Text(query.isEmpty ? "没有可显示的媒体" : "未找到包含「\(query)」的文件")
                                    .font(.system(size: 26, weight: .medium))
                                    .foregroundStyle(.white.opacity(0.55))
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 120)
                        } else {
                            LazyVGrid(columns: columns, spacing: 44) {
                                ForEach(results) { item in
                                    if item.isVideo {
                                        VideoPosterCard(
                                            file: item,
                                            progress: historyStore.entry(for: item.fid)?.progress,
                                            cardWidth: nil
                                        ) {
                                            appState.openFile(item, inSiblings: results)
                                        }
                                    } else {
                                        FileGridCard(file: item, cardWidth: nil) {
                                            appState.openFile(item, inSiblings: results)
                                        }
                                    }
                                }
                            }
                            .padding(.vertical, 12)
                            .focusSection()
                        }
                    }
                    .padding(.leading, 136)
                    .padding(.trailing, 80)
                    .padding(.top, 52)
                    .padding(.bottom, 100)
                }
                .ignoresSafeArea(edges: .top)
            }
            .toolbar(.hidden, for: .navigationBar)
            .task(id: retryID) { await buildIndex() }
        }
    }

    @MainActor
    private func buildIndex() async {
        let pageSize = 100
        let maxPagesPerCategory = 5
        var seen = Set(indexedFiles.map(\.fid))
        failedCategories.removeAll()

        for category in Self.mediaCategories {
            while let page = nextPage[category], !Task.isCancelled {
                do {
                    let res = try await apiClient.listFiles(
                        parentFid: "0",
                        orderBy: .updatedAt,
                        descending: true,
                        category: category,
                        listAll: true,
                        pageIndex: page,
                        pageSize: pageSize
                    )
                    guard !Task.isCancelled else { return }
                    let fetched = (loadedCount[category] ?? 0) + res.files.count
                    loadedCount[category] = fetched
                    for item in res.files where !item.isDirectory && seen.insert(item.fid).inserted {
                        indexedFiles.append(item)
                    }
                    let reachedCap = page + 1 >= maxPagesPerCategory
                    if res.files.count < pageSize || Int64(fetched) >= res.totalCount || reachedCap {
                        nextPage[category] = nil
                    } else {
                        nextPage[category] = page + 1
                    }
                } catch {
                    failedCategories.insert(category)
                    break
                }
            }
        }
    }
}
