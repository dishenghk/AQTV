import XCTest
@testable import AQTV

final class MediaDiskCacheTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("QuarkMediaCacheTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    func testPersistenceAcrossManagerRestartAndSignatureAgnosticKey() {
        let manager1 = MediaDiskCacheManager(
            rootDirectory: tempDir,
            policy: MediaDiskCachePolicy(enabled: true, maxTotalBytes: 64 * 1024 * 1024, maxVideoCount: 5, ttlSeconds: 3600, minFreeDiskBytes: 0),
            availableDiskSpaceProvider: { 10 * 1024 * 1024 * 1024 }
        )

        let urlFirstSign = URL(string: "https://cdn.quark.cn/hls/video1/seg_0001.ts?auth_key=abc&expires=1000")!
        let urlSecondSign = URL(string: "https://cdn.quark.cn/hls/video1/seg_0001.ts?auth_key=xyz&expires=9999")!

        let key1 = MediaDiskCacheManager.stableSegmentKey(for: urlFirstSign)
        let key2 = MediaDiskCacheManager.stableSegmentKey(for: urlSecondSign)
        XCTAssertEqual(key1, key2)

        let payload = Data(repeating: 0xAB, count: 128 * 1024)
        let ns = MediaDiskCacheManager.makeNamespace(fid: "fid_001", resolutionKey: "4k")
        XCTAssertTrue(manager1.storeSegment(data: payload, namespace: ns, key: key1, contentType: "video/MP2T", fid: "fid_001", title: "测试影片", resolution: "4k"))
        manager1.flushIndexSync()

        // 模拟 App 重启或退出播放器重新进入
        let manager2 = MediaDiskCacheManager(
            rootDirectory: tempDir,
            policy: MediaDiskCachePolicy(enabled: true, maxTotalBytes: 64 * 1024 * 1024, maxVideoCount: 5, ttlSeconds: 3600, minFreeDiskBytes: 0),
            availableDiskSpaceProvider: { 10 * 1024 * 1024 * 1024 }
        )
        let hit = manager2.lookupSegment(namespace: ns, key: key2)
        XCTAssertNotNil(hit)
        XCTAssertEqual(hit?.byteCount, Int64(payload.count))
        XCTAssertEqual(try? Data(contentsOf: hit!.fileURL), payload)
    }

    func testLRUEvictionByVideoCountProtectsActiveVideo() {
        let manager = MediaDiskCacheManager(
            rootDirectory: tempDir,
            policy: MediaDiskCachePolicy(enabled: true, maxTotalBytes: 100 * 1024 * 1024, maxVideoCount: 2, ttlSeconds: 3600, minFreeDiskBytes: 0),
            availableDiskSpaceProvider: { 10 * 1024 * 1024 * 1024 }
        )
        let chunk = Data(repeating: 0x01, count: 64 * 1024)

        // 影片 1（最旧） -> 影片 2 -> 影片 3（当前活跃），数量上限 2，应淘汰影片 1
        manager.storeSegment(data: chunk, namespace: "v1_4k", key: "k1", contentType: "video/MP2T", now: 100)
        manager.storeSegment(data: chunk, namespace: "v2_4k", key: "k2", contentType: "video/MP2T", now: 200)
        manager.setActiveNamespace("v3_4k")
        manager.storeSegment(data: chunk, namespace: "v3_4k", key: "k3", contentType: "video/MP2T", now: 300)

        let stats = manager.currentStats()
        XCTAssertEqual(stats.videoCount, 2)
        XCTAssertNil(manager.lookupSegment(namespace: "v1_4k", key: "k1", now: 305))
        XCTAssertNotNil(manager.lookupSegment(namespace: "v2_4k", key: "k2", now: 305))
        XCTAssertNotNil(manager.lookupSegment(namespace: "v3_4k", key: "k3", now: 305))
    }

    func testLRUEvictionByByteLimitAndActiveSegmentTrimming() {
        // 下限为 16 MB，写入 3 个 7 MB 分片到活跃影片，应自动裁剪最旧分片使总占用 <= 16 MB
        let manager = MediaDiskCacheManager(
            rootDirectory: tempDir,
            policy: MediaDiskCachePolicy(enabled: true, maxTotalBytes: 16 * 1024 * 1024, maxVideoCount: 5, ttlSeconds: 3600, minFreeDiskBytes: 0),
            availableDiskSpaceProvider: { 10 * 1024 * 1024 * 1024 }
        )
        let sevenMB = Data(repeating: 0x22, count: 7 * 1024 * 1024)
        manager.setActiveNamespace("active_4k")
        XCTAssertTrue(manager.storeSegment(data: sevenMB, namespace: "active_4k", key: "seg1", contentType: "video/MP2T", now: 100))
        XCTAssertTrue(manager.storeSegment(data: sevenMB, namespace: "active_4k", key: "seg2", contentType: "video/MP2T", now: 200))
        XCTAssertTrue(manager.storeSegment(data: sevenMB, namespace: "active_4k", key: "seg3", contentType: "video/MP2T", now: 300))

        let stats = manager.currentStats()
        XCTAssertLessThanOrEqual(stats.totalBytes, 16 * 1024 * 1024)
        XCTAssertNil(manager.lookupSegment(namespace: "active_4k", key: "seg1", now: 310))
        XCTAssertNotNil(manager.lookupSegment(namespace: "active_4k", key: "seg2", now: 310))
        XCTAssertNotNil(manager.lookupSegment(namespace: "active_4k", key: "seg3", now: 310))
    }

    func testTTLExpirationAndLowDiskSpaceGuard() {
        var simulatedFreeSpace: Int64 = 5 * 1024 * 1024 * 1024
        let manager = MediaDiskCacheManager(
            rootDirectory: tempDir,
            policy: MediaDiskCachePolicy(enabled: true, maxTotalBytes: 64 * 1024 * 1024, maxVideoCount: 5, ttlSeconds: 120, minFreeDiskBytes: 1024 * 1024 * 1024),
            availableDiskSpaceProvider: { simulatedFreeSpace }
        )
        let data = Data(repeating: 0x33, count: 64 * 1024)
        XCTAssertTrue(manager.storeSegment(data: data, namespace: "old_4k", key: "s1", contentType: "video/MP2T", now: 1000))
        // 超过 120s TTL 后写入新影片，旧影片应被自动清理
        XCTAssertTrue(manager.storeSegment(data: data, namespace: "new_4k", key: "s2", contentType: "video/MP2T", now: 1200))
        XCTAssertNil(manager.lookupSegment(namespace: "old_4k", key: "s1", now: 1201))
        XCTAssertNotNil(manager.lookupSegment(namespace: "new_4k", key: "s2", now: 1201))

        // 设备剩余空间跌破 1GB 红线时，拒绝继续落盘
        simulatedFreeSpace = 500 * 1024 * 1024
        XCTAssertFalse(manager.storeSegment(data: data, namespace: "new_4k", key: "s3", contentType: "video/MP2T", now: 1205))
    }

    func testM3U8RewritingAndByteRangeParsing() {
        let baseURL = URL(string: "https://cdn.quark.cn/v1/stream/master.m3u8?auth_key=123")!
        let m3u8 = """
        #EXTM3U
        #EXT-X-VERSION:7
        #EXT-X-MAP:URI="init.mp4?auth_key=123"
        #EXT-X-KEY:METHOD=AES-128,URI="https://cdn.quark.cn/v1/key.bin?token=abc"
        #EXTINF:4.0,
        seg_001.m4s?auth_key=123
        sub/4k.m3u8?auth_key=123
        """

        let rewritten = LocalMediaCacheProxy.rewriteM3U8(content: m3u8, baseURL: baseURL, sessionID: "sess1", port: 54321)
        XCTAssertTrue(rewritten.contains("http://127.0.0.1:54321/seg/sess1/chunk.mp4?u="))
        XCTAssertTrue(rewritten.contains("http://127.0.0.1:54321/seg/sess1/chunk.bin?u="))
        XCTAssertTrue(rewritten.contains("http://127.0.0.1:54321/seg/sess1/chunk.m4s?u="))
        XCTAssertTrue(rewritten.contains("http://127.0.0.1:54321/hls/sess1/sub.m3u8?u="))

        let r1 = LocalMediaCacheProxy.parseSingleByteRange("bytes=0-1023", totalLength: 4096)
        XCTAssertEqual(r1?.start, 0)
        XCTAssertEqual(r1?.end, 1023)

        let r2 = LocalMediaCacheProxy.parseSingleByteRange("bytes=2048-", totalLength: 4096)
        XCTAssertEqual(r2?.start, 2048)
        XCTAssertEqual(r2?.end, 4095)
    }
}
