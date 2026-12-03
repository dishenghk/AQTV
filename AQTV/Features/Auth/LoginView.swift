import SwiftUI

struct LoginView: View {
    @EnvironmentObject private var appState: AppState
    @StateObject private var viewModel: LoginViewModel

    @Namespace private var loginFocus

    init(apiClient: QuarkAPIClient) {
        _viewModel = StateObject(wrappedValue: LoginViewModel(apiClient: apiClient))
    }

    var body: some View {
        ZStack {
            TVTheme.appBackground

            // 影院级柔和环境光晕
            RadialGradient(
                colors: [Color(red: 0.16, green: 0.30, blue: 0.56).opacity(0.26), .clear],
                center: UnitPoint(x: 0.72, y: 0.48),
                startRadius: 40,
                endRadius: 680
            )
            .ignoresSafeArea()

            HStack(alignment: .center, spacing: 120) {
                // 左侧：Apple 式极简品牌与客厅观影叙事
                VStack(alignment: .leading, spacing: 30) {
                    HStack(spacing: 16) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 20, style: .continuous)
                                .fill(
                                    LinearGradient(
                                        colors: [Color(red: 0.28, green: 0.62, blue: 1.0), Color(red: 0.14, green: 0.34, blue: 0.88)],
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    )
                                )
                                .frame(width: 72, height: 72)
                                .shadow(color: TVTheme.accentBlue.opacity(0.35), radius: 20, y: 8)
                            Image(systemName: "cloud.fill")
                                .font(.system(size: 34, weight: .semibold))
                                .foregroundStyle(.white)
                        }

                        VStack(alignment: .leading, spacing: 2) {
                            Text("夸克网盘")
                                .font(.system(size: 38, weight: .bold))
                                .foregroundStyle(.white)
                            Text("for Apple TV")
                                .font(.system(size: 20, weight: .medium, design: .rounded))
                                .foregroundStyle(.white.opacity(0.55))
                        }
                    }

                    VStack(alignment: .leading, spacing: 16) {
                        Text("扫码登录")
                            .font(.system(size: 58, weight: .bold))
                        Text("打开手机夸克 App，用「扫一扫」扫描右侧二维码，在手机上确认登录。")
                            .font(.system(size: 28))
                            .foregroundStyle(.white.opacity(0.78))
                            .lineSpacing(6)
                            .frame(maxWidth: 600, alignment: .leading)
                    }

                    HStack(spacing: 22) {
                        Button {
                            if viewModel.status != .loading { loadQRCode() }
                        } label: {
                            Label(viewModel.status == .loading ? "正在获取二维码" : "刷新二维码", systemImage: "arrow.clockwise")
                        }
                        .buttonStyle(TVHeroButtonStyle(isPrimary: true))
                        .prefersDefaultFocus(true, in: loginFocus)

                        Button {
                            viewModel.cancelPolling()
                            Task { await appState.enterDemoMode() }
                        } label: {
                            Label("体验演示影院", systemImage: "play.fill")
                        }
                        .buttonStyle(TVHeroButtonStyle(isPrimary: false))
                    }
                    .disabled(viewModel.status == .authorizing)
                    .focusSection()
                }
                .frame(maxWidth: 740, alignment: .leading)

                // 右侧：悬浮玻璃托盘 + 精致扫码卡片
                VStack(spacing: 24) {
                    VStack(spacing: 26) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 26, style: .continuous)
                                .fill(Color.white)
                                .frame(width: 390, height: 390)

                            if let image = viewModel.qrImage {
                                Image(uiImage: image)
                                    .interpolation(.none)
                                    .resizable()
                                    .scaledToFit()
                                    .frame(width: 334, height: 334)
                                    .opacity(viewModel.status == .expired ? 0.22 : 1.0)
                            } else if case .error = viewModel.status {
                                Image(systemName: "exclamationmark.circle")
                                    .font(.system(size: 54))
                                    .foregroundStyle(.black.opacity(0.75))
                                    .accessibilityHidden(true)
                            } else {
                                ProgressView()
                                    .scaleEffect(1.6)
                                    .tint(.black)
                            }

                            if viewModel.status == .expired {
                                VStack(spacing: 12) {
                                    Image(systemName: "clock.badge.exclamationmark")
                                        .font(.system(size: 50))
                                        .foregroundStyle(.black)
                                    Text("二维码已过期")
                                        .font(.system(size: 24, weight: .bold))
                                        .foregroundStyle(.black)
                                }
                            }
                        }

                        VStack(spacing: 8) {
                            Text(viewModel.statusText)
                                .font(.system(size: 22, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.92))
                                .multilineTextAlignment(.center)
                        }
                        .frame(width: 390)
                    }
                    .padding(34)
                    .background(
                        RoundedRectangle(cornerRadius: 38, style: .continuous)
                            .fill(Color.white.opacity(0.06))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 38, style: .continuous)
                            .strokeBorder(TVTheme.glassBorder, lineWidth: 1)
                    )
                    .shadow(color: .black.opacity(0.45), radius: 40, y: 20)
                }
            }
            .padding(.horizontal, 96)
        }
        .focusScope(loginFocus)
        .onAppear(perform: loadQRCode)
        .onDisappear {
            viewModel.cancelPolling()
        }
    }

    private func loadQRCode() {
        viewModel.loadQRCode { await appState.completeLogin() }
    }
}
