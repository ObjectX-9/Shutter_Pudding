import SwiftUI
import PhotosUI

struct CommunityFeedView: View {
    @ObserveInjection var inject

    @ObservedObject var camera: CameraStore
    @ObservedObject private var service = CommunityService.shared
    @ObservedObject private var drafts = CommunityDraftLibrary.shared
    @State private var scope = "精选"
    @State private var query = ""
    @State private var scene = ""
    @State private var color = ""
    @State private var brand = ""
    @State private var model = ""
    @State private var filters = CommunityService.FeedFilters()
    private var filterKey: String { [scope, query, scene, color, brand, model, service.serverAddress].joined(separator: "\u{1F}") }
    @State private var composing: CommunityPublishDraft?
    private var apiScope: String { ["关注": "following", "收藏": "saved", "我的": "mine"][scope] ?? "all" }
    init(camera: CameraStore, initialScope: String = "精选") {
        self.camera = camera
        _scope = State(initialValue: ["精选", "最新", "关注", "收藏", "我的"].contains(initialScope) ? initialScope : "精选")
    }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    NavigationLink("账号与服务设置") { CommunityAccountView() }
                    Spacer()
                    Button { composing = CommunityPublishDraft(id: UUID()) } label: { Label("发布", systemImage: "plus") }
                }
                HStack {
                    NavigationLink("摄影专题与挑战") { PhotographyChallengesView(camera: camera) }
                    Spacer()
                    NavigationLink("创作者课程") { CreatorCourseLibraryView(camera: camera) }
                }.font(.subheadline)
                AppSegmentedControl(options: ["精选", "最新", "关注", "收藏", "我的"], selection: $scope)
                TextField("搜索作品、光线与配方", text: $query).textFieldStyle(.roundedBorder)
                DisclosureGroup("筛选场景、色彩与声明器材") {
                    feedPicker("场景", selection: $scene, options: filters.scenes)
                    feedPicker("色彩", selection: $color, options: filters.colors)
                    feedPicker("品牌", selection: $brand, options: filters.brands)
                    feedPicker("机型", selection: $model, options: filters.models)
                    Button("清除筛选") { scene = ""; color = ""; brand = ""; model = "" }
                    Text("按作者声明筛选；收藏列表筛选已收藏的具体版本。适配情况请在详情查看。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if service.isOffline { Label("显示已有缓存；社区网络与相机连接分别管理", systemImage: "wifi.slash").font(.caption) }
                if let message = service.message { Text(message).font(.footnote).foregroundStyle(.secondary) }
                if !drafts.drafts.isEmpty {
                    DisclosureGroup("本地发布草稿（恢复联网后主动发布）") {
                        ForEach(drafts.drafts) { draft in
                            HStack {
                                Button(draft.title.isEmpty ? "未命名草稿" : draft.title) { composing = draft }
                                Spacer()
                                Button("删除", role: .destructive) { drafts.remove(draft.id) }
                            }.padding(.vertical, 8)
                        }
                    }
                }
                ForEach(service.posts) { post in
                    NavigationLink {
                        CommunityPostDetail(post: post, camera: camera)
                    } label: {
                        AppCard {
                            VStack(alignment: .leading, spacing: 12) {
                                if let url = service.imageURL(post.imageURL) {
                                    AsyncImage(url: url) { image in image.resizable().scaledToFit() } placeholder: { Rectangle().fill(AppStyle.inset).frame(height: 180) }
                                }
                                Text(post.title).font(.headline)
                                Text(post.body).font(.subheadline).lineLimit(3).foregroundStyle(.secondary)
                                Text("\(post.author.name) · V\(post.version) · \(post.likes) 赞 · \(post.processed ? "后期处理" : "作者标记直出")")
                                    .font(.caption).foregroundStyle(.secondary)
                                if post.status != "approved" { Text(post.status == "pending" ? "待审核，仅自己可见" : "已下架，可申诉").font(.caption) }
                            }
                        }
                    }.buttonStyle(.plain)
                }
                if service.isLoading { ProgressView().frame(maxWidth: .infinity) }
                if service.hasMore { Button("加载更多") { Task { await service.more() } }.disabled(service.isLoading) }
                if service.posts.isEmpty && !service.isLoading { ContentUnavailableView("暂无可见内容", systemImage: "photo.on.rectangle", description: Text("可以查看内置灵感配方，或保存你的发布草稿。")) }
            }.padding(16)
        }.background(AppStyle.canvas).navigationTitle("作品与配方社区")
            .task(id: filterKey) {
                do {
                    try await Task.sleep(for: .milliseconds(250))
                    await service.refresh(search: query, order: scope == "精选" ? "featured" : "latest", scope: apiScope, scene: scene, color: color, brand: brand, model: model)
                } catch {}
            }
            .task(id: apiScope + service.serverAddress) {
                do { filters = try await service.feedFilters(scope: apiScope) } catch { filters = .init() }
            }
            .refreshable { await service.refresh() }
            .sheet(item: $composing) { draft in CommunityPublishView(draft: draft, existing: draft.originalPost) }
        .enableInjection()
    }
    private func feedPicker(_ title: String, selection: Binding<String>, options: [String]) -> some View {
        Picker(title, selection: selection) {
            Text("全部").tag("")
            ForEach(Array(Set(options + (selection.wrappedValue.isEmpty ? [] : [selection.wrappedValue]))).sorted(), id: \.self) { Text($0).tag($0) }
        }
    }
}

struct CommunityPostDetail: View {
    @ObserveInjection var inject

    @State var post: CommunityPost
    @ObservedObject var camera: CameraStore
    @ObservedObject private var service = CommunityService.shared
    @Environment(\.dismiss) private var dismiss
    @State private var comments: [CommunityComment] = []
    @State private var comment = ""
    @State private var message: String?
    @State private var busy = false
    @State private var reportReason = ""
    @State private var unavailable = false
    @State private var editing = false
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if !unavailable {
                    if let url = service.imageURL(post.imageURL) { AsyncImage(url: url) { $0.resizable().scaledToFit() } placeholder: { ProgressView() } }
                    Text(post.title).font(.largeTitle.bold())
                    Text(post.author.name).font(.headline)
                    Text(Date(timeIntervalSince1970: post.createdAt).formatted()).font(.caption).foregroundStyle(.secondary)
                    Text(post.body)
                    Text(post.processed ? "作者标记：经过后期处理" : "作者标记：机内直出")
                    Text("参数与适配情况为作者自报；不代表官方实测。公开定位和设备唯一标识已移除。")
                        .font(.caption).foregroundStyle(.secondary)
                    ForEach(post.parameters.keys.sorted(), id: \.self) { LabeledContent($0 + "（" + (post.parameterSources?[$0] ?? "手动填写") + "；作者提供）", value: post.parameters[$0] ?? "") }
                    if let recipe = service.recipeSnapshot(for: post) {
                        NavigationLink("查看完整配方、适配与应用 · " + recipe.name + " V\(recipe.version)") { SavedCameraRecipeDetail(recipe: recipe, camera: camera) }
                        Button("保存为我的本地配方") { CameraRecipeLibrary.shared.copy(recipe); message = CameraRecipeLibrary.shared.error ?? "已创建本地副本，保留来源版本。" }
                        Text(camera.notice).font(.caption)
                    }
                    HStack {
                        Button(post.liked ? "取消赞" : "赞 \(post.likes)") { run { post = try await service.action(post, kind: "like", enabled: !post.liked) } }
                        Button(post.saved ? "取消收藏" : "收藏此版本") { run { post = try await service.action(post, kind: "save", enabled: !post.saved) } }
                        if service.user?.id != post.author.id {
                            Button(post.following ? "取消关注" : "关注作者") { run {
                                try await service.relation(post.author.id, kind: "follow", enabled: !post.following)
                                post = try await service.loadPost(post.id)
                            } }
                        }
                    }.buttonStyle(.bordered)
                    if service.user?.id == post.author.id {
                        HStack {
                            Button("编辑并生成新版本") { editing = true }
                            Button("删除作品", role: .destructive) { run { try await service.delete(post); dismiss() } }
                        }
                    }
                    Divider()
                    Text("评论").font(.title3.bold())
                    ForEach(comments) { entry in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(entry.author.name).font(.headline)
                            Text(entry.body)
                            if entry.status == "pending" { Text("待审核，仅自己可见").font(.caption) }
                            HStack {
                                if service.user?.id == entry.author.id { Button("删除") { run { try await service.deleteComment(entry.id); comments = try await service.comments(post.id) } } }
                                Button("举报评论") { run {
                                    try await service.complain(CommunityComplaint(targetID: entry.id, kind: "comment", reason: reportReason.isEmpty ? "请求人工审核此评论" : reportReason), appeal: false)
                                    message = "举报已提交，可在账号中查看处理状态。"
                                } }
                            }.font(.caption)
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(12).background(AppStyle.inset, in: RoundedRectangle(cornerRadius: 12))
                    }
                    TextField("写下拍摄经验或问题", text: $comment, axis: .vertical).textFieldStyle(.roundedBorder)
                    Button("提交评论") { run { try await service.comment(post.id, text: comment); comment = ""; comments = try await service.comments(post.id) } }.disabled(comment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    Divider()
                    TextField("举报 / 申诉说明", text: $reportReason, axis: .vertical).textFieldStyle(.roundedBorder)
                    Button(service.user?.id == post.author.id ? "提交申诉" : "举报作品") { run {
                        try await service.complain(CommunityComplaint(targetID: post.id, kind: "post", reason: reportReason), appeal: service.user?.id == post.author.id)
                        message = "请求已提交，可在账号中查看处理结果。"
                    } }.disabled(reportReason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    if service.user?.id != post.author.id {
                        Button("屏蔽此作者", role: .destructive) { run { try await service.relation(post.author.id, kind: "block", enabled: true); dismiss() } }
                    }
                }
                if busy { ProgressView() }
                if let message { Text(message).font(.footnote).foregroundStyle(.secondary) }
            }.padding(20).disabled(busy)
        }.navigationTitle("作品详情")
            .task {
                do { post = try await service.loadPost(post.id, version: post.version); comments = try await service.comments(post.id) }
                catch {
                    unavailable = (error as? CommunityHTTPError)?.status == 404
                    message = unavailable ? error.localizedDescription : "暂时无法刷新，显示已有版本；公开状态需联网核对。" + error.localizedDescription
                }
            }
            .sheet(isPresented: $editing) { CommunityPublishView(draft: CommunityPublishDraft(id: UUID(), title: post.title, body: post.body, recipeID: post.recipe?.versionID ?? "", tags: post.tags.joined(separator: " "), processed: post.processed, publicCamera: post.parameters["机型"] ?? "", publicLens: post.parameters["镜头"] ?? "", recipeSnapshot: post.recipe, publicParameters: post.parameters, parameterSources: post.parameterSources, originalPost: post), existing: post, onPublished: { value in post = value }) }
        .enableInjection()
    }
    private func run(_ operation: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }; busy = true
        Task { defer { busy = false }; do { try await operation() } catch { message = error.localizedDescription } }
    }
}

struct CommunityPublishView: View {
    @ObserveInjection var inject

    @State var draft: CommunityPublishDraft
    let existing: CommunityPost?
    var onPublished: (CommunityPost) -> Void = { _ in }
    @ObservedObject private var service = CommunityService.shared
    @ObservedObject private var recipes = CameraRecipeLibrary.shared
    @ObservedObject private var local = LocalPhotoLibrary.shared
    @Environment(\.dismiss) private var dismiss
    @State private var picker: PhotosPickerItem?
    @State private var previewing = false
    @State private var busy = false
    @State private var message: String?
    @State private var jpeg: Data?
    @State private var readingParameters = false
    private var recipeOptions: [SavedCameraRecipe] {
        var seen: Set<String> = []
        return (recipes.recipes + recipes.favorites + recipes.versions + [draft.recipeSnapshot, existing?.recipe].compactMap { $0 })
            .filter { seen.insert($0.versionID).inserted }
    }
    private var selectedRecipe: SavedCameraRecipe? {
        if let pinned = draft.recipeSnapshot, pinned.versionID == draft.recipeID { return pinned }
        return recipeOptions.first { $0.versionID == draft.recipeID }
    }
    var body: some View {
        NavigationStack {
            Form {
                Section("作品与样片") {
                    TextField("标题", text: $draft.title)
                    TextField("场景、光线与经验", text: $draft.body, axis: .vertical).lineLimit(3...10)
                    PhotosPicker(selection: $picker, matching: .images) { Label("从手机选样片", systemImage: "photo") }
                    Picker("本地样片", selection: $draft.imageURL) {
                        Text("不附新样片").tag(URL?.none)
                        ForEach(local.records.filter { !CameraPhoto(url: $0.url).isVideo }) { record in Text(record.url.lastPathComponent).tag(Optional(record.url)) }
                    }
                    if let jpeg, let image = UIImage(data: jpeg) { Image(uiImage: image).resizable().scaledToFit().frame(maxHeight: 220) }
                    if existing?.imageURL != nil {
                        Toggle("移除作品已有样片", isOn: Binding(get: { draft.removeImage ?? false }, set: { draft.removeImage = $0 }))
                        Text(draft.imageURL != nil ? "所选本地样片将替换已有样片。" : draft.removeImage == true ? "本次发布不再包含已有样片。" : "本次保留已有的公开样片。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Section("公开配方与参数") {
                    Picker("关联具体配方版本", selection: Binding(get: { draft.recipeID }, set: { identifier in
                        draft.recipeID = identifier; draft.recipeSnapshot = recipeOptions.first { $0.versionID == identifier }
                    })) {
                        Text("无").tag("")
                        ForEach(recipeOptions, id: \.versionID) { Text($0.name + " V\($0.version)").tag($0.versionID) }
                    }
                    if !draft.recipeID.isEmpty && selectedRecipe == nil { Text("所选配方版本已不可用，请重新选择后发布。").foregroundStyle(.red) }
                    TextField("标签，以空格分隔", text: $draft.tags)
                    Toggle("已进行手机或其他后期处理", isOn: $draft.processed)
                    Button("读取样片关联原片的可公开参数") { readParameters() }.disabled(draft.imageURL == nil || readingParameters)
                    if readingParameters { ProgressView() }
                    ForEach(["机型", "镜头", "焦距", "光圈", "快门", "ISO", "曝光补偿", "白平衡", "光线", "场景"], id: \.self) { key in
                        VStack(alignment: .leading, spacing: 4) {
                            TextField(key + "（可选）", text: parameterBinding(key))
                            if !parameterBinding(key).wrappedValue.isEmpty { Text(draft.parameterSources?[key] ?? "手动填写").font(.caption).foregroundStyle(.secondary) }
                        }
                    }
                    Button("清空公开参数") { draft.publicCamera = ""; draft.publicLens = ""; draft.publicParameters = [:]; draft.parameterSources = [:] }
                    Text("只公开本页填写的信息与去除元数据的样片，不上传原文件、GPS、设备序列号或账号凭据。发布后进入人工审核。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section {
                    Button("预览公开内容") { previewing = true }.disabled(draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || draft.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || busy)
                    Button("保存本地草稿") { CommunityDraftLibrary.shared.save(draft); message = "草稿已保存在本机。" }
                    if let message { Text(message).font(.footnote) }
                    if busy { ProgressView() }
                }
            }.navigationTitle(existing == nil ? "发布作品" : "更新作品版本")
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("完成") { CommunityDraftLibrary.shared.save(draft); dismiss() } } }
                .onAppear {
                    if draft.recipeSnapshot == nil { draft.recipeSnapshot = selectedRecipe }
                    if draft.originalPost == nil { draft.originalPost = existing }
                    if draft.publicParameters == nil { draft.publicParameters = existing?.parameters }
                    if draft.parameterSources == nil { draft.parameterSources = existing?.parameterSources }
                }
                .task(id: draft.imageURL) {
                    guard let url = draft.imageURL else { jpeg = nil; return }
                    jpeg = nil
                    let image = await Task.detached { CameraPhotoContent.preview(file: url, maxPixelSize: 2048) }.value
                    guard !Task.isCancelled, draft.imageURL == url else { return }
                    jpeg = image?.jpegData(compressionQuality: 0.9)
                    if jpeg == nil { message = "此格式无法生成公开样片，请先在暗房导出 JPEG。" }
                }
                .task(id: picker) {
                    guard let item = picker else { return }
                    do {
                        guard let imported = try await item.loadTransferable(type: ImportedPhoto.self) else { throw CameraError.message("系统未返回可导入的样片。") }
                        defer { try? FileManager.default.removeItem(at: imported.url.deletingLastPathComponent()) }
                        try Task.checkCancellation()
                        let file = try await local.importFileAsync(imported.url)
                        try Task.checkCancellation()
                        guard picker == item else { return }
                        draft.imageURL = file
                    } catch { if !Task.isCancelled { message = error.localizedDescription } }
                }
                .onChange(of: draft.imageURL) { _, url in
                    jpeg = nil
                    var values = draft.publicParameters ?? [:]
                    var sources = draft.parameterSources ?? [:]
                    for key in sources.keys.filter({ sources[$0] == "原文件读取" }) {
                        if key == "机型" { draft.publicCamera = "" }; if key == "镜头" { draft.publicLens = "" }
                        values.removeValue(forKey: key); sources.removeValue(forKey: key)
                    }
                    draft.publicParameters = values; draft.parameterSources = sources
                    if let record = local.records.first(where: { $0.url == url }), record.edit != nil { draft.processed = true }
                }
                .onChange(of: draft) { _, _ in CommunityDraftLibrary.shared.save(draft) }
                .sheet(isPresented: $previewing) {
                    NavigationStack {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 20) {
                                if let jpeg, let image = UIImage(data: jpeg) { Image(uiImage: image).resizable().scaledToFit() }
                                if jpeg == nil && draft.imageURL == nil && draft.removeImage != true, let url = service.imageURL(existing?.imageURL) {
                                    AsyncImage(url: url) { $0.resizable().scaledToFit() } placeholder: { ProgressView() }
                                    Text("保留已有公开样片").font(.caption)
                                }
                                Text(draft.title).font(.title.bold())
                                Text(draft.body)
                                Text("作者：" + (service.user?.name ?? "未登录"))
                                Text(draft.processed ? "已后期处理" : "作者标记直出")
                                ForEach(draft.parameters.keys.sorted(), id: \.self) { key in
                                    LabeledContent(key + "（" + (draft.parameterSources?[key] ?? "手动填写") + "）", value: draft.parameters[key] ?? "")
                                }
                                Text("标签：" + draft.tags)
                                if let selectedRecipe { RecipePublicPreview(recipe: selectedRecipe.publicSnapshot) }
                                Text("我确认有权分享本次作品与配方；适配信息为本人自报。发布后等待审核。")
                                Button("确认发布以上内容") { publish() }.buttonStyle(AppPrimaryButtonStyle()).disabled(service.user == nil || busy || readingParameters || (draft.imageURL != nil && jpeg == nil) || (!draft.recipeID.isEmpty && selectedRecipe == nil))
                                if service.user == nil { NavigationLink("先登录账号") { CommunityAccountView() } }
                                if let message { Text(message).font(.footnote) }
                            }.padding(20)
                        }.navigationTitle("公开内容预览")
                            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("返回编辑") { previewing = false } } }
                    }
                }
        }
        .enableInjection()
    }
    private func parameterBinding(_ key: String) -> Binding<String> {
        Binding(get: { key == "机型" ? draft.publicCamera : key == "镜头" ? draft.publicLens : draft.publicParameters?[key] ?? "" }, set: { value in
            if key == "机型" { draft.publicCamera = value }
            else if key == "镜头" { draft.publicLens = value }
            else { var parameters = draft.publicParameters ?? [:]; parameters[key] = value; draft.publicParameters = parameters }
            var sources = draft.parameterSources ?? [:]; sources[key] = "手动填写"; draft.parameterSources = sources
        })
    }
    private func readParameters() {
        guard let selected = draft.imageURL, !readingParameters else { return }
        let original = local.records.first(where: { $0.url == selected })?.originalURL ?? selected
        readingParameters = true
        Task {
            defer { readingParameters = false }
            let parameters = await Task.detached { CameraPhotoMetadata.publicParameters(file: original) }.value
            guard draft.imageURL == selected else { return }
            guard !parameters.isEmpty else { message = "原片中没有可读取的公开拍摄参数，可手动填写。"; return }
            var sources = draft.parameterSources ?? [:]
            var values = draft.publicParameters ?? [:]
            for (key, value) in parameters {
                if key == "机型" { draft.publicCamera = value }
                else if key == "镜头" { draft.publicLens = value }
                else { values[key] = value }
                sources[key] = "原文件读取"
            }
            draft.publicParameters = values; draft.parameterSources = sources
            message = "已读取允许公开的拍摄参数，请逐项核对并删除不想公开的字段。"
        }
    }
    private func publish() {
        guard !busy, !readingParameters, draft.recipeID.isEmpty || selectedRecipe != nil else { return }; busy = true
        Task {
            defer { busy = false }
            do {
                let payload = CommunityPostPayload(title: draft.title, body: draft.body, recipe: selectedRecipe?.publicSnapshot, imageData: jpeg?.base64EncodedString(), tags: Array(draft.tags.split(whereSeparator: \.isWhitespace).map(String.init).prefix(12)), processed: draft.processed, parameters: draft.parameters, version: existing?.version ?? 0, parameterSources: draft.parameterSources, removeImage: draft.removeImage)
                let published = try await service.publish(payload, postID: existing?.id)
                onPublished(published)
                CommunityDraftLibrary.shared.remove(draft.id); previewing = false; dismiss()
            } catch { message = error.localizedDescription; CommunityDraftLibrary.shared.save(draft) }
        }
    }
}

struct CommunityAccountView: View {
    @ObserveInjection var inject

    @ObservedObject private var service = CommunityService.shared
    @State private var server = ""
    @State private var login = ""
    @State private var password = ""
    @State private var name = "摄影爱好者"
    @State private var register = false
    @State private var busy = false
    @State private var message: String?
    @State private var blocks: [CommunityUser] = []
    @State private var requests: [CommunityRequest] = []
    @State private var decisions: [CommunityModerationDecision] = []
    @State private var exportURL: URL?
    @State private var deleting = false
    var body: some View {
        Form {
            Section("社区服务") {
                TextField("https://社区服务域名", text: $server).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                Button("保存服务地址") { do { try service.configure(server); message = "服务地址已保存。" } catch { message = error.localizedDescription } }
                Text("相机 Wi-Fi 没有互联网时，本地功能仍可使用；公开社区需可访问的独立服务。")
            }
            if let user = service.user {
                Section("账号资料") {
                    Text("当前账号：" + user.name)
                    TextField("显示名称", text: $name)
                    Button("更新资料") { run { try await service.updateName(name) } }
                    Button("导出我的社区数据") { run { exportURL = try await service.exportData() } }
                    if let exportURL { ShareLink(item: exportURL) }
                    Button("退出登录") { run { try await service.signOut() } }
                    Button("仅清除本机登录状态") { service.forgetLocalSession() }
                    Button("注销社区账号", role: .destructive) { deleting = true }
                }
                Section("屏蔽名单") {
                    ForEach(blocks) { user in
                        HStack { Text(user.name); Spacer(); Button("解除屏蔽") { run { try await service.relation(user.id, kind: "block", enabled: false); blocks = try await service.blocks() } } }
                    }
                }
                Section("本人内容的审核与处置记录") {
                    ForEach(decisions) { decision in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(decision.title).font(.headline).lineLimit(2)
                            Text(["approved": "审核通过", "hidden": "内容已下架"][decision.status] ?? decision.status).font(.caption)
                            Text(decision.response.isEmpty ? "未附额外说明" : decision.response).font(.footnote)
                            Text(decision.moderator + " · " + Date(timeIntervalSince1970: decision.createdAt).formatted()).font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                }
                Section("举报与申诉进度") {
                    ForEach(requests) { request in VStack(alignment: .leading) { Text(request.reason); Text(request.status + " · " + request.response).font(.caption) } }
                    Button("刷新处理进度") { run { requests = try await service.requests(); blocks = try await service.blocks(); decisions = try await service.myModerationDecisions() } }
                }
            } else {
                Section(register ? "注册账号" : "登录账号") {
                    Toggle("创建新账号", isOn: $register)
                    TextField("账号（至少 3 位）", text: $login).textInputAutocapitalization(.never).autocorrectionDisabled()
                    SecureField("密码（至少 10 位）", text: $password)
                    if register { TextField("公开名称", text: $name) }
                    Button(register ? "注册并登录" : "登录") { run { try await service.signIn(login: login, password: password, name: name, register: register); password = "" } }
                        .disabled(login.count < 3 || password.count < 10)
                }
            }
            Section { NavigationLink("内容审核管理") { CommunityModerationView() } }
            if busy { ProgressView() }
            if let message { Text(message).font(.footnote) }
        }.navigationTitle("账号与社区设置").disabled(busy)
            .onAppear { server = service.serverAddress; name = service.user?.name ?? name }
            .task { if service.user != nil { blocks = (try? await service.blocks()) ?? []; requests = (try? await service.requests()) ?? []; decisions = (try? await service.myModerationDecisions()) ?? [] } }
            .confirmationDialog("注销账号将撤下公开作品、删除登录凭据与社区个人数据。本机素材和配方保留。", isPresented: $deleting, titleVisibility: .visible) {
                Button("确认注销社区账号", role: .destructive) { run { try await service.deleteAccount() } }
            }
        .enableInjection()
    }
    private func run(_ action: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }; busy = true
        Task { defer { busy = false }; do { try await action(); message = "操作已完成。" } catch { message = error.localizedDescription } }
    }
}

struct CommunityModerationView: View {
    @ObserveInjection var inject

    @ObservedObject private var service = CommunityService.shared
    @State private var token = ""
    @State private var items: [ModerationItem] = []
    @State private var previewing: ModerationItem?
    @State private var response = ""
    @State private var message: String?
    var body: some View {
        List {
            SecureField("管理员审核令牌（仅本次使用）", text: $token)
            Button("读取待处理内容") { reload() }
            TextField("处置或申诉答复", text: $response, axis: .vertical)
            ForEach(items) { item in
                VStack(alignment: .leading, spacing: 10) {
                    Text(item.kind).font(.caption)
                    Text(item.text).textSelection(.enabled)
                    Text("目标：" + item.targetID).font(.caption2).textSelection(.enabled)
                    HStack {
                        Button(item.isPublication ? "通过" : "完成处理") { decide(item, status: item.isPublication ? "approved" : "resolved") }
                        Button(item.isPublication ? "下架" : "驳回", role: .destructive) { decide(item, status: item.isPublication ? "hidden" : "rejected") }
                    }
                    if ["courses", "challenges"].contains(item.kind) { Button("查看完整课程 / 专题与媒体") { previewing = item } }
                    if ["posts", "courses", "challenges"].contains(item.kind) { Button("通过并加入编辑精选") { decide(item, status: "approved", featured: true) } }
                    if item.kind == "reports" || item.kind == "appeals" {
                        if let table = item.targetTable {
                            Button("下架已确认的举报目标", role: .destructive) { decide(ModerationItem(id: item.targetID, kind: table, text: "", targetID: item.targetID, status: ""), status: "hidden") }
                        } else {
                            Text("先核对申诉目标类型，再执行处置；答复会保留在本次请求中。").font(.caption)
                        }
                    }
                }.padding(.vertical, 8)
            }
            if let message { Text(message) }
        }.navigationTitle("内容治理")
            .onDisappear { if previewing == nil { token = "" } }
            .sheet(item: $previewing) { item in ModerationLearningPreview(item: item, token: token) }
        .enableInjection()
    }
    private func reload() { Task { do { items = try await service.moderation(token: token); message = nil } catch { message = error.localizedDescription } } }
    private func decide(_ item: ModerationItem, status: String, featured: Bool = false) {
        Task { do { try await service.moderate(item, status: status, response: response, token: token, featured: featured); items = try await service.moderation(token: token) } catch { message = error.localizedDescription } }
    }
}
