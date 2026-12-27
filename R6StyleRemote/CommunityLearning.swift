import SwiftUI
import AVKit
import UniformTypeIdentifiers

struct CreatorChapter: Identifiable, Codable, Equatable {
    var id = UUID()
    var title = ""
    var body = ""
}
struct CreatorCourseVideo: Identifiable, Codable, Equatable {
    let id: String
    let status: String
    let bytes: Int64?
    let checksum: String?
    let seconds: Double?
    let error: String?
}
struct CreatorCourse: Identifiable, Codable, Equatable {
    let id: String
    let author: CommunityUser
    let title: String
    let summary: String
    let goal: String
    let audience: String
    let preparation: String
    let category: String
    let cameraModels: [String]
    let minutes: Int
    let chapters: [CreatorChapter]
    let practice: [String]
    let reviewChecklist: [String]
    let commonQuestions: String
    let recipe: SavedCameraRecipe?
    let captionsVTT: String?
    let video: CreatorCourseVideo?
    let version: Int
    let createdAt: Double
    let status: String
    let featured: Bool
    var studyID: String { "creator:\(id):\(version)" }
    var localCourse: PhotographyCourse {
        PhotographyCourse(id: studyID, title: title, subtitle: summary, category: category, minutes: minutes,
                          symbol: "person.crop.rectangle", scene: .window, goal: goal,
                          chapters: chapters.map { PhotographyChapter(title: $0.title, text: $0.body) }, practice: practice, recipeID: nil,
                          audienceText: audience, preparationText: preparation + (cameraModels.isEmpty ? "\n作者未限定机型；相机操作仍以独立适配记录与当前模式为准。" : "\n作者声明机型：" + cameraModels.joined(separator: "、") + "；不代表官方实测。"), questionsText: commonQuestions,
                          reviewItems: reviewChecklist, cameraRecipe: recipe, originText: "\(author.name) · 创作者课程 V\(version) · 内容与机型说明为作者自报")
    }
}
struct CreatorCoursePayload: Codable, Equatable {
    var title = ""
    var summary = ""
    var goal = ""
    var audience = ""
    var preparation = ""
    var category = "实拍"
    var cameraModels: [String] = []
    var minutes = 10
    var chapters: [CreatorChapter] = [.init()]
    var practice: [String] = [""]
    var reviewChecklist: [String] = [""]
    var commonQuestions = ""
    var recipe: SavedCameraRecipe?
    var videoBackupID: String?
    var removeVideo = false
    var captionsVTT: String?
    var rightsConfirmed = false
    var version = 0

    init() {}
    init(course: CreatorCourse) {
        title = course.title; summary = course.summary; goal = course.goal; audience = course.audience
        preparation = course.preparation; category = course.category; cameraModels = course.cameraModels
        minutes = course.minutes; chapters = course.chapters; practice = course.practice; reviewChecklist = course.reviewChecklist
        commonQuestions = course.commonQuestions; recipe = course.recipe; captionsVTT = course.captionsVTT; version = course.version
    }
    var isReady: Bool {
        ![title, summary, goal, audience, preparation, commonQuestions].contains(where: { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) &&
        !chapters.isEmpty && chapters.allSatisfy { !$0.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !$0.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } &&
        !practice.isEmpty && practice.allSatisfy { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } &&
        !reviewChecklist.isEmpty && reviewChecklist.allSatisfy { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }
}
struct CreatorCourseDraft: Identifiable, Codable, Equatable {
    var id = UUID()
    var courseID: String?
    var value = CreatorCoursePayload()
}

struct PhotographyChallenge: Identifiable, Codable, Equatable {
    let id: String
    let author: CommunityUser
    let title: String
    let body: String
    let category: String
    let startsAt: Double
    let endsAt: Double
    let rules: [String]
    let reviewChecklist: [String]
    let courseID: String?
    let courseVersion: Int?
    let recipe: SavedCameraRecipe?
    let version: Int
    let createdAt: Double
    let status: String
    let featured: Bool
    let collaborators: [CommunityUser]
    let entryCount: Int
    let joined: Bool
    var isOpen: Bool { startsAt <= Date().timeIntervalSince1970 && Date().timeIntervalSince1970 <= endsAt }
}
struct ChallengePayload: Codable, Equatable {
    var title = ""
    var body = ""
    var category = "日常"
    var startsAt = Date().timeIntervalSince1970
    var endsAt = Date().addingTimeInterval(7 * 86400).timeIntervalSince1970
    var rules: [String] = [""]
    var reviewChecklist: [String] = [""]
    var courseID: String?
    var courseVersion: Int?
    var recipe: SavedCameraRecipe?
    var rightsConfirmed = false
    var version = 0
    init() {}
    init(challenge: PhotographyChallenge) {
        title = challenge.title; body = challenge.body; category = challenge.category
        startsAt = challenge.startsAt; endsAt = challenge.endsAt; rules = challenge.rules
        reviewChecklist = challenge.reviewChecklist; courseID = challenge.courseID; courseVersion = challenge.courseVersion; recipe = challenge.recipe; version = challenge.version
    }
    var isReady: Bool {
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && endsAt > startsAt &&
        !rules.isEmpty && rules.allSatisfy { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } &&
        !reviewChecklist.isEmpty && reviewChecklist.allSatisfy { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }
}
struct ChallengeDraft: Identifiable, Codable, Equatable {
    var id = UUID()
    var challengeID: String?
    var value = ChallengePayload()
}
struct ChallengeEntry: Identifiable, Codable {
    let id: String
    let post: CommunityPost
    let submittedAt: Double
    let canWithdraw: Bool
}
struct CreatorCollaboration: Identifiable, Codable {
    let id: String
    let challengeID: String
    let title: String
    let status: String
    let ownerID: String
    let targetID: String
    let canRespond: Bool
}

@MainActor
final class CreatorLearningLibrary: ObservableObject {
    static let shared = CreatorLearningLibrary()
    struct CachedCourse: Identifiable, Codable {
        let server: String
        let course: CreatorCourse
        let cachedAt: Date
        var id: String { server + ":" + course.studyID }
    }
    @Published private(set) var courses: [CachedCourse]
    @Published private(set) var courseDrafts: [CreatorCourseDraft]
    @Published private(set) var challengeDrafts: [ChallengeDraft]
    @Published private(set) var message: String?
    private let file: URL
    private struct Storage: Codable {
        var courses: [CachedCourse]
        var courseDrafts: [CreatorCourseDraft]
        var challengeDrafts: [ChallengeDraft]
    }
    init() {
        file = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("creator-learning.json")
        let saved = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Storage.self, from: $0) }
        courses = saved?.courses ?? []; courseDrafts = saved?.courseDrafts ?? []; challengeDrafts = saved?.challengeDrafts ?? []
    }
    func cache(_ course: CreatorCourse, server: String) throws {
        guard course.status == "approved" else { throw CameraError.message("只有审核通过的公开课程可加入离线学习资料。") }
        courses.removeAll { $0.server == server && $0.course.studyID == course.studyID }
        courses.insert(.init(server: server, course: course, cachedAt: Date()), at: 0)
        try persist()
    }
    func removeUnavailable(_ id: String, server: String) {
        courses.removeAll { $0.server == server && $0.course.id == id }; save()
    }
    func saveDraft(_ value: CreatorCourseDraft) {
        if let index = courseDrafts.firstIndex(where: { $0.id == value.id }) { courseDrafts[index] = value }
        else { courseDrafts.insert(value, at: 0) }
        save()
    }
    func saveDraft(_ value: ChallengeDraft) {
        if let index = challengeDrafts.firstIndex(where: { $0.id == value.id }) { challengeDrafts[index] = value }
        else { challengeDrafts.insert(value, at: 0) }
        save()
    }
    func removeDraft(_ id: UUID) { courseDrafts.removeAll { $0.id == id }; challengeDrafts.removeAll { $0.id == id }; save() }
    private func save() { do { try persist(); message = nil } catch { message = error.localizedDescription } }
    private func persist() throws { try JSONEncoder().encode(Storage(courses: courses, courseDrafts: courseDrafts, challengeDrafts: challengeDrafts)).write(to: file, options: .atomic) }
}

struct CreatorCourseLibraryView: View {
    @ObserveInjection var inject

    @ObservedObject var camera: CameraStore
    var connect: () -> Void = { PhotographyNavigation.open("connection") }
    var openCamera: () -> Void = { PhotographyNavigation.open("camera") }
    var openAlbum: () -> Void = { PhotographyNavigation.open("album") }
    @ObservedObject private var service = CommunityService.shared
    @ObservedObject private var library = CreatorLearningLibrary.shared
    @State private var courses: [CreatorCourse] = []
    @State private var query = ""
    @State private var scope = "全部"
    @State private var loading = false
    @State private var more = false
    @State private var message: String?
    @State private var editing: CreatorCourseDraft?
    @State private var requestID = UUID()
    private var cached: [CreatorLearningLibrary.CachedCourse] { library.courses.filter { $0.server == service.serverAddress && (query.isEmpty || ($0.course.title + $0.course.summary).localizedCaseInsensitiveContains(query)) } }
    var body: some View {
        List {
            Section {
                Picker("课程来源", selection: $scope) { Text("全部").tag("全部"); Text("我的发布").tag("我的发布"); Text("离线资料").tag("离线资料") }
                NavigationLink("创作者协作与邀请") { CreatorCollaborationsView(camera: camera) }
                if let message { Text(message).font(.footnote).foregroundStyle(.secondary) }
            }
            if !library.courseDrafts.isEmpty {
                Section("本机课程草稿") {
                    ForEach(library.courseDrafts) { draft in
                        Button(draft.value.title.isEmpty ? "未命名课程" : draft.value.title) { editing = draft }
                            .swipeActions { Button("删除草稿", role: .destructive) { library.removeDraft(draft.id) } }
                    }
                }
            }
            if scope == "离线资料" {
                ForEach(cached) { item in courseLink(item.course, cached: true) }
            } else {
                ForEach(courses) { course in courseLink(course, cached: false) }
                if more { Button("加载更多课程") { Task { await load(reset: false) } }.disabled(loading) }
            }
            if loading { ProgressView() }
            if let error = library.message { Text(error).font(.footnote).foregroundStyle(.red) }
        }.navigationTitle("创作者课程").searchable(text: $query)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button { editing = CreatorCourseDraft() } label: { Image(systemName: "plus") } } }
            .task(id: scope + query + service.serverAddress) { if scope != "离线资料" { await load(reset: true) } }
            .refreshable { if scope != "离线资料" { await load(reset: true) } }
            .sheet(item: $editing) { draft in CreatorCourseComposer(draft: draft) { _ in Task { await load(reset: true) } } }
        .enableInjection()
    }
    private func courseLink(_ course: CreatorCourse, cached: Bool) -> some View {
        NavigationLink {
            CreatorCourseDetailView(course: course, camera: camera, cached: cached, connect: connect, openCamera: openCamera, openAlbum: openAlbum)
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                Text(course.title).font(.headline)
                Text(course.summary).font(.subheadline).foregroundStyle(.secondary).lineLimit(3)
                Text("\(course.author.name) · V\(course.version) · \(course.minutes) 分钟 · " + (cached ? "已缓存图文" : course.status == "approved" ? "公开课程" : "待审核 / 已下架"))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
    @MainActor private func load(reset: Bool) async {
        if !reset && loading { return }
        let ticket = UUID(); requestID = ticket; loading = true
        defer { if requestID == ticket { loading = false } }
        do {
            let items = try await service.creatorCourses(search: query, mine: scope == "我的发布", offset: reset ? 0 : courses.count)
            guard requestID == ticket, !Task.isCancelled else { return }
            if reset { courses = items } else { let ids = Set(courses.map(\.id)); courses += items.filter { !ids.contains($0.id) } }
            more = items.count == 30; message = nil
        } catch { if requestID == ticket { message = error.localizedDescription } }
    }
}

enum PhotographyNavigation {
    static let notification = Notification.Name("photography.navigation")
    static func open(_ destination: String) { DispatchQueue.main.async { NotificationCenter.default.post(name: notification, object: destination) } }
}

struct CreatorCourseDetailView: View {
    @ObserveInjection var inject

    @State var course: CreatorCourse
    @ObservedObject var camera: CameraStore
    @State var cached: Bool = false
    var connect: () -> Void = { PhotographyNavigation.open("connection") }
    var openCamera: () -> Void = { PhotographyNavigation.open("camera") }
    var openAlbum: () -> Void = { PhotographyNavigation.open("album") }
    @ObservedObject private var service = CommunityService.shared
    @ObservedObject private var cache = CreatorLearningLibrary.shared
    @ObservedObject private var learning = PhotographyLibrary.shared
    @Environment(\.dismiss) private var dismiss
    @State private var unavailable = false
    @State private var message: String?
    @State private var reason = ""
    @State private var editing: CreatorCourseDraft?
    @State private var videoVisible = false
    var body: some View {
        VStack(spacing: 0) {
            if unavailable {
                ContentUnavailableView("课程已不可用", systemImage: "book.closed", description: Text(message ?? "请返回课程列表。"))
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    Text(cached ? "已缓存的课程图文 · V\(course.version)" : "在线课程 · V\(course.version)").font(.caption).foregroundStyle(.secondary)
                    if let message { Text(message).font(.caption) }
                    HStack {
                        if course.status == "approved" {
                            Button("缓存图文") { do { try cache.cache(course, server: service.serverAddress); cached = true; message = "本版本图文已缓存；视频需要单独缓存。" } catch { message = error.localizedDescription } }
                        }
                        if let video = course.video {
                            if video.status == "ready" && course.status == "approved" { Button("课程短视频与字幕") { videoVisible = true } }
                            else { Text(video.status == "queued" ? "课程视频等待处理" : video.status == "processing" ? "课程视频正在处理" : video.error ?? "视频待审核或暂不可用").font(.caption) }
                        }
                    }.font(.caption).buttonStyle(.bordered)
                }.padding(.horizontal, 16).padding(.vertical, 8)
                PhotographyCourseDetailView(course: course.localCourse, camera: camera, library: learning, connect: connect, openCamera: openCamera, openAlbum: openAlbum)
            }
        }
        .navigationTitle("创作者课程")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu("管理与反馈") {
                    if service.user?.id == course.author.id {
                        Button("编辑并生成新版本") { editing = CreatorCourseDraft(courseID: course.id, value: CreatorCoursePayload(course: course)) }
                        if course.video?.status == "failed" { Button("重试视频处理") { Task { do { try await service.retryCourseVideo(course.id); course = try await service.creatorCourse(course.id) } catch { message = error.localizedDescription } } } }
                        Button("删除课程", role: .destructive) { Task { do { try await service.removeCourse(course.id); dismiss() } catch { message = error.localizedDescription } } }
                    }
                    Button("刷新课程状态") { Task { await refresh() } }
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if !unavailable {
                HStack {
                    TextField("举报 / 申诉说明", text: $reason).textFieldStyle(.roundedBorder)
                    Button(service.user?.id == course.author.id ? "申诉" : "举报") {
                        Task {
                            do {
                                try await service.complain(.init(targetID: course.id, kind: "course", reason: reason), appeal: service.user?.id == course.author.id)
                                message = "已提交，可在账号中查看处理进度。"; reason = ""
                            } catch { message = error.localizedDescription }
                        }
                    }.disabled(reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }.padding(12).background(.regularMaterial)
            }
        }
        .task(id: service.serverAddress + course.id + String(course.version)) { await refresh() }
        .sheet(item: $editing) { draft in CreatorCourseComposer(draft: draft) { course = $0 } }
        .sheet(isPresented: $videoVisible) {
            NavigationStack { CreatorCourseVideoView(course: course).toolbar { ToolbarItem(placement: .cancellationAction) { Button("完成") { videoVisible = false } } } }
        }
        .enableInjection()
    }
    @MainActor private func refresh() async {
        do { course = try await service.creatorCourse(course.id, version: course.version); unavailable = false; message = nil }
        catch {
            message = error.localizedDescription
            if let failure = error as? CommunityHTTPError, failure.status == 404 {
                unavailable = true; videoVisible = false; cache.removeUnavailable(course.id, server: service.serverAddress)
            } else if cached { message = "当前使用缓存的课程资料。" + error.localizedDescription }
        }
    }
}

struct LearningCaption {
    let start: Double
    let end: Double
    let text: String
    static func parse(_ source: String) -> [LearningCaption] {
        func seconds(_ value: String) -> Double? {
            let parts = value.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".").split(separator: ":")
            let numbers = parts.compactMap { Double($0) }
            guard (2...3).contains(parts.count), numbers.count == parts.count, numbers.allSatisfy({ $0.isFinite && $0 >= 0 }) else { return nil }
            return numbers.reduce(0) { $0 * 60 + $1 }
        }
        return source.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n\n").compactMap { block in
            let lines = block.components(separatedBy: "\n")
            guard let index = lines.firstIndex(where: { $0.contains("-->") }) else { return nil }
            let timing = lines[index].components(separatedBy: "-->")
            guard timing.count == 2, let start = seconds(timing[0]), let end = seconds(String(timing[1].split(whereSeparator: \.isWhitespace).first ?? "")), end >= start else { return nil }
            return .init(start: start, end: end, text: lines.dropFirst(index + 1).joined(separator: "\n"))
        }
    }
}

struct CreatorCourseVideoView: View {
    @ObserveInjection var inject

    let course: CreatorCourse
    @ObservedObject private var service = CommunityService.shared
    @State private var player: AVPlayer?
    @State private var observer: Any?
    @State private var caption = ""
    @State private var cached = false
    @State private var loading = false
    @State private var message: String?
    var body: some View {
        VStack(spacing: 16) {
            if let player { VideoPlayer(player: player).frame(minHeight: 240) }
            Text(caption).font(.body).frame(maxWidth: .infinity, minHeight: 60).padding(.horizontal, 16)
            Text(cached ? "已缓存的视频与字幕" : "在线视频；字幕来自本课程作者").font(.caption).foregroundStyle(.secondary)
            if let video = course.video {
                Button(cached ? "重新核对本地视频" : "缓存本版本视频") {
                    Task {
                        loading = true; defer { loading = false }
                        do { let url = try await service.downloadCreatorVideo(video); try CreatorLearningLibrary.shared.cache(course, server: service.serverAddress); start(url); cached = true; message = "视频完整性已核对，字幕与课程版本一同保留。" }
                        catch { message = error.localizedDescription }
                    }
                }.buttonStyle(.bordered).disabled(loading)
            }
            if loading { ProgressView() }
            if let message { Text(message).font(.footnote).padding() }
            Spacer()
        }.navigationTitle(course.title)
            .task(id: course.video?.id) {
                guard let video = course.video else { return }
                do {
                    if let url = try await service.cachedCreatorVideo(video) { start(url); cached = true }
                    else if let url = service.creatorVideoURL(video) { start(url); cached = false }
                    else { message = "课程视频尚未准备完成。" }
                } catch { message = error.localizedDescription }
            }
            .onDisappear { stop() }
        .enableInjection()
    }
    private func start(_ url: URL) {
        stop()
        let next = AVPlayer(url: url)
        let captions = LearningCaption.parse(course.captionsVTT ?? "")
        player = next
        observer = next.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.15, preferredTimescale: 600), queue: .main) { time in
            caption = captions.first { $0.start <= time.seconds && time.seconds <= $0.end }?.text ?? ""
        }
    }
    private func stop() {
        player?.pause()
        if let observer { player?.removeTimeObserver(observer); self.observer = nil }
        player?.replaceCurrentItem(with: nil); player = nil
    }
}

struct LearningStringListEditor: View {
    @ObserveInjection var inject

    let title: String
    @Binding var values: [String]
    var body: some View {
        Section(title) {
            ForEach(values.indices, id: \.self) { index in
                HStack(alignment: .top) {
                    TextField(title, text: Binding(get: { values.indices.contains(index) ? values[index] : "" }, set: { if values.indices.contains(index) { values[index] = $0 } }), axis: .vertical)
                    Button { if values.indices.contains(index) { values.remove(at: index) } } label: { Image(systemName: "minus.circle") }.buttonStyle(.borderless)
                }
            }
            Button("添加一项") { values.append("") }.disabled(values.count >= 20)
        }
        .enableInjection()
    }
}

struct LearningRecipePicker: View {
    @ObserveInjection var inject

    @Binding var recipe: SavedCameraRecipe?
    @ObservedObject private var library = CameraRecipeLibrary.shared
    private var choices: [SavedCameraRecipe] {
        var values = library.recipes
        if let recipe, !values.contains(where: { $0.versionID == recipe.versionID }) { values.append(recipe) }
        return values
    }
    var body: some View {
        Picker("关联具体配方版本", selection: Binding(get: { recipe?.versionID ?? "" }, set: { id in recipe = choices.first { $0.versionID == id } })) {
            Text("无").tag("")
            ForEach(choices, id: \.versionID) { Text($0.name + " V\($0.version)").tag($0.versionID) }
        }
        .enableInjection()
    }
}

struct CreatorCourseComposer: View {
    @ObserveInjection var inject

    @State var draft: CreatorCourseDraft
    let saved: (CreatorCourse) -> Void
    @ObservedObject private var service = CommunityService.shared
    @ObservedObject private var library = CreatorLearningLibrary.shared
    @Environment(\.dismiss) private var dismiss
    @State private var backups: [PrivateMediaBackup] = []
    @State private var previewing = false
    @State private var importingCaption = false
    @State private var busy = false
    @State private var published = false
    @State private var message: String?
    private var videoBackups: [PrivateMediaBackup] { backups.filter { ["mp4", "mov", "m4v"].contains(URL(fileURLWithPath: $0.name).pathExtension.lowercased()) } }
    var body: some View {
        NavigationStack {
            Form {
                Section("课程目标与条件") {
                    TextField("课程标题", text: $draft.value.title)
                    TextField("课程简介", text: $draft.value.summary, axis: .vertical)
                    TextField("学完能够完成什么", text: $draft.value.goal, axis: .vertical)
                    TextField("适用对象与基础要求", text: $draft.value.audience, axis: .vertical)
                    TextField("器材、光线与准备条件", text: $draft.value.preparation, axis: .vertical)
                    Picker("课程分类", selection: $draft.value.category) { ForEach(["入门", "机型", "实拍", "配方与色彩", "复盘", "进阶"], id: \.self) { Text($0).tag($0) } }
                    TextField("适用机型，以逗号分隔", text: Binding(get: { draft.value.cameraModels.joined(separator: "，") }, set: { draft.value.cameraModels = $0.split(whereSeparator: { "，,、".contains($0) }).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty } }))
                    Stepper("预计学习 \(draft.value.minutes) 分钟", value: $draft.value.minutes, in: 1...600)
                }
                Section("操作步骤与示例说明") {
                    ForEach($draft.value.chapters) { $chapter in
                        VStack(alignment: .leading, spacing: 8) {
                            TextField("章节标题", text: $chapter.title)
                            TextField("具体操作、原因与示例对照", text: $chapter.body, axis: .vertical).lineLimit(4...12)
                            Button("移除此章节", role: .destructive) { draft.value.chapters.removeAll { $0.id == chapter.id } }
                        }.padding(.vertical, 6)
                    }
                    Button("添加章节") { draft.value.chapters.append(.init()) }.disabled(draft.value.chapters.count >= 30)
                }
                LearningStringListEditor(title: "拍摄练习", values: $draft.value.practice)
                LearningStringListEditor(title: "按目标复盘的检查项", values: $draft.value.reviewChecklist)
                Section("常见问题与建议参数") {
                    TextField("常见问题、原因和可执行的处理方法", text: $draft.value.commonQuestions, axis: .vertical).lineLimit(3...10)
                    LearningRecipePicker(recipe: $draft.value.recipe)
                    Text("课程参数保存为具体版本快照，应用时仍需经过机型、能力、前置准备与读回检查。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("短视频与时间字幕（可选）") {
                    Picker("已上传的本人视频", selection: Binding(get: { draft.value.videoBackupID ?? "" }, set: { draft.value.videoBackupID = $0.isEmpty ? nil : $0 })) {
                        Text("不添加新视频").tag("")
                        ForEach(videoBackups) { Text($0.name).tag($0.id) }
                    }
                    Button("刷新本人私有视频备份") { Task { await reloadBackups() } }
                    NavigationLink("先上传本人的课程视频") { UserDataSyncView() }
                    if draft.courseID != nil { Toggle("移除课程现有视频", isOn: $draft.value.removeVideo) }
                    Button("导入 UTF-8 VTT / SRT 字幕") { importingCaption = true }
                    if let captions = draft.value.captionsVTT { Text(captions).font(.caption).lineLimit(4); Text("已识别 \(LearningCaption.parse(captions).count) 段时间字幕").font(.caption) }
                    Text("选择视频代表授权将这个文件用于公开课程。服务端生成独立的浏览视频，去除容器元数据；原备份保留私有。短视频不超过十分钟，视频课程必须附时间字幕。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section {
                    Button("预览将公开的课程") { previewing = true }.disabled(!draft.value.isReady || busy)
                    Button("保存本机草稿") { library.saveDraft(draft); message = "课程草稿已保存在本机。" }
                    if let message { Text(message).font(.footnote) }
                    if busy { ProgressView() }
                }
            }.navigationTitle(draft.courseID == nil ? "创建课程" : "更新课程版本")
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("完成") { library.saveDraft(draft); dismiss() } } }
                .onChange(of: draft.value) { _, _ in if !published { library.saveDraft(draft) } }
                .onDisappear { if !published { library.saveDraft(draft) } }
                .task { await reloadBackups() }
                .fileImporter(isPresented: $importingCaption, allowedContentTypes: [.plainText, .data]) { result in
                    do {
                        let url = try result.get(); let access = url.startAccessingSecurityScopedResource()
                        defer { if access { url.stopAccessingSecurityScopedResource() } }
                        guard (try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) <= 1_000_000 else { throw CameraError.message("字幕文件过大。") }
                        let text = try String(contentsOf: url, encoding: .utf8)
                        guard !LearningCaption.parse(text).isEmpty else { throw CameraError.message("字幕没有可用的时间段，请检查 VTT / SRT 内容。") }
                        draft.value.captionsVTT = text
                    } catch { message = error.localizedDescription }
                }
                .sheet(isPresented: $previewing) {
                    NavigationStack {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 16) {
                                Text(draft.value.title).font(.title.bold()); Text(draft.value.summary)
                                LabeledContent("适用对象", value: draft.value.audience)
                                Text("目标：" + draft.value.goal); Text("准备：" + draft.value.preparation)
                                ForEach(draft.value.chapters) { chapter in Text(chapter.title).font(.headline); Text(chapter.body) }
                                Text("练习：\n" + draft.value.practice.joined(separator: "\n"))
                                Text("复盘：\n" + draft.value.reviewChecklist.joined(separator: "\n"))
                                Text("常见问题：" + draft.value.commonQuestions)
                                if let recipe = draft.value.recipe { RecipePublicPreview(recipe: recipe.publicSnapshot) }
                                if let backup = videoBackups.first(where: { $0.id == draft.value.videoBackupID }) { Text("公开课程将包含浏览视频：" + backup.name) }
                                Toggle("我有权分享本课程及所附资源，并允许在 App 内缓存学习", isOn: $draft.value.rightsConfirmed)
                                Text("内容为作者声明；提交后需审核。机型与教学建议不作为官方适配结论。")
                                    .font(.caption).foregroundStyle(.secondary)
                                Button("确认提交公开课程") { publish() }.buttonStyle(AppPrimaryButtonStyle())
                                    .disabled(busy || service.user == nil || !draft.value.rightsConfirmed || (draft.value.videoBackupID != nil && LearningCaption.parse(draft.value.captionsVTT ?? "").isEmpty))
                                if service.user == nil { NavigationLink("先登录社区账号") { CommunityAccountView() } }
                                if let message { Text(message).font(.footnote) }
                                if busy { ProgressView() }
                            }.padding(20)
                        }.navigationTitle("课程公开预览")
                            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("返回编辑") { previewing = false } } }
                    }
                }
        }
        .enableInjection()
    }
    @MainActor private func reloadBackups() async {
        guard service.user != nil else { return }
        do { backups = try await service.privateBackups() } catch { message = error.localizedDescription }
    }
    private func publish() {
        guard !busy else { return }; busy = true
        Task {
            defer { busy = false }
            do {
                let course = try await service.publishCourse(draft.value, id: draft.courseID)
                published = true; library.removeDraft(draft.id); saved(course); previewing = false; dismiss()
            } catch { message = error.localizedDescription; library.saveDraft(draft) }
        }
    }
}

struct PhotographyChallengesView: View {
    @ObserveInjection var inject

    @ObservedObject var camera: CameraStore
    @ObservedObject private var service = CommunityService.shared
    @ObservedObject private var library = CreatorLearningLibrary.shared
    @State private var items: [PhotographyChallenge] = []
    @State private var query = ""
    @State private var mine = false
    @State private var editing: ChallengeDraft?
    @State private var loading = false
    @State private var more = false
    @State private var message: String?
    @State private var requestID = UUID()
    var body: some View {
        List {
            Section {
                Toggle("只看本人主办与已接受的协作", isOn: $mine)
                NavigationLink("我的创作者协作邀请") { CreatorCollaborationsView(camera: camera) }
                if let message { Text(message).font(.footnote).foregroundStyle(.secondary) }
            }
            if !library.challengeDrafts.isEmpty {
                Section("本机专题草稿") {
                    ForEach(library.challengeDrafts) { draft in
                        Button(draft.value.title.isEmpty ? "未命名专题" : draft.value.title) { editing = draft }
                            .swipeActions { Button("删除草稿", role: .destructive) { library.removeDraft(draft.id) } }
                    }
                }
            }
            ForEach(items) { item in
                NavigationLink { PhotographyChallengeDetail(challenge: item, camera: camera) } label: {
                    VStack(alignment: .leading, spacing: 7) {
                        Text(item.title).font(.headline)
                        Text(item.body).font(.subheadline).foregroundStyle(.secondary).lineLimit(3)
                        Text(item.author.name + " · " + (item.status == "approved" ? item.isOpen ? "征集中" : "征集未开始或已结束" : "待审核 / 已下架") + " · \(item.entryCount) 项公开作品")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            if loading { ProgressView() }
            if more { Button("加载更多专题") { Task { await load(reset: false) } }.disabled(loading) }
        }.navigationTitle("摄影挑战与专题").searchable(text: $query)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button { editing = ChallengeDraft() } label: { Image(systemName: "plus") } } }
            .task(id: query + String(mine) + service.serverAddress) { await load(reset: true) }
            .refreshable { await load(reset: true) }
            .sheet(item: $editing) { draft in ChallengeComposer(draft: draft) { _ in Task { await load(reset: true) } } }
        .enableInjection()
    }
    @MainActor private func load(reset: Bool) async {
        if !reset && loading { return }
        let ticket = UUID(); requestID = ticket; loading = true
        defer { if requestID == ticket { loading = false } }
        do {
            let page = try await service.photographyChallenges(search: query, mine: mine, offset: reset ? 0 : items.count)
            guard requestID == ticket, !Task.isCancelled else { return }
            if reset { items = page } else { let ids = Set(items.map(\.id)); items += page.filter { !ids.contains($0.id) } }
            more = page.count == 30; message = nil
        } catch { if requestID == ticket { message = error.localizedDescription } }
    }
}

struct ChallengeComposer: View {
    @ObserveInjection var inject

    @State var draft: ChallengeDraft
    let saved: (PhotographyChallenge) -> Void
    @ObservedObject private var service = CommunityService.shared
    @ObservedObject private var library = CreatorLearningLibrary.shared
    @Environment(\.dismiss) private var dismiss
    @State private var courses: [CreatorCourse] = []
    @State private var previewing = false
    @State private var busy = false
    @State private var published = false
    @State private var message: String?
    var body: some View {
        NavigationStack {
            Form {
                Section("专题与作品征集") {
                    TextField("专题标题", text: $draft.value.title)
                    TextField("目标、拍摄条件与介绍", text: $draft.value.body, axis: .vertical).lineLimit(3...10)
                    Picker("场景", selection: $draft.value.category) { ForEach(["日常", "人像", "旅行", "街拍", "风景", "色彩", "进阶"], id: \.self) { Text($0).tag($0) } }
                    DatePicker("开始时间", selection: Binding(get: { Date(timeIntervalSince1970: draft.value.startsAt) }, set: { draft.value.startsAt = $0.timeIntervalSince1970 }))
                    DatePicker("截止时间", selection: Binding(get: { Date(timeIntervalSince1970: draft.value.endsAt) }, set: { draft.value.endsAt = $0.timeIntervalSince1970 }))
                }
                LearningStringListEditor(title: "投稿规则", values: $draft.value.rules)
                LearningStringListEditor(title: "参照目标的复盘清单", values: $draft.value.reviewChecklist)
                Section("关联课程与配方") {
                    LearningRecipePicker(recipe: $draft.value.recipe)
                    Picker("关联创作者课程", selection: Binding(get: { draft.value.courseID ?? "" }, set: { identifier in
                        draft.value.courseID = identifier.isEmpty ? nil : identifier
                        draft.value.courseVersion = courses.first(where: { $0.id == identifier })?.version
                    })) {
                        Text("无").tag("")
                        ForEach(courses) { Text($0.title + " V\($0.version)").tag($0.id) }
                        if let selected = draft.value.courseID, !courses.contains(where: { $0.id == selected }) { Text("已关联的课程" + (draft.value.courseVersion.map { " V\($0)" } ?? "")).tag(selected) }
                    }
                    Button("加载更多可关联课程") { Task { do { let page = try await service.creatorCourses(offset: courses.count); let ids = Set(courses.map(\.id)); courses += page.filter { !ids.contains($0.id) } } catch { message = error.localizedDescription } } }
                }
                Section {
                    Button("预览征集内容") { previewing = true }.disabled(!draft.value.isReady || busy)
                    Button("保存本机草稿") { library.saveDraft(draft); message = "专题草稿已保存。" }
                    if let message { Text(message).font(.footnote) }
                }
            }.navigationTitle(draft.challengeID == nil ? "创建专题" : "更新专题版本")
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("完成") { library.saveDraft(draft); dismiss() } } }
                .onChange(of: draft.value) { _, _ in if !published { library.saveDraft(draft) } }
                .onDisappear { if !published { library.saveDraft(draft) } }
                .task { do { courses = try await service.creatorCourses() } catch { message = error.localizedDescription } }
                .sheet(isPresented: $previewing) {
                    NavigationStack {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 18) {
                                Text(draft.value.title).font(.title.bold()); Text(draft.value.body)
                                Text("征集时间：" + Date(timeIntervalSince1970: draft.value.startsAt).formatted() + " 至 " + Date(timeIntervalSince1970: draft.value.endsAt).formatted())
                                Text("投稿规则\n" + draft.value.rules.joined(separator: "\n"))
                                Text("复盘清单\n" + draft.value.reviewChecklist.joined(separator: "\n"))
                                if let recipe = draft.value.recipe { RecipePublicPreview(recipe: recipe.publicSnapshot) }
                                Toggle("我有权公开本专题及资源，接受投稿由作品作者本人确认", isOn: $draft.value.rightsConfirmed)
                                Text("提交后进入审核；投稿关联具体作品版本。主办者不能代替参与者发布作品或授权。")
                                    .font(.caption).foregroundStyle(.secondary)
                                Button("确认提交专题") { publish() }.buttonStyle(AppPrimaryButtonStyle()).disabled(busy || service.user == nil || !draft.value.rightsConfirmed)
                                if service.user == nil { NavigationLink("先登录社区账号") { CommunityAccountView() } }
                                if busy { ProgressView() }
                                if let message { Text(message).font(.footnote) }
                            }.padding(20)
                        }.navigationTitle("专题公开预览")
                            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("返回编辑") { previewing = false } } }
                    }
                }
        }
        .enableInjection()
    }
    private func publish() {
        guard !busy else { return }; busy = true
        Task {
            defer { busy = false }
            do { let value = try await service.publishChallenge(draft.value, id: draft.challengeID); published = true; library.removeDraft(draft.id); saved(value); previewing = false; dismiss() }
            catch { message = error.localizedDescription; library.saveDraft(draft) }
        }
    }
}

struct PhotographyChallengeDetail: View {
    @ObserveInjection var inject

    @State var challenge: PhotographyChallenge
    @ObservedObject var camera: CameraStore
    @ObservedObject private var service = CommunityService.shared
    @ObservedObject private var learning = PhotographyLibrary.shared
    @Environment(\.dismiss) private var dismiss
    @State private var entries: [ChallengeEntry] = []
    @State private var more = false
    @State private var loading = false
    @State private var unavailable = false
    @State private var choosingPost = false
    @State private var editing: ChallengeDraft?
    @State private var inviting = false
    @State private var reason = ""
    @State private var message: String?
    private var canEdit: Bool { service.user?.id == challenge.author.id || challenge.collaborators.contains { $0.id == service.user?.id } }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if unavailable {
                    ContentUnavailableView("专题已不可用", systemImage: "photo.on.rectangle", description: Text(message ?? "请返回专题列表。"))
                } else {
                    challengeHeader
                    practiceRules
                    participationControls
                    entriesSection
                    managementControls
                }
                if loading { ProgressView() }
                if let message { Text(message).font(.footnote).foregroundStyle(.secondary) }
            }.padding(16)
        }.navigationTitle("专题详情")
            .task(id: challenge.id + service.serverAddress) { await reload() }
            .refreshable { await reload() }
            .sheet(isPresented: $choosingPost) { ChallengePostPicker(challenge: challenge) { Task { await reload() } } }
            .sheet(item: $editing) { draft in ChallengeComposer(draft: draft) { challenge = $0; Task { await reload() } } }
            .sheet(isPresented: $inviting) { CreatorInvitationView(challenge: challenge) }
        .enableInjection()
    }
    @MainActor private func reload() async {
        do { challenge = try await service.photographyChallenge(challenge.id); unavailable = false; await loadEntries(reset: true) }
        catch { message = error.localizedDescription; if let error = error as? CommunityHTTPError, error.status == 404 { unavailable = true } }
    }
    @MainActor private func loadEntries(reset: Bool) async {
        if !reset && loading { return }; loading = true; defer { loading = false }
        do {
            let page = try await service.challengeEntries(challenge.id, offset: reset ? 0 : entries.count)
            if reset { entries = page } else { let ids = Set(entries.map(\.id)); entries += page.filter { !ids.contains($0.id) } }
            more = page.count == 30; message = nil
        } catch { message = error.localizedDescription }
    }
    private var challengeHeader: some View {
        VStack(alignment: .leading, spacing: 18) {
                    Text(challenge.title).font(.largeTitle.bold())
                    Text(challenge.author.name + " · 主办者声明").font(.caption).foregroundStyle(.secondary)
                    if !challenge.collaborators.isEmpty { Text("已接受协作：" + challenge.collaborators.map(\.name).joined(separator: "、")).font(.caption) }
                    Text(challenge.body)
                    Text(challengeDates)
                        .font(.footnote)
                    Text(challenge.status == "approved" ? challenge.isOpen ? "征集中" : "未开始或已结束" : "待审核 / 已下架").font(.headline)
        }
    }
    private var practiceRules: some View {
        VStack(alignment: .leading, spacing: 18) {
                    AppCard {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("投稿规则").font(.headline)
                            ForEach(Array(challenge.rules.enumerated()), id: \.offset) { index, rule in Text("\(index + 1). " + rule) }
                            Text("参照目标复盘").font(.headline)
                            ForEach(Array(challenge.reviewChecklist.enumerated()), id: \.offset) { index, item in
                                let checked = learning.practiceIDs.contains("challenge:\(challenge.id):\(challenge.version).\(index)")
                                Button { learning.togglePractice("challenge:\(challenge.id):\(challenge.version)", index: index) } label: { Label(item, systemImage: checked ? "checkmark.circle.fill" : "circle").frame(maxWidth: .infinity, alignment: .leading) }.buttonStyle(.plain)
                            }
                        }
                    }
        }
    }
    private var participationControls: some View {
        VStack(alignment: .leading, spacing: 18) {
                    if let recipe = challenge.recipe { NavigationLink("查看专题配方、兼容性与参数差异") { SavedCameraRecipeDetail(recipe: recipe, camera: camera) } }
                    if let courseID = challenge.courseID { NavigationLink("学习专题关联课程") { CreatorCourseDestination(id: courseID, camera: camera, version: challenge.courseVersion) } }
                    HStack {
                        Button(challenge.joined ? "补充参赛作品" : "选择本人作品参加") { choosingPost = true }.buttonStyle(AppPrimaryButtonStyle())
                            .disabled(!challenge.isOpen || challenge.status != "approved" || service.user == nil)
                        Button("去拍摄练习") { PhotographyNavigation.open("camera") }.buttonStyle(.bordered)
                    }
                    if service.user == nil { NavigationLink("投稿前先登录账号") { CommunityAccountView() } }
                    Text("参赛作品由作者本人公开发布，关联提交时的作品版本；更新作品后不会替换已经提交的版本。")
                        .font(.caption).foregroundStyle(.secondary)
        }
    }
    private var entriesSection: some View {
        VStack(alignment: .leading, spacing: 18) {
                    Text("专题作品").font(.title3.bold())
                    ForEach(entries) { entry in
                        AppCard {
                            VStack(alignment: .leading, spacing: 10) {
                                NavigationLink(entry.post.title + " · V\(entry.post.version)") { CommunityPostDetail(post: entry.post, camera: camera) }
                                Text(submissionText(entry)).font(.caption).foregroundStyle(.secondary)
                                if entry.post.status == "pending" { Text("作品待审核，仅本人可见").font(.caption) }
                                if entry.canWithdraw { Button("撤回本次投稿", role: .destructive) { Task { do { try await service.withdrawChallenge(challenge.id, entry: entry); await reload() } catch { message = error.localizedDescription } } } }
                            }
                        }
                    }
                    if more { Button("加载更多作品") { Task { await loadEntries(reset: false) } }.disabled(loading) }
        }
    }
    private var managementControls: some View {
        VStack(alignment: .leading, spacing: 18) {
                    if canEdit { Button("编辑专题并生成新版本") { editing = ChallengeDraft(challengeID: challenge.id, value: ChallengePayload(challenge: challenge)) } }
                    if service.user?.id == challenge.author.id {
                        Button("邀请创作者共同编辑") { inviting = true }
                        Button("删除专题", role: .destructive) { Task { do { try await service.removeChallenge(challenge.id); dismiss() } catch { message = error.localizedDescription } } }
                    }
                    TextField("举报 / 申诉说明", text: $reason, axis: .vertical).textFieldStyle(.roundedBorder)
                    Button(service.user?.id == challenge.author.id ? "提交申诉" : "举报专题") {
                        Task { do { try await service.complain(.init(targetID: challenge.id, kind: "challenge", reason: reason), appeal: service.user?.id == challenge.author.id); reason = ""; message = "请求已提交，可在账号中查看处理进度。" } catch { message = error.localizedDescription } }
                    }.disabled(reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }
    private var challengeDates: String {
        let start = Date(timeIntervalSince1970: challenge.startsAt).formatted()
        let end = Date(timeIntervalSince1970: challenge.endsAt).formatted()
        return "征集时间：\(start) 至 \(end)"
    }
    private func submissionText(_ entry: ChallengeEntry) -> String {
        let date = Date(timeIntervalSince1970: entry.submittedAt).formatted()
        return "\(entry.post.author.name) · \(date)"
    }

}

struct CreatorCourseDestination: View {
    @ObserveInjection var inject

    let id: String
    @ObservedObject var camera: CameraStore
    var version: Int? = nil
    @State private var course: CreatorCourse?
    @State private var message: String?
    @State private var retry = UUID()
    var body: some View {
        Group {
            if let course { CreatorCourseDetailView(course: course, camera: camera) }
            else if let message { VStack(spacing: 16) { Text(message); Button("重试") { retry = UUID() } }.padding() }
            else { ProgressView("正在读取课程…") }
        }.task(id: id + String(version ?? 0) + retry.uuidString) {
            do { course = try await CommunityService.shared.creatorCourse(id, version: version); message = nil }
            catch { message = error.localizedDescription }
        }
        .enableInjection()
    }
}

struct PhotographyChallengeDestination: View {
    @ObserveInjection var inject

    let id: String
    @ObservedObject var camera: CameraStore
    @State private var challenge: PhotographyChallenge?
    @State private var message: String?
    @State private var retry = UUID()
    var body: some View {
        Group {
            if let challenge { PhotographyChallengeDetail(challenge: challenge, camera: camera) }
            else if let message { VStack(spacing: 16) { Text(message); Button("重试") { retry = UUID() } }.padding() }
            else { ProgressView("正在读取专题…") }
        }.task(id: id + retry.uuidString) {
            do { challenge = try await CommunityService.shared.photographyChallenge(id); message = nil }
            catch { message = error.localizedDescription }
        }
        .enableInjection()
    }
}

struct ChallengePostPicker: View {
    @ObserveInjection var inject

    let challenge: PhotographyChallenge
    let submitted: () -> Void
    @ObservedObject private var service = CommunityService.shared
    @Environment(\.dismiss) private var dismiss
    @State private var posts: [CommunityPost] = []
    @State private var more = false
    @State private var loading = false
    @State private var selected: CommunityPost?
    @State private var message: String?
    var body: some View {
        NavigationStack {
            List {
                Text("选择本人已经发布的作品；未审核的投稿在通过前仅本人可见。提交后保留所选版本。")
                    .font(.caption).foregroundStyle(.secondary)
                ForEach(posts) { post in
                    Button { selected = post } label: {
                        HStack {
                            VStack(alignment: .leading) { Text(post.title); Text("V\(post.version) · " + (post.status == "approved" ? "公开" : "待审核 / 已下架")).font(.caption) }
                            Spacer(); if selected?.id == post.id { Image(systemName: "checkmark.circle.fill") }
                        }
                    }.disabled(!["approved", "pending"].contains(post.status))
                }
                if more { Button("加载更多本人作品") { Task { await load(reset: false) } }.disabled(loading) }
                if posts.isEmpty && !loading { Text("还没有本人可投稿的作品。请先在社区发布作品，草稿不会自动上传。") }
                if let message { Text(message).font(.footnote) }
                if loading { ProgressView() }
                Button("提交所选作品版本") {
                    guard let selected, !loading else { return }; loading = true
                    Task { defer { loading = false }; do { try await service.submitChallenge(challenge.id, post: selected); submitted(); dismiss() } catch { message = error.localizedDescription } }
                }.disabled(selected == nil || loading)
            }.navigationTitle("选择参赛作品")
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
                .task { await load(reset: true) }
        }
        .enableInjection()
    }
    @MainActor private func load(reset: Bool) async {
        loading = true; defer { loading = false }
        do { let page = try await service.myCommunityPosts(offset: reset ? 0 : posts.count); if reset { posts = page } else { let ids = Set(posts.map(\.id)); posts += page.filter { !ids.contains($0.id) } }; more = page.count == 30 }
        catch { message = error.localizedDescription }
    }
}

struct CreatorInvitationView: View {
    @ObserveInjection var inject

    let challenge: PhotographyChallenge
    @ObservedObject private var service = CommunityService.shared
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var creators: [CommunityUser] = []
    @State private var busy = false
    @State private var message: String?
    var body: some View {
        NavigationStack {
            List {
                Text("对方接受邀请后才获得此专题的共同编辑权限。邀请不代表品牌合作或商业授权。")
                    .font(.caption).foregroundStyle(.secondary)
                TextField("搜索公开创作者名称（至少两字）", text: $query)
                Button("查找创作者") {
                    busy = true
                    Task { defer { busy = false }; do { creators = try await service.findCreators(query) } catch { message = error.localizedDescription } }
                }.disabled(query.trimmingCharacters(in: .whitespacesAndNewlines).count < 2 || busy)
                ForEach(creators) { creator in
                    HStack {
                        Text(creator.name); Spacer()
                        Button("邀请共同编辑") {
                            busy = true
                            Task { defer { busy = false }; do { try await service.inviteCreator(creator.id, challengeID: challenge.id); message = "已创建 App 内协作邀请，等待对方确认。" } catch { message = error.localizedDescription } }
                        }.disabled(busy)
                    }
                }
                if busy { ProgressView() }
                if let message { Text(message).font(.footnote) }
            }.navigationTitle("邀请创作者")
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("完成") { dismiss() } } }
        }
        .enableInjection()
    }
}

struct CreatorCollaborationsView: View {
    @ObserveInjection var inject

    @ObservedObject var camera: CameraStore
    @ObservedObject private var service = CommunityService.shared
    @State private var invitations: [CreatorCollaboration] = []
    @State private var message: String?
    @State private var loading = false
    var body: some View {
        List {
            ForEach(invitations) { invitation in
                VStack(alignment: .leading, spacing: 10) {
                    Text(invitation.title).font(.headline)
                    Text(["pending": "等待本人确认", "accepted": "已接受协作", "declined": "已拒绝 / 已退出"][invitation.status] ?? invitation.status).font(.caption)
                    if invitation.canRespond {
                        HStack {
                            if invitation.status != "accepted" { Button("接受邀请") { respond(invitation, accepted: true) } }
                            Button(invitation.status == "accepted" ? "退出协作" : "拒绝邀请", role: .destructive) { respond(invitation, accepted: false) }
                        }
                    }
                    if invitation.status == "accepted" || !invitation.canRespond { NavigationLink("打开协作专题") { PhotographyChallengeDestination(id: invitation.challengeID, camera: camera) } }
                }
            }
            if invitations.isEmpty && !loading { Text("没有协作邀请。主办者可以在专题详情发出邀请，受邀者须主动接受。") }
            if loading { ProgressView() }
            if let message { Text(message).font(.footnote) }
            if service.user == nil { NavigationLink("先登录社区账号") { CommunityAccountView() } }
        }.navigationTitle("创作者协作")
            .task(id: service.user?.id) { await reload() }
            .refreshable { await reload() }
        .enableInjection()
    }
    private func respond(_ invitation: CreatorCollaboration, accepted: Bool) {
        guard !loading else { return }; loading = true
        Task { defer { loading = false }; do { try await service.respondToCollaboration(invitation.id, accepted: accepted); invitations = try await service.creatorCollaborations() } catch { message = error.localizedDescription } }
    }
    @MainActor private func reload() async {
        guard service.user != nil else { return }; loading = true; defer { loading = false }
        do { invitations = try await service.creatorCollaborations(); message = nil } catch { message = error.localizedDescription }
    }
}

struct PhotographyLearningPath: Identifiable {
    let id: String
    let title: String
    let goal: String
    let courseIDs: [String]
    static let catalog = [
        PhotographyLearningPath(id: "first-session", title: "第一次独立完成拍摄", goal: "连接、理解曝光与白平衡，再为作品留下复盘。", courseIDs: ["camera-basics", "exposure", "white-balance", "review"]),
        PhotographyLearningPath(id: "portrait", title: "从窗光人像到成片", goal: "观察光线、完成配方比较并导出独立成片。", courseIDs: ["exposure", "window-portrait", "advanced-color-workflow", "review"]),
        PhotographyLearningPath(id: "travel-night", title: "旅行与夜景进阶练习", goal: "为同一场景组织画面、比较拖影与高光，并复盘调整。", courseIDs: ["travel", "advanced-long-exposure", "review"])
    ]
}

struct PhotographyLearningPathsView: View {
    @ObserveInjection var inject

    @ObservedObject var camera: CameraStore
    @ObservedObject private var library = PhotographyLibrary.shared
    var connect: () -> Void = { PhotographyNavigation.open("connection") }
    var openCamera: () -> Void = { PhotographyNavigation.open("camera") }
    var openAlbum: () -> Void = { PhotographyNavigation.open("album") }
    var body: some View {
        List {
            ForEach(PhotographyLearningPath.catalog) { path in
                Section {
                    Text(path.goal).font(.subheadline).foregroundStyle(.secondary)
                    let completed = path.courseIDs.filter { library.completedIDs.contains($0) }.count
                    ProgressView(value: Double(completed), total: Double(path.courseIDs.count))
                    Text("已完成 \(completed) / \(path.courseIDs.count) 节；可按本人基础自由进入任一节。")
                        .font(.caption).foregroundStyle(.secondary)
                    ForEach(Array(path.courseIDs.enumerated()), id: \.offset) { index, id in
                        if let course = library.courses.first(where: { $0.id == id }) {
                            NavigationLink {
                                PhotographyCourseDetailView(course: course, camera: camera, library: library, connect: connect, openCamera: openCamera, openAlbum: openAlbum)
                            } label: { Label("\(index + 1). " + course.title, systemImage: library.completedIDs.contains(id) ? "checkmark.circle.fill" : course.symbol) }
                        }
                    }
                } header: { Text(path.title) }
            }
            Section("专题与创作者") {
                NavigationLink("选择摄影挑战并提交本人作品") { PhotographyChallengesView(camera: camera) }
                NavigationLink("学习创作者课程") { CreatorCourseLibraryView(camera: camera, connect: connect, openCamera: openCamera, openAlbum: openAlbum) }
            }
        }.navigationTitle("学习路径")
        .enableInjection()
    }
}

extension PhotographyCourse {
    static let advancedCatalog: [PhotographyCourse] = [
        PhotographyCourse(id: "advanced-long-exposure", title: "让夜晚的运动留下轨迹", subtitle: "稳定机位、快门变化与高光复盘", category: "进阶", minutes: 15, symbol: "moon.stars", scene: .street,
            goal: "在同一机位拍出运动轨迹不同的两张夜景，并记录每次改变的参数。",
            chapters: [
                .init(title: "先明确画面中哪些部分应该清晰", text: "选择有固定景物和运动主体的场景，稳定相机，先拍一张基准照片。对比固定景物的边缘与运动轨迹，分别判断相机晃动和主体运动。"),
                .init(title: "只改变一项，观察相机实际组合", text: "记录当前光圈、快门、ISO 与曝光补偿。在当前模式允许的范围内选择较长的快门，再检查相机读回值；如果模式联动改变其他参数，也记下来。App 不会替你暗中更换拍摄模式或 Auto ISO。"),
                .init(title: "核对轨迹、高光和结果归属", text: "遥控拍摄命令只提交一次。出现结果待确认时，先在相机或相册核对，不反复点击快门。下载原片后放大检查固定景物，再比较运动轨迹和灯光层次，选择下一次只调整的一项。")
            ], practice: ["使用稳定机位拍一张基准照片，记录可读曝光参数", "主动改变快门并再次拍摄，核对读回值", "选两张本地原片，记录固定景物和运动轨迹的差异", "检查亮部层次并写下下一次只改变的一项"], recipeID: nil,
            audienceText: "已经了解曝光三要素，能够在机身选择拍摄模式的用户。",
            preparationText: "具备固定景物和运动主体的夜景、稳定支撑与可互通的相机网络。快门、光圈和 ISO 以当前机身模式实际开放的能力为准。",
            questionsText: "拖影与整体模糊要分开判断：运动主体留下轨迹可能符合目标，而固定景物也模糊时应先检查相机稳定性与对焦。高光过亮时比较实际参数和光线变化，不仅归因于配方。",
            reviewItems: ["固定景物达到本人要求的清晰度", "运动轨迹符合最初设定的表达目标", "可读参数与本人的调整记录能够对应", "下次的调整是一项具体动作"]),
        PhotographyCourse(id: "advanced-color-workflow", title: "把同一场景的色彩比较做完整", subtitle: "机内配方、手机 LUT 与原片分离", category: "进阶", minutes: 14, symbol: "camera.filters", scene: .window,
            goal: "区分机内参数、监看效果和手机处理副本，并为一次色彩比较保留具体版本。",
            chapters: [
                .init(title: "让光线和设置成为可比较的条件", text: "固定场景、机位和光源，记录白平衡、曝光以及机身已有的白平衡偏移。选择配方前阅读适用机型、参数和槽位准备说明。作者自报、设备能力返回和真机验证是不同来源。"),
                .init(title: "明确哪些变化发生在相机，哪些只发生在手机", text: "机内配方的应用会逐项写入并读回参数；监看 LUT 只影响手机预览。下载原片后再进入手机暗房，选择符合照片输入的 LUT，比较强度和原片。普通照片不能直接当作某种 Log 输入。"),
                .init(title: "为可以复盘的成片保留原片和编辑记录", text: "导出新的成片副本，保留原文件，确认尺寸、格式和保存结果。查看处理记录中的 LUT、强度和其他设置。RAW 暗房须使用系统支持的真实解码，不把嵌入 JPEG 预览当作 RAW 冲洗。")
            ], practice: ["阅读配方前置条件并确认本次将修改的字段", "为同一场景保留一张未处理的本地原片", "在手机暗房比较两个强度并另存成片", "在素材记录里写下原片、配方版本与后期处理说明"], recipeID: nil,
            audienceText: "已经完成一次连接、下载和参数查看，希望认真比较色彩的用户。",
            preparationText: "稳定光线与固定机位；至少一张可读取的本地照片。使用本人有权导入的 LUT，并依据作者说明核对输入色域和曲线。",
            questionsText: "相机画面、手机预览和导出看起来不同时，先检查它们是否使用相同素材、LUT、强度与输入条件。不同显示设备和 RAW 解码版本也可能影响呈现，不能仅凭风格名称认定颜色等效。",
            reviewItems: ["机内设置、监看配置和处理副本有明确区分", "原片独立保留且没有被导出覆盖", "已记录可追溯的配方版本与后期说明", "没有把作者声明或预览效果当成已验证的机身结果"])
    ]
}

struct ModerationLearningPreview: View {
    @ObserveInjection var inject

    let item: ModerationItem
    let token: String
    @ObservedObject private var service = CommunityService.shared
    @Environment(\.dismiss) private var dismiss
    @State private var course: CreatorCourse?
    @State private var challenge: PhotographyChallenge?
    @State private var player: AVPlayer?
    @State private var temporaryVideo: URL?
    @State private var loading = false
    @State private var message: String?
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let course {
                        Text(course.title).font(.title.bold())
                        Text(course.author.name + " · V\(course.version)")
                        Text(course.summary); Text("目标：" + course.goal)
                        Text("适用对象：" + course.audience); Text("准备条件：" + course.preparation)
                        ForEach(course.chapters) { chapter in Text(chapter.title).font(.headline); Text(chapter.body) }
                        Text("练习：\n" + course.practice.joined(separator: "\n"))
                        Text("复盘检查：\n" + course.reviewChecklist.joined(separator: "\n"))
                        Text("常见问题：" + course.commonQuestions)
                        if let recipe = course.recipe { Text("建议配方：" + recipe.name + " V\(recipe.version)"); Text(recipe.summary) }
                        if let video = course.video {
                            Text(video.status == "ready" ? "视频处理已完成" : video.error ?? "视频尚在处理").font(.footnote)
                            Text("时间字幕：\n" + (course.captionsVTT ?? "未提供")).font(.caption).textSelection(.enabled)
                            Button("读取并播放审核视频") {
                                loading = true
                                Task {
                                    defer { loading = false }
                                    do {
                                        let url = try await service.moderationVideo(video, token: token)
                                        clearVideo(); temporaryVideo = url; player = AVPlayer(url: url)
                                    } catch { message = error.localizedDescription }
                                }
                            }.disabled(loading || video.status != "ready")
                            if let player { VideoPlayer(player: player).frame(height: 260) }
                        }
                    }
                    if let challenge {
                        Text(challenge.title).font(.title.bold()); Text(challenge.author.name)
                        Text(challenge.body)
                        Text("征集时间：" + Date(timeIntervalSince1970: challenge.startsAt).formatted() + " 至 " + Date(timeIntervalSince1970: challenge.endsAt).formatted())
                        Text("投稿规则：\n" + challenge.rules.joined(separator: "\n"))
                        Text("检查清单：\n" + challenge.reviewChecklist.joined(separator: "\n"))
                        if let recipe = challenge.recipe { Text("建议配方：" + recipe.name + " V\(recipe.version)"); Text(recipe.summary) }
                        Text("已接受协作：" + challenge.collaborators.map(\.name).joined(separator: "、"))
                    }
                    if loading { ProgressView() }
                    if let message { Text(message).font(.footnote).foregroundStyle(.red) }
                }.padding(20)
            }.navigationTitle("审核预览")
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("完成") { dismiss() } } }
                .task(id: item.id) {
                    loading = true; defer { loading = false }
                    do {
                        if item.kind == "courses" { course = try await service.moderationCourse(item.id, token: token) }
                        else if item.kind == "challenges" { challenge = try await service.moderationChallenge(item.id, token: token) }
                    } catch { message = error.localizedDescription }
                }
                .onDisappear { clearVideo() }
        }
        .enableInjection()
    }
    private func clearVideo() {
        player?.pause(); player?.replaceCurrentItem(with: nil); player = nil
        if let temporaryVideo { try? FileManager.default.removeItem(at: temporaryVideo); self.temporaryVideo = nil }
    }
}
