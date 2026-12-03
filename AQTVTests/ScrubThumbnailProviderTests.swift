import XCTest
@testable import AQTV

@MainActor
final class ScrubThumbnailProviderTests: XCTestCase {
    func testBucketIntervalScalesWithDuration() {
        XCTAssertEqual(ScrubThumbnailProvider.bucketInterval(forDuration: 52), 2.0)
        XCTAssertEqual(ScrubThumbnailProvider.bucketInterval(forDuration: 600), 2.0)
        XCTAssertEqual(ScrubThumbnailProvider.bucketInterval(forDuration: 1800), 5.0)
        XCTAssertEqual(ScrubThumbnailProvider.bucketInterval(forDuration: 7200), 10.0)
    }

    func testQuantizedBucketClampsAndAligns() {
        let b1 = ScrubThumbnailProvider.quantizedBucket(for: 23.4, duration: 1200)
        XCTAssertEqual(b1.interval, 5.0)
        XCTAssertEqual(b1.index, 5)
        XCTAssertEqual(b1.seconds, 25.0, accuracy: 0.01)

        let bEnd = ScrubThumbnailProvider.quantizedBucket(for: 9999, duration: 52)
        XCTAssertLessThanOrEqual(bEnd.seconds, 52.0)
    }

    func testSelectThumbnailSourcePrefersLowestNonHLSTranscodeAndSkipsM3U8() {
        let nonHLSOptions: [VideoPlayerViewModel.PlaybackOption] = [
            .init(id: "orig", title: "原画 (MKV)", resolutionKey: "original", url: URL(string: "https://example.com/movie.mkv")!, isOriginal: true),
            .init(id: "super", title: "1080P", resolutionKey: "super", url: URL(string: "https://example.com/1080p.mp4")!, isOriginal: false),
            .init(id: "low", title: "流畅", resolutionKey: "low", url: URL(string: "https://example.com/360p.mp4")!, isOriginal: false)
        ]

        let source = ScrubThumbnailProvider.selectThumbnailSource(
            from: nonHLSOptions,
            fileExtension: "mkv",
            headers: ["Referer": "https://pan.quark.cn/"]
        )
        XCTAssertEqual(source?.url.absoluteString, "https://example.com/360p.mp4")
        XCTAssertEqual(source?.isTranscode, true)

        // 纯 HLS (.m3u8) + MKV 原画必须降级为 nil，防止 AVAssetImageGenerator 永久挂起转圈
        let hlsAndMkv: [VideoPlayerViewModel.PlaybackOption] = [
            .init(id: "orig", title: "原画 (MKV)", resolutionKey: "original", url: URL(string: "https://example.com/movie.mkv")!, isOriginal: true),
            .init(id: "low", title: "流畅", resolutionKey: "low", url: URL(string: "https://example.com/360p.m3u8")!, isOriginal: false)
        ]
        XCTAssertNil(ScrubThumbnailProvider.selectThumbnailSource(from: hlsAndMkv, fileExtension: "mkv", headers: [:]))
    }

    func testSelectThumbnailSourceHandlesNativeAndMKVFallback() {
        let mp4Only: [VideoPlayerViewModel.PlaybackOption] = [
            .init(id: "orig", title: "原画 (MP4)", resolutionKey: "original", url: URL(string: "https://example.com/demo.mp4")!, isOriginal: true)
        ]
        let mp4Source = ScrubThumbnailProvider.selectThumbnailSource(from: mp4Only, fileExtension: "mp4", headers: [:])
        XCTAssertEqual(mp4Source?.url.absoluteString, "https://example.com/demo.mp4")
        XCTAssertEqual(mp4Source?.isTranscode, false)

        let mkvOnly: [VideoPlayerViewModel.PlaybackOption] = [
            .init(id: "orig", title: "原画 (MKV)", resolutionKey: "original", url: URL(string: "https://example.com/remux.mkv")!, isOriginal: true)
        ]
        let mkvSource = ScrubThumbnailProvider.selectThumbnailSource(from: mkvOnly, fileExtension: "mkv", headers: [:])
        XCTAssertNil(mkvSource)
    }
}
