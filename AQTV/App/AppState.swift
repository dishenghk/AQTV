import Foundation
import SwiftUI

/// 全局播放会话载荷（用于全屏弹出视频 / 音频 / 图片播放器）
public struct VideoPlaybackSession: Identifiable, Hashable {
    public let id = UUID()
    public let file: QuarkFileItem
    public let siblings: [QuarkFileItem]

    public init(file: QuarkFileItem, siblings: [QuarkFileItem] = []) {
        self.file = file
        self.siblings = siblings
    }
}

public struct AudioPlaybackSession: Identifiable, Hashable {
    public let id = UUID()
    public let track: QuarkFileItem
    public let playlist: [QuarkFileItem]

    public init(track: QuarkFileItem, playlist: [QuarkFileItem]) {
        self.track = track
        self.playlist = playlist
    }
}

public struct PhotoGallerySession: Identifiable, Hashable {
    public let id = UUID()
    public let initialPhoto: QuarkFileItem
    public let photos: [QuarkFileItem]

    public init(initialPhoto: QuarkFileItem, photos: [QuarkFileItem]) {
        self.initialPhoto = initialPhoto
        self.photos = photos
    }
}

@MainActor
public final class AppState: ObservableObject {
    public let apiClient: QuarkAPIClient
    public let historyStore: WatchHistoryStore
    public let settings: AppSettingsStore
    public let subscriptionStore: SubscriptionStore

    @Published public var isCheckingSession = true
    @Published public var isAuthenticated = false
    @Published public var isDemoMode = false
    @Published public var userProfile: QuarkUserProfile?

    @Published public var activeVideoSession: VideoPlaybackSession?
    @Published public var activeAudioSession: AudioPlaybackSession?
    @Published public var activePhotoSession: PhotoGallerySession?

    public init(
        apiClient: QuarkAPIClient = QuarkAPIClient(),
        historyStore: WatchHistoryStore = .shared,
        settings: AppSettingsStore = .shared
    ) {
        self.apiClient = apiClient
        self.historyStore = historyStore
        self.settings = settings
        self.subscriptionStore = SubscriptionStore(apiClient: apiClient)
    }

    public func bootstrapSession() async {
        isCheckingSession = true
        defer { isCheckingSession = false }

        if ProcessInfo.processInfo.arguments.contains("--demo") || ProcessInfo.processInfo.arguments.contains("--demo-player") {
            await enterDemoMode()
            if ProcessInfo.processInfo.arguments.contains("--demo-player"),
               let first = DemoCatalog.seriesItems.first ?? DemoCatalog.rootItems.first(where: { $0.isVideo }) {
                settings.decoderEngine = .auto
                openFile(first, inSiblings: DemoCatalog.seriesItems)
            }
            return
        }

        let hasCreds = await apiClient.hasStoredCredentials()
        guard hasCreds else {
            isAuthenticated = false
            return
        }

        do {
            let profile = try await apiClient.fetchUserInfo()
            self.userProfile = profile
            self.isAuthenticated = true
            Task { await self.subscriptionStore.refresh() }
        } catch {
            self.isAuthenticated = false
        }
    }

    public func completeLogin() async {
        isDemoMode = false
        await apiClient.setDemoMode(false)
        do {
            let profile = try await apiClient.fetchUserInfo()
            self.userProfile = profile
        } catch {
            self.userProfile = QuarkUserProfile(nickname: "夸克用户")
        }
        self.isAuthenticated = true
        Task { await self.subscriptionStore.refresh() }
    }

    public func enterDemoMode() async {
        isDemoMode = true
        await apiClient.setDemoMode(true)
        self.userProfile = DemoCatalog.profile
        self.isAuthenticated = true
        Task { await self.subscriptionStore.refresh() }
    }

    public func logout() async {
        await apiClient.clearCredentials()
        subscriptionStore.resetForLogout()
        isDemoMode = false
        userProfile = nil
        activeVideoSession = nil
        activeAudioSession = nil
        activePhotoSession = nil
        isAuthenticated = false
    }

    public func openVideo(_ file: QuarkFileItem, siblings: [QuarkFileItem] = []) {
        activeVideoSession = VideoPlaybackSession(file: file, siblings: siblings)
    }

    public func openFile(_ file: QuarkFileItem, inSiblings siblings: [QuarkFileItem]) {
        if file.isVideo {
            activeVideoSession = VideoPlaybackSession(file: file, siblings: siblings)
        } else if file.isAudio {
            let audioList = TVFormatters.naturalSort(siblings.filter { $0.isAudio })
            activeAudioSession = AudioPlaybackSession(track: file, playlist: audioList.isEmpty ? [file] : audioList)
        } else if file.isImage {
            let imageList = TVFormatters.naturalSort(siblings.filter { $0.isImage })
            activePhotoSession = PhotoGallerySession(initialPhoto: file, photos: imageList.isEmpty ? [file] : imageList)
        }
    }
}
