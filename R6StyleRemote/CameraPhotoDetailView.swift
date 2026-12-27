import SwiftUI
import UIKit

struct CameraPhotoDetailView: View {
    @ObserveInjection var inject

    @State var photo: CameraPhoto
    @ObservedObject var album: CameraAlbumStore
    @ObservedObject var transfers: CameraTransferStore
    var browsingPhotos: [CameraPhoto]? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var image: UIImage?
    @State private var metadata: CameraPhotoMetadata?
    @State private var isLoading = false
    @State private var error: String?
    @State private var showingInformation = false
    @State private var requestID = UUID()
    @State private var retryID = UUID()
    @State private var transferMessage: String?
    @State private var showingTransfers = false
    @State private var showingDarkroom = false
    @State private var resumeSavedEdit = false
    @ObservedObject private var library = LocalPhotoLibrary.shared
    @State private var showingOrganization = false

    private var localRecord: LocalPhotoRecord? { library.records.first { $0.url == photo.url } }
    private var editingSource: URL { resumeSavedEdit ? localRecord?.originalURL ?? photo.url : photo.url }
    private var canResume: Bool { localRecord?.edit != nil && localRecord?.originalURL.map { FileManager.default.fileExists(atPath: $0.path) } == true }
    private var orderedPhotos: [CameraPhoto] { (browsingPhotos ?? album.photos).filter { !$0.isVideo } }
    private var index: Int { orderedPhotos.firstIndex(of: photo) ?? 0 }

    var body: some View {
        VStack(spacing: 0) {
            header
            ZStack {
                if let image { ZoomableCameraPhoto(image: image) }
                if isLoading {
                    VStack(spacing: 10) {
                        ProgressView().tint(.white)
                        Text("正在读取大图与拍摄信息…").font(.caption)
                    }
                    .padding(18)
                    .background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 16))
                }
                if let error {
                    VStack(spacing: 16) {
                        Label(error, systemImage: "exclamationmark.circle")
                            .font(.subheadline)
                            .multilineTextAlignment(.center)
                        Button("重新读取") { retryID = UUID() }
                            .buttonStyle(.bordered)
                    }
                    .padding(24)
                    .background(.black.opacity(0.8), in: RoundedRectangle(cornerRadius: 16))
                    .padding(20)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            footer
        }
        .foregroundStyle(.white)
        .background(Color.black.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .task(id: "\(photo.id):\(retryID)") { await loadPhoto() }
        .onChange(of: album.generation) { _, _ in dismiss() }
        .alert("传输任务", isPresented: Binding(get: { transferMessage != nil }, set: {
            if !$0 { transferMessage = nil }
        })) {
            Button("查看任务") { showingTransfers = true }
            Button("好", role: .cancel) {}
        } message: {
            Text(transferMessage ?? "")
        }
        .sheet(isPresented: $showingTransfers) {
            NavigationStack {
                CameraTransferView(transfers: transfers)
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Button("完成") { showingTransfers = false }
                        }
                    }
            }
        }
        .sheet(isPresented: $showingDarkroom) {
            NavigationStack { PhotoDarkroomView(initialURL: editingSource, filmMode: CameraPhoto(url: editingSource).isRAW || (resumeSavedEdit && localRecord?.edit != nil), initialEdit: resumeSavedEdit ? localRecord?.edit : nil)
                .toolbar { ToolbarItem(placement: .topBarLeading) { Button("完成") { showingDarkroom = false } } } }
        }
        .sheet(isPresented: $showingOrganization) {
            NavigationStack { LocalPhotoInfoEditor(url: photo.url)
                .toolbar { ToolbarItem(placement: .topBarLeading) { Button("完成") { showingOrganization = false } } } }
        }
        .sheet(isPresented: $showingInformation) {
            informationSheet
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .enableInjection()
    }

    private var header: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                Text(photo.filename).font(.headline).lineLimit(1)
                Text("\(photo.folder) · \(index + 1) / \(orderedPhotos.count)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.6))
            }
            Spacer(minLength: 0)
            if !photo.url.isFileURL {
                Button { transferMessage = transfers.enqueue([photo]) } label: {
                    Image(systemName: "arrow.down.circle").font(.title3).frame(width: 44, height: 44)
                }
                .disabled(!transfers.isConnected)
                .accessibilityLabel("下载原片")
            }
            if photo.url.isFileURL {
                Menu {
                    Button("以当前文件新建调色") { resumeSavedEdit = false; showingDarkroom = true }
                    if localRecord?.edit != nil {
                        Button("从关联原片继续已保存编辑") { resumeSavedEdit = true; showingDarkroom = true }.disabled(!canResume)
                        if !canResume { Text("关联原片当前不可用，恢复后可继续原参数编辑。") }
                    }
                    Button("收藏、作品集与备注") { showingOrganization = true }
                    ShareLink(item: photo.url) { Label(localRecord?.edit != nil ? "导出当前处理副本" : localRecord?.originalURL != nil ? "导出当前派生副本" : "导出原文件", systemImage: "square.and.arrow.up") }
                    if let original = localRecord?.originalURL, FileManager.default.fileExists(atPath: original.path) {
                        ShareLink(item: original) { Label("导出关联原片", systemImage: "square.and.arrow.up") }
                    }
                } label: { Image(systemName: "ellipsis.circle").frame(width: 44, height: 44) }
            }
            Button { showingInformation = true } label: {
                Image(systemName: "info.circle").font(.title3).frame(width: 44, height: 44)
            }
            .accessibilityLabel("查看拍摄信息")
            Button { dismiss() } label: {
                Image(systemName: "xmark").font(.title3).frame(width: 44, height: 44)
            }
            .accessibilityLabel("关闭照片")
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private var footer: some View {
        VStack(spacing: 8) {
            if let summary = metadata?.summary, !summary.isEmpty {
                Text(summary)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.8))
                    .multilineTextAlignment(.center)
            }
            HStack {
                Button { selectPhoto(at: index - 1) } label: {
                    Label("上一张", systemImage: "chevron.left").frame(minHeight: 44)
                }
                .disabled(index == 0)
                Spacer()
                Button { showingInformation = true } label: {
                    Text("拍摄信息").fontWeight(.medium).frame(minHeight: 44)
                }
                Spacer()
                Button { selectPhoto(at: index + 1) } label: {
                    HStack { Text("下一张"); Image(systemName: "chevron.right") }.frame(minHeight: 44)
                }
                .disabled(index >= orderedPhotos.count - 1)
            }
            .font(.subheadline)
            Text("双击或双指缩放查看细节")
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.45))
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 20)
        .padding(.top, 12)
        .padding(.bottom, 12)
    }

    private var informationSheet: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(photo.filename).font(.title3.weight(.semibold)).textSelection(.enabled)
                    Label("拍摄参数来源：原文件读取", systemImage: "doc.text").font(.caption).foregroundStyle(.secondary)
                    Text("RAW 预览可能来自文件的嵌入图；预览不代表已完成 RAW 冲洗。个人笔记、课程和配方关联单独保存为 App 记录。")
                        .font(.caption).foregroundStyle(.secondary)
                    if let metadata {
                        ForEach(metadata.sections) { section in
                            AppCard {
                                VStack(alignment: .leading, spacing: 14) {
                                    Text(section.title).font(.headline)
                                    ForEach(section.fields) { field in
                                        HStack(alignment: .top, spacing: 16) {
                                            Text(field.title).foregroundStyle(.secondary)
                                            Spacer(minLength: 0)
                                            Text(field.value)
                                                .multilineTextAlignment(.trailing)
                                                .monospacedDigit()
                                                .textSelection(.enabled)
                                        }
                                        .font(.subheadline)
                                    }
                                }
                            }
                        }
                        if !metadata.hasShootingParameters {
                            Text("暂未读取到这张照片的拍摄参数。")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    } else if isLoading {
                        HStack(spacing: 12) { ProgressView(); Text("正在读取拍摄信息…") }
                            .font(.subheadline).foregroundStyle(.secondary)
                    } else {
                        Text(error ?? "这张照片没有可读取的拍摄信息。")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                .padding(16)
                .frame(maxWidth: 680)
                .frame(maxWidth: .infinity, alignment: .center)
            }
            .background(AppStyle.canvas)
            .navigationTitle("照片信息")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { showingInformation = false }
                }
            }
        }
    }

    private func selectPhoto(at index: Int) {
        guard orderedPhotos.indices.contains(index) else { return }
        requestID = UUID()
        image = nil
        metadata = nil
        error = nil
        photo = orderedPhotos[index]
    }

    @MainActor private func loadPhoto() async {
        let ticket = UUID()
        requestID = ticket
        let requestedPhoto = photo
        isLoading = true
        image = album.cachedThumbnail(for: requestedPhoto)
        metadata = nil
        error = nil
        defer { if requestID == ticket { isLoading = false } }
        do {
            let content = try await album.content(for: requestedPhoto)
            try Task.checkCancellation()
            guard requestID == ticket else { return }
            image = content.image
            metadata = content.metadata
        } catch {
            guard requestID == ticket, !Task.isCancelled, !(error is CancellationError) else { return }
            self.error = error.localizedDescription
        }
    }
}

private struct ZoomableCameraPhoto: UIViewRepresentable {
    let image: UIImage

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> CameraPhotoScrollView {
        let scroll = CameraPhotoScrollView()
        scroll.minimumZoomScale = 1
        scroll.maximumZoomScale = 5
        scroll.showsHorizontalScrollIndicator = false
        scroll.showsVerticalScrollIndicator = false
        scroll.backgroundColor = .black
        scroll.delegate = context.coordinator
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.imageView.contentMode = .scaleAspectFit
        scroll.imageView.isAccessibilityElement = true
        scroll.imageView.accessibilityLabel = "照片大图"
        scroll.addSubview(scroll.imageView)
        let doubleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.doubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        scroll.addGestureRecognizer(doubleTap)
        return scroll
    }

    func updateUIView(_ scroll: CameraPhotoScrollView, context: Context) {
        if scroll.imageView.image !== image {
            scroll.setZoomScale(1, animated: false)
            scroll.imageView.image = image
            scroll.imageView.frame = scroll.bounds
            scroll.contentSize = scroll.bounds.size
        }
    }

    final class Coordinator: NSObject, UIScrollViewDelegate {
        func viewForZooming(in scrollView: UIScrollView) -> UIView? {
            (scrollView as? CameraPhotoScrollView)?.imageView
        }

        func scrollViewDidZoom(_ scrollView: UIScrollView) {
            guard let scroll = scrollView as? CameraPhotoScrollView else { return }
            scroll.imageView.center = CGPoint(x: max(scroll.contentSize.width, scroll.bounds.width) / 2,
                                              y: max(scroll.contentSize.height, scroll.bounds.height) / 2)
        }

        @objc func doubleTap(_ gesture: UITapGestureRecognizer) {
            guard let scroll = gesture.view as? CameraPhotoScrollView else { return }
            if scroll.zoomScale > 1 { scroll.setZoomScale(1, animated: true); return }
            let point = gesture.location(in: scroll.imageView)
            let size = CGSize(width: scroll.bounds.width / 3, height: scroll.bounds.height / 3)
            scroll.zoom(to: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2,
                                   width: size.width, height: size.height), animated: true)
        }
    }
}

private final class CameraPhotoScrollView: UIScrollView {
    let imageView = UIImageView()
    private var viewportSize = CGSize.zero

    override func layoutSubviews() {
        super.layoutSubviews()
        if viewportSize != bounds.size {
            viewportSize = bounds.size
            setZoomScale(1, animated: false)
            imageView.frame = CGRect(origin: .zero, size: bounds.size)
            contentSize = bounds.size
        }
    }
}
