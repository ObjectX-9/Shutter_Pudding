import SwiftUI
import ImageCaptureCore

@MainActor
final class USBPhotoImportStore: NSObject, ObservableObject, ICDeviceBrowserDelegate {
    @Published private(set) var devices: [ICCameraDevice] = []
    @Published private(set) var files: [ICCameraFile] = []
    @Published private(set) var isBusy = false
    @Published private(set) var message = "使用支持数据传输的 USB 线连接相机或读卡设备。"
    @Published private(set) var fraction = 0.0
    private let browser = ICDeviceBrowser()
    private var selected: ICCameraDevice?
    private var poll: Task<Void, Never>?
    private var operation: Task<Void, Never>?
    private var progress: Progress?
    private var generation = UUID()
    private var receipts: [String: String] = UserDefaults.standard.dictionary(forKey: "usb.importReceipts") as? [String: String] ?? [:]

    func start() {
        browser.delegate = self
        browser.requestContentsAuthorization { [weak self] status in
            Task { @MainActor in
                guard let self else { return }
                guard status == .authorized else { self.message = "外接设备素材权限未开启，请在系统设置中允许后重试。"; return }
                self.browser.start(); self.message = "正在发现系统可访问的外接相机…"
            }
        }
    }
    func open(_ device: ICCameraDevice) {
        closeSession()
        selected = device
        let ticket = generation
        message = "正在读取 \(device.name ?? "USB 相机") 的目录…"
        device.requestOpenSession(options: nil) { [weak self] error in
            Task { @MainActor in
                guard let self, self.generation == ticket else { device.requestCloseSession(); return }
                if let error { self.message = error.localizedDescription; return }
                self.poll = Task {
                    var catalogRecorded = false
                    while !Task.isCancelled, self.generation == ticket {
                        self.files = (device.mediaFiles ?? []).compactMap { $0 as? ICCameraFile }
                        if !catalogRecorded && device.contentCatalogPercentCompleted >= 100 {
                            catalogRecorded = true
                            CameraAdapterObservations.shared.save(.init(id: "usb-import:" + (device.uuidString ?? ticket.uuidString), name: device.name ?? "外接素材设备", model: nil, firmware: nil,
                                connection: "USB / ImageCaptureCore", date: Date(), result: "系统素材目录已读取", detail: "已返回 \(self.files.count) 项；素材导入能力与视频输入能力分别记录。", features: ["素材目录读取"]))
                        }
                        self.message = "已读取 \(self.files.count) 项 · 目录进度 \(device.contentCatalogPercentCompleted)%"
                        if let progress = self.progress { self.fraction = progress.fractionCompleted }
                        do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
                    }
                }
            }
        }
    }
    func key(_ file: ICCameraFile) -> String {
        let identity = selected?.uuidString ?? generation.uuidString
        let date = file.creationDate?.timeIntervalSince1970
        let trustworthy = selected?.uuidString != nil && date != nil && file.fileSize > 0 && file.name != nil
        let scope = trustworthy ? identity : generation.uuidString + ":" + String(describing: ObjectIdentifier(file))
        return scope + ":\(file.ptpObjectHandle):\(file.fileSize):\(date ?? 0):" + (file.name ?? "")
    }
    func importFiles(_ values: [ICCameraFile]) {
        guard !isBusy, selected != nil else { return }
        isBusy = true; let ticket = generation
        operation = Task {
            defer { if generation == ticket { isBusy = false; operation = nil; progress = nil } }
            for file in values {
                do {
                    try Task.checkCancellation()
                    let identity = key(file)
                    if let path = receipts[identity], FileManager.default.fileExists(atPath: path) { continue }
                    let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("USBImports/" + UUID().uuidString, isDirectory: true)
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    let free = try folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage ?? 0
                    guard file.fileSize >= 0, free > 50_000_000, file.fileSize < free - 50_000_000 else { throw CameraError.message("手机空间不足，未开始导入。") }
                    message = "正在导入：" + (file.name ?? "原文件")
                    let name: String = try await withCheckedThrowingContinuation { continuation in
                        progress = file.requestDownload(options: [.downloadsDirectoryURL: folder, .overwrite: false, .deleteAfterSuccessfulDownload: false]) { name, error in
                            if let error { continuation.resume(throwing: error) }
                            else if let name { continuation.resume(returning: name) }
                            else { continuation.resume(throwing: CameraError.message("外接设备未返回已保存的文件名。")) }
                        }
                    }
                    let target = folder.appendingPathComponent(URL(fileURLWithPath: name).lastPathComponent)
                    let bytes = (try target.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                    guard bytes > 0, file.fileSize == 0 || Int64(bytes) == file.fileSize else {
                        throw CameraError.message("导入文件大小未通过完整性核对，不标记完成。")
                    }
                    try Task.checkCancellation()
                    try LocalPhotoLibrary.shared.register(target)
                    receipts[identity] = target.path
                    UserDefaults.standard.set(receipts, forKey: "usb.importReceipts")
                    guard generation == ticket else { return }
                    message = "已保存：" + target.lastPathComponent; fraction = 1
                } catch {
                    if generation == ticket { message = Task.isCancelled ? "导入已取消，存储卡文件保留。" : error.localizedDescription }
                    return
                }
            }
        }
    }
    func cancel() { progress?.cancel(); operation?.cancel() }
    func stop() { closeSession(); browser.stop(); devices = [] }
    private func closeSession() {
        cancel(); generation = UUID(); poll?.cancel(); poll = nil
        selected?.requestCloseSession(); selected = nil; files = []; isBusy = false
    }
    func deviceBrowser(_ browser: ICDeviceBrowser, didAdd device: ICDevice, moreComing: Bool) {
        if let camera = device as? ICCameraDevice, !devices.contains(where: { $0 === camera }) { devices.append(camera) }
    }
    func deviceBrowser(_ browser: ICDeviceBrowser, didRemove device: ICDevice, moreGoing: Bool) {
        if selected === device { closeSession(); message = "USB 设备已断开，未完成导入不标记成功。" }
        devices.removeAll { $0 === device }
    }
}

struct USBPhotoImportView: View {
    @ObserveInjection var inject

    @StateObject private var store = USBPhotoImportStore()
    @State private var selection: Set<String> = []
    @Environment(\.scenePhase) private var scenePhase
    var body: some View {
        List {
            Section("USB-C / 外接相机素材") {
                Text("通过 Apple ImageCaptureCore 导入系统识别的设备素材；支持情况依相机、连接线和 iOS 而定。此入口不提供未适配的 USB 取景、参数写入或录像。")
                    .font(.caption)
                Button("授权并发现外接设备") { store.start() }
                Text(store.message).font(.footnote)
                ForEach(Array(store.devices.enumerated()), id: \.offset) { _, device in
                    Button(device.name ?? "外接相机") { selection.removeAll(); store.open(device) }.disabled(store.isBusy)
                }
            }
            Section("设备文件") {
                ForEach(store.files, id: \.ptpObjectHandle) { file in
                    Toggle(isOn: Binding(get: { selection.contains(store.key(file)) }, set: { enabled in
                        if enabled { selection.insert(store.key(file)) } else { selection.remove(store.key(file)) }
                    })) {
                        VStack(alignment: .leading) {
                            Text(file.name ?? "未命名文件")
                            Text(ByteCountFormatter.string(fromByteCount: file.fileSize, countStyle: .file)).font(.caption)
                        }
                    }.disabled(store.isBusy)
                }
                Button("导入所选原文件") { store.importFiles(store.files.filter { selection.contains(store.key($0)) }) }.disabled(store.isBusy || selection.isEmpty)
                if store.isBusy { ProgressView(value: store.fraction); Button("取消后续导入") { store.cancel() } }
            }
        }.navigationTitle("USB 原文件导入")
            .onDisappear { store.stop() }
            .onChange(of: scenePhase) { _, phase in if phase != .active { store.stop() } }
        .enableInjection()
    }
}
