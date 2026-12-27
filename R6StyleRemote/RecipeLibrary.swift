import SwiftUI
import UniformTypeIdentifiers
import PhotosUI
import Vision
import ImageIO
import CryptoKit
import CoreImage

struct RecipeSourceReference: Codable, Equatable, Sendable {
    let server: String
    let postID: String
    let postVersion: Int
    var status: String
    var checkedAt: Date?

    var statusLabel: String {
        switch status {
        case "available": return "来源版本当前可见（作者声明，未经官方实测）"
        case "unavailable": return "来源当前不可见：可能已删除、下架或访问受限"
        case "pending": return "来源处于审核或受限状态"
        default: return "来源公开状态待联网核对"
        }
    }
}

struct SavedCameraRecipe: Identifiable, Codable, Equatable, Sendable {
    var id: UUID
    var version: Int
    var name: String
    var summary: String
    var scene: String
    var slot: StyleSlot?
    var kelvin: Int?
    var exposureThirds: Int?
    var source: String
    var favorite: Bool
    var updatedAt: Date
    var lastUsedAt: Date?
    var slotEvidence: String
    var cameraStyle: String?
    var additionalParameters: [String: JSONValue]?
    var requiredParameters: [String]?
    var brand: String?
    var cameraModels: [String]?
    var colorTags: [String]?
    var personalCategory: String?
    var minimumFirmware: String?
    var styleResourceName: String?
    var sourceReference: RecipeSourceReference?
    var derivation: RecipeDerivationRecord?

    var versionID: String { "\(id.uuidString):\(version)" }
    static func make(_ recipe: Recipe) -> Self {
        Self(id: UUID(), version: 1, name: recipe.id.title, summary: recipe.id.subtitle, scene: "日常",
             slot: recipe.id, kelvin: recipe.kelvin, exposureThirds: recipe.exposureThirds,
             source: "内置槽位配方", favorite: false, updatedAt: Date(), slotEvidence: "")
    }

    private static func catalogID(_ key: String) -> UUID {
        var bytes = Array(SHA256.hash(data: Data(("pudding.recipe.catalog.v1/" + key).utf8)).prefix(16))
        bytes[6] = (bytes[6] & 0x0f) | 0x80
        bytes[8] = (bytes[8] & 0x3f) | 0x80
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }

    static func make(_ entry: CommunityRecipe) -> Self {
        var value = make(entry.recipe)
        value.id = catalogID("inspiration/" + entry.id)
        value.name = entry.title; value.summary = entry.summary; value.scene = entry.category
        value.source = (entry.isDraft ? "本机灵感草稿：" : "原创编辑示例：") + entry.id
        value.colorTags = entry.tags
        value.updatedAt = Date(timeIntervalSince1970: 0)
        return value
    }

    static func make(_ comparison: ComparisonRecipe) -> Self {
        Self(id: catalogID("comparison/" + comparison.id), version: 1, name: comparison.title,
             summary: "固定机位与光线，对照内置照片风格、色温和 0 EV；按实际场景调整。", scene: "色彩对照",
             kelvin: comparison.kelvin, exposureThirds: 0, source: "原创编辑对照示例", favorite: false,
             updatedAt: Date(timeIntervalSince1970: 0), slotEvidence: "", cameraStyle: comparison.style)
    }

    static let manualOptions: [(path: String, choices: [String])] = [
        ("拍摄 2 › 高光色调优先", ["关闭", "启用", "增强"]),
        ("拍摄 2 › 自动亮度优化", ["关闭", "弱", "标准", "强"]),
        ("拍摄 4 › 清晰度", (-4...4).map { $0 > 0 ? "+\($0)" : String($0) }),
        ("拍摄 5 › 高 ISO 感光度降噪", ["关闭", "弱", "标准", "强"])
    ]

    var manualSettings: [String: JSONValue] {
        get {
            if case .object(let items)? = additionalParameters?["manualSettings"] { return items }
            return [:]
        }
        set {
            var parameters = additionalParameters ?? [:]
            parameters["manualSettings"] = newValue.isEmpty ? nil : .object(newValue)
            additionalParameters = parameters.isEmpty ? nil : parameters
        }
    }

    static var colorRecipes: [Self] {
        func preset(_ id: String, _ name: String, _ scene: String, _ summary: String,
                    style: String, kelvin: Int, ev: Int, ba: Int, mg: Int,
                    sharpness: (Int, Int, Int), contrast: Int, saturation: Int, tone: Int,
                    clarity: String, lighting: String, highlights: String, noise: String) -> Self {
            let details: [String: JSONValue] = [
                "sharpness_strength": .number(Double(sharpness.0)),
                "sharpness_fineness": .number(Double(sharpness.1)),
                "sharpness_threshold": .number(Double(sharpness.2)),
                "contrast": .number(Double(contrast)), "saturation": .number(Double(saturation)),
                "colortone": .number(Double(tone))
            ]
            var recipe = Self(id: catalogID("color/" + id), version: 1, name: name, summary: summary,
                              scene: scene, kelvin: kelvin, exposureThirds: ev, source: "机内直出配方",
                              favorite: false, updatedAt: Date(timeIntervalSince1970: 0), slotEvidence: "",
                              cameraStyle: style, additionalParameters: [
                                "picturestyle/" + style: .object(details),
                                "wbshift": .object(["ba": .number(Double(ba)), "mg": .number(Double(mg))])
                              ], requiredParameters: [])
            recipe.manualSettings = Dictionary(uniqueKeysWithValues: zip(manualOptions.map(\.path),
                [highlights, lighting, clarity, noise].map(JSONValue.string)))
            return recipe
        }
        return [
            preset("airy", "日系清透", "人像", "适合窗边人像和浅色场景。提亮肤色，降低反差。",
                   style: "portrait", kelvin: 5200, ev: 2, ba: -2, mg: -1,
                   sharpness: (2, 2, 3), contrast: -3, saturation: -1, tone: -1,
                   clarity: "-2", lighting: "弱", highlights: "启用", noise: "标准"),
            preset("film", "复古胶片", "街拍", "适合黄昏街景。暖色偏绿，保留阴影和颗粒感。",
                   style: "neutral", kelvin: 6500, ev: -1, ba: 3, mg: 2,
                   sharpness: (1, 3, 4), contrast: -2, saturation: -2, tone: 2,
                   clarity: "-3", lighting: "关闭", highlights: "关闭", noise: "弱"),
            preset("cinema", "冷调电影", "旅行", "适合城市建筑和夜景。压暗曝光，突出冷色和明暗反差。",
                   style: "faithful", kelvin: 4300, ev: -2, ba: -3, mg: 2,
                   sharpness: (4, 2, 3), contrast: 2, saturation: -2, tone: -1,
                   clarity: "+2", lighting: "关闭", highlights: "启用", noise: "弱")
        ]
    }

    func fields(for snapshot: CameraSnapshot) throws -> [CameraParameter: JSONValue] {
        let application = plan(for: snapshot)
        guard application.canApply else { throw CameraError.message(application.errors.joined(separator: "\n")) }
        return application.commands
    }

}

struct RecipeApplicationRecord: Identifiable, Codable, Sendable {
    let id: UUID
    let date: Date
    let title: String
    let versionID: String?
    let deviceID: String
    let before: [CameraParameter: JSONValue]
    let desired: [CameraParameter: JSONValue]
    var actual: [CameraParameter: JSONValue]
    var status: String
    var detail: String
    var omittedFields: [String: String]?
    var slotNeedsVerification: Bool?
}

@MainActor
final class CameraRecipeLibrary: ObservableObject {
    static let shared = CameraRecipeLibrary()
    @Published private(set) var recipes: [SavedCameraRecipe]
    @Published private(set) var versions: [SavedCameraRecipe]
    @Published private(set) var history: [RecipeApplicationRecord]
    @Published private(set) var favorites: [SavedCameraRecipe]
    @Published private(set) var error: String?
    private struct Storage: Codable {
        var recipes: [SavedCameraRecipe]
        var versions: [SavedCameraRecipe]
        var history: [RecipeApplicationRecord]
        var favorites: [SavedCameraRecipe]?
    }
    private let file: URL

    init() {
        file = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("recipe-library.json")
        let saved = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Storage.self, from: $0) }
        var defaults = Recipe.defaults
        if let data = UserDefaults.standard.data(forKey: "camera.recipes.v1"), let previous = try? JSONDecoder().decode([Recipe].self, from: data) { defaults = previous }
        recipes = saved?.recipes ?? defaults.map(SavedCameraRecipe.make)
        versions = saved?.versions ?? []
        history = saved?.history ?? []
        favorites = saved?.favorites ?? []
    }

    @discardableResult func save(_ value: SavedCameraRecipe) -> Bool {
        let validation = value.validationErrors
        guard validation.isEmpty else { error = validation.joined(separator: "\n"); return false }
        let previousRecipes = recipes, previousVersions = versions
        var recipe = value
        if let index = recipes.firstIndex(where: { $0.id == value.id }) {
            if recipes[index].hasSameVersionContent(as: value) { error = nil; return true }
            guard recipes[index].version < 1_000_000 else { error = "版本数量已达到上限，请复制为独立配方。"; return false }
            if !versions.contains(where: { $0.versionID == recipes[index].versionID }) { versions.append(recipes[index]) }
            recipe.version = recipes[index].version + 1
            recipe.updatedAt = Date()
            recipes[index] = recipe
        } else { recipes.insert(recipe, at: 0) }
        if !persist() { recipes = previousRecipes; versions = previousVersions; return false }
        return true
    }
    func delete(_ recipe: SavedCameraRecipe) {
        let previousRecipes = recipes, previousVersions = versions
        if let current = recipes.first(where: { $0.id == recipe.id }), !versions.contains(where: { $0.versionID == current.versionID }) { versions.append(current) }
        recipes.removeAll { $0.id == recipe.id }
        if !persist() { recipes = previousRecipes; versions = previousVersions }
    }
    @discardableResult func copy(_ recipe: SavedCameraRecipe) -> Bool {
        var value = recipe
        value.id = UUID(); value.version = 1; value.name = String((value.name + " 副本").prefix(100))
        value.source = String((recipe.source + " → " + recipe.versionID).suffix(300))
        value.favorite = false; value.updatedAt = Date(); value.lastUsedAt = nil; value.slotEvidence = ""
        return save(value)
    }
    func toggleFavorite(_ recipe: SavedCameraRecipe) {
        let previousRecipes = recipes, previousFavorites = favorites
        if favorites.contains(where: { $0.versionID == recipe.versionID }) { favorites.removeAll { $0.versionID == recipe.versionID } }
        else { var pinned = recipe; pinned.favorite = true; favorites.append(pinned) }
        if let index = recipes.firstIndex(where: { $0.versionID == recipe.versionID }) { recipes[index].favorite = favorites.contains { $0.versionID == recipe.versionID } }
        if !persist() { recipes = previousRecipes; favorites = previousFavorites }
    }
    @discardableResult
    func retainVersion(_ recipe: SavedCameraRecipe) -> Bool {
        guard recipe.validationErrors.isEmpty else { error = recipe.validationErrors.joined(separator: "\n"); return false }
        if let existing = (recipes + versions + favorites).first(where: { $0.versionID == recipe.versionID }) {
            guard existing.publicSnapshot.hasSameVersionContent(as: recipe.publicSnapshot) else {
                error = "相同版本的配方内容不一致，请复制为独立配方后再应用。"; return false
            }
            error = nil; return true
        }
        versions.append(recipe)
        if persist() { return true }
        versions.removeLast(); return false
    }

    func updateSource(server: String, postID: String, version: Int? = nil, status: String) {
        let previousRecipes = recipes, previousVersions = versions, previousFavorites = favorites
        let checkedAt = Date()
        func update(_ values: inout [SavedCameraRecipe]) {
            for index in values.indices {
                guard var reference = values[index].sourceReference, reference.server == server,
                      reference.postID == postID, version == nil || reference.postVersion == version else { continue }
                reference.status = status; reference.checkedAt = checkedAt; values[index].sourceReference = reference
            }
        }
        update(&recipes); update(&versions); update(&favorites)
        guard recipes != previousRecipes || versions != previousVersions || favorites != previousFavorites else { return }
        if !persist() { recipes = previousRecipes; versions = previousVersions; favorites = previousFavorites }
    }

    func used(_ recipe: SavedCameraRecipe) {
        let previousRecipes = recipes, previousVersions = versions, previousFavorites = favorites
        let date = Date()
        if let index = recipes.firstIndex(where: { $0.versionID == recipe.versionID }) { recipes[index].lastUsedAt = date }
        if let index = versions.firstIndex(where: { $0.versionID == recipe.versionID }) { versions[index].lastUsedAt = date }
        if let index = favorites.firstIndex(where: { $0.versionID == recipe.versionID }) { favorites[index].lastUsedAt = date }
        if !persist() { recipes = previousRecipes; versions = previousVersions; favorites = previousFavorites }
    }
    @discardableResult
    func record(_ item: RecipeApplicationRecord) -> Bool {
        let previous = history
        if let index = history.firstIndex(where: { $0.id == item.id }) { history[index] = item }
        else { history.insert(item, at: 0) }
        if persist() { return true }
        history = previous
        return false
    }
    func reconcile(deviceID: String, snapshot: CameraSnapshot) {
        for index in history.indices where history[index].deviceID == deviceID && (history[index].status.contains("待确认") || history[index].status.contains("部分")) {
            guard history[index].desired.keys.allSatisfy({ snapshot.setting(for: $0) != nil }) else { continue }
            for parameter in history[index].desired.keys { history[index].actual[parameter] = snapshot.setting(for: parameter)?.value }
            let matches = history[index].desired.allSatisfy { history[index].actual[$0.key] == $0.value }
            let adjusted = !(history[index].omittedFields ?? [:]).isEmpty
            let hasSlot = StyleSlot.allCases.contains { $0.cameraValue == history[index].desired[.style]?.text }
            let needsSlot = history[index].slotNeedsVerification ?? hasSlot
            history[index].status = matches ? (adjusted ? "调整版已应用" + (needsSlot ? "，槽位内容待核对" : "") : needsSlot ? "参数已应用，槽位内容待核对" : "完整应用") : "重连已读取，部分参数与目标不一致"
            if matches, history[index].omittedFields?["手动设置"] != nil {
                history[index].status = "自动参数已应用，待手动设置" + (needsSlot ? "，槽位待核对" : "")
            }
            history[index].detail += "\n恢复连接后仅进行了读取，没有重放任何写入。"
        }
        persist()
    }

    @discardableResult
    func mergeSync(recipes incoming: [SavedCameraRecipe], versions old: [SavedCameraRecipe], favorites pinned: [SavedCameraRecipe]) -> Bool {
        let previousRecipes = recipes, previousVersions = versions, previousFavorites = favorites
        let invalid = (incoming + old + pinned).first { !$0.validationErrors.isEmpty }
        guard invalid == nil else { error = "云端存在无效配方，尚未合并：" + (invalid?.validationErrors.joined(separator: "；") ?? ""); return false }
        func existing(_ value: SavedCameraRecipe) -> SavedCameraRecipe? { (recipes + versions + favorites).first { $0.versionID == value.versionID } }
        func conflictCopy(_ value: SavedCameraRecipe) -> SavedCameraRecipe {
            let marker = "同步冲突：" + value.versionID + "；"
            if let saved = recipes.first(where: { candidate in
                guard candidate.source.hasPrefix(marker) else { return false }
                var normalized = candidate
                normalized.id = value.id; normalized.version = value.version; normalized.source = value.source; normalized.name = value.name; normalized.slotEvidence = value.slotEvidence
                return normalized.hasSameVersionContent(as: value)
            }) { return saved }
            var copy = value
            copy.id = UUID(); copy.version = 1; copy.name = String((value.name + " 同步副本").prefix(100)); copy.source = String((marker + value.source).prefix(300))
            copy.updatedAt = Date(); copy.lastUsedAt = nil; copy.favorite = false; copy.slotEvidence = ""
            recipes.insert(copy, at: 0); return copy
        }
        func archive(_ value: SavedCameraRecipe) {
            if let known = (recipes + versions).first(where: { $0.versionID == value.versionID }) {
                if !known.hasSameVersionContent(as: value) { _ = conflictCopy(value) }
            } else if let known = favorites.first(where: { $0.versionID == value.versionID }), !known.hasSameVersionContent(as: value) {
                versions.append(known); _ = conflictCopy(value)
            } else { versions.append(value) }
        }
        for value in incoming {
            if let known = existing(value), !known.hasSameVersionContent(as: value) { _ = conflictCopy(value); continue }
            if let index = recipes.firstIndex(where: { $0.id == value.id }) {
                if recipes[index].hasSameVersionContent(as: value) { continue }
                if value.version > recipes[index].version {
                    let previous = recipes[index]; recipes[index] = value
                    archive(previous)
                } else { archive(value) }
            } else { recipes.append(value) }
        }
        for value in old { archive(value) }
        for value in pinned {
            let pinnedValue: SavedCameraRecipe
            if let known = existing(value), !known.hasSameVersionContent(as: value) { pinnedValue = conflictCopy(value) }
            else { pinnedValue = value }
            if !favorites.contains(where: { $0.versionID == pinnedValue.versionID }) {
                var snapshot = pinnedValue; snapshot.favorite = true; favorites.append(snapshot)
            }
        }
        if !persist() { recipes = previousRecipes; versions = previousVersions; favorites = previousFavorites; return false }
        return true
    }

    func importFile(_ url: URL) throws {
        let access = url.startAccessingSecurityScopedResource(); defer { if access { url.stopAccessingSecurityScopedResource() } }
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size < 1_000_000 else { throw CameraError.message("配方文件过大。") }
        let recipe = try JSONDecoder().decode(SavedCameraRecipe.self, from: Data(contentsOf: url))
        guard recipe.validationErrors.isEmpty else { throw CameraError.message(recipe.validationErrors.joined(separator: "\n")) }
        guard copy(recipe) else { throw CameraError.message(error ?? "配方导入未能保存。") }
    }
    @discardableResult private func persist() -> Bool {
        do { try JSONEncoder().encode(Storage(recipes: recipes, versions: versions, history: history, favorites: favorites)).write(to: file, options: .atomic); error = nil; return true }
        catch { self.error = "配方记录保存失败：\(error.localizedDescription)"; return false }
    }
}

struct CameraRecipeLibraryView: View {
    @ObserveInjection var inject

    @ObservedObject var camera: CameraStore
    @ObservedObject private var library = CameraRecipeLibrary.shared
    @State private var search = ""
    @State private var category = "全部"
    @State private var sort = "最近修改"
    @State private var color = "全部"
    @State private var brand = "全部"
    @State private var model = "全部"
    @State private var personalCategory = "全部"
    @State private var editing: SavedCameraRecipe?
    @State private var importing = false
    @State private var recognizing = false
    @State private var message: String?

    init(camera: CameraStore, initialCategory: String = "全部") {
        self.camera = camera
        _category = State(initialValue: initialCategory)
    }

    private var entries: [SavedCameraRecipe] {
        let candidates = category == "收藏" ? library.favorites : category == "最近使用"
            ? (library.recipes + library.versions + library.favorites).reduce(into: [SavedCameraRecipe]()) { result, recipe in
                if !result.contains(where: { $0.versionID == recipe.versionID }) { result.append(recipe) }
            } : library.recipes
        return candidates.filter {
            (category == "全部" || (category == "收藏" ? $0.favorite : category == "最近使用" ? $0.lastUsedAt != nil : $0.scene == category)) &&
            (search.isEmpty || $0.searchText.localizedCaseInsensitiveContains(search)) &&
            (color == "全部" || $0.displayColors.contains(color)) &&
            (brand == "全部" || $0.displayBrand == brand) &&
            (model == "全部" || $0.supportedModels.contains(model)) &&
            (personalCategory == "全部" || $0.personalCategory == personalCategory)
        }.sorted { category == "最近使用" || sort == "最近使用" ? ($0.lastUsedAt ?? .distantPast) > ($1.lastUsedAt ?? .distantPast) : $0.updatedAt > $1.updatedAt }
    }
    var body: some View {
        List {
            Section {
                Picker("场景", selection: $category) { ForEach(["全部", "收藏", "最近使用", "日常", "人像", "旅行", "街拍", "风景"], id: \.self) { Text($0) } }
                Picker("排序", selection: $sort) { Text("最近修改").tag("最近修改"); Text("最近使用").tag("最近使用") }
                Picker("色彩", selection: $color) { Text("全部").tag("全部"); ForEach(Array(Set(library.recipes.flatMap(\.displayColors))).sorted(), id: \.self) { Text($0).tag($0) } }
                Picker("品牌", selection: $brand) { Text("全部").tag("全部"); ForEach(Array(Set(library.recipes.map(\.displayBrand))).sorted(), id: \.self) { Text($0).tag($0) } }
                Picker("机型", selection: $model) { Text("全部").tag("全部"); ForEach(Array(Set(library.recipes.flatMap(\.supportedModels))).sorted(), id: \.self) { Text($0).tag($0) } }
                Picker("个人分类", selection: $personalCategory) { Text("全部").tag("全部"); ForEach(Array(Set(library.recipes.compactMap(\.personalCategory))).sorted(), id: \.self) { Text($0).tag($0) } }
            }
            ForEach(entries, id: \.versionID) { recipe in
                NavigationLink {
                    SavedCameraRecipeDetail(recipe: recipe, camera: camera)
                } label: {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(recipe.name).font(.headline)
                        Text("V\(recipe.version) · \(recipe.scene) · \(recipe.slot.map { "用户定义 \($0.slotNumber)" } ?? "参数配方")").font(.caption).foregroundStyle(.secondary)
                        Text(recipe.summary).font(.footnote).foregroundStyle(.secondary)
                    }
                }.swipeActions {
                    if category != "最近使用" {
                        Button(category == "收藏" ? "取消收藏" : "删除", role: .destructive) { if category == "收藏" { library.toggleFavorite(recipe) } else { library.delete(recipe) } }
                    }
                    Button("复制") { library.copy(recipe) }.tint(.blue)
                    Button(recipe.favorite ? "取消收藏" : "收藏") { library.toggleFavorite(recipe) }.tint(.orange)
                }.contextMenu {
                    if library.recipes.contains(where: { $0.versionID == recipe.versionID }) { Button("编辑") { editing = recipe } }
                    Button("复制") { library.copy(recipe) }
                }
            }
            Section { NavigationLink("应用与恢复历史") { RecipeHistoryView(camera: camera) } }
            if let error = library.error { Text(error).foregroundStyle(.red) }
            if let message { Text(message).foregroundStyle(.red) }
        }
        .navigationTitle("我的配方库").searchable(text: $search)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button { recognizing = true } label: { Image(systemName: "text.viewfinder") }
                Button { importing = true } label: { Image(systemName: "square.and.arrow.down") }
                Button { editing = SavedCameraRecipe(id: UUID(), version: 1, name: "新配方", summary: "", scene: "日常", source: "本机创建", favorite: false, updatedAt: Date(), slotEvidence: "") } label: { Image(systemName: "plus") }
            }
        }
        .sheet(item: $editing) { recipe in SavedCameraRecipeEditor(recipe: recipe, snapshot: camera.snapshot) { library.save($0) } }
        .sheet(isPresented: $recognizing) { RecipeScreenshotImport { library.save($0) } }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
            do { try library.importFile(result.get()) } catch { message = error.localizedDescription }
        }
        .enableInjection()
    }
}

private struct RecipeRestriction: View {
    let reason: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "info.circle").foregroundStyle(.orange)
            Text(reason).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
        }
        .font(.caption)
        .foregroundStyle(.primary)
    }
}

private func recipeRestriction(_ parameter: CameraParameter, snapshot: CameraSnapshot?,
                               capabilities: [CameraCapability] = [], target: JSONValue? = nil,
                               component: String? = nil) -> String? {
    if !capabilities.isEmpty {
        guard let access = capabilities.first(where: { $0.id == parameter.resource }) else {
            return "这台机身没有开放此项遥控接口，请在相机菜单中设置。"
        }
        if !access.canWrite { return "机身未开放此项的远程写入，请在相机上调整。" }
        if !access.canRead { return "机身不允许远程读取此项，App 无法核对原值和写入结果，请在相机上设置。" }
    }
    guard let snapshot else { return "还没有机身参数，请连接相机并同步设置。" }
    guard let parent = snapshot.setting(for: parameter) else {
        return "尚未读到此项，无法判断可设范围。请在相机空闲时重新读取。"
    }
    let setting: CameraSetting
    if let component {
        guard let part = parent.componentSettings[component] else {
            return "机身返回的\(parameter.title)中没有这一项，请在相机菜单中核对。"
        }
        setting = part
    } else {
        setting = parent
    }
    let choices = setting.selectableValues
    if let target {
        if setting.supports(target) || setting.value == target { return nil }
        if parameter == .exposure, let goal = CameraSetting.exposureNumber(target),
           choices.contains(where: { value in
               guard let ev = CameraSetting.exposureNumber(value) else { return false }
               return abs(ev - goal) < 0.02
           }) { return nil }
    }
    if parameter == .exposure, choices.count == 1, let only = choices.first {
        return "机身当前只允许 \(parameter.label(for: only))。如果使用 M 档，固定 ISO 时无法补偿曝光。请改用自动 ISO 或切到 Av / P 档后重新应用。"
    }
    if parameter == .temperature, snapshot.whiteBalance.value.text != "colortemp",
       snapshot.whiteBalance.value.text != nil, choices.isEmpty {
        return "白平衡不在 K 模式，机身未提供可调色温。请先切换到 K 再同步。"
    }
    if let min = setting.ability["min"], let max = setting.ability["max"], target != nil {
        let step = setting.ability["step"].map { "，每次调 \($0.displayText)" } ?? ""
        return "目标值不符合机身范围或步长。可设 \(min.displayText) 至 \(max.displayText)\(step)，请修改配方。"
    }
    if choices.isEmpty {
        switch parameter {
        case .aperture: return "机身未提供可调光圈，请检查镜头连接并尝试 Av 或 M 档。"
        case .shutterSpeed: return "机身未提供可选快门速度，请切到 Tv 或 M 档后重新读取。"
        case .whiteBalanceShift: return "机身未提供完整的 BA 和 GM 调节范围，请在白平衡偏移菜单中核对。"
        default: return "已读到当前值，但机身未提供可选范围。请检查拍摄模式后重新同步。"
        }
    }
    guard target != nil else { return nil }
    let examples = choices.prefix(3).map { value in
        component.map { CameraParameter.pictureStyleFieldLabel($0, value: value) } ?? parameter.label(for: value)
    }.joined(separator: "、")
    return "机身当前的可选值中没有目标值，请改选" + examples + (choices.count > 3 ? "等可用值。" : "。")
}

private struct RecipeParameterHint: View {
    let key: String

    private var explanation: String? {
        let name = key.components(separatedBy: " › ").last ?? key
        switch name.split(separator: "/").last.map(String.init) ?? name {
        case "sharpness_strength":
            return "锐化会让轮廓更分明。强度越高，睫毛和发丝越突出，太高可能出现白边。设为 0 就不锐化。"
        case "sharpness_fineness":
            return "决定锐化多细的线条。数值越小，越能突出发丝、布纹等细节；数值越大，越偏向强调较粗的轮廓。"
        case "sharpness_threshold":
            return "决定明暗差多少才锐化。调低会突出细微纹理，也容易显出噪点；调高能让皮肤和天空更平滑。"
        case "清晰度":
            return "调整物体边缘附近的明暗反差。调高让纹理更立体，调低让皮肤更柔和。拍完回看才能看到效果。"
        case "contrast":
            return "控制整张照片的明暗差距。调高让黑白更分明，调低让光影过渡更柔和。"
        case "saturation":
            return "控制颜色浓淡。调高更鲜艳，调低更素雅，拍人像时可以留意嘴唇和脸颊的颜色。"
        case "colortone":
            return "主要看肤色。往负值调会偏红，往正值调会偏黄。"
        case "filtereffect":
            return "改变不同颜色在黑白照片里的明暗。红滤镜会压暗蓝天，绿滤镜能提亮绿叶。"
        case "toningeffect":
            return "给整张黑白照片加一层颜色。褐色像老照片，蓝色会显得偏冷。"
        case "picturestyle":
            return "决定照片的基础色彩和反差。人像适合拍肤色，风光会突出蓝天和绿叶。"
        case "slot":
            return "槽位保存自定义照片风格。同一个编号里装的文件不同，拍出来的颜色也会不同。"
        case "wb":
            return "告诉相机在当前光线下，什么颜色应该看起来是白色。选错时，白墙和肤色都可能偏色。"
        case "colortemperature":
            return "同一光线下，K 值调高画面更暖、更偏黄，调低更冷、更偏蓝。"
        case "wbshift":
            return "微调白平衡。BA 控制偏蓝或偏暖，GM 控制偏绿或偏品红，可用来修正肤色。"
        case "ba":
            return "往 B 调更蓝，往 A 调更暖。室内灯光把白墙照得太黄时，可以往 B 调。"
        case "mg":
            return "往 G 调偏绿，往 M 调偏品红。灯光让人脸发绿时，可以往 M 调。"
        case "exposure":
            return "控制照片比相机测出的亮度亮多少或暗多少。正值提亮，负值压暗。M 档需用自动 ISO。"
        case "av":
            return "光圈影响背景虚化。相同焦距和距离下，F 值越小，背景越虚；越大，前后清楚的范围越广。"
        case "tv":
            return "决定每张照片曝光多久。快门越快越能定格动作，慢快门能拍出水流、车灯的拖影。"
        case "iso":
            return "光圈和快门不变时，ISO 越高，照片越亮，暗处也越容易出现颗粒。"
        case "高光色调优先":
            return "帮助保留白裙、云层等亮处的纹理。开启后最低 ISO 为 200，暗处噪点可能增多。"
        case "自动亮度优化":
            return "自动调整亮度和反差，能提亮逆光的人脸。想保留暗调时，可以调弱或关闭。"
        case "高 ISO 感光度降噪":
            return "减少暗处的杂色和颗粒。调强更干净，也可能抹掉发丝和皮肤的细节。"
        case "afoperation":
            return "决定合焦后是否继续跟焦。拍静物可用单次对焦，拍奔跑的人可用伺服对焦。"
        case "afmethod":
            return "决定相机在哪片区域找焦点。单点方便对准眼睛，大范围更容易跟随移动的主体。"
        case "metering":
            return "决定相机参考画面哪些地方来判断亮度。评价测光看整体，点测光更看重一小块区域。"
        case "drive":
            return "决定按下快门后拍一张、连续拍多张，还是倒计时后再拍。"
        case "shuttermode":
            return "选择相机如何开始和结束曝光。电子快门安静，但拍快速运动的物体可能出现变形。"
        case "stillimageaspectratio":
            return "决定画面的宽高比例。1:1 是方形，16:9 更宽，取景时留意边缘是否被裁掉。"
        case "colorspace":
            return "决定照片能记录的颜色范围。日常看图和分享通常选 sRGB。"
        case "moviequality":
            return "决定视频的精细程度和动作流畅度。更高的分辨率或帧率通常需要更多存储空间。"
        case "soundrecording":
            return "决定是否录下声音，以及录音音量由相机自动调节还是由你控制。"
        case "level":
            return "控制录音的音量。太低听不清，太高时大声说话容易破音。"
        case "windfilter":
            return "减少风吹麦克风的呼呼声，也可能削弱低沉的声音。"
        case "attenuator":
            return "降低进入相机的声音信号，演唱会等很响的场景下能减少破音。"
        default: return nil
        }
    }

    private var manualReason: String? {
        if key == "slot" { return "相机只返回槽位编号，无法核对里面的 PF3 文件。请用 EOS Utility 确认。" }
        let path = key.hasPrefix("manual/") ? String(key.dropFirst(7)) : key
        guard SavedCameraRecipe.manualOptions.contains(where: { $0.path == path }) else { return nil }
        switch path.components(separatedBy: " › ").last {
        case "自动亮度优化": return "R6 二代没有开放这项遥控设置。若机身菜单也不可选，请检查是否开启了高光色调优先。"
        case "清晰度": return "清晰度独立于照片风格里的锐度。R6 二代没有开放清晰度的遥控接口，请在机身上调。"
        default: return "R6 二代的遥控接口无法读写这一项，请按上方菜单路径在机身上设置。"
        }
    }

    var body: some View {
        if let explanation {
            Text(explanation)
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        if let manualReason { RecipeRestriction(reason: manualReason) }
    }
}

struct SavedCameraRecipeEditor: View {
    @ObserveInjection var inject

    @State var recipe: SavedCameraRecipe
    var snapshot: CameraSnapshot? = nil
    let save: (SavedCameraRecipe) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var saveError: String?
    @State private var showingClassification = false
    @State private var showingSharpness = false
    @State private var showingShooting = false
    @State private var showingAdditional = false
    @State private var showingRequirements = false
    @State private var showingCompatibility = false

    private var styleSelection: Binding<String> {
        Binding(get: { recipe.slot?.cameraValue ?? recipe.cameraStyle ?? "keep" }, set: { value in
            let previous = recipe.slot?.cameraValue ?? recipe.cameraStyle ?? "keep"
            recipe.slot = StyleSlot.allCases.first { $0.cameraValue == value }
            recipe.cameraStyle = recipe.slot == nil && value != "keep" ? value : nil
            recipe.additionalParameters?.removeValue(forKey: CameraParameter.style.rawValue)
            if value == "keep" { recipe.requiredParameters?.removeAll { $0 == CameraParameter.style.rawValue } }
            if previous != value {
                let keys = CameraParameter.allCases.filter { $0.pictureStyleID != nil }.map(\.rawValue)
                for key in keys { recipe.additionalParameters?.removeValue(forKey: key) }
                recipe.requiredParameters?.removeAll { keys.contains($0) }
            }
        })
    }

    private var styleOptions: [String] {
        guard let snapshot else { return ["auto", "standard", "portrait", "landscape", "finedetail", "neutral", "faithful", "monochrome"] + StyleSlot.allCases.map(\.cameraValue) }
        return snapshot.style.selectableValues.compactMap(\.text)
    }
    private var styleParameter: CameraParameter? {
        guard let style = recipe.slot?.cameraValue ?? recipe.cameraStyle else { return nil }
        return CameraParameter(rawValue: "picturestyle/" + style)
    }
    private var shootingParameters: [CameraParameter] { [.aperture, .shutterSpeed, .iso] }
    private var temperatureOptions: [JSONValue] {
        snapshot?.temperature.selectableValues.filter {
            guard let number = $0.number, let kelvin = Int(exactly: number) else { return false }
            return kelvin > 0
        } ?? []
    }
    private func thirds(_ value: JSONValue) -> Int? {
        guard let number = CameraSetting.exposureNumber(value), number.isFinite,
              let result = Int(exactly: (number * 3).rounded()), abs(number * 3 - Double(result)) < 0.03 else { return nil }
        return result
    }
    private var exposureOptions: [JSONValue] { snapshot?.exposure.selectableValues ?? [] }
    private var exposureValue: JSONValue? {
        recipe.additionalParameters?[CameraParameter.exposure.rawValue]
            ?? recipe.exposureThirds.map { .number(Double($0) / 3) }
    }
    private func setExposure(_ value: JSONValue?) {
        recipe.exposureThirds = value.flatMap { thirds($0) }
        var values = recipe.additionalParameters ?? [:]
        values[CameraParameter.exposure.rawValue] = recipe.exposureThirds == nil ? value : nil
        recipe.additionalParameters = values.isEmpty ? nil : values
        if value == nil { recipe.requiredParameters?.removeAll { $0 == CameraParameter.exposure.rawValue } }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    CameraRecipeImagePreview(recipe: recipe)
                } header: { Label("底图预览", systemImage: "photo") }
                Section {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Label(snapshot == nil ? "尚未同步机身范围" : "使用已同步的机身范围",
                                  systemImage: snapshot == nil ? "wifi.slash" : "checkmark.circle.fill")
                                .foregroundStyle(snapshot == nil ? Color.secondary : AppStyle.accent)
                            Spacer(minLength: 8)
                            Text("已配置 \(configuredItemCount) 项").foregroundStyle(.secondary)
                        }.font(.caption.weight(.medium))
                        Text("启用需要保存的参数，关闭的项目保持机身当前值。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                Section {
                    TextField("配方名称", text: $recipe.name)
                        .font(.headline)
                    Picker("拍摄场景", selection: $recipe.scene) { ForEach(["日常", "人像", "旅行", "街拍", "风景"], id: \.self) { Text($0) } }
                        .pickerStyle(.menu)
                    TextField("描述色彩、适合的光线与拍摄建议", text: $recipe.summary, axis: .vertical)
                        .lineLimit(2...4)
                    DisclosureGroup(isExpanded: $showingClassification) {
                        TextField("色彩标签，以逗号分隔", text: Binding(get: { recipe.displayColors.joined(separator: "，") }, set: { recipe.colorTags = tags($0) }))
                        TextField("个人分类", text: Binding(get: { recipe.personalCategory ?? "" }, set: { recipe.personalCategory = $0.isEmpty ? nil : $0 }))
                    } label: { Text("标签与分类").font(.subheadline) }
                } header: { Label("基本信息", systemImage: "square.and.pencil") }
                Section {
                    Picker("照片风格", selection: styleSelection) {
                        Text("保持当前值").tag("keep")
                        ForEach(styleOptions, id: \.self) { value in
                            Text(CameraParameter.style.label(for: .string(value))).tag(value)
                        }
                        if styleSelection.wrappedValue != "keep", !styleOptions.contains(styleSelection.wrappedValue) {
                            Text(CameraParameter.style.label(for: .string(styleSelection.wrappedValue)) + "（当前不可用）").tag(styleSelection.wrappedValue)
                        }
                    }
                    .pickerStyle(.menu)
                    RecipeParameterHint(key: CameraParameter.style.rawValue)
                    if styleSelection.wrappedValue != "keep", !styleOptions.contains(styleSelection.wrappedValue),
                       let reason = recipeRestriction(.style, snapshot: snapshot, target: .string(styleSelection.wrappedValue)) {
                        RecipeRestriction(reason: reason)
                    }
                    if let slot = recipe.slot {
                        RecipeParameterHint(key: "slot")
                        TextField("槽位所需风格文件", text: Binding(get: { recipe.styleResourceName ?? slot.fileName }, set: { recipe.styleResourceName = $0 }))
                    }
                    pictureStyleControls
                } header: { Label("照片风格", systemImage: "camera.filters") }
                footer: { Text("切换照片风格后，需重新选择要保存的风格细节。") }
                Section {
                    parameterRow("色温", key: CameraParameter.temperature.rawValue, enabled: Binding(get: { recipe.kelvin != nil }, set: { enabled in
                        let selected = temperatureOptions.first(where: { $0 == snapshot?.temperature.value }) ?? temperatureOptions.first
                        recipe.kelvin = enabled ? selected?.number.flatMap { Int(exactly: $0) } : nil
                        if enabled {
                            recipe.additionalParameters?.removeValue(forKey: CameraParameter.whiteBalance.rawValue)
                            recipe.additionalParameters?.removeValue(forKey: CameraParameter.temperature.rawValue)
                        }
                        else { recipe.requiredParameters?.removeAll { [CameraParameter.whiteBalance.rawValue, CameraParameter.temperature.rawValue].contains($0) } }
                    }), available: !temperatureOptions.isEmpty) {
                        if let kelvin = recipe.kelvin {
                            valueMenu("目标色温", value: .number(Double(kelvin)), options: temperatureOptions,
                                      label: { CameraParameter.temperature.label(for: $0) }) {
                                recipe.kelvin = $0.number.flatMap { Int(exactly: $0) }
                            }
                        }
                    }
                    optionalParameter(.whiteBalanceShift)
                } header: { Label("白平衡", systemImage: "thermometer.sun") }
                footer: { Text("色温启用时使用 K 白平衡；BA / GM 偏移独立保存，坐标方向以机身为准。") }
                Section {
                    parameterRow("曝光补偿", key: CameraParameter.exposure.rawValue, enabled: Binding(get: { exposureValue != nil }, set: { enabled in
                        let selected = exposureOptions.first(where: { $0 == snapshot?.exposure.value }) ?? exposureOptions.first
                        setExposure(enabled ? selected : nil)
                    }), available: !exposureOptions.isEmpty) {
                        if let value = exposureValue {
                            valueMenu("目标补偿", value: value, options: exposureOptions,
                                      label: { CameraParameter.exposure.label(for: $0) }) { setExposure($0) }
                        }
                    }
                } header: { Label("曝光", systemImage: "plusminus.circle") }
                Section {
                    ForEach(SavedCameraRecipe.manualOptions, id: \.path) { item in
                        Picker(item.path, selection: Binding(get: {
                            recipe.manualSettings[item.path]?.text ?? ""
                        }, set: { value in
                            recipe.manualSettings[item.path] = value.isEmpty ? nil : .string(value)
                        })) {
                            Text("不指定").tag("")
                            ForEach(item.choices, id: \.self) { Text($0).tag($0) }
                        }
                        RecipeParameterHint(key: item.path)
                    }
                } header: { Label("机身手动设置", systemImage: "hand.tap") }
                footer: { Text("这些项目只显示操作提示，不会写入相机。") }
                Section {
                    DisclosureGroup(isExpanded: $showingShooting) {
                        ForEach(shootingParameters) { optionalParameter($0) }
                    } label: {
                        groupLabel("光圈、快门与 ISO", detail: enabledSummary(shootingParameters.filter { recipe.additionalParameters?[$0.rawValue] != nil }.count))
                    }
                } header: { Label("拍摄设置 · 可选", systemImage: "camera") }
                footer: { Text("选项随拍摄模式与镜头变化，应用配方不会自动切换模式。") }
                advancedSection
            }.navigationTitle("编辑配方")
                .navigationBarTitleDisplayMode(.inline)
                .scrollContentBackground(.hidden)
                .background(AppStyle.canvas)
                .scrollDismissesKeyboard(.interactively)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) { Button("保存") {
                        guard recipe.validationErrors.isEmpty else { saveError = recipe.validationErrors.joined(separator: "\n"); return }
                        save(recipe)
                        if let error = CameraRecipeLibrary.shared.error { saveError = error } else { dismiss() }
                    }.fontWeight(.semibold).disabled(recipe.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || recipe.supportedModels.isEmpty) }
                }
                .alert("无法保存配方", isPresented: Binding(get: { saveError != nil }, set: { if !$0 { saveError = nil } })) {
                    Button("知道了", role: .cancel) { saveError = nil }
                } message: { Text(saveError ?? "") }
        }
        .enableInjection()
    }

    private var configuredKeys: [String] {
        recipe.configuredParameterKeys.sorted().filter { !(recipe.kelvin != nil && $0 == CameraParameter.whiteBalance.rawValue) }
    }
    private var configuredItemCount: Int {
        configuredKeys.reduce(0) { count, key in
            if CameraParameter(rawValue: key)?.pictureStyleID != nil,
               let value = recipe.additionalParameters?[key], case .object(let fields) = value { return count + fields.count }
            return count + 1
        }
    }
    private var additionalParameters: [CameraParameter] {
        CameraParameter.allCases.filter { !shootingParameters.contains($0) && ![.whiteBalanceShift, .exposure].contains($0) && $0 != styleParameter && recipe.additionalParameters?[$0.rawValue] != nil }
    }
    private func enabledSummary(_ count: Int) -> String { count == 0 ? "未启用" : "已启用 \(count) 项" }
    private func groupLabel(_ title: String, detail: String) -> some View {
        HStack(spacing: 12) {
            Text(title).font(.subheadline.weight(.medium)).foregroundStyle(.primary)
            Spacer(minLength: 0)
            Text(detail).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
        }.frame(minHeight: 32)
    }
    private var advancedSection: some View {
        Section {
            DisclosureGroup(isExpanded: $showingAdditional) {
                ForEach(additionalParameters) { additionalEditor($0) }
                Menu {
                    ForEach(CameraParameter.allCases.filter { $0.pictureStyleID == nil && !shootingParameters.contains($0) && ![.style, .temperature, .exposure, .whiteBalanceShift].contains($0) && !recipe.configuredParameterKeys.contains($0.rawValue) }) { parameter in
                        Button(parameter.title) {
                            var values = recipe.additionalParameters ?? [:]
                            values[parameter.rawValue] = snapshot?.setting(for: parameter)?.value ?? .string("")
                            recipe.additionalParameters = values
                        }.disabled(parameter == .whiteBalance && recipe.kelvin != nil)
                    }
                } label: { Label("添加机身参数", systemImage: "plus.circle").frame(minHeight: 44) }
                .buttonStyle(.borderless)
                Text("离线填写的参数将在应用前检查机身能力。")
                    .font(.caption).foregroundStyle(.secondary)
            } label: { groupLabel("更多机身参数", detail: enabledSummary(additionalParameters.count)) }
            DisclosureGroup(isExpanded: $showingRequirements) {
                if configuredKeys.isEmpty {
                    Text("先启用需要保存的参数，再设置必需项。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                ForEach(configuredKeys, id: \.self) { key in
                    Toggle((CameraParameter(rawValue: key)?.title ?? key) + (key == CameraParameter.temperature.rawValue && recipe.kelvin != nil ? "与 K 白平衡" : ""), isOn: requiredBinding(key))
                        .font(.subheadline).tint(AppStyle.accent)
                }
                Text(recipe.manualSettings.isEmpty ? "必需项不可用时整套配方不开始写入。可选项需在应用时主动确认差异后才可省略。" : "必需项不可用时停止应用。无法自动写入的可选项会列入手动设置。")
                    .font(.caption).foregroundStyle(.secondary)
            } label: { groupLabel("应用规则", detail: "必需 \(configuredKeys.filter { recipe.requiredKeys.contains($0) }.count) 项") }
            DisclosureGroup(isExpanded: $showingCompatibility) {
                TextField("品牌", text: Binding(get: { recipe.displayBrand }, set: { recipe.brand = $0 }))
                TextField("机型，以逗号分隔", text: Binding(get: { recipe.supportedModels.joined(separator: "，") }, set: { recipe.cameraModels = tags($0) }))
                TextField("最低固件，可留空", text: Binding(get: { recipe.minimumFirmware ?? "" }, set: { recipe.minimumFirmware = $0.isEmpty ? nil : $0 }))
                    .keyboardType(.numbersAndPunctuation)
                Text("填写配方声明的适用范围，应用时仍会检查当前机身。")
                    .font(.caption).foregroundStyle(.secondary)
            } label: { groupLabel("适用机型与固件", detail: recipe.supportedModels.first ?? "待填写") }
        } header: { Label("高级设置", systemImage: "slider.horizontal.3") }
        footer: { Text("保存仅更新手机配方；请在详情页检查差异后应用到相机。") }
    }

    private func parameterRow<Controls: View>(_ title: String, key: String, enabled: Binding<Bool>, available: Bool,
                                             @ViewBuilder controls: () -> Controls) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle(title, isOn: enabled)
                .font(.subheadline.weight(.semibold))
                .tint(AppStyle.accent)
                .disabled(!enabled.wrappedValue && !available)
            RecipeParameterHint(key: key)
            if enabled.wrappedValue {
                controls()
            } else if available {
                Text("保持机身当前值").font(.caption).foregroundStyle(.secondary)
            }
            if let parameter = CameraParameter(rawValue: key) {
                if !available || (parameter == .exposure && exposureOptions.count == 1) {
                    if let reason = recipeRestriction(parameter, snapshot: snapshot) {
                        RecipeRestriction(reason: reason)
                    }
                } else if parameter != .whiteBalanceShift, let target = recipe.declaredValues[key],
                          let reason = recipeRestriction(parameter, snapshot: snapshot, target: target) {
                    RecipeRestriction(reason: reason)
                }
            } else if let parameter = styleParameter,
                      let reason = recipeRestriction(parameter, snapshot: snapshot,
                          target: available ? recipe.additionalParameters?[parameter.rawValue]?[key] : nil, component: key) {
                RecipeRestriction(reason: reason)
            }
        }.padding(.vertical, 4)
    }
    private func valueMenu(_ title: String, value: JSONValue, options: [JSONValue],
                           label: @escaping (JSONValue) -> String, select: @escaping (JSONValue) -> Void) -> some View {
        HStack(spacing: 12) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Menu {
                ForEach(options.indices, id: \.self) { index in
                    let option = options[index]
                    Button { select(option) } label: {
                        if option == value || label(option) == label(value) { Label(label(option), systemImage: "checkmark") }
                        else { Text(label(option)) }
                    }
                }
            } label: {
                HStack(spacing: 8) {
                    Text(label(value)).font(.subheadline.weight(.semibold)).multilineTextAlignment(.trailing)
                    Image(systemName: options.isEmpty ? "lock.fill" : "chevron.up.chevron.down").font(.caption2)
                }
                .foregroundStyle(options.isEmpty ? Color.secondary : AppStyle.ink)
                .padding(.horizontal, 14)
                .frame(minHeight: 44)
                .background(AppStyle.inset, in: RoundedRectangle(cornerRadius: 12))
            }
            .buttonStyle(.borderless)
            .disabled(options.isEmpty)
            .accessibilityLabel(title + "，" + label(value))
        }
    }
    private func tags(_ value: String) -> [String] {
        Array(Set(value.split(whereSeparator: { "，,、".contains($0) }).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })).sorted()
    }
    private func setAdditional(_ parameter: CameraParameter, value: JSONValue?) {
        var values = recipe.additionalParameters ?? [:]
        values[parameter.rawValue] = value
        recipe.additionalParameters = values.isEmpty ? nil : values
        if value == nil { recipe.requiredParameters?.removeAll { $0 == parameter.rawValue } }
    }
    private func canConfigure(_ parameter: CameraParameter) -> Bool {
        guard let setting = snapshot?.setting(for: parameter) else { return false }
        if parameter == .whiteBalanceShift {
            return ["ba", "mg"].allSatisfy { setting.componentSettings[$0]?.selectableValues.isEmpty == false }
        }
        return !setting.selectableValues.isEmpty
    }
    @ViewBuilder private func optionalParameter(_ parameter: CameraParameter) -> some View {
        parameterRow(parameter.title, key: parameter.rawValue, enabled: Binding(get: { recipe.additionalParameters?[parameter.rawValue] != nil }, set: { enabled in
            if !enabled { setAdditional(parameter, value: nil) }
            else if canConfigure(parameter), let setting = snapshot?.setting(for: parameter) {
                setAdditional(parameter, value: parameter == .whiteBalanceShift || setting.selectableValues.contains(setting.value)
                              ? setting.value : setting.selectableValues.first)
            }
        }), available: canConfigure(parameter)) {
            if let value = recipe.additionalParameters?[parameter.rawValue] {
                if parameter == .whiteBalanceShift {
                    ForEach(["ba", "mg"], id: \.self) { key in
                        let options = snapshot?.setting(for: parameter)?.componentSettings[key]?.selectableValues ?? []
                        valueMenu(key == "ba" ? "蓝 / 琥珀 · BA" : "绿 / 品红 · GM", value: value[key] ?? .null,
                                  options: options, label: { $0.displayText }) { option in
                            guard let current = recipe.additionalParameters?[parameter.rawValue], case .object(var fields) = current else { return }
                            fields[key] = option
                            setAdditional(parameter, value: .object(fields))
                        }
                        RecipeParameterHint(key: key)
                    }
                } else {
                    valueMenu("目标值", value: value, options: snapshot?.setting(for: parameter)?.selectableValues ?? [],
                              label: { parameter.label(for: $0) }) { setAdditional(parameter, value: $0) }
                }
            }
        }
    }
    @ViewBuilder private var pictureStyleControls: some View {
        if let parameter = styleParameter {
            let components = snapshot?.setting(for: parameter)?.componentSettings ?? [:]
            let keys = CameraParameter.pictureStyleFields.filter { components[$0] != nil || recipe.additionalParameters?[parameter.rawValue]?[$0] != nil }
            ForEach(keys.filter { ["contrast", "saturation", "colortone"].contains($0) }, id: \.self) { key in
                pictureStyleField(parameter, key: key, setting: components[key])
            }
            let sharpnessKeys = keys.filter { $0.hasPrefix("sharpness_") }
            if !sharpnessKeys.isEmpty {
                DisclosureGroup(isExpanded: $showingSharpness) {
                    ForEach(sharpnessKeys, id: \.self) { key in
                        pictureStyleField(parameter, key: key, setting: components[key])
                    }
                } label: {
                    groupLabel("锐度细节", detail: enabledSummary(sharpnessKeys.filter { recipe.additionalParameters?[parameter.rawValue]?[$0] != nil }.count))
                }
            }
            ForEach(keys.filter { ["filtereffect", "toningeffect"].contains($0) }, id: \.self) { key in
                pictureStyleField(parameter, key: key, setting: components[key])
            }
            if keys.isEmpty {
                RecipeRestriction(reason: snapshot?.setting(for: parameter) == nil
                    ? "还没读到这个照片风格的细节，请连接相机并同步设置。"
                    : "机身没有返回这个风格的色彩与锐度选项，请在照片风格菜单中核对。")
            }
        } else {
            Text("选择照片风格后，可编辑对应的色彩与锐度。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
    private func setStyleField(_ parameter: CameraParameter, key: String, value: JSONValue?) {
        var fields: [String: JSONValue] = [:]
        if let value = recipe.additionalParameters?[parameter.rawValue], case .object(let existing) = value { fields = existing }
        fields[key] = value
        setAdditional(parameter, value: fields.isEmpty ? nil : .object(fields))
    }
    @ViewBuilder private func pictureStyleField(_ parameter: CameraParameter, key: String, setting: CameraSetting?) -> some View {
        let options = setting?.selectableValues ?? []
        parameterRow(CameraParameter.pictureStyleFieldTitle(key), key: key, enabled: Binding(get: {
            recipe.additionalParameters?[parameter.rawValue]?[key] != nil
        }, set: { enabled in
            setStyleField(parameter, key: key, value: enabled
                          ? (options.first(where: { $0 == setting?.value }) ?? options.first) : nil)
        }), available: !options.isEmpty) {
            if let value = recipe.additionalParameters?[parameter.rawValue]?[key] {
                valueMenu("目标值", value: value, options: options,
                          label: { CameraParameter.pictureStyleFieldLabel(key, value: $0) }) {
                    setStyleField(parameter, key: key, value: $0)
                }
                if let minimum = setting?.ability["min"], let maximum = setting?.ability["max"], let step = setting?.ability["step"] {
                    Text("范围 \(minimum.displayText) ～ \(maximum.displayText) · 步长 \(step.displayText)")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
    private func requiredBinding(_ key: String) -> Binding<Bool> {
        Binding(get: { recipe.requiredKeys.contains(key) }, set: { enabled in
            var keys = recipe.requiredKeys
            let related = key == CameraParameter.temperature.rawValue && recipe.kelvin != nil ? [key, CameraParameter.whiteBalance.rawValue] : [key]
            for item in related { if enabled { keys.insert(item) } else { keys.remove(item) } }
            recipe.requiredParameters = keys.sorted()
        })
    }
    @ViewBuilder private func additionalEditor(_ parameter: CameraParameter) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(parameter.title + (parameter.unit.map { "（" + $0 + "）" } ?? "")).font(.headline)
                Spacer()
                Button(role: .destructive) { setAdditional(parameter, value: nil) } label: {
                    Image(systemName: "minus.circle").frame(width: 44, height: 44)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("移除" + parameter.title)
            }
            RecipeParameterHint(key: parameter.rawValue)
            if parameter.pictureStyleID != nil {
                Text(parameter.label(for: recipe.additionalParameters?[parameter.rawValue] ?? .null))
                    .font(.caption).foregroundStyle(.secondary)
            } else if parameter == .whiteBalanceShift {
                WBShiftValueEditor(value: Binding(get: { recipe.additionalParameters?[parameter.rawValue] ?? .object(["ba": .number(0), "mg": .number(0)]) }, set: { recipe.additionalParameters?[parameter.rawValue] = $0 }), setting: snapshot?.setting(for: parameter))
            } else if let setting = snapshot?.setting(for: parameter), !setting.selectableValues.isEmpty {
                valueMenu("目标值", value: recipe.additionalParameters?[parameter.rawValue] ?? .null,
                          options: setting.selectableValues, label: { parameter.label(for: $0) }) { setAdditional(parameter, value: $0) }
            } else {
                if let reason = recipeRestriction(parameter, snapshot: snapshot) { RecipeRestriction(reason: reason) }
                TextField("原始协议值", text: Binding(get: { recipe.additionalParameters?[parameter.rawValue]?.displayText ?? "" }, set: { text in
                    let existing = recipe.additionalParameters?[parameter.rawValue]
                    if let existing, case .number = existing, let number = Double(text), number.isFinite { recipe.additionalParameters?[parameter.rawValue] = .number(number) }
                    else if let existing, case .bool = existing, ["true", "false"].contains(text.lowercased()) { recipe.additionalParameters?[parameter.rawValue] = .bool(text.lowercased() == "true") }
                    else { recipe.additionalParameters?[parameter.rawValue] = .string(text) }
                }))
            }
        }
    }
}

struct CameraRecipeCatalogView: View {
    @ObserveInjection var inject

    @ObservedObject var camera: CameraStore
    let edit: (SavedCameraRecipe) -> Void
    @ObservedObject private var library = CameraRecipeLibrary.shared
    @State private var search = ""
    @State private var category = "全部"
    @State private var sort = "默认顺序"
    @State private var showOriginal = false
    @FocusState private var searchFocused: Bool
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    private let renderer = CameraRecipePreviewRenderer.catalog

    private var categories: [String] {
        ["全部"] + Array(Set(library.recipes.map(\.scene))).filter { !$0.isEmpty && $0 != "全部" }.sorted()
    }

    private var entries: [SavedCameraRecipe] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let filtered = library.recipes.filter {
            (category == "全部" || $0.scene == category) &&
            (query.isEmpty || $0.searchText.localizedStandardContains(query))
        }
        switch sort {
        case "最近修改": return filtered.sorted { $0.updatedAt > $1.updatedAt }
        case "名称": return filtered.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        default: return filtered
        }
    }

    private var columns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .top), count: dynamicTypeSize.isAccessibilitySize ? 1 : 2)
    }

    var body: some View {
        let entries = self.entries
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("搜索名称、色彩或场景", text: $search)
                    .font(.subheadline)
                    .submitLabel(.search)
                    .focused($searchFocused)
                    .onSubmit { searchFocused = false }
                if !search.isEmpty {
                    Button { search = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                            .frame(width: 44, height: 44)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("清除搜索")
                }
            }
            .padding(.leading, 14)
            .padding(.trailing, search.isEmpty ? 14 : 0)
            .frame(minHeight: 46)
            .background(AppStyle.surface, in: RoundedRectangle(cornerRadius: 14))

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(categories, id: \.self) { item in
                        Button { category = item; searchFocused = false } label: {
                            Text(item)
                                .font(.footnote.weight(category == item ? .semibold : .medium))
                                .padding(.horizontal, 12)
                                .frame(minHeight: 34)
                                .foregroundStyle(category == item ? AppStyle.surface : AppStyle.ink.opacity(0.76))
                                .background(category == item ? AppStyle.ink : AppStyle.surface, in: Capsule())
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(category == item ? .isSelected : [])
                    }
                }
            }

            HStack(spacing: 8) {
                Text("\(entries.count) 套配方")
                    .font(.headline.weight(.bold)).monospacedDigit()
                Spacer(minLength: 0)
                Menu {
                    Picker("排列方式", selection: $sort) {
                        ForEach(["默认顺序", "最近修改", "名称"], id: \.self) { Text($0) }
                    }
                    Divider()
                    NavigationLink { CameraRecipeLibraryView(camera: camera) } label: {
                        Label("管理配方", systemImage: "square.stack")
                    }
                } label: {
                    Image(systemName: "arrow.up.arrow.down")
                        .font(.subheadline.weight(.semibold))
                        .frame(width: 36, height: 36)
                        .background(AppStyle.surface, in: Circle())
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel("排序与管理配方")
                Button {
                    searchFocused = false
                    edit(SavedCameraRecipe(id: UUID(), version: 1, name: "新配方", summary: "", scene: "日常",
                                           source: "本机创建", favorite: false, updatedAt: Date(), slotEvidence: ""))
                } label: {
                    Label("新建", systemImage: "plus")
                        .font(.footnote.weight(.semibold))
                        .padding(.horizontal, 14).frame(minHeight: 36)
                        .foregroundStyle(AppStyle.surface)
                        .background(AppStyle.ink, in: Capsule())
                        .frame(minHeight: 44)
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }

            HStack(spacing: 8) {
                Label(showOriginal ? "同图对比 · 原图" : "同图对比 · 配方预览", systemImage: "photo.on.rectangle")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Button { showOriginal.toggle(); searchFocused = false } label: {
                    Label(showOriginal ? "查看效果" : "对比原图", systemImage: "circle.lefthalf.filled")
                        .font(.caption.weight(.semibold)).frame(minHeight: 44)
                }
                .buttonStyle(.plain)
                .accessibilityValue(showOriginal ? "正在显示原图" : "正在显示配方效果")
            }
            .padding(.top, -8)
            .padding(.bottom, -8)

            if entries.isEmpty {
                ContentUnavailableView {
                    Label(library.recipes.isEmpty ? "创建你的第一套配方" : "没有找到配方", systemImage: "slider.horizontal.3")
                } description: {
                    Text(library.recipes.isEmpty ? "点右上角新建，保存你喜欢的相机色彩。" : "试试其他关键词或场景。")
                } actions: {
                    if !library.recipes.isEmpty {
                        Button("清除筛选") { search = ""; category = "全部"; searchFocused = false }
                    }
                }
            } else {
                LazyVGrid(columns: columns, alignment: .leading, spacing: 12) {
                    ForEach(entries, id: \.versionID) { recipe in
                        ZStack(alignment: .topTrailing) {
                            VStack(spacing: 0) {
                                NavigationLink {
                                    SavedCameraRecipeDetail(recipe: recipe, camera: camera)
                                } label: {
                                    CameraRecipeCatalogCard(recipe: recipe, renderer: renderer, showOriginal: showOriginal)
                                }
                                .buttonStyle(.plain)
                                RecipeVerificationControl(recipe: recipe, camera: camera, capture: camera.capture)
                                    .padding([.horizontal, .bottom], 12)
                            }
                            .background {
                                RoundedRectangle(cornerRadius: 18, style: .continuous)
                                    .fill(AppStyle.surface)
                                    .shadow(color: .black.opacity(0.035), radius: 7, y: 3)
                            }
                            .overlay {
                                RoundedRectangle(cornerRadius: 18, style: .continuous)
                                    .strokeBorder(AppStyle.border, lineWidth: 0.5)
                                    .allowsHitTesting(false)
                            }
                            Button { library.toggleFavorite(recipe) } label: {
                                Image(systemName: recipe.favorite ? "heart.fill" : "heart")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(AppStyle.ink)
                                    .frame(width: 30, height: 30)
                                    .background(.regularMaterial, in: Circle())
                                    .frame(width: 44, height: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .padding(2)
                            .accessibilityLabel((recipe.favorite ? "取消收藏" : "收藏") + recipe.name)
                        }
                        .contextMenu {
                            Button("编辑") { edit(recipe) }
                            Button("复制") { library.copy(recipe) }
                            Button(recipe.favorite ? "取消收藏" : "收藏此版本") { library.toggleFavorite(recipe) }
                            Button("删除本地配方", role: .destructive) { library.delete(recipe) }
                        }
                    }
                }
            }
            if let error = library.error {
                Label(error, systemImage: "exclamationmark.circle")
                    .font(.footnote).foregroundStyle(.red)
            }
            Text("预览近似模拟配方参数，机内照片风格与 PF3 效果以实拍为准。")
                .font(.caption).foregroundStyle(.secondary)
        }
        .onChange(of: categories) { _, values in
            if !values.contains(category) { category = "全部" }
        }
        .task {
            let groups = [
                ("camera.recipes.addedColorComparisons.v1", ComparisonRecipe.presets.map(SavedCameraRecipe.make)),
                ("camera.recipes.addedColorRecipes.v1", SavedCameraRecipe.colorRecipes)
            ]
            for (key, presets) in groups where !UserDefaults.standard.bool(forKey: key) {
                for var recipe in presets.reversed() {
                    guard !library.recipes.contains(where: { $0.id == recipe.id }) else { continue }
                    recipe.favorite = library.favorites.contains { $0.versionID == recipe.versionID }
                    guard library.save(recipe) else { return }
                }
                UserDefaults.standard.set(true, forKey: key)
            }
        }
        .enableInjection()
    }
}

private struct RecipeCheckItem: Identifiable {
    let id: String
    let title: String
    let target: String
    var current: String? = nil
    var matches = false
    var manual = false
    var hint: String? = nil
}

private struct RecipeChecklist: View {
    let recipe: SavedCameraRecipe
    let record: RecipeApplicationRecord
    @ObservedObject var camera: CameraStore
    @ObservedObject var capture: CameraCaptureStore
    @Environment(\.dismiss) private var dismiss
    @State private var confirmed: Set<String> = []
    @State private var readings: [CameraParameter: JSONValue] = [:]
    @State private var reading = false
    @State private var readError: String?

    private var storageKey: String { "recipe.confirmed." + record.id.uuidString }
    private var connected: Bool { camera.isConnected && camera.deviceID == record.deviceID }
    private var historical: Bool { !camera.isConnected && !record.actual.isEmpty && !record.status.contains("待确认") }
    private var parameters: Set<CameraParameter> {
        var keys = Set(recipe.configuredParameterKeys.compactMap(CameraParameter.init(rawValue:)))
        if keys.contains(.temperature) { keys.insert(.whiteBalance) }
        if keys.contains(where: { $0.pictureStyleID != nil }) { keys.insert(.style) }
        return keys
    }

    private var checks: [RecipeCheckItem] {
        let targets = recipe.declaredValues
        var items: [RecipeCheckItem] = []
        for parameter in CameraParameter.allCases {
            let key = parameter.rawValue
            guard let target = targets[key] else { continue }
            let actual = readings[parameter]
            let path: String?
            switch parameter {
            case .exposure: path = "拍摄 2 › 曝光补偿/AEB"
            case .whiteBalance, .temperature: path = "拍摄 4 › 白平衡"
            case .whiteBalanceShift: path = "拍摄 4 › 白平衡偏移/包围"
            case .style: path = "拍摄 4 › 照片风格"
            default: path = parameter.pictureStyleID == nil ? nil : "拍摄 4 › 照片风格 › " + parameter.title
            }
            let skipped = record.omittedFields?[key] != nil
            func hint(for value: JSONValue, component: String? = nil) -> String {
                if skipped { return "本次选择了保持原值，未写入此项。请取消勾选后重新应用。" }
                guard connected else { return "当前无法核实机身限制，请连接原相机后重新检测。" }
                guard readError == nil else { return "本次读取失败，无法确认设置结果。请重新检测。" }
                let reason = recipeRestriction(parameter, snapshot: camera.snapshot, capabilities: camera.capabilities,
                                               target: value, component: component)
                let current = component.map { actual?[$0] } ?? actual
                let message = reason ?? (current == nil ? "尚未读到此项，请重新检测。" : "读回值与目标不同，机身未说明原因。请重新应用或在机身核对。")
                return [message, path].compactMap { $0 }.joined(separator: "\n")
            }
            if case .object(let parts) = target, parameter.pictureStyleID != nil || parameter == .whiteBalanceShift {
                let shift = parameter == .whiteBalanceShift
                let names = shift ? ["ba", "mg"] : CameraParameter.pictureStyleFields
                let active = shift || readings[.style]?.text == parameter.pictureStyleID
                for name in names {
                    guard let value = parts[name] else { continue }
                    let current = actual?[name]
                    let title = shift ? (name == "ba" ? "白平衡偏移 BA" : "白平衡偏移 GM")
                                      : CameraParameter.pictureStyleFieldTitle(name)
                    items.append(.init(id: key + "/" + name, title: title,
                        target: CameraParameter.pictureStyleFieldLabel(name, value: value),
                        current: current.map { CameraParameter.pictureStyleFieldLabel(name, value: $0) },
                        matches: active && current == value,
                        hint: active || skipped || readings[.style]?.text == nil
                            ? hint(for: value, component: name) : "当前照片风格与配方不符。请先切换到配方指定的照片风格。"))
                }
            } else {
                var matches = actual == target
                var reason = hint(for: target)
                if parameter == .temperature {
                    let active = readings[.whiteBalance]?.text == "colortemp"
                    matches = active && target.number != nil && actual?.number == target.number
                    if !active, !skipped, readings[.whiteBalance]?.text != nil {
                        reason = "当前白平衡没有使用 K 模式，配方色温不会生效。请先切到 K 再应用。"
                    }
                } else if parameter == .exposure, let actual,
                          let ev = CameraSetting.exposureNumber(actual), let goal = CameraSetting.exposureNumber(target) {
                    matches = abs(ev - goal) < 0.02
                }
                items.append(.init(id: key, title: parameter.title, target: parameter.label(for: target),
                                   current: actual.map { parameter.label(for: $0) }, matches: matches, hint: reason))
            }
        }
        for (path, value) in recipe.manualSettings.sorted(by: { $0.key < $1.key }) {
            items.append(.init(id: "manual/" + path, title: path, target: value.displayText, manual: true))
        }
        if let slot = recipe.slot {
            items.append(.init(id: "slot", title: "照片风格 › 用户定义 \(slot.slotNumber)",
                               target: recipe.styleResourceName ?? slot.fileName, manual: true))
        }
        return items
    }

    private func refresh() {
        guard connected, !camera.isBusy, !capture.isBusy, !capture.recordingMayBeActive else { return }
        readings = [:]
        readError = nil
        camera.refresh(parameters: parameters)
        reading = camera.isBusy
    }

    private func toggle(_ item: RecipeCheckItem) {
        if !confirmed.insert(item.id).inserted { confirmed.remove(item.id) }
        UserDefaults.standard.set(Array(confirmed), forKey: storageKey)
    }

    private func row(_ item: RecipeCheckItem) -> some View {
        let done = item.manual ? confirmed.contains(item.id) : item.matches
        let status = item.manual ? (done ? "本人已确认" : "点按确认")
            : (reading ? "检测中" : done ? (historical ? "当时一致" : "读回一致") : item.current == nil ? "未读取" : "不一致")
        let tint: Color = done ? .green : (reading && !item.manual ? .secondary : .orange)
        return HStack(alignment: .top, spacing: 12) {
            Image(systemName: done ? "checkmark.circle.fill" : item.manual ? "circle" : reading ? "clock" : "exclamationmark.circle")
                .font(.title3).foregroundStyle(tint)
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline) {
                    Text(item.title).font(.subheadline.weight(.semibold))
                    Spacer(minLength: 4)
                    Text(status).font(.caption.weight(.semibold)).foregroundStyle(tint)
                }
                Text(item.manual ? item.target : "目标 \(item.target)   ·   \(historical ? "上次" : "当前") \(item.current ?? "—")")
                    .font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                RecipeParameterHint(key: item.id)
                if !done, !reading, let hint = item.hint {
                    RecipeRestriction(reason: hint)
                }
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    var body: some View {
        let items = checks
        let manual = items.filter(\.manual)
        let automatic = items.filter { !$0.manual }
        let done = items.filter { $0.manual ? confirmed.contains($0.id) : $0.matches }.count
        return NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text(recipe.name).font(.headline)
                            Spacer()
                            Text("\(done) / \(items.count)").monospacedDigit().fontWeight(.semibold)
                        }
                        ProgressView(value: Double(done), total: Double(max(items.count, 1))).tint(.green)
                        Text(!connected ? "相机未连接。仅显示应用时的记录，连接原相机后可重新检测。" : done == items.count && done > 0 ? "全部项目已核对" : "在相机上调整未通过的项目，再点重新检测。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    if let readError { Text(readError).font(.footnote).foregroundStyle(.orange) }
                    Button { refresh() } label: {
                        Label(reading ? "正在读取相机…" : "重新检测", systemImage: "arrow.clockwise")
                    }
                    .disabled(!connected || camera.isBusy || capture.isBusy || capture.recordingMayBeActive)
                }
                Section("\(historical ? "历史读回" : "相机读回") · \(automatic.filter(\.matches).count)/\(automatic.count)") {
                    ForEach(automatic) { item in row(item) }
                }
                if !manual.isEmpty {
                    Section {
                        ForEach(manual) { item in
                            Button { toggle(item) } label: { row(item) }.buttonStyle(.plain)
                        }
                    } header: { Text("机身手动设置 · \(manual.filter { confirmed.contains($0.id) }.count)/\(manual.count)") }
                    footer: { Text("这些项目无法自动核实。请在机身逐项设置后点按确认，再次点按可撤销。") }
                }
            }
            .navigationTitle("逐项检测")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("完成") { dismiss() } }
        }
        .onAppear {
            if let saved = UserDefaults.standard.stringArray(forKey: storageKey) {
                confirmed = Set(saved)
            } else if recipe.slot != nil && record.slotNeedsVerification == false {
                confirmed = ["slot"]
            }
            if historical { readings = record.actual }
            else { refresh() }
        }
        .onChange(of: camera.isBusy) { _, busy in
            guard reading, !busy else { return }
            reading = false
            guard connected, camera.noticeKind == .success, let snapshot = camera.snapshot else {
                readings = [:]
                readError = camera.notice
                return
            }
            readings = snapshot.parameters.mapValues(\.value)
        }
        .onChange(of: camera.albumSessionID) { _, _ in
            readings = historical ? record.actual : [:]
            reading = false
            readError = "连接已变化，请连接原相机后重新检测。"
        }
    }
}

private struct RecipeVerificationControl: View {
    let recipe: SavedCameraRecipe
    @ObservedObject var camera: CameraStore
    @ObservedObject var capture: CameraCaptureStore
    var detail = false
    var slotConfirmed = false
    var omissions: Set<String> = []
    @ObservedObject private var library = CameraRecipeLibrary.shared
    @State private var applying = false
    @State private var previousID: UUID?
    @State private var presented: RecipeApplicationRecord?
    @State private var error: String?

    private var latest: RecipeApplicationRecord? {
        guard let record = library.history.first(where: { $0.deviceID == camera.deviceID || camera.deviceID.isEmpty }),
              record.versionID == recipe.versionID else { return nil }
        return record
    }

    private func apply() {
        previousID = latest?.id
        camera.applySaved(recipe, slotConfirmed: slotConfirmed, omitting: omissions)
        applying = camera.isBusy
        error = applying ? nil : camera.notice
    }

    var body: some View {
        let blocked = !camera.isConnected || camera.isBusy || capture.isBusy || capture.recordingMayBeActive
        return VStack(spacing: 6) {
            if detail {
                Button(omissions.isEmpty ? "应用到相机" : "应用已确认差异的调整版") { apply() }
                    .buttonStyle(.borderless)
                    .disabled(blocked || !recipe.compatibilityErrors(model: camera.cameraName, firmware: camera.firmware).isEmpty)
            } else {
                Button { apply() } label: {
                    Label(applying ? "应用中…" : "应用", systemImage: "camera")
                        .font(.footnote.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .foregroundStyle(AppStyle.surface)
                        .background(AppStyle.ink, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("应用" + recipe.name)
                .disabled(blocked)
            }
            if let error { Text(error).font(.caption).foregroundStyle(.orange) }
            if let latest, !applying {
                Button { presented = latest } label: {
                    Label("逐项检测", systemImage: "checklist")
                        .font(.footnote.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.plain)
                .disabled(camera.isBusy || capture.isBusy || capture.recordingMayBeActive)
            } else if !recipe.manualSettings.isEmpty {
                Label("\(recipe.manualSettings.count) 项需手动设置", systemImage: "hand.tap")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
        .onChange(of: camera.isBusy) { _, busy in
            guard applying && !busy else { return }
            applying = false
            if camera.noticeKind == .error { error = camera.notice }
            if let latest, latest.id != previousID, camera.isConnected { presented = latest }
        }
        .onChange(of: camera.albumSessionID) { _, _ in applying = false; error = nil }
        .sheet(item: $presented) { record in
            RecipeChecklist(recipe: recipe, record: record, camera: camera, capture: capture)
        }
    }
}

private struct RecipeParameterLabels: View {
    let recipe: SavedCameraRecipe
    @Environment(\.colorScheme) private var scheme

    private var temperatureColor: Color {
        guard let kelvin = recipe.kelvin else { return .secondary }
        if kelvin < 5000 {
            return scheme == .dark ? .cyan : Color(red: 0.10, green: 0.36, blue: 0.69)
        }
        return scheme == .dark ? .yellow : Color(red: 0.62, green: 0.30, blue: 0.04)
    }

    private var exposureColor: Color {
        guard recipe.exposureThirds != nil else { return .secondary }
        return scheme == .dark ? Color(red: 0.79, green: 0.72, blue: 1)
            : Color(red: 0.39, green: 0.26, blue: 0.68)
    }

    private func value(_ text: String, symbol: String, color: Color, icons: Bool) -> some View {
        HStack(spacing: 4) {
            if icons {
                Image(systemName: symbol).font(.caption2.weight(.medium)).accessibilityHidden(true)
            }
            Text(text).font(.caption.weight(.semibold).monospacedDigit())
        }
            .foregroundStyle(color)
            .fixedSize()
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 4)
            .padding(.vertical, 6)
            .background(color.opacity(scheme == .dark ? 0.17 : 0.085), in: RoundedRectangle(cornerRadius: 7))
    }

    @ViewBuilder private func labels(icons: Bool) -> some View {
        value(recipe.kelvin.map { "\($0) K" } ?? "保持色温", symbol: "thermometer.medium",
              color: temperatureColor, icons: icons)
        value(recipe.exposureThirds.map(Recipe.exposureLabel) ?? "保持曝光", symbol: "plusminus.circle",
              color: exposureColor, icons: icons)
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) { labels(icons: true) }
            HStack(spacing: 6) { labels(icons: false) }
            VStack(alignment: .leading, spacing: 6) { labels(icons: false) }
        }
    }
}

private struct CameraRecipeCatalogCard: View {
    @ObserveInjection var inject

    let recipe: SavedCameraRecipe
    let renderer: CameraRecipePreviewRenderer
    let showOriginal: Bool
    @State private var preview: UIImage?
    @State private var original: UIImage?
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Color.clear
                .aspectRatio(4.0 / 3.0, contentMode: .fit)
                .overlay {
                    if let image = showOriginal ? original : preview {
                        Image(uiImage: image).resizable().scaledToFill()
                    } else if failed {
                        VStack(spacing: 6) {
                            Image(systemName: "photo.badge.exclamationmark").font(.title2)
                            Text("预览暂不可用").font(.caption2)
                        }
                        .foregroundStyle(.secondary)
                    } else {
                        ProgressView()
                    }
                }
                .clipped()
                .background(AppStyle.inset)
                .overlay(alignment: .bottomLeading) {
                    Text(recipe.scene)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(.black.opacity(0.56), in: Capsule())
                        .padding(9)
                }
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(recipe.name)
                        .font(.subheadline.weight(.bold))
                        .lineLimit(2)
                    Spacer(minLength: 2)
                    Text("V\(recipe.version)").font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary)
                }
                RecipeParameterLabels(recipe: recipe)
            }
            .padding(12)
        }
        .foregroundStyle(AppStyle.ink)
        .background(AppStyle.surface, in: RoundedRectangle(cornerRadius: 20))
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityHint("查看配方参数、兼容性并应用")
        .task(id: recipe.versionID) {
            guard preview == nil else { return }
            failed = false
            do {
                let (source, result) = try await renderer.catalogPreview(for: recipe)
                try Task.checkCancellation()
                original = source.image
                preview = result.image
            } catch {
                if !Task.isCancelled { preview = nil; failed = true }
            }
        }
        .enableInjection()
    }
}

private struct CameraRecipeImagePreview: View {
    let recipe: SavedCameraRecipe
    @State private var picker: PhotosPickerItem?
    @State private var original: CameraLUTRenderedFrame?
    @State private var rendered: CameraLUTRenderedFrame?
    @State private var sourceID = UUID()
    @State private var showOriginal = false
    @State private var loadingSource = false
    @State private var rendering = false
    @State private var sourceError: String?
    @State private var renderError: String?
    @State private var renderer = CameraRecipePreviewRenderer()

    private struct PreviewID: Equatable {
        let source: UUID
        let parameters: [String: JSONValue]
    }
    private var previewID: PreviewID { PreviewID(source: sourceID, parameters: recipe.declaredValues) }
    private var displayedImage: UIImage? { showOriginal ? original?.image : (rendered?.image ?? original?.image) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Color(white: 0.06)
                .aspectRatio(4.0 / 3.0, contentMode: .fit)
                .overlay {
                    if let image = displayedImage {
                        Image(uiImage: image).resizable().scaledToFit()
                            .accessibilityLabel(showOriginal ? "预览底图原图" : "配方参数模拟预览")
                    } else if !loadingSource {
                        VStack(spacing: 8) {
                            Image(systemName: "photo").font(.title)
                            Text("选择照片作为预览底图").font(.footnote)
                        }.foregroundStyle(.white.opacity(0.7))
                    }
                }
                .overlay(alignment: .topLeading) {
                    Text(showOriginal ? "原图" : rendered == nil ? "底图" : "参数模拟")
                        .font(.caption.weight(.semibold)).foregroundStyle(.white)
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(.black.opacity(0.55), in: Capsule()).padding(12)
                }
                .overlay {
                    if loadingSource || rendering {
                        ProgressView().tint(.white).padding(14)
                            .background(.black.opacity(0.55), in: Circle())
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 18))
            Picker("预览对比", selection: $showOriginal) {
                Text("参数模拟").tag(false)
                Text("原图").tag(true)
            }
            .pickerStyle(.segmented)
            .disabled(original == nil)
            HStack(spacing: 12) {
                PhotosPicker(selection: $picker, matching: .images, preferredItemEncoding: .current) {
                    Label("更换底图", systemImage: "photo.on.rectangle")
                }
                .buttonStyle(AppSecondaryButtonStyle())
                Button("内置底图") { picker = nil }
                    .buttonStyle(.borderless)
                    .disabled(picker == nil)
            }
            if let error = sourceError ?? renderError {
                Label(error, systemImage: "exclamationmark.circle")
                    .font(.caption).foregroundStyle(.red)
            }
            Text("手机端近似模拟已配置的色温、偏移、曝光与风格细节；机内照片风格、PF3 和拍摄设置以实拍为准。")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
        .task(id: picker) {
            loadingSource = true; sourceError = nil
            defer { if !Task.isCancelled { loadingSource = false } }
            do {
                let frame: CameraLUTRenderedFrame
                if let picker {
                    guard let file = try await picker.loadTransferable(type: ImportedPhoto.self) else {
                        throw CameraError.message("无法读取所选底图，请重选照片。")
                    }
                    defer { try? FileManager.default.removeItem(at: file.url.deletingLastPathComponent()) }
                    frame = try await renderer.loadSource(file.url)
                } else {
                    guard let url = Bundle.main.url(forResource: "LUTPreviewSample", withExtension: "png") else {
                        throw CameraError.message("未找到内置底图，请选择自己的照片。")
                    }
                    frame = try await renderer.loadSource(url)
                }
                try Task.checkCancellation()
                original = frame; rendered = nil; showOriginal = false; sourceID = UUID()
            } catch {
                if !Task.isCancelled { sourceError = error.localizedDescription }
            }
        }
        .task(id: previewID) {
            guard let original else { return }
            rendering = true; renderError = nil; rendered = nil
            defer { if !Task.isCancelled { rendering = false } }
            do {
                try await Task.sleep(for: .milliseconds(120))
                let frame = try await renderer.render(original, parameters: recipe.declaredValues)
                try Task.checkCancellation()
                rendered = frame
            } catch {
                if !Task.isCancelled { renderError = error.localizedDescription }
            }
        }
    }
}

private actor CameraRecipePreviewRenderer {
    static let catalog = CameraRecipePreviewRenderer()
    private var catalogSource: CameraLUTRenderedFrame?
    private let thumbnails: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 32
        return cache
    }()

    func catalogPreview(for recipe: SavedCameraRecipe) throws -> (CameraLUTRenderedFrame, CameraLUTRenderedFrame) {
        try Task.checkCancellation()
        if catalogSource == nil,
           let url = Bundle.main.url(forResource: "LUTPreviewSample", withExtension: "png"),
           let image = CameraPhotoContent.preview(file: url, maxPixelSize: 600) {
            catalogSource = CameraLUTRenderedFrame(image: image)
        }
        guard let source = catalogSource else { throw CameraError.message("底图无法解码。") }
        let key = recipe.versionID as NSString
        if let image = thumbnails.object(forKey: key) {
            return (source, CameraLUTRenderedFrame(image: image))
        }
        let frame = try render(source, parameters: recipe.declaredValues)
        thumbnails.setObject(frame.image, forKey: key)
        return (source, frame)
    }

    private let space = CGColorSpace(name: CGColorSpace.sRGB)!
    private lazy var context = CIContext(options: [.workingColorSpace: space, .outputColorSpace: space,
                                                   .cacheIntermediates: false])

    func loadSource(_ url: URL) throws -> CameraLUTRenderedFrame {
        try Task.checkCancellation()
        guard let image = CameraPhotoContent.preview(file: url, maxPixelSize: 1280) else {
            throw CameraError.message("此照片无法生成底图预览，请选择 JPEG 或 HEIF 照片。")
        }
        try Task.checkCancellation()
        return CameraLUTRenderedFrame(image: image)
    }

    func render(_ source: CameraLUTRenderedFrame, parameters: [String: JSONValue]) throws -> CameraLUTRenderedFrame {
        try Task.checkCancellation()
        guard let cg = source.image.cgImage else { throw CameraError.message("底图无法解码。") }
        let input = CIImage(cgImage: cg)
        var output = input
        func number(_ value: JSONValue?, fallback: Double = 0) -> Double {
            guard let result = value?.number, result.isFinite else { return fallback }
            return result
        }
        func bounded(_ value: Double, _ minimum: Double, _ maximum: Double) -> Double { min(maximum, max(minimum, value)) }
        let exposure = parameters[CameraParameter.exposure.rawValue].flatMap(CameraSetting.exposureNumber) ?? 0
        if exposure.isFinite, exposure != 0 {
            output = output.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: bounded(exposure, -8, 8)])
        }
        let shift = parameters[CameraParameter.whiteBalanceShift.rawValue]
        let kelvin = number(parameters[CameraParameter.temperature.rawValue], fallback: 5500)
        let ba = bounded(number(shift?["ba"]), -20, 20)
        let mg = bounded(number(shift?["mg"]), -20, 20)
        if parameters[CameraParameter.temperature.rawValue] != nil || shift != nil {
            output = output.applyingFilter("CITemperatureAndTint", parameters: [
                "inputNeutral": CIVector(x: 6500, y: 0),
                "inputTargetNeutral": CIVector(x: bounded(6500 * 5500 / max(1, kelvin) - ba * 120, 2000, 15000), y: -mg * 3)
            ])
        }
        let style = parameters[CameraParameter.style.rawValue]?.text
        let fields = style.flatMap { parameters["picturestyle/" + $0] }
        let contrast = bounded(number(fields?["contrast"]), -10, 10)
        let saturation = bounded(number(fields?["saturation"]), -10, 10)
        output = output.applyingFilter("CIColorControls", parameters: [
            kCIInputContrastKey: max(0.2, 1 + contrast * 0.08),
            kCIInputSaturationKey: max(0, 1 + saturation * 0.12)
        ])
        let tone = bounded(number(fields?["colortone"]), -10, 10)
        if tone != 0 { output = output.applyingFilter("CIHueAdjust", parameters: [kCIInputAngleKey: tone * 0.025]) }
        if style == "monochrome" || fields?["filtereffect"] != nil || fields?["toningeffect"] != nil {
            let weights: [CGFloat]
            switch fields?["filtereffect"]?.text {
            case "yellow": weights = [0.36, 0.56, 0.08]
            case "orange": weights = [0.5, 0.45, 0.05]
            case "red": weights = [0.7, 0.25, 0.05]
            case "green": weights = [0.2, 0.72, 0.08]
            default: weights = [0.299, 0.587, 0.114]
            }
            let vector = CIVector(x: weights[0], y: weights[1], z: weights[2], w: 0)
            output = output.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": vector, "inputGVector": vector, "inputBVector": vector
            ])
            let tint: CIColor?
            switch fields?["toningeffect"]?.text {
            case "sepia": tint = CIColor(red: 0.72, green: 0.55, blue: 0.35)
            case "blue": tint = CIColor(red: 0.4, green: 0.55, blue: 0.8)
            case "purple": tint = CIColor(red: 0.65, green: 0.4, blue: 0.75)
            case "green": tint = CIColor(red: 0.45, green: 0.65, blue: 0.45)
            default: tint = nil
            }
            if let tint {
                output = output.applyingFilter("CIColorMonochrome", parameters: [kCIInputColorKey: tint, kCIInputIntensityKey: 0.35])
            }
        }
        let strength = bounded(number(fields?["sharpness_strength"]), 0, 10)
        if strength > 0 {
            let radius = bounded(number(fields?["sharpness_fineness"], fallback: 2) * 0.4, 0.4, 4)
            let threshold = bounded(number(fields?["sharpness_threshold"], fallback: 1), 1, 10)
            let sharpened = output.clampedToExtent().applyingFilter("CIUnsharpMask", parameters: [
                kCIInputRadiusKey: radius, kCIInputIntensityKey: strength * 0.16
            ]).cropped(to: input.extent)
            if threshold > 1 {
                let blurred = output.clampedToExtent().applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: radius]).cropped(to: input.extent)
                let mask = output.applyingFilter("CIDifferenceBlendMode", parameters: [kCIInputBackgroundImageKey: blurred])
                    .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 0])
                    .applyingFilter("CIColorThreshold", parameters: ["inputThreshold": (threshold - 1) * 0.008])
                output = sharpened.applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: output, kCIInputMaskImageKey: mask])
            } else { output = sharpened }
        }
        try Task.checkCancellation()
        guard let result = context.createCGImage(output, from: input.extent, format: .RGBA8, colorSpace: space) else {
            throw CameraError.message("配方预览生成失败，请重新选择底图。")
        }
        try Task.checkCancellation()
        return CameraLUTRenderedFrame(image: UIImage(cgImage: result))
    }
}

struct SavedCameraRecipeDetail: View {
    @ObserveInjection var inject

    let recipe: SavedCameraRecipe
    @ObservedObject var camera: CameraStore
    @ObservedObject private var capture: CameraCaptureStore
    @ObservedObject private var library = CameraRecipeLibrary.shared
    @State private var slotChecked = false
    @State private var omissions: Set<String> = []
    @State private var shareURL: URL?
    @State private var exportError: String?
    @State private var sourceReference: RecipeSourceReference?
    @State private var sourceMessage: String?
    @State private var checkingSource = false
    @ObservedObject private var community = CommunityService.shared
    init(recipe: SavedCameraRecipe, camera: CameraStore) { self.recipe = recipe; self.camera = camera; capture = camera.capture }
    private var application: RecipeApplicationPlan? { camera.snapshot.map { recipe.plan(for: $0, omitting: omissions) } }
    private var compatibility: [String] { recipe.compatibilityErrors(model: camera.cameraName, firmware: camera.firmware) }
    var body: some View {
        Form {
            Section("底图预览") { CameraRecipeImagePreview(recipe: recipe) }
            if !recipe.manualSettings.isEmpty {
                Section {
                    ForEach(recipe.manualSettings.keys.sorted(), id: \.self) { path in
                        VStack(alignment: .leading, spacing: 5) {
                            LabeledContent(path, value: recipe.manualSettings[path]?.text ?? "")
                            RecipeParameterHint(key: path)
                        }
                    }
                } header: { Label("机身手动设置", systemImage: "hand.tap") }
                footer: {
                    Text("清晰度请拍照后查看。高光色调优先启用时，若自动亮度优化不可选，请以高光色调优先为准。")
                }
            }
            Section(recipe.name + " · V\(recipe.version)") {
                Text(recipe.summary)
                LabeledContent("配方类型", value: recipe.kindLabel)
                LabeledContent("声明品牌", value: recipe.displayBrand)
                LabeledContent("声明机型", value: recipe.supportedModels.joined(separator: "、"))
                LabeledContent("来源", value: recipe.source)
                if let firmware = recipe.minimumFirmware { LabeledContent("最低固件要求", value: firmware) }
                LabeledContent("当前固件（设备返回）", value: camera.firmware ?? "未读取")
                Text("项目适配基线：EOS R6 Mark II / 1.7.0。作者声明与设备开放能力不代替真机验证。")
                    .font(.caption).foregroundStyle(.secondary)
                if let slot = recipe.slot {
                    Text("请将 \(recipe.styleResourceName ?? slot.fileName) 预先导入用户定义 \(slot.slotNumber)。")
                    RecipeParameterHint(key: "slot")
                    Toggle("已在当前机身核对所需槽位文件", isOn: $slotChecked)
                }
                LabeledContent("白平衡偏移", value: recipe.additionalParameters?[CameraParameter.whiteBalanceShift.rawValue].map { CameraParameter.whiteBalanceShift.label(for: $0) } ?? "保持当前值（不写入）")
            }
            if let reference = sourceReference ?? (library.recipes + library.versions + library.favorites).first(where: { $0.versionID == recipe.versionID })?.sourceReference ?? recipe.sourceReference {
                Section("社区来源版本") {
                    Text("作品 " + reference.postID + " · V\(reference.postVersion)").font(.caption)
                    Text(reference.statusLabel).font(.footnote)
                    if let date = reference.checkedAt { Text("最近核对：" + date.formatted()).font(.caption).foregroundStyle(.secondary) }
                    Text("本地参数副本保留；公开作品、样片和受限资源需以服务当前可见状态为准。")
                        .font(.caption).foregroundStyle(.secondary)
                    Button(checkingSource ? "正在核对…" : "联网核对来源状态") { Task { await refreshSource(reference) } }
                        .disabled(checkingSource || reference.server != community.serverAddress)
                    if reference.server != community.serverAddress { Text("请在社区设置切换到原来源服务后核对；不会向其他服务发送此作品信息。").font(.caption) }
                    if let sourceMessage { Text(sourceMessage).font(.caption).foregroundStyle(.secondary) }
                }
            }
            if camera.snapshot == nil { Section("配方参数（声明值）") { RecipePublicPreview(recipe: recipe) } }
            if let derivation = recipe.derivation {
                Section("衍生来源与映射记录") { RecipeDerivationSummary(record: derivation) }
            }
            Section {
                NavigationLink("按当前机型逐项映射为衍生配方") { RecipeDerivationView(source: recipe, camera: camera) }
                Text("保存独立参数版本与映射差异；近似映射不承诺同等色彩，不会自动写入相机。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("本次兼容检查与参数差异") {
                if !camera.isConnected { Button("连接相机并读取兼容能力") { PhotographyNavigation.open("connection") } }
                else {
                    Button("读取此配方所需参数") {
                        camera.refresh(parameters: Set(recipe.configuredParameterKeys.compactMap { CameraParameter(rawValue: $0) }))
                    }
                    .disabled(camera.isBusy || capture.isBusy || capture.recordingMayBeActive)
                }
                ForEach(compatibility, id: \.self) { Text($0).font(.footnote).foregroundStyle(.secondary) }
                if let application {
                    ForEach(application.fields) { field in planRow(field) }
                    ForEach(application.errors, id: \.self) { Text($0).font(.footnote).foregroundStyle(.red) }
                } else {
                    Text("读取机身参数后可检查范围与步长，未连接时仍可查看、复制和导出配方。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Text(camera.notice).font(.footnote)
                if let error = library.error { Text(error).font(.footnote).foregroundStyle(.red) }
                RecipeVerificationControl(recipe: recipe, camera: camera, capture: capture,
                                          detail: true, slotConfirmed: slotChecked, omissions: omissions)
                Text(recipe.manualSettings.isEmpty ? "写入前重新读取参数。可选项目需确认差异后才可省略。" : "自动应用可写参数并读回确认。不可写的可选项会一并列入手动设置。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                Button(library.favorites.contains(where: { $0.versionID == recipe.versionID }) ? "取消收藏此版本" : "收藏此版本") { library.toggleFavorite(recipe) }
                Button("复制为我的配方") { library.copy(recipe) }
                Button("导出配方 JSON") {
                    do {
                        let url = FileManager.default.temporaryDirectory.appendingPathComponent(recipe.id.uuidString + "-v\(recipe.version).json")
                        try JSONEncoder().encode(recipe).write(to: url, options: .atomic); shareURL = url; exportError = nil
                    } catch { shareURL = nil; exportError = error.localizedDescription }
                }
                if let shareURL { ShareLink(item: shareURL) }
                if let exportError { Text(exportError).font(.footnote).foregroundStyle(.red) }
                ForEach(library.versions.filter { $0.id == recipe.id }.sorted { $0.version > $1.version }, id: \.versionID) { version in
                    NavigationLink("历史 V\(version.version) · " + version.name) { SavedCameraRecipeDetail(recipe: version, camera: camera) }
                }
            }
        }.navigationTitle("配方详情")
            .onChange(of: camera.albumSessionID) { _, _ in slotChecked = false; omissions = [] }
            .task(id: community.serverAddress) {
                if let reference = recipe.sourceReference, reference.server == community.serverAddress { await refreshSource(reference) }
            }
        .enableInjection()
    }
    private func refreshSource(_ reference: RecipeSourceReference) async {
        guard !checkingSource else { return }
        checkingSource = true
        defer { checkingSource = false }
        do { sourceReference = try await community.refreshRecipeSource(reference); sourceMessage = nil }
        catch { sourceMessage = "暂时无法核对，保留上次状态：" + error.localizedDescription }
    }
    private func restriction(for field: RecipePlanField) -> String? {
        guard field.state == .unsupported, let parameter = field.parameter, let target = field.desired else { return nil }
        func reason(_ value: JSONValue, component: String? = nil) -> String? {
            recipeRestriction(parameter, snapshot: camera.snapshot, capabilities: camera.capabilities,
                              target: value, component: component)
        }
        if case .object(let parts) = target, parameter.pictureStyleID != nil || parameter == .whiteBalanceShift {
            let issues = parts.keys.sorted().compactMap { name -> String? in
                guard let value = parts[name], let problem = reason(value, component: name) else { return nil }
                return CameraParameter.pictureStyleFieldTitle(name) + " · " + problem
            }
            if !issues.isEmpty { return issues.joined(separator: "\n") }
            if let style = parameter.pictureStyleID {
                return "这些细节只能用于“" + CameraParameter.style.label(for: .string(style)) + "”，请先选用该照片风格。"
            }
            return "白平衡偏移需要同时设置 BA 和 GM，请核对两项是否齐全。"
        }
        if let problem = reason(target) { return problem }
        if recipe.kelvin != nil && (parameter == .whiteBalance || parameter == .temperature) {
            return "K 白平衡与色温需一起设置，另一项当前不可用，请核对两项的可选值。"
        }
        return field.reason
    }

    @ViewBuilder private func planRow(_ field: RecipePlanField) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(field.title + (field.parameter?.unit.map { "（" + $0 + "）" } ?? "")).font(.headline)
                Spacer()
                Text(field.desired == nil ? "未配置" : field.required ? "必需" : "可选").font(.caption).foregroundStyle(.secondary)
            }
            if field.parameter?.pictureStyleID != nil, case .object(let details)? = field.desired {
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 8) {
                    GridRow {
                        Text("参数").frame(maxWidth: .infinity, alignment: .leading)
                        Text("当前")
                        Text("目标")
                    }
                    .font(.caption).foregroundStyle(.secondary)
                    ForEach(CameraParameter.pictureStyleFields.filter { details[$0] != nil }, id: \.self) { key in
                        GridRow {
                            Text(CameraParameter.pictureStyleFieldTitle(key))
                            Text(field.before?[key].map { CameraParameter.pictureStyleFieldLabel(key, value: $0) } ?? "—")
                                .foregroundStyle(.secondary)
                                .gridColumnAlignment(.trailing)
                            Text(CameraParameter.pictureStyleFieldLabel(key, value: details[key] ?? .null))
                                .fontWeight(.semibold)
                                .foregroundStyle(field.before?[key] == details[key] ? Color.primary : Color.indigo)
                                .gridColumnAlignment(.trailing)
                        }
                        GridRow {
                            RecipeParameterHint(key: key).gridCellColumns(3).gridCellUnsizedAxes(.horizontal)
                        }
                    }
                    if let parameter = field.parameter, field.state == .change || field.state == .unchanged,
                       case .object(let requested)? = recipe.declaredValues[field.key] {
                        ForEach(CameraParameter.pictureStyleFields.filter { requested[$0] != nil && requested[$0] != details[$0] }, id: \.self) { key in
                            if let reason = recipeRestriction(parameter, snapshot: camera.snapshot, capabilities: camera.capabilities,
                                                              target: requested[key], component: key) {
                                RecipeRestriction(reason: CameraParameter.pictureStyleFieldTitle(key) + " · " + reason)
                                    .gridCellColumns(3).gridCellUnsizedAxes(.horizontal)
                            }
                        }
                    }
                }
                .font(.footnote.monospacedDigit())
                .padding(12)
                .background(AppStyle.inset, in: RoundedRectangle(cornerRadius: 12))
            } else {
                HStack {
                    Text(field.currentLabel).foregroundStyle(.secondary)
                    Image(systemName: "arrow.right").font(.caption2).foregroundStyle(.secondary)
                    Text(field.desiredLabel).fontWeight(.semibold)
                        .foregroundStyle(field.state == .change ? Color.indigo : Color.primary)
                }
                .font(.footnote.monospacedDigit())
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("当前" + field.currentLabel + "，目标" + field.desiredLabel)
                RecipeParameterHint(key: field.key)
            }
            Text(field.state.rawValue).font(.caption.weight(.semibold))
            if let reason = restriction(for: field) {
                RecipeRestriction(reason: reason)
            } else if let reason = field.reason {
                Text(reason).font(.caption).foregroundStyle(.secondary)
            }
            if field.desired != nil, !field.required, !(recipe.kelvin != nil && field.key == CameraParameter.whiteBalance.rawValue) {
                Toggle("本次保持当前值并接受差异", isOn: Binding(get: { omissions.contains(field.key) }, set: { enabled in
                    let keys = recipe.kelvin != nil && field.key == CameraParameter.temperature.rawValue ? [field.key, CameraParameter.whiteBalance.rawValue] : [field.key]
                    for key in keys { if enabled { omissions.insert(key) } else { omissions.remove(key) } }
                })).font(.caption)
            }
        }.padding(.vertical, 4)
    }
}

struct RecipeHistoryView: View {
    @ObserveInjection var inject

    @ObservedObject var camera: CameraStore
    @ObservedObject private var library = CameraRecipeLibrary.shared
    var body: some View {
        List(library.history) { record in
            DisclosureGroup {
                Text(record.detail).font(.footnote)
                if let omitted = record.omittedFields, !omitted.isEmpty {
                    ForEach(omitted.keys.sorted(), id: \.self) { key in
                        Text((key == "手动设置" ? "手动设置\n" : "调整版差异 · " + (CameraParameter(rawValue: key)?.title ?? key) + "：") + (omitted[key] ?? ""))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                ForEach(CameraParameter.allCases.filter { record.desired[$0] != nil }) { parameter in
                    VStack(alignment: .leading) {
                        Text(parameter.title).font(.headline)
                        Text("之前：\(record.before[parameter].map { parameter.label(for: $0) } ?? "未知") → 目标：\(record.desired[parameter].map { parameter.label(for: $0) } ?? "未知")")
                        Text("读回：\(record.actual[parameter].map { parameter.label(for: $0) } ?? "待确认")")
                        Text(record.actual[parameter] == nil ? "状态待确认" : record.actual[parameter] == record.desired[parameter] ? "已确认与目标一致" : "与目标不一致")
                    }.font(.caption)
                }
                Text("恢复在非 K 白平衡模式时不写入未生效的色温值；不会恢复或覆盖槽位文件。")
                    .font(.caption).foregroundStyle(.secondary)
                Button("恢复本次应用前的参数") { camera.restore(record) }
                    .disabled(!camera.isConnected || camera.isBusy || camera.deviceID != record.deviceID)
            } label: {
                VStack(alignment: .leading) {
                    Text(record.title).font(.headline)
                    Text(record.status).font(.caption)
                    Text(record.date.formatted()).font(.caption2).foregroundStyle(.secondary)
                }
            }
        }.navigationTitle("应用与恢复历史")
        .enableInjection()
    }
}

struct RecipeScreenshotImport: View {
    @ObserveInjection var inject

    let completion: (SavedCameraRecipe) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var picker: PhotosPickerItem?
    @State private var recognized = ""
    @State private var busy = false
    @State private var message: String?
    @State private var recipe = SavedCameraRecipe(id: UUID(), version: 1, name: "截图识别配方", summary: "", scene: "日常", kelvin: nil, exposureThirds: nil, source: "用户截图识别，待本人核对", favorite: false, updatedAt: Date(), slotEvidence: "")
    @State private var editing = false
    var body: some View {
        NavigationStack {
            Form {
                PhotosPicker(selection: $picker, matching: .images) { Label("选择配方截图", systemImage: "text.viewfinder") }
                if busy { ProgressView() }
                if !recognized.isEmpty {
                    Text(recognized).font(.caption).textSelection(.enabled)
                    Text("识别结果属于推断。无法确认的风格槽位、色温和曝光保持当前值，请先核对，再保存为本地配方。不会直接发送到相机。")
                    Button("核对识别结果") { editing = true }
                }
                if let message { Text(message) }
            }.navigationTitle("截图识别配方")
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
                .onChange(of: picker) { _, item in
                    Task {
                        busy = true; defer { busy = false }
                        do {
                            guard let file = try await item?.loadTransferable(type: ImportedPhoto.self) else { return }
                            defer { try? FileManager.default.removeItem(at: file.url.deletingLastPathComponent()) }
                            let text = try await Task.detached {
                                guard let source = CGImageSourceCreateWithURL(file.url as CFURL, nil), let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 2400] as CFDictionary) else { throw CameraError.message("截图无法读取。") }
                                let request = VNRecognizeTextRequest()
                                request.recognitionLevel = .accurate
                                request.recognitionLanguages = ["zh-Hans", "en-US"]
                                try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
                                return request.results?.compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n") ?? ""
                            }.value
                            recognized = text
                            recipe.summary = String(text.prefix(4000))
                            if let expression = try? NSRegularExpression(pattern: "(?i)([2-9][0-9]{3}|10000)\\s*K\\b"),
                               let match = expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)), let range = Range(match.range(at: 1), in: text), let kelvin = Int(text[range]), (2500...10000).contains(kelvin), kelvin % 100 == 0 {
                                recipe.kelvin = kelvin
                            } else { recipe.kelvin = nil }
                            message = text.isEmpty ? "未识别到文字，请选择清晰的参数截图。" : nil
                        } catch { message = error.localizedDescription }
                    }
                }
                .sheet(isPresented: $editing) { SavedCameraRecipeEditor(recipe: recipe) { value in completion(value); if CameraRecipeLibrary.shared.error == nil { editing = false; dismiss() } } }
        }
        .enableInjection()
    }
}


struct RecipePublicPreview: View {
    @ObserveInjection var inject

    let recipe: SavedCameraRecipe
    private var keys: [String] {
        let base = [CameraParameter.style.rawValue, CameraParameter.whiteBalance.rawValue, CameraParameter.temperature.rawValue, CameraParameter.exposure.rawValue]
        return base + recipe.declaredValues.keys.filter { !base.contains($0) }.sorted()
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(recipe.name + " · V\(recipe.version)").font(.headline)
            Text(recipe.summary)
            LabeledContent("类型", value: recipe.kindLabel)
            LabeledContent("适用场景", value: recipe.scene)
            ForEach(recipe.manualSettings.keys.sorted(), id: \.self) { path in
                LabeledContent("手动 · " + path, value: recipe.manualSettings[path]?.text ?? "")
                RecipeParameterHint(key: path)
            }
            LabeledContent("声明品牌 / 机型", value: recipe.displayBrand + " / " + recipe.supportedModels.joined(separator: "、"))
            if !recipe.displayColors.isEmpty { LabeledContent("色彩标签", value: recipe.displayColors.joined(separator: "、")) }
            if let firmware = recipe.minimumFirmware, !firmware.isEmpty { LabeledContent("最低固件", value: firmware) }
            ForEach(keys, id: \.self) { key in
                let parameter = CameraParameter(rawValue: key)
                let target = recipe.declaredValues[key]
                VStack(alignment: .leading, spacing: 3) {
                    if parameter?.pictureStyleID != nil, case .object(let details)? = target {
                        Text(parameter?.title ?? key).font(.headline)
                        ForEach(CameraParameter.pictureStyleFields.filter { details[$0] != nil }, id: \.self) { field in
                            LabeledContent(CameraParameter.pictureStyleFieldTitle(field),
                                           value: CameraParameter.pictureStyleFieldLabel(field, value: details[field] ?? .null))
                            RecipeParameterHint(key: field).padding(.bottom, 5)
                        }
                    } else {
                        LabeledContent(parameter?.title ?? key, value: target.map { parameter?.label(for: $0) ?? $0.displayText } ?? "保持当前值")
                        RecipeParameterHint(key: key)
                    }
                    if target != nil { Text(recipe.requiredKeys.contains(key) ? "必需；连接后检查是否可写" : "可选；连接后检查是否可写").font(.caption).foregroundStyle(.secondary) }
                }
            }
            if let slot = recipe.slot { Text("槽位要求：用户定义 \(slot.slotNumber) / " + (recipe.styleResourceName ?? slot.fileName)).font(.caption) }
            if let derivation = recipe.derivation {
                DisclosureGroup("衍生配方 · 来源与映射差异") { RecipeDerivationSummary(record: derivation) }
            }
            Text("未配置的项目保持当前值；白平衡偏移只有在参数中明确声明时才写入。机型、资源和参数为作者声明，须在连接后完成适配检查。")
                .font(.caption).foregroundStyle(.secondary)
        }
        .enableInjection()
    }
}
