import SwiftUI
import AVFoundation

@MainActor
final class CameraAlbumStore: ObservableObject {
    @Published private(set) var photos: [CameraPhoto] = []
    @Published private(set) var isLoading = false
    @Published private(set) var hasMore = false
    @Published private(set) var error: String?
    @Published private(set) var generation = UUID()

    private var client: CameraClient?
    private var connectionID: UUID?
    private var hasLoaded = false
    private var isLocal = false
    private var directories: [URL] = []
    private var directoryIndex = 0
    private var nextPage: Int?
    private var photoIDs: Set<String> = []
    private let thumbnails = NSCache<NSString, UIImage>()

    init() {
        thumbnails.totalCostLimit = 24 * 1024 * 1024
        thumbnails.countLimit = 180
    }

    func attach(client: CameraClient?, session: UUID) async {
        guard isLocal || connectionID != session || (!hasLoaded && !isLoading) else { return }
        isLocal = false
        connectionID = session
        self.client = client
        await refresh()
    }

    func attachLocal(_ photos: [CameraPhoto]) {
        if !isLocal {
            generation = UUID()
            thumbnails.removeAllObjects()
        }
        isLocal = true
        client = nil
        self.photos = photos
        isLoading = false
        hasMore = false
        hasLoaded = true
        error = nil
    }

    func refresh() async {
        let ticket = UUID()
        generation = ticket
        photos = []
        photoIDs.removeAll(keepingCapacity: true)
        directories = []
        directoryIndex = 0
        nextPage = nil
        hasMore = false
        hasLoaded = false
        error = nil
        thumbnails.removeAllObjects()
        guard let client else { isLoading = false; return }
        isLoading = true
        defer { if generation == ticket { isLoading = false } }
        do {
            let folders = try await client.photoDirectories()
            try Task.checkCancellation()
            guard generation == ticket else { return }
            directories = folders
            hasMore = !folders.isEmpty
            try await appendNextPage(client: client, ticket: ticket)
            guard generation == ticket else { return }
            hasLoaded = true
        } catch {
            guard generation == ticket, !Task.isCancelled, !(error is CancellationError) else { return }
            self.error = error.localizedDescription
        }
    }

    func loadMore() async {
        guard !isLoading, hasMore, let client else { return }
        let ticket = generation
        isLoading = true
        error = nil
        defer { if generation == ticket { isLoading = false } }
        do {
            try await appendNextPage(client: client, ticket: ticket)
        } catch {
            guard generation == ticket, !Task.isCancelled, !(error is CancellationError) else { return }
            self.error = error.localizedDescription
        }
    }

    private func appendNextPage(client: CameraClient, ticket: UUID) async throws {
        while directoryIndex < directories.count {
            try Task.checkCancellation()
            guard generation == ticket else { throw CancellationError() }
            let page: CameraPhotoPage
            do {
                page = try await client.photoPage(directory: directories[directoryIndex], page: nextPage)
            } catch let error as CameraContentError where [404, 409].contains(error.status) {
                guard generation == ticket else { throw CancellationError() }
                directoryIndex += 1
                nextPage = nil
                hasMore = directoryIndex < directories.count
                continue
            }
            try Task.checkCancellation()
            guard generation == ticket else { throw CancellationError() }
            nextPage = page.nextPage
            if nextPage == nil { directoryIndex += 1 }
            let additions = page.photos.filter { photoIDs.insert($0.id).inserted }
            photos.append(contentsOf: additions)
            hasMore = directoryIndex < directories.count
            if !additions.isEmpty { return }
        }
        hasMore = false
    }

    func cachedThumbnail(for photo: CameraPhoto) -> UIImage? {
        thumbnails.object(forKey: photo.id as NSString)
    }

    func thumbnail(for photo: CameraPhoto) async throws -> UIImage {
        if let image = cachedThumbnail(for: photo) { return image }
        let ticket = generation
        if isLocal {
            let decoded: UIImage?
            if photo.isVideo {
                let generator = AVAssetImageGenerator(asset: AVURLAsset(url: photo.url))
                generator.appliesPreferredTrackTransform = true
                generator.maximumSize = CGSize(width: 480, height: 480)
                if let result = try? await generator.image(at: .zero) { decoded = UIImage(cgImage: result.image) }
                else { decoded = nil }
            } else {
                decoded = await Task.detached(priority: .userInitiated) { CameraPhotoContent.preview(file: photo.url, maxPixelSize: 480) }.value
            }
            try Task.checkCancellation()
            guard ticket == generation else { throw CancellationError() }
            guard let image = decoded else { throw CameraError.message("暂时无法显示这张原片。") }
            thumbnails.setObject(image, forKey: photo.id as NSString,
                                 cost: image.cgImage.map { $0.bytesPerRow * $0.height } ?? 0)
            return image
        }
        guard let client else { throw CancellationError() }
        let data = try await client.photoThumbnail(photo)
        try Task.checkCancellation()
        guard ticket == generation else { throw CancellationError() }
        let decoded = await Task.detached(priority: .userInitiated) {
            CameraPhotoContent.thumbnail(data: data, maxPixelSize: 480)
        }.value
        try Task.checkCancellation()
        guard ticket == generation else { throw CancellationError() }
        guard let image = decoded else { throw CameraError.message("缩略图暂时无法显示。") }
        let cost = image.cgImage.map { $0.bytesPerRow * $0.height } ?? data.count
        thumbnails.setObject(image, forKey: photo.id as NSString, cost: cost)
        return image
    }

    func content(for photo: CameraPhoto) async throws -> CameraPhotoContent {
        if isLocal {
            let content = await Task.detached { CameraPhotoContent.read(file: photo.url, photo: photo) }.value
            try Task.checkCancellation()
            guard content.image != nil else { throw CameraError.message("原片已保存，当前设备暂不支持预览此格式。") }
            return content
        }
        guard let client else { throw CancellationError() }
        let ticket = generation
        let content = try await client.photoContent(photo)
        try Task.checkCancellation()
        guard ticket == generation else { throw CancellationError() }
        return content
    }
}
