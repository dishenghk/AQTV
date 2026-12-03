import SwiftUI
import UIKit

/// Apple TV Siri Remote 播放态按键捕获器：
/// - 播放态按确认 / 上 / 下 / 左 / 右 / 播放暂停均切入控制态
/// - 短按左/右：快退/快进 15s 并切入控制态聚焦进度条
/// - 长按右键（>0.45s）：2.0x 倍速快进，松手恢复原速
/// - 控制态下彻底放行给原生 tvOS Focus Engine
struct SiriRemotePressCaptureView: UIViewRepresentable {
    var isInterceptingNavigation: Bool
    var onShortLeft: () -> Void
    var onShortRight: () -> Void
    var onLongRightStart: () -> Void
    var onLongRightEnd: () -> Void
    var onShowControlsForSlider: () -> Void
    var onShowControlsForEpisodes: () -> Void
    var onPlayPause: () -> Void

    func makeUIView(context: Context) -> PressCaptureUIView {
        let view = PressCaptureUIView()
        syncCallbacks(view)
        return view
    }

    func updateUIView(_ uiView: PressCaptureUIView, context: Context) {
        syncCallbacks(uiView)
        if uiView.isInterceptingNavigation != isInterceptingNavigation {
            uiView.isInterceptingNavigation = isInterceptingNavigation
            uiView.setNeedsFocusUpdate()
            uiView.updateFocusIfNeeded()
        }
    }

    private func syncCallbacks(_ view: PressCaptureUIView) {
        view.isInterceptingNavigation = isInterceptingNavigation
        view.onShortLeft = onShortLeft
        view.onShortRight = onShortRight
        view.onLongRightStart = onLongRightStart
        view.onLongRightEnd = onLongRightEnd
        view.onShowControlsForSlider = onShowControlsForSlider
        view.onShowControlsForEpisodes = onShowControlsForEpisodes
        view.onPlayPause = onPlayPause
    }
}

final class PressCaptureUIView: UIView {
    var isInterceptingNavigation = true
    var onShortLeft: (() -> Void)?
    var onShortRight: (() -> Void)?
    var onLongRightStart: (() -> Void)?
    var onLongRightEnd: (() -> Void)?
    var onShowControlsForSlider: (() -> Void)?
    var onShowControlsForEpisodes: (() -> Void)?
    var onPlayPause: (() -> Void)?

    private var rightHoldTimer: Timer?
    private var isSpeedBoosting = false
    private var activeArrowType: UIPress.PressType?

    override var canBecomeFocused: Bool {
        isInterceptingNavigation
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear

        let swipeUp = UISwipeGestureRecognizer(target: self, action: #selector(handleSwipe(_:)))
        swipeUp.direction = .up
        addGestureRecognizer(swipeUp)

        let swipeDown = UISwipeGestureRecognizer(target: self, action: #selector(handleSwipe(_:)))
        swipeDown.direction = .down
        addGestureRecognizer(swipeDown)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc private func handleSwipe(_ gesture: UISwipeGestureRecognizer) {
        guard isInterceptingNavigation else { return }
        switch gesture.direction {
        case .up:
            onShowControlsForSlider?()
        case .down:
            onShowControlsForEpisodes?()
        default:
            break
        }
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        guard let press = presses.first else {
            super.pressesBegan(presses, with: event)
            return
        }

        if press.type == .playPause {
            onPlayPause?()
            return
        }

        guard isInterceptingNavigation else {
            super.pressesBegan(presses, with: event)
            return
        }

        switch press.type {
        case .leftArrow:
            activeArrowType = .leftArrow
        case .rightArrow:
            activeArrowType = .rightArrow
            startRightHoldTimer()
        case .upArrow, .select:
            onShowControlsForSlider?()
        case .downArrow:
            onShowControlsForEpisodes?()
        default:
            super.pressesBegan(presses, with: event)
        }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        guard let press = presses.first else {
            super.pressesEnded(presses, with: event)
            return
        }

        if press.type == .playPause {
            return
        }

        guard isInterceptingNavigation else {
            super.pressesEnded(presses, with: event)
            return
        }

        if activeArrowType == press.type {
            activeArrowType = nil
            if press.type == .rightArrow {
                finishRightHold(performShortJump: true)
            } else if press.type == .leftArrow {
                onShortLeft?()
            }
            return
        }

        super.pressesEnded(presses, with: event)
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if activeArrowType != nil {
            activeArrowType = nil
            finishRightHold(performShortJump: false)
            return
        }
        super.pressesCancelled(presses, with: event)
    }

    private func startRightHoldTimer() {
        rightHoldTimer?.invalidate()
        rightHoldTimer = Timer.scheduledTimer(withTimeInterval: 0.45, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isSpeedBoosting = true
                self.onLongRightStart?()
            }
        }
    }

    private func finishRightHold(performShortJump: Bool) {
        rightHoldTimer?.invalidate()
        rightHoldTimer = nil
        if isSpeedBoosting {
            isSpeedBoosting = false
            onLongRightEnd?()
        } else if performShortJump {
            onShortRight?()
        }
    }
}

// MARK: - Siri Remote Clickpad Touchpad Scrubbing Gesture (For Focused Progress Bar)

/// 当控制态焦点位于进度条时，捕获 Apple TV Siri Remote 触控板横向滑动手势（支持速度自适应灵敏度）。
struct SiriRemoteScrubPanView: UIViewRepresentable {
    var isEnabled: Bool
    var totalDuration: Double
    var onScrubBegin: () -> Void
    var onScrubDelta: (Double) -> Void
    var onScrubEnd: (Bool) -> Void

    func makeUIView(context: Context) -> ScrubPanHostView {
        let view = ScrubPanHostView()
        sync(view)
        return view
    }

    func updateUIView(_ uiView: ScrubPanHostView, context: Context) {
        sync(uiView)
    }

    private func sync(_ view: ScrubPanHostView) {
        view.isScrubEnabled = isEnabled
        view.totalDuration = totalDuration
        view.onScrubBegin = onScrubBegin
        view.onScrubDelta = onScrubDelta
        view.onScrubEnd = onScrubEnd
    }
}

final class ScrubPanHostView: UIView {
    var isScrubEnabled = false {
        didSet { panRecognizer.isEnabled = isScrubEnabled }
    }
    var totalDuration: Double = 0
    var onScrubBegin: (() -> Void)?
    var onScrubDelta: ((Double) -> Void)?
    var onScrubEnd: ((Bool) -> Void)?

    private var lastTranslationX: CGFloat = 0
    private var isHorizontallyLocked = false

    private lazy var panRecognizer: UIPanGestureRecognizer = {
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirect.rawValue)]
        pan.cancelsTouchesInView = false
        return pan
    }()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isUserInteractionEnabled = true
        addGestureRecognizer(panRecognizer)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
        guard isScrubEnabled, totalDuration > 1 else { return }
        let translation = gesture.translation(in: self)
        let velocity = gesture.velocity(in: self)

        switch gesture.state {
        case .began:
            lastTranslationX = 0
            isHorizontallyLocked = false

        case .changed:
            if !isHorizontallyLocked {
                // 仅横向主导位移才锁定为进度拖拽，保留纵向滑动切焦点给 Focus Engine
                guard abs(translation.x) > 16, abs(translation.x) > abs(translation.y) * 1.4 else {
                    return
                }
                isHorizontallyLocked = true
                lastTranslationX = translation.x
                onScrubBegin?()
                return
            }

            let dx = translation.x - lastTranslationX
            lastTranslationX = translation.x
            guard abs(dx) > 0.5 else { return }

            // 速度自适应映射：慢滑精细（约 0.06s/pt），快滑按片长动态加速
            let speedBoost = min(max(abs(Double(velocity.x)) / 650.0, 0.45), 4.0)
            let baseScale = max(0.08, min(totalDuration / 1400.0, 1.2))
            let deltaSeconds = Double(dx) * baseScale * speedBoost
            onScrubDelta?(deltaSeconds)

        case .ended:
            if isHorizontallyLocked {
                isHorizontallyLocked = false
                onScrubEnd?(true)
            }

        case .cancelled, .failed:
            if isHorizontallyLocked {
                isHorizontallyLocked = false
                onScrubEnd?(false)
            }

        default:
            break
        }
    }
}
