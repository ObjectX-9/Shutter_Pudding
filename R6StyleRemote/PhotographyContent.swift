import SwiftUI

enum PhotographyScene: String, Codable, CaseIterable {
    case street, coast, window, forest, geometry
}

struct CommunityRecipe: Identifiable, Codable, Equatable {
    let id: String
    let title: String
    let summary: String
    let category: String
    let scene: PhotographyScene
    let recipe: Recipe
    let tags: [String]
    let tips: [String]
    let isDraft: Bool
    let order: Double

    var author: String { isDraft ? "我的灵感" : "布丁编辑部" }
}

struct PhotographyChapter: Identifiable {
    let title: String
    let text: String
    var id: String { title }
}

struct PhotographyCourse: Identifiable {
    let id: String
    let title: String
    let subtitle: String
    let category: String
    let minutes: Int
    let symbol: String
    let scene: PhotographyScene
    let goal: String
    let chapters: [PhotographyChapter]
    let practice: [String]
    let recipeID: String?
    var audienceText: String? = nil
    var preparationText: String? = nil
    var questionsText: String? = nil
    var reviewItems: [String]? = nil
    var cameraRecipe: SavedCameraRecipe? = nil
    var originText: String? = nil

    static let catalog: [PhotographyCourse] = [
        PhotographyCourse(
            id: "exposure", title: "先拍清楚，再谈氛围", subtitle: "认识光圈、快门与 ISO",
            category: "入门", minutes: 8, symbol: "sun.max", scene: .window,
            goal: "拍摄同一个物体，观察景深、运动和画面明暗的变化。",
            chapters: [
                .init(title: "光圈：决定多少，也决定虚实", text: "光圈影响进光量，也会影响景深。其他条件相近时，较小的光圈数值通常带来更浅的景深。先选一个前后有距离的场景，比只看参数更容易理解。"),
                .init(title: "快门：给动作留下多少时间", text: "快门时间越长，运动越容易留下拖影；越短，越容易凝固瞬间。观察主体是否在动，也留意手持时自己的晃动，不把所有模糊都归因于对焦。"),
                .init(title: "ISO：配合光线，而不是单独追求低值", text: "光线不足时，适当提高 ISO 有助于使用更短的快门。先保证拍到想要的瞬间，再比较噪点和细节。用 Av 或 P 模式开始，逐渐理解相机如何组合参数。")
            ],
            practice: ["固定主体与机位，比较两种光圈的背景变化", "拍摄一个移动物体，比较不同快门的拖影", "在相册记录两张照片的光圈、快门与 ISO"], recipeID: nil
        ),
        PhotographyCourse(
            id: "white-balance", title: "让白色回到白色", subtitle: "理解色温、白平衡与色彩",
            category: "入门", minutes: 6, symbol: "camera.filters", scene: .coast,
            goal: "在同一光源下比较自动白平衡与固定色温，找到自己喜欢的色彩起点。",
            chapters: [
                .init(title: "先观察光，不急着选择配方", text: "窗边日光、室内灯光和阴影中的光线可能有不同颜色。先找画面中本应接近中性的物体，观察它是否偏黄、偏蓝或偏绿。"),
                .init(title: "固定色温，才能公平地比较", text: "保持光线、构图和曝光相近，分别拍摄自动白平衡与固定 K 色温。调整色温是表达色彩的一种方式，合适的数值取决于现场光线，不存在适合所有场景的固定值。"),
                .init(title: "色温与偏移是两件事", text: "白平衡偏移是独立设置。本课配方默认沿用相机已有的偏移；需要写入时，应在配方中明确添加 BA / GM 目标并核对能力，比较色彩前应在机身核对它。换光源以后，再检查肤色和中性色是否仍然合适。")
            ],
            practice: ["同一场景拍摄自动白平衡与固定色温各一张", "核对机身上的白平衡偏移", "记录最喜欢的一张，以及当时的光线条件"], recipeID: "coast"
        ),
        PhotographyCourse(
            id: "camera-basics", title: "和你的相机熟悉起来", subtitle: "连接、配方与拍摄模式",
            category: "机型", minutes: 10, symbol: "camera", scene: .geometry,
            goal: "连上 R6 二代，读懂当前设置，并知道一次配方应用会改变什么。",
            chapters: [
                .init(title: "让手机与相机找到彼此", text: "在 R6 二代的通信菜单中，进入「高级连接 → Camera Control API」。让手机与相机连接到可互通的局域网，使用机身显示的完整地址，并允许 App 访问本地网络。"),
                .init(title: "先看当前值，再应用", text: "连接后查看照片风格、白平衡和曝光补偿。当前三套配方依赖用户定义 1–3 中预先导入的风格文件；选择槽位不等于上传了文件。应用前核对所需风格和槽位内容。"),
                .init(title: "模式限制，也是一种状态", text: "曝光补偿能否调整取决于当前模式。需要时使用 Av / P，或在 M 档使用 Auto ISO。App 不会替你暗中改变拨盘或 ISO；操作后以读回的机身值为准。")
            ],
            practice: ["完成连接并查看相机当前设置", "核对用户定义槽位中的风格文件", "应用一套配方，比较应用前后的读回值"], recipeID: "afternoon"
        ),
        PhotographyCourse(
            id: "window-portrait", title: "借一扇窗，拍好日常人像", subtitle: "柔光、背景与自然肤色",
            category: "实拍", minutes: 12, symbol: "person.crop.rectangle", scene: .window,
            goal: "用窗边自然光完成一组构图和曝光相近的人像练习。",
            chapters: [
                .init(title: "找一个光线舒服的位置", text: "让人物靠近窗边，先观察脸部明暗。转动人物或调整机位，比较正面光与侧面光的区别；避免只根据窗户的位置推断脸上的实际光线。"),
                .init(title: "让背景为人物留一点空间", text: "先移开明显干扰物，再观察头部后方是否有突出的边缘或杂物。尝试让人物与背景保持距离，关注眼睛是否清晰，构图里是否有自然的留白。"),
                .init(title: "先保留细节，再选择气氛", text: "观察皮肤和亮部是否仍有层次。配方只是起点；当光线变化时，重新判断白平衡与曝光。比较两张照片时尽量只改变一个设置。")
            ],
            practice: ["比较人物朝向不同光线的两张照片", "检查眼睛清晰度与背景边缘", "保留一张作品，写下对光线的观察"], recipeID: "soft-portrait"
        ),
        PhotographyCourse(
            id: "travel", title: "把路过，拍成值得回看的画面", subtitle: "旅行与街拍的观察练习",
            category: "实拍", minutes: 12, symbol: "map", scene: .street,
            goal: "在同一地点拍出环境、主体和细节三个层次。",
            chapters: [
                .init(title: "先停一下，找光线和关系", text: "观察哪一处更亮、主体从哪里经过、前景与背景如何呼应。先确定画面想表达什么，再决定站在哪里和什么时候按下快门。"),
                .init(title: "给同一个地方三种视角", text: "先拍一张交代环境的画面，再靠近主体，最后寻找局部细节。改变距离与机位，比始终站在一个位置更容易形成完整的记录。"),
                .init(title: "让颜色成为线索", text: "观察重复的颜色或形状，尽量减少不必要的干扰。固定一套色彩作为起点，光线变化时及时检查；人物和建筑不一定需要相同的曝光处理。")
            ],
            practice: ["在一个地点拍摄环境、主体和细节各一张", "找到一种重复的颜色或形状", "从三张照片里挑选一张，并写下选择原因"], recipeID: "afternoon"
        ),
        PhotographyCourse(
            id: "review", title: "读懂自己的上一张照片", subtitle: "用参数和观察完成复盘",
            category: "复盘", minutes: 6, symbol: "checklist", scene: .forest,
            goal: "为一张照片留下具体、可用于下次拍摄的复盘笔记。",
            chapters: [
                .init(title: "先问自己：想表达什么", text: "先看主体、光线和画面关系，判断照片有没有呈现你当时的感受。参数能解释拍摄条件，却不能独自决定照片好不好。"),
                .init(title: "分开看清晰度、曝光和色彩", text: "放大检查想要清晰的位置，再看亮部与暗部，最后看色彩是否符合表达。一次只记录一个最想改善的问题，避免把所有变化同时归因于配方。"),
                .init(title: "让下一次练习有一个明确动作", text: "结合焦距、光圈、快门与 ISO，写下一项下次会调整的动作。读取不到的参数保持未知；App 中的配方关联也不能代替对实际画面和机身操作的确认。")
            ],
            practice: ["选择一张照片，写下它的主体与表达", "结合可读参数找出一个具体问题", "写下一项下一次拍摄会尝试的改变"], recipeID: nil
        )
    ]
}

@MainActor
final class PhotographyLibrary: ObservableObject {
    static let shared = PhotographyLibrary()
    @Published private(set) var savedIDs: Set<String>
    @Published private(set) var likedIDs: Set<String>
    @Published private(set) var completedIDs: Set<String>
    @Published private(set) var practiceIDs: Set<String>
    @Published private(set) var lastCourseID: String?
    @Published private(set) var notes: [String: String]
    @Published private(set) var drafts: [CommunityRecipe]
    private let defaults = UserDefaults.standard

    init() {
        let storage = UserDefaults.standard
        savedIDs = Set(storage.stringArray(forKey: "photography.saved.v1") ?? [])
        likedIDs = Set(storage.stringArray(forKey: "photography.liked.v1") ?? [])
        completedIDs = Set(storage.stringArray(forKey: "photography.completed.v1") ?? [])
        practiceIDs = Set(storage.stringArray(forKey: "photography.practice.v1") ?? [])
        lastCourseID = storage.string(forKey: "photography.lastCourse.v1")
        notes = storage.dictionary(forKey: "photography.notes.v1") as? [String: String] ?? [:]
        drafts = storage.data(forKey: "photography.drafts.v1")
            .flatMap { try? JSONDecoder().decode([CommunityRecipe].self, from: $0) } ?? []
    }

    var recipes: [CommunityRecipe] { drafts + Self.examples }
    var courses: [PhotographyCourse] { PhotographyCourse.catalog + PhotographyCourse.advancedCatalog }
    var completedCount: Int { courses.filter { completedIDs.contains($0.id) }.count }
    var resumeCourse: PhotographyCourse? {
        if lastCourseID?.hasPrefix("creator:") == true { return nil }
        return courses.first { $0.id == lastCourseID } ?? courses.first
    }

    func mergeProgress(completed: [String], practice: [String], notes remoteNotes: [String: String]) {
        completedIDs.formUnion(completed); practiceIDs.formUnion(practice)
        for (id, note) in remoteNotes {
            if notes[id] == nil { notes[id] = note }
            else if notes[id] != note && !note.isEmpty && !(notes[id] ?? "").contains("\n\n云端笔记：\n" + note) { notes[id] = (notes[id] ?? "") + "\n\n云端笔记：\n" + note }
        }
        defaults.set(Array(completedIDs), forKey: "photography.completed.v1")
        defaults.set(Array(practiceIDs), forKey: "photography.practice.v1")
        defaults.set(notes, forKey: "photography.notes.v1")
    }

    func toggleSaved(_ id: String) {
        if savedIDs.contains(id) { savedIDs.remove(id) } else { savedIDs.insert(id) }
        defaults.set(Array(savedIDs), forKey: "photography.saved.v1")
    }

    func toggleLiked(_ id: String) {
        if likedIDs.contains(id) { likedIDs.remove(id) } else { likedIDs.insert(id) }
        defaults.set(Array(likedIDs), forKey: "photography.liked.v1")
    }

    func openCourse(_ id: String) {
        lastCourseID = id
        defaults.set(id, forKey: "photography.lastCourse.v1")
    }

    func toggleCompleted(_ id: String) {
        if completedIDs.contains(id) { completedIDs.remove(id) } else { completedIDs.insert(id) }
        defaults.set(Array(completedIDs), forKey: "photography.completed.v1")
    }

    func togglePractice(_ courseID: String, index: Int) {
        let id = "\(courseID).\(index)"
        if practiceIDs.contains(id) { practiceIDs.remove(id) } else { practiceIDs.insert(id) }
        defaults.set(Array(practiceIDs), forKey: "photography.practice.v1")
    }

    func saveNote(_ text: String, for id: String) {
        notes[id] = text
        defaults.set(notes, forKey: "photography.notes.v1")
    }

    func addDraft(title: String, summary: String, category: String, slot: StyleSlot, kelvin: Int, exposure: Int, scene: PhotographyScene) {
        let draft = CommunityRecipe(
            id: UUID().uuidString, title: title, summary: summary, category: category, scene: scene,
            recipe: Recipe(id: slot, kelvin: kelvin, exposureThirds: exposure),
            tags: [category, "我的配方"], tips: summary.isEmpty ? [] : [summary],
            isDraft: true, order: Date().timeIntervalSince1970
        )
        drafts.insert(draft, at: 0)
        if let data = try? JSONEncoder().encode(drafts) { defaults.set(data, forKey: "photography.drafts.v1") }
    }

    static let examples: [CommunityRecipe] = [
        .init(id: "afternoon", title: "街角的午后", summary: "暖一点、慢一点，把日常的光影留在画面里。",
              category: "街拍", scene: .street, recipe: Recipe(id: .nc, kelvin: 5500, exposureThirds: -1),
              tags: ["暖灰", "日光", "复古"], tips: ["寻找有明暗交界的街角，让光线成为构图的一部分。", "固定机位比较应用前后，留意高光和肤色。", "从 −1/3 EV 起步，按现场亮部情况调整。"], isDraft: false, order: 6),
        .init(id: "coast", title: "去海边，收集蓝色", summary: "让天空、海面和留白，一起安静下来。",
              category: "旅行", scene: .coast, recipe: Recipe(id: .cc, kelvin: 5600, exposureThirds: 0),
              tags: ["清透", "蓝调", "留白"], tips: ["让海平线保持稳定，尝试把它放在不同高度。", "观察天空和海面的亮度差，先保留想要的层次。", "阴影与日光的白平衡不同，换位置后重新观察。"], isDraft: false, order: 5),
        .init(id: "window", title: "窗边，刚刚好的光", summary: "一杯咖啡、一个角落，也值得认真记录。",
              category: "日常", scene: .window, recipe: Recipe(id: .nc, kelvin: 5500, exposureThirds: -1),
              tags: ["柔光", "生活", "低饱和"], tips: ["先关闭不需要的室内灯，减少混合光源。", "观察窗边物体的阴影，调整角度寻找层次。", "保留原片，比较暖色是否符合现场感受。"], isDraft: false, order: 4),
        .init(id: "forest", title: "山野有自己的绿色", summary: "走进自然，在绿色里找到不同的层次。",
              category: "风景", scene: .forest, recipe: Recipe(id: .ricoh, kelvin: 5200, exposureThirds: 0),
              tags: ["自然", "绿色", "鲜明"], tips: ["选择前景、中景和远景，让绿色有层次。", "观察叶片是否反光，避免只看整体饱和度。", "阴天与直射阳光的反差不同，按现场调整曝光。"], isDraft: false, order: 3),
        .init(id: "soft-portrait", title: "把温柔留给日常人像", summary: "简单背景与柔和光线，让人物自然地成为主角。",
              category: "人像", scene: .window, recipe: Recipe(id: .cc, kelvin: 5600, exposureThirds: 0),
              tags: ["肤色", "窗光", "自然"], tips: ["让人物面向柔和的光线，观察脸上的实际明暗。", "注意眼睛是否清晰，背景是否有干扰。", "配方只是起点，优先根据肤色和高光调整。"], isDraft: false, order: 2),
        .init(id: "geometry", title: "城市里的几何练习", summary: "让线条、形状和一点色彩，组成干净的画面。",
              category: "街拍", scene: .geometry, recipe: Recipe(id: .cc, kelvin: 5600, exposureThirds: 0),
              tags: ["建筑", "线条", "简洁"], tips: ["先观察重复的窗格与阴影，再选择取景范围。", "改变机位，留意边缘的倾斜和画面里的留白。", "尝试减去一个元素，让主体更明确。"], isDraft: false, order: 1)
    ]
}

struct PhotographyCover: View {
    @ObserveInjection var inject

    let scene: PhotographyScene
    var height: CGFloat = 180

    var body: some View {
        Canvas { context, size in
            func block(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, _ color: Color) {
                let rect = CGRect(x: x * size.width, y: y * size.height, width: width * size.width, height: height * size.height)
                context.fill(Path(rect), with: .color(color))
            }
            func polygon(_ points: [CGPoint], _ color: Color) {
                var path = Path()
                guard let first = points.first else { return }
                path.move(to: CGPoint(x: first.x * size.width, y: first.y * size.height))
                for point in points.dropFirst() {
                    path.addLine(to: CGPoint(x: point.x * size.width, y: point.y * size.height))
                }
                path.closeSubpath()
                context.fill(path, with: .color(color))
            }
            let cream = Color(red: 0.88, green: 0.85, blue: 0.76)
            let dark = Color(red: 0.25, green: 0.29, blue: 0.25)
            block(0, 0, 1, 1, cream)
            switch scene {
            case .street, .geometry:
                block(0, 0, 1, 0.7, Color(red: 0.69, green: 0.76, blue: 0.76))
                block(0, 0.08, 0.43, 0.76, Color(red: 0.71, green: 0.47, blue: 0.33))
                block(0.67, 0, 0.33, 0.84, cream)
                for row in 0..<3 {
                    for column in 0..<2 {
                        block(0.07 + CGFloat(column) * 0.19, 0.18 + CGFloat(row) * 0.2, 0.085, 0.12, dark.opacity(0.8))
                    }
                }
                block(0.74, 0.12, 0.17, 0.22, dark.opacity(0.7))
                block(0.74, 0.46, 0.17, 0.22, dark.opacity(0.7))
                polygon([.init(x: 0.4, y: 0.72), .init(x: 0.69, y: 0.72), .init(x: 0.92, y: 1), .init(x: 0.1, y: 1)], Color(red: 0.65, green: 0.63, blue: 0.55))
                polygon([.init(x: 0, y: 0.85), .init(x: 0.43, y: 0.57), .init(x: 0.43, y: 0.85), .init(x: 0.21, y: 1), .init(x: 0, y: 1)], dark.opacity(0.18))
            case .coast:
                block(0, 0, 1, 0.48, Color(red: 0.73, green: 0.82, blue: 0.83))
                block(0, 0.48, 1, 0.52, Color(red: 0.35, green: 0.56, blue: 0.63))
                polygon([.init(x: 0.4, y: 1), .init(x: 1, y: 0.59), .init(x: 1, y: 1)], cream)
                for line in 0..<4 {
                    block(0.08 + CGFloat(line) * 0.04, 0.58 + CGFloat(line) * 0.09, 0.28, 0.004, .white.opacity(0.35))
                }
                polygon([.init(x: 0.63, y: 0.57), .init(x: 0.63, y: 0.33), .init(x: 0.73, y: 0.57)], .white.opacity(0.85))
                block(0.6, 0.59, 0.16, 0.015, dark)
            case .window:
                block(0, 0, 1, 1, Color(red: 0.84, green: 0.79, blue: 0.67))
                block(0.52, 0, 0.37, 0.66, Color(red: 0.68, green: 0.77, blue: 0.73))
                block(0.69, 0, 0.018, 0.68, cream)
                block(0.5, 0.32, 0.41, 0.018, cream)
                polygon([.init(x: 0.52, y: 0.66), .init(x: 0.89, y: 0.66), .init(x: 0.5, y: 1), .init(x: 0.04, y: 1)], Color(red: 0.96, green: 0.92, blue: 0.8))
                block(0.12, 0.72, 0.56, 0.04, Color(red: 0.47, green: 0.36, blue: 0.25))
                block(0.18, 0.76, 0.025, 0.24, dark)
                block(0.59, 0.76, 0.025, 0.24, dark)
                let cup = CGRect(x: size.width * 0.34, y: size.height * 0.6, width: size.width * 0.1, height: size.height * 0.12)
                context.fill(Path(roundedRect: cup, cornerRadius: 5), with: .color(cream))
            case .forest:
                block(0, 0, 1, 1, Color(red: 0.74, green: 0.79, blue: 0.71))
                polygon([.init(x: 0, y: 0.65), .init(x: 0.36, y: 0.16), .init(x: 0.69, y: 0.65), .init(x: 1, y: 0.3), .init(x: 1, y: 1), .init(x: 0, y: 1)], Color(red: 0.45, green: 0.56, blue: 0.46))
                polygon([.init(x: 0, y: 0.88), .init(x: 0.63, y: 0.35), .init(x: 1, y: 0.85), .init(x: 1, y: 1), .init(x: 0, y: 1)], Color(red: 0.28, green: 0.4, blue: 0.32))
                for index in 0..<5 {
                    let x = CGFloat(index) * 0.23 - 0.06
                    polygon([.init(x: x, y: 1), .init(x: x + 0.1, y: 0.58), .init(x: x + 0.2, y: 1)], dark.opacity(0.9))
                }
            }
        }
        .frame(height: height)
        .overlay(alignment: .topTrailing) {
            Text("色彩示意")
                .font(.caption2.weight(.medium))
                .foregroundStyle(Color.black.opacity(0.6))
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(.white.opacity(0.8), in: Capsule())
                .padding(12)
        }
        .clipShape(RoundedRectangle(cornerRadius: 22))
        .accessibilityLabel("用于配方与课程的色彩示意插画")
        .enableInjection()
    }
}

struct PhotographyChips: View {
    @ObserveInjection var inject

    let options: [String]
    @Binding var selection: String

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(options, id: \.self) { option in
                    Button { selection = option } label: {
                        Text(option)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(selection == option ? AppStyle.surface : Color.secondary)
                            .padding(.horizontal, 18)
                            .frame(minHeight: 44)
                            .background(selection == option ? Color.primary : AppStyle.inset, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selection == option ? .isSelected : [])
                }
            }
        }
        .enableInjection()
    }
}
