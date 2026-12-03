import Foundation

public enum SubtitleVerticalAlignment: String, Sendable, Equatable {
    case bottom
    case middle
    case top
}

public struct SubtitleCue: Identifiable, Equatable, Sendable {
    public let id: Int
    public let startTime: Double
    public let endTime: Double
    public let text: String
    public let alignment: SubtitleVerticalAlignment
    public let isItalic: Bool
    public let isBold: Bool

    public init(
        id: Int,
        startTime: Double,
        endTime: Double,
        text: String,
        alignment: SubtitleVerticalAlignment = .bottom,
        isItalic: Bool = false,
        isBold: Bool = false
    ) {
        self.id = id
        self.startTime = startTime
        self.endTime = endTime
        self.text = text
        self.alignment = alignment
        self.isItalic = isItalic
        self.isBold = isBold
    }
}

public struct SubtitleFrame: Equatable, Sendable {
    public let topText: String?
    public let middleText: String?
    public let bottomText: String?

    public var isEmpty: Bool {
        topText == nil && middleText == nil && bottomText == nil
    }
}

/// 对应 Android 版 ESSubtitleModule：支持 SRT / WebVTT / ASS(SSA) 字幕解析、位置对齐与时间轴二分检索
public enum SubtitleParser {
    public static func parse(content: String, fileExtension: String) -> [SubtitleCue] {
        let ext = fileExtension.lowercased()
        let normalized = content
            .replacingOccurrences(of: "\u{FEFF}", with: "")
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        if ext == "ass" || ext == "ssa" || normalized.contains("[Events]") {
            return parseASS(normalized)
        }
        return parseSRTorVTT(normalized)
    }

    /// O(log N) 二分查找当前时间点对应的所有活跃字幕，并按顶部/中部/底部对齐分组
    public static func activeFrame(in cues: [SubtitleCue], at time: Double) -> SubtitleFrame {
        let matched = activeCues(in: cues, at: time)
        guard !matched.isEmpty else {
            return SubtitleFrame(topText: nil, middleText: nil, bottomText: nil)
        }
        let top = matched.filter { $0.alignment == .top }.map(\.text).joined(separator: "\n")
        let middle = matched.filter { $0.alignment == .middle }.map(\.text).joined(separator: "\n")
        let bottom = matched.filter { $0.alignment == .bottom }.map(\.text).joined(separator: "\n")
        return SubtitleFrame(
            topText: top.isEmpty ? nil : top,
            middleText: middle.isEmpty ? nil : middle,
            bottomText: bottom.isEmpty ? nil : bottom
        )
    }

    /// O(log N) 二分查找当前时间点对应的纯文本（向后兼容接口）
    public static func activeText(in cues: [SubtitleCue], at time: Double) -> String? {
        let matched = activeCues(in: cues, at: time)
        return matched.isEmpty ? nil : matched.map(\.text).joined(separator: "\n")
    }

    public static func activeCues(in cues: [SubtitleCue], at time: Double) -> [SubtitleCue] {
        guard !cues.isEmpty else { return [] }
        var low = 0
        var high = cues.count - 1
        var matchIndex: Int?

        while low <= high {
            let mid = (low + high) / 2
            let cue = cues[mid]
            if time < cue.startTime {
                high = mid - 1
            } else if time > cue.endTime {
                low = mid + 1
            } else {
                matchIndex = mid
                break
            }
        }

        guard let idx = matchIndex else { return [] }
        var matched: [SubtitleCue] = []
        var i = idx
        while i >= 0 && cues[i].endTime >= time {
            if cues[i].startTime <= time {
                matched.insert(cues[i], at: 0)
            }
            i -= 1
        }
        var j = idx + 1
        while j < cues.count && cues[j].startTime <= time {
            if cues[j].endTime >= time {
                matched.append(cues[j])
            }
            j += 1
        }
        return matched
    }

    // MARK: - SRT / WebVTT

    private static func parseSRTorVTT(_ text: String) -> [SubtitleCue] {
        let blocks = text.components(separatedBy: "\n\n")
        var cues: [SubtitleCue] = []
        var index = 0

        for rawBlock in blocks {
            let lines = rawBlock
                .split(separator: "\n", omittingEmptySubsequences: false)
                .map { String($0).trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }

            guard let timeLineIdx = lines.firstIndex(where: { $0.contains("-->") }) else {
                continue
            }

            let timeLine = lines[timeLineIdx]
            let parts = timeLine.components(separatedBy: "-->")
            guard parts.count == 2 else { continue }

            let startRaw = parts[0].trimmingCharacters(in: .whitespaces)
            let endRaw = parts[1].trimmingCharacters(in: .whitespaces).components(separatedBy: " ").first ?? ""

            guard let start = parseTimestamp(startRaw), let end = parseTimestamp(endRaw), end > start else {
                continue
            }

            let rawJoined = lines.dropFirst(timeLineIdx + 1).joined(separator: "\n")
            let align = extractAlignment(from: rawJoined)
            let isItalic = rawJoined.contains("<i>") || rawJoined.contains("\\i1")
            let isBold = rawJoined.contains("<b>") || rawJoined.contains("\\b1")
            let cleaned = stripMarkup(rawJoined)
            guard !cleaned.isEmpty else { continue }

            cues.append(
                SubtitleCue(
                    id: index,
                    startTime: start,
                    endTime: end,
                    text: cleaned,
                    alignment: align,
                    isItalic: isItalic,
                    isBold: isBold
                )
            )
            index += 1
        }

        return cues.sorted { $0.startTime < $1.startTime }
    }

    // MARK: - ASS / SSA

    private static func parseASS(_ text: String) -> [SubtitleCue] {
        var cues: [SubtitleCue] = []
        var index = 0
        var startCol = 1
        var endCol = 2
        var textCol = 9

        for line in text.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("Format:") {
                let cols = trimmed.dropFirst("Format:".count)
                    .split(separator: ",")
                    .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
                if let s = cols.firstIndex(of: "start") { startCol = s }
                if let e = cols.firstIndex(of: "end") { endCol = e }
                if let t = cols.firstIndex(of: "text") { textCol = t }
                continue
            }
            guard trimmed.hasPrefix("Dialogue:") else { continue }
            let payload = String(trimmed.dropFirst("Dialogue:".count)).trimmingCharacters(in: .whitespaces)
            let fields = splitLimit(payload, separator: ",", maxSplits: textCol)
            guard fields.count > textCol else { continue }

            guard let start = parseTimestamp(fields[startCol]),
                  let end = parseTimestamp(fields[endCol]),
                  end > start else { continue }

            let rawPayload = fields[textCol]
            let align = extractAlignment(from: rawPayload)
            let isItalic = rawPayload.contains("\\i1")
            let isBold = rawPayload.contains("\\b1")
            let rawText = rawPayload
                .replacingOccurrences(of: "\\N", with: "\n")
                .replacingOccurrences(of: "\\n", with: "\n")
                .replacingOccurrences(of: "\\h", with: " ")
            let cleaned = stripASSOverrides(rawText)
            guard !cleaned.isEmpty else { continue }

            cues.append(
                SubtitleCue(
                    id: index,
                    startTime: start,
                    endTime: end,
                    text: cleaned,
                    alignment: align,
                    isItalic: isItalic,
                    isBold: isBold
                )
            )
            index += 1
        }

        return cues.sorted { $0.startTime < $1.startTime }
    }

    private static func extractAlignment(from s: String) -> SubtitleVerticalAlignment {
        if s.contains("\\an7") || s.contains("\\an8") || s.contains("\\an9") {
            return .top
        }
        if s.contains("\\an4") || s.contains("\\an5") || s.contains("\\an6") {
            return .middle
        }
        return .bottom
    }

    private static func splitLimit(_ str: String, separator: Character, maxSplits: Int) -> [String] {
        var result: [String] = []
        var current = ""
        var splits = 0
        for ch in str {
            if ch == separator && splits < maxSplits {
                result.append(current)
                current = ""
                splits += 1
            } else {
                current.append(ch)
            }
        }
        result.append(current)
        return result
    }

    /// 解析 `HH:MM:SS,mmm` / `HH:MM:SS.mmm` / `MM:SS.mmm` / `H:MM:SS.cc`
    public static func parseTimestamp(_ raw: String) -> Double? {
        let s = raw.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        let parts = s.split(separator: ":")
        if parts.count == 3 {
            guard let h = Double(parts[0]), let m = Double(parts[1]), let sec = Double(parts[2]) else {
                return nil
            }
            return h * 3600 + m * 60 + sec
        } else if parts.count == 2 {
            guard let m = Double(parts[0]), let sec = Double(parts[1]) else {
                return nil
            }
            return m * 60 + sec
        }
        return nil
    }

    private static func stripMarkup(_ s: String) -> String {
        s.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "\\{[^\\}]+\\}", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func stripASSOverrides(_ s: String) -> String {
        s.replacingOccurrences(of: "\\{[^\\}]*\\}", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
