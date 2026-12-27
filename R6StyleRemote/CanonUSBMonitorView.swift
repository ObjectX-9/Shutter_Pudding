import SwiftUI
import ImageCaptureCore

struct CanonUSBMonitorView: View {
    @ObserveInjection var inject
    var prepareConnection: () -> Void = {}
    @StateObject private var store = CanonUSBStore.shared

    var body: some View {
        CanonUSBMonitorContent(store: store, prepareConnection: prepareConnection)
            .enableInjection()
    }
}

struct CanonWirelessMonitorView: View {
    @ObserveInjection var inject
    var prepareConnection: () -> Void = {}
    @StateObject private var store = CanonUSBStore.wireless

    var body: some View {
        CanonUSBMonitorContent(store: store, prepareConnection: prepareConnection)
            .enableInjection()
    }
}

private struct CanonUSBMonitorContent: View {
    @ObserveInjection var inject
    @ObservedObject var store: CanonUSBStore
    let prepareConnection: () -> Void
    @ObservedObject private var live: CameraLiveViewStore
    @StateObject private var luts = CameraLUTStore(namespace: "monitor.usb.ptp")
    @StateObject private var wirelessDiscovery = CanonWiFiDiscovery()
    @Environment(\.scenePhase) private var scenePhase
    @State private var prepared = false
    @State private var fullScreen = false
    @State private var showFiles = false
    @State private var selection = Set<String>()
    @State private var kelvin = 5500
    @State private var confirmCapture = false

    init(store: CanonUSBStore, prepareConnection: @escaping () -> Void) {
        self.store = store; self.prepareConnection = prepareConnection; live = store.live
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                connectionCard
                if store.isReady {
                    monitorCard
                    parameterCard
                    recipeCard
                    if store.isWireless {
                        Text("此无线入口提供实时取景与机身遥控。原文件导入请使用 USB 原文件导入入口。")
                            .font(.caption).foregroundStyle(.secondary).usbCard()
                    } else { fileCard }
                }
            }.padding(18)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle(store.isWireless ? "佳能原生无线遥控" : "USB-C 佳能遥控")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .primaryAction) {
            if store.hasSelectedCamera {
                Button("断开") { store.disconnect() }.disabled(store.isClosing)
            }
        } }
        .task {
            if !prepared {
                prepared = true; prepareConnection()
                if store.isWireless { CanonUSBStore.shared.stop() }
                else { CanonUSBStore.wireless.stop() }
            }
            await luts.loadIfNeeded(); live.setLUT(luts.configuration)
        }
        .onChange(of: luts.selection) { _, _ in live.setLUT(luts.configuration) }
        .onChange(of: store.properties) { _, values in
            if let value = values[CanonUSBProperty.temperature.rawValue] { kelvin = Int(value) }
        }
        .onChange(of: store.isReady) { _, ready in
            if !ready { selection.removeAll() }
            else if store.isWireless { store.startLiveView() }
        }
        .onChange(of: scenePhase) { _, phase in if phase == .background { fullScreen = false; wirelessDiscovery.stop(); store.stop() } }
        .onDisappear { if !fullScreen { wirelessDiscovery.stop(); store.stop() } }
        .fullScreenCover(isPresented: $fullScreen) {
            CanonUSBFullScreen(store: store, live: live)
        }
        .confirmationDialog("已在相机上核对拍摄结果？", isPresented: $confirmCapture, titleVisibility: .visible) {
            Button("已核对，允许再次拍摄") { store.acknowledgeCapture() }
        } message: { Text("此操作只解除防重复拍摄保护，不会再次触发快门。") }
        .enableInjection()
    }

    private var connectionCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(store.model, systemImage: store.isWireless ? "wifi" : "cable.connector")
                .font(.headline)
            if !store.firmware.isEmpty { Text("固件 \(store.firmware)").font(.caption).foregroundStyle(.secondary) }
            Text(store.message).font(.footnote).textSelection(.enabled)
            if store.isConnecting || store.isClosing { ProgressView(store.isClosing ? "正在释放相机会话…" : "正在连接并等待机身确认…") }
            if !store.hasSelectedCamera, !store.isClosing {
                if store.isWireless { wirelessConnectionControls }
                else {
                  Text("关闭机身 Wi-Fi → USB 模式选「照片导入／遥控」→ 用数据线直连已解锁的 iPhone。允许外接设备素材与控制权限后，点选下方相机。")
                    .font(.caption).foregroundStyle(.secondary)
                Button { store.discover() } label: { Label(store.isDiscovering ? "正在发现 USB 相机" : "授权并发现 USB 相机", systemImage: "magnifyingglass") }
                    .buttonStyle(.borderedProminent).disabled(store.isDiscovering)
                ForEach(Array(store.devices.enumerated()), id: \.offset) { _, device in
                    Button { selection.removeAll(); store.connect(device) } label: {
                        HStack { Label(device.name ?? "佳能相机", systemImage: "camera"); Spacer(); Image(systemName: "chevron.right") }
                            .padding(.vertical, 6)
                    }
                }
                }
                Button("打开 iOS 权限设置") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                }.font(.caption)
            }
            if store.isReady {
                HStack {
                    Label("\(store.connectionName)已连接", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    Spacer()
                    Button("刷新机身状态") { store.refreshState() }.disabled(!store.canControl)
                }.font(.caption)
            }
        }.usbCard()
    }

    private var wirelessConnectionControls: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("1. 在相机网络菜单选择「连接至 EOS Utility」，添加设备。\n2. iPhone 加入相机热点，或与相机连接同一局域网。\n3. 开始发现，选择你的相机，在机身确认「快门布丁 iPhone」。")
                .font(.caption).foregroundStyle(.secondary)
            Text("此入口使用机身原生无线配对，无需 CCAPI 地址或证书。请退出其他正在连接相机的 App。")
                .font(.caption).foregroundStyle(.secondary)
            Button { wirelessDiscovery.start() } label: {
                Label(wirelessDiscovery.searching ? "正在发现相机…" : "开始自动发现", systemImage: "wifi")
            }.buttonStyle(.borderedProminent).disabled(wirelessDiscovery.searching)
            if wirelessDiscovery.searching { Button("停止发现") { wirelessDiscovery.stop() } }
            Text(wirelessDiscovery.message).font(.footnote)
            ForEach(wirelessDiscovery.cameras) { candidate in
                Button {
                    wirelessDiscovery.stop(); store.connect(candidate)
                } label: {
                    HStack { Label(candidate.name, systemImage: "camera"); Spacer(); Image(systemName: "chevron.right") }
                }
            }
        }
    }

    private var monitorCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("实时取景").font(.headline)
                Spacer()
                Text(store.isStreaming ? String(format: "%.1f fps", store.fps) : "待开启")
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                Button { fullScreen = true } label: { Image(systemName: "arrow.up.left.and.arrow.down.right") }
                    .accessibilityLabel("全屏取景").disabled(!store.isStreaming)
            }
            CanonUSBPreview(live: live)
            HStack(spacing: 12) {
                Button { store.isStreaming ? store.stopLiveView() : store.startLiveView() } label: {
                    Label(store.isStreaming ? "停止取景" : "开启取景", systemImage: store.isStreaming ? "stop.circle" : "video")
                        .frame(maxWidth: .infinity)
                }.buttonStyle(.bordered).disabled(!store.canControl || (!store.isStreaming && !store.canLiveView))
                Button("自动对焦") { store.autofocus() }.buttonStyle(.bordered).disabled(!store.canControl || !store.canFocus)
            }
            shutterControls
            if !store.canLiveView { Text("当前会话尚未返回取景能力或输出状态，请先退出机身菜单并刷新状态。") .font(.caption).foregroundStyle(.secondary) }
            if let error = live.previewError { Text(error).font(.caption).foregroundStyle(.orange) }
            CameraLUTControls(store: luts)
            PoseGuideControls(liveView: live)
            MonitorAssistPanel(liveView: live, signalDescription: "相机 \(store.connectionName) JPEG 取景画面的显示亮度")
            Text("LUT、构图和姿势提示作用于手机预览；机身拍摄与录像仍保存相机原文件。退出此页或进入后台会释放\(store.connectionName)会话，会话关闭不会代替你停止机身录像。")
                .font(.caption).foregroundStyle(.secondary)
        }.usbCard()
    }

    private var shutterControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Button { store.capture() } label: { Label("拍摄一张", systemImage: "camera.shutter.button.fill").frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent).disabled(!store.canControl || !store.canCapture)
                Button { store.toggleRecording() } label: {
                    Label(recordingTitle, systemImage: store.recording == true ? "stop.circle.fill" : "record.circle")
                        .frame(maxWidth: .infinity)
                }.tint(.red).buttonStyle(.bordered).disabled(!store.canControl || !store.canRecord)
            }
            if store.captureNeedsReview {
                Text("拍摄结果待核对，防止重复触发快门。请查看机身或下方文件目录。")
                    .font(.caption).foregroundStyle(.orange)
                Button("我已核对拍摄结果") { confirmCapture = true }.font(.caption).disabled(store.isBusy)
            }
            if store.recordingUncertain {
                Text("录像结果尚未确认。请在机身核对录像状态，必要时断开重连以重新读取；App 不会自动重发录像指令。")
                    .font(.caption).foregroundStyle(.orange)
            } else if store.recording == nil {
                Text("等待机身报告录像状态；状态未知时暂停快门与录像操作。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let shutter = store.value(.shutter), shutter == 4 || shutter == 12 {
                Text("B 门请在机身操作，避免不确定时长的曝光。") .font(.caption).foregroundStyle(.secondary)
            }
            if store.properties[CanonUSBCode.driveMode] != 0 {
                Text("单张快门需要机身切到「单拍」驱动模式，以免连续驱动产生多张照片。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if !store.canSaveToCard {
                Text("等待机身确认存储卡拍摄目标；仅写入电脑内存的拍摄目标暂不可用。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
    private var recordingTitle: String {
        if store.recordingUncertain { return "录像待确认" }
        guard let recording = store.recording else { return "录像状态未知" }
        return recording ? "停止录像" : "开始录像"
    }

    private var parameterCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("机身参数").font(.headline)
            ForEach(CanonUSBProperty.allCases.filter { $0 != .temperature }) { property in
                if let current = store.value(property) {
                    let choices = store.choices(property)
                    if choices.count > 1 || (!choices.isEmpty && !choices.contains(current)) {
                        Picker(property.title, selection: Binding(get: { store.value(property) ?? current }, set: { store.set(property, to: $0) })) {
                            if !choices.contains(current) { Text(property.label(current) + " · 当前").tag(current) }
                            ForEach(choices, id: \.self) { value in Text(property.label(value)).tag(value) }
                        }.disabled(!store.canWrite(property))
                    } else {
                        HStack { Text(property.title); Spacer(); Text(property.label(current)).foregroundStyle(.secondary) }
                    }
                    Divider()
                }
            }
            if let temperature = store.value(.temperature) {
                HStack { Text("机身色温"); Spacer(); Text("\(temperature) K").foregroundStyle(.secondary) }
                Stepper("目标色温 \(kelvin) K", value: $kelvin, in: 2500...10000, step: 100)
                    .disabled(!store.canWrite(.temperature))
                Button("将色温写入机身") { store.set(.temperature, to: UInt32(kelvin)) }
                    .disabled(!store.canWrite(.temperature) || UInt32(kelvin) == temperature)
            }
            Text("参数选项来自当前机身模式；更改成功以机身事件回读为准。录像请先在机身切到视频模式。")
                .font(.caption).foregroundStyle(.secondary)
        }.usbCard()
    }

    private var recipeCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("机身槽位配方").font(.headline)
            ForEach(store.recipes) { recipe in
                Button { store.apply(recipe) } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(recipe.id.title).font(.subheadline.weight(.semibold))
                            Text("用户定义 \(recipe.id.slotNumber) · \(recipe.kelvin) K · \(Recipe.exposureLabel(recipe.exposureThirds))")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(); Image(systemName: "arrow.right.circle")
                    }
                }.disabled(!store.canControl)
            }
            Text("请先把对应照片风格文件安装到机身用户槽位；此处切换槽位并逐项设置色温与曝光补偿。")
                .font(.caption).foregroundStyle(.secondary)
        }.usbCard()
    }

    private var fileCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("机身原文件").font(.headline)
                Spacer(); Text("\(store.files.count) 项").font(.caption).foregroundStyle(.secondary)
            }
            DisclosureGroup("选择要导入的文件", isExpanded: $showFiles) {
                LazyVStack(spacing: 12) {
                    ForEach(store.files, id: \.ptpObjectHandle) { file in
                        Toggle(isOn: Binding(get: { selection.contains(store.fileKey(file)) }, set: { selected in
                            let key = store.fileKey(file)
                            if selected { selection.insert(key) } else { selection.remove(key) }
                        })) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(file.name ?? "未命名文件").lineLimit(1)
                                Text(ByteCountFormatter.string(fromByteCount: file.fileSize, countStyle: .file))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }.disabled(store.isBusy)
                    }
                }.padding(.top, 12)
            }
            Button("导入所选原文件（\(selection.count)）") {
                store.importFiles(store.files.filter { selection.contains(store.fileKey($0)) })
            }.buttonStyle(.borderedProminent)
                .disabled(!store.canControl || selection.isEmpty || store.recording != false || store.recordingUncertain)
            if store.isImporting {
                ProgressView(value: store.fraction)
                Button("取消导入并释放相机", role: .destructive) { store.cancelImport() }
            }
            Text("导入会先停止取景；原文件保存到 App 本地作品，保留存储卡文件。录像期间请先停止录像再导入。")
                .font(.caption).foregroundStyle(.secondary)
        }.usbCard()
    }
}

private extension View {
    func usbCard() -> some View {
        self.padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 22))
    }
}

private struct CanonUSBPreview: View {
    @ObservedObject var live: CameraLiveViewStore
    var body: some View {
        ZStack {
            Color.black
            if live.state == .playing, let image = live.image {
                Image(uiImage: image).resizable().scaledToFit().overlay {
                    if let overlay = live.analysis?.overlay {
                        Image(uiImage: overlay).resizable().interpolation(.none).scaledToFit()
                    }
                    if live.assist.grid {
                        Canvas { context, size in
                            var path = Path()
                            for fraction in [1.0 / 3, 2.0 / 3] {
                                path.move(to: CGPoint(x: size.width * fraction, y: 0)); path.addLine(to: CGPoint(x: size.width * fraction, y: size.height))
                                path.move(to: CGPoint(x: 0, y: size.height * fraction)); path.addLine(to: CGPoint(x: size.width, y: size.height * fraction))
                            }
                            context.stroke(path, with: .color(.white.opacity(0.6)), lineWidth: 1)
                        }
                    }
                    if live.poseGuide.enabled { PoseGuideOverlay(configuration: $live.poseGuide, observation: live.poseObservation) }
                }
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "camera.viewfinder").font(.title)
                    Text(live.error ?? "连接相机后开启 USB 取景").font(.footnote).multilineTextAlignment(.center)
                }.foregroundStyle(.white).padding()
            }
        }
        .aspectRatio(live.image?.size ?? CGSize(width: 3, height: 2), contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 16))
    }
}

private struct CanonUSBFullScreen: View {
    @ObservedObject var store: CanonUSBStore
    @ObservedObject var live: CameraLiveViewStore
    @Environment(\.dismiss) private var dismiss
    @State private var showConfirmation = false
    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            CanonUSBPreview(live: live)
        }
        .safeAreaInset(edge: .top) {
            HStack {
                Text("\(store.connectionName) · \(store.model)").font(.caption)
                Spacer()
                Button { dismiss() } label: { Image(systemName: "xmark.circle.fill").font(.title) }.accessibilityLabel("退出全屏")
            }.padding().foregroundStyle(.white).background(.black.opacity(0.7))
        }
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 10) {
                if live.poseGuide.enabled { PoseGuideControls(liveView: live, compact: true) }
                HStack {
                    Button("自动对焦") { store.autofocus() }.disabled(!store.canControl || !store.canFocus)
                    Spacer()
                    Button("拍摄一张") { store.capture() }.buttonStyle(.borderedProminent).disabled(!store.canControl || !store.canCapture)
                    if store.captureNeedsReview { Button("核对结果") { showConfirmation = true }.disabled(store.isBusy) }
                }
                Text(store.message).font(.caption).lineLimit(3)
            }.padding().foregroundStyle(.white).background(.black.opacity(0.75))
        }
        .confirmationDialog("已在机身核对拍摄结果？", isPresented: $showConfirmation, titleVisibility: .visible) {
            Button("已核对，允许再次拍摄") { store.acknowledgeCapture() }
        }
        .statusBarHidden(true)
    }
}
