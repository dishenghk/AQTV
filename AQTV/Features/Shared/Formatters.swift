import Foundation

public enum TVFormatters {
    public static func fileSize(_ bytes: Int64) -> String {
        guard bytes > 0 else { return "—" }
        let units = ["B", "KB", "MB", "GB", "TB"]
        var value = Double(bytes)
        var unitIndex = 0
        while value >= 1024 && unitIndex < units.count - 1 {
            value /= 1024
            unitIndex += 1
        }
        if unitIndex == 0 {
            return "\(bytes) B"
        }
        return String(format: "%.1f %@", value, units[unitIndex])
    }

    public static func duration(_ seconds: Double) -> String {
        guard seconds.isFinite && seconds > 0 else { return "00:00" }
        let total = Int(seconds)
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%02d:%02d", m, s)
    }

    public static func relativeDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.string(from: date)
    }

    /// 剧集自然排序（例如 E01 < E02 < E10）
    public static func naturalSort(_ items: [QuarkFileItem]) -> [QuarkFileItem] {
        items.sorted {
            $0.filename.localizedStandardCompare($1.filename) == .orderedAscending
        }
    }

    /// 从文件名提取分辨率/HDR 标签，用于海报角标
    public static func mediaBadges(for filename: String) -> [String] {
        let upper = filename.uppercased()
        var badges: [String] = []
        if upper.contains("2160P") || upper.contains("4K") || upper.contains("UHD") {
            badges.append("4K")
        } else if upper.contains("1080P") {
            badges.append("1080P")
        }
        if upper.contains("DV") || upper.contains("DOLBY") || upper.contains("DOVI") {
            badges.append("杜比视界")
        } else if upper.contains("HDR") {
            badges.append("HDR")
        }
        return badges
    }

    /// 清洗网盘视频文件名，提取适合 Apple TV 影院展示的干净片名
    public static func displayTitle(for filename: String) -> String {
        let stem = (filename as NSString).deletingPathExtension
        let cleaned = stem
            .replacingOccurrences(of: "(?i)[\\s._\\-\\[\\(]*(2160p|1080p|720p|4k|uhd|hdr10\\+?|hdr|dv|dovi|dolby[\\s._-]*vision|hevc|h\\.?265|h\\.?264|x265|x264|60fps|30fps|remux|bluray|web-?dl|atmos)[\\s._\\-\\]\\)]*", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "(?i)[\\s._\\-]+(19\\d{2}|20\\d{2})\\b", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "[._]+", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "\\s{2,}", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        // 若清洗后为空，回退到去扩展名原串
        let base = cleaned.isEmpty ? stem : cleaned
        // 剧集格式优化：如 "S01E01 启程" -> "S01E01 · 启程"
        if let range = base.range(of: "^(S\\d{1,2}E\\d{1,3})\\s+(.+)$", options: [.regularExpression, .caseInsensitive]) {
            let matched = String(base[range])
            let parts = matched.split(separator: " ", maxSplits: 1)
            if parts.count == 2 {
                return "\(parts[0].uppercased()) · \(parts[1])"
            }
        }
        return base
    }

    /// 从文件名提取年份（若存在）
    public static func releaseYear(for filename: String) -> String? {
        guard let range = filename.range(of: "\\b(19\\d{2}|20\\d{2})\\b", options: .regularExpression) else {
            return nil
        }
        return String(filename[range])
    }

    /// 根据视频文件名对同目录外挂字幕进行语言与格式优先级排序（简中/繁中/特效ASS优先）
    public static func rankSubtitles(_ subtitles: [QuarkFileItem], for video: QuarkFileItem) -> [QuarkFileItem] {
        let videoStem = (video.filename as NSString).deletingPathExtension.lowercased()
        return subtitles.sorted { a, b in
            subtitleScore(a, videoStem: videoStem) > subtitleScore(b, videoStem: videoStem)
        }
    }

    private static func subtitleScore(_ sub: QuarkFileItem, videoStem: String) -> Int {
        let lower = sub.filename.lowercased()
        let stem = (lower as NSString).deletingPathExtension
        var score = 0
        if stem == videoStem {
            score += 100
        } else if stem.hasPrefix(videoStem) {
            score += 80
        }
        if [".chs", ".sc", ".zh-cn", ".zh-hans", ".gb", "简体", "简中", "双语"].contains(where: { lower.contains($0) }) {
            score += 40
        } else if [".cht", ".tc", ".zh-tw", ".zh-hk", ".zh-hant", ".big5", "繁体", "繁中"].contains(where: { lower.contains($0) }) {
            score += 30
        } else if lower.contains(".zh") || lower.contains(".chi") || lower.contains("中文") {
            score += 25
        }
        if sub.fileExtension == "ass" || sub.fileExtension == "ssa" {
            score += 10
        } else if sub.fileExtension == "srt" {
            score += 5
        }
        return score
    }
}
