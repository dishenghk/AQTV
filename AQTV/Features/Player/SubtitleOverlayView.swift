import SwiftUI
import KSPlayer

/// 独立的原生 AVPlayer 外挂字幕状态对象，隔离高频刷新，避免触发 AVPlayerViewController 重建菜单
@MainActor
final class AVSubtitleOverlayState: ObservableObject {
    @Published var frame = SubtitleFrame(topText: nil, middleText: nil, bottomText: nil)

    func clear() {
        if !frame.isEmpty {
            frame = SubtitleFrame(topText: nil, middleText: nil, bottomText: nil)
        }
    }

    func update(cues: [SubtitleCue], at time: Double) {
        let next = SubtitleParser.activeFrame(in: cues, at: time)
        if next != frame {
            frame = next
        }
    }
}

/// 隔离订阅的 AVPlayer 外挂字幕叠加层（支持顶部 \an8 与底部双轨渲染）
struct AVSubtitleOverlayView: View {
    @ObservedObject var state: AVSubtitleOverlayState
    @ObservedObject var settings: AppSettingsStore

    var body: some View {
        VStack {
            if let top = state.frame.topText {
                subtitlePill(top)
                    .padding(.top, 52)
            }
            Spacer()
            if let mid = state.frame.middleText {
                subtitlePill(mid)
                Spacer()
            }
            if let bottom = state.frame.bottomText {
                subtitlePill(bottom)
                    .padding(.bottom, 76)
            }
        }
        .padding(.horizontal, 120)
        .allowsHitTesting(false)
    }

    private func subtitlePill(_ text: String) -> some View {
        Text(text)
            .font(.system(size: settings.subtitleSize.fontSize, weight: .semibold))
            .foregroundStyle(.white)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 28)
            .padding(.vertical, 12)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color.black.opacity(0.62))
            )
            .shadow(color: .black.opacity(0.88), radius: 6, y: 2)
    }
}

/// KSPlayer 引擎字幕叠加层（支持 ASS 特效样式、顶部/底部定位、以及蓝光 PGS / DVD 图形字幕）
struct KSSubtitleOverlayView: View {
    @ObservedObject var model: SubtitleModel

    var body: some View {
        ZStack {
            ForEach(model.parts) { part in
                partView(part)
            }
        }
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private func partView(_ part: SubtitlePart) -> some View {
        VStack {
            if let image = part.image {
                Spacer()
                GeometryReader { geometry in
                    let fitRect = fitRect(for: image, in: geometry.size)
                    Image(uiImage: image)
                        .resizable()
                        .offset(x: fitRect.origin.x, y: fitRect.origin.y)
                        .frame(width: fitRect.size.width, height: fitRect.size.height)
                }
                .padding(24)
            } else if let text = part.text {
                let textPosition = part.textPosition ?? SubtitleModel.textPosition
                if textPosition.verticalAlign == .bottom || textPosition.verticalAlign == .center {
                    Spacer()
                }
                Text(AttributedString(text))
                    .font(Font(SubtitleModel.textFont))
                    .foregroundStyle(SubtitleModel.textColor)
                    .italic(SubtitleModel.textItalic)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
                    .padding(.vertical, 10)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(SubtitleModel.textBackgroundColor)
                    )
                    .shadow(color: .black.opacity(0.92), radius: 3, x: 1, y: 2)
                    .padding(textPosition.edgeInsets)
                    .padding(.horizontal, 80)
                    .padding(.bottom, textPosition.verticalAlign == .bottom ? 54 : 18)
                if textPosition.verticalAlign == .top || textPosition.verticalAlign == .center {
                    Spacer()
                }
            }
        }
    }

    private func fitRect(for image: UIImage, in containerSize: CGSize) -> CGRect {
        guard image.size.width > 0, image.size.height > 0, containerSize.width > 0, containerSize.height > 0 else {
            return .zero
        }
        let scale = min(containerSize.width / image.size.width, containerSize.height / image.size.height, 1.0)
        let w = image.size.width * scale
        let h = image.size.height * scale
        let x = (containerSize.width - w) / 2
        let y = containerSize.height - h - 36
        return CGRect(x: x, y: max(0, y), width: w, height: h)
    }
}
