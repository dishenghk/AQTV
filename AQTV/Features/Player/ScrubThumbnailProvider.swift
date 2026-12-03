import AVFoundation
import Foundation
import UIKit

/// 播放器进度条帧预览引擎：
/// - 分级选源：L1 最低码率转码流 -> L2 原生封装原画（MP4/MOV/M4V/HLS）-> L3 非原生封装优雅降级
/// - 性能护栏：动态时间桶量化 + 60 帧 LRU 内存缓存 + 180ms 防抖 + 单在途请求熔断 + Keyframe-Only
@MainActor
final class ScrubThumbnailProvider: ObservableObject {
    struct ThumbnailSource: Equatable {
        let url: URL
        let headers: [String: String]
        let isTranscode: Bool
    }

    @Published private(set) var previewImage: UIImage?
    @Published private(set) var isLoadingFrame = false
    @Published private(set) var isFramePreviewSupported = false

    private let cache: NSCache<NSNumber, UIImage> = {
        let c = NSCache<NSNumber, UIImage>()
        c.countLimit = 60
        return c
    }()

    private var currentSource: ThumbnailSource?
    private var asset: AVURLAsset?
    private var imageGenerator: AVAssetImageGenerator?
    private var debounceTask: Task<Void, Never>?
    private var activeGenerationID: UUID?
    private var currentDuration: Double = 0
    private var consecutiveFailureCount = 0

    // MARK: - Pure Helpers (Unit-Tested)

    /// Apple AVAssetImageGenerator 在 tvOS 上仅对支持随机 Range 读取的 MP4/MOV/M4V 封装可靠抽帧；
    /// 远程 HLS（.m3u8）调用 AVAssetImageGenerator 会永久挂起或报错，必须排除以免预览窗一直转圈。
    static let nativeExtensions: Set<String> = ["mp4", "m4v", "mov"]

    static func isHLSURL(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        return ext == "m3u8" || ext == "m3u" || url.path.lowercased().contains(".m3u8")
    }

    /// 按总时长动态确定时间桶粒度，平衡预览精度与网络/解码开销
    static func bucketInterval(forDuration duration: Double) -> Double {
        if duration <= 600 {
            return 2.0
        } else if duration <= 3600 {
            return 5.0
        } else {
            return 10.0
        }
    }

    /// 将任意目标时间对齐到时间桶索引与桶中心秒数
    static func quantizedBucket(for time: Double, duration: Double) -> (index: Int, seconds: Double, interval: Double) {
        let safeDuration = max(1.0, duration)
        let clamped = min(max(0.0, time), safeDuration)
        let interval = bucketInterval(forDuration: safeDuration)
        let idx = Int((clamped / interval).rounded(.toNearestOrEven))
        let bucketSeconds = min(Double(idx) * interval, max(0.0, safeDuration - 0.1))
        return (idx, bucketSeconds, interval)
    }

    /// 分级选择抽帧源：
    /// L1：优先选择非 HLS（支持随机 Range 抽帧）的低码率转码流
    /// L2：无可用非 HLS 转码流时，若原画是 Apple 原生封装（MP4/MOV/M4V 且非 HLS）则直抽
    /// L3：纯 HLS（.m3u8）或 MKV/AVI 等无 Range 封装返回 nil，UI 自动降级为紧凑时间预览卡（绝不卡死转圈）
    static func selectThumbnailSource(
        from options: [VideoPlayerViewModel.PlaybackOption],
        fileExtension: String,
        headers: [String: String]
    ) -> ThumbnailSource? {
        let nonHLSTranscodes = options.filter { !$0.isOriginal && !isHLSURL($0.url) }
        if let lowest = nonHLSTranscodes.min(by: { resolutionWeight($0.resolutionKey) < resolutionWeight($1.resolutionKey) }) {
            return ThumbnailSource(url: lowest.url, headers: headers, isTranscode: true)
        }

        if let original = options.first(where: { $0.isOriginal && !isHLSURL($0.url) }) {
            let urlExt = original.url.pathExtension.lowercased()
            let fileExt = fileExtension.lowercased()
            if nativeExtensions.contains(urlExt) || nativeExtensions.contains(fileExt) {
                return ThumbnailSource(url: original.url, headers: headers, isTranscode: false)
            }
        }
        return nil
    }

    private static func resolutionWeight(_ key: String) -> Int {
        switch key.lowercased() {
        case "low", "360p": return 1
        case "normal", "480p": return 2
        case "high", "720p": return 3
        case "super", "1080p": return 4
        case "2k", "1440p": return 5
        case "4k", "2160p": return 6
        default: return 3
        }
    }

    // MARK: - Lifecycle

    func configure(
        options: [VideoPlayerViewModel.PlaybackOption],
        fileExtension: String,
        headers: [String: String]
    ) {
        let nextSource = Self.selectThumbnailSource(
            from: options,
            fileExtension: fileExtension,
            headers: headers
        )
        if nextSource == currentSource {
            return
        }

        reset()
        currentSource = nextSource
        guard let nextSource else {
            isFramePreviewSupported = false
            return
        }

        var assetOptions: [String: Any] = [:]
        if !nextSource.headers.isEmpty {
            assetOptions["AVURLAssetHTTPHeaderFieldsKey"] = nextSource.headers
        }
        let urlAsset = AVURLAsset(url: nextSource.url, options: assetOptions)
        let generator = AVAssetImageGenerator(asset: urlAsset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 640, height: 360)

        self.asset = urlAsset
        self.imageGenerator = generator
        self.isFramePreviewSupported = true
    }

    /// 请求目标时刻的预览帧（自带分桶缓存、180ms 防抖与单在途请求熔断）
    func requestFrame(at time: Double, duration: Double, immediate: Bool = false) {
        guard isFramePreviewSupported, let generator = imageGenerator else {
            isLoadingFrame = false
            return
        }

        currentDuration = max(1.0, duration)
        let bucket = Self.quantizedBucket(for: time, duration: currentDuration)
        let cacheKey = NSNumber(value: bucket.index)

        // 1. 命中内存 LRU 缓存：0ms 瞬出并取消一切在途任务
        if let cached = cache.object(forKey: cacheKey) {
            cancelPendingWork()
            previewImage = cached
            isLoadingFrame = false
            return
        }

        // 2. 未命中：保留上一帧画面不闪黑，取消旧任务并按 180ms 防抖发起单次关键帧抓取
        cancelPendingWork()
        isLoadingFrame = true

        let requestID = UUID()
        activeGenerationID = requestID
        let tolerance = CMTime(seconds: bucket.interval, preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance
        let targetCMTime = CMTime(seconds: bucket.seconds, preferredTimescale: 600)

        debounceTask = Task { [weak self] in
            if !immediate {
                try? await Task.sleep(nanoseconds: 180_000_000)
            }
            guard !Task.isCancelled else { return }

            // 2.5 秒硬超时保护：防止远端抽帧长时间挂起导致预览窗一直转圈
            let extracted: UIImage? = await withTaskGroup(of: UIImage?.self) { group in
                group.addTask(priority: .utility) {
                    do {
                        let result = try await generator.image(at: targetCMTime)
                        return UIImage(cgImage: result.image)
                    } catch {
                        return nil
                    }
                }
                group.addTask {
                    try? await Task.sleep(nanoseconds: 2_500_000_000)
                    return nil
                }
                let first = await group.next() ?? nil
                group.cancelAll()
                if first == nil {
                    generator.cancelAllCGImageGeneration()
                }
                return first
            }

            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self, self.activeGenerationID == requestID else { return }
                self.isLoadingFrame = false
                if let extracted {
                    self.consecutiveFailureCount = 0
                    self.cache.setObject(extracted, forKey: cacheKey)
                    self.previewImage = extracted
                } else {
                    self.consecutiveFailureCount += 1
                    if self.consecutiveFailureCount >= 2 {
                        // 连续抽帧失败/超时则自动降级为紧凑时间预览卡，杜绝反复转圈
                        self.isFramePreviewSupported = false
                    }
                }
            }
        }
    }

    func cancelPendingWork() {
        debounceTask?.cancel()
        debounceTask = nil
        activeGenerationID = nil
        imageGenerator?.cancelAllCGImageGeneration()
        isLoadingFrame = false
    }

    func endScrubSession() {
        cancelPendingWork()
    }

    func reset() {
        cancelPendingWork()
        cache.removeAllObjects()
        previewImage = nil
        asset = nil
        imageGenerator = nil
        currentSource = nil
        consecutiveFailureCount = 0
        isFramePreviewSupported = false
    }
}
