import SwiftUI

struct HomeView: View {
    @Environment(\.scenePhase) private var scenePhase
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var historyStore: WatchHistoryStore
    @StateObject private var viewModel: HomeViewModel

    private let contentLeading: CGFloat = 136
    private let contentTrailing: CGFloat = 80

    init(apiClient: QuarkAPIClient) {
        _viewModel = StateObject(wrappedValue: HomeViewModel(apiClient: apiClient))
    }

    private var unfinished: [WatchHistoryEntry] {
        historyStore.entries.filter { !$0.isCompleted }
    }

    var body: some View {
        let continuing = unfinished
        let heroVideo = continuing.first?.toFileItem()
            ?? viewModel.recentVideos.first
            ?? historyStore.entries.first?.toFileItem()
        // 避免顶部舞台与下方唯一一张继续观看卡片视觉重复
        let shelfContinuing = continuing.count > 1 ? continuing : []

        return NavigationStack {
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 46) {
                    if let hero = heroVideo {
                        cinematicHeroStage(for: hero)
                    } else {
                        compactEmptyHero
                    }

                    if !shelfContinuing.isEmpty {
                        shelfSection(title: "继续观看") {
                            LazyHStack(spacing: 34) {
                                ForEach(shelfContinuing) { entry in
                                    let item = entry.toFileItem()
                                    VideoPosterCard(file: item, progress: entry.progress) {
                                        appState.openFile(item, inSiblings: viewModel.recentVideos)
                                    }
                                }
                            }
                            .padding(.leading, contentLeading)
                            .padding(.trailing, contentTrailing)
                            .padding(.vertical, 14)
                        }
                    }

                    if !viewModel.recentVideos.isEmpty {
                        shelfSection(title: "最近") {
                            LazyHStack(spacing: 34) {
                                ForEach(viewModel.recentVideos) { video in
                                    VideoPosterCard(
                                        file: video,
                                        progress: historyStore.entry(for: video.fid)?.progress
                                    ) {
                                        appState.openFile(video, inSiblings: viewModel.recentVideos)
                                    }
                                }
                            }
                            .padding(.leading, contentLeading)
                            .padding(.trailing, contentTrailing)
                            .padding(.vertical, 14)
                        }
                    }

                    if !viewModel.rootFolders.isEmpty {
                        shelfSection(title: "文件夹") {
                            LazyHStack(spacing: 28) {
                                ForEach(viewModel.rootFolders) { folder in
                                    NavigationLink(value: folder) {
                                        FolderShortcutCard(folder: folder)
                                    }
                                    .buttonStyle(.card)
                                }
                            }
                            .padding(.leading, contentLeading)
                            .padding(.trailing, contentTrailing)
                            .padding(.vertical, 14)
                        }
                    }

                    if viewModel.isLoading && viewModel.recentVideos.isEmpty {
                        HStack {
                            Spacer()
                            ProgressView("正在同步云端片单...")
                                .font(.system(size: 24))
                                .tint(.white)
                            Spacer()
                        }
                        .padding(.vertical, 80)
                    } else if let err = viewModel.errorMessage, viewModel.recentVideos.isEmpty {
                        VStack(spacing: 20) {
                            Text(err)
                                .font(.system(size: 24))
                                .foregroundStyle(.white.opacity(0.70))
                            Button("重新加载") {
                                Task { await viewModel.loadDashboard() }
                            }
                            .buttonStyle(TVHeroButtonStyle(isPrimary: true))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 60)
                    }
                }
                .padding(.bottom, 100)
            }
            .ignoresSafeArea(edges: [.top, .horizontal])
            .background { TVTheme.appBackground }
            .navigationDestination(for: QuarkFileItem.self) { folder in
                FileFolderDestinationView(
                    folder: folder,
                    apiClient: appState.apiClient
                )
            }
            .task {
                await viewModel.loadDashboard()
            }
            .onChange(of: scenePhase) { _, newPhase in
                if newPhase == .active {
                    Task { await viewModel.loadDashboard() }
                }
            }
        }
    }

    // MARK: - Apple TV Edge-to-Edge Cinema Stage (Feathered Artwork + Ambient Blending)

    private func cinematicHeroStage(for item: QuarkFileItem) -> some View {
        let saved = historyStore.entry(for: item.fid)
        let completed = saved?.isCompleted == true
        let playLabel = completed ? "重播" : (saved == nil ? "播放" : "继续")
        let title = TVFormatters.displayTitle(for: item.filename)
        let badges = TVFormatters.mediaBadges(for: item.filename)
        let artworkURL = item.thumbnailURL.flatMap { $0.isEmpty ? nil : URL(string: $0) }

        return ZStack(alignment: .bottomLeading) {
            // 1. 全宽剧照背景 + 柔和羽化融入深炭影院基底（彻底消除生硬矩形切割感）
            GeometryReader { geo in
                ZStack {
                    if let url = artworkURL {
                        // 底层环境氛围光（把剧照真实色调弥散到整个舞台）
                        AsyncImage(url: url) { phase in
                            if let image = phase.image {
                                image
                                    .resizable()
                                    .scaledToFill()
                                    .frame(width: geo.size.width, height: geo.size.height)
                                    .blur(radius: 75)
                                    .opacity(0.36)
                            }
                        }

                        // 主剧照铺满全宽，柔和羽化左边缘与底边缘
                        AsyncImage(url: url) { phase in
                            if let image = phase.image {
                                image
                                    .resizable()
                                    .scaledToFill()
                                    .frame(width: geo.size.width, height: geo.size.height, alignment: .center)
                                    .clipped()
                            } else {
                                TVCinemaArtwork(title: title, seed: item.fid + item.filename)
                            }
                        }
                    } else {
                        TVCinemaArtwork(title: title, seed: item.fid + item.filename)
                    }
                }
            }
            .frame(height: 680)
            .clipped()

            // 2. 左侧平滑暗角（托起片名与操作按钮，不抢剧照主体）
            LinearGradient(
                stops: [
                    .init(color: TVTheme.backgroundTop.opacity(0.92), location: 0.0),
                    .init(color: TVTheme.backgroundTop.opacity(0.72), location: 0.28),
                    .init(color: TVTheme.backgroundTop.opacity(0.24), location: 0.54),
                    .init(color: .clear, location: 0.78)
                ],
                startPoint: .leading,
                endPoint: .trailing
            )

            // 3. 顶部微压暗 + 底部无缝融入下方片单基底
            LinearGradient(
                stops: [
                    .init(color: Color.black.opacity(0.34), location: 0.0),
                    .init(color: .clear, location: 0.22),
                    .init(color: TVTheme.backgroundTop.opacity(0.28), location: 0.62),
                    .init(color: TVTheme.backgroundTop, location: 1.0)
                ],
                startPoint: .top,
                endPoint: .bottom
            )

            // 4. 左下角极简 Apple TV 舞台排印
            VStack(alignment: .leading, spacing: 16) {
                Text(title)
                    .font(.system(size: 56, weight: .bold))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .shadow(color: .black.opacity(0.45), radius: 16, y: 4)
                    .frame(maxWidth: 880, alignment: .leading)

                HStack(spacing: 12) {
                    if let saved, !completed, saved.positionSeconds > 5, item.duration > 0 {
                        Text("\(TVFormatters.duration(saved.positionSeconds)) / \(TVFormatters.duration(Double(item.duration)))")
                    } else if item.duration > 0 {
                        Text(TVFormatters.duration(Double(item.duration)))
                    }
                    ForEach(badges, id: \.self) { badge in
                        TVSpecBadge(badge, prominent: true)
                    }
                }
                .font(.system(size: 20, weight: .medium, design: .monospaced))
                .foregroundStyle(.white.opacity(0.72))

                if let saved, !completed, saved.progress > 0.01 {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.white.opacity(0.22))
                            Capsule()
                                .fill(Color.white.opacity(0.95))
                                .frame(width: max(10, geo.size.width * saved.progress))
                        }
                    }
                    .frame(width: 280, height: 3.5)
                }

                Button {
                    appState.openFile(item, inSiblings: viewModel.recentVideos)
                } label: {
                    Label(playLabel, systemImage: "play.fill")
                }
                .buttonStyle(TVHeroButtonStyle(isPrimary: true))
                .padding(.top, 6)
            }
            .padding(.leading, contentLeading)
            .padding(.trailing, contentTrailing)
            .padding(.bottom, 44)
        }
        .frame(height: 680)
    }

    private var compactEmptyHero: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("夸克网盘")
                .font(.system(size: 50, weight: .bold))
            if let profile = appState.userProfile {
                Text("\(profile.nickname) · \(profile.vipLevelName)")
                    .font(.system(size: 22))
                    .foregroundStyle(.white.opacity(0.55))
            }
        }
        .padding(.leading, contentLeading)
        .padding(.trailing, contentTrailing)
        .padding(.top, 64)
    }

    private func shelfSection<Content: View>(
        title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.system(size: 28, weight: .bold))
                .foregroundStyle(.white.opacity(0.92))
                .padding(.leading, contentLeading)

            ScrollView(.horizontal, showsIndicators: false) {
                content()
            }
            .focusSection()
        }
    }
}

private struct FolderShortcutCard: View {
    let folder: QuarkFileItem

    var body: some View {
        HStack(spacing: 18) {
            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color.white.opacity(0.09))
                    .frame(width: 56, height: 56)
                Image(systemName: "folder.fill")
                    .font(.system(size: 26, weight: .medium))
                    .foregroundStyle(.white.opacity(0.86))
            }
            Text(folder.filename)
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
            Spacer(minLength: 10)
            Image(systemName: "chevron.right")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.white.opacity(0.36))
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 18)
        .frame(width: 340)
        .background {
            TVSmokedGlassSurface(
                shape: RoundedRectangle(cornerRadius: 20, style: .continuous),
                darkOpacity: 0.56,
                borderOpacity: 0.10
            )
        }
    }
}
