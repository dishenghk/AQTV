import SwiftUI
import AVFoundation
import MediaPlayer

struct AudioPlayerView: View {
    @Environment(\.dismiss) private var dismiss
    let apiClient: QuarkAPIClient
    let playlist: [QuarkFileItem]

    @State private var currentIndex: Int
    @State private var player = AVPlayer()
    @State private var isPlaying = false
    @State private var isLoading = true
    @State private var currentTime: Double = 0
    @State private var duration: Double = 0
    @State private var errorMessage: String?
    @State private var timeObserver: Any?
    @State private var endObserver: NSObjectProtocol?

    init(session: AudioPlaybackSession, apiClient: QuarkAPIClient) {
        self.apiClient = apiClient
        self.playlist = session.playlist
        let idx = session.playlist.firstIndex(where: { $0.fid == session.track.fid }) ?? 0
        _currentIndex = State(initialValue: idx)
    }

    private var currentTrack: QuarkFileItem {
        playlist[max(0, min(currentIndex, playlist.count - 1))]
    }

    var body: some View {
        ZStack {
            TVTheme.appBackground

            VStack(spacing: 48) {
                HStack(spacing: 80) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 34, style: .continuous)
                            .fill(
                                LinearGradient(
                                    colors: [Color(red: 0.45, green: 0.16, blue: 0.56), Color(red: 0.12, green: 0.24, blue: 0.58)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                            .frame(width: 400, height: 400)
                            .shadow(color: TVTheme.accentBlue.opacity(0.35), radius: 36, y: 18)

                        if isLoading {
                            ProgressView()
                                .scaleEffect(1.8)
                                .tint(.white)
                        } else {
                            Image(systemName: "music.note")
                                .font(.system(size: 130, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.88))
                        }
                    }

                    VStack(alignment: .leading, spacing: 24) {
                        Text("正在播放")
                            .font(.system(size: 22, weight: .bold))
                            .foregroundStyle(TVTheme.accentCyan)

                        Text(currentTrack.filename)
                            .font(.system(size: 42, weight: .bold))
                            .lineLimit(2)

                        Text("\(TVFormatters.fileSize(currentTrack.size)) · 第 \(currentIndex + 1) / \(playlist.count) 首")
                            .font(.system(size: 24))
                            .foregroundStyle(.white.opacity(0.65))

                        VStack(spacing: 10) {
                            GeometryReader { geo in
                                let ratio = duration > 0 ? min(max(currentTime / duration, 0), 1) : 0
                                ZStack(alignment: .leading) {
                                    Capsule().fill(Color.white.opacity(0.2))
                                    Capsule()
                                        .fill(TVTheme.accentCyan)
                                        .frame(width: max(8, geo.size.width * ratio))
                                }
                            }
                            .frame(height: 8)

                            HStack {
                                Text(TVFormatters.duration(currentTime))
                                Spacer()
                                Text(TVFormatters.duration(duration))
                            }
                            .font(.system(size: 20, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.7))
                        }
                        .frame(maxWidth: 740)

                        if let err = errorMessage {
                            Text(err)
                                .font(.system(size: 22))
                                .foregroundStyle(.red)
                        }

                        HStack(spacing: 26) {
                            Button {
                                playPrevious()
                            } label: {
                                Label("上一首", systemImage: "backward.fill")
                            }
                            .buttonStyle(TVPillButtonStyle(isSelected: false))

                            Button {
                                togglePlayPause()
                            } label: {
                                Label(isPlaying ? "暂停" : "播放", systemImage: isPlaying ? "pause.fill" : "play.fill")
                            }
                            .buttonStyle(TVPillButtonStyle(isSelected: true))

                            Button {
                                playNext()
                            } label: {
                                Label("下一首", systemImage: "forward.fill")
                            }
                            .buttonStyle(TVPillButtonStyle(isSelected: false))

                            Button {
                                dismiss()
                            } label: {
                                Label("返回", systemImage: "xmark")
                            }
                            .buttonStyle(TVPillButtonStyle(isSelected: false))
                        }
                        .padding(.top, 12)
                        .focusSection()
                    }
                    .frame(maxWidth: 780, alignment: .leading)
                }
            }
            .padding(80)
        }
        .onPlayPauseCommand {
            togglePlayPause()
        }
        .onMoveCommand { direction in
            switch direction {
            case .left:
                seekBy(-10)
            case .right:
                seekBy(10)
            default:
                break
            }
        }
        .task {
            configureAudioSessionForMusic()
            setupTimeObserver()
            setupRemoteCommands()
            await loadCurrentTrack()
        }
        .onDisappear {
            player.pause()
            player.replaceCurrentItem(with: nil)
            if let obs = timeObserver {
                player.removeTimeObserver(obs)
                timeObserver = nil
            }
            if let endObs = endObserver {
                NotificationCenter.default.removeObserver(endObs)
                endObserver = nil
            }
            clearRemoteCommands()
        }
    }

    private func configureAudioSessionForMusic() {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, policy: .longFormAudio)
            try session.setActive(true)
        } catch {
            // 忽略模拟器限制
        }
    }

    private func loadCurrentTrack() async {
        isLoading = true
        errorMessage = nil
        currentTime = 0
        duration = Double(currentTrack.duration)

        do {
            let url = try await apiClient.fetchDownloadURL(fid: currentTrack.fid)
            let asset = AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": QuarkAPIConfig.mediaHTTPHeaders])
            let item = AVPlayerItem(asset: asset)
            item.preferredForwardBufferDuration = 30

            if let endObs = endObserver {
                NotificationCenter.default.removeObserver(endObs)
            }
            endObserver = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemDidPlayToEndTime,
                object: item,
                queue: .main
            ) { _ in
                Task { @MainActor in
                    playNext()
                }
            }

            player.replaceCurrentItem(with: item)
            player.play()
            isPlaying = true
            isLoading = false
            updateNowPlayingInfo()
        } catch {
            isLoading = false
            errorMessage = error.localizedDescription
        }
    }

    private func togglePlayPause() {
        if isPlaying {
            player.pause()
            isPlaying = false
        } else {
            player.play()
            isPlaying = true
        }
        updateNowPlayingInfo()
    }

    private func seekBy(_ seconds: Double) {
        let cur = CMTimeGetSeconds(player.currentTime())
        guard cur.isFinite else { return }
        let target = max(0, cur + seconds)
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600))
        updateNowPlayingInfo()
    }

    private func playPrevious() {
        currentIndex = (currentIndex - 1 + playlist.count) % playlist.count
        Task { await loadCurrentTrack() }
    }

    private func playNext() {
        currentIndex = (currentIndex + 1) % playlist.count
        Task { await loadCurrentTrack() }
    }

    private func setupTimeObserver() {
        let interval = CMTime(seconds: 0.5, preferredTimescale: 600)
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { time in
            let sec = CMTimeGetSeconds(time)
            if sec.isFinite {
                currentTime = sec
            }
            if let itemDur = player.currentItem?.duration {
                let d = CMTimeGetSeconds(itemDur)
                if d.isFinite && d > 0 {
                    duration = d
                }
            }
        }
    }

    private func updateNowPlayingInfo() {
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: currentTrack.filename,
            MPMediaItemPropertyArtist: "夸克网盘音乐",
            MPNowPlayingInfoPropertyElapsedPlaybackTime: currentTime,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0
        ]
        if duration > 0 {
            info[MPMediaItemPropertyPlaybackDuration] = duration
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    private func setupRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.isEnabled = true
        center.playCommand.addTarget { _ in
            Task { @MainActor in
                if !isPlaying { togglePlayPause() }
            }
            return .success
        }
        center.pauseCommand.isEnabled = true
        center.pauseCommand.addTarget { _ in
            Task { @MainActor in
                if isPlaying { togglePlayPause() }
            }
            return .success
        }
        center.nextTrackCommand.isEnabled = playlist.count > 1
        center.nextTrackCommand.addTarget { _ in
            Task { @MainActor in playNext() }
            return .success
        }
        center.previousTrackCommand.isEnabled = playlist.count > 1
        center.previousTrackCommand.addTarget { _ in
            Task { @MainActor in playPrevious() }
            return .success
        }
    }

    private func clearRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.removeTarget(nil)
        center.pauseCommand.removeTarget(nil)
        center.nextTrackCommand.removeTarget(nil)
        center.previousTrackCommand.removeTarget(nil)
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }
}
