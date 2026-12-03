import SwiftUI

struct RootView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.resetFocus) private var resetFocus
    @State private var selectedTab: MainTab = .home

    @FocusState private var focusedTab: MainTab?
    @Namespace private var rootFocusScope
    @State private var sidebarAutoCollapseTask: Task<Void, Never>?

    enum MainTab: CaseIterable, Hashable {
        case search
        case home
        case subscriptions
        case files
        case profile

        var title: String {
            switch self {
            case .search: "搜索"
            case .home: "首页"
            case .subscriptions: "订阅"
            case .files: "全部文件"
            case .profile: "我的"
            }
        }

        var symbol: String {
            switch self {
            case .search: "magnifyingglass"
            case .home: "house.fill"
            case .subscriptions: "play.square.stack.fill"
            case .files: "folder.fill"
            case .profile: "person.crop.circle.fill"
            }
        }
    }

    private var isSidebarExpanded: Bool {
        focusedTab != nil
    }

    var body: some View {
        Group {
            if appState.isCheckingSession {
                splashView
            } else if appState.isAuthenticated {
                mainTabView
            } else {
                LoginView(apiClient: appState.apiClient)
            }
        }
        .task {
            if let tabArg = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--demo-tab=") }) {
                let value = tabArg.replacingOccurrences(of: "--demo-tab=", with: "")
                switch value {
                case "subscriptions": selectedTab = .subscriptions
                case "files": selectedTab = .files
                case "search": selectedTab = .search
                case "profile": selectedTab = .profile
                default: selectedTab = .home
                }
            }
            await appState.bootstrapSession()
        }
        .fullScreenCover(item: $appState.activeVideoSession) { session in
            VideoPlayerView(
                session: session,
                apiClient: appState.apiClient,
                historyStore: appState.historyStore,
                settings: appState.settings
            )
        }
        .fullScreenCover(item: $appState.activeAudioSession) { session in
            AudioPlayerView(session: session, apiClient: appState.apiClient)
        }
        .fullScreenCover(item: $appState.activePhotoSession) { session in
            PhotoViewerView(session: session, apiClient: appState.apiClient)
        }
    }

    private var splashView: some View {
        ZStack {
            TVTheme.appBackground
            VStack(spacing: 24) {
                ZStack {
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [Color(red: 0.28, green: 0.62, blue: 1.0), Color(red: 0.14, green: 0.34, blue: 0.88)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .frame(width: 92, height: 92)
                    Image(systemName: "cloud.fill")
                        .font(.system(size: 44, weight: .semibold))
                        .foregroundStyle(.white)
                }
                Text("夸克网盘")
                    .font(.system(size: 40, weight: .bold))
                    .foregroundStyle(.white)
                ProgressView()
                    .tint(.white.opacity(0.8))
            }
        }
    }

    private var mainTabView: some View {
        ZStack(alignment: .leading) {
            // 全出血 100% 影院内容区（直接切换页面，避免隐藏 TabView 劫持 tvOS 焦点树）
            Group {
                page(selectedTab)
            }
            .id(selectedTab)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .prefersDefaultFocus(true, in: rootFocusScope)

            // 侧边栏展开时，为背景叠加一层极轻柔的暗角保护对比度
            if isSidebarExpanded {
                LinearGradient(
                    stops: [
                        .init(color: Color.black.opacity(0.45), location: 0.0),
                        .init(color: .clear, location: 0.42)
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
                .ignoresSafeArea()
                .allowsHitTesting(false)
                .transition(.opacity)
            }

            // Apple TV 悬浮暗烟熏毛玻璃侧边栏（聚焦展开，按确认键/右键/返回键自动收起）
            floatingSidebar
                .padding(.leading, 36)
                .padding(.vertical, 40)
                .ignoresSafeArea(.container, edges: .vertical)
                .focusSection()
                .onMoveCommand { direction in
                    handleSidebarMove(direction)
                }
                .onExitCommand {
                    if isSidebarExpanded {
                        collapseSidebarIntoContent()
                    }
                }
                .zIndex(2)
        }
        .ignoresSafeArea(.container, edges: .leading)
        .background { TVTheme.appBackground }
        .focusScope(rootFocusScope)
        .animation(.spring(response: 0.30, dampingFraction: 0.86), value: isSidebarExpanded)
        .onChange(of: focusedTab) { previous, tab in
            guard let tab else {
                sidebarAutoCollapseTask?.cancel()
                sidebarAutoCollapseTask = nil
                return
            }
            if previous == nil && tab != selectedTab {
                focusedTab = selectedTab
            } else {
                selectedTab = tab
            }
            scheduleSidebarAutoCollapse()
        }
        .onAppear {
            collapseSidebarIntoContent()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                if focusedTab != nil {
                    collapseSidebarIntoContent()
                }
            }
        }
    }

    private func scheduleSidebarAutoCollapse() {
        sidebarAutoCollapseTask?.cancel()
        sidebarAutoCollapseTask = Task {
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard !Task.isCancelled else { return }
            if focusedTab != nil {
                collapseSidebarIntoContent()
            }
        }
    }

    private var floatingSidebar: some View {
        let profile = appState.userProfile
        let expanded = isSidebarExpanded

        return VStack(alignment: .leading, spacing: expanded ? 12 : 8) {
            if expanded {
                // Apple TV 官方同款顶部：真实用户头像 + 昵称 + 实时时钟
                HStack(spacing: 14) {
                    TVUserAvatarView(
                        avatarURL: profile?.avatarURL,
                        nickname: profile?.nickname ?? "夸克用户",
                        size: 46
                    )

                    Text(profile?.nickname ?? "夸克用户")
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.92))
                        .lineLimit(1)

                    Spacer(minLength: 8)

                    TimelineView(.periodic(from: .now, by: 30)) { context in
                        Text(context.date, format: .dateTime.hour().minute())
                            .font(.system(size: 19, weight: .medium, design: .rounded))
                            .foregroundStyle(.white.opacity(0.45))
                    }
                }
                .padding(.horizontal, 14)
                .padding(.top, 10)
                .padding(.bottom, 18)
            } else {
                // 收起态顶部精致小头像锚点
                TVUserAvatarView(
                    avatarURL: profile?.avatarURL,
                    nickname: profile?.nickname ?? "夸克用户",
                    size: 40
                )
                .frame(maxWidth: .infinity)
                .padding(.top, 6)
                .padding(.bottom, 6)
            }

            ForEach(MainTab.allCases, id: \.self) { tab in
                SidebarTabButton(
                    tab: tab,
                    isSelected: selectedTab == tab,
                    expanded: expanded,
                    focusedTab: $focusedTab,
                    subscriptionStore: appState.subscriptionStore
                ) {
                    selectedTab = tab
                    collapseSidebarIntoContent()
                }
                .accessibilityLabel(tab.title)
                .accessibilityAddTraits(selectedTab == tab ? .isSelected : [])
            }
        }
        .padding(.horizontal, expanded ? 16 : 8)
        .padding(.vertical, expanded ? 22 : 10)
        .frame(width: expanded ? 336 : 70)
        .background {
            let shape = RoundedRectangle(cornerRadius: expanded ? 34 : 35, style: .continuous)
            if #available(tvOS 26, *) {
                ZStack {
                    shape.fill(TVTheme.glassDarkFill.opacity(expanded ? 0.68 : 0.56))
                        .glassEffect(.regular.tint(TVTheme.glassDarkFill.opacity(0.45)), in: shape)
                    shape.strokeBorder(
                        LinearGradient(
                            colors: [.white.opacity(expanded ? 0.18 : 0.13), .white.opacity(0.05)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 0.9
                    )
                }
            } else {
                TVSmokedGlassSurface(
                    shape: shape,
                    darkOpacity: expanded ? 0.68 : 0.58,
                    borderOpacity: expanded ? 0.15 : 0.11
                )
            }
        }
        .shadow(color: .black.opacity(expanded ? 0.45 : 0.25), radius: expanded ? 34 : 18, y: 12)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func handleSidebarMove(_ direction: MoveCommandDirection) {
        guard let current = focusedTab else { return }
        let tabs = MainTab.allCases
        switch direction {
        case .right:
            selectedTab = current
            collapseSidebarIntoContent()
        case .up:
            if let idx = tabs.firstIndex(of: current), idx > 0 {
                focusedTab = tabs[idx - 1]
            }
        case .down:
            if let idx = tabs.firstIndex(of: current), idx + 1 < tabs.count {
                focusedTab = tabs[idx + 1]
            }
        case .left:
            break
        @unknown default:
            break
        }
    }

    private func collapseSidebarIntoContent() {
        focusedTab = nil
        DispatchQueue.main.async {
            resetFocus(in: rootFocusScope)
        }
    }

    @ViewBuilder
    private func page(_ tab: MainTab) -> some View {
        switch tab {
        case .home: HomeView(apiClient: appState.apiClient)
        case .subscriptions: SubscriptionsView(store: appState.subscriptionStore)
        case .files: FileBrowserView(apiClient: appState.apiClient)
        case .search: SearchView(apiClient: appState.apiClient)
        case .profile: ProfileSettingsView()
        }
    }
}

private struct SidebarTabButton: View {
    let tab: RootView.MainTab
    let isSelected: Bool
    let expanded: Bool
    var focusedTab: FocusState<RootView.MainTab?>.Binding
    @ObservedObject var subscriptionStore: SubscriptionStore
    let action: () -> Void

    private var badgeCount: Int {
        tab == .subscriptions ? subscriptionStore.pendingUpdateCount : 0
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 16) {
                ZStack(alignment: .topTrailing) {
                    Image(systemName: tab.symbol)
                        .font(.system(size: expanded ? 23 : 22, weight: .semibold))
                        .frame(width: expanded ? 30 : 54, height: expanded ? 30 : 54)

                    if !expanded && badgeCount > 0 {
                        Circle()
                            .fill(TVTheme.vipGold)
                            .frame(width: 9, height: 9)
                            .offset(x: -10, y: 11)
                    }
                }

                if expanded {
                    Text(tab.title)
                        .font(.system(size: 24, weight: isSelected ? .semibold : .medium))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    if badgeCount > 0 {
                        Text(badgeCount > 99 ? "99+" : "\(badgeCount)")
                            .font(.system(size: 16, weight: .bold, design: .monospaced))
                            .foregroundStyle(TVTheme.focusInk)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 3)
                            .background(TVTheme.vipGold, in: Capsule())
                    }
                }
            }
            .padding(.horizontal, expanded ? 18 : 0)
            .padding(.vertical, expanded ? 14 : 0)
        }
        .buttonStyle(SidebarItemButtonStyle(selected: isSelected, expanded: expanded))
        .focused(focusedTab, equals: tab)
    }
}

private struct SidebarItemButtonStyle: ButtonStyle {
    let selected: Bool
    let expanded: Bool

    func makeBody(configuration: Configuration) -> some View {
        BodyView(configuration: configuration, selected: selected, expanded: expanded)
    }

    private struct BodyView: View {
        @Environment(\.isFocused) private var isFocused
        let configuration: Configuration
        let selected: Bool
        let expanded: Bool

        var body: some View {
            configuration.label
                .foregroundStyle(
                    isFocused
                        ? TVTheme.focusInk
                        : Color.white.opacity(selected ? 0.98 : 0.62)
                )
                .background {
                    if isFocused {
                        Capsule().fill(TVTheme.surfaceFocused)
                    } else if selected {
                        Capsule().fill(Color.white.opacity(expanded ? 0.12 : 0.14))
                    }
                }
                .scaleEffect(configuration.isPressed ? 0.97 : (isFocused ? 1.03 : 1.0))
                .animation(.spring(response: 0.22, dampingFraction: 0.84), value: isFocused)
        }
    }
}
