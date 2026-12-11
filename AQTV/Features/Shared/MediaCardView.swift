import SwiftUI

// MARK: - Apple TV Cinema & Smoked Glass Theme

public enum TVTheme {
    // 柔和深灰蓝影院基底（提亮一档，保留 Apple TV 高级通透感，同时维持文字高对比）
    public static let backgroundTop = Color(red: 0.108, green: 0.122, blue: 0.162)
    public static let backgroundBottom = Color(red: 0.066, green: 0.075, blue: 0.102)

    // 暗调烟熏玻璃表面层级（低存在感，高对比留给唯一焦点）
    public static let surface = Color.white.opacity(0.065)
    public static let surfaceElevated = Color.white.opacity(0.105)
    public static let surfaceFocused = Color(white: 0.95)
    public static let glassDarkFill = Color(red: 0.08, green: 0.09, blue: 0.12)
    public static let glassBorder = Color.white.opacity(0.13)
    public static let glassHairline = Color.white.opacity(0.08)
    public static let focusInk = Color(red: 0.07, green: 0.08, blue: 0.10)

    // 克制点缀色
    public static let accentBlue = Color(red: 0.25, green: 0.54, blue: 0.98)
    public static let accentCyan = Color(red: 0.48, green: 0.80, blue: 0.98)
    public static let vipGold = Color(red: 0.92, green: 0.78, blue: 0.48)

    public static var appBackground: some View {
        ZStack {
            LinearGradient(
                colors: [backgroundTop, backgroundBottom],
                startPoint: .top,
                endPoint: .bottom
            )
            RadialGradient(
                colors: [Color(red: 0.22, green: 0.27, blue: 0.40).opacity(0.30), .clear],
                center: UnitPoint(x: 0.62, y: 0.12),
                startRadius: 60,
                endRadius: 1100
            )
        }
        .ignoresSafeArea()
    }

    /// 电影色调调色板（用于无缩略图时的艺术氛围背景，按片名稳定分配）
    public static func cinemaPalette(for seed: String) -> [Color] {
        let palettes: [[Color]] = [
            [Color(red: 0.13, green: 0.20, blue: 0.34), Color(red: 0.06, green: 0.09, blue: 0.16), Color(red: 0.03, green: 0.04, blue: 0.07)],
            [Color(red: 0.28, green: 0.17, blue: 0.12), Color(red: 0.12, green: 0.08, blue: 0.07), Color(red: 0.04, green: 0.03, blue: 0.04)],
            [Color(red: 0.09, green: 0.23, blue: 0.25), Color(red: 0.05, green: 0.11, blue: 0.14), Color(red: 0.03, green: 0.05, blue: 0.07)],
            [Color(red: 0.23, green: 0.12, blue: 0.22), Color(red: 0.10, green: 0.06, blue: 0.12), Color(red: 0.04, green: 0.03, blue: 0.05)],
            [Color(red: 0.17, green: 0.19, blue: 0.23), Color(red: 0.09, green: 0.10, blue: 0.13), Color(red: 0.04, green: 0.04, blue: 0.06)]
        ]
        let hash = abs(seed.unicodeScalars.reduce(0) { ($0 &* 31) &+ Int($1.value) })
        return palettes[hash % palettes.count]
    }
}

// MARK: - Apple TV User Avatar View (Real Avatar + Elegant Monogram Fallback)

public struct TVUserAvatarView: View {
    public let avatarURL: String?
    public let nickname: String
    public let size: CGFloat

    public init(avatarURL: String?, nickname: String, size: CGFloat) {
        self.avatarURL = avatarURL
        self.nickname = nickname
        self.size = size
    }

    private var initialGlyph: String {
        let trimmed = nickname.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "夸" : String(trimmed.prefix(1))
    }

    public var body: some View {
        ZStack {
            if let raw = avatarURL, let url = URL(string: raw) {
                AsyncImage(url: url) { phase in
                    switch phase {
                    case .success(let image):
                        image
                            .resizable()
                            .scaledToFill()
                    default:
                        monogramFallback
                    }
                }
            } else {
                monogramFallback
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .overlay(
            Circle()
                .strokeBorder(Color.white.opacity(0.24), lineWidth: size >= 64 ? 1.5 : 1)
        )
    }

    private var monogramFallback: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(red: 0.24, green: 0.34, blue: 0.52),
                    Color(red: 0.13, green: 0.17, blue: 0.26)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            Text(initialGlyph)
                .font(.system(size: size * 0.44, weight: .semibold, design: .rounded))
                .foregroundStyle(.white.opacity(0.92))
        }
    }
}

// MARK: - Apple TV Smoked Glass Surface

public struct TVSmokedGlassSurface<S: InsettableShape>: View {
    public let shape: S
    public var darkOpacity: Double = 0.56
    public var borderOpacity: Double = 0.14

    public init(shape: S, darkOpacity: Double = 0.56, borderOpacity: Double = 0.14) {
        self.shape = shape
        self.darkOpacity = darkOpacity
        self.borderOpacity = borderOpacity
    }

    public var body: some View {
        ZStack {
            shape.fill(.ultraThinMaterial)
            shape.fill(TVTheme.glassDarkFill.opacity(darkOpacity))
            shape.strokeBorder(
                LinearGradient(
                    colors: [.white.opacity(borderOpacity * 1.45), .white.opacity(borderOpacity * 0.45)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                lineWidth: 0.9
            )
        }
    }
}

// MARK: - Minimal Apple-Style Spec Badge (4K / HDR / Dolby Vision)

public struct TVSpecBadge: View {
    public let text: String
    public var prominent: Bool = false

    public init(_ text: String, prominent: Bool = false) {
        self.text = text
        self.prominent = prominent
    }

    public var body: some View {
        let isDolby = text == "杜比视界"
        Text(text)
            .font(.system(size: 14, weight: .semibold, design: .rounded))
            .tracking(0.4)
            .foregroundStyle(isDolby ? TVTheme.vipGold : Color.white.opacity(0.90))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(prominent ? Color.black.opacity(0.36) : Color.white.opacity(0.06))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(
                        isDolby ? TVTheme.vipGold.opacity(0.55) : Color.white.opacity(0.34),
                        lineWidth: 1
                    )
            )
    }
}

// MARK: - Cinematic Fallback Artwork (No Thumbnail)

public struct TVCinemaArtwork: View {
    public let title: String
    public let seed: String
    public var compact: Bool = false

    public init(title: String, seed: String, compact: Bool = false) {
        self.title = title
        self.seed = seed
        self.compact = compact
    }

    private var artworkLabel: String {
        if let episode = title.range(of: #"S\d{1,2}E\d{1,3}"#, options: [.regularExpression, .caseInsensitive]) {
            return title[episode].uppercased()
        }
        return String(title.prefix(2))
    }

    public var body: some View {
        let colors = TVTheme.cinemaPalette(for: seed)
        ZStack {
            LinearGradient(
                colors: [colors[0], colors[1], colors[2]],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            RadialGradient(
                colors: [colors[0].opacity(0.85), .clear],
                center: UnitPoint(x: 0.78, y: 0.22),
                startRadius: 10,
                endRadius: compact ? 220 : 560
            )
            .blendMode(.screen)

            Circle()
                .fill(Color.white.opacity(0.05))
                .frame(width: compact ? 240 : 620, height: compact ? 240 : 620)
                .blur(radius: compact ? 42 : 90)
                .offset(x: compact ? 110 : 280, y: compact ? -60 : -140)

            if compact {
                Text(artworkLabel)
                    .font(.system(size: 56, weight: .bold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.24))
                    .lineLimit(1)
                    .padding(.bottom, 18)
                    .accessibilityHidden(true)
            }
        }
    }
}

// MARK: - Apple Smoked Glass Pill Button Style (tvOS)

public struct TVPillButtonStyle: ButtonStyle {
    public var isSelected: Bool = false

    public init(isSelected: Bool = false) {
        self.isSelected = isSelected
    }

    public func makeBody(configuration: Configuration) -> some View {
        PillBody(configuration: configuration, isSelected: isSelected)
    }

    private struct PillBody: View {
        @Environment(\.isFocused) private var isFocused
        let configuration: Configuration
        let isSelected: Bool

        var body: some View {
            configuration.label
                .font(.system(size: 22, weight: isFocused || isSelected ? .semibold : .medium))
                .foregroundStyle(
                    isFocused
                        ? TVTheme.focusInk
                        : (isSelected ? Color.white : Color.white.opacity(0.78))
                )
                .padding(.horizontal, 24)
                .padding(.vertical, 12)
                .background {
                    if isFocused {
                        Capsule().fill(TVTheme.surfaceFocused)
                    } else {
                        TVSmokedGlassSurface(
                            shape: Capsule(),
                            darkOpacity: isSelected ? 0.34 : 0.56,
                            borderOpacity: isSelected ? 0.24 : 0.12
                        )
                        .overlay {
                            if isSelected {
                                Capsule().fill(Color.white.opacity(0.11))
                            }
                        }
                    }
                }
                .scaleEffect(configuration.isPressed ? 0.96 : (isFocused ? 1.05 : 1.0))
                .shadow(color: isFocused ? Color.black.opacity(0.38) : .clear, radius: 18, y: 8)
                .animation(.spring(response: 0.24, dampingFraction: 0.84), value: isFocused)
        }
    }
}

// MARK: - Hero Button Style (Apple TV+ Pure Warm White Primary + Smoked Secondary)

public struct TVHeroButtonStyle: ButtonStyle {
    public var isPrimary: Bool = true

    public init(isPrimary: Bool = true) {
        self.isPrimary = isPrimary
    }

    public func makeBody(configuration: Configuration) -> some View {
        HeroButtonBody(configuration: configuration, isPrimary: isPrimary)
    }

    private struct HeroButtonBody: View {
        @Environment(\.isFocused) private var isFocused
        let configuration: Configuration
        let isPrimary: Bool

        var body: some View {
            configuration.label
                .font(.system(size: 24, weight: .semibold))
                .foregroundStyle(
                    isFocused
                        ? TVTheme.focusInk
                        : (isPrimary ? TVTheme.focusInk : Color.white.opacity(0.92))
                )
                .padding(.horizontal, 34)
                .padding(.vertical, 16)
                .background {
                    let shape = Capsule()
                    if isFocused {
                        shape.fill(Color.white)
                    } else if isPrimary {
                        shape.fill(Color.white.opacity(0.88))
                    } else {
                        TVSmokedGlassSurface(shape: shape, darkOpacity: 0.50, borderOpacity: 0.16)
                    }
                }
                .scaleEffect(configuration.isPressed ? 0.97 : (isFocused ? 1.05 : 1.0))
                .shadow(color: Color.black.opacity(isFocused ? 0.42 : 0.24), radius: 22, y: 10)
                .animation(.spring(response: 0.24, dampingFraction: 0.84), value: isFocused)
        }
    }
}

public struct TVHeroIconButtonStyle: ButtonStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        BodyView(configuration: configuration)
    }

    private struct BodyView: View {
        @Environment(\.isFocused) private var isFocused
        let configuration: Configuration

        var body: some View {
            configuration.label
                .foregroundStyle(isFocused ? TVTheme.focusInk : Color.white.opacity(0.90))
                .padding(18)
                .background {
                    if isFocused {
                        Circle().fill(Color.white)
                    } else {
                        TVSmokedGlassSurface(shape: Circle(), darkOpacity: 0.50, borderOpacity: 0.16)
                    }
                }
                .scaleEffect(configuration.isPressed ? 0.96 : (isFocused ? 1.06 : 1.0))
                .shadow(color: Color.black.opacity(isFocused ? 0.40 : 0.22), radius: 18, y: 8)
                .animation(.spring(response: 0.24, dampingFraction: 0.84), value: isFocused)
        }
    }
}

// MARK: - 16:9 Cinema Video Poster Card

public struct VideoPosterCard: View {
    public let file: QuarkFileItem
    public let progress: Double?
    public let cardWidth: CGFloat?
    public let onSelect: () -> Void

    public init(file: QuarkFileItem, progress: Double? = nil, cardWidth: CGFloat? = 412, onSelect: @escaping () -> Void) {
        self.file = file
        self.progress = progress
        self.cardWidth = cardWidth
        self.onSelect = onSelect
    }

    private var cleanTitle: String {
        TVFormatters.displayTitle(for: file.filename)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Button(action: onSelect) {
                Color.clear
                    .aspectRatio(16.0 / 9.0, contentMode: .fit)
                    .frame(width: cardWidth)
                    .overlay {
                        ZStack(alignment: .bottomLeading) {
                            thumbnailLayer
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .clipped()

                            LinearGradient(
                                stops: [
                                    .init(color: .clear, location: 0.46),
                                    .init(color: .black.opacity(0.74), location: 1.0)
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )

                            VStack(alignment: .leading, spacing: 10) {
                                HStack(spacing: 8) {
                                    ForEach(TVFormatters.mediaBadges(for: file.filename).prefix(2), id: \.self) { badge in
                                        TVSpecBadge(badge, prominent: true)
                                    }
                                    Spacer()
                                    if file.duration > 0 {
                                        Text(TVFormatters.duration(Double(file.duration)))
                                            .font(.system(size: 15, weight: .medium, design: .monospaced))
                                            .foregroundStyle(.white.opacity(0.86))
                                            .padding(.horizontal, 9)
                                            .padding(.vertical, 3.5)
                                            .background(Color.black.opacity(0.42), in: Capsule())
                                    }
                                }

                                if let progress, progress > 0.01 {
                                    GeometryReader { geo in
                                        ZStack(alignment: .leading) {
                                            Capsule().fill(Color.white.opacity(0.24))
                                            Capsule()
                                                .fill(Color.white)
                                                .frame(width: max(8, geo.size.width * progress))
                                        }
                                    }
                                    .frame(height: 3.5)
                                }
                            }
                            .padding(16)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.9)
                    )
            }
            .buttonStyle(.card)

            Text(cleanTitle)
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(.white.opacity(0.92))
                .lineLimit(1)
                .frame(maxWidth: cardWidth ?? .infinity, alignment: .leading)
                .padding(.horizontal, 4)
        }
        .frame(width: cardWidth, alignment: .leading)
    }

    @ViewBuilder
    private var thumbnailLayer: some View {
        if let raw = file.thumbnailURL, let url = URL(string: raw) {
            AsyncImage(url: url) { phase in
                switch phase {
                case .success(let image):
                    image.resizable().scaledToFill()
                default:
                    TVCinemaArtwork(title: cleanTitle, seed: file.fid + file.filename, compact: true)
                }
            }
        } else {
            TVCinemaArtwork(title: cleanTitle, seed: file.fid + file.filename, compact: true)
        }
    }
}

// MARK: - File Grid Card (Folders & General Files)

public struct FileGridCard: View {
    public let file: QuarkFileItem
    public let cardWidth: CGFloat?
    public let focusedID: FocusState<String?>.Binding?
    public let onSelect: () -> Void

    public init(
        file: QuarkFileItem,
        cardWidth: CGFloat? = nil,
        focusedID: FocusState<String?>.Binding? = nil,
        onSelect: @escaping () -> Void
    ) {
        self.file = file
        self.cardWidth = cardWidth
        self.focusedID = focusedID
        self.onSelect = onSelect
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let focusedID {
                cardButton
                    .focused(focusedID, equals: file.fid)
            } else {
                cardButton
            }

            VStack(alignment: .leading, spacing: 5) {
                Text(file.isVideo ? TVFormatters.displayTitle(for: file.filename) : file.filename)
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.94))
                    .lineLimit(1)
                HStack(spacing: 8) {
                    Text(file.isDirectory ? "文件夹" : TVFormatters.fileSize(file.size))
                    if file.updatedAt > 0 {
                        Text("· \(TVFormatters.relativeDate(file.updatedDate))")
                    } else if !file.isDirectory && file.duration > 0 {
                        Text("· \(TVFormatters.duration(Double(file.duration)))")
                    }
                }
                .font(.system(size: 16))
                .foregroundStyle(.white.opacity(0.50))
                .lineLimit(1)
            }
            .frame(maxWidth: cardWidth ?? .infinity, alignment: .leading)
            .padding(.horizontal, 4)
        }
        .frame(width: cardWidth, alignment: .leading)
    }

    private var cardButton: some View {
        Button(action: onSelect) {
            Color.clear
                .aspectRatio(16.0 / 9.5, contentMode: .fit)
                .frame(width: cardWidth)
                .overlay {
                    ZStack {
                        if let raw = file.thumbnailURL, let url = URL(string: raw), !file.isDirectory {
                            AsyncImage(url: url) { phase in
                                switch phase {
                                case .success(let image):
                                    image.resizable().scaledToFill()
                                default:
                                    iconPlaceholder
                                }
                            }
                        } else {
                            iconPlaceholder
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()
                }
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.9)
                )
        }
        .buttonStyle(.card)
    }

    private var iconPlaceholder: some View {
        ZStack {
            LinearGradient(
                colors: iconGradient,
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            RadialGradient(
                colors: [Color.white.opacity(0.07), .clear],
                center: .topTrailing,
                startRadius: 10,
                endRadius: 210
            )
            Image(systemName: iconSymbol)
                .font(.system(size: 54, weight: .light))
                .foregroundStyle(.white.opacity(0.84))
        }
    }

    private var iconSymbol: String {
        if file.isDirectory { return "folder.fill" }
        if file.isVideo { return "play.rectangle.fill" }
        if file.isAudio { return "waveform" }
        if file.isImage { return "photo" }
        if file.isSubtitle { return "captions.bubble" }
        return "doc"
    }

    private var iconGradient: [Color] {
        if file.isDirectory {
            return [Color(red: 0.14, green: 0.19, blue: 0.29), Color(red: 0.08, green: 0.10, blue: 0.15)]
        }
        if file.isVideo {
            return TVTheme.cinemaPalette(for: file.filename)
        }
        if file.isAudio {
            return [Color(red: 0.26, green: 0.13, blue: 0.22), Color(red: 0.10, green: 0.06, blue: 0.11)]
        }
        if file.isImage {
            return [Color(red: 0.10, green: 0.22, blue: 0.23), Color(red: 0.05, green: 0.10, blue: 0.12)]
        }
        return [Color(red: 0.15, green: 0.16, blue: 0.20), Color(red: 0.08, green: 0.09, blue: 0.12)]
    }
}

// MARK: - File List Row (Apple tvOS Native Focus Lift Row)

public struct FileListRow: View {
    public let file: QuarkFileItem
    public let focusedID: FocusState<String?>.Binding?
    public let onSelect: () -> Void

    public init(
        file: QuarkFileItem,
        focusedID: FocusState<String?>.Binding? = nil,
        onSelect: @escaping () -> Void
    ) {
        self.file = file
        self.focusedID = focusedID
        self.onSelect = onSelect
    }

    public var body: some View {
        if let focusedID {
            rowButton
                .focused(focusedID, equals: file.fid)
        } else {
            rowButton
        }
    }

    private var rowButton: some View {
        Button(action: onSelect) {
            RowContent(file: file)
        }
        .buttonStyle(TVListRowButtonStyle())
    }

    private struct RowContent: View {
        @Environment(\.isFocused) private var isFocused
        let file: QuarkFileItem

        var body: some View {
            HStack(spacing: 22) {
                Image(systemName: rowIcon)
                    .font(.system(size: 26, weight: .medium))
                    .foregroundStyle(isFocused ? TVTheme.focusInk : rowColor)
                    .frame(width: 42)

                VStack(alignment: .leading, spacing: 4) {
                    Text(file.isVideo ? TVFormatters.displayTitle(for: file.filename) : file.filename)
                        .font(.system(size: 23, weight: .semibold))
                        .foregroundStyle(isFocused ? TVTheme.focusInk : Color.white.opacity(0.94))
                        .lineLimit(1)
                    HStack(spacing: 12) {
                        Text(file.isDirectory ? "文件夹" : TVFormatters.fileSize(file.size))
                        if file.duration > 0 {
                            Text("· \(TVFormatters.duration(Double(file.duration)))")
                        }
                        if file.updatedAt > 0 {
                            Text("· \(TVFormatters.relativeDate(file.updatedDate))")
                        }
                    }
                    .font(.system(size: 18))
                    .foregroundStyle(isFocused ? TVTheme.focusInk.opacity(0.62) : Color.white.opacity(0.48))
                }

                Spacer()

                if file.isDirectory {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(isFocused ? TVTheme.focusInk.opacity(0.55) : Color.white.opacity(0.36))
                } else if file.isVideo {
                    Image(systemName: "play.fill")
                        .font(.system(size: 20))
                        .foregroundStyle(isFocused ? TVTheme.focusInk : Color.white.opacity(0.70))
                }
            }
            .padding(.horizontal, 26)
            .padding(.vertical, 19)
        }

        private var rowIcon: String {
            if file.isDirectory { return "folder.fill" }
            if file.isVideo { return "film" }
            if file.isAudio { return "waveform" }
            if file.isImage { return "photo" }
            if file.isSubtitle { return "captions.bubble" }
            return "doc"
        }

        private var rowColor: Color {
            if file.isDirectory { return TVTheme.accentCyan }
            if file.isVideo { return Color.white.opacity(0.84) }
            if file.isAudio { return Color(red: 0.94, green: 0.56, blue: 0.72) }
            if file.isImage { return Color(red: 0.48, green: 0.86, blue: 0.76) }
            return Color.white.opacity(0.52)
        }
    }
}

public struct TVListRowButtonStyle: ButtonStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        BodyView(configuration: configuration)
    }

    private struct BodyView: View {
        @Environment(\.isFocused) private var isFocused
        let configuration: Configuration

        var body: some View {
            configuration.label
                .background {
                    let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
                    if isFocused {
                        shape.fill(TVTheme.surfaceFocused)
                    } else {
                        TVSmokedGlassSurface(shape: shape, darkOpacity: 0.56, borderOpacity: 0.10)
                    }
                }
                .scaleEffect(configuration.isPressed ? 0.985 : (isFocused ? 1.02 : 1.0))
                .shadow(color: isFocused ? Color.black.opacity(0.36) : .clear, radius: 18, y: 8)
                .animation(.spring(response: 0.22, dampingFraction: 0.84), value: isFocused)
        }
    }
}
