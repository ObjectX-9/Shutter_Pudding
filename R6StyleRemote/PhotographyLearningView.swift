import SwiftUI
import AVKit
import UniformTypeIdentifiers

struct PhotographyLearningContent: View {
    @ObserveInjection var inject

    @ObservedObject var camera: CameraStore
    @ObservedObject var library: PhotographyLibrary
    let connect: () -> Void
    let openCamera: () -> Void
    let openAlbum: () -> Void
    @State private var category = "全部"

    private var courses: [PhotographyCourse] {
        library.courses.filter { category == "全部" || $0.category == category }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            AppCard {
                VStack(alignment: .leading, spacing: 18) {
                    HStack {
                        Label("今天，也进步一点点", systemImage: "sparkles")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                        Text("图文课程")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(AppStyle.inset, in: Capsule())
                    }
                    Text("把「想拍好」\n变成一次小练习。")
                        .font(.title.weight(.heavy))
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Text("\(library.completedCount)")
                            .font(.system(.largeTitle, design: .rounded, weight: .heavy).monospacedDigit())
                        Text("/ \(library.courses.count) 节已学习")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                        Label("\(library.practiceIDs.count) 项练习", systemImage: "checkmark.circle")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    ProgressView(value: Double(library.completedCount), total: Double(library.courses.count))
                        .tint(.primary)
                    Text("学习进度、练习与笔记保存在本机。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            AppCard {
                VStack(alignment: .leading, spacing: 14) {
                    NavigationLink("按目标选择进阶学习路径") { PhotographyLearningPathsView(camera: camera, connect: connect, openCamera: openCamera, openAlbum: openAlbum) }
                    NavigationLink("创作者图文与视频课程") { CreatorCourseLibraryView(camera: camera, connect: connect, openCamera: openCamera, openAlbum: openAlbum) }
                    NavigationLink("摄影挑战与专题征集") { PhotographyChallengesView(camera: camera) }
                }
            }
            if let last = library.lastCourseID, last.hasPrefix("creator:"), let id = last.split(separator: ":").dropFirst().first {
                NavigationLink("继续最近的创作者课程") { CreatorCourseDestination(id: String(id), camera: camera, version: last.split(separator: ":").last.flatMap { Int($0) }) }
            }
            if let course = library.resumeCourse {
                NavigationLink {
                    courseDetail(course)
                } label: {
                    AppCard {
                        HStack(spacing: 14) {
                            Image(systemName: course.symbol)
                                .font(.title2)
                                .frame(width: 56, height: 56)
                                .background(AppStyle.inset, in: RoundedRectangle(cornerRadius: 18))
                            VStack(alignment: .leading, spacing: 6) {
                                Text(library.lastCourseID == nil ? "从这里开始" : "继续学习")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Text(course.title).font(.headline.weight(.bold))
                                Text("约 \(course.minutes) 分钟 · \(course.chapters.count) 个小节")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                            Image(systemName: "arrow.right")
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(AppStyle.surface)
                                .frame(width: 38, height: 38)
                                .background(Color.primary, in: Circle())
                        }
                    }
                }
                .buttonStyle(.plain)
            }
            PhotographyChips(options: ["全部", "入门", "机型", "实拍", "复盘", "进阶"], selection: $category)
            HStack {
                Text(category == "全部" ? "慢慢学会拍照" : "\(category)课程")
                    .font(.title2.weight(.heavy))
                Spacer(minLength: 0)
                Text("\(courses.count) 节课程")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            ForEach(courses) { course in
                NavigationLink {
                    courseDetail(course)
                } label: {
                    AppCard {
                        HStack(alignment: .center, spacing: 14) {
                            Image(systemName: course.symbol)
                                .font(.title2)
                                .frame(width: 54, height: 64)
                                .background(AppStyle.inset, in: RoundedRectangle(cornerRadius: 18))
                            VStack(alignment: .leading, spacing: 7) {
                                Text(course.title).font(.headline.weight(.bold))
                                Text(course.subtitle)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                HStack(spacing: 8) {
                                    Text(course.category)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 3)
                                        .background(AppStyle.inset, in: Capsule())
                                    Text("约 \(course.minutes) 分钟")
                                    Text("\(course.chapters.count) 小节")
                                }
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                            Image(systemName: library.completedIDs.contains(course.id) ? "checkmark.circle.fill" : "chevron.right")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(library.completedIDs.contains(course.id) ? Color.primary : Color.secondary)
                        }
                    }
                }
                .buttonStyle(.plain)
            }
            AppCard {
                VStack(alignment: .leading, spacing: 20) {
                    Text("让每次拍摄都有一点收获")
                        .font(.title3.weight(.heavy))
                    practiceGuide("01", title: "先观察，再按快门", subtitle: "找光线、看背景，确定想表达什么。")
                    practiceGuide("02", title: "一次，只改变一件事", subtitle: "同一场景做对照，才更容易理解差别。")
                    practiceGuide("03", title: "拍完，留下一句复盘", subtitle: "结合画面与参数，给下一次一个方向。")
                    HStack(spacing: 12) {
                        Button(action: openCamera) {
                            Label("去拍摄", systemImage: "camera")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(AppPrimaryButtonStyle())
                        Button(action: openAlbum) {
                            Label("去复盘", systemImage: "photo")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity, minHeight: 50)
                                .background(AppStyle.inset, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .enableInjection()
    }

    private func courseDetail(_ course: PhotographyCourse) -> some View {
        PhotographyCourseDetailView(course: course, camera: camera, library: library,
                                    connect: connect, openCamera: openCamera, openAlbum: openAlbum)
    }

    private func practiceGuide(_ number: String, title: String, subtitle: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Text(number)
                .font(.headline.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 30)
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.subheadline.weight(.bold))
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

struct PhotographyCourseDetailView: View {
    @ObserveInjection var inject

    let course: PhotographyCourse
    @ObservedObject var camera: CameraStore
    @ObservedObject var library: PhotographyLibrary
    let connect: () -> Void
    let openCamera: () -> Void
    let openAlbum: () -> Void
    @State private var note = ""

    private var completedPractice: Int {
        course.practice.indices.filter { library.practiceIDs.contains("\(course.id).\($0)") }.count
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                PhotographyCover(scene: course.scene, height: 200)
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 10) {
                        Text(course.category)
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(AppStyle.inset, in: Capsule())
                        Text("约 \(course.minutes) 分钟 · \(course.chapters.count) 小节")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Text(course.title).font(.largeTitle.weight(.heavy))
                    Text(course.subtitle).font(.body).foregroundStyle(.secondary)
                    if let origin = course.originText { Text(origin).font(.caption).foregroundStyle(.secondary) }
                }
                AppCard {
                    VStack(alignment: .leading, spacing: 12) {
                        Label("这一课，学会什么", systemImage: "scope")
                            .font(.headline.weight(.bold))
                        Text(course.goal).font(.subheadline).lineSpacing(5)
                    }
                }
                ForEach(Array(course.chapters.enumerated()), id: \.offset) { index, chapter in
                    AppCard {
                        VStack(alignment: .leading, spacing: 16) {
                            HStack(alignment: .top, spacing: 12) {
                                Text(String(format: "%02d", index + 1))
                                    .font(.subheadline.weight(.bold).monospacedDigit())
                                    .foregroundStyle(AppStyle.surface)
                                    .frame(width: 34, height: 34)
                                    .background(Color.primary, in: RoundedRectangle(cornerRadius: 12))
                                Text(chapter.title).font(.title3.weight(.bold))
                            }
                            Text(chapter.text)
                                .font(.body)
                                .foregroundStyle(.secondary)
                                .lineSpacing(7)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                AppCard {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("适用条件与准备").font(.headline)
                        if let audience = course.audienceText { LabeledContent("适用对象", value: audience) }
                        Text(course.preparation)
                        Text("常见问题").font(.headline)
                        Text(course.commonQuestion).foregroundStyle(.secondary)
                        Label(course.originText == nil ? "内置图文 · 可离线阅读" : "创作者图文 · 可选择缓存", systemImage: "arrow.down.circle").font(.caption)
                    }
                }
                CourseVideoAttachmentView(courseID: course.id)
                practiceCard
                CoursePracticeWorks(course: course, transfers: camera.transfers)
                if let reviewItems = course.reviewItems, !reviewItems.isEmpty {
                    AppCard {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("复盘检查清单").font(.headline)
                            ForEach(Array(reviewItems.enumerated()), id: \.offset) { index, item in
                                let checked = library.practiceIDs.contains("\(course.id).review.\(index)")
                                Button { library.togglePractice(course.id + ".review", index: index) } label: {
                                    Label(item, systemImage: checked ? "checkmark.circle.fill" : "circle").frame(maxWidth: .infinity, alignment: .leading)
                                }.buttonStyle(.plain)
                            }
                            Text("按实际画面与目标自行复盘；不会凭参数自动评定作品优劣。")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                if let recipe = course.cameraRecipe {
                    NavigationLink("查看课程建议参数、兼容性与实际差异") { SavedCameraRecipeDetail(recipe: recipe, camera: camera) }
                }
                if let recipeID = course.recipeID,
                   let entry = library.recipes.first(where: { $0.id == recipeID }) {
                    NavigationLink {
                        CommunityRecipeDetailView(entry: entry, camera: camera, library: library, connect: connect)
                    } label: {
                        AppCard {
                            HStack(spacing: 14) {
                                Image(systemName: "camera.filters")
                                    .font(.title2)
                                    .frame(width: 52, height: 52)
                                    .background(AppStyle.inset, in: RoundedRectangle(cornerRadius: 18))
                                VStack(alignment: .leading, spacing: 6) {
                                    Text("搭配这套配方试试").font(.caption).foregroundStyle(.secondary)
                                    Text(entry.title).font(.headline.weight(.bold))
                                    Text("\(entry.recipe.kelvin) K · \(Recipe.exposureLabel(entry.recipe.exposureThirds))")
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 0)
                                Image(systemName: "chevron.right").font(.caption.weight(.bold))
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }
                if let recipeID = course.recipeID, let example = library.recipes.first(where: { $0.id == recipeID }) {
                    NavigationLink("预览本课建议参数并主动应用") {
                        SavedCameraRecipeDetail(recipe: SavedCameraRecipe.make(example), camera: camera)
                    }
                }
                AppCard {
                    VStack(alignment: .leading, spacing: 14) {
                        Text("留给下一次的笔记").font(.title3.weight(.heavy))
                        Text("今天观察到了什么？下次想改变哪一点？")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextEditor(text: $note)
                            .font(.body)
                            .scrollContentBackground(.hidden)
                            .frame(minHeight: 120)
                            .padding(10)
                            .background(AppStyle.inset, in: RoundedRectangle(cornerRadius: 18))
                            .accessibilityLabel("这节课的拍摄笔记")
                        Text("自动保存在本机").font(.caption2).foregroundStyle(.secondary)
                    }
                }
                VStack(spacing: 14) {
                    Button { library.toggleCompleted(course.id) } label: {
                        Label(library.completedIDs.contains(course.id) ? "已学完 · 轻点重新学习" : "这节课，我学会了",
                              systemImage: library.completedIDs.contains(course.id) ? "checkmark.circle.fill" : "checkmark.circle")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(AppPrimaryButtonStyle())
                    HStack(spacing: 12) {
                        Button(action: openCamera) {
                            Label("打开相机练习", systemImage: "camera")
                                .font(.caption.weight(.semibold))
                                .frame(maxWidth: .infinity, minHeight: 48)
                                .background(AppStyle.inset, in: Capsule())
                        }
                        Button(action: openAlbum) {
                            Label("去相册复盘", systemImage: "photo")
                                .font(.caption.weight(.semibold))
                                .frame(maxWidth: .infinity, minHeight: 48)
                                .background(AppStyle.inset, in: Capsule())
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(16)
            .padding(.bottom, AppStyle.scrollBottomPadding)
        }
        .background(AppStyle.canvas)
        .navigationTitle("课程详情")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .onAppear {
            library.openCourse(course.id)
            note = library.notes[course.id] ?? ""
        }
        .onChange(of: note) { _, value in library.saveNote(value, for: course.id) }
        .enableInjection()
    }

    private var practiceCard: some View {
        AppCard {
            VStack(alignment: .leading, spacing: 20) {
                HStack {
                    Text("动手练一练").font(.title2.weight(.heavy))
                    Spacer(minLength: 0)
                    Text("\(completedPractice) / \(course.practice.count)")
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                ForEach(Array(course.practice.enumerated()), id: \.offset) { index, task in
                    let checked = library.practiceIDs.contains("\(course.id).\(index)")
                    Button { library.togglePractice(course.id, index: index) } label: {
                        HStack(alignment: .top, spacing: 12) {
                            Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                                .font(.title2)
                            Text(task).font(.subheadline).lineSpacing(5)
                            Spacer(minLength: 0)
                        }
                        .frame(minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityValue(checked ? "已完成" : "未完成")
                }
            }
        }
    }
}

private struct CoursePracticeWorks: View {
    @ObserveInjection var inject

    let course: PhotographyCourse
    @ObservedObject private var library = LocalPhotoLibrary.shared
    @State private var choosing = false
    @State private var selected: CameraPhoto?
    @StateObject private var album = CameraAlbumStore()
    @ObservedObject var transfers: CameraTransferStore
    private var works: [LocalPhotoRecord] { library.records.filter { $0.courseID == course.id } }
    var body: some View {
        AppCard {
            VStack(alignment: .leading, spacing: 14) {
                Text("练习作品与复盘").font(.title3.bold())
                Text("先选择本地作品，再核对参数。关联为本人确认，不自动判断作品优劣。")
                    .font(.caption).foregroundStyle(.secondary)
                ForEach(works) { record in
                    VStack(alignment: .leading, spacing: 10) {
                        Button(record.url.lastPathComponent) { album.attachLocal(works.map { CameraPhoto(url: $0.url) }); selected = CameraPhoto(url: record.url) }
                        Text(record.note.isEmpty ? "尚未填写复盘笔记" : record.note).font(.footnote)
                        NavigationLink("填写备注与关联配方") { LocalPhotoInfoEditor(url: record.url) }
                        Button("移出本课程") { var changed = record; changed.courseID = nil; changed.courseTitle = nil; changed.courseSource = nil; library.update(changed) }.font(.caption)
                    }
                }
                Button("选择我的练习作品") { choosing = true }
                if let error = library.error { Text(error).font(.caption).foregroundStyle(.red) }
            }
        }
        .sheet(isPresented: $choosing) {
            NavigationStack {
                List(library.records.filter { !CameraPhoto(url: $0.url).isVideo }) { record in
                    Button(record.url.lastPathComponent) {
                        var changed = record; changed.courseID = course.id; changed.courseTitle = course.title; changed.courseSource = course.id.hasPrefix("creator:") ? CommunityService.shared.serverAddress : nil; if library.update(changed) { choosing = false }
                    }
                }.navigationTitle("选择练习作品")
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { choosing = false } } }
            }
        }
        .fullScreenCover(item: $selected) { photo in CameraPhotoDetailView(photo: photo, album: album, transfers: transfers) }
        .enableInjection()
    }
}

extension PhotographyCourse {
    var preparation: String {
        if let preparationText { return preparationText }
        switch id {
        case "camera-basics": return "R6 二代与 iPhone；相机固件支持 CCAPI，准备相机显示的地址。相机遥控需本地网络权限。"
        case "window-portrait": return "人物、靠窗自然光与简单背景；镜头不限，先保持安全舒适的拍摄距离，避免混合灯光。"
        case "travel": return "任意镜头与步行可达的公共场景；注意光线方向和主体移动，不站在道路中拍摄。"
        case "white-balance": return "稳定日光或单一灯光，准备中性白色物体；固定机位与曝光。"
        case "review": return "至少一张可读取的本地照片；参数缺失时依靠画面观察，不推测镜头和配方。"
        default: return "任意可手动调节的相机、固定主体与稳定光线；最好使用三脚架并让背景与主体有距离。"
        }
    }
    var commonQuestion: String {
        if let questionsText { return questionsText }
        switch id {
        case "camera-basics": return "无法连接：检查同一网络、本地网络权限、相机屏幕的端口和 CCAPI 验证；证书变化需重新确认设备身份。"
        case "white-balance": return "固定色温仍偏色：检查是否混合光源、机身白平衡偏移与场景反射，不能只依据一个色温数值判断。"
        case "exposure": return "照片仍模糊：分别检查对焦位置、主体运动和手持晃动，单纯提高锐化无法恢复丢失的细节。"
        default: return "参数与示例相同但效果不同：先比较光线、主体和背景，再逐项调整设置；每次尽量只改变一个因素。"
        }
    }
}

private struct CourseMediaAttachment: Codable {
    var videoURL: URL
    var captions: String?
}

@MainActor
private final class CourseVideoStore: ObservableObject {
    struct Caption { let start: Double; let end: Double; let text: String }
    @Published var attachment: CourseMediaAttachment?
    @Published private(set) var caption = ""
    @Published private(set) var message: String?
    let player = AVPlayer()
    private var observer: Any?
    private var cues: [Caption] = []
    private let courseID: String
    init(courseID: String) {
        self.courseID = courseID
        attachment = UserDefaults.standard.data(forKey: "course.media." + courseID).flatMap { try? JSONDecoder().decode(CourseMediaAttachment.self, from: $0) }
    }
    func open() {
        guard let attachment, FileManager.default.fileExists(atPath: attachment.videoURL.path) else { return }
        player.replaceCurrentItem(with: AVPlayerItem(url: attachment.videoURL))
        cues = Self.parse(attachment.captions ?? "")
        if observer == nil {
            observer = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.2, preferredTimescale: 600), queue: .main) { [weak self] time in
                Task { @MainActor in guard let self else { return }; self.caption = self.cues.first { $0.start <= time.seconds && time.seconds <= $0.end }?.text ?? "" }
            }
        }
    }
    func stop() {
        player.pause(); player.replaceCurrentItem(with: nil)
        if let observer { player.removeTimeObserver(observer); self.observer = nil }
    }
    func importFile(_ url: URL, subtitle: Bool) throws {
        let access = url.startAccessingSecurityScopedResource(); defer { if access { url.stopAccessingSecurityScopedResource() } }
        if subtitle {
            guard (try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) < 1_000_000 else { throw CameraError.message("字幕文件过大。") }
            guard attachment != nil else { throw CameraError.message("请先导入本课视频。") }
            attachment?.captions = try String(contentsOf: url, encoding: .utf8)
        } else {
            let directory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("CourseMedia/" + UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let target = directory.appendingPathComponent(url.lastPathComponent)
            try FileManager.default.copyItem(at: url, to: target)
            attachment = CourseMediaAttachment(videoURL: target)
        }
        let data = try JSONEncoder().encode(attachment)
        UserDefaults.standard.set(data, forKey: "course.media." + courseID)
        stop(); open(); message = "本课媒体已缓存，可离线使用。"
    }
    func showError(_ error: Error) { message = error.localizedDescription }
    private static func parse(_ text: String) -> [Caption] {
        func seconds(_ input: String) -> Double? {
            let values = input.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".").split(separator: ":").compactMap { Double($0) }
            guard (2...3).contains(values.count) else { return nil }
            return values.reduce(0) { $0 * 60 + $1 }
        }
        return text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n\n").compactMap { block in
            let lines = block.components(separatedBy: "\n")
            guard let index = lines.firstIndex(where: { $0.contains("-->") }) else { return nil }
            let range = lines[index].components(separatedBy: "-->")
            guard range.count == 2, let start = seconds(range[0]), let end = seconds(String(range[1].split(separator: " ").first ?? "")), end >= start else { return nil }
            return Caption(start: start, end: end, text: lines.dropFirst(index + 1).joined(separator: "\n"))
        }
    }
}

private struct CourseVideoAttachmentView: View {
    @ObserveInjection var inject

    @StateObject private var store: CourseVideoStore
    @State private var importing = false
    @State private var subtitle = false
    init(courseID: String) { _store = StateObject(wrappedValue: CourseVideoStore(courseID: courseID)) }
    var body: some View {
        AppCard {
            DisclosureGroup("我的课程视频与字幕") {
                VStack(alignment: .leading, spacing: 12) {
                    if store.attachment != nil {
                        VideoPlayer(player: store.player).frame(height: 220)
                        Text(store.caption).font(.subheadline).frame(maxWidth: .infinity, minHeight: 40)
                            .accessibilityLabel("课程字幕：" + store.caption)
                        Text(store.attachment?.captions == nil ? "本地视频未附字幕，可导入 UTF-8 VTT / SRT。" : "本地视频与字幕 · 已缓存")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Button("导入本课教学视频") { subtitle = false; importing = true }
                    Button("导入 VTT / SRT 字幕") { subtitle = true; importing = true }.disabled(store.attachment == nil)
                    Text("添加本人有权使用的课程媒体；文件仅复制到本机，不上传社区。内置课程图文无需下载。")
                        .font(.caption).foregroundStyle(.secondary)
                    if let message = store.message { Text(message).font(.footnote) }
                }.padding(.top, 12)
            }
        }
        .onAppear { store.open() }
        .onDisappear { store.stop() }
        .fileImporter(isPresented: $importing, allowedContentTypes: subtitle ? [.plainText, .data] : [.movie]) { result in
            do { try store.importFile(result.get(), subtitle: subtitle) } catch { store.showError(error) }
        }
        .enableInjection()
    }
}
