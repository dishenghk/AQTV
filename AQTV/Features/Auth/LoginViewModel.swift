import Foundation
import SwiftUI
import UIKit

@MainActor
final class LoginViewModel: ObservableObject {
    enum Status: Equatable {
        case loading
        case ready
        case polling
        case authorizing
        case expired
        case error(String)
    }

    @Published var qrImage: UIImage?
    @Published var status: Status = .loading
    @Published var statusText: String = "正在获取二维码…"

    private let apiClient: QuarkAPIClient
    private var queryToken: String = ""
    private var pollTask: Task<Void, Never>?

    init(apiClient: QuarkAPIClient) {
        self.apiClient = apiClient
    }

    deinit {
        pollTask?.cancel()
    }

    func loadQRCode(onSuccess: @escaping @MainActor () async -> Void) {
        pollTask?.cancel()
        status = .loading
        statusText = "正在获取二维码…"
        qrImage = nil

        pollTask = Task {
            do {
                let resp = try await apiClient.requestLoginQRCode()
                guard !Task.isCancelled else { return }

                let cleanedB64 = resp.qrData
                    .replacingOccurrences(of: "data:image/jpeg;base64,", with: "")
                    .replacingOccurrences(of: "data:image/png;base64,", with: "")
                    .replacingOccurrences(of: "\n", with: "")
                    .replacingOccurrences(of: "\r", with: "")

                guard let imgData = Data(base64Encoded: cleanedB64),
                      let uiImage = UIImage(data: imgData) else {
                    status = .error("二维码图像解码失败，请重试")
                    statusText = "二维码图像解码失败"
                    return
                }

                self.qrImage = uiImage
                self.queryToken = resp.queryToken
                self.status = .ready
                self.statusText = "等待扫码"

                await startPolling(onSuccess: onSuccess)
            } catch {
                guard !Task.isCancelled else { return }
                status = .error(error.localizedDescription)
                statusText = error.localizedDescription
            }
        }
    }

    func cancelPolling() {
        pollTask?.cancel()
    }

    private func startPolling(onSuccess: @escaping @MainActor () async -> Void) async {
        status = .polling
        let maxAttempts = 120 // ~5 分钟

        for _ in 0..<maxAttempts {
            if Task.isCancelled { return }
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            if Task.isCancelled { return }

            do {
                if let code = try await apiClient.pollLoginCode(queryToken: queryToken) {
                    guard !Task.isCancelled else { return }
                    status = .authorizing
                    statusText = "已确认，正在登录…"
                    do {
                        try await apiClient.exchangeToken(codeOrRefreshToken: code, isRefresh: false)
                        guard !Task.isCancelled else { return }
                        await onSuccess()
                    } catch {
                        guard !Task.isCancelled else { return }
                        qrImage = nil
                        status = .error(error.localizedDescription)
                        statusText = "登录失败，请刷新二维码后重试"
                    }
                    return
                }
            } catch QuarkAPIError.qrCodeExpired {
                guard !Task.isCancelled else { return }
                status = .expired
                statusText = "二维码已过期，请点击刷新"
                return
            } catch {
                // 单次轮询网络抖动不中断，继续下一次轮询
                continue
            }
        }

        guard !Task.isCancelled else { return }
        status = .expired
        statusText = "二维码已超时，请点击刷新"
    }
}
