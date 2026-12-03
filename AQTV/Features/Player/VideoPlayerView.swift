import SwiftUI
import AVKit
import KSPlayer

struct VideoPlayerView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var viewModel: VideoPlayerViewModel
    @ObservedObject private var settings: AppSettingsStore

    enum ControlPanel: String, CaseIterable, Identifiable {
        case quality = "清晰度"
        case subtitle = "字幕"
        case audio = "倍速"
        case episodes = "选集"
        var id: String { rawValue }
    }

    enum ControlFocus: Hashable {
        case slider
        case panel(ControlPanel)
        case statsToggle
        case episode(String)
    }

    @State private var isControlsVisible = false
    @State private var initialFocus: ControlFocus = .slider
    @State private var activeSubPanel: ControlPanel?
    @State private var isScrubbing = false
    @State private var autoHideTask: Task<Void, Never>?
    @State private var lastExitAttemptAt: Date?

    init(
        session: VideoPlaybackSession,
        apiClient: QuarkAPIClient,
        historyStore: WatchHistoryStore,
        settings: AppSettingsStore
    ) {
        _viewModel = StateObject(
            wrappedValue: VideoPlayerViewModel(
                session: session,
                apiClient: apiClient,
                historyStore: historyStore,
                settings: settings
            )
        )
        self.settings = settings
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if viewModel.activeEngine == .ksPlayer {
                ksPlayerStage
            } else {
                nativeAVPlayerStage
            }

            // 顶部轻量 Toast（快进秒数 / 2.0x 倍速 / 清晰度切换 / 断点续播）
            if let toast = viewModel.toastMessage {
                VStack {
                    HStack(spacing: 10) {
                        if viewModel.isSpeedBoosting {
                            Image(systemName: "forward.fill")
                                .foregroundStyle(.white)
                        }
                        Text(toast)
                            .font(.system(size: 22, weight: .semibold))
                            .foregroundStyle(.white)
                    }
                    .padding(.horizontal, 28)
                    .padding(.vertical, 13)
                    .background { PlayerGlassSurface(shape: Capsule()) }
                    .padding(.top, 48)
                    Spacer()
                }
                .allowsHitTesting(false)
                .transition(.opacity)
            }

            // 卡顿缓冲 / 跳进度实时网速提示胶囊
            if viewModel.isLoading {
                PlayerLoadingBadgeView(telemetry: viewModel.telemetry)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            } else if viewModel.ksCoordinator.state == .paused && viewModel.errorMessage == nil {
                // Apple TV+ / Infuse 范式：暂停态在画面居中呈现极简半透明播放徽标（不抢焦点）
                Image(systemName: "play.fill")
                    .font(.system(size: 46, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.92))
                    .offset(x: 3)
                    .frame(width: 108, height: 108)
                    .background { PlayerGlassSurface(shape: Circle()) }
                    .allowsHitTesting(false)
                    .transition(.scale(scale: 0.90).combined(with: .opacity))
            }

            if let error = viewModel.errorMessage {
                VStack(spacing: 24) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 52))
                        .foregroundStyle(TVTheme.vipGold)
                    Text(error)
                        .font(.system(size: 26, weight: .medium))
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 780)
                    HStack(spacing: 22) {
                        Button("重试") {
                            viewModel.start()
                        }
                        .buttonStyle(TVHeroButtonStyle(isPrimary: true))

                        Button("返回") {
                            dismiss()
                        }
                        .buttonStyle(TVHeroButtonStyle(isPrimary: false))
                    }
                }
                .padding(44)
                .background { PlayerGlassSurface(shape: RoundedRectangle(cornerRadius: 28, style: .continuous)) }
            }
        }
        .onAppear {
            viewModel.start()
            let args = ProcessInfo.processInfo.arguments
            if args.contains("--demo-stats") {
                viewModel.isStatsOverlayVisible = true
            }
            if args.contains("--demo-scrub") {
                isScrubbing = true
                enterControls(focus: .slider, autoHide: false)
            } else if args.contains("--demo-quality") {
                activeSubPanel = .quality
                enterControls(focus: .panel(.quality), autoHide: false)
            } else if args.contains("--demo-subtitle") {
                activeSubPanel = .subtitle
                enterControls(focus: .panel(.subtitle), autoHide: false)
            } else if args.contains("--demo-audio") {
                activeSubPanel = .audio
                enterControls(focus: .panel(.audio), autoHide: false)
            } else if args.contains("--demo-episodes") {
                activeSubPanel = .episodes
                enterControls(focus: .episode(viewModel.currentFile.fid), autoHide: false)
            } else if args.contains("--demo-stats-focus") {
                viewModel.isStatsOverlayVisible = true
                enterControls(focus: .statsToggle, autoHide: false)
            } else if args.contains("--demo-hud") {
                enterControls(focus: .slider, autoHide: false)
            } else if args.contains("--demo-drawer") {
                activeSubPanel = .quality
                enterControls(focus: .panel(.quality), autoHide: false)
            }
        }
        .onDisappear {
            autoHideTask?.cancel()
            viewModel.stopAndSaveProgress()
        }
    }

    // MARK: - KSPlayer Stage (Playback State <-> Control State)

    private var ksPlayerStage: some View {
        ZStack {
            if let playURL = viewModel.ksPlayURL {
                KSVideoPlayer(
                    coordinator: viewModel.ksCoordinator,
                    url: playURL,
                    options: viewModel.ksOptions
                )
                .id(ObjectIdentifier(viewModel.ksCoordinator))
                .ignoresSafeArea()
            }

            // 播放态按键捕获器（任意核心按键切入控制态；控制态放行给原生 Focus Engine）
            SiriRemotePressCaptureView(
                isInterceptingNavigation: !isControlsVisible && viewModel.errorMessage == nil,
                onShortLeft: {
                    viewModel.skip(by: -15)
                    enterControls(focus: .slider)
                },
                onShortRight: {
                    viewModel.skip(by: 15)
                    enterControls(focus: .slider)
                },
                onLongRightStart: {
                    viewModel.startSpeedBoost()
                },
                onLongRightEnd: {
                    viewModel.stopSpeedBoost()
                },
                onShowControlsForSlider: {
                    enterControls(focus: .slider)
                },
                onShowControlsForEpisodes: {
                    if viewModel.episodes.count > 1 {
                        activeSubPanel = .episodes
                        enterControls(focus: .episode(viewModel.currentFile.fid))
                    } else {
                        enterControls(focus: .slider)
                    }
                },
                onPlayPause: {
                    viewModel.togglePlayPause()
                    enterControls(focus: .slider)
                }
            )
            .ignoresSafeArea()

            VStack(spacing: 0) {
                ZStack(alignment: .bottomTrailing) {
                    KSSubtitleOverlayView(model: viewModel.ksCoordinator.subtitleModel)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .ignoresSafeArea(.container, edges: !isControlsVisible ? .all : [.horizontal, .top])

                    // 透明技术统计浮层：默认停在右下角，控制态弹起时自动丝滑让位浮于控制台右上方
                    if viewModel.isStatsOverlayVisible {
                        PlayerStatsOverlayView(
                            telemetry: viewModel.telemetry,
                            qualityTitle: viewModel.activeQuality?.title
                        )
                        .padding(.trailing, 56)
                        .padding(.bottom, isControlsVisible ? 18 : 44)
                        .opacity(isScrubbing ? 0.25 : 1.0)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                    }
                }

                if isControlsVisible && viewModel.errorMessage == nil {
                    PlayerControlConsole(
                        viewModel: viewModel,
                        initialFocus: initialFocus,
                        activeSubPanel: $activeSubPanel,
                        isScrubbing: $isScrubbing,
                        onInteraction: {
                            scheduleAutoHideIfNeeded()
                        }
                    )
                    .onPlayPauseCommand {
                        viewModel.togglePlayPause()
                        scheduleAutoHideIfNeeded()
                    }
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(reduceMotion ? nil : .spring(response: 0.34, dampingFraction: 0.86), value: activeSubPanel)
            .animation(reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.88), value: isControlsVisible)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: viewModel.isStatsOverlayVisible)
        }
        .onExitCommand(perform: handleBackPress)
    }

    // MARK: - State Transitions

    private func enterControls(focus: ControlFocus, autoHide: Bool = true) {
        lastExitAttemptAt = nil
        initialFocus = focus
        if !isControlsVisible {
            withAnimation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.88)) {
                isControlsVisible = true
            }
        }
        if autoHide {
            scheduleAutoHideIfNeeded()
        } else {
            autoHideTask?.cancel()
        }
    }

    private func scheduleAutoHideIfNeeded() {
        autoHideTask?.cancel()
        if ProcessInfo.processInfo.arguments.contains("--demo-hud") { return }
        guard isControlsVisible, !isScrubbing else { return }
        autoHideTask = Task {
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard !Task.isCancelled else { return }
            let isPaused = (viewModel.ksCoordinator.playerLayer?.state == .paused)
            if !isPaused && !isScrubbing {
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.25)) {
                    activeSubPanel = nil
                    isControlsVisible = false
                }
            }
        }
    }

    private func handleBackPress() {
        if isScrubbing {
            lastExitAttemptAt = nil
            viewModel.scrubThumbnails.endScrubSession()
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                isScrubbing = false
            }
            scheduleAutoHideIfNeeded()
            return
        }
        if activeSubPanel != nil {
            lastExitAttemptAt = nil
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
                activeSubPanel = nil
            }
            scheduleAutoHideIfNeeded()
            return
        }
        if isControlsVisible {
            lastExitAttemptAt = nil
            autoHideTask?.cancel()
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
                isControlsVisible = false
            }
            return
        }

        // 报错页单按直接返回；纯播放态防误触（2.5 秒内再按一次返回键确认退出）
        if viewModel.errorMessage != nil {
            dismiss()
            return
        }

        let now = Date()
        if let last = lastExitAttemptAt, now.timeIntervalSince(last) <= 2.5 {
            lastExitAttemptAt = nil
            dismiss()
        } else {
            lastExitAttemptAt = now
            viewModel.showToast("再按一次返回键退出播放", durationSeconds: 2.5)
        }
    }

    // MARK: - Native AVPlayerViewController Stage (Optional Pure System Mode)

    private var nativeAVPlayerStage: some View {
        ZStack {
            NativeTVPlayerControllerRepresentable(
                player: viewModel.avPlayer,
                videoGravity: viewModel.videoGravity,
                availableQualities: viewModel.availableQualities,
                activeQualityID: viewModel.activeQuality?.id,
                playbackRate: viewModel.playbackRate,
                subtitleFiles: viewModel.subtitleFiles,
                activeSubtitleID: viewModel.activeSubtitleFile?.fid,
                episodes: viewModel.episodes,
                currentFileID: viewModel.currentFile.fid,
                onSelectQuality: { viewModel.switchQuality(to: $0) },
                onSelectRate: { viewModel.setPlaybackRate($0) },
                onSelectSubtitle: { viewModel.selectExternalSubtitle($0) },
                onAdjustSubtitleOffset: { viewModel.adjustSubtitleOffset($0) },
                onSelectEpisode: { viewModel.switchEpisode(to: $0) },
                onToggleGravity: { viewModel.toggleVideoGravity() }
            )
            .ignoresSafeArea()

            AVSubtitleOverlayView(
                state: viewModel.avSubtitleState,
                settings: settings
            )
        }
    }
}

// MARK: - Unified Player Smoked Glass Surface

private struct PlayerGlassSurface<S: InsettableShape>: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let shape: S

    var body: some View {
        ZStack {
            if reduceTransparency {
                shape.fill(TVTheme.glassDarkFill)
            } else if #available(tvOS 26, *) {
                shape.fill(TVTheme.glassDarkFill.opacity(0.68))
                    .glassEffect(.regular.tint(TVTheme.glassDarkFill.opacity(0.45)), in: shape)
            } else {
                TVSmokedGlassSurface(shape: shape, darkOpacity: 0.68, borderOpacity: 0.14)
            }
            shape.strokeBorder(
                LinearGradient(
                    colors: [.white.opacity(0.18), .white.opacity(0.05)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                lineWidth: 0.9
            )
        }
        .shadow(color: .black.opacity(0.42), radius: 24, y: 12)
        .allowsHitTesting(false)
    }
}

// MARK: - Buffering & Seeking Live Speed Badge

private struct PlayerLoadingBadgeView: View {
    @ObservedObject var telemetry: PlayerTelemetryStore

    var body: some View {
        HStack(spacing: 16) {
            ProgressView()
                .scaleEffect(1.2)
                .tint(.white)

            VStack(alignment: .leading, spacing: 3) {
                Text(statusTitle)
                    .font(.system(size: 21, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.95))
                if let speed = telemetry.formattedSpeed {
                    Text(speed)
                        .font(.system(size: 17, weight: .medium, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.68))
                }
            }
        }
        .padding(.horizontal, 30)
        .padding(.vertical, 20)
        .background { PlayerGlassSurface(shape: Capsule()) }
    }

    private var statusTitle: String {
        if telemetry.isSeeking {
            return "正在跳转进度…"
        }
        if telemetry.bufferingProgress > 0 && telemetry.bufferingProgress < 100 {
            return "正在缓冲 \(telemetry.bufferingProgress)%"
        }
        return "正在缓冲…"
    }
}

// MARK: - YouTube "Stats for Nerds" Translucent Overlay

private struct PlayerStatsOverlayView: View {
    @ObservedObject var telemetry: PlayerTelemetryStore
    let qualityTitle: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Circle()
                    .fill(Color.green.opacity(0.9))
                    .frame(width: 8, height: 8)
                Text("详细统计信息")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(.white.opacity(0.92))
                if let qualityTitle {
                    Text("· \(qualityTitle)")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(.white.opacity(0.58))
                }
            }
            .padding(.bottom, 2)

            statRow("播放引擎", telemetry.engineName)
            statRow("解码通路", telemetry.decodePipeline)
            statRow("视频规格", formattedVideoSpec)
            statRow(
                "帧率 / 丢帧",
                String(
                    format: "%.1f / %.1f fps · 丢帧 %u",
                    telemetry.displayFPS > 0 ? telemetry.displayFPS : telemetry.nominalFPS,
                    telemetry.nominalFPS,
                    telemetry.droppedFrames
                )
            )
            statRow(
                "码率",
                String(format: "视频 %.2f Mbps · 音频 %.0f kbps", telemetry.videoBitrateMbps, telemetry.audioBitrateKbps)
            )
            statRow(
                "网络速率",
                telemetry.formattedSpeed ?? "空闲 / 已缓存"
            )
            statRow(
                "缓冲健康",
                String(format: "+%.1f s · A/V Sync %+.0f ms", telemetry.bufferAheadSeconds, telemetry.avSyncMs)
            )
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
        .frame(width: 440, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color.black.opacity(0.38))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.8)
                )
        }
    }

    private var formattedVideoSpec: String {
        let codec = telemetry.codecText
        let depth = telemetry.colorDepthText
        let res = telemetry.resolutionText
        let codecUpper = codec.uppercased()
        let resNormalized = res.replacingOccurrences(of: "×", with: "X").uppercased()
        let hasResolution = res != "—" && (codecUpper.contains(resNormalized) || codecUpper.contains(res.uppercased()))
        let prefix = hasResolution ? "" : "\(res) · "
        if depth == "—" || codecUpper.contains("BIT") {
            return "\(prefix)\(codec)"
        }
        return "\(prefix)\(codec) · \(depth)"
    }

    private func statRow(_ label: String, _ value: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text(label)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(.white.opacity(0.62))
                .frame(width: 86, alignment: .leading)
            Text(value)
                .font(.system(size: 15, weight: .semibold, design: .monospaced))
                .foregroundStyle(.white.opacity(0.94))
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: - Unified Control State Console (Slider + Actions + Inline Sub-Panel + Episodes Shelf)

private struct PlayerControlConsole: View {
    @ObservedObject var viewModel: VideoPlayerViewModel
    let initialFocus: VideoPlayerView.ControlFocus
    @Binding var activeSubPanel: VideoPlayerView.ControlPanel?
    @Binding var isScrubbing: Bool
    let onInteraction: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var focusedControl: VideoPlayerView.ControlFocus?

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            // 1. 极简片名与规格角标（拖拽帧预览时自动淡出让出正上方视窗空间）
            HStack(alignment: .center, spacing: 14) {
                Text(TVFormatters.displayTitle(for: viewModel.currentFile.filename))
                    .font(.system(size: 32, weight: .bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)

                if let quality = viewModel.activeQuality {
                    TVSpecBadge(quality.title, prominent: true)
                }
                ForEach(TVFormatters.mediaBadges(for: viewModel.currentFile.filename), id: \.self) { badge in
                    TVSpecBadge(badge, prominent: true)
                }

                Spacer()
            }
            .opacity(isScrubbing ? 0.0 : 1.0)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: isScrubbing)

            // 2. 三层进度条（含缓存进度轨 + 帧预览视窗 + 触控板/方向键预览确认跳转）
            ScrubbableTimeProgressBar(
                viewModel: viewModel,
                timeModel: viewModel.ksCoordinator.timemodel,
                telemetry: viewModel.telemetry,
                scrubThumbnails: viewModel.scrubThumbnails,
                focusedControl: $focusedControl,
                isScrubbing: $isScrubbing,
                onInteraction: onInteraction
            )

            // 3. 纯参数快捷栏（清晰度 / 字幕 / 倍速 + 右侧统计信息；暂停/播放归属进度条与物理 ⏯ 键）
            HStack(spacing: 12) {
                ForEach(visiblePanels) { panel in
                    Button(panel.rawValue) {
                        onInteraction()
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                            activeSubPanel = (activeSubPanel == panel) ? nil : panel
                        }
                    }
                    .buttonStyle(PlayerControlButtonStyle(isActive: activeSubPanel == panel))
                    .focused($focusedControl, equals: .panel(panel))
                }

                Spacer()

                Button {
                    onInteraction()
                    withAnimation(.easeOut(duration: 0.18)) {
                        viewModel.isStatsOverlayVisible.toggle()
                    }
                } label: {
                    HStack(spacing: 8) {
                        if viewModel.isStatsOverlayVisible {
                            Circle()
                                .fill(Color.green.opacity(0.95))
                                .frame(width: 8, height: 8)
                        }
                        Label("统计信息", systemImage: "waveform.path.ecg")
                    }
                }
                .buttonStyle(PlayerControlButtonStyle(isActive: viewModel.isStatsOverlayVisible))
                .focused($focusedControl, equals: .statsToggle)
            }
            .onMoveCommand { direction in
                if direction == .down, activeSubPanel == nil, viewModel.episodes.count > 1 {
                    openEpisodesAndFocusCurrent()
                }
            }
            .focusSection()

            // 4. 局部按需展开的子区域（悬停清晰度/字幕/倍速自动展示选项；向下默认聚焦当前播放选集）
            if let panel = activeSubPanel {
                Group {
                    if panel == .episodes {
                        EpisodeStripShelf(
                            episodes: viewModel.episodes,
                            currentFileID: viewModel.currentFile.fid,
                            focusedControl: $focusedControl,
                            onSelect: { ep in
                                onInteraction()
                                viewModel.switchEpisode(to: ep)
                            }
                        )
                        .onMoveCommand { direction in
                            if direction == .up {
                                onInteraction()
                                let targetPanel = visiblePanels.first ?? .quality
                                withAnimation(reduceMotion ? nil : .spring(response: 0.30, dampingFraction: 0.88)) {
                                    activeSubPanel = targetPanel
                                }
                                focusedControl = .panel(targetPanel)
                            }
                        }
                    } else {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 12) {
                                subPanelContent(for: panel)
                            }
                            .padding(.vertical, 2)
                        }
                        .scrollClipDisabled()
                        .onMoveCommand { direction in
                            if direction == .down, viewModel.episodes.count > 1 {
                                openEpisodesAndFocusCurrent()
                            }
                        }
                    }
                }
                .id(panel)
                .focusSection()
                .transition(
                    reduceMotion
                        ? .opacity
                        : .asymmetric(
                            insertion: .move(edge: .bottom).combined(with: .opacity),
                            removal: .opacity
                        )
                )
            }
        }
        .animation(reduceMotion ? nil : .spring(response: 0.34, dampingFraction: 0.86), value: activeSubPanel)
        .padding(.horizontal, 72)
        .padding(.top, 56)
        .padding(.bottom, 38)
        .background {
            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0.0),
                    .init(color: .black.opacity(0.48), location: 0.24),
                    .init(color: .black.opacity(0.84), location: 1.0)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea(edges: [.horizontal, .bottom])
            .allowsHitTesting(false)
        }
        .onAppear {
            focusedControl = initialFocus
        }
        .onChange(of: focusedControl) { _, newFocus in
            onInteraction()
            switch newFocus {
            case .panel(let panel):
                if activeSubPanel != panel {
                    withAnimation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.86)) {
                        activeSubPanel = panel
                    }
                }
            case .slider, .statsToggle:
                if activeSubPanel != nil && activeSubPanel != .episodes {
                    withAnimation(reduceMotion ? nil : .spring(response: 0.26, dampingFraction: 0.88)) {
                        activeSubPanel = nil
                    }
                }
            default:
                break
            }
        }
    }

    private func openEpisodesAndFocusCurrent() {
        onInteraction()
        withAnimation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.86)) {
            activeSubPanel = .episodes
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
            focusedControl = .episode(viewModel.currentFile.fid)
        }
    }

    private var visiblePanels: [VideoPlayerView.ControlPanel] {
        // 下方区域本身即选集区（按遥控器下键展开、上键收起），控制栏不重复放置「选集」按钮
        [.quality, .subtitle, .audio]
    }

    @ViewBuilder
    private func subPanelContent(for panel: VideoPlayerView.ControlPanel) -> some View {
        switch panel {
        case .episodes:
            EmptyView()
        case .quality:
            ForEach(viewModel.availableQualities) { option in
                Button(option.title) {
                    onInteraction()
                    viewModel.switchQuality(to: option)
                }
                .buttonStyle(PlayerControlButtonStyle(isActive: viewModel.activeQuality?.id == option.id))
            }

        case .subtitle:
            Button("关闭字幕") {
                onInteraction()
                viewModel.selectExternalSubtitle(nil)
                viewModel.selectKSSubtitleTrack(nil)
            }
            .buttonStyle(PlayerControlButtonStyle(isActive: viewModel.selectedSubtitleID == nil && viewModel.activeSubtitleFile == nil))

            ForEach(viewModel.subtitleTracks, id: \.subtitleID) { track in
                Button(track.name) {
                    onInteraction()
                    viewModel.selectKSSubtitleTrack(track)
                }
                .buttonStyle(PlayerControlButtonStyle(isActive: viewModel.selectedSubtitleID == track.subtitleID))
            }

            ForEach(viewModel.subtitleFiles) { sub in
                Button("外挂: \(sub.filename)") {
                    onInteraction()
                    viewModel.selectExternalSubtitle(sub)
                }
                .buttonStyle(PlayerControlButtonStyle(isActive: viewModel.activeSubtitleFile?.fid == sub.fid))
            }

            Button("提前 0.5s") {
                onInteraction()
                viewModel.adjustSubtitleOffset(-0.5)
            }
            .buttonStyle(PlayerControlButtonStyle(isActive: false))

            Button("延后 0.5s") {
                onInteraction()
                viewModel.adjustSubtitleOffset(0.5)
            }
            .buttonStyle(PlayerControlButtonStyle(isActive: false))

        case .audio:
            ForEach([0.5, 0.75, 1.0, 1.25, 1.5, 2.0] as [Float], id: \.self) { rate in
                Button(formattedPlaybackRate(rate)) {
                    onInteraction()
                    viewModel.setPlaybackRate(rate)
                }
                .buttonStyle(PlayerControlButtonStyle(isActive: abs(viewModel.playbackRate - rate) < 0.01))
            }
        }
    }

    private func formattedPlaybackRate(_ rate: Float) -> String {
        switch rate {
        case 0.5: return "0.5x"
        case 0.75: return "0.75x"
        case 1.0: return "1.0x"
        case 1.25: return "1.25x"
        case 1.5: return "1.5x"
        case 2.0: return "2.0x"
        default: return String(format: "%.2gx", rate)
        }
    }
}

// MARK: - Lightweight Floating Control Button Style (No Box When Idle, Crisp White On Focus)

private struct PlayerControlButtonStyle: ButtonStyle {
    let isActive: Bool

    func makeBody(configuration: Configuration) -> some View {
        BodyView(configuration: configuration, isActive: isActive)
    }

    private struct BodyView: View {
        @Environment(\.isFocused) private var isFocused
        let configuration: Configuration
        let isActive: Bool

        var body: some View {
            configuration.label
                .font(.system(size: 21, weight: isFocused || isActive ? .semibold : .medium))
                .foregroundStyle(
                    isFocused
                        ? TVTheme.focusInk
                        : (isActive ? Color.white : Color.white.opacity(0.80))
                )
                .padding(.horizontal, 22)
                .padding(.vertical, 11)
                .background {
                    if isFocused {
                        Capsule().fill(Color.white)
                    } else if isActive {
                        Capsule()
                            .fill(Color.white.opacity(0.24))
                            .overlay(
                                Capsule().strokeBorder(Color.white.opacity(0.54), lineWidth: 1.2)
                            )
                    } else {
                        Capsule()
                            .fill(Color.white.opacity(0.11))
                            .overlay(
                                Capsule().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.9)
                            )
                    }
                }
                .scaleEffect(configuration.isPressed ? 0.97 : 1.0)
                .shadow(color: isFocused ? Color.black.opacity(0.45) : .clear, radius: 14, y: 5)
                .animation(.easeOut(duration: 0.16), value: isFocused)
                .animation(.easeInOut(duration: 0.20), value: isActive)
        }
    }
}

// MARK: - Three-Layer Scrubbable Progress Bar + Floating Frame Preview Window

private struct ScrubbableTimeProgressBar: View {
    let viewModel: VideoPlayerViewModel
    @ObservedObject var timeModel: ControllerTimeModel
    @ObservedObject var telemetry: PlayerTelemetryStore
    @ObservedObject var scrubThumbnails: ScrubThumbnailProvider
    var focusedControl: FocusState<VideoPlayerView.ControlFocus?>.Binding
    @Binding var isScrubbing: Bool
    let onInteraction: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var scrubPreviewTime: Double = 0
    @State private var scrubStartTime: Double = 0
    @State private var lastStepAt: Date = .distantPast
    @State private var lastStepDirection: Int = 0
    @State private var didInitDemoScrub = false

    var body: some View {
        let total = max(1.0, Double(timeModel.totalTime))
        let liveCurrent = min(max(0.0, Double(timeModel.currentTime)), total)
        let displayedTime = isScrubbing ? scrubPreviewTime : liveCurrent
        let bufferedRatio = min(max(telemetry.playableTime / total, 0.0), 1.0)
        let progressRatio = min(max(displayedTime / total, 0.0), 1.0)
        let isTrackFocused = focusedControl.wrappedValue == .slider

        VStack(alignment: .leading, spacing: 10) {
            // Apple TV+ 标准全宽三层进度条（原生 Button 承载确认键单击暂停/确认跳转，零延迟不吞首次按键）
            Button {
                onInteraction()
                if isScrubbing {
                    commitScrubPreview()
                } else {
                    viewModel.togglePlayPause()
                }
            } label: {
                ZStack {
                    GeometryReader { geo in
                        let barWidth = geo.size.width
                        let progWidth = barWidth * progressRatio
                        let bufWidth = barWidth * bufferedRatio
                        ZStack(alignment: .leading) {
                            // 底层总轨
                            Capsule().fill(Color.white.opacity(0.18))
                            // 中层实时缓存轨
                            Capsule()
                                .fill(Color.white.opacity(0.40))
                                .frame(width: max(0, bufWidth))
                            // 顶层当前播放/拖拽预览轨
                            Capsule()
                                .fill(Color.white.opacity(0.96))
                                .frame(width: max(0, progWidth))

                            if isTrackFocused || isScrubbing {
                                Circle()
                                    .fill(Color.white)
                                    .frame(width: isScrubbing ? 22 : 18, height: isScrubbing ? 22 : 18)
                                    .shadow(color: .black.opacity(0.45), radius: 6)
                                    .offset(x: max(0, min(progWidth - (isScrubbing ? 11 : 9), barWidth - (isScrubbing ? 22 : 18))))
                            }
                        }
                        .frame(height: (isTrackFocused || isScrubbing) ? 10 : 6)
                        .frame(maxHeight: .infinity)
                        .overlay(alignment: .topLeading) {
                            if isScrubbing {
                                let windowWidth: CGFloat = scrubThumbnails.isFramePreviewSupported ? 320 : 250
                                let windowHeight: CGFloat = scrubThumbnails.isFramePreviewSupported ? 180 : 76
                                let clampedCenterX = max(windowWidth / 2, min(barWidth - windowWidth / 2, progWidth))
                                ScrubPreviewWindow(
                                    scrubThumbnails: scrubThumbnails,
                                    targetTime: scrubPreviewTime,
                                    deltaSeconds: Int(scrubPreviewTime - scrubStartTime)
                                )
                                .frame(width: windowWidth, height: windowHeight)
                                .position(x: clampedCenterX, y: -(windowHeight / 2 + 16))
                                .transition(
                                    reduceMotion
                                        ? .opacity
                                        : .scale(scale: 0.92, anchor: .bottom).combined(with: .opacity)
                                )
                            }
                        }
                    }

                    // Siri Remote 触控板连续滑动捕获（松手后留在预览态，按确认键跳转 / 按返回键取消）
                    SiriRemoteScrubPanView(
                        isEnabled: isTrackFocused,
                        totalDuration: total,
                        onScrubBegin: {
                            onInteraction()
                            if !isScrubbing {
                                scrubStartTime = liveCurrent
                                scrubPreviewTime = liveCurrent
                                withAnimation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.86)) {
                                    isScrubbing = true
                                }
                                scrubThumbnails.requestFrame(at: scrubPreviewTime, duration: total, immediate: true)
                            }
                        },
                        onScrubDelta: { delta in
                            onInteraction()
                            scrubPreviewTime = min(max(0, scrubPreviewTime + delta), total)
                            scrubThumbnails.requestFrame(at: scrubPreviewTime, duration: total)
                        },
                        onScrubEnd: { _ in
                            onInteraction()
                            if isScrubbing {
                                scrubThumbnails.requestFrame(at: scrubPreviewTime, duration: total, immediate: true)
                            }
                        }
                    )
                }
                .frame(height: 28)
                .contentShape(Rectangle())
            }
            .buttonStyle(PlainSliderButtonStyle())
            .focused(focusedControl, equals: .slider)
            .animation(.spring(response: 0.2, dampingFraction: 0.82), value: isTrackFocused)
            .animation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.86), value: isScrubbing)
            .onMoveCommand { direction in
                onInteraction()
                switch direction {
                case .left:
                    stepScrubPreview(direction: -1, liveCurrent: liveCurrent, total: total)
                case .right:
                    stepScrubPreview(direction: 1, liveCurrent: liveCurrent, total: total)
                case .down:
                    if isScrubbing {
                        cancelScrubPreview()
                    }
                    focusedControl.wrappedValue = .panel(.quality)
                default:
                    break
                }
            }
            .onChange(of: timeModel.totalTime) { _, newTotal in
                guard !didInitDemoScrub,
                      ProcessInfo.processInfo.arguments.contains("--demo-scrub"),
                      newTotal > 5 else { return }
                didInitDemoScrub = true
                let target = min(Double(newTotal) * 0.48, max(2.0, Double(newTotal) - 4.0))
                scrubStartTime = max(0, Double(timeModel.currentTime))
                scrubPreviewTime = target
                isScrubbing = true
                scrubThumbnails.requestFrame(at: target, duration: Double(newTotal), immediate: true)
            }

            // 时间码紧贴进度条正下方两端（Apple TV+ / Infuse 标准布局）
            HStack {
                Text(TVFormatters.duration(displayedTime))
                    .font(.system(size: 19, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.92))
                Spacer()
                Text(TVFormatters.duration(total))
                    .font(.system(size: 19, weight: .medium, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.58))
            }
        }
    }

    private func stepScrubPreview(direction: Int, liveCurrent: Double, total: Double) {
        let now = Date()
        let isRapid = (now.timeIntervalSince(lastStepAt) < 0.45) && (lastStepDirection == direction)
        lastStepAt = now
        lastStepDirection = direction

        let baseStep: Double = total <= 120 ? 5.0 : 15.0
        let stepSeconds = isRapid ? baseStep * 2.0 : baseStep

        if !isScrubbing {
            scrubStartTime = liveCurrent
            scrubPreviewTime = min(max(0, liveCurrent + Double(direction) * stepSeconds), total)
            withAnimation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.86)) {
                isScrubbing = true
            }
            scrubThumbnails.requestFrame(at: scrubPreviewTime, duration: total, immediate: true)
        } else {
            scrubPreviewTime = min(max(0, scrubPreviewTime + Double(direction) * stepSeconds), total)
            scrubThumbnails.requestFrame(at: scrubPreviewTime, duration: total)
        }
    }

    private func commitScrubPreview() {
        let target = scrubPreviewTime
        scrubThumbnails.endScrubSession()
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
            isScrubbing = false
        }
        viewModel.seek(to: target)
    }

    private func cancelScrubPreview() {
        scrubThumbnails.endScrubSession()
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
            isScrubbing = false
        }
    }
}

private struct PlainSliderButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
    }
}

private struct ScrubPreviewWindow: View {
    @ObservedObject var scrubThumbnails: ScrubThumbnailProvider
    let targetTime: Double
    let deltaSeconds: Int

    private var deltaText: String {
        if deltaSeconds == 0 { return "当前" }
        let formatted = TVFormatters.duration(Double(abs(deltaSeconds)))
        return deltaSeconds > 0 ? "+\(formatted)" : "-\(formatted)"
    }

    var body: some View {
        if scrubThumbnails.isFramePreviewSupported {
            ZStack {
                // 画面层：优先展示当前/上一缓存帧，避免切桶时闪黑屏
                if let image = scrubThumbnails.previewImage {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                } else {
                    Color.black.opacity(0.68)
                        .overlay {
                            ProgressView()
                                .tint(.white.opacity(0.85))
                        }
                }

                // 底部柔暗渐层：保证时间码与确认引导清晰可读
                LinearGradient(
                    colors: [.clear, .black.opacity(0.25), .black.opacity(0.82)],
                    startPoint: .top,
                    endPoint: .bottom
                )

                // 右上角极简加载状态点（仅在拉取新时间桶时出现）
                if scrubThumbnails.isLoadingFrame && scrubThumbnails.previewImage != nil {
                    VStack {
                        HStack {
                            Spacer()
                            ProgressView()
                                .scaleEffect(0.75)
                                .tint(.white.opacity(0.9))
                                .padding(10)
                        }
                        Spacer()
                    }
                }

                // 底部目标时间、偏移量与确认引导
                VStack(spacing: 2) {
                    Spacer()
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(TVFormatters.duration(targetTime))
                            .font(.system(size: 20, weight: .bold, design: .monospaced))
                            .foregroundStyle(.white)
                        Text(deltaText)
                            .font(.system(size: 15, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.76))
                        Spacer()
                        Text("按确认跳转")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.white.opacity(0.66))
                    }
                    .padding(.horizontal, 14)
                    .padding(.bottom, 10)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.28), lineWidth: 1.0)
            )
            .shadow(color: .black.opacity(0.55), radius: 22, y: 10)
        } else {
            // L3 优雅降级：无转码流的纯 MKV 原画展示精简时间预览卡
            VStack(spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(TVFormatters.duration(targetTime))
                        .font(.system(size: 21, weight: .bold, design: .monospaced))
                        .foregroundStyle(.white)
                    Text(deltaText)
                        .font(.system(size: 15, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.72))
                }
                Text("按确认键跳转 · 返回取消")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white.opacity(0.58))
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .background { PlayerGlassSurface(shape: RoundedRectangle(cornerRadius: 14, style: .continuous)) }
        }
    }
}

// MARK: - Bottom Episodes Strip (Auto-Scanned Same Folder Videos)

private struct EpisodeStripShelf: View {
    let episodes: [QuarkFileItem]
    let currentFileID: String
    var focusedControl: FocusState<VideoPlayerView.ControlFocus?>.Binding
    let onSelect: (QuarkFileItem) -> Void

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 26) {
                    ForEach(episodes) { ep in
                        EpisodeMiniCard(
                            episode: ep,
                            isCurrent: ep.fid == currentFileID,
                            focusedControl: focusedControl
                        ) {
                            onSelect(ep)
                        }
                        .id(ep.fid)
                    }
                }
                .padding(.bottom, 6)
            }
            .frame(height: 184)
            .scrollClipDisabled()
            .onAppear {
                DispatchQueue.main.async {
                    proxy.scrollTo(currentFileID, anchor: .center)
                }
            }
        }
    }
}

private struct EpisodeMiniCard: View {
    let episode: QuarkFileItem
    let isCurrent: Bool
    var focusedControl: FocusState<VideoPlayerView.ControlFocus?>.Binding
    let onSelect: () -> Void

    private var cleanTitle: String {
        TVFormatters.displayTitle(for: episode.filename)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button(action: onSelect) {
                Color.clear
                    .frame(width: 248, height: 140)
                    .overlay {
                        ZStack(alignment: .bottomLeading) {
                            if let raw = episode.thumbnailURL, let url = URL(string: raw) {
                                AsyncImage(url: url) { phase in
                                    if let image = phase.image {
                                        image.resizable().scaledToFill()
                                    } else {
                                        TVCinemaArtwork(title: cleanTitle, seed: episode.fid + episode.filename, compact: true)
                                    }
                                }
                            } else {
                                TVCinemaArtwork(title: cleanTitle, seed: episode.fid + episode.filename, compact: true)
                            }

                            LinearGradient(
                                colors: [.clear, .black.opacity(0.72)],
                                startPoint: .center,
                                endPoint: .bottom
                            )

                            HStack {
                                if isCurrent {
                                    HStack(spacing: 5) {
                                        Circle().fill(Color.white).frame(width: 6, height: 6)
                                        Text("播放中")
                                            .font(.system(size: 13, weight: .bold))
                                            .foregroundStyle(.white)
                                    }
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(Color.black.opacity(0.55), in: Capsule())
                                }
                                Spacer()
                                if episode.duration > 0 {
                                    Text(TVFormatters.duration(Double(episode.duration)))
                                        .font(.system(size: 13, weight: .medium, design: .monospaced))
                                        .foregroundStyle(.white.opacity(0.86))
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 2.5)
                                        .background(Color.black.opacity(0.48), in: Capsule())
                                }
                            }
                            .padding(10)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            .buttonStyle(EpisodeCardButtonStyle(isCurrent: isCurrent))
            .focused(focusedControl, equals: .episode(episode.fid))

            // 严格与选集卡片左缘齐平，零额外水平缩进
            Text(cleanTitle)
                .font(.system(size: 18, weight: isCurrent ? .semibold : .regular))
                .foregroundStyle(.white.opacity(isCurrent ? 0.96 : 0.66))
                .lineLimit(1)
                .frame(width: 248, alignment: .leading)
        }
    }
}

private struct EpisodeCardButtonStyle: ButtonStyle {
    let isCurrent: Bool

    func makeBody(configuration: Configuration) -> some View {
        BodyView(configuration: configuration, isCurrent: isCurrent)
    }

    private struct BodyView: View {
        @Environment(\.isFocused) private var isFocused
        let configuration: Configuration
        let isCurrent: Bool

        private let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)

        var body: some View {
            configuration.label
                .overlay(
                    shape.strokeBorder(
                        isFocused
                            ? Color.white
                            : (isCurrent ? TVTheme.vipGold.opacity(0.92) : Color.white.opacity(0.14)),
                        lineWidth: isFocused ? 3.2 : (isCurrent ? 2.4 : 1.0)
                    )
                )
                .scaleEffect(configuration.isPressed ? 0.98 : 1.0)
                .shadow(
                    color: isFocused ? Color.white.opacity(0.24) : .clear,
                    radius: 14,
                    y: 4
                )
                .animation(.easeOut(duration: 0.16), value: isFocused)
        }
    }
}

// MARK: - Isolated Native AVPlayerViewController Bridge (No Subtitle Tick Redraws)

private struct NativeTVPlayerControllerRepresentable: UIViewControllerRepresentable {
    let player: AVPlayer
    let videoGravity: AVLayerVideoGravity
    let availableQualities: [VideoPlayerViewModel.PlaybackOption]
    let activeQualityID: String?
    let playbackRate: Float
    let subtitleFiles: [QuarkFileItem]
    let activeSubtitleID: String?
    let episodes: [QuarkFileItem]
    let currentFileID: String

    let onSelectQuality: (VideoPlayerViewModel.PlaybackOption) -> Void
    let onSelectRate: (Float) -> Void
    let onSelectSubtitle: (QuarkFileItem?) -> Void
    let onAdjustSubtitleOffset: (Double) -> Void
    let onSelectEpisode: (QuarkFileItem) -> Void
    let onToggleGravity: () -> Void

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.player = player
        controller.videoGravity = videoGravity
        controller.showsPlaybackControls = true
        controller.transportBarCustomMenuItems = buildCustomMenuItems()
        return controller
    }

    func updateUIViewController(_ uiViewController: AVPlayerViewController, context: Context) {
        if uiViewController.player !== player {
            uiViewController.player = player
        }
        if uiViewController.videoGravity != videoGravity {
            uiViewController.videoGravity = videoGravity
        }
        uiViewController.transportBarCustomMenuItems = buildCustomMenuItems()
    }

    private func buildCustomMenuItems() -> [UIMenuElement] {
        var menus: [UIMenuElement] = []

        if !availableQualities.isEmpty {
            let qualityActions = availableQualities.map { option in
                UIAction(
                    title: option.title,
                    state: activeQualityID == option.id ? .on : .off
                ) { _ in
                    onSelectQuality(option)
                }
            }
            menus.append(UIMenu(title: "清晰度", image: UIImage(systemName: "sparkles.tv"), children: qualityActions))
        }

        let speeds: [Float] = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0]
        let speedActions = speeds.map { rate in
            UIAction(
                title: rate == 1.0 ? "1.0x（正常）" : String(format: "%.2gx", rate),
                state: abs(playbackRate - rate) < 0.01 ? .on : .off
            ) { _ in
                onSelectRate(rate)
            }
        }
        menus.append(UIMenu(title: "倍速", image: UIImage(systemName: "speedometer"), children: speedActions))

        if !subtitleFiles.isEmpty {
            var subActions: [UIMenuElement] = [
                UIAction(title: "关闭外挂字幕", state: activeSubtitleID == nil ? .on : .off) { _ in
                    onSelectSubtitle(nil)
                }
            ]
            for sub in subtitleFiles {
                subActions.append(
                    UIAction(title: sub.filename, state: activeSubtitleID == sub.fid ? .on : .off) { _ in
                        onSelectSubtitle(sub)
                    }
                )
            }
            if activeSubtitleID != nil {
                subActions.append(UIAction(title: "字幕提前 0.5 秒") { _ in onAdjustSubtitleOffset(-0.5) })
                subActions.append(UIAction(title: "字幕延后 0.5 秒") { _ in onAdjustSubtitleOffset(0.5) })
            }
            menus.append(UIMenu(title: "外挂字幕", image: UIImage(systemName: "captions.bubble"), children: subActions))
        }

        if episodes.count > 1 {
            let epActions = episodes.prefix(50).map { ep in
                UIAction(title: ep.filename, state: ep.fid == currentFileID ? .on : .off) { _ in
                    onSelectEpisode(ep)
                }
            }
            menus.append(UIMenu(title: "选集（\(episodes.count)）", image: UIImage(systemName: "list.bullet.rectangle"), children: epActions))
        }

        menus.append(
            UIAction(
                title: videoGravity == .resizeAspect ? "铺满屏幕" : "适应屏幕",
                image: UIImage(systemName: "aspectratio")
            ) { _ in
                onToggleGravity()
            }
        )

        return menus
    }
}
