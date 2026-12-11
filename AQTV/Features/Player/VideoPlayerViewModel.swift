import Foundation
import AVFoundation
import AVKit
import Combine
import KSPlayer
import SwiftUI

private final class TVPlaybackOptions: KSOptions {
    let matchDisplay: Bool

    init(matchDisplay: Bool) {
        self.matchDisplay = matchDisplay
        super.init()
    }

    @MainActor
    override func updateVideo(refreshRate: Float, isDovi: Bool, formatDescription: CMFormatDescription?) {
        guard matchDisplay else { return }
        super.updateVideo(refreshRate: refreshRate, isDovi: isDovi, formatDescription: formatDescription)
    }
}

@MainActor
final class PlayerTelemetryStore: ObservableObject {
    @Published var playableTime: Double = 0
    @Published var bufferAheadSeconds: Double = 0
    @Published var bufferingProgress: Int = 0
    @Published var networkSpeedBytesPerSec: Double = 0
    @Published var isSeeking: Bool = false

    @Published var engineName: String = "检测中"
    @Published var decodePipeline: String = "VideoToolbox 硬解"
    @Published var resolutionText: String = "—"
    @Published var codecText: String = "—"
    @Published var colorDepthText: String = "—"
    @Published var displayFPS: Double = 0
    @Published var nominalFPS: Double = 0
    @Published var videoBitrateMbps: Double = 0
    @Published var audioBitrateKbps: Double = 0
    @Published var avSyncMs: Double = 0
    @Published var droppedFrames: UInt32 = 0

    private var lastBytesTransferred: Int64 = 0
    private var lastSampleTime: CFTimeInterval = 0
    private var smoothedSpeed: Double = 0
    private var lastPlayableTime: Double = 0
    private var lastActiveTransferTime: CFTimeInterval = 0

    var formattedSpeed: String? {
        guard networkSpeedBytesPerSec >= 1024 else { return nil }
        if networkSpeedBytesPerSec >= 1_048_576 {
            return String(format: "%.1f MB/s", networkSpeedBytesPerSec / 1_048_576.0)
        }
        return String(format: "%.0f KB/s", networkSpeedBytesPerSec / 1024.0)
    }

    func reset() {
        playableTime = 0
        bufferAheadSeconds = 0
        bufferingProgress = 0
        networkSpeedBytesPerSec = 0
        isSeeking = false
        lastBytesTransferred = 0
        lastSampleTime = 0
        lastPlayableTime = 0
        lastActiveTransferTime = 0
        smoothedSpeed = 0
    }

    func sample(layer: KSPlayerLayer?, fallbackBitrate: Int64 = 0) {
        guard let layer else { return }
        let player = layer.player
        let now = CACurrentMediaTime()

        // 缓冲进展与超前缓存秒数
        let cur = player.currentPlaybackTime.isFinite ? max(0, player.currentPlaybackTime) : 0
        let playEnd = player.playableTime.isFinite ? max(cur, player.playableTime) : cur
        let bufferGrew = playEnd > lastPlayableTime + 0.05
        playableTime = playEnd
        bufferAheadSeconds = max(0, playEnd - cur)
        bufferingProgress = layer.bufferingProgress

        // 实时吞吐速率：
        // - KSMEPlayer: dynamicInfo.bytesRead 连续增量
        // - KSAVPlayer (HLS/MP4): 结合 accessLog.events.last.observedBitrate（Apple 底层实测吞吐），解决切片间隔期内误报「空闲/已缓存」
        let avEvent = (player as? KSAVPlayer)?.player.currentItem?.accessLog()?.events.last
        let bytes: Int64 = player.dynamicInfo?.bytesRead
            ?? avEvent?.numberOfBytesTransferred
            ?? (player as? KSAVPlayer)?.numberOfBytesTransferred
            ?? 0

        if let avEvent, player is KSAVPlayer {
            let observedBytesPerSec = avEvent.observedBitrate > 0 ? (avEvent.observedBitrate / 8.0) : 0
            if bytes > lastBytesTransferred || bufferGrew || layer.state == .buffering {
                lastActiveTransferTime = now
            }
            let recentlyActive = (now - lastActiveTransferTime) < 3.5
            if recentlyActive && observedBytesPerSec > 0 {
                smoothedSpeed = smoothedSpeed > 0 ? (smoothedSpeed * 0.4 + observedBytesPerSec * 0.6) : observedBytesPerSec
                networkSpeedBytesPerSec = smoothedSpeed
            } else if bytes > lastBytesTransferred, lastSampleTime > 0, now > lastSampleTime {
                let instant = Double(bytes - lastBytesTransferred) / (now - lastSampleTime)
                smoothedSpeed = smoothedSpeed > 0 ? (smoothedSpeed * 0.45 + instant * 0.55) : instant
                networkSpeedBytesPerSec = smoothedSpeed
            } else if !recentlyActive {
                smoothedSpeed = 0
                networkSpeedBytesPerSec = 0
            }
        } else if lastSampleTime > 0, now > lastSampleTime {
            let dt = now - lastSampleTime
            if bytes >= lastBytesTransferred {
                let instant = Double(bytes - lastBytesTransferred) / dt
                smoothedSpeed = smoothedSpeed > 0 ? (smoothedSpeed * 0.45 + instant * 0.55) : instant
                networkSpeedBytesPerSec = smoothedSpeed
            } else {
                smoothedSpeed = 0
                networkSpeedBytesPerSec = 0
            }
        }
        lastBytesTransferred = bytes
        lastPlayableTime = playEnd
        lastSampleTime = now

        // 引擎与硬解管线
        let isME = (player is KSMEPlayer)
        engineName = isME ? "KSMEPlayer (FFmpeg + Metal)" : "KSAVPlayer (Apple AVFoundation)"
        let opts = layer.options
        if isME {
            decodePipeline = opts.hardwareDecode
                ? (opts.asynchronousDecompression ? "VideoToolbox 异步硬解" : "VideoToolbox 同步硬解")
                : "FFmpeg CPU 软解"
        } else {
            decodePipeline = "Apple VideoToolbox 硬解"
        }

        // 轨道规格（兼容 KSMEPlayer 与 KSAVPlayer HLS）
        if let vTrack = player.tracks(mediaType: .video).first(where: { $0.isEnabled }) ?? player.tracks(mediaType: .video).first {
            let nat = player.naturalSize
            if nat.width > 0 && nat.height > 0 {
                resolutionText = "\(Int(nat.width))×\(Int(nat.height))"
            }
            let desc = vTrack.description.trimmingCharacters(in: .whitespacesAndNewlines)
            if !desc.isEmpty {
                codecText = desc.uppercased()
            }
            if vTrack.nominalFrameRate > 0 {
                nominalFPS = Double(vTrack.nominalFrameRate)
            }
            if vTrack.dovi != nil {
                colorDepthText = "\(max(10, vTrack.bitDepth))-bit · Dolby Vision"
            } else if vTrack.bitDepth > 0 {
                colorDepthText = "\(vTrack.bitDepth)-bit"
            }
        }

        // KSAVPlayer HLS 补全分辨率、帧率与音视频码率（AVPlayerItem.tracks + accessLog）
        if let avPlayer = player as? KSAVPlayer, let item = avPlayer.player.currentItem {
            if resolutionText == "—", item.presentationSize.width > 0, item.presentationSize.height > 0 {
                resolutionText = "\(Int(item.presentationSize.width))×\(Int(item.presentationSize.height))"
            }
            for itemTrack in item.tracks {
                let liveFPS = Double(itemTrack.currentVideoFrameRate)
                if liveFPS > 0 {
                    displayFPS = liveFPS
                    if nominalFPS <= 0 {
                        nominalFPS = liveFPS
                    }
                }
                guard let assetTrack = itemTrack.assetTrack else { continue }
                if assetTrack.mediaType == .video {
                    if nominalFPS <= 0, assetTrack.nominalFrameRate > 0 {
                        nominalFPS = Double(assetTrack.nominalFrameRate)
                    }
                    if displayFPS <= 0, nominalFPS > 0 {
                        displayFPS = avPlayer.player.rate > 0 ? nominalFPS * Double(avPlayer.player.rate) : 0
                    }
                    if videoBitrateMbps <= 0, assetTrack.estimatedDataRate > 0 {
                        videoBitrateMbps = Double(assetTrack.estimatedDataRate) / 1_000_000.0
                    }
                } else if assetTrack.mediaType == .audio {
                    if audioBitrateKbps <= 0, assetTrack.estimatedDataRate > 0 {
                        audioBitrateKbps = Double(assetTrack.estimatedDataRate) / 1_000.0
                    }
                }
            }
        }

        // 动态实时指标（KSMEPlayer dynamicInfo / KSAVPlayer accessLog）
        if let info = player.dynamicInfo {
            displayFPS = info.displayFPS
            videoBitrateMbps = Double(info.videoBitrate) / 1_000_000.0
            audioBitrateKbps = Double(info.audioBitrate) / 1_000.0
            avSyncMs = info.audioVideoSyncDiff * 1000.0
            droppedFrames = info.droppedVideoFrameCount + info.droppedVideoPacketCount
        } else if let avEvent {
            let bestBitrate = avEvent.indicatedAverageBitrate > 0
                ? avEvent.indicatedAverageBitrate
                : (avEvent.indicatedBitrate > 0 ? avEvent.indicatedBitrate : avEvent.observedBitrate)
            if bestBitrate > 0 {
                videoBitrateMbps = bestBitrate / 1_000_000.0
            } else if fallbackBitrate > 0 {
                videoBitrateMbps = Double(fallbackBitrate) / 1_000_000.0
            }
            if avEvent.numberOfDroppedVideoFrames >= 0 {
                droppedFrames = UInt32(avEvent.numberOfDroppedVideoFrames)
            }
        } else if fallbackBitrate > 0 {
            videoBitrateMbps = Double(fallbackBitrate) / 1_000_000.0
        }
    }
}

@MainActor
final class VideoPlayerViewModel: ObservableObject {
    enum ActiveEngineKind: Equatable {
        case ksPlayer
        case nativeAVPlayer
    }

    struct PlaybackOption: Identifiable, Hashable {
        let id: String
        let title: String
        let resolutionKey: String
        let url: URL
        let isOriginal: Bool
    }

    @Published var currentFile: QuarkFileItem
    @Published var episodes: [QuarkFileItem] = []
    @Published var availableQualities: [PlaybackOption] = []
    @Published var activeQuality: PlaybackOption?
    @Published var activeEngine: ActiveEngineKind = .ksPlayer

    @Published var playbackRate: Float = 1.0
    @Published var videoGravity: AVLayerVideoGravity = .resizeAspect

    @Published var subtitleFiles: [QuarkFileItem] = []
    @Published var activeSubtitleFile: QuarkFileItem?
    @Published var subtitleOffsetSeconds: Double = 0

    @Published var audioTracks: [MediaPlayerTrack] = []
    @Published var subtitleTracks: [any SubtitleInfo] = []
    @Published var selectedSubtitleID: String?

    @Published var isLoading = true
    @Published var errorMessage: String?
    @Published var toastMessage: String?
    @Published var isSpeedBoosting = false
    @Published var isStatsOverlayVisible = false

    // 隔离的 2Hz 实时遥测与网速状态（不触发整棵播放器视图重绘）
    let telemetry = PlayerTelemetryStore()
    // 进度条拖拽/微调帧预览引擎（分级选源 + 时间桶防抖 + LRU 缓存）
    let scrubThumbnails = ScrubThumbnailProvider()

    // KSPlayer 核心对象
    private(set) var ksCoordinator = KSVideoPlayer.Coordinator()
    @Published var ksPlayURL: URL?
    @Published var ksOptions = KSOptions()

    // 原生 AVPlayer 核心对象（当用户指定纯 Apple 原生播控模式时使用）
    let avPlayer: AVPlayer = {
        let p = AVPlayer()
        p.automaticallyWaitsToMinimizeStalling = true
        return p
    }()
    let avSubtitleState = AVSubtitleOverlayState()

    private let apiClient: QuarkAPIClient
    private let historyStore: WatchHistoryStore
    private let settings: AppSettingsStore

    private var loadTask: Task<Void, Never>?
    private var siblingsTask: Task<Void, Never>?
    private var avSubtitleCues: [SubtitleCue] = []
    private var avTimeObserver: Any?
    private var avStatusObservation: NSKeyValueObservation?
    private var avEndObserver: NSObjectProtocol?
    private var avFailureObserver: NSObjectProtocol?
    private var finishedAttempt = false
    private var ksExternalSubtitle: URLSubtitleInfo?
    private var attemptID = UUID()
    private var pendingSeekTime: Double?
    private var lastPlaybackTime: Double = 0
    private var resumeNotice: Double?
    private var recoveryTask: Task<Void, Never>?
    private var subtitleTask: Task<Void, Never>?

    private var ksLastSavedAt: Date = .distantPast
    private var avLastSavedAt: Date = .distantPast
    private var didFallbackFromOriginal = false
    private var didRefreshExpiredURL = false
    private var didBypassLocalCacheProxy = false
    private var preBoostRate: Float = 1.0
    private var jumpAccumulatedSeconds: Int = 0
    private var jumpResetTask: Task<Void, Never>?
    private var toastTask: Task<Void, Never>?
    private var telemetryTask: Task<Void, Never>?
    private var scannedFolderFid: String?
    private var subtitleSubscription: AnyCancellable?

    init(
        session: VideoPlaybackSession,
        apiClient: QuarkAPIClient,
        historyStore: WatchHistoryStore,
        settings: AppSettingsStore
    ) {
        self.currentFile = session.file
        self.apiClient = apiClient
        self.historyStore = historyStore
        self.settings = settings

        let vids = Array(TVFormatters.naturalSort(session.siblings.filter { $0.isVideo && $0.parentFid == session.file.parentFid }).reversed())
        self.episodes = vids.isEmpty ? [session.file] : vids
        self.subtitleFiles = TVFormatters.rankSubtitles(
            session.siblings.filter { $0.isPlayableExternalSubtitle && $0.parentFid == session.file.parentFid },
            for: session.file
        )
    }

    deinit {
        loadTask?.cancel()
        siblingsTask?.cancel()
        recoveryTask?.cancel()
        subtitleTask?.cancel()
        toastTask?.cancel()
        jumpResetTask?.cancel()
        if let obs = avTimeObserver {
            avPlayer.removeTimeObserver(obs)
        }
        avStatusObservation?.invalidate()
        if let endObs = avEndObserver {
            NotificationCenter.default.removeObserver(endObs)
        }
        if let avFailureObserver { NotificationCenter.default.removeObserver(avFailureObserver) }
    }

    // MARK: - Lifecycle

    func start() {
        startTelemetrySampling()
        loadTask?.cancel()
        loadTask = Task {
            await loadVideo(file: currentFile, preserveTime: nil)
        }
    }

    func stopAndSaveProgress() {
        telemetryTask?.cancel()
        telemetryTask = nil
        loadTask?.cancel()
        siblingsTask?.cancel()
        saveProgressNow()
        invalidatePlayback()
        scrubThumbnails.reset()
        MediaDiskCacheManager.shared.setActiveNamespace(nil)
        MediaDiskCacheManager.shared.flushIndexSync()
    }

    private func invalidatePlayback() {
        attemptID = UUID()
        finishedAttempt = false
        ksExternalSubtitle = nil
        recoveryTask?.cancel()
        recoveryTask = nil
        subtitleTask?.cancel()
        subtitleSubscription = nil
        pendingSeekTime = nil
        lastPlaybackTime = 0
        avStatusObservation?.invalidate()
        if let avEndObserver {
            NotificationCenter.default.removeObserver(avEndObserver)
            self.avEndObserver = nil
        }

        if let avFailureObserver {
            NotificationCenter.default.removeObserver(avFailureObserver)
            self.avFailureObserver = nil
        }
        if let avTimeObserver {
            avPlayer.removeTimeObserver(avTimeObserver)
            self.avTimeObserver = nil
        }
        avPlayer.pause()
        avPlayer.replaceCurrentItem(with: nil)
        avSubtitleState.clear()

        ksCoordinator.playerLayer?.pause()
        ksCoordinator.resetPlayer()
        ksPlayURL = nil
    }

    // MARK: - Load Video & Resolve Streams

    func loadVideo(file: QuarkFileItem, preserveTime: Double?) async {
        guard !Task.isCancelled else { return }
        saveProgressNow()
        invalidatePlayback()
        scrubThumbnails.reset()
        currentFile = file
        resumeNotice = nil
        isLoading = true
        errorMessage = nil
        didFallbackFromOriginal = false
        didRefreshExpiredURL = false
        didBypassLocalCacheProxy = false
        availableQualities = []
        activeQuality = nil
        avSubtitleCues = []
        avSubtitleState.clear()
        activeSubtitleFile = nil
        audioTracks = []
        subtitleTracks = []
        selectedSubtitleID = nil
        subtitleOffsetSeconds = 0

        siblingsTask?.cancel()
        if !file.parentFid.isEmpty && scannedFolderFid != file.parentFid {
            siblingsTask = Task {
                await refreshSiblingsIfNeeded(parentFid: file.parentFid)
            }
        } else {
            siblingsTask = Task { [weak self] in
                guard let self else { return }
                let discovered = await self.apiClient.discoverSubtitles(parentFid: file.parentFid, existingSiblings: self.subtitleFiles)
                guard !Task.isCancelled else { return }
                if !discovered.isEmpty {
                    self.subtitleFiles = TVFormatters.rankSubtitles(discovered, for: file)
                }
            }
        }

        // 流媒体优先模式：只等 fetchStreamingInfo 返回即刻起播，原画直链在后台异步补齐到清晰度列表，避免阻塞首帧
        let streamData: QuarkStreamingResponse.StreamingData?
        var downloadURL: URL?
        if settings.playbackSource == .streamingFirst {
            streamData = try? await apiClient.fetchStreamingInfo(fid: file.fid)
            guard !Task.isCancelled else { return }
            if streamData?.videoInfo?.isEmpty != false {
                downloadURL = try? await apiClient.fetchDownloadURL(fid: file.fid)
            }
        } else {
            async let streamTask: QuarkStreamingResponse.StreamingData? = try? await apiClient.fetchStreamingInfo(fid: file.fid)
            async let downloadTask: URL? = try? await apiClient.fetchDownloadURL(fid: file.fid)
            (streamData, downloadURL) = await (streamTask, downloadTask)
        }
        guard !Task.isCancelled else { return }

        var options: [PlaybackOption] = []

        if let downloadURL {
            options.append(
                PlaybackOption(
                    id: "original",
                    title: "原画 (\(file.fileExtension.uppercased()))",
                    resolutionKey: "original",
                    url: downloadURL,
                    isOriginal: true
                )
            )
        }

        if let infos = streamData?.videoInfo {
            let valid = infos
                .filter { ($0.url?.isEmpty == false) && ($0.accessable ?? 1) != 0 }
                .sorted { $0.sortRank > $1.sortRank }
            for info in valid {
                if let raw = info.url, let u = URL(string: raw) {
                    options.append(
                        PlaybackOption(
                            id: info.id,
                            title: info.displayName,
                            resolutionKey: info.resolution.lowercased(),
                            url: u,
                            isOriginal: false
                        )
                    )
                }
            }
        }

        guard !options.isEmpty else {
            isLoading = false
            errorMessage = "未获取到该视频的可用播放地址"
            return
        }

        self.availableQualities = options
        scrubThumbnails.configure(
            options: options,
            fileExtension: file.fileExtension,
            headers: QuarkAPIConfig.mediaHTTPHeaders
        )

        let chosen = selectInitialQuality(from: options, for: file)
        let resumeTime: Double? = preserveTime
            ?? historyStore.savedPosition(for: file.fid, cloudPosition: streamData?.lastPlayTime.map { Double($0) })

        resumeNotice = preserveTime == nil ? resumeTime : nil
        play(option: chosen, seekTo: resumeTime)

        // 流媒体优先模式下，后台补拉原画直链加入清晰度切换列表（不拖慢首帧）
        if settings.playbackSource == .streamingFirst && downloadURL == nil {
            let targetFid = file.fid
            let targetExt = file.fileExtension
            Task { [weak self] in
                guard let self, let url = try? await self.apiClient.fetchDownloadURL(fid: targetFid),
                      self.currentFile.fid == targetFid else { return }
                let orig = PlaybackOption(
                    id: "original",
                    title: "原画 (\(targetExt.uppercased()))",
                    resolutionKey: "original",
                    url: url,
                    isOriginal: true
                )
                if !self.availableQualities.contains(where: { $0.isOriginal }) {
                    self.availableQualities.insert(orig, at: 0)
                }
            }
        }

        if settings.autoLoadExternalSubtitle {
            await autoLoadMatchingSubtitle(for: file)
        }
    }

    func switchQuality(to option: PlaybackOption) {
        guard option.id != activeQuality?.id else { return }
        let seek = recoveryPosition
        resumeNotice = nil
        didRefreshExpiredURL = false
        didFallbackFromOriginal = false
        play(option: option, seekTo: seek)
        showToast("已切换至 \(option.title)")
    }

    func switchEpisode(to file: QuarkFileItem) {
        guard file.fid != currentFile.fid else { return }
        loadTask?.cancel()
        loadTask = Task {
            await loadVideo(file: file, preserveTime: nil)
            guard !Task.isCancelled, errorMessage == nil else { return }
            showToast("正在播放：\(file.filename)")
        }
    }

    func setPlaybackRate(_ rate: Float) {
        playbackRate = rate
        switch activeEngine {
        case .ksPlayer:
            ksCoordinator.playbackRate = rate
        case .nativeAVPlayer:
            if avPlayer.timeControlStatus == .playing || avPlayer.rate > 0 {
                avPlayer.rate = rate
            }
        }
        showToast(String(format: "倍速 %.2gx", rate))
    }

    func startSpeedBoost() {
        guard !isSpeedBoosting else { return }
        preBoostRate = playbackRate
        isSpeedBoosting = true
        switch activeEngine {
        case .ksPlayer:
            ksCoordinator.playbackRate = 2.0
        case .nativeAVPlayer:
            avPlayer.rate = 2.0
        }
        showToast("2.0x 倍速快进中")
    }

    func stopSpeedBoost() {
        guard isSpeedBoosting else { return }
        isSpeedBoosting = false
        let restore = preBoostRate
        switch activeEngine {
        case .ksPlayer:
            ksCoordinator.playbackRate = restore
        case .nativeAVPlayer:
            avPlayer.rate = restore
        }
        showToast(String(format: "恢复 %.2gx 播放", restore))
    }

    func skip(by seconds: Int) {
        jumpAccumulatedSeconds += seconds
        let displayDelta = jumpAccumulatedSeconds
        jumpResetTask?.cancel()
        jumpResetTask = Task {
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            if !Task.isCancelled {
                self.jumpAccumulatedSeconds = 0
            }
        }

        switch activeEngine {
        case .ksPlayer:
            telemetry.isSeeking = true
            isLoading = true
            ksCoordinator.skip(interval: seconds)
        case .nativeAVPlayer:
            let cur = CMTimeGetSeconds(avPlayer.currentTime())
            if cur.isFinite {
                let target = max(0, cur + Double(seconds))
                avPlayer.seek(
                    to: CMTime(seconds: target, preferredTimescale: 600),
                    toleranceBefore: CMTime(seconds: 0.5, preferredTimescale: 600),
                    toleranceAfter: CMTime(seconds: 0.5, preferredTimescale: 600)
                )
            }
        }

        if displayDelta >= 0 {
            showToast("快进 +\(displayDelta) 秒")
        } else {
            showToast("快退 \(displayDelta) 秒")
        }
    }

    func seek(to targetSeconds: TimeInterval) {
        let clamped = max(0, targetSeconds)
        switch activeEngine {
        case .ksPlayer:
            telemetry.isSeeking = true
            isLoading = true
            ksCoordinator.seek(time: clamped)
        case .nativeAVPlayer:
            avPlayer.seek(
                to: CMTime(seconds: clamped, preferredTimescale: 600),
                toleranceBefore: CMTime(seconds: 0.3, preferredTimescale: 600),
                toleranceAfter: CMTime(seconds: 0.3, preferredTimescale: 600)
            )
        }
    }

    private func startTelemetrySampling() {
        telemetryTask?.cancel()
        telemetryTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                guard let self, !Task.isCancelled else { return }
                if self.activeEngine == .ksPlayer {
                    self.telemetry.sample(layer: self.ksCoordinator.playerLayer)
                    if let layer = self.ksCoordinator.playerLayer {
                        if let avPlayer = layer.player as? KSAVPlayer {
                            let status = avPlayer.player.timeControlStatus
                            let readyForDisplay = avPlayer.playerLayer.isReadyForDisplay
                            if status == .waitingToPlayAtSpecifiedRate && layer.state != .paused {
                                self.isLoading = true
                            } else if readyForDisplay && (status == .playing || layer.state == .paused) {
                                self.isLoading = false
                            }
                        } else if self.isLoading,
                                  layer.player.currentPlaybackTime > 0.15,
                                  layer.state.isPlaying {
                            self.isLoading = false
                        }
                    }
                }
            }
        }
    }

    func togglePlayPause() {
        switch activeEngine {
        case .ksPlayer:
            if ksCoordinator.state.isPlaying {
                ksCoordinator.playerLayer?.pause()
            } else {
                ksCoordinator.playerLayer?.play()
            }
        case .nativeAVPlayer:
            if avPlayer.timeControlStatus == .playing || avPlayer.rate > 0 {
                avPlayer.pause()
            } else {
                avPlayer.play()
                if playbackRate != 1.0 {
                    avPlayer.rate = playbackRate
                }
            }
        }
    }

    func toggleVideoGravity() {
        videoGravity = (videoGravity == .resizeAspect) ? .resizeAspectFill : .resizeAspect
        ksCoordinator.isScaleAspectFill = (videoGravity == .resizeAspectFill)
        showToast(videoGravity == .resizeAspect ? "画面比例：适应屏幕" : "画面比例：铺满全屏")
    }

    func selectAudioTrack(_ track: MediaPlayerTrack) {
        ksCoordinator.playerLayer?.player.select(track: track)
        refreshKSTracks()
        showToast("音轨切换：\(track.name)")
    }

    func selectKSSubtitleTrack(_ info: (any SubtitleInfo)?) {
        subtitleTask?.cancel()
        if info?.subtitleID != activeSubtitleFile?.fid {
            activeSubtitleFile = nil
            ksExternalSubtitle = nil
        }
        ksCoordinator.subtitleModel.selectedSubtitleInfo = info
        selectedSubtitleID = info?.subtitleID
        if let info {
            showToast("已切换字幕：\(info.name)")
        } else {
            showToast("已关闭字幕")
        }
    }

    // MARK: - External Subtitles

    func selectExternalSubtitle(_ subFile: QuarkFileItem?) {
        subtitleTask?.cancel()
        guard let subFile else {
            ksExternalSubtitle = nil
            activeSubtitleFile = nil
            avSubtitleCues = []
            avSubtitleState.clear()
            if activeEngine == .ksPlayer {
                ksCoordinator.subtitleModel.selectedSubtitleInfo = nil
                selectedSubtitleID = nil
            }
            showToast("已关闭外挂字幕")
            return
        }

        guard subFile.isPlayableExternalSubtitle else { return }
        let attempt = attemptID
        subtitleTask = Task {
            do {
                let url = try await apiClient.fetchDownloadURL(fid: subFile.fid)
                let text = try await apiClient.fetchTextContent(from: url)

                guard !Task.isCancelled, self.attemptID == attempt else { return }
                if self.activeEngine == .ksPlayer {
                    let info = URLSubtitleInfo(subtitleID: subFile.fid, name: subFile.filename, url: url)
                    try info.parse(data: Data(text.utf8), encoding: .utf8)
                    self.ksExternalSubtitle = info
                    self.restoreKSExternalSubtitle()
                    if activeSubtitleFile?.fid != subFile.fid { subtitleOffsetSeconds = 0 }
                    self.ksCoordinator.subtitleModel.subtitleDelay = subtitleOffsetSeconds
                    self.selectedSubtitleID = info.subtitleID
                    self.refreshKSTracks()
                    self.showToast("已加载字幕：\(subFile.filename)")
                } else {
                    let parsed = SubtitleParser.parse(content: text, fileExtension: subFile.fileExtension)
                    guard !parsed.isEmpty else { throw QuarkAPIError.decodingError("字幕文件中没有可显示的内容") }
                    if activeSubtitleFile?.fid != subFile.fid { subtitleOffsetSeconds = 0 }
                    self.avSubtitleCues = parsed
                    self.showToast("已加载字幕：\(subFile.filename)（\(parsed.count) 条）")
                }
                self.activeSubtitleFile = subFile
            } catch {
                guard !Task.isCancelled, self.attemptID == attempt else { return }
                showToast("字幕加载失败：\(error.localizedDescription)")
            }
        }
    }

    private func restoreKSExternalSubtitle() {
        guard let info = ksExternalSubtitle else { return }
        let model = ksCoordinator.subtitleModel
        if model.selectedSubtitleInfo?.subtitleID != info.subtitleID {
            model.addSubtitle(info: info)
            model.selectedSubtitleInfo = info
        }
    }

    func adjustSubtitleOffset(_ delta: Double) {
        subtitleOffsetSeconds = max(-15, min(15, subtitleOffsetSeconds + delta))
        if activeEngine == .ksPlayer {
            ksCoordinator.subtitleModel.subtitleDelay = subtitleOffsetSeconds
        }
        if subtitleOffsetSeconds == 0 {
            showToast("字幕偏移已归零")
        } else {
            let direction = subtitleOffsetSeconds > 0 ? "延后" : "提前"
            showToast(String(format: "字幕%@ %.1f 秒", direction, abs(subtitleOffsetSeconds)))
        }
    }

    func refreshKSTracks() {
        guard let layer = ksCoordinator.playerLayer else { return }
        audioTracks = layer.player.tracks(mediaType: .audio)
        subtitleTracks = ksCoordinator.subtitleModel.subtitleInfos
        if selectedSubtitleID == nil {
            selectedSubtitleID = ksCoordinator.subtitleModel.selectedSubtitleInfo?.subtitleID
        }
    }

    // MARK: - Private Engine Selection & Playback Core

    private func selectInitialQuality(from options: [PlaybackOption], for file: QuarkFileItem) -> PlaybackOption {
        let original = options.first { $0.isOriginal }
        let streaming = options.filter { !$0.isOriginal }

        if settings.playbackSource == .originalFirst, let original {
            // 智能双引擎 / FFmpeg 模式下，MKV/TS/AVI 等可直接播原画；仅纯 AVPlayer 模式才跳过非原生封装
            if settings.decoderEngine != .avplayer || file.isNativelyPlayableContainer {
                return original
            }
        }

        if let preferred = streaming.first(where: { $0.resolutionKey == settings.preferredResolution.rawValue }) {
            return preferred
        }
        if let bestStream = streaming.first {
            return bestStream
        }
        return options[0]
    }

    private func resolveEngine(for option: PlaybackOption) -> ActiveEngineKind {
        switch settings.decoderEngine {
        case .avplayer:
            return (option.isOriginal && !currentFile.isNativelyPlayableContainer) ? .ksPlayer : .nativeAVPlayer
        case .ksmeplayer, .auto:
            return .ksPlayer
        }
    }

    private func play(option: PlaybackOption, seekTo: Double?) {
        let subtitle = activeSubtitleFile
        invalidatePlayback()
        pendingSeekTime = seekTo.flatMap { $0 > 2 ? $0 : nil }
        activeQuality = option
        isLoading = true
        errorMessage = nil

        let engine = resolveEngine(for: option)
        activeEngine = engine

        switch engine {
        case .ksPlayer:
            ksCoordinator = KSVideoPlayer.Coordinator()
            ksCoordinator.subtitleModel.subtitleDelay = subtitleOffsetSeconds
            setupKSCoordinatorCallbacks(attempt: attemptID)
            playWithKSPlayer(option: option)
        case .nativeAVPlayer:
            playWithAVPlayer(option: option)
        }
        if let subtitle {
            selectExternalSubtitle(subtitle)
        }
    }

    private func playWithKSPlayer(option: PlaybackOption) {
        configureKSGlobalOptions(for: option)

        let opts = TVPlaybackOptions(matchDisplay: settings.matchDisplayCriteria)
        opts.isAccurateSeek = pendingSeekTime != nil
        opts.userAgent = QuarkAPIConfig.userAgent
        let extraFFmpegHeaders = QuarkAPIConfig.mediaHTTPHeaders.filter { $0.key.caseInsensitiveCompare("User-Agent") != .orderedSame }
        opts.appendHeader(extraFFmpegHeaders)
        opts.avOptions["AVURLAssetHTTPHeaderFieldsKey"] = QuarkAPIConfig.mediaHTTPHeaders
        opts.formatContextOptions["reconnect"] = 1
        opts.formatContextOptions["reconnect_streamed"] = 1
        opts.formatContextOptions["reconnect_delay_max"] = 5
        opts.formatContextOptions["http_persistent"] = 1
        opts.formatContextOptions["multiple_requests"] = 1
        opts.formatContextOptions["rw_timeout"] = 15_000_000
        // KSAVPlayer 起播靠 playImmediately 秒开；maxBufferDuration 设为 120s 保证播放与暂停期间持续预缓冲
        opts.preferredForwardBufferDuration = 1.5
        opts.maxBufferDuration = 120.0
        opts.isSecondOpen = true
        opts.probesize = 4 * 1024 * 1024
        opts.maxAnalyzeDuration = 3_000_000
        opts.hardwareDecode = (settings.videoDecodeMode != .software)
        opts.asynchronousDecompression = (settings.videoDecodeMode == .asynchronousHardware)
        opts.startPlayRate = playbackRate
        opts.autoSelectEmbedSubtitle = true
        opts.registerRemoteControll = true

        // 同步用户字幕外观设置到 KSPlayer SubtitleModel
        SubtitleModel.textFontSize = settings.subtitleSize.fontSize
        SubtitleModel.textColor = settings.hdrSubtitle ? Color.white.opacity(0.95) : .white
        SubtitleModel.textBackgroundColor = Color.black.opacity(0.55)

        ksOptions = opts
        ksCoordinator.isScaleAspectFill = (videoGravity == .resizeAspectFill)
        let shouldUseProxy = !didBypassLocalCacheProxy && !option.isOriginal
        let effectiveURL: URL = shouldUseProxy
            ? LocalMediaCacheProxy.shared.proxiedURL(
                for: option.url,
                fid: currentFile.fid,
                title: currentFile.filename,
                resolutionKey: option.resolutionKey,
                isHLSStream: true,
                headers: QuarkAPIConfig.mediaHTTPHeaders
            )
            : option.url
        ksPlayURL = effectiveURL
    }

    private func configureKSGlobalOptions(for option: PlaybackOption) {
        let ext = option.url.pathExtension.lowercased()
        let isNativeStream = !option.isOriginal || ext == "m3u8" || ext == "mp4" || ext == "mov" || ext == "m4v"
        let preferFFmpeg = settings.decoderEngine == .ksmeplayer || settings.videoDecodeMode == .software || !isNativeStream
        if preferFFmpeg {
            KSOptions.firstPlayerType = KSMEPlayer.self
            KSOptions.secondPlayerType = settings.videoDecodeMode == .software ? nil : KSAVPlayer.self
        } else {
            KSOptions.firstPlayerType = KSAVPlayer.self
            KSOptions.secondPlayerType = KSMEPlayer.self
        }

        KSOptions.logLevel = .debug
        KSOptions.preferredForwardBufferDuration = 1.5
        KSOptions.maxBufferDuration = 120.0
        KSOptions.isSecondOpen = true
        KSOptions.hardwareDecode = (settings.videoDecodeMode != .software)
        KSOptions.asynchronousDecompression = (settings.videoDecodeMode == .asynchronousHardware)
        KSOptions.isAccurateSeek = false
    }

    private func setupKSCoordinatorCallbacks(attempt: UUID) {
        ksCoordinator.onStateChanged = { [weak self] layer, state in
            #if DEBUG
            NSLog("[AQTV] KSPlayer state changed: %@", state.description)
            #endif
            Task { @MainActor [weak self] in
                guard let self, self.attemptID == attempt, !self.finishedAttempt else { return }
                switch state {
                case .readyToPlay:
                    // 采用主流播放器标准策略：AVPlayerItem.preferredForwardBufferDuration = 0（系统随播放进度自适应持续前向拉流）
                    // 并开启 canUseNetworkResourcesForLiveStreamingWhilePaused，确保暂停时也持续缓冲
                    if let avPlayer = layer.player as? KSAVPlayer {
                        avPlayer.player.automaticallyWaitsToMinimizeStalling = true
                        avPlayer.player.currentItem?.canUseNetworkResourcesForLiveStreamingWhilePaused = true
                        avPlayer.player.currentItem?.preferredForwardBufferDuration = 0
                    }
                    let seek = self.pendingSeekTime ?? self.lastPlaybackTime
                    if seek > 2 {
                        self.pendingSeekTime = seek
                        let player = layer.player
                        player.seek(time: seek) { [weak self] finished in
                            Task { @MainActor in
                                guard let self, self.attemptID == attempt, !self.finishedAttempt,
                                      layer.player === player else { return }
                                self.finishResume(at: seek, succeeded: finished)
                                layer.play()
                                if let avPlayer = layer.player as? KSAVPlayer {
                                    avPlayer.player.playImmediately(atRate: self.playbackRate)
                                }
                            }
                        }
                    } else {
                        layer.play()
                        if let avPlayer = layer.player as? KSAVPlayer {
                            avPlayer.player.playImmediately(atRate: self.playbackRate)
                        }
                    }
                    self.telemetry.isSeeking = false
                    self.refreshKSTracks()
                case .bufferFinished:
                    // KSAVPlayer 必须真正 isReadyForDisplay 且非 waiting 才撤掉 Loading，杜绝黑屏无 Loading
                    if let avPlayer = layer.player as? KSAVPlayer {
                        if avPlayer.playerLayer.isReadyForDisplay && avPlayer.player.timeControlStatus == .playing {
                            self.isLoading = false
                        }
                    } else if layer.player.currentPlaybackTime > 0.1 || layer.player.playableTime > 1.0 {
                        self.isLoading = false
                    }
                    self.telemetry.isSeeking = false
                    self.refreshKSTracks()
                    if layer.state != .paused {
                        layer.play()
                    }
                case .paused:
                    if let avPlayer = layer.player as? KSAVPlayer {
                        avPlayer.player.currentItem?.canUseNetworkResourcesForLiveStreamingWhilePaused = true
                        avPlayer.player.currentItem?.preferredForwardBufferDuration = 0
                    }
                    self.isLoading = false
                    self.telemetry.isSeeking = false
                case .preparing, .buffering:
                    self.isLoading = true
                default:
                    break
                }
            }
        }

        ksCoordinator.onPlay = { [weak self] current, total in
            Task { @MainActor [weak self] in
                guard let self, self.attemptID == attempt, !self.finishedAttempt else { return }
                self.restoreKSExternalSubtitle()
                guard self.pendingSeekTime == nil, current.isFinite, current >= 3 else { return }
                self.lastPlaybackTime = current
                if Date().timeIntervalSince(self.ksLastSavedAt) >= 5.0 {
                    let validDur = total > 0 ? total : Double(self.currentFile.duration)
                    self.historyStore.record(file: self.currentFile, positionSeconds: current, durationSeconds: validDur)
                    self.ksLastSavedAt = Date()
                }
            }
        }

        ksCoordinator.onFinish = { [weak self] _, error in
            Task { @MainActor [weak self] in
                guard let self, self.attemptID == attempt else { return }
                self.isLoading = false
                if let error {
                    self.handlePlaybackFailure(error)
                } else {
                    self.handleDidFinishPlaying()
                }
            }
        }

        // 周期同步 KSPlayer 轨道（解决内嵌字幕在 readyToPlay 后 1 秒才挂载的问题）
        subtitleSubscription = ksCoordinator.subtitleModel.$subtitleInfos
            .receive(on: DispatchQueue.main)
            .sink { [weak self] infos in
                guard let self, self.attemptID == attempt else { return }
                self.subtitleTracks = infos
                self.selectedSubtitleID = self.ksCoordinator.subtitleModel.selectedSubtitleInfo?.subtitleID
            }
    }

    private func playWithAVPlayer(option: PlaybackOption) {
        let attempt = attemptID
        let shouldUseProxy = !didBypassLocalCacheProxy && !option.isOriginal
        let effectiveURL: URL = shouldUseProxy
            ? LocalMediaCacheProxy.shared.proxiedURL(
                for: option.url,
                fid: currentFile.fid,
                title: currentFile.filename,
                resolutionKey: option.resolutionKey,
                isHLSStream: true,
                headers: QuarkAPIConfig.mediaHTTPHeaders
            )
            : option.url

        let asset = AVURLAsset(
            url: effectiveURL,
            options: ["AVURLAssetHTTPHeaderFieldsKey": QuarkAPIConfig.mediaHTTPHeaders]
        )
        let item = AVPlayerItem(asset: asset)
        item.preferredForwardBufferDuration = 0
        item.canUseNetworkResourcesForLiveStreamingWhilePaused = true
        item.externalMetadata = buildMetadata(for: currentFile, qualityTitle: option.title)

        avStatusObservation = item.observe(\.status, options: [.new]) { [weak self] observedItem, _ in
            Task { @MainActor [weak self] in
                guard let self, self.attemptID == attempt, !self.finishedAttempt, self.avPlayer.currentItem === observedItem else { return }
                switch observedItem.status {
                case .readyToPlay:
                    self.isLoading = false
                    if let seek = self.pendingSeekTime {
                        let target = CMTime(seconds: seek, preferredTimescale: 600)
                        let tol = CMTime(seconds: 0.5, preferredTimescale: 600)
                        let finished = await self.avPlayer.seek(to: target, toleranceBefore: tol, toleranceAfter: tol)
                        guard self.attemptID == attempt, !self.finishedAttempt else { return }
                        self.finishResume(at: seek, succeeded: finished)
                    }
                    self.avPlayer.play()
                    if self.playbackRate != 1.0 {
                        self.avPlayer.rate = self.playbackRate
                    }
                case .failed:
                    self.handlePlaybackFailure(observedItem.error)
                default:
                    break
                }
            }
        }

        avFailureObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime, object: item, queue: .main
        ) { [weak self] note in
            let error = note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
            Task { @MainActor [weak self] in
                guard let self, self.attemptID == attempt else { return }
                self.handlePlaybackFailure(error)
            }
        }
        avEndObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.attemptID == attempt else { return }
                self.handleDidFinishPlaying()
            }
        }

        avPlayer.replaceCurrentItem(with: item)
        setupAVTimeObserver(attempt: attempt)
    }

    private func handlePlaybackFailure(_ error: Error?) {
        guard !finishedAttempt else { return }
        finishedAttempt = true
        // 0. 若当前走了本地缓存代理导致起播失败，立刻无感回退直连原始 CDN 重试
        if let current = activeQuality, !current.isOriginal, !didBypassLocalCacheProxy {
            didBypassLocalCacheProxy = true
            play(option: current, seekTo: recoveryPosition)
            return
        }
        // 1. 若原画直链可能因 TTL 过期失败，尝试重签一次直链续播
        if let current = activeQuality, current.isOriginal, !didRefreshExpiredURL {
            didRefreshExpiredURL = true
            let resume = recoveryPosition
            let attempt = attemptID
            let fid = currentFile.fid
            recoveryTask = Task {
                let freshURL = try? await apiClient.fetchDownloadURL(fid: fid)
                guard !Task.isCancelled, self.attemptID == attempt else { return }
                if let freshURL {
                    let refreshed = PlaybackOption(
                        id: current.id,
                        title: current.title,
                        resolutionKey: current.resolutionKey,
                        url: freshURL,
                        isOriginal: true
                    )
                    if let index = availableQualities.firstIndex(where: { $0.id == current.id }) {
                        availableQualities[index] = refreshed
                    }
                    self.showToast("正在使用新地址重试原画")
                    self.play(option: refreshed, seekTo: resume)
                    return
                }
                self.fallbackOrReportError(error)
            }
            return
        }
        fallbackOrReportError(error)
    }

    private func fallbackOrReportError(_ error: Error?) {
        // 2. 若原画不可解，自动无缝回退至夸克 4K/超清 HLS 流媒体
        if let current = activeQuality, current.isOriginal, !didFallbackFromOriginal,
           let fallback = availableQualities.first(where: { !$0.isOriginal }) {
            didFallbackFromOriginal = true
            let resume = recoveryPosition
            showToast("原画链路异常，已自动切换至 \(fallback.title)")
            play(option: fallback, seekTo: resume)
            return
        }
        // 3. 非 VIP 账号或高清晰度受限兜底：自动向下一档可用清晰度降级重试
        if let current = activeQuality, !current.isOriginal {
            let streams = availableQualities.filter { !$0.isOriginal }
            if let idx = streams.firstIndex(where: { $0.id == current.id }), idx + 1 < streams.count {
                let lower = streams[idx + 1]
                let resume = recoveryPosition
                showToast("\(current.title)暂不可用，已自动降级至 \(lower.title)")
                play(option: lower, seekTo: resume)
                return
            }
        }
        isLoading = false
        errorMessage = error?.localizedDescription ?? "视频加载失败，请切换清晰度或解码引擎重试"
    }

    private func handleDidFinishPlaying() {
        guard !finishedAttempt else { return }
        finishedAttempt = true
        saveProgressNow(atEnd: true)
        guard settings.autoPlayNextEpisode,
              let idx = episodes.firstIndex(where: { $0.fid == currentFile.fid }),
              idx + 1 < episodes.count else {
            return
        }
        switchEpisode(to: episodes[idx + 1])
    }

    private func setupAVTimeObserver(attempt: UUID) {
        let interval = CMTime(seconds: 0.1, preferredTimescale: 600)
        avTimeObserver = avPlayer.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            Task { @MainActor [weak self] in
                guard let self, self.attemptID == attempt, self.pendingSeekTime == nil else { return }
                let sec = CMTimeGetSeconds(time)
                guard sec.isFinite else { return }
                if sec > 2 { self.lastPlaybackTime = sec }

                if !self.avSubtitleCues.isEmpty {
                    self.avSubtitleState.update(
                        cues: self.avSubtitleCues,
                        at: sec - self.subtitleOffsetSeconds
                    )
                }

                if Date().timeIntervalSince(self.avLastSavedAt) >= 5.0, sec >= 3 {
                    let dur = CMTimeGetSeconds(self.avPlayer.currentItem?.duration ?? .invalid)
                    let validDur = (dur.isFinite && dur > 0) ? dur : Double(self.currentFile.duration)
                    self.historyStore.record(file: self.currentFile, positionSeconds: sec, durationSeconds: validDur)
                    self.avLastSavedAt = Date()
                }
            }
        }
    }

    private func finishResume(at position: Double, succeeded: Bool) {
        pendingSeekTime = nil
        if succeeded { lastPlaybackTime = position }
        if !succeeded {
            showToast("当前片源无法跳转到指定位置")
        } else if let resumeNotice, resumeNotice > 5 {
            showToast("已从 \(TVFormatters.duration(position)) 继续播放")
        }
        resumeNotice = nil
    }

    private var recoveryPosition: Double? {
        let position = currentPlaybackPositionSeconds()
        if let pendingSeekTime { return pendingSeekTime }
        if position > 2 { return position }
        return lastPlaybackTime > 2 ? lastPlaybackTime : historyStore.savedPosition(for: currentFile.fid)
    }

    private func currentPlaybackPositionSeconds() -> Double {
        switch activeEngine {
        case .ksPlayer:
            let t = ksCoordinator.playerLayer?.player.currentPlaybackTime ?? 0
            return t.isFinite ? t : 0
        case .nativeAVPlayer:
            let t = CMTimeGetSeconds(avPlayer.currentTime())
            return t.isFinite ? t : 0
        }
    }

    private func saveProgressNow(atEnd: Bool = false) {
        guard pendingSeekTime == nil else { return }
        let dur: Double
        switch activeEngine {
        case .ksPlayer:
            dur = ksCoordinator.playerLayer?.player.duration ?? Double(currentFile.duration)
        case .nativeAVPlayer:
            let d = CMTimeGetSeconds(avPlayer.currentItem?.duration ?? .invalid)
            dur = (d.isFinite && d > 0) ? d : Double(currentFile.duration)
        }
        let duration = dur.isFinite && dur > 0 ? dur : Double(currentFile.duration)
        let position = atEnd && duration > 0 ? duration : currentPlaybackPositionSeconds()
        historyStore.record(file: currentFile, positionSeconds: position, durationSeconds: duration)
    }

    private func refreshSiblingsIfNeeded(parentFid: String) async {
        do {
            var allFiles: [QuarkFileItem] = []
            let pageSize = 100
            for page in 0..<5 {
                let res = try await apiClient.listFiles(
                    parentFid: parentFid,
                    orderBy: .fileName,
                    descending: false,
                    category: .all,
                    listAll: false,
                    pageIndex: page,
                    pageSize: pageSize
                )
                guard !Task.isCancelled else { return }
                allFiles.append(contentsOf: res.files)
                if res.files.count < pageSize || Int64(allFiles.count) >= res.totalCount {
                    break
                }
            }

            let vids = Array(TVFormatters.naturalSort(allFiles.filter { $0.isVideo }).reversed())
            if !vids.isEmpty {
                self.episodes = vids
            } else {
                self.episodes = [currentFile]
            }
            self.scannedFolderFid = parentFid

            let subs = await apiClient.discoverSubtitles(parentFid: parentFid, existingSiblings: allFiles)
            guard !Task.isCancelled else { return }
            if !subs.isEmpty {
                self.subtitleFiles = TVFormatters.rankSubtitles(subs, for: currentFile)
                if settings.autoLoadExternalSubtitle && activeSubtitleFile == nil {
                    await autoLoadMatchingSubtitle(for: currentFile)
                }
            }
        } catch {
            // 忽略辅助刷新错误
        }
    }

    private func autoLoadMatchingSubtitle(for file: QuarkFileItem) async {
        guard !subtitleFiles.isEmpty else { return }
        let ranked = TVFormatters.rankSubtitles(subtitleFiles, for: file)
        let stem = (file.filename as NSString).deletingPathExtension.lowercased()
        let match = ranked.first {
            ($0.filename as NSString).deletingPathExtension.lowercased().hasPrefix(stem)
        } ?? (episodes.count == 1 ? ranked.first : nil)

        if let match {
            selectExternalSubtitle(match)
        }
    }

    private func buildMetadata(for file: QuarkFileItem, qualityTitle: String) -> [AVMetadataItem] {
        var items: [AVMetadataItem] = []

        let titleItem = AVMutableMetadataItem()
        titleItem.identifier = .commonIdentifierTitle
        titleItem.value = file.filename as NSString
        titleItem.extendedLanguageTag = "und"
        items.append(titleItem)

        let descItem = AVMutableMetadataItem()
        descItem.identifier = .commonIdentifierDescription
        descItem.value = "夸克网盘 · \(qualityTitle) · \(TVFormatters.fileSize(file.size))" as NSString
        descItem.extendedLanguageTag = "und"
        items.append(descItem)

        return items
    }

    func showToast(_ msg: String, durationSeconds: Double = 3.2) {
        toastTask?.cancel()
        toastMessage = msg
        let ns = UInt64(max(0.5, durationSeconds) * 1_000_000_000)
        toastTask = Task {
            try? await Task.sleep(nanoseconds: ns)
            if !Task.isCancelled {
                toastMessage = nil
            }
        }
    }
}
