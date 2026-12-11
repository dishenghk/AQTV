import SwiftUI

struct SubscriptionsView: View {
    @EnvironmentObject private var appState: AppState
    @ObservedObject var store: SubscriptionStore

    @State private var selectedPwdID: String?
    @FocusState private var focusedPwdID: String?
    @Namespace private var pageFocusScope

    private var displayedSubscriptions: [QuarkShareSubscription] {
        store.subscriptions.filter { store.isVisibleInRecentList($0) }
    }

    private var selectedSubscription: QuarkShareSubscription? {
        if let id = selectedPwdID, let match = displayedSubscriptions.first(where: { $0.pwdID == id }) {
            return match
        }
        return displayedSubscriptions.first
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            TVTheme.appBackground.ignoresSafeArea()

            VStack(alignment: .leading, spacing: 26) {
                headerBar

                if store.isLoading && store.subscriptions.isEmpty {
                    loadingState
                } else if let error = store.errorMessage, store.subscriptions.isEmpty {
                    errorState(error)
                } else if displayedSubscriptions.isEmpty {
                    emptyState
                } else {
                    masterDetailStage
                }
            }
            .padding(.leading, 136)
            .padding(.trailing, 80)
            .padding(.top, 52)
            .padding(.bottom, 44)
        }
        .ignoresSafeArea(edges: .top)
        .toolbar(.hidden, for: .navigationBar)
        .focusScope(pageFocusScope)
        .task {
            await store.refresh()
            if let first = displayedSubscriptions.first {
                if selectedPwdID == nil {
                    selectedPwdID = first.pwdID
                }
                if focusedPwdID == nil {
                    focusedPwdID = first.pwdID
                }
            }
            if let current = selectedSubscription {
                await store.loadIncUpdatesIfNeeded(for: current, force: true)
            }
        }
        .task(id: selectedSubscription?.pwdID) {
            guard let selected = selectedSubscription else { return }
            await store.loadIncUpdatesIfNeeded(for: selected)
        }
        .onChange(of: focusedPwdID) { _, newID in
            guard let newID else { return }
            selectedPwdID = newID
            if let sub = store.subscriptions.first(where: { $0.pwdID == newID }) {
                Task { await store.loadIncUpdatesIfNeeded(for: sub) }
            }
        }
    }

    // MARK: - Top Header Bar

    private var headerBar: some View {
        HStack(alignment: .center, spacing: 16) {
            Text("订阅更新")
                .font(.system(size: 36, weight: .bold))
                .foregroundStyle(.white)

            if store.pendingUpdateCount > 0 {
                Text("\(store.pendingUpdateCount) 条待更新")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(TVTheme.vipGold)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .background(TVTheme.vipGold.opacity(0.16), in: Capsule())
            }

            Spacer()
        }
    }

    // MARK: - Master-Detail Split Stage

    private var masterDetailStage: some View {
        HStack(alignment: .top, spacing: 36) {
            // 左侧订阅清单：默认首选焦点，聚焦预览右侧更新列表，按确认键直接触发更新（已入盘则直接起播）
            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(spacing: 14) {
                    ForEach(displayedSubscriptions) { sub in
                        SubscriptionListRow(
                            subscription: sub,
                            isSelected: selectedSubscription?.pwdID == sub.pwdID,
                            isPending: store.isPending(sub),
                            effectiveUpdateCount: max(sub.fileUpdateCount, store.incFilesByPwdID[sub.pwdID]?.count ?? 0),
                            syncState: store.syncStateByPwdID[sub.pwdID] ?? .idle,
                            focusedPwdID: $focusedPwdID
                        ) {
                            handleRowSelect(sub)
                        }
                    }
                }
                .padding(.vertical, 6)
            }
            .scrollClipDisabled()
            .frame(width: 540)
            .focusSection()
            .prefersDefaultFocus(true, in: pageFocusScope)

            // 右侧纯增量更新文件预览区
            if let selected = selectedSubscription {
                detailPanel(for: selected)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .focusSection()
            }
        }
    }

    private func handleRowSelect(_ sub: QuarkShareSubscription) {
        selectedPwdID = sub.pwdID
        guard sub.isAvailable else { return }

        let state = store.syncStateByPwdID[sub.pwdID] ?? .idle
        switch state {
        case .saving:
            return
        case .synced(let videos, _):
            if let latest = videos.first {
                appState.openVideo(latest, siblings: videos)
            }
        case .idle, .failed:
            if store.isPending(sub) || (store.incFilesByPwdID[sub.pwdID]?.isEmpty == false) {
                Task { await store.syncToDrive(subscription: sub) }
            } else if store.binding(for: sub) != nil {
                Task {
                    let videos = await store.loadBoundFolderVideos(for: sub)
                    if let latest = videos.first {
                        appState.openVideo(latest, siblings: videos)
                    } else {
                        await store.syncToDrive(subscription: sub)
                    }
                }
            } else {
                Task { await store.syncToDrive(subscription: sub) }
            }
        }
    }

    // MARK: - Right Detail Panel (Pure Updated Files Preview)

    private func detailPanel(for sub: QuarkShareSubscription) -> some View {
        let incFiles = store.incFilesByPwdID[sub.pwdID] ?? []
        let isLoadingInc = store.loadingIncPwdIDs.contains(sub.pwdID)
        let syncState = store.syncStateByPwdID[sub.pwdID] ?? .idle
        let pending = store.isPending(sub)

        return VStack(alignment: .leading, spacing: 20) {
            // 1. 订阅标题与状态
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center, spacing: 12) {
                    Text(sub.displayTitle)
                        .font(.system(size: 32, weight: .bold))
                        .foregroundStyle(.white)
                        .lineLimit(2)
                    Spacer(minLength: 12)
                    statusBadge(for: sub, pending: pending, syncState: syncState)
                }

                HStack(spacing: 16) {
                    Text(actionHintText(for: sub, pending: pending, syncState: syncState))
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(.white.opacity(0.68))

                    if sub.size > 0 {
                        Text("· \(TVFormatters.fileSize(sub.size))")
                            .font(.system(size: 18, weight: .medium))
                            .foregroundStyle(.white.opacity(0.48))
                    }

                    if let updatedDate = sub.effectiveUpdatedDate {
                        Text("· 更新于 \(TVFormatters.relativeDate(updatedDate))")
                            .font(.system(size: 18, weight: .medium))
                            .foregroundStyle(.white.opacity(0.48))
                    }
                }
            }

            if case let .saving(statusText) = syncState {
                HStack(spacing: 12) {
                    ProgressView().tint(.white)
                    Text(statusText)
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.92))
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 10)
                .background(Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            } else if case let .failed(msg) = syncState {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(TVTheme.vipGold)
                    Text("\(msg)（按确认键重试）")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(.white.opacity(0.88))
                        .lineLimit(2)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(Color.red.opacity(0.22), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }

            Divider().overlay(Color.white.opacity(0.10))

            // 2. 本次更新文件列表
            HStack {
                Text(incFiles.isEmpty ? "本次更新文件" : "本次更新文件 (\(incFiles.count))")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.82))
                Spacer()
                if isLoadingInc {
                    ProgressView()
                        .scaleEffect(0.85)
                        .tint(.white.opacity(0.78))
                }
            }

            if isLoadingInc && incFiles.isEmpty {
                HStack(spacing: 12) {
                    ProgressView().tint(.white.opacity(0.75))
                    Text("正在拉取本次更新文件…")
                        .font(.system(size: 19))
                        .foregroundStyle(.white.opacity(0.58))
                }
                .padding(.top, 20)
            } else if let incErr = store.incErrorByPwdID[sub.pwdID] {
                VStack(alignment: .leading, spacing: 10) {
                    Text("拉取新增文件失败：\(incErr)")
                        .font(.system(size: 19, weight: .medium))
                        .foregroundStyle(TVTheme.vipGold)
                    Text("按右上角刷新或重新聚焦可重试")
                        .font(.system(size: 16))
                        .foregroundStyle(.white.opacity(0.52))
                }
                .padding(.top, 16)
            } else if incFiles.isEmpty {
                if !sub.isAvailable {
                    Text("该分享链接已失效，无法获取更新文件")
                        .font(.system(size: 20, weight: .medium))
                        .foregroundStyle(.white.opacity(0.58))
                        .padding(.top, 16)
                } else if sub.hasPendingUpdates && !sub.isUpdatedWithinDays(7) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("该订阅更新较早，已超过夸克增量明细保留期")
                            .font(.system(size: 20, weight: .medium))
                            .foregroundStyle(.white.opacity(0.74))
                        Text("为避免重复全量转存 \(TVFormatters.fileSize(sub.size))，请在手机夸克 App 中处理此条历史更新。")
                            .font(.system(size: 17))
                            .foregroundStyle(.white.opacity(0.48))
                    }
                    .padding(.top, 16)
                } else {
                    Text("暂无未同步的新增文件")
                        .font(.system(size: 20, weight: .medium))
                        .foregroundStyle(.white.opacity(0.58))
                        .padding(.top, 16)
                }
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(spacing: 12) {
                        ForEach(incFiles) { file in
                            SubscriptionIncFileRow(
                                file: file,
                                syncedVideos: syncedVideos(from: syncState)
                            ) { matchedVideo, allVideos in
                                appState.openVideo(matchedVideo, siblings: allVideos)
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
            }

            Spacer(minLength: 0)
        }
        .padding(32)
        .background {
            TVSmokedGlassSurface(
                shape: RoundedRectangle(cornerRadius: 26, style: .continuous),
                darkOpacity: 0.56,
                borderOpacity: 0.14
            )
        }
    }

    private func actionHintText(
        for sub: QuarkShareSubscription,
        pending: Bool,
        syncState: SubscriptionStore.SyncState
    ) -> String {
        if !sub.isAvailable { return "该分享已失效" }
        switch syncState {
        case .saving:
            return "正在更新至网盘"
        case .synced(let videos, _):
            return videos.isEmpty ? "已更新至网盘" : "已入盘 · 按确认键立即播放"
        case .failed:
            return "更新失败 · 按确认键重试"
        case .idle:
            return pending ? "按确认键直接更新到网盘" : "已是最新 · 按确认键同步或播放"
        }
    }

    @ViewBuilder
    private func statusBadge(
        for sub: QuarkShareSubscription,
        pending: Bool,
        syncState: SubscriptionStore.SyncState
    ) -> some View {
        if !sub.isAvailable {
            Text("已失效")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white.opacity(0.46))
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(Color.white.opacity(0.08), in: Capsule())
        } else if case .saving = syncState {
            HStack(spacing: 6) {
                ProgressView().scaleEffect(0.7).tint(.white)
                Text("更新中")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .background(Color.white.opacity(0.16), in: Capsule())
        } else if case .synced = syncState {
            Label("已入盘", systemImage: "checkmark.circle.fill")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Color.green.opacity(0.95))
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(Color.green.opacity(0.18), in: Capsule())
        } else if pending {
            let count = max(sub.fileUpdateCount, store.incFilesByPwdID[sub.pwdID]?.count ?? 0)
            Text(count > 0 ? "+\(count) 集待更新" : "有新更新")
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(TVTheme.vipGold)
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(TVTheme.vipGold.opacity(0.18), in: Capsule())
        } else {
            Text("已同步")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white.opacity(0.65))
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(Color.white.opacity(0.10), in: Capsule())
        }
    }

    private func syncedVideos(from state: SubscriptionStore.SyncState) -> [QuarkFileItem] {
        if case let .synced(videos, _) = state {
            return videos
        }
        return []
    }

    // MARK: - Empty / Loading / Error States

    private var loadingState: some View {
        VStack(spacing: 18) {
            ProgressView().scaleEffect(1.3).tint(.white)
            Text("正在加载网盘订阅…")
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(.white.opacity(0.7))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func errorState(_ message: String) -> some View {
        VStack(spacing: 20) {
            Image(systemName: "wifi.exclamationmark")
                .font(.system(size: 46))
                .foregroundStyle(TVTheme.vipGold)
            Text(message)
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(.white.opacity(0.84))
            Button("重新加载") {
                Task { await store.refresh() }
            }
            .buttonStyle(TVHeroButtonStyle(isPrimary: true))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyState: some View {
        VStack(spacing: 18) {
            Image(systemName: "checkmark.seal")
                .font(.system(size: 52))
                .foregroundStyle(.white.opacity(0.45))
            Text("近 7 天暂无新的订阅更新")
                .font(.system(size: 26, weight: .semibold))
                .foregroundStyle(.white.opacity(0.84))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Left Subscription List Row

private struct SubscriptionListRow: View {
    let subscription: QuarkShareSubscription
    let isSelected: Bool
    let isPending: Bool
    let effectiveUpdateCount: Int
    let syncState: SubscriptionStore.SyncState
    var focusedPwdID: FocusState<String?>.Binding
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(subscription.displayTitle)
                        .font(.system(size: 22, weight: isSelected ? .bold : .semibold))
                        .lineLimit(1)

                    HStack(spacing: 10) {
                        if let updatedDate = subscription.effectiveUpdatedDate {
                            Text(TVFormatters.relativeDate(updatedDate))
                        }
                        if subscription.size > 0 {
                            Text("· \(TVFormatters.fileSize(subscription.size))")
                        }
                    }
                    .font(.system(size: 16, weight: .medium))
                    .opacity(0.68)
                }

                Spacer(minLength: 10)

                trailingPill
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(SubscriptionRowButtonStyle(isSelected: isSelected, isDisabledLook: !subscription.isAvailable))
        .focused(focusedPwdID, equals: subscription.pwdID)
    }

    private var isRowFocused: Bool {
        focusedPwdID.wrappedValue == subscription.pwdID
    }

    @ViewBuilder
    private var trailingPill: some View {
        if !subscription.isAvailable {
            Text("失效")
                .font(.system(size: 14, weight: .semibold))
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(Color.white.opacity(0.10), in: Capsule())
        } else if case .saving = syncState {
            HStack(spacing: 6) {
                ProgressView()
                    .scaleEffect(0.72)
                    .tint(isRowFocused ? .white : .white)
                Text("更新中")
                    .font(.system(size: 15, weight: .bold))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(isRowFocused ? TVTheme.focusInk : Color.white.opacity(0.16), in: Capsule())
        } else if case .synced = syncState {
            if isRowFocused {
                Label("播放", systemImage: "play.fill")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 13)
                    .padding(.vertical, 6)
                    .background(TVTheme.focusInk, in: Capsule())
            } else {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 20))
                    .foregroundStyle(Color.green.opacity(0.9))
            }
        } else if isPending {
            let countLabel = effectiveUpdateCount > 0 ? "更新 +\(effectiveUpdateCount)" : "有更新"
            let compactLabel = effectiveUpdateCount > 0 ? "+\(effectiveUpdateCount)" : "新"
            if isRowFocused {
                Label(countLabel, systemImage: "icloud.and.arrow.down.fill")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 13)
                    .padding(.vertical, 6)
                    .background(TVTheme.focusInk, in: Capsule())
            } else if isSelected {
                Label(countLabel, systemImage: "icloud.and.arrow.down.fill")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(TVTheme.vipGold)
                    .padding(.horizontal, 13)
                    .padding(.vertical, 6)
                    .background(TVTheme.vipGold.opacity(0.22), in: Capsule())
            } else {
                Text(compactLabel)
                    .font(.system(size: 16, weight: .bold, design: .monospaced))
                    .foregroundStyle(TVTheme.vipGold)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 4)
                    .background(TVTheme.vipGold.opacity(0.20), in: Capsule())
            }
        } else {
            Text(isRowFocused ? "同步" : "已同步")
                .font(.system(size: 14, weight: isRowFocused ? .semibold : .medium))
                .foregroundStyle(isRowFocused ? .white : .white.opacity(0.55))
                .padding(.horizontal, isRowFocused ? 12 : 0)
                .padding(.vertical, isRowFocused ? 5 : 0)
                .background(isRowFocused ? TVTheme.focusInk.opacity(0.85) : Color.clear, in: Capsule())
        }
    }
}

private struct SubscriptionRowButtonStyle: ButtonStyle {
    let isSelected: Bool
    let isDisabledLook: Bool

    func makeBody(configuration: Configuration) -> some View {
        RowBody(configuration: configuration, isSelected: isSelected, isDisabledLook: isDisabledLook)
    }

    private struct RowBody: View {
        @Environment(\.isFocused) private var isFocused
        let configuration: Configuration
        let isSelected: Bool
        let isDisabledLook: Bool

        private let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)

        var body: some View {
            configuration.label
                .foregroundStyle(
                    isFocused
                        ? TVTheme.focusInk
                        : Color.white.opacity(isDisabledLook ? 0.45 : (isSelected ? 0.96 : 0.80))
                )
                .background {
                    if isFocused {
                        shape.fill(Color.white)
                    } else if isSelected {
                        shape
                            .fill(Color.white.opacity(0.16))
                            .overlay(shape.strokeBorder(Color.white.opacity(0.32), lineWidth: 1.2))
                    } else {
                        shape
                            .fill(Color.white.opacity(0.06))
                            .overlay(shape.strokeBorder(Color.white.opacity(0.10), lineWidth: 0.8))
                    }
                }
                .scaleEffect(configuration.isPressed ? 0.98 : 1.0)
                .animation(.easeOut(duration: 0.16), value: isFocused)
        }
    }
}

// MARK: - Right Incremental File Row

private struct SubscriptionIncFileRow: View {
    let file: QuarkShareIncUpdateFile
    let syncedVideos: [QuarkFileItem]
    let onPlaySynced: (QuarkFileItem, [QuarkFileItem]) -> Void

    private var matchedPlayableVideo: QuarkFileItem? {
        guard file.isVideo else { return nil }
        return syncedVideos.first(where: { $0.filename == file.fileName })
    }

    var body: some View {
        let matched = matchedPlayableVideo
        Button {
            if let matched {
                onPlaySynced(matched, syncedVideos)
            }
        } label: {
            HStack(spacing: 16) {
                Color.clear
                    .frame(width: 152, height: 86)
                    .overlay {
                        if let raw = file.thumbnailURL, let url = URL(string: raw) {
                            AsyncImage(url: url) { phase in
                                if let image = phase.image {
                                    image.resizable().scaledToFill()
                                } else {
                                    TVCinemaArtwork(title: file.fileName, seed: file.fid, compact: true)
                                }
                            }
                        } else {
                            TVCinemaArtwork(title: file.fileName, seed: file.fid, compact: true)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                VStack(alignment: .leading, spacing: 6) {
                    Text(file.fileName)
                        .font(.system(size: 20, weight: .semibold))
                        .lineLimit(1)

                    HStack(spacing: 12) {
                        Text(file.isVideo ? "视频" : (file.isSubtitle ? "字幕" : "文件"))
                            .font(.system(size: 14, weight: .semibold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2)
                            .background(Color.white.opacity(0.14), in: Capsule())

                        if file.size > 0 {
                            Text(TVFormatters.fileSize(file.size))
                        }
                        if file.updatedAt > 0 {
                            Text("· \(TVFormatters.relativeDate(Date(timeIntervalSince1970: Double(file.updatedAt) / 1000.0)))")
                        }
                    }
                    .font(.system(size: 16, weight: .medium))
                    .opacity(0.68)
                }

                Spacer()

                if matched != nil {
                    Label("播放", systemImage: "play.fill")
                        .font(.system(size: 16, weight: .bold))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .background(Color.white.opacity(0.18), in: Capsule())
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(SubscriptionRowButtonStyle(isSelected: false, isDisabledLook: false))
    }
}
