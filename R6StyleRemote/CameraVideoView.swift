import SwiftUI
import AVKit

struct CameraVideoView: View {
    @ObserveInjection var inject

    let photo: CameraPhoto
    @ObservedObject var transfers: CameraTransferStore
    @ObservedObject private var library = LocalPhotoLibrary.shared
    @Environment(\.dismiss) private var dismiss
    @State private var player: AVPlayer?
    @State private var fields: [String: String] = [:]
    @State private var error: String?
    @State private var resolutionMessage: String?
    @State private var resolvedRemoteURL: URL?
    @State private var showingTasks = false
    @State private var proxyURL: URL?
    @State private var exportingProxy = false
    @State private var proxySession: AVAssetExportSession?
    @State private var proxyTask: Task<Void, Never>?
    @State private var proxyProgress: Float = 0
    @State private var proxyCancelled = false
    private var localURL: URL? {
        let candidate = photo.url.isFileURL ? photo.url : resolvedRemoteURL
        return candidate.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
    }
    private var currentRecord: LocalPhotoRecord? { localURL.flatMap { url in library.records.first { $0.url == url } } }
    private var resourceContext: String {
        var key = photo.id + (transfers.connectedDeviceIdentifier ?? "") + String(transfers.isConnected)
        for item in transfers.items where item.remoteURL == photo.url {
            key += "|" + item.id.uuidString + item.state.rawValue
            key += (item.localURL?.absoluteString ?? "") + (item.remoteIdentity ?? "")
        }
        return key
    }
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    if let player { VideoPlayer(player: player).frame(minHeight: 240).aspectRatio(16 / 9, contentMode: .fit) }
                    else { ContentUnavailableView("视频文件", systemImage: "video", description: Text(localURL == nil ? "下载后使用系统解码器播放；已有文件需核对当前相机资源身份。" : error == nil ? "正在准备视频…" : "当前文件无法使用系统解码器播放，可导出文件。")) }
                    Text(photo.filename).font(.headline)
                    ForEach(fields.keys.sorted(), id: \.self) { LabeledContent($0, value: fields[$0] ?? "未知") }
                    if let error { Text(error).font(.footnote).foregroundStyle(.red) }
                    if let resolutionMessage { Text(resolutionMessage).font(.footnote).foregroundStyle(.secondary) }
                    if let localURL {
                        ShareLink(item: localURL) { Label(currentRecord?.originalURL == nil ? "导出原视频" : "导出当前派生视频", systemImage: "square.and.arrow.up") }
                        if let original = currentRecord?.originalURL, FileManager.default.fileExists(atPath: original.path) {
                            ShareLink(item: original) { Label("导出关联原文件", systemImage: "doc") }
                        }
                        NavigationLink("收藏、作品集与个人备注") { LocalPhotoInfoEditor(url: localURL) }
                        Button("生成 720p 浏览代理") { startProxy(localURL) }.disabled(exportingProxy)
                        if exportingProxy {
                            ProgressView(value: Double(proxyProgress)).progressViewStyle(.linear)
                            Button(proxyCancelled ? "正在取消代理生成…" : "取消代理生成") { cancelProxy() }.disabled(proxyCancelled)
                        }
                        if let proxyURL {
                            ShareLink(item: proxyURL) { Label("导出代理副本", systemImage: "video") }
                            Text("代理用于浏览，不替代原文件；色彩与编码由系统导出预设决定。")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    } else {
                        Button("下载原视频") { error = transfers.enqueue([photo]); showingTasks = true }
                            .buttonStyle(AppPrimaryButtonStyle()).disabled(!transfers.isConnected || photo.url.isFileURL)
                    }
                    NavigationLink("传输任务", isActive: $showingTasks) { CameraTransferView(transfers: transfers) }
                    Text("元数据来自当前文件；系统不支持的编码仍可保存和导出。未取得的参数保持未知。")
                        .font(.caption).foregroundStyle(.secondary)
                }.padding(20)
            }.navigationTitle("视频详情")
                .toolbar { ToolbarItem(placement: .topBarLeading) { Button("完成") { dismiss() } } }
        }
        .task(id: resourceContext) {
            guard !photo.url.isFileURL else { return }
            resolvedRemoteURL = nil; resolutionMessage = nil
            do {
                let file = try await transfers.localOriginal(for: photo)
                try Task.checkCancellation()
                resolvedRemoteURL = file
                if file == nil { resolutionMessage = "尚无与当前设备及资源身份匹配的本地原文件；旧下载仍可从本地素材浏览。" }
            } catch { if !Task.isCancelled { resolutionMessage = error.localizedDescription } }
        }
        .task(id: localURL) { await prepareVideo() }
        .task(id: exportingProxy) {
            guard exportingProxy else { return }
            while !Task.isCancelled && exportingProxy {
                if let session = proxySession { proxyProgress = max(0, min(1, session.progress)) }
                do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            }
        }
        .onDisappear { player?.pause(); player?.replaceCurrentItem(with: nil); cancelProxy() }
        .enableInjection()
    }

    @MainActor private func prepareVideo() async {
        player?.pause(); player?.replaceCurrentItem(with: nil); player = nil; fields = [:]; error = nil
        guard let file = localURL else { return }
        var values: [String: String] = [:]
        do {
            let asset = AVURLAsset(url: file)
            let duration = try await asset.load(.duration)
            if duration.seconds.isFinite, duration.seconds >= 0 { values["时长"] = String(format: "%.2f 秒", duration.seconds) }
            if let track = try await asset.loadTracks(withMediaType: .video).first {
                let size = try await track.load(.naturalSize)
                if size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0, size.width < 1_000_000, size.height < 1_000_000 {
                    values["编码分辨率"] = "\(Int(size.width)) × \(Int(size.height))"
                }
                let rate = try await track.load(.nominalFrameRate)
                if rate.isFinite, rate > 0 { values["标称帧率"] = String(format: "%.3g fps", rate) }
                if let format = try await track.load(.formatDescriptions).first {
                    let code = CMFormatDescriptionGetMediaSubType(format)
                    values["编码"] = String(bytes: [UInt8((code >> 24) & 255), UInt8((code >> 16) & 255), UInt8((code >> 8) & 255), UInt8(code & 255)], encoding: .ascii)
                }
            }
            if let audio = try await asset.loadTracks(withMediaType: .audio).first,
               let description = try await audio.load(.formatDescriptions).first,
               let basic = CMAudioFormatDescriptionGetStreamBasicDescription(description) {
                if basic.pointee.mSampleRate.isFinite, basic.pointee.mSampleRate > 0 { values["音频采样率"] = String(format: "%.0f Hz", basic.pointee.mSampleRate) }
                if basic.pointee.mChannelsPerFrame > 0 { values["音频声道"] = String(basic.pointee.mChannelsPerFrame) }
            }
            let playable = try await asset.load(.isPlayable)
            try Task.checkCancellation()
            guard localURL == file else { return }
            fields = values
            guard playable else { throw CameraError.message("系统无法播放此编码，当前文件可导出到其他软件。") }
            player = AVPlayer(playerItem: AVPlayerItem(asset: asset))
        } catch {
            guard !Task.isCancelled, localURL == file else { return }
            fields = values; self.error = error.localizedDescription
        }
    }

    @MainActor private func startProxy(_ original: URL) {
        guard !exportingProxy else { return }
        exportingProxy = true; proxyCancelled = false; proxyProgress = 0
        proxyTask = Task { await createProxy(original) }
    }
    @MainActor private func cancelProxy() {
        guard exportingProxy else { return }
        proxyCancelled = true; proxyTask?.cancel(); proxySession?.cancelExport()
    }
    @MainActor private func createProxy(_ original: URL) async {
        defer { exportingProxy = false; proxySession = nil; proxyTask = nil }
        do {
            try Task.checkCancellation()
            let directory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("VideoProxies", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let free = try directory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage ?? 0
            guard free > 200_000_000 else { throw CameraError.message("剩余空间不足，未开始生成代理。") }
            guard let session = AVAssetExportSession(asset: AVURLAsset(url: original), presetName: AVAssetExportPreset1280x720), session.supportedFileTypes.contains(.mp4) else { throw CameraError.message("系统暂不支持此视频的 MP4 代理导出。") }
            let output = directory.appendingPathComponent(UUID().uuidString + ".mp4")
            var committed = false
            defer { if !committed { try? FileManager.default.removeItem(at: output) } }
            session.outputURL = output; session.outputFileType = .mp4; session.shouldOptimizeForNetworkUse = true
            try Task.checkCancellation()
            proxySession = session
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in session.exportAsynchronously { continuation.resume() } }
            try Task.checkCancellation()
            guard !proxyCancelled, session.status == .completed, (try output.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) > 0 else {
                throw session.error ?? CameraError.message("代理生成未完成，原文件保留。")
            }
            var record = try library.register(output, original: original)
            committed = true
            record.note = "系统 720p 浏览代理；关联的输入文件独立保留。"
            let indexed = library.update(record)
            proxyURL = output; proxyProgress = 1
            error = indexed ? nil : "代理已生成，但备注保存失败：" + (library.error ?? "请在素材详情重试。")
        } catch { self.error = Task.isCancelled || proxyCancelled ? "已取消生成代理，输入文件保留。" : error.localizedDescription }
    }
}

struct LocalPhotoInfoEditor: View {
    @ObserveInjection var inject

    let url: URL
    @ObservedObject private var library = LocalPhotoLibrary.shared
    @ObservedObject private var recipes = CameraRecipeLibrary.shared
    @ObservedObject private var photography = PhotographyLibrary.shared
    @ObservedObject private var creator = CreatorLearningLibrary.shared
    @ObservedObject private var community = CommunityService.shared
    @State private var record: LocalPhotoRecord?
    @State private var recipeMessage: String?
    private var courses: [PhotographyCourse] {
        var seen: Set<String> = []
        return (photography.courses + creator.courses.filter { $0.server == community.serverAddress }.map { $0.course.localCourse }).filter { seen.insert($0.id).inserted }
    }
    private var recipeVersions: [SavedCameraRecipe] {
        var seen: Set<String> = []
        return (recipes.recipes + recipes.versions + recipes.favorites).filter { seen.insert($0.versionID).inserted }
    }
    var body: some View {
        Form {
            if record != nil {
                Toggle("收藏", isOn: Binding(get: { record?.favorite ?? false }, set: { record?.favorite = $0; save() }))
                TextField("作品集名称", text: Binding(get: { record?.collection ?? "" }, set: { record?.collection = $0; save() }))
                TextField("个人备注", text: Binding(get: { record?.note ?? "" }, set: { record?.note = $0; save() }), axis: .vertical)
                Picker("关联课程（手动确认）", selection: Binding(get: { record?.courseID ?? "" }, set: { value in record?.courseID = value.isEmpty ? nil : value; record?.courseTitle = courses.first { $0.id == value }?.title; record?.courseSource = value.hasPrefix("creator:") ? community.serverAddress : nil; save() })) {
                    Text("无").tag("")
                    ForEach(courses) { Text($0.title + ($0.id.hasPrefix("creator:") ? " · 创作者缓存版本" : "")).tag($0.id) }
                    if let identifier = record?.courseID, !courses.contains(where: { $0.id == identifier }) { Text("已关联课程：" + identifier).tag(identifier) }
                }
                Picker("关联配方版本（手动确认）", selection: Binding(get: { record?.recipeVersion ?? "" }, set: { value in record?.recipeVersion = value.isEmpty ? nil : value; record?.recipeSnapshot = recipeVersions.first { $0.versionID == value }; save() })) {
                    Text("无").tag("")
                    ForEach(recipeVersions, id: \.versionID) { Text($0.name + " V\($0.version)").tag($0.versionID) }
                    if let version = record?.recipeVersion, !recipeVersions.contains(where: { $0.versionID == version }) { Text("已关联配方版本：" + version).tag(version) }
                }
                if let record {
                    Text(record.edit != nil ? "处理副本；编辑参数已单独记录" : record.originalURL == nil ? "原片 / 导入素材" : "其他派生副本")
                    if let camera = record.camera { LabeledContent("机型（" + (record.metadataSources?["机型"] ?? "索引来源未记录") + "）", value: camera) }
                    if let lens = record.lens { LabeledContent("镜头（" + (record.metadataSources?["镜头"] ?? "索引来源未记录") + "）", value: lens) }
                    if let focal = record.focalLength { LabeledContent("焦距（" + (record.metadataSources?["焦距"] ?? "索引来源未记录") + "）", value: String(format: "%.1f mm", focal)) }
                    if let captured = record.capturedAt { LabeledContent("拍摄日期（" + (record.metadataSources?["拍摄日期"] ?? "索引来源未记录") + "）", value: captured) }
                    if let snapshot = record.recipeSnapshot {
                        DisclosureGroup("已固定的配方参数：" + snapshot.name + " V\(snapshot.version)") {
                            RecipePublicPreview(recipe: snapshot)
                            Button("将这份参数保存为我的独立配方") { recipes.copy(snapshot); recipeMessage = recipes.error ?? "已保存个人副本，素材仍保留原配方版本。" }
                        }
                    }
                    if let source = record.courseSource { LabeledContent("课程来源服务", value: source) }
                    if let original = record.originalURL { LabeledContent("关联原片", value: original.lastPathComponent) }
                    if let edit = record.edit {
                        LabeledContent("LUT", value: edit.lutName ?? edit.lutID)
                        LabeledContent("LUT 输入", value: edit.lutInput ?? "未记录")
                        LabeledContent("处理版本", value: "V\(edit.pipelineVersion ?? 1)")
                        if let signature = edit.lutSignature { Text("LUT 资源校验：" + signature).font(.caption2).textSelection(.enabled) }
                        LabeledContent("LUT 强度", value: "\(Int(edit.intensity * 100))%")
                        LabeledContent("曝光", value: String(format: "%+.1f EV", edit.exposure))
                        LabeledContent("胶片 / 相纸", value: edit.film + " / " + edit.paper)
                        LabeledContent("颗粒 / 光晕", value: String(format: "%.2f / %.2f", edit.grain, edit.halation))
                        LabeledContent("输出", value: edit.outputFormat + " · " + (edit.maximumDimension == 0 ? "原始尺寸" : "\(edit.maximumDimension) px"))
                        Text("编辑记录为 App 记录；原文件参数独立展示。")
                    }
                    Text("本机导入时间：" + record.importedAt.formatted())
                    if let first = record.firstImportedAt { Text("原整理记录的导入时间：" + first.formatted()).font(.caption) }
                }
                Text("备注和关联为 App 记录，不会写入原文件，也不用于自动判定配方完全复现。")
            }
            if let error = library.error { Text(error).foregroundStyle(.red) }
            if let recipeMessage { Text(recipeMessage).font(.footnote) }
        }.navigationTitle("素材整理")
            .onAppear { record = library.records.first { $0.url == url } ?? (try? library.register(url)) }
        .enableInjection()
    }
    private func save() { if let record, !library.update(record) { self.record = library.records.first { $0.id == record.id } } }
}
