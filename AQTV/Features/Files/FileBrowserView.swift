import SwiftUI

struct FileBrowserView: View {
    let apiClient: QuarkAPIClient

    var body: some View {
        NavigationStack {
            FileDirectoryContentView(
                parentFid: "0",
                folderTitle: "全部文件",
                apiClient: apiClient
            )
            .navigationDestination(for: QuarkFileItem.self) { folder in
                FileFolderDestinationView(folder: folder, apiClient: apiClient)
            }
        }
    }
}

struct FileFolderDestinationView: View {
    let folder: QuarkFileItem
    let apiClient: QuarkAPIClient

    var body: some View {
        FileDirectoryContentView(
            parentFid: folder.fid,
            folderTitle: folder.filename,
            apiClient: apiClient
        )
    }
}

struct FileDirectoryContentView: View {
    @EnvironmentObject private var appState: AppState
    @StateObject private var viewModel: FileBrowserViewModel
    @FocusState private var focusedFileID: String?
    @Namespace private var dirFocusScope
    @State private var lastSelectedFileID: String?
    @State private var didApplyInitialFocus = false
    @State private var showFilterSheet = false
    @State private var showSortSheet = false

    private let gridColumns = Array(
        repeating: GridItem(.flexible(), spacing: 36, alignment: .topLeading),
        count: 4
    )

    init(parentFid: String, folderTitle: String, apiClient: QuarkAPIClient) {
        _viewModel = StateObject(
            wrappedValue: FileBrowserViewModel(
                parentFid: parentFid,
                folderTitle: folderTitle,
                apiClient: apiClient
            )
        )
    }

    var body: some View {
        ZStack {
            TVTheme.appBackground

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 34) {
                    // Android TV 夸克风格极简顶栏：左侧目录名+数量，右侧仅保留「筛选」「排序」「视图」3 枚紧凑按钮
                    HStack(alignment: .center, spacing: 14) {
                        HStack(alignment: .firstTextBaseline, spacing: 14) {
                            Text(viewModel.folderTitle)
                                .font(.system(size: 44, weight: .bold))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                            Text("共 \(viewModel.files.count) 项")
                                .font(.system(size: 20, weight: .medium))
                                .foregroundStyle(.white.opacity(0.48))
                        }

                        Spacer(minLength: 24)

                        Button {
                            showFilterSheet = true
                        } label: {
                            Label(
                                viewModel.category == .all ? "筛选：全部" : "筛选：\(viewModel.category.title)",
                                systemImage: "line.3.horizontal.decrease.circle"
                            )
                        }
                        .buttonStyle(TVPillButtonStyle(isSelected: viewModel.category != .all))

                        Button {
                            showSortSheet = true
                        } label: {
                            Label(
                                "\(viewModel.sortField == .updatedAt ? "修改时间" : "名称") \(viewModel.descending ? "↓" : "↑")",
                                systemImage: "arrow.up.arrow.down"
                            )
                        }
                        .buttonStyle(TVPillButtonStyle(isSelected: false))

                        Button {
                            viewModel.displayMode = (viewModel.displayMode == .grid) ? .list : .grid
                        } label: {
                            Label(
                                viewModel.displayMode == .grid ? "列表" : "网格",
                                systemImage: viewModel.displayMode == .grid ? "list.bullet" : "square.grid.2x2"
                            )
                        }
                        .buttonStyle(TVPillButtonStyle(isSelected: false))
                    }
                    .padding(.leading, 136)
                    .padding(.trailing, 80)
                    .focusSection()

                    // 内容区域
                    if viewModel.isLoading && viewModel.files.isEmpty {
                        ProgressView("正在读取目录...")
                            .font(.system(size: 24))
                            .tint(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 140)
                    } else if let err = viewModel.errorMessage, viewModel.files.isEmpty {
                        VStack(spacing: 20) {
                            Text(err)
                                .font(.system(size: 24))
                                .foregroundStyle(.white.opacity(0.70))
                            Button("重试") {
                                Task { await viewModel.reload() }
                            }
                            .buttonStyle(TVHeroButtonStyle(isPrimary: true))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 100)
                    } else if viewModel.files.isEmpty {
                        VStack(spacing: 16) {
                            Image(systemName: "folder")
                                .font(.system(size: 60, weight: .light))
                                .foregroundStyle(.white.opacity(0.30))
                            Text("此目录为空")
                                .font(.system(size: 26, weight: .medium))
                                .foregroundStyle(.white.opacity(0.55))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 140)
                    } else if viewModel.displayMode == .grid {
                        LazyVGrid(columns: gridColumns, spacing: 44) {
                            ForEach(viewModel.files) { item in
                                if item.isDirectory {
                                    VStack(alignment: .leading, spacing: 14) {
                                        NavigationLink(value: item) {
                                            FolderCoverSurface()
                                        }
                                        .buttonStyle(.card)
                                        .focused($focusedFileID, equals: item.fid)

                                        VStack(alignment: .leading, spacing: 5) {
                                            Text(item.filename)
                                                .font(.system(size: 22, weight: .semibold))
                                                .foregroundStyle(.white.opacity(0.94))
                                                .lineLimit(1)
                                            Text(item.updatedAt > 0 ? "文件夹 · \(TVFormatters.relativeDate(item.updatedDate))" : "文件夹")
                                                .font(.system(size: 16))
                                                .foregroundStyle(.white.opacity(0.48))
                                                .lineLimit(1)
                                        }
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(.horizontal, 4)
                                    }
                                    .onAppear {
                                        Task { await viewModel.loadMoreIfNeeded(currentItem: item) }
                                    }
                                } else {
                                    FileGridCard(file: item, focusedID: $focusedFileID) {
                                        lastSelectedFileID = item.fid
                                        appState.openFile(item, inSiblings: viewModel.files)
                                    }
                                    .onAppear {
                                        Task { await viewModel.loadMoreIfNeeded(currentItem: item) }
                                    }
                                }
                            }
                        }
                        .padding(.leading, 136)
                        .padding(.trailing, 80)
                        .padding(.vertical, 12)
                        .focusSection()
                        .prefersDefaultFocus(true, in: dirFocusScope)
                    } else {
                        LazyVStack(spacing: 14) {
                            ForEach(viewModel.files) { item in
                                if item.isDirectory {
                                    NavigationLink(value: item) {
                                        FileDirectoryListLabel(file: item)
                                    }
                                    .buttonStyle(TVListRowButtonStyle())
                                    .focused($focusedFileID, equals: item.fid)
                                    .onAppear {
                                        Task { await viewModel.loadMoreIfNeeded(currentItem: item) }
                                    }
                                } else {
                                    FileListRow(file: item, focusedID: $focusedFileID) {
                                        lastSelectedFileID = item.fid
                                        appState.openFile(item, inSiblings: viewModel.files)
                                    }
                                    .onAppear {
                                        Task { await viewModel.loadMoreIfNeeded(currentItem: item) }
                                    }
                                }
                            }
                        }
                        .padding(.leading, 136)
                        .padding(.trailing, 80)
                        .focusSection()
                        .prefersDefaultFocus(true, in: dirFocusScope)
                    }
                }
                .padding(.top, 52)
                .padding(.bottom, 100)
            }
            .ignoresSafeArea(edges: .top)
        }
        .toolbar(.hidden, for: .navigationBar)
        .focusScope(dirFocusScope)
        .task {
            if viewModel.files.isEmpty {
                await viewModel.reload()
            }
            focusFirstFileIfNeeded()
        }
        .onChange(of: viewModel.files.first?.fid) { _, _ in
            focusFirstFileIfNeeded()
        }
        .onChange(of: appState.activeVideoSession) { _, newValue in
            if newValue == nil, let id = lastSelectedFileID {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    focusedFileID = id
                }
            }
        }
        .sheet(isPresented: $showFilterSheet) {
            TVOptionPickerSheet(
                title: "按文件类型筛选",
                options: QuarkFileCategory.allCases.map {
                    TVOptionItem(id: String($0.id), title: $0.title, subtitle: nil, icon: $0.iconName)
                },
                selectedID: String(viewModel.category.id)
            ) { chosenID in
                if let cat = QuarkFileCategory.allCases.first(where: { String($0.id) == chosenID }) {
                    viewModel.category = cat
                    Task { await viewModel.reload() }
                }
            }
        }
        .sheet(isPresented: $showSortSheet) {
            let currentSortKey = "\(viewModel.sortField.rawValue)_\(viewModel.descending ? "desc" : "asc")"
            TVOptionPickerSheet(
                title: "文件排序方式",
                options: [
                    TVOptionItem(id: "3_desc", title: "按修改时间 · 最新优先（降序）", subtitle: nil, icon: "clock.arrow.circlepath"),
                    TVOptionItem(id: "3_asc", title: "按修改时间 · 最早优先（升序）", subtitle: nil, icon: "clock"),
                    TVOptionItem(id: "1_asc", title: "按文件名称 · 正序（A → Z）", subtitle: nil, icon: "textformat.abc"),
                    TVOptionItem(id: "1_desc", title: "按文件名称 · 倒序（Z → A）", subtitle: nil, icon: "textformat")
                ],
                selectedID: currentSortKey
            ) { chosenID in
                switch chosenID {
                case "3_desc":
                    viewModel.sortField = .updatedAt
                    viewModel.descending = true
                case "3_asc":
                    viewModel.sortField = .updatedAt
                    viewModel.descending = false
                case "1_asc":
                    viewModel.sortField = .fileName
                    viewModel.descending = false
                case "1_desc":
                    viewModel.sortField = .fileName
                    viewModel.descending = true
                default:
                    break
                }
                Task { await viewModel.reload() }
            }
        }
        .onChange(of: focusedFileID) { _, newID in
            if let newID {
                lastSelectedFileID = newID
            }
        }
    }

    private func focusFirstFileIfNeeded() {
        guard !didApplyInitialFocus, let targetID = lastSelectedFileID ?? viewModel.files.first?.fid else {
            return
        }
        didApplyInitialFocus = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
            if focusedFileID == nil {
                focusedFileID = targetID
            }
        }
    }
}

public struct TVOptionItem: Identifiable, Hashable {
    public let id: String
    public let title: String
    public let subtitle: String?
    public let icon: String?

    public init(id: String, title: String, subtitle: String? = nil, icon: String? = nil) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.icon = icon
    }
}

public struct TVOptionPickerSheet: View {
    @Environment(\.dismiss) private var dismiss
    public let title: String
    public let options: [TVOptionItem]
    public let selectedID: String
    public let onSelect: (String) -> Void

    public var body: some View {
        ZStack {
            TVTheme.appBackground.ignoresSafeArea()

            VStack(alignment: .leading, spacing: 26) {
                Text(title)
                    .font(.system(size: 36, weight: .bold))
                    .foregroundStyle(.white)

                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 14) {
                        ForEach(options) { item in
                            let isSelected = (item.id == selectedID)
                            Button {
                                onSelect(item.id)
                                dismiss()
                            } label: {
                                OptionRowBody(item: item, isSelected: isSelected)
                            }
                            .buttonStyle(TVListRowButtonStyle())
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                }
                .scrollClipDisabled()
            }
            .frame(maxWidth: 820)
            .padding(.vertical, 64)
            .padding(.horizontal, 48)
        }
    }

    private struct OptionRowBody: View {
        @Environment(\.isFocused) private var isFocused
        let item: TVOptionItem
        let isSelected: Bool

        var body: some View {
            HStack(spacing: 18) {
                if let icon = item.icon {
                    Image(systemName: icon)
                        .font(.system(size: 24, weight: .medium))
                        .foregroundStyle(isFocused ? Color.black.opacity(0.8) : Color.white.opacity(0.72))
                        .frame(width: 32)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.title)
                        .font(.system(size: 24, weight: isSelected ? .bold : .medium))
                        .foregroundStyle(isFocused ? Color.black : Color.white.opacity(0.94))
                    if let subtitle = item.subtitle {
                        Text(subtitle)
                            .font(.system(size: 17))
                            .foregroundStyle(isFocused ? Color.black.opacity(0.60) : Color.white.opacity(0.50))
                    }
                }
                Spacer()
                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundStyle(isFocused ? Color.black : Color.white)
                }
            }
            .padding(.horizontal, 26)
            .padding(.vertical, 20)
        }
    }
}

private struct FolderCoverSurface: View {
    var body: some View {
        ZStack {
            LinearGradient(
                colors: [Color(red: 0.14, green: 0.21, blue: 0.34), Color(red: 0.07, green: 0.09, blue: 0.15)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            RadialGradient(
                colors: [Color.white.opacity(0.08), .clear],
                center: .topTrailing,
                startRadius: 10,
                endRadius: 210
            )
            Image(systemName: "folder.fill")
                .font(.system(size: 56, weight: .light))
                .foregroundStyle(.white.opacity(0.88))
        }
        .frame(maxWidth: .infinity)
        .aspectRatio(16.0 / 9.5, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.white.opacity(0.11), lineWidth: 1)
        )
    }
}

private struct FileDirectoryListLabel: View {
    @Environment(\.isFocused) private var isFocused
    let file: QuarkFileItem

    var body: some View {
        HStack(spacing: 22) {
            Image(systemName: "folder.fill")
                .font(.system(size: 28, weight: .medium))
                .foregroundStyle(isFocused ? Color.black.opacity(0.85) : TVTheme.accentCyan)
                .frame(width: 44)
            VStack(alignment: .leading, spacing: 4) {
                Text(file.filename)
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(isFocused ? Color.black : Color.white.opacity(0.95))
                    .lineLimit(1)
                Text(file.updatedAt > 0 ? "文件夹 · \(TVFormatters.relativeDate(file.updatedDate))" : "文件夹")
                    .font(.system(size: 19))
                    .foregroundStyle(isFocused ? Color.black.opacity(0.62) : Color.white.opacity(0.50))
            }
            Spacer()
            Image(systemName: "chevron.right")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(isFocused ? Color.black.opacity(0.55) : Color.white.opacity(0.40))
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 20)
    }
}
