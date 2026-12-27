import SwiftUI
import UniformTypeIdentifiers

private enum AppTab: String, CaseIterable {
    case today, recipes, camera, album, devices = "profile"

    var title: String {
        switch self {
        case .camera: return "拍摄"
        case .recipes: return "配方"
        case .album: return "相册"
        case .devices: return "我的"
        case .today: return "今日"
        }
    }

    var symbol: String {
        switch self {
        case .camera: return "camera.aperture"
        case .recipes: return "slider.horizontal.3"
        case .album: return "photo.on.rectangle.angled"
        case .devices: return "camera"
        case .today: return "sun.max"
        }
    }
}

enum AppStyle {
    static let canvas = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark
        ? UIColor(white: 0.06, alpha: 1) : UIColor(red: 0.96, green: 0.96, blue: 0.955, alpha: 1) })
    static let surface = Color(uiColor: .systemBackground)
    static let ink = Color(uiColor: .label)
    static let inset = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark
        ? UIColor(white: 0.13, alpha: 1) : UIColor(red: 0.95, green: 0.95, blue: 0.94, alpha: 1) })
    static let border = Color.primary.opacity(0.05)
    static let accent = Color(red: 0.35, green: 0.57, blue: 0.43)
    static let scrollBottomPadding: CGFloat = 112
}

private struct CameraLiveSession: View {
    @ObservedObject var liveView: CameraLiveViewStore
    let context: () -> CameraLiveViewContext
    let run: (CameraLiveViewContext) async -> Void

    var body: some View {
        let current = context()
        Color.clear.task(id: current) { await run(current) }
    }
}

struct ContentView: View {
    @ObserveInjection var inject

    @ObservedObject var camera: CameraStore
    @ObservedObject private var transfers: CameraTransferStore
    @ObservedObject private var capture: CameraCaptureStore
    private var liveView: CameraLiveViewStore { camera.liveView }
    @StateObject private var captureAlbum = CameraAlbumStore()
    @State private var captureReview: CameraPhoto?
    @State private var transferToast: String?
    @StateObject private var photography = PhotographyLibrary.shared
    @StateObject private var monitorLUTs = CameraLUTStore()
    @Environment(\.scenePhase) private var scenePhase
    @SceneStorage("app.selectedTab") private var selectedTab = AppTab.camera.rawValue
    @State private var showingConnection = false
    @State private var pendingConnection: CameraConnection?
    @State private var editing: Recipe?
    @State private var editingSavedRecipe: SavedCameraRecipe?
    @ObservedObject private var recipeLibrary = CameraRecipeLibrary.shared
    @State private var recipeSection = "我的配方"
    @State private var colorWorkflow = "LUT 调色"
    @State private var captureMode = "拍照"
    @State private var deviceSection = "机身"
    @State private var communitySection = "配方社区"
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var tabIndicator

    init(camera: CameraStore) {
        self.camera = camera
        transfers = camera.transfers
        capture = camera.capture
    }

    var body: some View {
        TabView(selection: $selectedTab) {
            cameraPage.tag(AppTab.camera.rawValue)
            devicePage.tag(AppTab.devices.rawValue)
            recipesPage.tag(AppTab.recipes.rawValue)
            lutsPage.tag("luts")
            albumPage.tag(AppTab.album.rawValue)
            todayPage.tag(AppTab.today.rawValue)
        }
        .id("tabs.includingLUT")
        .safeAreaInset(edge: .bottom, spacing: 0) { tabBar }
        .overlay(alignment: .top) {
            if let transferToast { Text(transferToast).font(.footnote).padding(12).background(.regularMaterial, in: Capsule()).padding(.top, 12) }
        }
        .onChange(of: transfers.completionNotice) { _, value in transferToast = value }
        .task(id: transferToast) {
            guard transferToast != nil else { return }
            do { try await Task.sleep(for: .seconds(4)); transferToast = nil } catch {}
        }
        .onAppear {
            if selectedTab != "luts", AppTab(rawValue: selectedTab) == nil { selectedTab = AppTab.camera.rawValue }
        }
        .task { await monitorLUTs.loadIfNeeded() }
        .onReceive(NotificationCenter.default.publisher(for: PhotographyNavigation.notification)) { event in
            switch event.object as? String {
            case "camera": selectedTab = AppTab.camera.rawValue
            case "album": selectedTab = AppTab.album.rawValue
            case "connection": showingConnection = true
            default: break
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .init("camera.lutsChanged"))) { _ in Task { await monitorLUTs.reload() } }
        .onChange(of: camera.isConnected) { _, connected in
            if connected { selectedTab = AppTab.camera.rawValue }
        }
        .onChange(of: selectedTab) { _, tab in
            if tab != AppTab.camera.rawValue, let client = camera.liveViewClient {
                Task { await client.releaseLiveViewPriority() }
            }
        }
        .task(id: camera.albumSessionID) {
            while !Task.isCancelled && camera.isConnected {
                do { try await Task.sleep(for: .seconds(10)) } catch { return }
                await camera.refreshPassive()
            }
        }
        .onChange(of: monitorLUTs.selection, initial: true) { _, _ in
            if liveViewContext.active { liveView.setLUT(monitorLUTs.configuration) }
        }
        .background {
            CameraLiveSession(liveView: liveView, context: { liveViewContext }) { context in
                if context.paused { await camera.liveViewClient?.releaseLiveViewPriority() }
                let client = context.active && !context.busy && !context.paused ? camera.liveViewClient : nil
                if client != nil { liveView.setLUT(monitorLUTs.configuration) }
                await liveView.run(client: client, stopImmediately: context.busy || context.paused || scenePhase == .background || !camera.isConnected)
            }
        }
        .onChange(of: transfers.latestSyncedPhoto) { _, photo in
            guard let photo, selectedTab == AppTab.camera.rawValue, captureMode == "拍照",
                  scenePhase == .active, !showingConnection, editing == nil else { return }
            if photo.isRAW, let current = captureReview, !current.isRAW,
               current.url.deletingPathExtension().lastPathComponent == photo.url.deletingPathExtension().lastPathComponent {
                return
            }
            captureAlbum.attachLocal(transfers.localPhotos)
            captureReview = photo
        }
        .fullScreenCover(item: $captureReview) { photo in
            CameraPhotoDetailView(photo: photo, album: captureAlbum, transfers: transfers)
                .id(photo.id)
        }
        .sheet(isPresented: $showingConnection, onDismiss: {
            if let connection = pendingConnection {
                pendingConnection = nil
                camera.connect(connection)
            }
        }) {
            ConnectionView(connect: { pendingConnection = $0 }, prepareUSB: { camera.disconnect() })
                .presentationDragIndicator(.visible)
                .presentationCornerRadius(32)
        }
        .sheet(item: Binding(get: { camera.pairingRequest }, set: {
            if $0 == nil { camera.cancelPairing() }
        })) { request in
            CameraPairingView(request: request,
                              confirm: { try camera.confirmPairing(request) },
                              cancel: { camera.cancelPairing() })
                .presentationDragIndicator(.visible)
                .presentationCornerRadius(32)
        }
        .sheet(item: $editingSavedRecipe) { recipe in SavedCameraRecipeEditor(recipe: recipe, snapshot: camera.snapshot) { recipeLibrary.save($0) } }
        .sheet(item: $editing) { recipe in
            RecipeEditor(recipe: recipe) { camera.save($0) }
                .presentationDragIndicator(.visible)
                .presentationCornerRadius(32)
        }
        .enableInjection()
    }

    private var learningContent: some View {
        PhotographyLearningContent(camera: camera, library: photography,
                                   connect: { showingConnection = true },
                                   openCamera: { selectedTab = AppTab.camera.rawValue },
                                   openAlbum: { selectedTab = AppTab.album.rawValue })
    }

    private var learningPage: some View {
        ScrollView {
            learningContent
                .padding(16)
                .padding(.bottom, AppStyle.scrollBottomPadding)
        }
        .background(AppStyle.canvas)
        .navigationTitle("拍摄教学")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
    }

    private var communityPage: some View {
        page(title: "社区", subtitle: "发现好色彩，也学会拍出自己的画面") {
            AppSegmentedControl(options: ["配方社区", "拍摄教学"], selection: $communitySection)
            if communitySection == "拍摄教学" {
                learningContent
            } else {
                RecipeCommunityView(camera: camera, library: photography, savedOnly: false,
                                    connect: { showingConnection = true },
                                    discover: { communitySection = "配方社区" })
            }
        }
    }

    private var recipesPage: some View {
        page(title: "配方", subtitle: "发现喜欢的色彩，带到你的相机里") {
            AppSegmentedControl(options: ["我的配方", "收藏", "手机暗房", "社区"], selection: $recipeSection)
            if recipeSection == "我的配方" {
                inCameraRecipes
            } else if recipeSection == "收藏" {
                recipeDiscovery
            } else if recipeSection == "手机暗房" {
                AppSegmentedControl(options: ["LUT 调色", "胶片模拟"], selection: $colorWorkflow)
                phoneColorWorkspace
            } else {
                NavigationLink("打开作品与配方社区") { CommunityFeedView(camera: camera) }
                RecipeCommunityView(camera: camera, library: photography, savedOnly: false,
                                    connect: { showingConnection = true }, discover: {})
            }
        }
    }

    private var lutsPage: some View {
        page(title: "LUT 库", subtitle: "按风格发现色彩，选一个开始调色") {
            CameraLUTLibraryView()
        }
    }

    private var todayPage: some View {
        page(title: "今日", subtitle: "连接相机，选择色彩，完成一次拍摄") {
            connectionCard
            AppCard {
                VStack(alignment: .leading, spacing: 16) {
                    NavigationLink { CameraRecipeLibraryView(camera: camera) } label: { menuRow("机内配方库", subtitle: "我的配方、版本与应用记录", symbol: "slider.horizontal.3") }
                    NavigationLink { PhotoDarkroomView() } label: { menuRow("手机 LUT 调色", subtitle: "导入照片与 LUT，导出处理副本", symbol: "camera.filters") }
                    NavigationLink { PhotoDarkroomView(filmMode: true) } label: { menuRow("RAW 胶片暗房", subtitle: "系统解码、胶片与相纸质感", symbol: "film") }
                    Button { selectedTab = AppTab.camera.rawValue } label: { menuRow("开始拍摄", subtitle: "遥控快门与监看辅助", symbol: "camera") }
                }.buttonStyle(.plain)
            }
            NavigationLink { learningPage } label: {
                AppCard { menuRow("拍摄教学 · 继续学习", subtitle: photography.resumeCourse?.title ?? "从连接开始", symbol: "book") }
            }.buttonStyle(.plain)
            NavigationLink { CommunityFeedView(camera: camera) } label: {
                AppCard { menuRow("作品与配方社区", subtitle: "发现、发布与交流", symbol: "person.2") }
            }.buttonStyle(.plain)
            NavigationLink { CameraTransferView(transfers: transfers) } label: {
                AppCard { menuRow("近期作品与传输", subtitle: "本地已有 \(transfers.localPhotos.count + LocalPhotoLibrary.shared.photos.count) 项素材", symbol: "photo.on.rectangle") }
            }.buttonStyle(.plain)
        }
    }

    @ViewBuilder private var inCameraRecipes: some View {
        CameraRecipeCatalogView(camera: camera) { editingSavedRecipe = $0 }
        DisclosureGroup("应用前须知") {
            Text("用户定义 1–3 需要先准备槽位文件。未声明 BA / GM 偏移的配方沿用机身当前值；声明偏移时逐项核对范围并读回。")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.top, 8)
        }
        .font(.subheadline)
        AppCard {
            DisclosureGroup {
                VStack(alignment: .leading, spacing: 16) {
                    Text("固定机位，对准同一场景，比较不同色彩。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    ForEach(ComparisonRecipe.presets) { preset in
                        VStack(alignment: .leading, spacing: 12) {
                            HStack {
                                Text(preset.title).font(.headline)
                                Spacer()
                                Text("\(preset.kelvin) K · 0 EV")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            NavigationLink { SavedCameraRecipeDetail(recipe: SavedCameraRecipe.make(preset), camera: camera) } label: {
                                Text("检查差异并应用这个效果").frame(maxWidth: .infinity)
                            }
                            .buttonStyle(AppPrimaryButtonStyle())
                        }
                        .padding(14)
                        .background(AppStyle.inset, in: RoundedRectangle(cornerRadius: 20))
                    }
                }
                .padding(.top, 16)
            } label: {
                Label("效果对照", systemImage: "circle.lefthalf.filled")
                    .font(.headline)
            }
        }
        AppCard {
            DisclosureGroup {
                VStack(spacing: 16) {
                    AppSegmentedControl(options: ["LUT 调色", "胶片模拟"], selection: $colorWorkflow)
                    phoneColorWorkspace
                }
                .padding(.top, 16)
            } label: {
                Label("后期色彩工具", systemImage: "camera.filters")
                    .font(.headline)
            }
        }
    }

    private var recipeDiscovery: some View {
        VStack(alignment: .leading, spacing: 20) {
            AppCard {
                VStack(alignment: .leading, spacing: 16) {
                    NavigationLink("已收藏的本地配方版本") { CameraRecipeLibraryView(camera: camera, initialCategory: "收藏") }
                    NavigationLink("已收藏的社区作品与配方版本") { CommunityFeedView(camera: camera, initialScope: "收藏") }
                }
            }
            RecipeCommunityView(camera: camera, library: photography, savedOnly: true,
                                connect: { showingConnection = true },
                                discover: {
                                    communitySection = "配方社区"
                                    recipeSection = "社区"
                                    selectedTab = AppTab.recipes.rawValue
                                })
        }
    }

    private var phoneColorWorkspace: some View {
        PhotoDarkroomView(filmMode: colorWorkflow == "胶片模拟", embedded: true)
            .id(colorWorkflow)
    }

    private var liveViewContext: CameraLiveViewContext {
        CameraLiveViewContext(active: selectedTab == AppTab.camera.rawValue && scenePhase == .active && camera.isConnected && !capture.reviewing && captureReview == nil,
                              connectionID: camera.albumSessionID,
                              busy: capture.requiresExclusiveAccess || transfers.isReceivingPhoto,
                              paused: liveView.isPaused, retryID: liveView.retryID)
    }

    private var cameraPage: some View {
        page(title: "拍摄", subtitle: "取景、相机参数与当前配方") {
            AppSegmentedControl(options: ["拍照", "视频"], selection: $captureMode)
            CameraLiveViewPanel(camera: camera, liveView: liveView, luts: monitorLUTs,
                                connect: { showingConnection = true },
                                chooseRecipe: {
                                    recipeSection = "我的配方"
                                    selectedTab = AppTab.recipes.rawValue
                                })
            notice
            if let snapshot = camera.snapshot {
                currentSettings(snapshot)
            } else if camera.isConnected {
                Button("读取当前拍摄参数") { camera.refresh(parameters: Set(visibleParameters)) }
                    .buttonStyle(AppPrimaryButtonStyle())
                    .disabled(camera.isBusy || capture.isBusy || capture.recordingMayBeActive)
            } else {
                AppCard {
                    VStack(alignment: .leading, spacing: 12) {
                        Label("连接后查看相机当前设置", systemImage: "wifi")
                            .font(.headline)
                        Text("同步照片风格、白平衡与曝光补偿。")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Button("连接相机") { showingConnection = true }
                            .buttonStyle(AppPrimaryButtonStyle())
                            .disabled(camera.isBusy)
                    }
                }
            }
            HStack(spacing: 12) {
                Button {
                    recipeSection = "我的配方"
                    selectedTab = AppTab.recipes.rawValue
                } label: {
                    Label("配方", systemImage: "slider.horizontal.3")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .background(AppStyle.surface, in: Capsule())
                }
                Button { selectedTab = AppTab.album.rawValue } label: {
                    Label("相册", systemImage: "photo")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .background(AppStyle.surface, in: Capsule())
                }
            }
            .buttonStyle(.plain)
            lensInformation
            sectionHeading("拍摄控制")
            CameraCaptureControls(camera: camera, capture: camera.capture, movie: captureMode == "视频")
            MonitorAssistPanel(liveView: liveView)

        }
    }

    private var albumPage: some View {
        CameraAlbumView(camera: camera) { showingConnection = true }
    }

    private var devicePage: some View {
        page(title: "相机", subtitle: "机身信息、镜头与扩展工具") {
            AppSegmentedControl(options: ["机身", "镜头", "插件"], selection: $deviceSection)
            if deviceSection == "机身" {
                connectionCard
                AppCard {
                    VStack(alignment: .leading, spacing: 18) {
                        sectionHeading("机身信息")
                        LabeledContent(camera.isConnected ? "当前机型" : "目标机型", value: camera.cameraName ?? "EOS R6 Mark II")
                        LabeledContent("固件版本", value: camera.firmware ?? "未读取")
                        LabeledContent("连接状态", value: camera.isConnected ? "已连接" : camera.isBusy ? "正在连接" : "未连接")
                        if let date = camera.lastSyncedAt { LabeledContent("最近同步", value: date.formatted(date: .omitted, time: .standard)) }
                        NavigationLink("设备、权限、缓存与反馈") { ProductSettingsView(camera: camera) }
                        NavigationLink("社区账号、发布与屏蔽名单") { CommunityAccountView() }
                        Button { showingConnection = true } label: {
                            menuRow("连接设置", subtitle: "管理相机地址与认证方式", symbol: "wifi")
                        }
                        .buttonStyle(.plain)
                        .disabled(camera.isBusy)
                    }
                    .font(.subheadline)
                }
                AppCard {
                    VStack(spacing: 18) {
                        Button {
                            recipeSection = "收藏"
                            selectedTab = AppTab.recipes.rawValue
                        } label: {
                            menuRow("我的收藏", subtitle: "保存在本机的灵感配方", symbol: "bookmark")
                        }
                        NavigationLink { CommunityFeedView(camera: camera, initialScope: "我的") } label: {
                            menuRow("我的发布", subtitle: "作品版本、草稿与审核状态", symbol: "square.and.pencil")
                        }
                        NavigationLink {
                            learningPage
                        } label: {
                            menuRow("学习记录", subtitle: "已学 \(photography.completedCount) 节 · 练习与笔记", symbol: "book.closed")
                        }
                    }
                    .buttonStyle(.plain)
                }
            } else if deviceSection == "镜头" {
                lensInformation
                AppCard {
                    VStack(alignment: .leading, spacing: 16) {
                        sectionHeading("读懂镜头与画面")
                        Text("从照片详情查看文件记录的镜头、焦距、光圈与快门，再结合画面复盘。")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Button { selectedTab = AppTab.album.rawValue } label: {
                            Label("去相册查看镜头参数", systemImage: "photo")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(AppPrimaryButtonStyle())
                    }
                }
            } else {
                AppCard {
                    VStack(alignment: .leading, spacing: 20) {
                        sectionHeading("拍摄与监看插件")
                        HStack(spacing: 12) {
                            Image(systemName: "viewfinder")
                                .font(.title2)
                                .frame(width: 48, height: 48)
                                .background(AppStyle.inset, in: RoundedRectangle(cornerRadius: 16))
                            VStack(alignment: .leading, spacing: 5) {
                                Text("实时取景").font(.headline.weight(.bold))
                                Text("画面接收、暂停与继续").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                            Text("已内置").font(.caption.weight(.medium))
                        }
                        Button { selectedTab = AppTab.camera.rawValue } label: {
                            Text("打开实时拍摄").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(AppPrimaryButtonStyle())
                    }
                }
                AppCard {
                    VStack(alignment: .leading, spacing: 18) {
                        sectionHeading("LUT 监看")
                        Text("管理实时画面的色彩效果与强度。")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        CameraLUTControls(store: monitorLUTs)
                    }
                }
                AppCard {
                    VStack(spacing: 20) {
                        Text("波形、伪色、峰值、斑马纹与构图线已集成到拍摄页面。")
                        Button("进入监看辅助") { selectedTab = AppTab.camera.rawValue }
                    }
                }
            }
        }
    }

    private var lensInformation: some View {
        AppCard {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Label("实时镜头信息", systemImage: "camera.aperture").font(.title3.weight(.heavy))
                    Spacer()
                    if camera.isReadingLens { ProgressView() }
                    else {
                        Button("重新读取") { camera.refreshLens() }
                            .disabled(!camera.isConnected || camera.isBusy || capture.isBusy || !camera.capabilities.contains(where: { $0.id == "devicestatus/lens" && $0.canRead }))
                    }
                }
                if !camera.isConnected {
                    Text("连接相机后读取已安装镜头的名称与状态。").foregroundStyle(.secondary)
                } else if let error = camera.telemetryErrors["devicestatus/lens"] {
                    Text("镜头信息读取失败：" + error).font(.footnote).foregroundStyle(.red)
                } else if let lens = camera.telemetry["devicestatus/lens"] {
                    let name = lens["name"]?.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    LabeledContent("镜头名称", value: lens["mount"]?.boolean == false ? "未安装镜头" : name.isEmpty ? "机身未返回镜头名称" : name)
                    LabeledContent("安装状态（设备返回）", value: lens["mount"]?.boolean.map { $0 ? "已安装" : "未安装" } ?? "未返回安装状态")
                } else if camera.isBusy || camera.isReadingLens {
                    Text("正在读取镜头信息…").foregroundStyle(.secondary)
                } else {
                    Text(camera.capabilities.contains(where: { $0.id == "devicestatus/lens" && $0.canRead }) ? "尚未取得镜头信息，可点重新读取。" : "当前设备未开放镜头信息读取接口。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                LabeledContent("电池状态（设备返回）", value: camera.telemetry["devicestatus/battery"]?.displayText ?? "未读取")
                LabeledContent("可记录张数 / 时间", value: camera.telemetry["shooting/information/recordable"]?.displayText ?? "未读取")
                Text("缺失的焦距与合焦状态保持未知。照片详情展示原文件中的镜头和拍摄信息。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .font(.subheadline)
        }
    }

    private func page<Content: View>(title: String, subtitle: String,
                                    @ViewBuilder content: () -> Content) -> some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    HStack(alignment: .center, spacing: 12) {
                        VStack(alignment: .leading, spacing: 7) {
                            Text(title).font(.largeTitle.weight(.heavy))
                                .accessibilityAddTraits(.isHeader)
                            Text(subtitle)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                        Button {
                            if selectedTab == AppTab.devices.rawValue { showingConnection = true }
                            else {
                                deviceSection = "机身"
                                selectedTab = AppTab.devices.rawValue
                            }
                        } label: {
                            Image(systemName: "camera")
                                .font(.system(size: 21, weight: .regular))
                                .frame(width: 48, height: 48)
                                .background(AppStyle.surface, in: Circle())
                                .overlay(alignment: .bottomTrailing) {
                                    Circle()
                                        .fill(camera.isConnected ? AppStyle.accent : Color.secondary)
                                        .frame(width: 9, height: 9)
                                        .overlay(Circle().stroke(AppStyle.canvas, lineWidth: 2))
                                        .padding(2)
                                }
                        }
                        .buttonStyle(.plain)
                        .disabled(camera.isBusy)
                        .accessibilityLabel("设备与连接设置")
                    }
                    .padding(.top, 16)
                    content()
                }
                .padding(.horizontal, 16)
                .padding(.bottom, AppStyle.scrollBottomPadding)
            }
            .scrollIndicators(.hidden)
            .background(AppStyle.canvas)
            .toolbar(.hidden, for: .navigationBar)
            .toolbar(.hidden, for: .tabBar)
        }
    }

    private var tabBar: some View {
        HStack(spacing: 10) {
            Button { selectedTab = AppTab.camera.rawValue } label: {
                VStack(spacing: 3) {
                    Image(systemName: "camera.aperture")
                        .font(.system(size: 26, weight: .regular))
                    Text("拍摄").font(.system(size: 10, weight: .bold))
                }
                .foregroundStyle(selectedTab == AppTab.camera.rawValue ? AppStyle.surface : Color.primary)
                .frame(width: 64, height: 64)
                .background(selectedTab == AppTab.camera.rawValue ? AppStyle.ink : AppStyle.surface, in: Circle())
                .shadow(color: .black.opacity(0.05), radius: 16, y: 6)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("实时拍摄")
            .accessibilityAddTraits(selectedTab == AppTab.camera.rawValue ? .isSelected : [])
            HStack(spacing: 2) {
                ForEach([
                    (id: "today", title: "今日", symbol: "sun.max"),
                    (id: "recipes", title: "配方", symbol: "slider.horizontal.3"),
                    (id: "luts", title: "LUT", symbol: "camera.filters"),
                    (id: "album", title: "相册", symbol: "photo.on.rectangle.angled"),
                    (id: "profile", title: "我的", symbol: "camera")
                ], id: \.id) { tab in
                    Button { selectedTab = tab.id } label: {
                        VStack(spacing: 5) {
                            Image(systemName: tab.symbol).font(.system(size: 20, weight: .medium))
                            Text(tab.title).font(.caption.weight(.bold))
                        }
                        .foregroundStyle(selectedTab == tab.id ? AppStyle.surface : Color.primary)
                        .frame(maxWidth: .infinity, minHeight: 56)
                        .background {
                            if selectedTab == tab.id {
                                Capsule()
                                    .fill(AppStyle.ink)
                                    .matchedGeometryEffect(id: "selectedTab", in: tabIndicator)
                            }
                        }
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selectedTab == tab.id ? .isSelected : [])
                }
            }
            .padding(4)
            .background(AppStyle.surface, in: Capsule())
            .shadow(color: .black.opacity(0.05), radius: 16, y: 6)
        }
        .animation(reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.85), value: selectedTab)
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 8)
        .background(alignment: .bottom) {
            Color.clear
                .frame(height: 8)
                .background(.ultraThinMaterial, ignoresSafeAreaEdges: .bottom)
                .allowsHitTesting(false)
        }
    }

    private var connectionCard: some View {
        AppCard {
            VStack(alignment: .leading, spacing: 20) {
                HStack(alignment: .center, spacing: 14) {
                    Image(systemName: "camera.fill")
                        .font(.system(size: 26, weight: .regular))
                        .frame(width: 58, height: 58)
                        .background(AppStyle.inset, in: RoundedRectangle(cornerRadius: 20))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(camera.cameraName ?? "EOS R6 Mark II")
                            .font(.headline.weight(.bold))
                        Label(camera.isConnected ? "已连接，随时准备记录" : camera.isBusy ? "正在连接相机…" : "等待与你的相机相遇", systemImage: camera.isConnected ? "wifi" : "wifi.slash")
                            .font(.caption)
                            .foregroundStyle(camera.isConnected ? AppStyle.accent : Color.secondary)
                        if let firmware = camera.firmware {
                            Text("固件 \(firmware)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 0)
                }
                if let snapshot = camera.snapshot {
                    HStack(spacing: 8) {
                        settingTile("照片风格", value: snapshot.styleLabel)
                        settingTile("白平衡", value: snapshot.whiteBalanceLabel)
                        settingTile("曝光补偿", value: snapshot.exposureLabel)
                    }
                }
                if camera.isBusy {
                    HStack(spacing: 12) {
                        ProgressView().tint(.primary)
                        Text("正在与相机通信…").font(.subheadline)
                        Spacer(minLength: 0)
                        Button("中断") { camera.disconnect() }
                            .font(.subheadline.weight(.medium))
                            .frame(minHeight: 44)
                    }
                } else if camera.isConnected {
                    HStack(spacing: 12) {
                        Button { camera.refresh() } label: {
                            Label("同步当前设置", systemImage: "arrow.clockwise")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(AppPrimaryButtonStyle())
                        Button("断开") { camera.disconnect() }
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .frame(minWidth: 44, minHeight: 44)
                    }
                } else {
                    Button { showingConnection = true } label: {
                        Label("连接我的相机", systemImage: "wifi")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(AppPrimaryButtonStyle())
                }
                notice
            }
        }
    }

    private var notice: some View {
        Label {
            Text(camera.notice).font(.footnote)
        } icon: {
            Image(systemName: camera.noticeKind == .error ? "exclamationmark.circle" :
                    camera.noticeKind == .success ? "checkmark.circle" : "info.circle")
        }
        .foregroundStyle(camera.noticeKind == .error ? Color.red : Color.secondary)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }

    private var visibleParameters: [CameraParameter] {
        CameraParameter.allCases.filter {
            $0.pictureStyleID == nil && (captureMode == "视频" || ![.movieQuality, .soundRecording, .soundLevel, .windFilter, .attenuator].contains($0))
        }
    }

    private func currentSettings(_ snapshot: CameraSnapshot) -> some View {
        AppCard {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Label("相机当前设置", systemImage: "camera.aperture")
                    .font(.headline.weight(.bold))
                    Spacer()
                    Button { camera.refresh(parameters: Set(visibleParameters)) } label: {
                        Image(systemName: "arrow.clockwise").frame(width: 44, height: 44)
                    }
                    .disabled(camera.isBusy)
                    .accessibilityLabel("同步相机当前设置")
                }
                ForEach(visibleParameters) { parameter in
                    if let setting = snapshot.setting(for: parameter) {
                        if parameter == .whiteBalanceShift {
                            NavigationLink { CameraWhiteBalanceShiftView(camera: camera) } label: {
                                LabeledContent(parameter.title, value: parameter.label(for: setting.value))
                            }.disabled(camera.isBusy)
                        } else { parameterControl(parameter, setting: setting, snapshot: snapshot) }
                        Divider()
                    }
                }
                NavigationLink("参数知识与拍摄练习") { learningPage }
                if let latest = CameraRecipeLibrary.shared.history.first(where: { $0.deviceID == camera.deviceID }) {
                    Text("最近配方：\(latest.title) · " + (latest.desired.allSatisfy { snapshot.setting(for: $0.key)?.value == $0.value } ? latest.status : "机身参数已变化，需重新核对"))
                        .font(.footnote)
                }
                Text("可选值随相机模式和镜头变化，灰色参数当前不可调。色温需先将白平衡切换为 K 色温。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                if snapshot.exposureIsLocked {
                    Text("当前曝光补偿范围受限。M 档请使用 Auto ISO，或切换到 Av / P。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .font(.subheadline)
        }
    }

    private func parameterControl(_ parameter: CameraParameter, setting: CameraSetting,
                                  snapshot: CameraSnapshot) -> some View {
        let options = setting.selectableValues
        let locked = !options.contains(where: { $0 != setting.value })
            || (parameter == .temperature && snapshot.whiteBalance.value.text != "colortemp")
        return HStack {
            Text(parameter.title)
            Spacer()
            Menu {
                ForEach(options.indices, id: \.self) { index in
                    Button { camera.set(parameter, value: options[index]) } label: {
                        if options[index] == setting.value {
                            Label(parameter.label(for: options[index]), systemImage: "checkmark")
                        } else {
                            Text(parameter.label(for: options[index]))
                        }
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Text(parameter.label(for: setting.value))
                    Image(systemName: locked ? "lock.fill" : "chevron.up.chevron.down")
                        .font(.caption2)
                }
                .frame(minHeight: 44)
                .foregroundStyle(locked ? Color.secondary : Color.primary)
            }
            .disabled(camera.isBusy || locked)
            .accessibilityLabel("\(parameter.title)，\(parameter.label(for: setting.value))")
        }
    }

    private func settingTile(_ title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption2).foregroundStyle(.secondary)
            Text(value).font(.caption.weight(.semibold).monospacedDigit())
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(AppStyle.inset, in: RoundedRectangle(cornerRadius: 16))
    }

    private func sectionHeading(_ title: String) -> some View {
        Text(title).font(.title2.weight(.heavy))
            .accessibilityAddTraits(.isHeader)
    }

    private var pendingBadge: some View {
        Text("待开放")
            .font(.caption2.weight(.medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(AppStyle.inset, in: Capsule())
    }

    private func pendingRow(_ title: String, subtitle: String, symbol: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.title3)
                .frame(width: 48, height: 48)
                .background(AppStyle.inset, in: RoundedRectangle(cornerRadius: 16))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.subheadline.weight(.bold))
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            pendingBadge
        }
    }

    private func menuRow(_ title: String, subtitle: String, symbol: String) -> some View {
        HStack(spacing: 14) {
            Image(systemName: symbol)
                .font(.title3)
                .frame(width: 48, height: 48)
                .background(AppStyle.inset, in: RoundedRectangle(cornerRadius: 16))
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.headline.weight(.bold))
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Image(systemName: "chevron.right")
                .font(.caption.weight(.bold))
                .foregroundStyle(.secondary)
                .frame(width: 30, height: 30)
                .background(AppStyle.inset, in: Circle())
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
    }
}

struct AppCard<Content: View>: View {
    @ObserveInjection var inject

    let content: Content

    init(@ViewBuilder content: () -> Content) { self.content = content() }

    var body: some View {
        content
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(AppStyle.surface, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
            .shadow(color: .black.opacity(0.025), radius: 16, y: 8)
        .enableInjection()
    }
}

struct AppSegmentedControl: View {
    @ObserveInjection var inject

    let options: [String]
    @Binding var selection: String

    var body: some View {
        HStack(spacing: 4) {
            ForEach(options, id: \.self) { option in
                Button { selection = option } label: {
                    Text(option)
                        .font(.subheadline.weight(selection == option ? .bold : .medium))
                        .foregroundStyle(selection == option ? AppStyle.surface : Color.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .background {
                            if selection == option { Capsule().fill(AppStyle.ink) }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selection == option ? .isSelected : [])
            }
        }
        .padding(4)
        .background(AppStyle.inset, in: Capsule())
        .enableInjection()
    }
}

struct AppPrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.bold))
            .multilineTextAlignment(.center)
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .frame(minHeight: 50)
            .foregroundStyle(AppStyle.surface)
            .background(AppStyle.ink, in: Capsule())
            .contentShape(Capsule())
            .opacity(isEnabled ? (configuration.isPressed ? 0.75 : 1) : 0.35)
    }
}

struct AppSecondaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .multilineTextAlignment(.center)
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(minHeight: 50)
            .foregroundStyle(AppStyle.ink)
            .background(AppStyle.inset, in: Capsule())
            .overlay(Capsule().strokeBorder(AppStyle.border, lineWidth: 1))
            .contentShape(Capsule())
            .opacity(isEnabled ? (configuration.isPressed ? 0.75 : 1) : 0.35)
    }
}

private struct RecipeArtwork: View {
    @ObserveInjection var inject

    let slot: StyleSlot
    let size: CGFloat

    private var label: String {
        switch slot {
        case .nc: return "NC"
        case .cc: return "CC"
        case .ricoh: return "GR"
        }
    }

    private var color: Color {
        switch slot {
        case .nc: return .brown
        case .cc: return .blue
        case .ricoh: return .green
        }
    }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 18)
                .fill(color.opacity(0.09))
            Text(label)
                .font(.system(.title2, design: .serif, weight: .bold))
                .tracking(-1)
                .padding(.leading, 4)
        }
        .overlay(alignment: .leading) {
            VStack(spacing: 5) {
                ForEach(0..<3) { _ in
                    RoundedRectangle(cornerRadius: 1)
                        .fill(color.opacity(0.25))
                        .frame(width: 3, height: 5)
                }
            }
            .padding(.leading, 6)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
        .enableInjection()
    }
}

private struct RecipeCard: View {
    @ObserveInjection var inject

    let recipe: Recipe
    let canApply: Bool
    let isApplying: Bool
    let canEdit: Bool
    let apply: () -> Void
    let edit: () -> Void

    var body: some View {
        AppCard {
            VStack(alignment: .leading, spacing: 20) {
                HStack(alignment: .center, spacing: 14) {
                    RecipeArtwork(slot: recipe.id, size: 60)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(recipe.id.title).font(.title2.weight(.bold))
                        Text(recipe.id.subtitle).font(.footnote).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    Button(action: edit) {
                        Image(systemName: "slider.horizontal.3")
                            .frame(width: 44, height: 44)
                            .background(AppStyle.inset, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("调整\(recipe.id.title)配方")
                    .disabled(!canEdit)
                }
                HStack(spacing: 0) {
                    recipeValue("色温", value: "\(recipe.kelvin) K")
                    Divider().frame(height: 28)
                    recipeValue("曝光补偿", value: Recipe.exposureLabel(recipe.exposureThirds))
                    Divider().frame(height: 28)
                    recipeValue("机内位置", value: "用户定义 \(recipe.id.slotNumber)")
                }
                .padding(.vertical, 16)
                .background(AppStyle.inset, in: RoundedRectangle(cornerRadius: 20))
                Text("所需风格 · \(recipe.id.fileName)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                Button(action: apply) {
                    HStack(spacing: 8) {
                        if isApplying { ProgressView().tint(AppStyle.surface) }
                        else { Image(systemName: "wand.and.stars") }
                        Text(isApplying ? "正在应用…" : "应用这套配方")
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(AppPrimaryButtonStyle())
                .disabled(!canApply)
            }
        }
        .enableInjection()
    }

    private func recipeValue(_ title: String, value: String) -> some View {
        VStack(spacing: 6) {
            Text(value).font(.subheadline.weight(.bold).monospacedDigit())
            Text(title).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }
}

private struct RecipeEditor: View {
    @ObserveInjection var inject

    @State var recipe: Recipe
    let save: (Recipe) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("机内位置", value: "用户定义 \(recipe.id.slotNumber)")
                    Text(recipe.id.fileName).foregroundStyle(.secondary)
                }
                Section {
                    Stepper(value: $recipe.kelvin, in: 2500...10000, step: 100) {
                        LabeledContent("色温", value: "\(recipe.kelvin) K")
                    }
                    Picker("曝光补偿", selection: $recipe.exposureThirds) {
                        ForEach(-9...9, id: \.self) { value in
                            Text(Recipe.exposureLabel(value)).tag(value)
                        }
                    }
                } footer: {
                    Text("应用时会切换为 K 色温白平衡，白平衡偏移沿用相机当前值。曝光补偿以相机当前模式允许的范围为准。")
                }
                Section {
                    Button("恢复这套配方的起始参数") {
                        if let original = Recipe.defaults.first(where: { $0.id == recipe.id }) { recipe = original }
                    }
                } footer: {
                    Text("保存仅更新手机里的配方。回到配方页点「应用这套配方」才会更改相机。")
                }
            }
            .scrollContentBackground(.hidden)
            .background(AppStyle.canvas)
            .navigationTitle("调整\(recipe.id.title)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save(recipe); dismiss() }
                        .fontWeight(.semibold)
                }
            }
        }
        .enableInjection()
    }
}

struct CameraLUTLibraryView: View {
    @ObserveInjection var inject

    @StateObject private var store = CameraLUTStore(namespace: "library")
    @State private var search = ""
    @State private var category = CameraLUTCategory.all
    @State private var showingImporter = false
    private let processor = PhotoProcessor()

    private var categories: [CameraLUTCategory] {
        CameraLUTCategory.allCases.filter { category in
            category == .all || store.luts.contains {
                category == .imported ? !$0.isBuiltIn : $0.category == category
            }
        }
    }

    private var filteredLUTs: [CameraLUT] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return store.luts.filter { lut in
            let matchesCategory = category == .all || (category == .imported ? !lut.isBuiltIn : lut.category == category)
            let matchesSearch = query.isEmpty || [lut.displayName, lut.name, lut.category.rawValue, store.metadata[lut.id]?.source ?? ""]
                .contains { $0.localizedStandardContains(query) }
            return matchesCategory && matchesSearch
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("搜索 LUT 名称、风格或来源", text: $search)
                    .submitLabel(.search)
                if !search.isEmpty {
                    Button { search = "" } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }
                    .accessibilityLabel("清除搜索")
                }
            }
            .padding(14)
            .background(AppStyle.surface, in: RoundedRectangle(cornerRadius: 16))

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(categories) { item in
                        Button { category = item } label: {
                            Text(item.rawValue)
                                .font(.subheadline.weight(.medium))
                                .padding(.horizontal, 14)
                                .frame(minHeight: 44)
                                .foregroundStyle(category == item ? AppStyle.surface : AppStyle.ink)
                                .background(category == item ? AppStyle.ink : AppStyle.surface, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(category == item ? .isSelected : [])
                    }
                }
            }

            HStack {
                Text("\(filteredLUTs.count) 款 LUT").font(.subheadline).foregroundStyle(.secondary)
                Spacer()
                if store.isImporting { ProgressView().controlSize(.small) }
                Button { showingImporter = true } label: {
                    Label("导入 LUT", systemImage: "plus").font(.subheadline.weight(.semibold))
                }
                .disabled(store.isLoading || store.isImporting)
            }

            if store.isLoading && store.luts.isEmpty {
                ProgressView("正在载入 LUT 库…").frame(maxWidth: .infinity).padding(.vertical, 40)
            } else if filteredLUTs.isEmpty {
                ContentUnavailableView("没有找到 LUT", systemImage: "camera.filters",
                                       description: Text("试试其他关键词或分类，也可以导入自己的 .cube 文件。"))
            } else {
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 14) {
                    ForEach(filteredLUTs) { lut in
                        NavigationLink {
                            darkroom(for: lut)
                        } label: {
                            CameraLUTLibraryCard(lut: lut, processor: processor)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            if let message = store.message {
                Label(message, systemImage: store.messageIsError ? "exclamationmark.circle" : "checkmark.circle")
                    .font(.footnote)
                    .foregroundStyle(store.messageIsError ? Color.red : Color.secondary)
            }
        }
        .task { await store.loadIfNeeded() }
        .onReceive(NotificationCenter.default.publisher(for: .init("camera.lutsChanged"))) { _ in
            Task { await store.reload() }
        }
        .fileImporter(isPresented: $showingImporter,
                      allowedContentTypes: [UTType(filenameExtension: "cube") ?? .data],
                      allowsMultipleSelection: false) { result in
            switch result {
            case .success(let urls):
                if let url = urls.first { Task { await store.importCube(from: url) } }
            case .failure(let error):
                let error = error as NSError
                if error.domain != NSCocoaErrorDomain || error.code != NSUserCancelledError {
                    store.showError(error.localizedDescription)
                }
            }
        }
        .enableInjection()
    }

    private func darkroom(for lut: CameraLUT) -> some View {
        var settings = PhotoEditSettings()
        settings.lutID = lut.id
        settings.lutName = lut.displayName
        settings.lutSignature = lut.signature
        settings.lutInput = store.metadata[lut.id]?.input
        return PhotoDarkroomView(initialEdit: settings)
    }
}

private struct CameraLUTLibraryCard: View {
    @ObserveInjection var inject

    let lut: CameraLUT
    let processor: PhotoProcessor
    @State private var preview: UIImage?
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Color.clear
                .aspectRatio(4.0 / 3.0, contentMode: .fit)
                .overlay {
                    if let preview {
                        Image(uiImage: preview).resizable().scaledToFill()
                    } else if failed {
                        Image(systemName: "photo.badge.exclamationmark").font(.title2).foregroundStyle(.secondary)
                    } else {
                        ProgressView()
                    }
                }
                .clipped()
                .background(AppStyle.inset)
            VStack(alignment: .leading, spacing: 8) {
                Text(lut.displayName)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, minHeight: 40, alignment: .topLeading)
                HStack(spacing: 4) {
                    Text(lut.category.rawValue).lineLimit(1)
                    Spacer(minLength: 0)
                    Image(systemName: "arrow.up.right")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            .padding(12)
        }
        .foregroundStyle(AppStyle.ink)
        .background(AppStyle.surface, in: RoundedRectangle(cornerRadius: 20))
        .clipShape(RoundedRectangle(cornerRadius: 20))
        .accessibilityElement(children: .combine)
        .accessibilityHint("打开此 LUT 的照片调色预览")
        .task(id: lut.id) {
            guard preview == nil else { return }
            guard let sample = Bundle.main.url(forResource: "LUTPreviewSample", withExtension: "png") else {
                failed = true
                return
            }
            do {
                let result = try await processor.lutThumbnails(sample, luts: [lut], settings: PhotoEditSettings())
                try Task.checkCancellation()
                preview = result.frames[lut.id]?.image
                failed = preview == nil
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
        .enableInjection()
    }
}

