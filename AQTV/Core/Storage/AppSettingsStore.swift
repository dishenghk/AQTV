import Foundation
import SwiftUI

public enum PlaybackSourcePreference: String, CaseIterable, Identifiable, Codable {
    case originalFirst = "original_first"
    case streamingFirst = "streaming_first"

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .originalFirst: return "原画直链优先"
        case .streamingFirst: return "夸克 4K/超清 HLS 流媒体优先"
        }
    }
}

public enum DecoderEnginePreference: String, CaseIterable, Identifiable, Codable {
    case auto = "auto"
    case ksmeplayer = "ksmeplayer"
    case avplayer = "avplayer"

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .auto: return "智能双引擎（推荐：原画/MKV 走 FFmpeg+VideoToolbox，HLS 走 AVPlayer）"
        case .ksmeplayer: return "FFmpeg 引擎（支持 MKV 和内嵌 PGS 字幕）"
        case .avplayer: return "Apple 原生 AVPlayer（仅兼容 MP4/MOV/HLS）"
        }
    }
}

public enum VideoDecodeMode: String, CaseIterable, Identifiable, Codable {
    case asynchronousHardware = "async_hw"
    case videotoolbox = "videotoolbox"
    case software = "software"

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .asynchronousHardware: return "异步硬件解码（推荐）"
        case .videotoolbox: return "VideoToolbox 同步硬解"
        case .software: return "FFmpeg 多线程软解"
        }
    }
}

public enum PreferredResolution: String, CaseIterable, Identifiable, Codable {
    case ultra4K = "4k"
    case qhd2K = "2k"
    case super1080 = "super"
    case high720 = "high"

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .ultra4K: return "4K / 杜比视界"
        case .qhd2K: return "2K 臻彩"
        case .super1080: return "1080P 超清"
        case .high720: return "720P 高清"
        }
    }
}

public enum SubtitleSizeOption: String, CaseIterable, Identifiable, Codable {
    case small = "small"
    case medium = "medium"
    case large = "large"

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .small: return "小号 (34pt)"
        case .medium: return "标准 (44pt)"
        case .large: return "大号 (56pt)"
        }
    }

    public var fontSize: CGFloat {
        switch self {
        case .small: return 34
        case .medium: return 44
        case .large: return 56
        }
    }
}

public enum DiskCacheSizeLimit: Int, CaseIterable, Identifiable, Codable {
    case mb512 = 512
    case gb1 = 1024
    case gb2 = 2048
    case gb4 = 4096

    public var id: Int { rawValue }
    public var bytes: Int64 { Int64(rawValue) * 1024 * 1024 }
    public var title: String {
        switch self {
        case .mb512: return "512 MB"
        case .gb1: return "1 GB"
        case .gb2: return "2 GB（推荐）"
        case .gb4: return "4 GB"
        }
    }
}

public enum DiskCacheVideoLimit: Int, CaseIterable, Identifiable, Codable {
    case three = 3
    case five = 5
    case ten = 10
    case unlimited = 0

    public var id: Int { rawValue }
    public var title: String {
        switch self {
        case .three: return "最近 3 部"
        case .five: return "最近 5 部（推荐）"
        case .ten: return "最近 10 部"
        case .unlimited: return "不限数量（仅按容量控制）"
        }
    }
}

@MainActor
public final class AppSettingsStore: ObservableObject {
    public static let shared = AppSettingsStore()

    @Published public var playbackSource: PlaybackSourcePreference {
        didSet { UserDefaults.standard.set(playbackSource.rawValue, forKey: "settings.playbackSource.v2") }
    }
    @Published public var decoderEngine: DecoderEnginePreference {
        didSet { UserDefaults.standard.set(decoderEngine.rawValue, forKey: "settings.decoderEngine") }
    }
    @Published public var videoDecodeMode: VideoDecodeMode {
        didSet { UserDefaults.standard.set(videoDecodeMode.rawValue, forKey: "settings.videoDecodeMode") }
    }
    @Published public var matchDisplayCriteria: Bool {
        didSet { UserDefaults.standard.set(matchDisplayCriteria, forKey: "settings.matchDisplayCriteria") }
    }
    @Published public var preferredResolution: PreferredResolution {
        didSet { UserDefaults.standard.set(preferredResolution.rawValue, forKey: "settings.preferredResolution") }
    }
    @Published public var autoPlayNextEpisode: Bool {
        didSet { UserDefaults.standard.set(autoPlayNextEpisode, forKey: "settings.autoPlayNextEpisode") }
    }
    @Published public var autoLoadExternalSubtitle: Bool {
        didSet { UserDefaults.standard.set(autoLoadExternalSubtitle, forKey: "settings.autoLoadExternalSubtitle") }
    }
    @Published public var hdrSubtitle: Bool {
        didSet { UserDefaults.standard.set(hdrSubtitle, forKey: "settings.hdrSubtitle") }
    }
    @Published public var subtitleSize: SubtitleSizeOption {
        didSet { UserDefaults.standard.set(subtitleSize.rawValue, forKey: "settings.subtitleSize") }
    }
    @Published public var diskCacheEnabled: Bool {
        didSet {
            UserDefaults.standard.set(diskCacheEnabled, forKey: "settings.diskCacheEnabled")
            syncDiskCachePolicy()
        }
    }
    @Published public var diskCacheSizeLimit: DiskCacheSizeLimit {
        didSet {
            UserDefaults.standard.set(diskCacheSizeLimit.rawValue, forKey: "settings.diskCacheSizeLimit")
            syncDiskCachePolicy()
        }
    }
    @Published public var diskCacheVideoLimit: DiskCacheVideoLimit {
        didSet {
            UserDefaults.standard.set(diskCacheVideoLimit.rawValue, forKey: "settings.diskCacheVideoLimit")
            syncDiskCachePolicy()
        }
    }

    private init() {
        let d = UserDefaults.standard
        // 与 Android TV 官方夸克一致：默认优先走夸克 4K/杜比视界 HLS 高速流媒体通道（避免原画单连接下载网关限速）
        self.playbackSource = PlaybackSourcePreference(rawValue: d.string(forKey: "settings.playbackSource.v2") ?? "") ?? .streamingFirst
        self.decoderEngine = DecoderEnginePreference(rawValue: d.string(forKey: "settings.decoderEngine") ?? "") ?? .auto
        self.videoDecodeMode = VideoDecodeMode(rawValue: d.string(forKey: "settings.videoDecodeMode") ?? "") ?? .videotoolbox
        self.matchDisplayCriteria = d.object(forKey: "settings.matchDisplayCriteria") as? Bool ?? true
        self.preferredResolution = PreferredResolution(rawValue: d.string(forKey: "settings.preferredResolution") ?? "") ?? .ultra4K
        self.autoPlayNextEpisode = d.object(forKey: "settings.autoPlayNextEpisode") as? Bool ?? true
        self.autoLoadExternalSubtitle = d.object(forKey: "settings.autoLoadExternalSubtitle") as? Bool ?? true
        self.hdrSubtitle = d.object(forKey: "settings.hdrSubtitle") as? Bool ?? false
        self.subtitleSize = SubtitleSizeOption(rawValue: d.string(forKey: "settings.subtitleSize") ?? "") ?? .medium
        self.diskCacheEnabled = d.object(forKey: "settings.diskCacheEnabled") as? Bool ?? true
        self.diskCacheSizeLimit = DiskCacheSizeLimit(rawValue: d.integer(forKey: "settings.diskCacheSizeLimit")) ?? .gb2
        self.diskCacheVideoLimit = d.object(forKey: "settings.diskCacheVideoLimit") != nil
            ? (DiskCacheVideoLimit(rawValue: d.integer(forKey: "settings.diskCacheVideoLimit")) ?? .five)
            : .five
        syncDiskCachePolicy()
    }

    public func syncDiskCachePolicy() {
        MediaDiskCacheManager.shared.updatePolicy(
            MediaDiskCachePolicy(
                enabled: diskCacheEnabled,
                maxTotalBytes: diskCacheSizeLimit.bytes,
                maxVideoCount: diskCacheVideoLimit.rawValue
            )
        )
    }
}
