import SwiftUI

struct ProfileSettingsView: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var settings: AppSettingsStore
    @EnvironmentObject private var historyStore: WatchHistoryStore
    @State private var showLogoutConfirm = false
    @State private var showClearHistoryConfirm = false
    @State private var showClearCacheConfirm = false
    @State private var cacheStats: MediaDiskCacheStats = MediaDiskCacheManager.shared.currentStats()
    @State private var activePicker: SettingsPickerKind?

    private enum SettingsPickerKind: String, Identifiable {
        case playbackSource
        case preferredResolution
        case matchDisplayCriteria
        case autoPlayNextEpisode
        case decoderEngine
        case videoDecodeMode
        case diskCacheEnabled
        case diskCacheSizeLimit
        case diskCacheVideoLimit
        case autoLoadExternalSubtitle
        case subtitleSize
        case hdrSubtitle
        var id: String { rawValue }
    }

    var body: some View {
        ZStack {
            TVTheme.appBackground

            HStack(alignment: .top, spacing: 68) {
                // 左侧：Apple tvOS 原生设置风格的视觉身份与存储概览卡
                accountIdentityColumn
                    .frame(width: 520)

                // 右侧：秩序井然的 Apple 分组设置列表（聚焦白底浮起）
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 40) {
                        settingsGroup(title: "播放与画质") {
                            SettingsCycleRow(
                                icon: "play.tv",
                                title: "优先播放源",
                                value: settings.playbackSource.title
                            ) {
                                activePicker = .playbackSource
                            }

                            SettingsCycleRow(
                                icon: "sparkles.tv",
                                title: "默认清晰度",
                                value: settings.preferredResolution.title
                            ) {
                                activePicker = .preferredResolution
                            }

                            SettingsCycleRow(
                                icon: "display",
                                title: "匹配动态范围与帧率",
                                value: settings.matchDisplayCriteria ? "开启" : "关闭"
                            ) {
                                activePicker = .matchDisplayCriteria
                            }

                            SettingsCycleRow(
                                icon: "forward.end",
                                title: "剧集自动连播",
                                value: settings.autoPlayNextEpisode ? "开启" : "关闭"
                            ) {
                                activePicker = .autoPlayNextEpisode
                            }
                        }

                        settingsGroup(title: "解码与性能") {
                            SettingsCycleRow(
                                icon: "cpu",
                                title: "播放引擎",
                                value: shortEngineLabel(settings.decoderEngine)
                            ) {
                                activePicker = .decoderEngine
                            }

                            if settings.decoderEngine != .avplayer {
                                SettingsCycleRow(
                                    icon: "bolt.fill",
                                    title: "硬件解码方式",
                                    value: settings.videoDecodeMode.title
                                ) {
                                    activePicker = .videoDecodeMode
                                }
                            }
                        }

                        settingsGroup(title: "字幕外观") {
                            SettingsCycleRow(
                                icon: "captions.bubble",
                                title: "自动匹配外挂字幕",
                                value: settings.autoLoadExternalSubtitle ? "开启" : "关闭"
                            ) {
                                activePicker = .autoLoadExternalSubtitle
                            }

                            SettingsCycleRow(
                                icon: "textformat.size",
                                title: "字幕字号",
                                value: settings.subtitleSize.title
                            ) {
                                activePicker = .subtitleSize
                            }

                            SettingsCycleRow(
                                icon: "sun.max",
                                title: "HDR 字幕高光",
                                value: settings.hdrSubtitle ? "开启" : "关闭"
                            ) {
                                activePicker = .hdrSubtitle
                            }
                        }

                        settingsGroup(title: "缓存持久化") {
                            SettingsCycleRow(
                                icon: "internaldrive",
                                title: "本地磁盘缓存",
                                value: settings.diskCacheEnabled ? "开启" : "关闭"
                            ) {
                                activePicker = .diskCacheEnabled
                            }

                            if settings.diskCacheEnabled {
                                SettingsCycleRow(
                                    icon: "externaldrive.badge.checkmark",
                                    title: "最大缓存容量",
                                    value: settings.diskCacheSizeLimit.title
                                ) {
                                    activePicker = .diskCacheSizeLimit
                                }

                                SettingsCycleRow(
                                    icon: "film.stack",
                                    title: "最多保留影片数",
                                    value: settings.diskCacheVideoLimit.title
                                ) {
                                    activePicker = .diskCacheVideoLimit
                                }
                            }

                            SettingsActionRow(
                                icon: "trash",
                                title: "清除本地播放缓存",
                                trailingText: formattedCacheSummary,
                                isDestructive: false
                            ) {
                                showClearCacheConfirm = true
                            }
                        }

                        settingsGroup(title: "账号与存储") {
                            SettingsActionRow(
                                icon: "clock.arrow.circlepath",
                                title: "清除本地观看记录",
                                trailingText: "\(historyStore.entries.count) 条",
                                isDestructive: false
                            ) {
                                showClearHistoryConfirm = true
                            }

                            SettingsActionRow(
                                icon: "rectangle.portrait.and.arrow.right",
                                title: appState.isDemoMode ? "退出演示影院并扫码登录" : "退出当前夸克账号",
                                trailingText: nil,
                                isDestructive: true
                            ) {
                                showLogoutConfirm = true
                            }
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .padding(.bottom, 90)
                }
                .scrollClipDisabled()
                .focusSection()
            }
            .padding(.leading, 136)
            .padding(.trailing, 80)
            .padding(.top, 52)
            .ignoresSafeArea(edges: .top)
        }
        .alert("确定退出登录？", isPresented: $showLogoutConfirm) {
            Button("取消", role: .cancel) {}
            Button("退出", role: .destructive) {
                Task { await appState.logout() }
            }
        } message: {
            Text("退出后将清除本机保存的夸克登录凭证。")
        }
        .alert("清除全部观看记录？", isPresented: $showClearHistoryConfirm) {
            Button("取消", role: .cancel) {}
            Button("清除", role: .destructive) {
                historyStore.clearAll()
            }
        }
        .alert("清除全部本地播放缓存？", isPresented: $showClearCacheConfirm) {
            Button("取消", role: .cancel) {}
            Button("清除", role: .destructive) {
                MediaDiskCacheManager.shared.clearAll()
                cacheStats = MediaDiskCacheManager.shared.currentStats()
            }
        } message: {
            Text("将释放 \(TVFormatters.fileSize(cacheStats.totalBytes)) 磁盘缓存，不影响夸克网盘云端文件与观看记录。")
        }
        .onAppear {
            cacheStats = MediaDiskCacheManager.shared.currentStats()
        }
        .onReceive(NotificationCenter.default.publisher(for: MediaDiskCacheManager.statsDidChangeNotification)) { _ in
            cacheStats = MediaDiskCacheManager.shared.currentStats()
        }
        .sheet(item: $activePicker) { kind in
            pickerSheet(for: kind)
        }
    }

    private var formattedCacheSummary: String {
        if cacheStats.totalBytes <= 0 {
            return "0 MB"
        }
        return "\(TVFormatters.fileSize(cacheStats.totalBytes)) · \(cacheStats.videoCount) 部"
    }

    @ViewBuilder
    private func pickerSheet(for kind: SettingsPickerKind) -> some View {
        switch kind {
        case .playbackSource:
            TVOptionPickerSheet(
                title: "优先播放源",
                options: PlaybackSourcePreference.allCases.map {
                    TVOptionItem(
                        id: $0.rawValue,
                        title: $0.title,
                        subtitle: $0 == .streamingFirst ? "推荐：走夸克高速流媒体 CDN，4K 秒开不限速" : "直接读取原文件直链，受夸克单连接下载限速影响"
                    )
                },
                selectedID: settings.playbackSource.rawValue
            ) { id in
                if let val = PlaybackSourcePreference(rawValue: id) { settings.playbackSource = val }
            }
        case .preferredResolution:
            TVOptionPickerSheet(
                title: "默认清晰度",
                options: PreferredResolution.allCases.map {
                    TVOptionItem(id: $0.rawValue, title: $0.title, subtitle: $0 == .ultra4K ? "无 4K 权限账号将自动降级至最高可用清晰度" : nil)
                },
                selectedID: settings.preferredResolution.rawValue
            ) { id in
                if let val = PreferredResolution(rawValue: id) { settings.preferredResolution = val }
            }
        case .matchDisplayCriteria:
            TVOptionPickerSheet(
                title: "匹配动态范围与帧率",
                options: [
                    TVOptionItem(id: "on", title: "开启", subtitle: "根据片源自动切换 HDR / 杜比视界与原生帧率"),
                    TVOptionItem(id: "off", title: "关闭", subtitle: "保持系统当前输出格式，切视频不黑屏握手")
                ],
                selectedID: settings.matchDisplayCriteria ? "on" : "off"
            ) { id in settings.matchDisplayCriteria = (id == "on") }
        case .autoPlayNextEpisode:
            TVOptionPickerSheet(
                title: "剧集自动连播",
                options: [
                    TVOptionItem(id: "on", title: "开启", subtitle: "本集播放结束后自动连播下一集"),
                    TVOptionItem(id: "off", title: "关闭", subtitle: "播完停留在当前集")
                ],
                selectedID: settings.autoPlayNextEpisode ? "on" : "off"
            ) { id in settings.autoPlayNextEpisode = (id == "on") }
        case .decoderEngine:
            TVOptionPickerSheet(
                title: "播放引擎",
                options: DecoderEnginePreference.allCases.map {
                    TVOptionItem(id: $0.rawValue, title: shortEngineLabel($0), subtitle: $0.title)
                },
                selectedID: settings.decoderEngine.rawValue
            ) { id in
                if let val = DecoderEnginePreference(rawValue: id) { settings.decoderEngine = val }
            }
        case .videoDecodeMode:
            TVOptionPickerSheet(
                title: "硬件解码方式",
                options: VideoDecodeMode.allCases.map {
                    TVOptionItem(id: $0.rawValue, title: $0.title)
                },
                selectedID: settings.videoDecodeMode.rawValue
            ) { id in
                if let val = VideoDecodeMode(rawValue: id) { settings.videoDecodeMode = val }
            }
        case .diskCacheEnabled:
            TVOptionPickerSheet(
                title: "本地磁盘缓存",
                options: [
                    TVOptionItem(id: "on", title: "开启", subtitle: "播放过的分片持久化落盘，误退重进秒级复用不重下"),
                    TVOptionItem(id: "off", title: "关闭", subtitle: "仅使用内存缓冲，退出播放器即释放")
                ],
                selectedID: settings.diskCacheEnabled ? "on" : "off"
            ) { id in settings.diskCacheEnabled = (id == "on") }
        case .diskCacheSizeLimit:
            TVOptionPickerSheet(
                title: "最大缓存容量",
                options: DiskCacheSizeLimit.allCases.map {
                    TVOptionItem(id: String($0.rawValue), title: $0.title, subtitle: "超出上限时自动按最久未看（LRU）淘汰旧缓存")
                },
                selectedID: String(settings.diskCacheSizeLimit.rawValue)
            ) { id in
                if let raw = Int(id), let val = DiskCacheSizeLimit(rawValue: raw) {
                    settings.diskCacheSizeLimit = val
                }
            }
        case .diskCacheVideoLimit:
            TVOptionPickerSheet(
                title: "最多保留影片数",
                options: DiskCacheVideoLimit.allCases.map {
                    TVOptionItem(id: String($0.rawValue), title: $0.title)
                },
                selectedID: String(settings.diskCacheVideoLimit.rawValue)
            ) { id in
                if let raw = Int(id), let val = DiskCacheVideoLimit(rawValue: raw) {
                    settings.diskCacheVideoLimit = val
                }
            }
        case .autoLoadExternalSubtitle:
            TVOptionPickerSheet(
                title: "自动匹配外挂字幕",
                options: [
                    TVOptionItem(id: "on", title: "开启", subtitle: "自动扫描同目录及 Subs 子目录中文与特效字幕"),
                    TVOptionItem(id: "off", title: "关闭", subtitle: "仅使用视频内嵌字幕，手动选择外挂字幕")
                ],
                selectedID: settings.autoLoadExternalSubtitle ? "on" : "off"
            ) { id in settings.autoLoadExternalSubtitle = (id == "on") }
        case .subtitleSize:
            TVOptionPickerSheet(
                title: "字幕字号",
                options: SubtitleSizeOption.allCases.map {
                    TVOptionItem(id: $0.rawValue, title: $0.title)
                },
                selectedID: settings.subtitleSize.rawValue
            ) { id in
                if let val = SubtitleSizeOption(rawValue: id) { settings.subtitleSize = val }
            }
        case .hdrSubtitle:
            TVOptionPickerSheet(
                title: "HDR 字幕高光",
                options: [
                    TVOptionItem(id: "on", title: "开启", subtitle: "HDR 片源下提升字幕亮度"),
                    TVOptionItem(id: "off", title: "关闭", subtitle: "柔和白字，观影不刺眼")
                ],
                selectedID: settings.hdrSubtitle ? "on" : "off"
            ) { id in settings.hdrSubtitle = (id == "on") }
        }
    }

    // MARK: - Left Identity Panel

    private var accountIdentityColumn: some View {
        let profile = appState.userProfile ?? QuarkUserProfile(nickname: "夸克用户")
        return VStack(alignment: .leading, spacing: 32) {
            VStack(alignment: .leading, spacing: 24) {
                HStack(spacing: 22) {
                    TVUserAvatarView(
                        avatarURL: profile.avatarURL,
                        nickname: profile.nickname,
                        size: 92
                    )

                    VStack(alignment: .leading, spacing: 8) {
                        Text(profile.nickname)
                            .font(.system(size: 32, weight: .bold))
                            .foregroundStyle(.white)
                            .lineLimit(1)

                        HStack(spacing: 10) {
                            Text(profile.vipLevelName)
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(profile.isVIP ? TVTheme.vipGold : .white.opacity(0.75))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 4)
                                .background(
                                    Capsule().fill(
                                        (profile.isVIP ? TVTheme.vipGold : Color.white).opacity(0.14)
                                    )
                                )
                            if appState.isDemoMode {
                                Text("演示模式")
                                    .font(.system(size: 16, weight: .medium))
                                    .foregroundStyle(.white.opacity(0.55))
                            }
                        }
                    }
                }

                if profile.totalCapacity > 0 {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Text("云盘空间")
                                .font(.system(size: 20, weight: .medium))
                                .foregroundStyle(.white.opacity(0.60))
                            Spacer()
                            Text("\(TVFormatters.fileSize(profile.usedCapacity)) / \(TVFormatters.fileSize(profile.totalCapacity))")
                                .font(.system(size: 19, weight: .medium, design: .monospaced))
                                .foregroundStyle(.white.opacity(0.85))
                        }

                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.white.opacity(0.12))
                                Capsule()
                                    .fill(Color.white.opacity(0.92))
                                    .frame(width: max(10, geo.size.width * profile.capacityProgress))
                            }
                        }
                        .frame(height: 6)
                    }
                }
            }
            .padding(34)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 28, style: .continuous)
                    .fill(TVTheme.surface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 28, style: .continuous)
                    .strokeBorder(TVTheme.glassBorder, lineWidth: 1)
            )

            // 极简遥控快捷键提示卡
            VStack(alignment: .leading, spacing: 14) {
                Text("遥控快捷手势")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.78))
                tipRow(key: "轻按左 / 右", desc: "快退或快进 15 秒")
                tipRow(key: "长按右键", desc: "2.0x 倍速快进，松手恢复")
                tipRow(key: "轻按上 / 下", desc: "呼出进度栏或画质与字幕面板")
            }
            .padding(28)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .fill(Color.white.opacity(0.045))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .strokeBorder(TVTheme.glassHairline, lineWidth: 1)
            )

            Spacer()
        }
    }

    private func tipRow(key: String, desc: String) -> some View {
        HStack {
            Text(key)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(.white.opacity(0.88))
            Spacer()
            Text(desc)
                .font(.system(size: 18))
                .foregroundStyle(.white.opacity(0.50))
        }
    }

    private func settingsGroup<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title)
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(.white.opacity(0.55))
                .padding(.leading, 14)

            VStack(spacing: 12) {
                content()
            }
        }
    }

    private func nextCase<T: CaseIterable & Equatable>(_ current: T) -> T {
        let all = Array(T.allCases)
        guard let idx = all.firstIndex(of: current) else { return current }
        return all[(idx + 1) % all.count]
    }

    private func shortEngineLabel(_ engine: DecoderEnginePreference) -> String {
        switch engine {
        case .auto: return "智能双引擎"
        case .ksmeplayer: return "FFmpeg 硬解"
        case .avplayer: return "Apple 原生"
        }
    }
}

// MARK: - Apple tvOS Native Settings Row Components

private struct SettingsCycleRow: View {
    let icon: String
    let title: String
    let value: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            RowBody(icon: icon, title: title, value: value)
        }
        .buttonStyle(TVListRowButtonStyle())
    }

    private struct RowBody: View {
        @Environment(\.isFocused) private var isFocused
        let icon: String
        let title: String
        let value: String

        var body: some View {
            HStack(spacing: 18) {
                Image(systemName: icon)
                    .font(.system(size: 24, weight: .medium))
                    .foregroundStyle(isFocused ? Color.black.opacity(0.8) : Color.white.opacity(0.68))
                    .frame(width: 34)
                Text(title)
                    .font(.system(size: 24, weight: .medium))
                    .foregroundStyle(isFocused ? Color.black : Color.white.opacity(0.94))
                Spacer()
                Text(value)
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(isFocused ? Color.black.opacity(0.65) : Color.white.opacity(0.55))
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(isFocused ? Color.black.opacity(0.5) : Color.white.opacity(0.32))
            }
            .padding(.horizontal, 26)
            .padding(.vertical, 20)
        }
    }
}

private struct SettingsToggleRow: View {
    let icon: String
    let title: String
    let subtitle: String?
    let isOn: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            RowBody(icon: icon, title: title, subtitle: subtitle, isOn: isOn)
        }
        .buttonStyle(TVListRowButtonStyle())
    }

    private struct RowBody: View {
        @Environment(\.isFocused) private var isFocused
        let icon: String
        let title: String
        let subtitle: String?
        let isOn: Bool

        var body: some View {
            HStack(spacing: 18) {
                Image(systemName: icon)
                    .font(.system(size: 24, weight: .medium))
                    .foregroundStyle(isFocused ? Color.black.opacity(0.8) : Color.white.opacity(0.68))
                    .frame(width: 34)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .font(.system(size: 24, weight: .medium))
                        .foregroundStyle(isFocused ? Color.black : Color.white.opacity(0.94))
                    if let subtitle {
                        Text(subtitle)
                            .font(.system(size: 17))
                            .foregroundStyle(isFocused ? Color.black.opacity(0.58) : Color.white.opacity(0.45))
                    }
                }
                Spacer()
                Text(isOn ? "开启" : "关闭")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(
                        isFocused
                            ? (isOn ? Color.black : Color.black.opacity(0.45))
                            : (isOn ? Color.white : Color.white.opacity(0.40))
                    )
            }
            .padding(.horizontal, 26)
            .padding(.vertical, 20)
        }
    }
}

private struct SettingsActionRow: View {
    let icon: String
    let title: String
    let trailingText: String?
    let isDestructive: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            RowBody(icon: icon, title: title, trailingText: trailingText, isDestructive: isDestructive)
        }
        .buttonStyle(TVListRowButtonStyle())
    }

    private struct RowBody: View {
        @Environment(\.isFocused) private var isFocused
        let icon: String
        let title: String
        let trailingText: String?
        let isDestructive: Bool

        var body: some View {
            HStack(spacing: 18) {
                Image(systemName: icon)
                    .font(.system(size: 24, weight: .medium))
                    .foregroundStyle(
                        isFocused
                            ? (isDestructive ? Color.red : Color.black.opacity(0.8))
                            : (isDestructive ? Color.red.opacity(0.85) : Color.white.opacity(0.68))
                    )
                    .frame(width: 34)
                Text(title)
                    .font(.system(size: 24, weight: .medium))
                    .foregroundStyle(
                        isFocused
                            ? (isDestructive ? Color.red : Color.black)
                            : (isDestructive ? Color.red.opacity(0.92) : Color.white.opacity(0.94))
                    )
                Spacer()
                if let trailingText {
                    Text(trailingText)
                        .font(.system(size: 20))
                        .foregroundStyle(isFocused ? Color.black.opacity(0.55) : Color.white.opacity(0.45))
                }
            }
            .padding(.horizontal, 26)
            .padding(.vertical, 20)
        }
    }
}
