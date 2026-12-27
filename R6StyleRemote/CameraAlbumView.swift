import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

struct CameraAlbumView: View {
    @ObserveInjection var inject

    @ObservedObject var camera: CameraStore
    @ObservedObject private var transfers: CameraTransferStore
    let connect: () -> Void
    @StateObject private var album = CameraAlbumStore()
    @ObservedObject private var localLibrary = LocalPhotoLibrary.shared
    @State private var search = ""
    @State private var favoritesOnly = false
    @State private var cameraFilter = ""
    @State private var lensFilter = ""
    @State private var recipeFilter = ""
    @State private var courseFilter = ""
    @State private var focalMinimum = ""
    @State private var focalMaximum = ""
    @State private var dateMode = "全部日期"
    @State private var dateStart = Calendar.current.date(byAdding: .day, value: -30, to: Date()) ?? Date()
    @State private var dateEnd = Date()
    @State private var copyKind = "全部"
    @State private var localLimit = 120
    @State private var detailPhotos: [CameraPhoto] = []
    @State private var collection = ""
    @State private var importPicker: PhotosPickerItem?
    @State private var importingFiles = false
    @State private var importMessage: String?
    @State private var importingMedia = false
    @State private var importTask: Task<Void, Never>?
    @State private var source = "相机素材"
    @State private var mediaType = "照片"
    @State private var selectedPhoto: CameraPhoto?
    @State private var isSelecting = false
    @State private var selection: Set<String> = []
    @State private var showingTransfers = false
    @State private var transferMessage: String?

    init(camera: CameraStore, connect: @escaping () -> Void) {
        self.camera = camera
        self.connect = connect
        transfers = camera.transfers
    }

    private var filterSignature: String { [source, mediaType, search, collection, String(favoritesOnly), cameraFilter, lensFilter, recipeFilter, courseFilter, focalMinimum, focalMaximum, dateMode, day(dateStart), day(dateEnd), copyKind].joined(separator: "\u{1F}") }
    private var recordsByURL: [URL: LocalPhotoRecord] {
        guard source == "本地素材" || !search.isEmpty else { return [:] }
        return localLibrary.records.reduce(into: [:]) { $0[$1.url] = $1 }
    }
    private func filteredPhotos(records: [URL: LocalPhotoRecord]) -> [CameraPhoto] {
        var videoTypes: [String: Bool] = [:]
        let wantsVideo = mediaType == "视频"
        let local = source == "本地素材"
        let query = search
        return album.photos.filter { photo in
            let ext = photo.url.pathExtension.lowercased()
            if videoTypes[ext] == nil { videoTypes[ext] = photo.isVideo }
            guard videoTypes[ext] == wantsVideo else { return false }
            if !local && query.isEmpty { return true }
            let record = records[photo.url]
            if local {
                if favoritesOnly && record?.favorite != true { return false }
                if !collection.isEmpty && record?.collection != collection { return false }
                if !cameraFilter.isEmpty && record?.camera != cameraFilter { return false }
                if !lensFilter.isEmpty && record?.lens != lensFilter { return false }
                if !recipeFilter.isEmpty && record?.recipeVersion != recipeFilter { return false }
                if !courseFilter.isEmpty && record?.courseID != courseFilter { return false }
                if !focalMinimum.isEmpty {
                    guard let minimum = Double(focalMinimum), minimum.isFinite, minimum >= 0, let focal = record?.focalLength, focal >= minimum else { return false }
                }
                if !focalMaximum.isEmpty {
                    guard let maximum = Double(focalMaximum), maximum.isFinite, maximum >= 0, let focal = record?.focalLength, focal <= maximum else { return false }
                }
                if dateMode == "日期未知" && record?.capturedDay != nil { return false }
                if dateMode == "指定日期" {
                    guard let captured = record?.capturedDay, day(dateStart) <= day(dateEnd), captured >= day(dateStart), captured <= day(dateEnd) else { return false }
                }
                if copyKind == "原片 / 导入" && (record?.originalURL != nil || record?.edit != nil) { return false }
                if copyKind == "处理副本" && record?.edit == nil { return false }
                if copyKind == "其他派生" && (record?.originalURL == nil || record?.edit != nil) { return false }
            }
            guard !query.isEmpty else { return true }
            let text = [photo.filename, record?.camera, record?.lens, record?.capturedAt, record?.collection, record?.note, record?.recipeVersion,
                        record?.focalLength.map { "\($0) mm" }, record?.recipeSnapshot?.name, record?.courseTitle].compactMap { $0 }.joined(separator: " ")
            return text.localizedCaseInsensitiveContains(query)
        }
    }
    private var visiblePhotos: [CameraPhoto] {
        let matches = filteredPhotos(records: recordsByURL)
        return source == "本地素材" ? Array(matches.prefix(localLimit)) : matches
    }
    private func day(_ value: Date) -> String {
        let components = Calendar.current.dateComponents([.year, .month, .day], from: value)
        return String(format: "%04d-%02d-%02d", components.year ?? 0, components.month ?? 0, components.day ?? 0)
    }
    private struct PhotoGroup: Identifiable {
        let id: String
        let photos: [CameraPhoto]
    }
    private func photoGroups(_ photos: [CameraPhoto], records: [URL: LocalPhotoRecord]) -> [PhotoGroup] {
        let local = source == "本地素材"
        let groups = Dictionary(grouping: photos) { photo in
            if !local { return "存储目录 · " + photo.folder }
            guard let record = records[photo.url] else { return "拍摄日期未知" }
            if let date = record.capturedDay { return "拍摄 · " + date }
            return "导入 · " + record.importedAt.formatted(date: .numeric, time: .omitted) + "（拍摄日期未知）"
        }
        return groups.keys.sorted(by: >).map { PhotoGroup(id: $0, photos: groups[$0] ?? []) }
    }
    private var localPhotos: [CameraPhoto] {
        Array(Set(transfers.localPhotos + localLibrary.photos)).sorted { $0.id > $1.id }
    }
    private var libraryID: String {
        source == "本地素材" ? "local:" + localPhotos.map(\.id).joined(separator: "|")
            : camera.albumSessionID.uuidString
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    header
                    AppSegmentedControl(options: ["相机素材", "本地素材"], selection: $source)
                    AppSegmentedControl(options: ["照片", "视频"], selection: $mediaType)
                    TextField("搜索日期、机身、镜头、焦距或备注", text: $search)
                        .textFieldStyle(.roundedBorder)
                    if source == "本地素材" {
                        Toggle("只看收藏", isOn: $favoritesOnly)
                        TextField("按作品集筛选（留空显示全部）", text: $collection).textFieldStyle(.roundedBorder)
                        localFilters
                        HStack {
                            PhotosPicker(selection: $importPicker, matching: .any(of: [.images, .videos])) { Label("手机选片", systemImage: "photo") }
                            Button("从文件导入") { importingFiles = true }
                        }.buttonStyle(.bordered).disabled(importingMedia)
                        if importingMedia {
                            ProgressView("正在导入原文件…")
                            Button("取消本次导入") { importTask?.cancel() }
                        }
                        if let importMessage { Text(importMessage).font(.footnote) }
                        NavigationLink("手机调色与原片对比") { PhotoDarkroomView() }
                    }
                    if source == "本地素材" {
                        photoLibrary
                    } else if !camera.isConnected {
                        emptyState(symbol: "camera.on.rectangle", title: "连接相机，打开相册",
                                   message: "连接后可浏览存储卡里的照片，轻点查看大图与拍摄参数。")
                        Button(action: connect) {
                            Label("连接我的相机", systemImage: "wifi").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(AppPrimaryButtonStyle())
                        .disabled(camera.isBusy)
                        if camera.isBusy {
                            HStack(spacing: 10) { ProgressView(); Text(camera.notice) }
                                .font(.footnote).foregroundStyle(.secondary)
                        } else if camera.noticeKind == .error {
                            Label(camera.notice, systemImage: "exclamationmark.circle")
                                .font(.footnote).foregroundStyle(.red)
                        }
                    } else {
                        photoLibrary
                    }
                    if source == "相机素材" {
                        CameraTransferSettings(transfers: transfers, isConnected: camera.isConnected)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, AppStyle.scrollBottomPadding)
            }
            .scrollIndicators(.hidden)
            .refreshable {
                if source == "相机素材", camera.isConnected { await album.refresh() }
            }
            .background(AppStyle.canvas)
            .toolbar(.hidden, for: .navigationBar)
            .toolbar(.hidden, for: .tabBar)
            .navigationDestination(isPresented: $showingTransfers) {
                CameraTransferView(transfers: transfers)
            }
            .safeAreaInset(edge: .bottom) {
                if isSelecting {
                    HStack(spacing: 16) {
                        Button(selection.count == visiblePhotos.count ? "取消全选" : "全选已加载") {
                            selection = selection.count == visiblePhotos.count ? [] : Set(visiblePhotos.map(\.id))
                        }
                        .font(.subheadline)
                        Text("已选 \(selection.count) 张").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                        Button("下载原片") {
                            transferMessage = transfers.enqueue(visiblePhotos.filter { selection.contains($0.id) })
                            isSelecting = false
                            selection.removeAll()
                        }
                        .buttonStyle(AppPrimaryButtonStyle())
                        .disabled(selection.isEmpty || !camera.isConnected)
                    }
                    .padding(.horizontal, 16).padding(.vertical, 12)
                    .background(.regularMaterial)
                }
            }
        }
        .task(id: libraryID) {
            if source == "本地素材" { album.attachLocal(localPhotos) }
            else { await album.attach(client: camera.albumClient, session: camera.albumSessionID) }
        }
        .onChange(of: importPicker) { _, item in
            guard let item else { return }
            beginImport {
                guard let imported = try await item.loadTransferable(type: ImportedPhoto.self) else { throw CameraError.message("系统未返回可导入的文件。") }
                defer { try? FileManager.default.removeItem(at: imported.url.deletingLastPathComponent()) }
                try Task.checkCancellation()
                _ = try await localLibrary.importFileAsync(imported.url)
            }
        }
        .fileImporter(isPresented: $importingFiles, allowedContentTypes: [.image, .rawImage, .movie]) { result in
            do {
                let file = try result.get()
                beginImport { _ = try await localLibrary.importFileAsync(file) }
            } catch { importMessage = error.localizedDescription }
        }
        .onDisappear { importTask?.cancel() }
        .onChange(of: camera.albumSessionID) { _, _ in
            if source == "相机素材" { selectedPhoto = nil }
            isSelecting = false
            selection.removeAll()
        }
        .onChange(of: source) { _, _ in
            selectedPhoto = nil
            isSelecting = false
            selection.removeAll()
        }
        .onChange(of: mediaType) { _, _ in
            isSelecting = false
            selection.removeAll()
        }
        .onChange(of: album.generation) { _, _ in selection.removeAll() }
        .onChange(of: filterSignature) { _, _ in localLimit = 120; selection.formIntersection(Set(visiblePhotos.map(\.id))) }
        .alert("传输任务", isPresented: Binding(get: { transferMessage != nil }, set: {
            if !$0 { transferMessage = nil }
        })) {
            Button("查看任务") { showingTransfers = true }
            Button("好", role: .cancel) {}
        } message: {
            Text(transferMessage ?? "")
        }
        .fullScreenCover(item: $selectedPhoto) { photo in
            if photo.isVideo { CameraVideoView(photo: photo, transfers: transfers) }
            else { CameraPhotoDetailView(photo: photo, album: album, transfers: transfers, browsingPhotos: detailPhotos) }
        }
        .enableInjection()
    }

    @MainActor private func beginImport(_ operation: @escaping @MainActor () async throws -> Void) {
        guard !importingMedia else { return }
        importingMedia = true
        importTask = Task {
            defer { importingMedia = false; importTask = nil }
            do { try await operation(); importMessage = "原文件已导入本地素材。" }
            catch { importMessage = Task.isCancelled ? "已取消导入，未改变原文件。" : error.localizedDescription }
        }
    }

    private var localFilters: some View {
        DisclosureGroup("机身、镜头、焦距、日期与关联筛选") {
            VStack(alignment: .leading, spacing: 12) {
                filterPicker("机身", selection: $cameraFilter, values: localLibrary.records.compactMap(\.camera))
                filterPicker("镜头", selection: $lensFilter, values: localLibrary.records.compactMap(\.lens))
                Picker("配方版本", selection: $recipeFilter) {
                    Text("全部").tag("")
                    ForEach(Array(Set(localLibrary.records.compactMap(\.recipeVersion) + (recipeFilter.isEmpty ? [] : [recipeFilter]))).sorted(), id: \.self) { version in
                        Text(localLibrary.records.first(where: { $0.recipeVersion == version })?.recipeSnapshot.map { $0.name + " V\($0.version)" } ?? version).tag(version)
                    }
                }
                Picker("课程", selection: $courseFilter) {
                    Text("全部").tag("")
                    ForEach(Array(Set(localLibrary.records.compactMap(\.courseID) + (courseFilter.isEmpty ? [] : [courseFilter]))).sorted(), id: \.self) { id in
                        Text(localLibrary.records.first(where: { $0.courseID == id })?.courseTitle ?? PhotographyLibrary.shared.courses.first(where: { $0.id == id })?.title ?? id).tag(id)
                    }
                }
                HStack { TextField("最短焦距 mm", text: $focalMinimum); TextField("最长焦距 mm", text: $focalMaximum) }.keyboardType(.decimalPad).textFieldStyle(.roundedBorder)
                Picker("拍摄日期", selection: $dateMode) { ForEach(["全部日期", "指定日期", "日期未知"], id: \.self) { Text($0).tag($0) } }
                if dateMode == "指定日期" {
                    DatePicker("开始日期", selection: $dateStart, displayedComponents: .date)
                    DatePicker("结束日期", selection: $dateEnd, displayedComponents: .date)
                    if day(dateStart) > day(dateEnd) { Text("开始日期需早于或等于结束日期。").font(.caption).foregroundStyle(.red) }
                }
                Picker("原片与副本", selection: $copyKind) { ForEach(["全部", "原片 / 导入", "处理副本", "其他派生"], id: \.self) { Text($0).tag($0) } }
                Text("日期按原文件记录，不换算相机时区；缺失日期可单独筛选。派生副本的器材索引来自关联原片，具体来源在素材整理中显示。")
                    .font(.caption).foregroundStyle(.secondary)
                Button("清除本地筛选") {
                    favoritesOnly = false; collection = ""; cameraFilter = ""; lensFilter = ""; recipeFilter = ""; courseFilter = ""
                    focalMinimum = ""; focalMaximum = ""; dateMode = "全部日期"; copyKind = "全部"
                }
            }.padding(.top, 10)
        }
    }
    private func filterPicker(_ title: String, selection: Binding<String>, values: [String]) -> some View {
        Picker(title, selection: selection) {
            Text("全部").tag("")
            ForEach(Array(Set(values.filter { !$0.isEmpty } + (selection.wrappedValue.isEmpty ? [] : [selection.wrappedValue]))).sorted(), id: \.self) { Text($0).tag($0) }
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 8) {
                Text("相册").font(.largeTitle.weight(.heavy))
                    .accessibilityAddTraits(.isHeader)
                Text("相机素材、本地素材与拍摄信息")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if source == "相机素材", camera.isConnected, !album.photos.isEmpty {
                Button(isSelecting ? "完成" : "选择") {
                    isSelecting.toggle()
                    selection.removeAll()
                }
                .font(.subheadline.weight(.medium))
                .frame(minWidth: 44, minHeight: 44)
            }
            NavigationLink {
                CameraTransferView(transfers: transfers)
            } label: {
                Image(systemName: "arrow.down.circle")
                    .font(.title3)
                    .frame(width: 44, height: 44)
                    .background(AppStyle.surface, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("传输任务")
            if camera.isConnected {
                Button {
                    Task { await album.refresh() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .frame(width: 44, height: 44)
                        .background(AppStyle.surface, in: Circle())
                        .overlay(Circle().stroke(AppStyle.border, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .disabled(album.isLoading || camera.isBusy || source != "相机素材" )
                .accessibilityLabel("刷新相机照片")
            }
        }
    }

    @ViewBuilder private var photoLibrary: some View {
        if album.photos.isEmpty && album.isLoading {
            AppCard {
                VStack(spacing: 14) {
                    ProgressView().tint(.primary)
                    Text("正在读取相机照片…").font(.subheadline).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 220)
            }
        } else if album.photos.isEmpty, let error = album.error {
            emptyState(symbol: "exclamationmark.circle", title: "暂时无法读取照片", message: error)
            Button("重新读取") { Task { await album.refresh() } }
                .buttonStyle(AppPrimaryButtonStyle())
        } else if album.photos.isEmpty {
            emptyState(symbol: "photo.on.rectangle.angled",
                       title: source == "本地素材" ? "还没有接收的照片" : "相机里还没有照片",
                       message: source == "本地素材" ? "开启即拍即传后，新照片的原片会保存在这里。" : "拍摄照片后，下拉刷新即可查看。")
        } else {
            let records = recordsByURL
            let filteredPhotos = filteredPhotos(records: records)
            let visiblePhotos = source == "本地素材" ? Array(filteredPhotos.prefix(localLimit)) : filteredPhotos
            HStack {
                Label(source, systemImage: source == "本地素材" ? "internaldrive" : "sdcard")
                    .font(.subheadline.weight(.medium))
                Spacer()
                Text("已加载 \(visiblePhotos.count) 项")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 100), spacing: 8)], spacing: 12) {
                ForEach(photoGroups(visiblePhotos, records: records)) { group in
                    Section {
                ForEach(group.photos) { photo in
                    Button {
                        if isSelecting {
                            if selection.contains(photo.id) { selection.remove(photo.id) }
                            else { selection.insert(photo.id) }
                        } else { detailPhotos = visiblePhotos; selectedPhoto = photo }
                    } label: {
                        CameraPhotoThumbnail(photo: photo, album: album)
                            .overlay(alignment: .topTrailing) {
                                if isSelecting {
                                    Image(systemName: selection.contains(photo.id) ? "checkmark.circle.fill" : "circle")
                                        .font(.title2)
                                        .symbolRenderingMode(.palette)
                                        .foregroundStyle(.white, selection.contains(photo.id) ? AppStyle.accent : Color.black.opacity(0.4))
                                        .padding(6)
                                }
                            }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel((isSelecting ? "选择照片：" : "查看照片：") + photo.filename)
                    .accessibilityAddTraits(selection.contains(photo.id) ? .isSelected : [])
                    .contextMenu {
                        if source == "相机素材" {
                            Button {
                                transferMessage = transfers.enqueue([photo])
                            } label: {
                                Label("下载原片", systemImage: "arrow.down.circle")
                            }
                            .disabled(!camera.isConnected)
                            Button("重新保存原片副本") { transferMessage = transfers.enqueue([photo], forceCopy: true) }.disabled(!camera.isConnected)
                        }
                    }
                    .task(id: photo.id) {
                        if photo.id == album.photos.last?.id, album.error == nil {
                            await album.loadMore()
                        }
                    }
                }
                    } header: {
                        Text(group.id).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
                    }
                }
            }
            if visiblePhotos.isEmpty { Text("当前筛选没有匹配素材，可调整筛选或继续加载目录。") }
            if source == "本地素材", filteredPhotos.count > localLimit {
                Button("再显示 120 项（共 \(filteredPhotos.count) 项匹配）") { localLimit += 120 }.buttonStyle(.bordered)
            }
            if let error = album.error {
                Label(error, systemImage: "exclamationmark.circle")
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
            if album.hasMore {
                HStack {
                    Spacer()
                    if album.isLoading { ProgressView().tint(.primary) }
                    else {
                        Button(album.error == nil ? "加载更多照片" : "重试加载") {
                            Task { await album.loadMore() }
                        }
                        .font(.subheadline.weight(.medium))
                        .frame(minHeight: 44)
                    }
                    Spacer()
                }
            }
        }
    }

    private func emptyState(symbol: String, title: String, message: String) -> some View {
        AppCard {
            VStack(spacing: 16) {
                Image(systemName: symbol)
                    .font(.system(size: 38, weight: .light))
                    .foregroundStyle(.secondary)
                    .frame(width: 88, height: 88)
                    .background(AppStyle.canvas, in: RoundedRectangle(cornerRadius: 24))
                Text(title).font(.title3.weight(.semibold))
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 32)
            .padding(.horizontal, 8)
        }
    }
}

private struct CameraPhotoThumbnail: View {
    @ObserveInjection var inject

    let photo: CameraPhoto
    @ObservedObject var album: CameraAlbumStore
    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Color.clear
                .aspectRatio(1, contentMode: .fit)
                .overlay {
                    GeometryReader { geometry in
                        if let image {
                            Image(uiImage: image)
                                .resizable()
                                .scaledToFill()
                                .frame(width: geometry.size.width, height: geometry.size.height)
                        } else {
                            VStack(spacing: 8) {
                                if failed { Image(systemName: "photo.badge.exclamationmark") }
                                else { ProgressView().tint(.secondary) }
                                if failed { Text("轻点查看大图").font(.caption2) }
                            }
                            .foregroundStyle(.secondary)
                            .frame(width: geometry.size.width, height: geometry.size.height)
                        }
                    }
                }
                .background(AppStyle.surface)
                .clipShape(RoundedRectangle(cornerRadius: 14))
                .overlay(alignment: .bottomTrailing) {
                    Text(photo.format)
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 3)
                        .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 5))
                        .padding(6)
                }
            Text(photo.filename)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .task(id: album.generation) {
            image = album.cachedThumbnail(for: photo)
            failed = false
            guard image == nil else { return }
            do { image = try await album.thumbnail(for: photo) }
            catch {
                if !Task.isCancelled && !(error is CancellationError) { failed = true }
            }
        }
        .enableInjection()
    }
}
