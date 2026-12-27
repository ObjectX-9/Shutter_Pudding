import SwiftUI

struct RecipeCommunityView: View {
    @ObserveInjection var inject

    @ObservedObject var camera: CameraStore
    @ObservedObject var library: PhotographyLibrary
    let savedOnly: Bool
    let connect: () -> Void
    let discover: () -> Void
    @State private var search = ""
    @State private var category = "全部"
    @State private var order = "精选"
    @State private var showingComposer = false

    private var entries: [CommunityRecipe] {
        let filtered = library.recipes.filter { entry in
            (!savedOnly || library.savedIDs.contains(entry.id))
                && (category == "全部" || entry.category == category)
                && (search.isEmpty || "\(entry.title) \(entry.summary) \(entry.tags.joined(separator: " "))"
                    .localizedCaseInsensitiveContains(search))
        }
        return order == "最新" ? filtered.sorted { $0.order > $1.order } : filtered
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            if !savedOnly {
                AppCard {
                    VStack(alignment: .leading, spacing: 18) {
                        HStack {
                            Label("布丁灵感册", systemImage: "sparkles")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button { showingComposer = true } label: {
                                Image(systemName: "plus")
                                    .font(.headline)
                                    .foregroundStyle(AppStyle.surface)
                                    .frame(width: 44, height: 44)
                                    .background(Color.primary, in: Circle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("创建分享草稿")
                        }
                        Text("今天，想拍哪种感觉？")
                            .font(.title2.weight(.heavy))
                        Text("从一种色彩开始，把灵感带到下一次拍摄。")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        HStack(spacing: 24) {
                            summaryValue("\(library.recipes.count)", title: "灵感配方")
                            summaryValue("\(library.savedIDs.intersection(Set(library.recipes.map(\.id))).count)", title: "本机收藏")
                            Spacer(minLength: 0)
                            Image(systemName: "camera.filters")
                                .font(.system(size: 34, weight: .ultraLight))
                                .foregroundStyle(.secondary)
                        }
                        .padding(16)
                        .background(AppStyle.inset, in: RoundedRectangle(cornerRadius: 22))
                    }
                }
            }
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField(savedOnly ? "搜索收藏的配方" : "搜索色彩、场景或配方", text: $search)
                    .font(.subheadline)
                    .submitLabel(.search)
                if !search.isEmpty {
                    Button { search = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                            .frame(width: 32, height: 44)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("清除搜索")
                }
            }
            .padding(.horizontal, 16)
            .frame(minHeight: 50)
            .background(AppStyle.inset, in: Capsule())
            PhotographyChips(options: ["全部", "日常", "旅行", "人像", "街拍", "风景"], selection: $category)
            HStack {
                Text(savedOnly ? "我的收藏" : "发现好色彩")
                    .font(.title2.weight(.heavy))
                Spacer(minLength: 0)
                Menu {
                    Picker("排列方式", selection: $order) {
                        Text("精选").tag("精选")
                        Text("最新").tag("最新")
                    }
                } label: {
                    Label(order, systemImage: "arrow.up.arrow.down")
                        .font(.subheadline.weight(.medium))
                        .padding(.horizontal, 14)
                        .frame(minHeight: 44)
                        .background(AppStyle.inset, in: Capsule())
                }
            }
            if entries.isEmpty {
                AppCard {
                    VStack(spacing: 16) {
                        Image(systemName: savedOnly ? "bookmark" : "magnifyingglass")
                            .font(.largeTitle.weight(.light))
                            .frame(width: 76, height: 76)
                            .background(AppStyle.inset, in: RoundedRectangle(cornerRadius: 24))
                        Text(search.isEmpty && category == "全部" ? "把喜欢的色彩留下来" : "换一种找找看")
                            .font(.title3.weight(.bold))
                        Text(savedOnly && search.isEmpty && category == "全部"
                             ? "在配方卡片上轻点收藏，就能在这里再次找到它。"
                             : "试试其他关键词，或看看全部场景。")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                        Button {
                            if savedOnly && search.isEmpty && category == "全部" { discover() }
                            else { search = ""; category = "全部" }
                        } label: {
                            Text(savedOnly && search.isEmpty && category == "全部" ? "去发现配方" : "查看全部场景")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(AppPrimaryButtonStyle())
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                }
            } else {
                ForEach(entries) { entry in
                    CommunityRecipeCard(entry: entry, camera: camera, library: library, connect: connect)
                }
            }
            Text("编辑示例与本机草稿 · 喜欢、收藏和草稿保存在这台设备。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .sheet(isPresented: $showingComposer) {
            CommunityRecipeComposer(library: library)
                .presentationDragIndicator(.visible)
                .presentationCornerRadius(32)
        }
        .enableInjection()
    }

    private func summaryValue(_ value: String, title: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(value).font(.title2.weight(.heavy).monospacedDigit())
            Text(title).font(.caption).foregroundStyle(.secondary)
        }
    }
}

private struct CommunityRecipeCard: View {
    @ObserveInjection var inject

    let entry: CommunityRecipe
    @ObservedObject var camera: CameraStore
    @ObservedObject var library: PhotographyLibrary
    let connect: () -> Void

    var body: some View {
        AppCard {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 10) {
                    Text(entry.isDraft ? "我" : "布")
                        .font(.subheadline.weight(.bold))
                        .frame(width: 34, height: 34)
                        .background(AppStyle.inset, in: Circle())
                    VStack(alignment: .leading, spacing: 3) {
                        Text(entry.author).font(.subheadline.weight(.bold))
                        Text(entry.isDraft ? "分享草稿 · 仅本机可见" : "编辑精选 · 示例配方")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    Text(entry.category)
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(AppStyle.inset, in: Capsule())
                }
                NavigationLink {
                    CommunityRecipeDetailView(entry: entry, camera: camera, library: library, connect: connect)
                } label: {
                    VStack(alignment: .leading, spacing: 14) {
                        PhotographyCover(scene: entry.scene)
                        Text(entry.title).font(.title3.weight(.heavy))
                        Text(entry.summary)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                        HStack(spacing: 14) {
                            Label("\(entry.recipe.kelvin) K", systemImage: "sun.max")
                            Text(Recipe.exposureLabel(entry.recipe.exposureThirds))
                            Spacer(minLength: 0)
                            Image(systemName: "arrow.up.right")
                        }
                        .font(.caption.weight(.medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                HStack {
                    Text(entry.recipe.id.title)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    Button { library.toggleLiked(entry.id) } label: {
                        Label(library.likedIDs.contains(entry.id) ? "已喜欢" : "喜欢",
                              systemImage: library.likedIDs.contains(entry.id) ? "heart.fill" : "heart")
                            .font(.caption.weight(.medium))
                            .frame(minHeight: 44)
                    }
                    Button { library.toggleSaved(entry.id) } label: {
                        Label(library.savedIDs.contains(entry.id) ? "已收藏" : "收藏",
                              systemImage: library.savedIDs.contains(entry.id) ? "bookmark.fill" : "bookmark")
                            .font(.caption.weight(.medium))
                            .padding(.horizontal, 12)
                            .frame(minHeight: 44)
                            .background(AppStyle.inset, in: Capsule())
                    }
                }
                .buttonStyle(.plain)
            }
        }
        .enableInjection()
    }
}

struct CommunityRecipeDetailView: View {
    @ObserveInjection var inject

    let entry: CommunityRecipe
    @ObservedObject var camera: CameraStore
    @ObservedObject var library: PhotographyLibrary
    let connect: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                PhotographyCover(scene: entry.scene, height: 240)
                VStack(alignment: .leading, spacing: 12) {
                    Text(entry.title).font(.largeTitle.weight(.heavy))
                    Text(entry.summary).font(.body).foregroundStyle(.secondary)
                    HStack(spacing: 8) {
                        ForEach(entry.tags, id: \.self) { tag in
                            Text(tag)
                                .font(.caption.weight(.medium))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .background(AppStyle.inset, in: Capsule())
                        }
                    }
                    Text("\(entry.author) · \(entry.isDraft ? "本机草稿" : "原创编辑示例")")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                AppCard {
                    VStack(alignment: .leading, spacing: 18) {
                        Text("配方参数").font(.title2.weight(.heavy))
                        parameter("照片风格", value: entry.recipe.id.title)
                        parameter("白平衡", value: "K 色温 · \(entry.recipe.kelvin) K")
                        parameter("曝光补偿", value: Recipe.exposureLabel(entry.recipe.exposureThirds))
                        parameter("白平衡偏移", value: "保持机身当前值")
                        Divider()
                        Label("EOS R6 Mark II", systemImage: "camera")
                            .font(.subheadline.weight(.semibold))
                        Text("所需风格：\(entry.recipe.id.fileName)\n请先核对用户定义 \(entry.recipe.id.slotNumber) 的槽位内容。应用操作会选择槽位并设置色温与曝光补偿。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                if !entry.tips.isEmpty {
                    AppCard {
                        VStack(alignment: .leading, spacing: 20) {
                            Text("这样拍，更容易找到感觉").font(.title3.weight(.heavy))
                            ForEach(Array(entry.tips.enumerated()), id: \.offset) { index, tip in
                                HStack(alignment: .top, spacing: 12) {
                                    Text("\(index + 1)")
                                        .font(.caption.weight(.bold))
                                        .foregroundStyle(AppStyle.surface)
                                        .frame(width: 25, height: 25)
                                        .background(Color.primary, in: Circle())
                                    Text(tip).font(.subheadline).lineSpacing(5)
                                }
                            }
                        }
                    }
                }
                AppCard {
                    VStack(alignment: .leading, spacing: 16) {
                        Text("把灵感带到相机里").font(.title3.weight(.heavy))
                        Text("这些参数是试拍起点。光线、镜头与机身设置都会影响结果，示意插画不作为实拍色彩承诺。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        NavigationLink {
                            SavedCameraRecipeDetail(recipe: SavedCameraRecipe.make(entry), camera: camera)
                        } label: {
                            Label("查看兼容性、参数差异并应用", systemImage: "camera.filters")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(AppPrimaryButtonStyle())
                    }
                }
            }
            .padding(16)
            .padding(.bottom, AppStyle.scrollBottomPadding)
        }
        .background(AppStyle.canvas)
        .navigationTitle("配方详情")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { library.toggleSaved(entry.id) } label: {
                    Image(systemName: library.savedIDs.contains(entry.id) ? "bookmark.fill" : "bookmark")
                }
                .accessibilityLabel(library.savedIDs.contains(entry.id) ? "取消收藏" : "收藏配方")
            }
        }
        .enableInjection()
    }

    private func parameter(_ title: String, value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).foregroundStyle(.secondary)
            Spacer(minLength: 12)
            Text(value).fontWeight(.semibold).multilineTextAlignment(.trailing)
        }
        .font(.subheadline)
    }
}

private struct CommunityRecipeComposer: View {
    @ObserveInjection var inject

    @ObservedObject var library: PhotographyLibrary
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var summary = ""
    @State private var category = "日常"
    @State private var slot = StyleSlot.nc
    @State private var kelvin = 5500
    @State private var exposure = -1
    @State private var scene = PhotographyScene.street

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    PhotographyCover(scene: scene, height: 160)
                    Picker("示意封面", selection: $scene) {
                        Text("街角").tag(PhotographyScene.street)
                        Text("海边").tag(PhotographyScene.coast)
                        Text("窗光").tag(PhotographyScene.window)
                        Text("山野").tag(PhotographyScene.forest)
                        Text("建筑").tag(PhotographyScene.geometry)
                    }
                }
                Section("给灵感一个名字") {
                    TextField("配方标题", text: $title)
                    TextField("记录光线、场景与拍摄心得", text: $summary, axis: .vertical)
                        .lineLimit(3...6)
                    Picker("拍摄场景", selection: $category) {
                        ForEach(["日常", "旅行", "人像", "街拍", "风景"], id: \.self) { Text($0).tag($0) }
                    }
                }
                Section("配方参数") {
                    Picker("机内风格", selection: $slot) {
                        ForEach(StyleSlot.allCases) { Text($0.title).tag($0) }
                    }
                    Stepper("色温 \(kelvin) K", value: $kelvin, in: 2500...10000, step: 100)
                    Picker("曝光补偿", selection: $exposure) {
                        ForEach(-9...9, id: \.self) { Text(Recipe.exposureLabel($0)).tag($0) }
                    }
                    Text("使用用户定义 \(slot.slotNumber) · \(slot.fileName)")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Section {
                    Label("保存为本机分享草稿", systemImage: "square.and.pencil")
                        .font(.subheadline.weight(.semibold))
                    Text("草稿会出现在这台设备的灵感册中，保存不会向其他用户发布。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .scrollContentBackground(.hidden)
            .background(AppStyle.canvas)
            .navigationTitle("分享配方")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        library.addDraft(title: title.trimmingCharacters(in: .whitespacesAndNewlines),
                                         summary: summary, category: category, slot: slot,
                                         kelvin: kelvin, exposure: exposure, scene: scene)
                        dismiss()
                    }
                    .fontWeight(.bold)
                    .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .enableInjection()
    }
}
