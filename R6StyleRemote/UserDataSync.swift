import SwiftUI
import CryptoKit
import UniformTypeIdentifiers

struct UserSyncData: Codable {
    var recipes: [SavedCameraRecipe]
    var versions: [SavedCameraRecipe]
    var favorites: [SavedCameraRecipe]
    var completed: [String]
    var practice: [String]
    var notes: [String: String]
}
struct UserSyncEnvelope: Codable { let revision: Int; let data: UserSyncData }
struct PrivateMediaBackup: Identifiable, Codable {
    let id: String
    let name: String
    let bytes: Int64
    let checksum: String
    let createdAt: Double
}

enum FileIntegrity {
    static func namespace(server: String, userID: String) -> String { SHA256.hash(data: Data((server + "\n" + userID).utf8)).map { String(format: "%02x", $0) }.joined() }
    static func validDigest(_ value: String) -> Bool { value.count == 64 && value.allSatisfy { "0123456789abcdef".contains($0) } }
    static func digest(_ file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hash = SHA256()
        while let data = try handle.read(upToCount: 1_048_576), !data.isEmpty {
            try Task.checkCancellation(); hash.update(data: data)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

struct UserDataSyncView: View {
    @ObserveInjection var inject

    @ObservedObject private var service = CommunityService.shared
    @ObservedObject private var recipes = CameraRecipeLibrary.shared
    @ObservedObject private var learning = PhotographyLibrary.shared
    @ObservedObject private var photos = LocalPhotoLibrary.shared
    @StateObject private var sync = PrivateMediaSyncStore()
    @State private var remote: UserSyncEnvelope?
    @State private var backups: [PrivateMediaBackup] = []
    @State private var hasMore = false
    @State private var selected: Set<UUID> = []
    @State private var busy = false
    @State private var message: String?
    @Environment(\.scenePhase) private var scenePhase
    var body: some View {
        List {
            Section("配方、学习进度与笔记") {
                Text("主动同步到所配置的私有服务。相机连接与本地使用不触发上传。")
                    .font(.caption)
                Button("读取云端设置") { run { scope in
                    let value = try await service.getUserSync()
                    guard service.privateMediaScope == scope else { return }; remote = value
                } }
                if let remote {
                    Text("云端修订 \(remote.revision)：\(remote.data.recipes.count) 套配方，\(remote.data.completed.count) 节已学课程")
                    Button("合并云端到本机") {
                        recipes.mergeSync(recipes: remote.data.recipes, versions: remote.data.versions, favorites: remote.data.favorites)
                        learning.mergeProgress(completed: remote.data.completed, practice: remote.data.practice, notes: remote.data.notes)
                        message = recipes.error.map { "配方合并未保存：" + $0 } ?? "已合并；本地素材保留，参数冲突作为个人副本保留。"
                    }
                    Button("上传当前本机设置") { run { scope in
                        let data = UserSyncData(recipes: recipes.recipes, versions: recipes.versions, favorites: recipes.favorites, completed: Array(learning.completedIDs), practice: Array(learning.practiceIDs), notes: learning.notes)
                        let value = try await service.putUserSync(UserSyncEnvelope(revision: remote.revision, data: data))
                        guard service.privateMediaScope == scope else { return }; self.remote = value
                    } }
                }
            }.disabled(sync.isBusy)
            Section("选择本地素材进行私有备份") {
                Text("完整备份会上传所选文件、关联原片、必要的用户 LUT，以及收藏、作品集、个人笔记、课程、配方和编辑参数。原文件可能含定位与器材信息；这些资料仅归当前账号，不进入公开社区。单文件上限 1 GB。")
                    .font(.caption)
                ForEach(photos.records) { record in
                    Toggle(record.url.lastPathComponent, isOn: Binding(get: { selected.contains(record.id) }, set: { enabled in if enabled { selected.insert(record.id) } else { selected.remove(record.id) } }))
                }
                Button("备份素材、关联资源与整理版本") { sync.upload(photos.records.filter { selected.contains($0.id) }, includeMetadata: true) }.disabled(selected.isEmpty)
                Button("仅备份所选文件") { sync.upload(photos.records.filter { selected.contains($0.id) }, includeMetadata: false) }.disabled(selected.isEmpty)
                Text("整理记录每次更新保留旧版本；恢复时建立本地副本，已有素材与备注保留。仅备份文件可在原片或 LUT 关联缺失时先保存现有文件。")
                    .font(.caption).foregroundStyle(.secondary)
            }.disabled(sync.isBusy)
            Section("我的云端文件与整理历史") {
                Button("刷新我的私有备份") { loadBackups(reset: true) }.disabled(sync.isBusy)
                ForEach(backups) { backup in
                    NavigationLink {
                        PrivateBackupDetailView(backup: backup, sync: sync)
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(backup.name).font(.headline)
                            Text(ByteCountFormatter.string(fromByteCount: backup.bytes, countStyle: .file) + " · " + Date(timeIntervalSince1970: backup.createdAt).formatted()).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                if hasMore { Button("加载更多私有备份") { loadBackups(reset: false) }.disabled(sync.isBusy) }
                if backups.isEmpty { Text("尚未读取到私有备份，可先刷新或主动上传所选文件。").font(.footnote).foregroundStyle(.secondary) }
            }
            if sync.isBusy { Section { ProgressView(); Button("停止本次备份 / 恢复") { sync.cancel() } } }
            if let text = sync.message { Text(text).font(.footnote) }
            if busy { ProgressView() }
            if let message { Text(message).font(.footnote) }
        }.navigationTitle("私有同步与备份")
            .onChange(of: service.privateMediaScope) { _, _ in remote = nil; backups = []; selected.removeAll(); sync.cancel() }
            .onChange(of: sync.completedJob) { _, _ in selected.removeAll(); loadBackups(reset: true) }
            .onChange(of: scenePhase) { _, phase in if phase != .active { sync.cancel() } }
            .disabled(busy || service.user == nil)
            .safeAreaInset(edge: .top) { if service.user == nil { Text("请先在社区账号中登录并配置 HTTPS 服务。").font(.footnote).padding(12) } }
        .enableInjection()
    }
    private func loadBackups(reset: Bool) {
        run { scope in
            let page = try await service.privateBackups(offset: reset ? 0 : backups.count, limit: 30)
            guard service.privateMediaScope == scope else { return }
            if reset { backups = page } else { let ids = Set(backups.map(\.id)); backups += page.filter { !ids.contains($0.id) } }
            hasMore = page.count == 30
        }
    }
    private func run(_ action: @escaping @MainActor (String) async throws -> Void) {
        guard !busy, !sync.isBusy, let scope = service.privateMediaScope else { return }; busy = true
        Task {
            defer { busy = false }
            do { try await action(scope); guard service.privateMediaScope == scope else { return }; message = "操作完成。" }
            catch { if service.privateMediaScope == scope { message = error.localizedDescription } }
        }
    }
}

private struct PrivateBackupDetailView: View {
    @ObserveInjection var inject

    let backup: PrivateMediaBackup
    @ObservedObject var sync: PrivateMediaSyncStore
    @ObservedObject private var service = CommunityService.shared
    @Environment(\.dismiss) private var dismiss
    @State private var latest: PrivateMediaMetadataEnvelope?
    @State private var versions: [PrivateMediaMetadataEnvelope] = []
    @State private var hasMore = false
    @State private var loading = false
    @State private var message: String?
    @State private var deleting = false
    private var media: Bool { PrivateMediaSyncStore.isMediaFile(URL(fileURLWithPath: backup.name)) }
    var body: some View {
        List {
            Section(backup.name) {
                LabeledContent("大小", value: ByteCountFormatter.string(fromByteCount: backup.bytes, countStyle: .file))
                Text("文件 SHA-256：" + backup.checksum).font(.caption2).textSelection(.enabled)
                if media { Button("恢复最新整理版本到本地素材") { sync.restore(backup) }.disabled(sync.isBusy || loading) }
                Button("仅校验并取回文件以便导出") { sync.retrieveResource(backup) }.disabled(sync.isBusy || loading)
                Text("文件按校验值核对。恢复会包括记录中的原片和必要 LUT；同一版本已在本机且内容一致时跳过重复保存，本机已修改的版本保留。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let latest {
                Section("最新整理记录") {
                    if let metadata = latest.data { metadataSummary(metadata); Text("当前修订 V\(latest.revision)").font(.caption) }
                    else { Text("此备份仅含文件，没有整理与编辑记录。").font(.footnote) }
                }
            }
            Section("不可变的整理与编辑历史") {
                ForEach(versions) { version in
                    DisclosureGroup("整理版本 V\(version.revision) · " + (version.createdAt.map { Date(timeIntervalSince1970: $0).formatted() } ?? "时间未记录")) {
                        if let metadata = version.data { metadataSummary(metadata) }
                        if media { Button("恢复此版本为本地素材") { sync.restore(backup, revision: version.revision) }.disabled(sync.isBusy) }
                    }
                }
                if hasMore { Button("加载更多整理版本") { load(reset: false) }.disabled(loading || sync.isBusy) }
                Button("重新读取整理记录") { load(reset: true) }.disabled(loading || sync.isBusy)
            }
            if sync.resourceID == backup.id, let url = sync.resourceURL { Section { ShareLink(item: url) { Label("主动导出已校验资源", systemImage: "square.and.arrow.up") } } }
            if sync.isBusy { ProgressView(); Button("停止本次操作") { sync.cancel() } }
            if let text = sync.message { Text(text).font(.footnote) }
            if loading { ProgressView() }
            if let message { Text(message).font(.footnote).foregroundStyle(.secondary) }
            Section {
                Button("删除这份云端备份", role: .destructive) { deleting = true }.disabled(sync.isBusy || loading)
                Text("删除当前账号的这份云端文件与整理历史，本地文件保留。其他素材历史仍引用的原片或 LUT 暂不能删除。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }.navigationTitle("私有素材与整理版本")
            .task { load(reset: true) }
            .onChange(of: service.privateMediaScope) { _, _ in sync.cancel(); dismiss() }
            .onChange(of: sync.completedJob) { _, _ in if sync.lastDeletedID == backup.id { dismiss() } else { load(reset: true) } }
            .confirmationDialog("删除「" + backup.name + "」的云端文件及全部整理历史？", isPresented: $deleting, titleVisibility: .visible) {
                Button("删除云端文件与整理历史", role: .destructive) { sync.remove(backup) }
                Button("取消", role: .cancel) {}
            }
        .enableInjection()
    }
    @ViewBuilder private func metadataSummary(_ value: PrivateMediaMetadata) -> some View {
        LabeledContent("收藏", value: value.favorite ? "已收藏" : "未收藏")
        if !value.collection.isEmpty { LabeledContent("作品集", value: value.collection) }
        if !value.note.isEmpty { Text("个人笔记：" + value.note) }
        if let course = value.courseTitle ?? value.courseID { LabeledContent("关联课程", value: course) }
        if let source = value.courseSource { LabeledContent("课程服务来源", value: source) }
        if let recipe = value.recipeSnapshot { DisclosureGroup("配方版本：" + recipe.name + " V\(recipe.version)") { RecipePublicPreview(recipe: recipe) } }
        else if let version = value.recipeVersion { LabeledContent("配方版本标识", value: version) }
        if let edit = value.edit { LabeledContent("编辑版本", value: "V\(edit.pipelineVersion ?? 1) · " + (edit.lutName ?? edit.lutID) + " · " + edit.outputFormat) }
        if value.originalID != nil { Text("包含固定整理版本的原片关联").font(.caption) }
        if let resource = value.lutResource { Text("关联 LUT：" + resource.name + "（恢复时核对处理数据）").font(.caption) }
        Text("整理与关联来自 App 记录，不能用来自动证明配方已完整复现。").font(.caption).foregroundStyle(.secondary)
    }
    private func load(reset: Bool) {
        guard !loading, let scope = service.privateMediaScope else { return }; loading = true
        Task {
            defer { loading = false }
            do {
                let current = try await service.mediaMetadata(backup.id)
                let page = try await service.mediaMetadataVersions(backup.id, offset: reset ? 0 : versions.count)
                guard service.privateMediaScope == scope else { return }
                latest = current
                if reset { versions = page } else { let ids = Set(versions.map(\.revision)); versions += page.filter { !ids.contains($0.revision) } }
                hasMore = page.count == 30; message = nil
            } catch { if service.privateMediaScope == scope { message = error.localizedDescription } }
        }
    }
}

struct PrivateLUTResource: Codable, Equatable, Sendable {
    let backupID: String
    let resourceID: String
    let signature: String
    let name: String
    let source: String
    let input: String
}

struct PrivateMediaMetadata: Codable, Equatable, Sendable {
    var schemaVersion = 1
    var favorite = false
    var collection = ""
    var note = ""
    var recipeVersion: String?
    var recipeSnapshot: SavedCameraRecipe?
    var courseID: String?
    var courseTitle: String?
    var courseSource: String?
    var camera: String?
    var lens: String?
    var focalLength: Double?
    var capturedAt: String?
    var importedAt: Double
    var metadataSources: [String: String]?
    var originalID: String?
    var originalRevision: Int?
    var edit: PhotoEditSettings?
    var lutResource: PrivateLUTResource?

    init(record: LocalPhotoRecord) {
        favorite = record.favorite; collection = record.collection; note = record.note
        recipeVersion = record.recipeVersion; recipeSnapshot = record.recipeSnapshot
        courseID = record.courseID; courseTitle = record.courseTitle; courseSource = record.courseSource
        camera = record.camera; lens = record.lens; focalLength = record.focalLength; capturedAt = record.capturedAt
        importedAt = (record.firstImportedAt ?? record.importedAt).timeIntervalSince1970
        metadataSources = record.metadataSources; edit = record.edit
    }
    func apply(to record: inout LocalPhotoRecord, original: URL?, localLUT: CameraLUT?) {
        record.favorite = favorite; record.collection = collection; record.note = note
        record.recipeVersion = recipeVersion; record.recipeSnapshot = recipeSnapshot
        record.courseID = courseID; record.courseTitle = courseTitle; record.courseSource = courseSource
        record.camera = camera; record.lens = lens; record.focalLength = focalLength; record.capturedAt = capturedAt
        record.firstImportedAt = Date(timeIntervalSince1970: importedAt); record.metadataSources = metadataSources
        record.originalURL = original; record.edit = edit
        if let localLUT { record.edit?.lutID = localLUT.id; record.edit?.lutSignature = localLUT.signature }
    }
}
struct PrivateMediaMetadataEnvelope: Codable, Identifiable {
    let revision: Int
    let data: PrivateMediaMetadata?
    let createdAt: Double?
    var id: Int { revision }
}
struct PrivateMediaMetadataUpdate: Encodable {
    let revision: Int
    let data: PrivateMediaMetadata
}

@MainActor
final class PrivateMediaSyncStore: ObservableObject {
    @Published private(set) var isBusy = false
    @Published private(set) var message: String?
    @Published private(set) var completedJob = UUID()
    @Published private(set) var resourceURL: URL?
    @Published private(set) var resourceID: String?
    @Published private(set) var lastDeletedID: String?
    private let service = CommunityService.shared
    private let library = LocalPhotoLibrary.shared
    private let luts = CameraLUTStore(namespace: "private-backup")
    private var operation: Task<Void, Never>?
    private struct Uploaded { let file: PrivateMediaBackup; let revision: Int }
    private var uploaded: [UUID: Uploaded] = [:]
    private var restored: [String: URL] = [:]
    private var restoreWarnings: Set<String> = []

    func upload(_ records: [LocalPhotoRecord], includeMetadata: Bool) {
        run { scope in
            for record in records {
                try self.check(scope)
                if includeMetadata { _ = try await self.uploadRecord(record, scope: scope, visiting: []) }
                else {
                    self.message = "正在备份文件：" + record.url.lastPathComponent
                    _ = try await self.service.uploadPrivateMedia(record.url)
                }
            }
            self.message = includeMetadata ? "所选素材、关联原片、必要 LUT 与整理版本已私有备份。" : "所选文件已私有备份；本次没有上传整理与编辑记录。"
        }
    }
    func restore(_ backup: PrivateMediaBackup, revision: Int? = nil) {
        run { scope in
            let version = try await self.service.mediaMetadata(backup.id, revision: revision); try self.check(scope)
            _ = try await self.restoreRecord(backup, revision: version.revision, scope: scope, visiting: [])
            self.message = (version.data == nil ? "原文件已恢复；云端没有这份文件的整理记录。" : "文件与整理版本已恢复到本地；已有本机记录保留。") + self.restoreWarnings.sorted().joined(separator: " ")
        }
    }
    func retrieveResource(_ backup: PrivateMediaBackup) {
        run { scope in
            self.message = "正在校验并取回资源文件…"
            let url = try await self.service.downloadPrivateMedia(backup)
            try self.check(scope); self.resourceURL = url; self.resourceID = backup.id; self.message = "资源文件已校验，可主动导出。"
        }
    }
    func remove(_ backup: PrivateMediaBackup) {
        run { scope in
            try await self.service.deletePrivateBackup(backup.id); try self.check(scope)
            self.lastDeletedID = backup.id; self.message = "这份云端备份与整理历史已删除，本地文件保留。"
        }
    }
    func cancel() { guard isBusy else { return }; operation?.cancel(); message = "正在停止本次操作，已完成的文件与历史版本保留。" }
    private func check(_ scope: String) throws {
        try Task.checkCancellation()
        guard service.privateMediaScope == scope else { throw CameraError.message("私有服务或账号已变化，本次操作停止。") }
    }
    private func run(_ action: @escaping @MainActor (String) async throws -> Void) {
        guard !isBusy, let scope = service.privateMediaScope else { return }
        isBusy = true; uploaded = [:]; restored = [:]; restoreWarnings = []; resourceURL = nil; resourceID = nil; lastDeletedID = nil
        operation = Task {
            defer { isBusy = false; operation = nil }
            do { try await action(scope); try check(scope); completedJob = UUID() }
            catch { message = error is CancellationError || Task.isCancelled ? "本次操作已停止；已完成的文件和历史版本保留，可主动重新操作。" : error.localizedDescription }
        }
    }
    private func uploadRecord(_ record: LocalPhotoRecord, scope: String, visiting: Set<UUID>) async throws -> Uploaded {
        try check(scope)
        if let completed = uploaded[record.id] { return completed }
        guard !visiting.contains(record.id), visiting.count < 32 else { throw CameraError.message("原片关联存在循环或层级过深，可先单独备份文件。") }
        guard record.url.isFileURL, FileManager.default.fileExists(atPath: record.url.path) else { throw CameraError.message("本地文件已不可用：" + record.url.lastPathComponent) }
        var visiting = visiting; visiting.insert(record.id)
        var metadata = PrivateMediaMetadata(record: record)
        if let original = record.originalURL {
            guard FileManager.default.fileExists(atPath: original.path) else { throw CameraError.message("关联原片不可用；整组备份尚未完成，可选择仅备份现有文件。") }
            let parent: LocalPhotoRecord
            if let indexed = library.records.first(where: { $0.url == original }) { parent = indexed }
            else { parent = try library.register(original) }
            let saved = try await uploadRecord(parent, scope: scope, visiting: visiting)
            metadata.originalID = saved.file.id; metadata.originalRevision = saved.revision
        }
        if let edit = metadata.edit, edit.lutID != "original", edit.intensity > 0 {
            await luts.reload(); try check(scope)
            guard let lut = luts.luts.first(where: { $0.id == edit.lutID }) else { throw CameraError.message("编辑所需 LUT 缺失；整组备份未完成，可先仅备份文件。") }
            if let signature = edit.lutSignature, signature != lut.signature { throw CameraError.message("本机 LUT 与编辑保存的版本不符，未替换备份中的效果。") }
            metadata.edit?.lutSignature = lut.signature; metadata.edit?.lutName = edit.lutName ?? lut.name
            if let file = try await luts.resourceURL(lut.id) {
                message = "正在备份关联 LUT：" + lut.name
                let asset = try await service.uploadPrivateMedia(file); try check(scope)
                metadata.lutResource = .init(backupID: asset.id, resourceID: lut.id, signature: lut.signature, name: lut.name,
                                             source: luts.metadata[lut.id]?.source ?? "用户私有备份", input: edit.lutInput ?? luts.metadata[lut.id]?.input ?? "未记录")
            }
        }
        message = "正在备份素材：" + record.url.lastPathComponent
        let file = try await service.uploadPrivateMedia(record.url); try check(scope)
        let previous = try await service.mediaMetadata(file.id); try check(scope)
        message = "正在保存不可变的整理与编辑版本：" + record.url.lastPathComponent
        let saved = try await service.putMediaMetadata(file.id, value: .init(revision: previous.revision, data: metadata)); try check(scope)
        if var current = library.records.first(where: { $0.id == record.id }) {
            let unchanged = current.hasSamePersonalContent(as: record)
            current.contentChecksum = file.checksum; current.cloudOrigin = scope; current.cloudBackupID = file.id
            current.cloudRevision = unchanged ? saved.revision : nil
            if unchanged { current.edit = saved.data?.edit ?? current.edit }
            guard library.update(current, preservingCloudVersion: true) else { throw CameraError.message(library.error ?? "云端已保存，本机备份关联记录未保存。") }
        }
        let result = Uploaded(file: file, revision: saved.revision); uploaded[record.id] = result; return result
    }
    private func restoreRecord(_ backup: PrivateMediaBackup, revision: Int?, scope: String, visiting: Set<String>) async throws -> URL {
        try check(scope)
        let envelope = try await service.mediaMetadata(backup.id, revision: revision); try check(scope)
        let identity = backup.id + ":" + String(envelope.revision)
        if let file = restored[identity] { return file }
        guard !visiting.contains(identity), visiting.count < 32 else { throw CameraError.message("云端原片关联存在循环或超过当前恢复范围。") }
        if let data = envelope.data, data.schemaVersion != 1 { throw CameraError.message("此素材整理版本暂不受当前 App 支持，可先取回原文件。") }
        if let existing = library.records.first(where: { $0.cloudOrigin == scope && $0.cloudBackupID == backup.id && $0.cloudRevision == envelope.revision && $0.contentChecksum == backup.checksum && FileManager.default.fileExists(atPath: $0.url.path) }) {
            let digest = try await Task.detached { try FileIntegrity.digest(existing.url) }.value
            try check(scope)
            if digest == backup.checksum { restored[identity] = existing.url; return existing.url }
        }
        var visiting = visiting; visiting.insert(identity)
        var original: URL?
        var localLUT: CameraLUT?
        if let metadata = envelope.data {
            if let id = metadata.originalID {
                let parent = try await service.privateBackup(id); try check(scope)
                original = try await restoreRecord(parent, revision: metadata.originalRevision ?? 0, scope: scope, visiting: visiting)
            }
            if let resource = metadata.lutResource {
                let asset = try await service.privateBackup(resource.backupID); try check(scope)
                message = "正在恢复关联 LUT：" + resource.name
                let url = try await service.downloadPrivateMedia(asset); try check(scope)
                localLUT = try await luts.restoreResource(url, reference: resource); try check(scope)
            } else if let edit = metadata.edit, edit.lutID != "original", edit.intensity > 0 {
                await luts.reload(); try check(scope)
                if let signature = edit.lutSignature { localLUT = luts.luts.first { $0.signature == signature } }
                if localLUT == nil { restoreWarnings.insert("部分编辑没有可核对的本机 LUT；成片已保留，继续编辑前需导入原资源并核对。") }
            }
        }
        message = "正在校验素材：" + backup.name
        let downloaded = try await service.downloadPrivateMedia(backup); try check(scope)
        let free = try downloaded.deletingLastPathComponent().resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage ?? 0
        guard free > backup.bytes + 50_000_000 else { throw CameraError.message("空间不足，已校验的文件保留；尚未创建本地素材副本。") }
        guard Self.isMediaFile(downloaded) else { throw CameraError.message("这是资源文件，请使用「校验并取回资源文件」导出；不作为照片加入相册。") }
        let local = try await library.importFileAsync(downloaded)
        try check(scope)
        guard var record = library.records.first(where: { $0.url == local }) else { throw CameraError.message("本地素材索引未建立。") }
        envelope.data?.apply(to: &record, original: original, localLUT: localLUT)
        record.contentChecksum = backup.checksum; record.cloudOrigin = scope; record.cloudBackupID = backup.id; record.cloudRevision = envelope.revision
        guard library.update(record, preservingCloudVersion: true) else { throw CameraError.message(library.error ?? "文件已取回，但整理记录保存失败。") }
        restored[identity] = local; return local
    }
    static func isMediaFile(_ url: URL) -> Bool {
        guard let type = UTType(filenameExtension: url.pathExtension) else { return CameraPhoto.supportedExtensions.contains(url.pathExtension.lowercased()) }
        return type.conforms(to: .image) || type.conforms(to: .movie) || type.conforms(to: .video)
    }
}

extension LocalPhotoRecord {
    func hasSamePersonalContent(as other: LocalPhotoRecord) -> Bool {
        var lhs = self, rhs = other
        lhs.contentChecksum = nil; rhs.contentChecksum = nil
        lhs.cloudOrigin = nil; rhs.cloudOrigin = nil; lhs.cloudBackupID = nil; rhs.cloudBackupID = nil; lhs.cloudRevision = nil; rhs.cloudRevision = nil
        return lhs == rhs
    }
}
