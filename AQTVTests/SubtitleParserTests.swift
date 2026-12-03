import XCTest
@testable import AQTV

final class SubtitleParserTests: XCTestCase {
    func testParseSRTAndLookup() {
        let srt = """
        1
        00:00:01,500 --> 00:00:04,000
        你好，Apple TV

        2
        00:00:05,000 --> 00:00:08,250
        <i>第二行字幕</i>
        双行测试
        """

        let cues = SubtitleParser.parse(content: srt, fileExtension: "srt")
        XCTAssertEqual(cues.count, 2)
        XCTAssertEqual(SubtitleParser.activeText(in: cues, at: 0.5), nil)
        XCTAssertEqual(SubtitleParser.activeText(in: cues, at: 2.0), "你好，Apple TV")
        XCTAssertEqual(SubtitleParser.activeText(in: cues, at: 6.0), "第二行字幕\n双行测试")
        XCTAssertEqual(SubtitleParser.activeText(in: cues, at: 9.0), nil)
    }

    func testParseWebVTT() {
        let vtt = """
        WEBVTT

        00:01.000 --> 00:03.500 align:center
        WebVTT 字幕测试
        """
        let cues = SubtitleParser.parse(content: vtt, fileExtension: "vtt")
        XCTAssertEqual(cues.count, 1)
        XCTAssertEqual(SubtitleParser.activeText(in: cues, at: 2.0), "WebVTT 字幕测试")
    }

    func testParseASS() {
        let ass = """
        [Events]
        Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
        Dialogue: 0,0:00:10.00,0:00:15.50,Default,,0,0,0,,{\\an8}你好\\N世界
        Dialogue: 0,0:00:11.00,0:00:14.00,Default,,0,0,0,,底部台词
        """
        let cues = SubtitleParser.parse(content: ass, fileExtension: "ass")
        XCTAssertEqual(cues.count, 2)
        XCTAssertEqual(cues[0].alignment, .top)
        XCTAssertEqual(cues[1].alignment, .bottom)
        let frame = SubtitleParser.activeFrame(in: cues, at: 12.0)
        XCTAssertEqual(frame.topText, "你好\n世界")
        XCTAssertEqual(frame.bottomText, "底部台词")
    }
}
