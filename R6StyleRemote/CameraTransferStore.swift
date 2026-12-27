import SwiftUI
import Photos

enum CameraTransferFormat: String, CaseIterable, Identifiable {
    case jpeg = "JPEG / HEIF", raw = "RAW", all = "JPEG / HEIF + RAW"
    var id: String { rawValue }
    func accepts(_ photo: CameraPhoto) -> Bool {
        !photo.isVideo && (self == .all || (self == .raw ? photo.isRAW : !photo.isRAW))
    }
}

enum CameraTransferDestination: String, Codable, CaseIterable, Identifiable {
    case app = "App 本地素材", photos = "App 与系统照片"
    var id: String { rawValue }
}

struct CameraTransfer: Identifiable, Codable {
    enum State: String, Codable {
        case waiting, downloading, saving, paused, completed, failed, cancelled
        var title: String {
            switch self {
            case .waiting: return "等待传输"
            case .downloading: return "正在下载原片"
            case .saving: return "正在保存"
            case .paused: return "已暂停"
            case .completed: return "已保存"
            case .failed: return "传输失败"
            case .cancelled: return "已取消"
            }
        }
    }

    let id: UUID
    let deviceID: String
    let remoteURL: URL
    let destination: CameraTransferDestination
    var maximumBytes: Int64
    var state: State = .waiting
    var localURL: URL?
    var bytes: Int64?
    var error: String?
    var isAutomatic: Bool?
    var remoteIdentity: String?
    var editSettings: PhotoEditSettings?
    var processedURL: URL?
    var processingError: String?
    var processingCancelled: Bool?
    var photosSaved: Bool?
    var photo: CameraPhoto { CameraPhoto(url: remoteURL, resourceID: remoteIdentity) }
}

@MainActor
final class CameraTransferStore: ObservableObject {
    @Published private(set) var isEnabled = false
    @Published private(set) var status = "开启后，仅接收后续拍摄的新照片。"
    @Published private(set) var items: [CameraTransfer] = []
    @Published private(set) var progress: [UUID: CameraTransferProgress] = [:]
    @Published private(set) var isPaused = false
    @Published private(set) var isConnected = false
    @Published private(set) var latestSyncedPhoto: CameraPhoto?
    @Published private(set) var isReceivingPhoto = false
    @Published private(set) var completionNotice: String?
    @Published private(set) var recoveryCandidates: [CameraPhoto] = []
    @Published var format: CameraTransferFormat = .jpeg {
        didSet {
            if oldValue != format, isEnabled, let deviceID {
                seenByDevice[deviceID] = nil; resourcesByDevice[deviceID] = nil; restart()
            }
        }
    }
    @Published var destination: CameraTransferDestination = .app
    @Published var maximumMegabytes = 100
    @Published var automaticLUTID = "关闭"
    @Published var automaticIntensity = 1.0
    @Published private(set) var processingIDs: Set<UUID> = []
    @Published private(set) var cancellingProcessing: Set<UUID> = []
    private var processingTasks: [UUID: Task<Void, Never>] = [:]
    let processingLUTs = CameraLUTStore(namespace: "automatic")
    private let processor = PhotoProcessor()

    private var client: CameraClient?
    private var deviceID: String?
    private var seenByDevice: [String: Set<String>] = [:]
    private var resourcesByDevice: [String: [URL: CameraPhoto]] = [:]
    private var identityCursor: [String: Int] = [:]
    private var needsScopeReview: Set<String> = []
    private var recoveryByDevice: [String: [CameraPhoto]] = [:]
    private var operation: Task<Void, Never>?
    private var requestID = UUID()
    private var isCameraBusy = false
    private let folder: URL
    private let manifest: URL

    var localPhotos: [CameraPhoto] {
        items.reversed().compactMap { item in
            guard let url = item.localURL, FileManager.default.fileExists(atPath: url.path) else { return nil }
            return CameraPhoto(url: url)
        }
    }

    init() {
        folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("CameraTransfers", isDirectory: true)
        manifest = folder.appendingPathComponent("transfers.json")
        isPaused = UserDefaults.standard.bool(forKey: "camera.transfersPaused")
        if let data = try? Data(contentsOf: manifest),
           let saved = try? JSONDecoder().decode([CameraTransfer].self, from: data) {
            items = saved.map { item in
                var item = item
                if item.state == .downloading || item.state == .saving { item.state = .waiting }
                return item
            }
        }
    }

    var connectedDeviceIdentifier: String? { deviceID }

    func localOriginal(for source: CameraPhoto) async throws -> URL? {
        if source.url.isFileURL { return FileManager.default.fileExists(atPath: source.url.path) ? source.url : nil }
        guard let deviceID, let client, isConnected else { return nil }
        let identified = try await client.identifyPhoto(source)
        try Task.checkCancellation()
        guard self.deviceID == deviceID, self.client === client else { throw CameraError.message("连接设备已变化，请重新查看素材。") }
        guard let identity = identified.resourceID else { return nil }
        if let expected = source.resourceID, expected != identity { throw CameraError.message("相机上的同路径资源已变化，请刷新相册后重新选择。") }
        return items.reversed().first {
            $0.deviceID == deviceID && $0.remoteURL == source.url && $0.remoteIdentity == identity && hasLocalFile($0)
        }?.localURL
    }

    func attach(client: CameraClient, deviceID: String) {
        if isEnabled, seenByDevice[deviceID] != nil { needsScopeReview.insert(deviceID) }
        self.client = client
        self.deviceID = deviceID
        recoveryCandidates = recoveryByDevice[deviceID] ?? []
        isConnected = true
        isCameraBusy = false
        restart()
    }

    func detach(keepEnabled: Bool) {
        for task in processingTasks.values { task.cancel() }
        client = nil
        deviceID = nil
        isConnected = false
        isCameraBusy = false
        if !keepEnabled { isEnabled = false; seenByDevice.removeAll(); resourcesByDevice.removeAll(); recoveryByDevice.removeAll(); recoveryCandidates = []; needsScopeReview.removeAll() }
        restart()
    }

    func pauseForCamera() async {
        if isCameraBusy { if let operation { await operation.value }; return }
        isCameraBusy = true
        restart()
        if let operation { await operation.value }
    }

    func resumeAfterCamera() {
        guard isCameraBusy else { return }
        isCameraBusy = false
        restart()
    }

    func setEnabled(_ enabled: Bool) {
        guard enabled != isEnabled else { return }
        isEnabled = enabled
        if !enabled { seenByDevice.removeAll(); resourcesByDevice.removeAll(); recoveryByDevice.removeAll(); recoveryCandidates = []; needsScopeReview.removeAll() }
        startIfNeeded()
    }

    @discardableResult
    func enqueue(_ photos: [CameraPhoto], forceCopy: Bool = false) -> String {
        guard let deviceID, let camera = client else { return "请先连接相机后再添加下载任务。" }
        Task {
            var added = 0, existing = 0
            var uncertain = false
            do {
                for source in Set(photos).sorted(by: { $0.id < $1.id }) where !source.url.isFileURL {
                    let photo = (try? await camera.identifyPhoto(source)) ?? source
                    guard self.deviceID == deviceID, self.client === camera else { return }
                    if !forceCopy, let index = items.firstIndex(where: { $0.deviceID == deviceID && $0.remoteURL == photo.url && $0.remoteIdentity == photo.resourceID && (photo.resourceID != nil || [.waiting, .downloading, .saving, .paused].contains($0.state)) }) {
                        if [.failed, .cancelled].contains(items[index].state) || (items[index].state == .completed && !hasLocalFile(items[index])) { prepareRetry(at: index); added += 1 }
                        else { existing += 1 }
                    } else {
                        items.append(CameraTransfer(id: UUID(), deviceID: deviceID, remoteURL: photo.url, destination: destination,
                                                    maximumBytes: Int64(maximumMegabytes) * 1_000_000, remoteIdentity: photo.resourceID))
                        added += 1
                    }
                    if photo.resourceID == nil { uncertain = true }
                }
                persist(); startIfNeeded()
                status = "已添加 \(added) 项，跳过 \(existing) 项已有任务。" + (uncertain ? "部分资源无法可靠去重，按独立副本保存。" : "")
            }
        }
        return "正在核对资源身份并加入传输队列，请在任务页查看实际结果。"
    }

    func retry(_ item: CameraTransfer) {
        guard let index = items.firstIndex(where: { $0.id == item.id }),
              [.failed, .cancelled].contains(items[index].state)
                || (items[index].state == .completed && !hasLocalFile(items[index])) else { return }
        prepareRetry(at: index)
        persist()
        startIfNeeded()
    }

    private func prepareRetry(at index: Int) {
        items[index].state = .waiting
        items[index].maximumBytes = Int64(maximumMegabytes) * 1_000_000
        items[index].error = nil
        progress[items[index].id] = nil
        if !hasLocalFile(items[index]) {
            items[index].localURL = nil
            items[index].bytes = nil
        }
    }

    func retryFailed() {
        for index in items.indices where items[index].state == .failed { prepareRetry(at: index) }
        persist()
        startIfNeeded()
    }

    func pause(_ item: CameraTransfer) {
        guard let index = items.firstIndex(where: { $0.id == item.id }),
              [.waiting, .downloading].contains(items[index].state) else { return }
        let wasDownloading = items[index].state == .downloading
        items[index].state = .paused
        persist()
        if wasDownloading { restart() }
    }

    func resume(_ item: CameraTransfer) {
        guard let index = items.firstIndex(where: { $0.id == item.id }), items[index].state == .paused else { return }
        prepareRetry(at: index)
        persist()
        startIfNeeded()
    }

    func setPaused(_ paused: Bool) {
        guard paused != isPaused else { return }
        isPaused = paused
        UserDefaults.standard.set(paused, forKey: "camera.transfersPaused")
        restart()
    }

    func resumeAll() {
        guard isPaused || items.contains(where: { $0.state == .paused }) else { return }
        isPaused = false
        UserDefaults.standard.set(false, forKey: "camera.transfersPaused")
        for index in items.indices where items[index].state == .paused { prepareRetry(at: index) }
        persist()
        restart()
    }

    func cancel(_ item: CameraTransfer) {
        guard let index = items.firstIndex(where: { $0.id == item.id }),
              [.waiting, .downloading, .paused].contains(items[index].state) else { return }
        let wasDownloading = items[index].state == .downloading
        items[index].state = .cancelled
        items[index].error = nil
        progress[item.id] = nil
        persist()
        if wasDownloading { restart() }
    }

    func cancelPending() {
        for id in processingIDs.union(Set(processingTasks.keys)) { cancelProcessing(id) }
        let wasDownloading = items.contains { $0.state == .downloading }
        for index in items.indices where [.waiting, .downloading, .paused].contains(items[index].state) {
            items[index].state = .cancelled
            items[index].error = nil
            progress[items[index].id] = nil
        }
        persist()
        if wasDownloading { restart() }
    }

    func hasLocalFile(_ item: CameraTransfer) -> Bool {
        item.localURL.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
    }

    private var automaticSettings: PhotoEditSettings? {
        guard automaticLUTID != "关闭" else { return nil }
        let lut = processingLUTs.luts.first { $0.id == automaticLUTID }
        return PhotoEditSettings(lutID: automaticLUTID, intensity: automaticIntensity, lutName: lut?.name,
                                 lutInput: processingLUTs.metadata[automaticLUTID]?.input, pipelineVersion: 1, lutSignature: lut?.signature)
    }

    private func startIfNeeded() {
        if operation == nil { restart() }
    }

    private var idleStatus: String {
        if isPaused { return "传输队列已暂停，继续后将重新下载未完成的原片。" }
        if isCameraBusy { return "正在操作相机，稍后继续传输。" }
        let waiting = items.filter { $0.state == .waiting }
        if client == nil, isEnabled || !waiting.isEmpty { return "等待连接相机，未完成的任务会在连接后继续。" }
        if waiting.contains(where: { $0.deviceID != deviceID && !hasLocalFile($0) }) {
            return "部分任务正在等待连接对应的相机。"
        }
        let saved = items.filter { $0.state == .completed }.count
        if !recoveryCandidates.isEmpty { return "有 \(recoveryCandidates.count) 项重连或目录变更后的候选素材，需本人选择补传范围；后续新拍照片继续按当前设置接收。" }
        return isEnabled ? "等待新照片 · 已保存 \(saved) 张" : "队列空闲 · 已保存 \(saved) 张"
    }

    private func restart() {
        let previous = operation
        previous?.cancel()
        requestID = UUID()
        let ticket = requestID
        for index in items.indices where items[index].state == .downloading {
            items[index].state = .waiting
            progress[items[index].id] = nil
        }
        persist()
        status = idleStatus
        operation = Task { [weak self] in
            if let previous { await previous.value }
            guard let self, !Task.isCancelled, self.requestID == ticket else { return }
            defer { if self.requestID == ticket { self.operation = nil } }
            guard !self.isCameraBusy, !self.isPaused else { return }
            var lastScan = Date.distantPast
            var usesEvents = true
            while !Task.isCancelled, self.requestID == ticket {
                do {
                    if let client = self.client, await client.requestsArePaused() {
                        guard self.requestID == ticket else { return }
                        self.status = CameraRequestSchedulingError.paused.localizedDescription
                        return
                    }
                    if let index = self.items.firstIndex(where: {
                        $0.state == .waiting && (self.hasLocalFile($0)
                            || ($0.deviceID == self.deviceID && self.client != nil))
                    }) {
                        if !self.hasLocalFile(self.items[index]), let client = self.client {
                            try await client.checkTransferAvailability(automatic: self.items[index].isAutomatic == true)
                        }
                        try Task.checkCancellation()
                        guard self.requestID == ticket else { return }
                        if self.items[index].state == .waiting {
                            await self.receive(index: index, client: self.client, ticket: ticket)
                        }
                        try Task.checkCancellation()
                        guard self.requestID == ticket else { return }
                    } else {
                        self.status = self.idleStatus
                    }
                    if self.isEnabled, let client = self.client, let deviceID = self.deviceID {
                        guard await client.allowsBackgroundRequests() else {
                            self.status = "取景或相机退避期间，暂停自动事件与目录查询。"
                            try await Task.sleep(for: .seconds(1))
                            continue
                        }
                        if self.seenByDevice[deviceID] == nil {
                            self.status = "正在确认现有照片，完成后开始接收新拍照片…"
                            _ = try? await client.pollPhotoEvents()
                            let baseline = try await self.scan(client: client, known: nil)
                            try Task.checkCancellation()
                            guard self.requestID == ticket else { return }
                            guard self.isEnabled else { continue }
                            self.seenByDevice[deviceID] = Set(baseline.map(\.id))
                            lastScan = .distantPast
                        }
                        var changes = CameraPhotoChanges()
                        if usesEvents {
                            do { changes = try await client.photoEvents() }
                            catch {
                                try Task.checkCancellation()
                                if error is CameraRequestSchedulingError { throw error }
                                if let failure = error as? CameraError, case .connectionLost = failure { throw error }
                                usesEvents = false
                            }
                        }
                        if self.isEnabled && (changes.changed || Date().timeIntervalSince(lastScan) >= 5 || self.needsScopeReview.contains(deviceID)) {
                            let known = self.seenByDevice[deviceID] ?? []
                            let review = changes.requiresReview || self.needsScopeReview.contains(deviceID)
                            let photos = try await self.scan(client: client, known: known, invalidated: changes.urls, fullIdentity: review || (changes.changed && changes.urls.isEmpty))
                            try Task.checkCancellation()
                            guard self.requestID == ticket else { return }
                            guard self.isEnabled else { continue }
                            let additions = photos.filter { !known.contains($0.id) }
                            if review {
                                let previous = self.recoveryByDevice[deviceID] ?? []
                                var ids = Set(previous.map(\.id))
                                self.recoveryCandidates = previous + additions.filter { ids.insert($0.id).inserted }
                                self.recoveryByDevice[deviceID] = self.recoveryCandidates
                                self.needsScopeReview.remove(deviceID)
                            } else {
                                await self.processingLUTs.reload()
                                try Task.checkCancellation()
                                guard self.requestID == ticket else { return }
                                for photo in additions { self.appendAutomatic(photo, deviceID: deviceID) }
                            }
                            self.seenByDevice[deviceID, default: []].formUnion(photos.map(\.id))
                            self.persist()
                            lastScan = Date()
                        }
                    } else {
                        let canContinue = self.items.contains {
                            $0.state == .waiting && (self.hasLocalFile($0)
                                || ($0.deviceID == self.deviceID && self.client != nil))
                        }
                        if !canContinue { self.status = self.idleStatus; return }
                    }
                    try await Task.sleep(for: .seconds(1))
                } catch {
                    guard !Task.isCancelled, self.requestID == ticket else { return }
                    if let scheduling = error as? CameraRequestSchedulingError {
                        self.status = scheduling.localizedDescription
                        guard case .deferred = scheduling else { return }
                        do { try await Task.sleep(for: .seconds(1)) } catch { return }
                        continue
                    }
                    if error is CameraContentError {
                        self.status = error.localizedDescription
                        return
                    }
                    if error is AutomaticIdentityError {
                        self.isEnabled = false; self.status = error.localizedDescription
                        if let deviceID = self.deviceID { self.seenByDevice[deviceID] = nil; self.resourcesByDevice[deviceID] = nil }
                        return
                    }
                    self.status = "传输暂时暂停：\(error.localizedDescription) 将自动重试。"
                    do { try await Task.sleep(for: .seconds(3)) }
                    catch { return }
                }
            }
        }
    }

    private enum AutomaticIdentityError: LocalizedError {
        case unavailable
        var errorDescription: String? { "相机未返回足够的资源身份信息，即拍即传已关闭；可选择手动下载。" }
    }

    private func scan(client: CameraClient, known: Set<String>?, invalidated: Set<URL> = [], fullIdentity: Bool = false) async throws -> [CameraPhoto] {
        guard let deviceID else { throw CancellationError() }
        let directories = try await client.photoDirectories(background: true)
        var listed: [CameraPhoto] = []
        for directory in directories {
            var next: Int?
            repeat {
                try Task.checkCancellation()
                let page: CameraPhotoPage
                do { page = try await client.photoPage(directory: directory, page: next, background: true) }
                catch let error as CameraContentError where error.status == 404 { break }
                listed += page.photos.filter { format.accepts($0) }
                next = page.nextPage
            } while next != nil
        }
        listed.sort { $0.id < $1.id }
        let cached = known == nil ? [:] : resourcesByDevice[deviceID] ?? [:]
        let offset = listed.isEmpty ? 0 : (identityCursor[deviceID] ?? 0) % listed.count
        let sample = Set((0..<min(32, listed.count)).map { listed[(offset + $0) % listed.count].url })
        var results: [CameraPhoto] = []
        for photo in listed {
            try Task.checkCancellation()
            if !fullIdentity, !invalidated.contains(photo.url), !sample.contains(photo.url), let existing = cached[photo.url] { results.append(existing) }
            else {
                do {
                    let resource = try await client.identifyPhoto(photo, background: true)
                    guard resource.resourceID != nil else { throw AutomaticIdentityError.unavailable }
                    results.append(resource)
                } catch let error as CameraContentError where error.status == 404 { continue }
            }
        }
        try Task.checkCancellation()
        resourcesByDevice[deviceID] = results.reduce(into: [:]) { $0[$1.url] = $1 }
        identityCursor[deviceID] = offset + min(32, listed.count)
        return results
    }

    private func appendAutomatic(_ photo: CameraPhoto, deviceID: String) {
        guard !items.contains(where: { $0.deviceID == deviceID && $0.remoteURL == photo.url && $0.remoteIdentity == photo.resourceID }) else { return }
        items.append(CameraTransfer(id: UUID(), deviceID: deviceID, remoteURL: photo.url, destination: destination,
                                    maximumBytes: Int64(maximumMegabytes) * 1_000_000, isAutomatic: true,
                                    remoteIdentity: photo.resourceID, editSettings: automaticSettings))
    }

    func confirmRecovery(_ identifiers: Set<String>) {
        guard let deviceID, client != nil else { return }
        let candidates = recoveryCandidates.filter { identifiers.contains($0.id) }
        Task {
            await processingLUTs.reload()
            guard self.deviceID == deviceID, client != nil else { return }
            for photo in candidates { appendAutomatic(photo, deviceID: deviceID) }
            recoveryCandidates.removeAll { identifiers.contains($0.id) }; recoveryByDevice[deviceID] = recoveryCandidates
            persist(); startIfNeeded(); status = "已按本人选择加入 \(candidates.count) 项补传，未选择的素材保持待核对。"
        }
    }
    func ignoreRecovery() {
        guard let deviceID else { return }
        recoveryCandidates = []; recoveryByDevice[deviceID] = []
    }

    private func receive(index: Int, client: CameraClient?, ticket: UUID) async {
        let automatic = items[index].isAutomatic == true
        if automatic { isReceivingPhoto = true }
        defer { if automatic { isReceivingPhoto = false } }
        do {
            let item = items[index]
            let file: URL
            if let saved = item.localURL, FileManager.default.fileExists(atPath: saved.path) {
                file = saved
            } else {
                guard let client else { throw CameraError.connectionLost("等待重新连接相机。") }
                if automatic {
                    try await client.stopLiveView()
                    try Task.checkCancellation()
                }
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let free = try folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
                    .volumeAvailableCapacityForImportantUsage ?? 0
                guard free > item.maximumBytes + 20_000_000 else {
                    throw CameraError.message("手机存储空间不足，请释放空间后重试。")
                }
                items[index].state = .downloading
                progress[item.id] = CameraTransferProgress(receivedBytes: 0, expectedBytes: -1)
                status = "正在下载 \(item.photo.filename)…"
                persist()
                let temporary = try await client.downloadOriginal(item.photo, maximumBytes: item.maximumBytes) { [weak self] value in
                    Task { @MainActor in
                        guard let self, self.requestID == ticket, self.items[index].state == .downloading else { return }
                        self.progress[item.id] = value
                    }
                }
                defer { try? FileManager.default.removeItem(at: temporary) }
                try Task.checkCancellation()
                guard requestID == ticket, items[index].state != .cancelled else { return }
                items[index].state = .saving
                let directory = folder.appendingPathComponent(item.id.uuidString, isDirectory: true)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                file = directory.appendingPathComponent(item.photo.filename)
                try FileManager.default.moveItem(at: temporary, to: file)
                items[index].localURL = file
                items[index].bytes = (try FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.int64Value
                persist()
                if automatic { latestSyncedPhoto = CameraPhoto(url: file) }
            }
            try Task.checkCancellation()
            items[index].state = .saving
            status = "正在保存 \(item.photo.filename)…"
            persist()
            try LocalPhotoLibrary.shared.register(file)
            if item.destination == .photos && item.photosSaved != true {
                try await saveToPhotos(file)
                items[index].photosSaved = true
                persist()
            }
            // A Photos transaction already submitted can finish after cancellation.
            items[index].state = .completed
            items[index].error = nil
            progress[item.id] = nil
            persist()
            if items[index].editSettings != nil { await process(items[index].id) }
            if UserDefaults.standard.object(forKey: "notifications.transferComplete") as? Bool ?? true {
                completionNotice = "已保存：" + file.lastPathComponent
            }
        } catch {
            if Task.isCancelled || error is CancellationError || requestID != ticket {
                if ![.cancelled, .paused].contains(items[index].state) { items[index].state = .waiting }
            } else if let scheduling = error as? CameraRequestSchedulingError {
                items[index].state = .waiting
                status = scheduling.localizedDescription
            } else if let connection = error as? CameraError, case .connectionLost = connection {
                items[index].state = .waiting
                status = "连接中断，等待相机恢复后重新下载。"
            } else {
                items[index].state = .failed
                items[index].error = error.localizedDescription
            }
            progress[items[index].id] = nil
            persist()
        }
    }

    func retryProcessing(_ item: CameraTransfer) {
        guard item.state == .completed, !processingIDs.contains(item.id), processingTasks[item.id] == nil else { return }
        processingTasks[item.id] = Task {
            defer { processingTasks[item.id] = nil; cancellingProcessing.remove(item.id) }
            await process(item.id)
        }
    }

    func cancelProcessing(_ id: UUID) {
        guard processingIDs.contains(id) || processingTasks[id] != nil else { return }
        cancellingProcessing.insert(id)
        if let task = processingTasks[id] { task.cancel() }
        else { restart() }
    }

    private func process(_ id: UUID) async {
        guard let index = items.firstIndex(where: { $0.id == id }), let file = items[index].localURL,
              let settings = items[index].editSettings, items[index].processedURL == nil,
              !processingIDs.contains(id) else { return }
        processingIDs.insert(id)
        items[index].processingError = nil; items[index].processingCancelled = false
        defer { processingIDs.remove(id); cancellingProcessing.remove(id) }
        do {
            try Task.checkCancellation()
            await processingLUTs.reload()
            let lut = processingLUTs.luts.first { $0.id == settings.lutID }
            guard settings.lutID == "original" || lut != nil else { throw CameraError.message("本次任务选择的 LUT 不存在，请保留原片并手动重新调色。") }
            let output = try await processor.export(file, lut: lut, settings: settings)
            var committed = false
            defer { if !committed { try? FileManager.default.removeItem(at: output) } }
            try Task.checkCancellation()
            try LocalPhotoLibrary.shared.register(output, original: file, edit: settings)
            committed = true
            items[index].processedURL = output
            items[index].processingError = nil
        } catch {
            let cancelled = Task.isCancelled || error is CancellationError
            items[index].processingCancelled = cancelled
            items[index].processingError = cancelled ? "已取消生成处理副本，可单独重试；原片保留。" : error.localizedDescription
        }
        persist()
    }

    private func saveToPhotos(_ file: URL) async throws {
        let authorization = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard authorization == .authorized || authorization == .limited else {
            throw CameraError.message("原片已保留在本地，请在系统设置中允许添加照片后重试保存。")
        }
        try Task.checkCancellation()
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCreationRequest.forAsset()
            let options = PHAssetResourceCreationOptions()
            options.originalFilename = file.lastPathComponent
            options.shouldMoveFile = false
            request.addResource(with: CameraPhoto(url: file).isVideo ? .video : .photo, fileURL: file, options: options)
        }
    }

    private func persist() {
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try JSONEncoder().encode(items).write(to: manifest, options: .atomic)
        } catch {
            status = "传输记录保存失败：\(error.localizedDescription)"
        }
    }
}
