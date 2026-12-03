import SwiftUI

struct PhotoViewerView: View {
    @Environment(\.dismiss) private var dismiss
    let apiClient: QuarkAPIClient
    let photos: [QuarkFileItem]

    @State private var currentIndex: Int
    @State private var imageURL: URL?
    @State private var isLoading = true
    @State private var isSlideshowRunning = false
    @State private var slideshowTask: Task<Void, Never>?

    init(session: PhotoGallerySession, apiClient: QuarkAPIClient) {
        self.apiClient = apiClient
        self.photos = session.photos
        let idx = session.photos.firstIndex(where: { $0.fid == session.initialPhoto.fid }) ?? 0
        _currentIndex = State(initialValue: idx)
    }

    private var currentPhoto: QuarkFileItem {
        photos[max(0, min(currentIndex, photos.count - 1))]
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if let imageURL {
                AsyncImage(url: imageURL) { phase in
                    switch phase {
                    case .success(let image):
                        image
                            .resizable()
                            .scaledToFit()
                            .ignoresSafeArea()
                    case .failure:
                        VStack(spacing: 14) {
                            Image(systemName: "photo.badge.exclamationmark")
                                .font(.system(size: 64))
                                .foregroundStyle(.white.opacity(0.6))
                            Text("图片加载失败")
                                .font(.system(size: 26))
                        }
                    default:
                        ProgressView()
                            .scaleEffect(1.5)
                            .tint(TVTheme.accentCyan)
                    }
                }
            } else if isLoading {
                ProgressView("正在加载高清原图...")
                    .font(.system(size: 26))
            }

            // 底部精简信息条
            VStack {
                Spacer()
                HStack {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(currentPhoto.filename)
                            .font(.system(size: 24, weight: .semibold))
                            .lineLimit(1)
                        Text("第 \(currentIndex + 1) / \(photos.count) 张 · 左右键切换 · 播放键幻灯片")
                            .font(.system(size: 19))
                            .foregroundStyle(.white.opacity(0.72))
                    }
                    Spacer()
                    if isSlideshowRunning {
                        Label("幻灯片播放中", systemImage: "play.circle.fill")
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(TVTheme.accentCyan)
                    }
                }
                .padding(.horizontal, 36)
                .padding(.vertical, 20)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .padding(.horizontal, 80)
                .padding(.bottom, 44)
            }
        }
        .focusable()
        .onMoveCommand { direction in
            switch direction {
            case .left: showPrevious()
            case .right: showNext()
            default: break
            }
        }
        .onPlayPauseCommand {
            toggleSlideshow()
        }
        .onExitCommand {
            dismiss()
        }
        .task {
            await loadCurrentPhoto()
        }
        .onDisappear {
            slideshowTask?.cancel()
        }
    }

    private func loadCurrentPhoto() async {
        isLoading = true
        imageURL = nil
        do {
            imageURL = try await apiClient.fetchDownloadURL(fid: currentPhoto.fid)
        } catch {
            if let thumb = currentPhoto.thumbnailURL {
                imageURL = URL(string: thumb)
            }
        }
        isLoading = false
    }

    private func showPrevious() {
        currentIndex = (currentIndex - 1 + photos.count) % photos.count
        Task { await loadCurrentPhoto() }
    }

    private func showNext() {
        currentIndex = (currentIndex + 1) % photos.count
        Task { await loadCurrentPhoto() }
    }

    private func toggleSlideshow() {
        if isSlideshowRunning {
            slideshowTask?.cancel()
            isSlideshowRunning = false
        } else {
            isSlideshowRunning = true
            slideshowTask = Task {
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 4_500_000_000)
                    if !Task.isCancelled {
                        showNext()
                    }
                }
            }
        }
    }
}
