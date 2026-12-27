import SwiftUI

struct CameraTransferSettings: View {
    @ObserveInjection var inject

    @ObservedObject var transfers: CameraTransferStore
    let isConnected: Bool
    @StateObject private var processingLUTs = CameraLUTStore(namespace: "automatic")

    var body: some View {
        AppCard {
            DisclosureGroup {
                VStack(alignment: .leading, spacing: 16) {
                    Toggle("接收新拍照片", isOn: Binding(get: { transfers.isEnabled }, set: transfers.setEnabled))
                        .disabled(!isConnected && !transfers.isEnabled)
                    Picker("接收格式", selection: $transfers.format) {
                        ForEach(CameraTransferFormat.allCases) { Text($0.rawValue).tag($0) }
                    }
                    Picker("保存位置", selection: $transfers.destination) {
                        ForEach(CameraTransferDestination.allCases) { Text($0.rawValue).tag($0) }
                    }
                    Picker("单张大小限制", selection: $transfers.maximumMegabytes) {
                        ForEach([20, 50, 100, 250, 1000, 4000], id: \.self) { Text("\($0) MB").tag($0) }
                    }
                    Picker("下载后自动调色", selection: $transfers.automaticLUTID) {
                        Text("关闭，仅保存原片").tag("关闭")
                        ForEach(CameraLUTCategory.allCases.filter { category in
                            category != .all && processingLUTs.luts.contains { $0.category == category }
                        }) { category in
                            Section(category.rawValue) {
                                ForEach(processingLUTs.luts.filter { $0.category == category }) { lut in
                                    Text(lut.displayName).tag(lut.id)
                                }
                            }
                        }
                    }
                    if transfers.automaticLUTID != "关闭" {
                        LabeledContent("LUT 强度", value: "\(Int(transfers.automaticIntensity * 100))%")
                        Slider(value: $transfers.automaticIntensity, in: 0...1)
                    }
                    Text(transfers.status)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Text("保持 App 在前台及相机 Wi-Fi 连接。原片独立保留，设置对后续入队的照片生效。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    CameraRecoveryReview(transfers: transfers)
                    NavigationLink("查看传输任务") { CameraTransferView(transfers: transfers) }
                        .font(.subheadline.weight(.medium))
                }
                .padding(.top, 12)
            } label: {
                HStack {
                    Label("即拍即传", systemImage: "arrow.down.to.line").font(.headline)
                    Spacer(minLength: 0)
                    Text(transfers.isEnabled ? "已开启" : "已关闭")
                        .font(.caption)
                        .foregroundStyle(transfers.isEnabled ? AppStyle.accent : Color.secondary)
                }
            }
        }.task { await processingLUTs.loadIfNeeded() }
        .enableInjection()
    }
}

struct CameraTransferView: View {
    @ObserveInjection var inject

    @ObservedObject var transfers: CameraTransferStore
    @State private var filter = "全部"

    private var pendingCount: Int {
        transfers.items.filter { [.waiting, .downloading, .saving, .paused].contains($0.state) }.count + transfers.processingIDs.count
    }

    private var visibleItems: [CameraTransfer] {
        transfers.items.reversed().filter { item in
            switch filter {
            case "进行中": return [.waiting, .downloading, .saving, .paused].contains(item.state) || transfers.processingIDs.contains(item.id)
            case "已完成": return item.state == .completed
            case "失败": return item.state == .failed || (item.processingError != nil && item.processingCancelled != true)
            default: return true
            }
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                summary
                CameraRecoveryReview(transfers: transfers)
                AppSegmentedControl(options: ["全部", "进行中", "已完成", "失败"], selection: $filter)
                if transfers.items.isEmpty {
                    AppCard {
                        VStack(spacing: 16) {
                            Image(systemName: "arrow.down.circle").font(.largeTitle)
                            Text("还没有传输任务").font(.headline)
                            Text("在相机相册中选择照片下载，或开启即拍即传自动接收新照片。")
                                .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity).padding(.vertical, 32)
                    }
                } else if visibleItems.isEmpty {
                    Text("暂无\(filter)任务")
                        .font(.subheadline).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 160)
                } else {
                    LazyVStack(spacing: 16) {
                        ForEach(visibleItems) { item in taskRow(item) }
                    }
                }
            }
            .padding(16)
            .padding(.bottom, AppStyle.scrollBottomPadding)
        }
        .background(AppStyle.canvas)
        .navigationTitle("传输任务")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Picker("保存位置", selection: $transfers.destination) {
                        ForEach(CameraTransferDestination.allCases) { Text($0.rawValue).tag($0) }
                    }
                    Picker("单张大小限制", selection: $transfers.maximumMegabytes) {
                        ForEach([20, 50, 100, 250, 1000, 4000], id: \.self) { Text("\($0) MB").tag($0) }
                    }
                } label: {
                    Image(systemName: "slider.horizontal.3")
                }
                .accessibilityLabel("下载设置")
            }
        }
        .enableInjection()
    }

    private var summary: some View {
        AppCard {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text("传输队列").font(.headline)
                    Spacer()
                    Menu {
                        Button("继续全部任务") { transfers.resumeAll() }
                            .disabled(pendingCount == 0)
                        Button("取消未完成任务", role: .destructive) { transfers.cancelPending() }
                            .disabled(!transfers.items.contains { [.waiting, .downloading, .paused].contains($0.state) } && transfers.processingIDs.isEmpty)
                    } label: {
                        Image(systemName: "ellipsis").frame(width: 44, height: 32)
                    }
                    .accessibilityLabel("批量管理传输任务")
                }
                HStack(spacing: 0) {
                    countLabel("待完成", count: pendingCount)
                    countLabel("已完成", count: transfers.items.filter { $0.state == .completed }.count)
                    countLabel("失败", count: transfers.items.filter { $0.state == .failed }.count)
                }
                Text(transfers.status).font(.footnote).foregroundStyle(.secondary)
                HStack(spacing: 20) {
                    Button {
                        transfers.setPaused(!transfers.isPaused)
                    } label: {
                        Label(transfers.isPaused ? "继续队列" : "暂停队列",
                              systemImage: transfers.isPaused ? "play.fill" : "pause.fill")
                    }
                    .disabled(!transfers.isPaused && pendingCount == 0 && !transfers.isEnabled)
                    Button("重试失败任务") { transfers.retryFailed() }
                        .disabled(!transfers.items.contains { $0.state == .failed })
                }
                .font(.subheadline.weight(.medium))
            }
        }
    }

    private func countLabel(_ title: String, count: Int) -> some View {
        VStack(spacing: 6) {
            Text("\(count)").font(.title2.weight(.bold).monospacedDigit())
            Text(title).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    private func taskRow(_ item: CameraTransfer) -> some View {
        AppCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    if item.state == .downloading || item.state == .saving { ProgressView() }
                    else {
                        Image(systemName: symbol(for: item.state))
                            .foregroundStyle(item.state == .completed ? AppStyle.accent : Color.secondary)
                    }
                    Text(item.photo.filename).font(.headline).lineLimit(1)
                    Spacer(minLength: 0)
                    Text(item.state.title).font(.caption).foregroundStyle(.secondary)
                }
                Text("\(item.photo.folder) · \(item.photo.format) · \(item.destination.rawValue)")
                    .font(.caption).foregroundStyle(.secondary)
                if item.state == .downloading {
                    let value = transfers.progress[item.id]
                    ProgressView(value: value?.fraction).progressViewStyle(.linear).tint(AppStyle.accent)
                    HStack {
                        Text(byteLabel(value?.receivedBytes ?? 0) + (value.flatMap {
                            $0.expectedBytes > 0 ? " / " + byteLabel($0.expectedBytes) : nil
                        } ?? ""))
                        Spacer()
                        if let fraction = value?.fraction { Text("\(Int(fraction * 100))%") }
                    }
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                } else if let bytes = item.bytes {
                    Text(byteLabel(bytes)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                if item.state == .paused {
                    Text("继续后将重新下载未完成的原片。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if transfers.processingIDs.contains(item.id) {
                    Label(transfers.cancellingProcessing.contains(item.id) ? "正在取消处理，原片保留" : "正在生成处理副本", systemImage: "camera.filters")
                    Button("取消本次调色") { transfers.cancelProcessing(item.id) }.disabled(transfers.cancellingProcessing.contains(item.id))
                }
                if item.editSettings != nil && item.processedURL == nil && item.state == .completed && !transfers.processingIDs.contains(item.id) && item.processingError == nil {
                    Button("继续生成处理副本") { transfers.retryProcessing(item) }
                }
                if let error = item.processingError {
                    Text((item.processingCancelled == true ? "原片已保存：" : "原片已保存，调色失败：") + error).font(.footnote)
                        .foregroundStyle(item.processingCancelled == true ? Color.secondary : Color.red)
                    Button("仅重试调色") { transfers.retryProcessing(item) }.disabled(transfers.processingIDs.contains(item.id))
                }
                if let output = item.processedURL { ShareLink(item: output) { Label("导出处理副本", systemImage: "camera.filters") } }
                if let error = item.error { Text(error).font(.footnote).foregroundStyle(.red) }
                if item.state == .completed && !transfers.hasLocalFile(item) {
                    Text("本地原片已不存在，可重新下载。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 20) { taskActions(item) }
                    VStack(alignment: .leading, spacing: 12) { taskActions(item) }
                }
                .font(.subheadline)
            }
        }
    }

    @ViewBuilder private func taskActions(_ item: CameraTransfer) -> some View {
        if item.state == .waiting || item.state == .downloading {
            Button("暂停") { transfers.pause(item) }
        }
        if item.state == .paused { Button("继续") { transfers.resume(item) } }
        if item.state == .failed || item.state == .cancelled {
            Button("重试") { transfers.retry(item) }
        }
        if item.state == .completed && !transfers.hasLocalFile(item) {
            Button("重新下载") { transfers.retry(item) }
        }
        if [.waiting, .downloading, .paused].contains(item.state) {
            Button("取消传输", role: .destructive) { transfers.cancel(item) }
        }
        if let url = item.localURL, transfers.hasLocalFile(item) {
            ShareLink(item: url) { Label("导出原片", systemImage: "square.and.arrow.up") }
        }
    }

    private func byteLabel(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private func symbol(for state: CameraTransfer.State) -> String {
        switch state {
        case .waiting: return "clock"
        case .paused: return "pause.circle"
        case .completed: return "checkmark.circle"
        case .failed: return "exclamationmark.circle"
        case .cancelled: return "xmark.circle"
        case .downloading, .saving: return "arrow.down.circle"
        }
    }
}


private struct CameraRecoveryReview: View {
    @ObserveInjection var inject

    @ObservedObject var transfers: CameraTransferStore
    @State private var presenting = false
    @State private var selection: Set<String> = []
    var body: some View {
        Group {
            if !transfers.recoveryCandidates.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text("有 \(transfers.recoveryCandidates.count) 项候选素材需核对补传范围").font(.headline)
                    Text("重连或目录变动后出现的素材可能包含历史照片。先选择范围，未确认的项目不会自动补传。")
                        .font(.caption).foregroundStyle(.secondary)
                    Button("选择需要补传的原片") { selection = []; presenting = true }.disabled(!transfers.isConnected)
                    Button("忽略这批候选，仅接收后续") { transfers.ignoreRecovery() }
                }
                .sheet(isPresented: $presenting) {
                    NavigationStack {
                        List {
                            Section {
                                Text("本次只下载勾选的资源，按当前保存位置、大小限制和调色设置入队。存储卡原片保留。")
                                    .font(.footnote)
                                Button(selection.count == transfers.recoveryCandidates.count ? "取消全选" : "全选这批候选") {
                                    selection = selection.count == transfers.recoveryCandidates.count ? [] : Set(transfers.recoveryCandidates.map(\.id))
                                }
                            }
                            ForEach(transfers.recoveryCandidates) { photo in
                                Toggle(isOn: Binding(get: { selection.contains(photo.id) }, set: { selected in if selected { selection.insert(photo.id) } else { selection.remove(photo.id) } })) {
                                    VStack(alignment: .leading, spacing: 5) {
                                        Text(photo.filename)
                                        Text("位置：" + photo.url.deletingLastPathComponent().pathComponents.suffix(2).joined(separator: "/")).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }.navigationTitle("核对补传范围")
                            .toolbar {
                                ToolbarItem(placement: .cancellationAction) { Button("暂不补传") { presenting = false } }
                                ToolbarItem(placement: .confirmationAction) { Button("补传所选 \(selection.count) 项") { transfers.confirmRecovery(selection); presenting = false }.disabled(selection.isEmpty || !transfers.isConnected) }
                            }
                    }
                }
                .onChange(of: transfers.recoveryCandidates.map(\.id)) { _, ids in selection.formIntersection(Set(ids)) }
            }
        }
        .enableInjection()
    }
}
