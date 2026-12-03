import XCTest
@testable import AQTV

final class NaturalSortTests: XCTestCase {
    func testEpisodeNaturalSort() {
        let items = [
            QuarkFileItem(fid: "3", filename: "S01E10.mp4"),
            QuarkFileItem(fid: "1", filename: "S01E02.mp4"),
            QuarkFileItem(fid: "2", filename: "S01E01.mp4")
        ]
        let sorted = TVFormatters.naturalSort(items)
        XCTAssertEqual(sorted.map(\.filename), ["S01E01.mp4", "S01E02.mp4", "S01E10.mp4"])
    }

    func testMediaBadgesAndFormatters() {
        let badges = TVFormatters.mediaBadges(for: "Dune.2160p.DV.HEVC.mkv")
        XCTAssertEqual(badges, ["4K", "杜比视界"])
        XCTAssertEqual(TVFormatters.duration(3661), "1:01:01")
        XCTAssertEqual(TVFormatters.fileSize(1024 * 1024 * 1024), "1.0 GB")
    }

    func testSubtitleRankingPrefersChineseAndASS() {
        let video = QuarkFileItem(fid: "v1", filename: "Dune.2024.2160p.mkv")
        let eng = QuarkFileItem(fid: "s1", filename: "Dune.2024.2160p.eng.srt")
        let cht = QuarkFileItem(fid: "s2", filename: "Dune.2024.2160p.cht.srt")
        let chsAss = QuarkFileItem(fid: "s3", filename: "Dune.2024.2160p.chs.ass")

        let ranked = TVFormatters.rankSubtitles([eng, cht, chsAss], for: video)
        XCTAssertEqual(ranked.map(\.fid), ["s3", "s2", "s1"])
    }
}
