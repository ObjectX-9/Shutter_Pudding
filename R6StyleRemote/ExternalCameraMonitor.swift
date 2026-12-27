import SwiftUI
import AVFoundation
import CoreImage
import ImageIO

struct ExternalVideoDevice: Identifiable, Sendable {
    let id: String
    let name: String
    let model: String
}

private struct ExternalMonitorFrame: Sendable {
    let data: Data
    let width: Int
    let height: Int
    let time: TimeInterval
}

private final class ExternalVideoReceiver: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    let queue = DispatchQueue(label: "pudding.external.frames", qos: .userInitiated)
    private let context = CIContext(options: [.cacheIntermediates: false])
    private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    private let lock = NSLock()
    private var active = true
    private var pending = false
    private var lastTime = 0.0
    private var maximumFPS = 15
    private var rotation = 0
    private let receive: @Sendable (ExternalMonitorFrame) -> Void

    init(receive: @escaping @Sendable (ExternalMonitorFrame) -> Void) { self.receive = receive }
    func configure(fps: Int, rotation: Int) { lock.lock(); maximumFPS = max(1, min(24, fps)); self.rotation = rotation; lock.unlock() }
    func finished() { lock.lock(); pending = false; lock.unlock() }
    func stop() { lock.lock(); active = false; lock.unlock() }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        let now = ProcessInfo.processInfo.systemUptime
        let hot = [.serious, .critical].contains(ProcessInfo.processInfo.thermalState)
        lock.lock()
        guard active, !pending, now - lastTime >= 1 / Double(hot ? min(5, maximumFPS) : maximumFPS) else { lock.unlock(); return }
        pending = true; lastTime = now; let rotation = rotation
        lock.unlock()
        guard let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { finished(); return }
        var image = CIImage(cvPixelBuffer: buffer)
        let orientations: [CGImagePropertyOrientation] = [.up, .right, .down, .left]
        image = image.oriented(orientations[max(0, min(3, rotation))])
        let longest = max(image.extent.width, image.extent.height)
        if longest > 1280 { image = image.transformed(by: CGAffineTransform(scaleX: 1280 / longest, y: 1280 / longest)) }
        guard let rendered = context.createCGImage(image, from: image.extent, format: .RGBA8, colorSpace: colorSpace),
              let jpeg = UIImage(cgImage: rendered).jpegData(compressionQuality: 0.88) else { finished(); return }
        receive(.init(data: jpeg, width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer), time: now))
    }
}

private final class ExternalVideoEngine: @unchecked Sendable {
    private let queue = DispatchQueue(label: "pudding.external.session", qos: .userInitiated)
    private let session = AVCaptureSession()
    private let lock = NSLock()
    private var desiredID: UUID?
    private var currentID: UUID?
    private var deviceID: String?
    private var receiver: ExternalVideoReceiver?
    private var observers: [NSObjectProtocol] = []
    private let problem: @Sendable (UUID, String) -> Void

    init(problem: @escaping @Sendable (UUID, String) -> Void) {
        self.problem = problem
        for name in [AVCaptureSession.wasInterruptedNotification, AVCaptureSession.runtimeErrorNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: session, queue: nil) { [weak self] notification in
                let error = (notification.userInfo?[AVCaptureSessionErrorKey] as? NSError)?.localizedDescription ?? "外接视频被系统中断，请保持 App 在前台并检查设备后重新开始。"
                self?.queue.async { [weak self] in if let self, let identifier = self.currentID { self.problem(identifier, error) } }
            })
        }
        observers.append(NotificationCenter.default.addObserver(forName: AVCaptureDevice.wasDisconnectedNotification, object: nil, queue: nil) { [weak self] notification in
            let identifier = (notification.object as? AVCaptureDevice)?.uniqueID
            self?.queue.async { [weak self] in
                if let self, identifier == self.deviceID, let stream = self.currentID { self.problem(stream, "外接视频设备已断开，当前画面已清除。") }
            }
        })
    }
    deinit { observers.forEach { NotificationCenter.default.removeObserver($0) } }

    func discover() async -> [ExternalVideoDevice] {
        await withCheckedContinuation { continuation in
            queue.async {
                let discovery = AVCaptureDevice.DiscoverySession(deviceTypes: [.external], mediaType: .video, position: .unspecified)
                continuation.resume(returning: discovery.devices.map { .init(id: $0.uniqueID, name: $0.localizedName, model: $0.modelID) })
            }
        }
    }
    private func wants(_ identifier: UUID) -> Bool { lock.lock(); defer { lock.unlock() }; return desiredID == identifier }
    func start(device identifier: String, sourceID: UUID, receiver: ExternalVideoReceiver) async throws {
        lock.lock(); desiredID = sourceID; lock.unlock()
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async {
                do {
                    guard self.wants(sourceID) else { throw CancellationError() }
                    self.clear()
                    let devices = AVCaptureDevice.DiscoverySession(deviceTypes: [.external], mediaType: .video, position: .unspecified).devices
                    guard let device = devices.first(where: { $0.uniqueID == identifier && $0.isConnected }) else { throw CameraError.message("系统未发现所选外接 UVC 视频设备。") }
                    let input = try AVCaptureDeviceInput(device: device)
                    let output = AVCaptureVideoDataOutput()
                    output.alwaysDiscardsLateVideoFrames = true
                    output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
                    output.setSampleBufferDelegate(receiver, queue: receiver.queue)
                    self.session.beginConfiguration()
                    do {
                        if self.session.canSetSessionPreset(.hd1280x720) { self.session.sessionPreset = .hd1280x720 }
                        guard self.session.canAddInput(input) else { throw CameraError.message("此系统无法接入所选外接视频输入。") }
                        self.session.addInput(input)
                        guard self.session.canAddOutput(output) else { throw CameraError.message("此设备暂不支持视频帧处理。") }
                        self.session.addOutput(output)
                        if let connection = output.connection(with: .video), connection.isVideoMirroringSupported {
                            connection.automaticallyAdjustsVideoMirroring = false; connection.isVideoMirrored = false
                        }
                        self.session.commitConfiguration()
                    } catch {
                        self.session.inputs.forEach { self.session.removeInput($0) }
                        self.session.outputs.forEach { self.session.removeOutput($0) }
                        self.session.commitConfiguration(); throw error
                    }
                    guard self.wants(sourceID) else { self.clear(); throw CancellationError() }
                    self.currentID = sourceID; self.deviceID = identifier; self.receiver = receiver
                    self.session.startRunning()
                    guard self.wants(sourceID), self.session.isRunning else { self.clear(); throw CameraError.message("外接视频未启动，请检查 USB 连接、供电与系统权限。") }
                    continuation.resume()
                } catch { receiver.stop(); continuation.resume(throwing: error) }
            }
        }
    }
    func stop(_ identifier: UUID) {
        lock.lock(); if desiredID == identifier { desiredID = nil }; lock.unlock()
        queue.async { if self.currentID == identifier { self.clear() } }
    }
    private func clear() {
        receiver?.stop(); receiver = nil
        if session.isRunning { session.stopRunning() }
        session.beginConfiguration()
        session.inputs.forEach { session.removeInput($0) }; session.outputs.forEach { session.removeOutput($0) }
        session.commitConfiguration(); currentID = nil; deviceID = nil
    }
}

@MainActor
final class ExternalCameraMonitorStore: ObservableObject {
    let live = CameraLiveViewStore()
    @Published private(set) var devices: [ExternalVideoDevice] = []
    @Published private(set) var message = "连接系统可识别的 UVC 相机或 HDMI 视频采集设备后，主动授权并发现。"
    @Published private(set) var isStarting = false
    @Published private(set) var isRunning = false
    @Published private(set) var format = "尚未读取视频信号"
    @Published private(set) var fps = 0.0
    @Published var rotation = 0
    private var sourceID: UUID?
    private var receiver: ExternalVideoReceiver?
    private var operation: Task<Void, Never>?
    private var frameTimes: [TimeInterval] = []
    private var activeDevice: ExternalVideoDevice?
    private var frameCount = 0
    private var watchdog: Task<Void, Never>?
    private lazy var engine = ExternalVideoEngine { [weak self] identifier, error in
        Task { @MainActor in if let self, self.sourceID == identifier { self.stop(failure: error) } }
    }

    func discover() {
        guard !isStarting, !isRunning else { return }
        operation = Task {
            let status = AVCaptureDevice.authorizationStatus(for: .video)
            let authorized: Bool
            if status == .authorized { authorized = true }
            else if status == .notDetermined { authorized = await AVCaptureDevice.requestAccess(for: .video) }
            else { authorized = false }
            guard !Task.isCancelled else { return }
            guard authorized else { message = "外接视频需要系统摄像头权限，请在系统设置中允许；不会改用手机内置摄像头。"; return }
            devices = await engine.discover()
            guard !Task.isCancelled else { return }
            message = devices.isEmpty ? "未发现外接 UVC 设备。该输入依赖系统外接摄像头支持；相机的 USB/PTP 传图模式不能作为 UVC 视频源。iPad 与 iPhone 支持情况不同。" : "已发现 \(devices.count) 个系统外接视频输入；请选择后开始监看。"
        }
    }
    func configure() { receiver?.configure(fps: live.assist.maximumFPS, rotation: rotation) }
    func start(_ device: ExternalVideoDevice) {
        stop()
        let identifier = live.beginMonitorSource(); sourceID = identifier
        activeDevice = device; frameCount = 0
        isStarting = true; format = "等待外接视频帧"; message = "正在打开：" + device.name
        let relay = ExternalVideoReceiver { [weak self] frame in
            Task { @MainActor in
                guard let self, self.sourceID == identifier else { return }
                let receiver = self.receiver
                defer { receiver?.finished() }
                do {
                    try await self.live.receiveMonitorFrame(frame.data, sourceID: identifier)
                    guard self.sourceID == identifier else { return }
                    self.format = "\(frame.width) × \(frame.height) 输入 · 系统转换为 8 位 sRGB 显示帧"
                    self.frameTimes.append(frame.time); self.frameTimes.removeAll { frame.time - $0 > 2 }
                    if let first = self.frameTimes.first, self.frameTimes.count > 1, frame.time > first { self.fps = Double(self.frameTimes.count - 1) / (frame.time - first) }
                    self.frameCount += 1
                    if self.frameCount == 1 { self.saveObservation(result: "已接收真实视频帧", detail: self.format) }
                    self.message = "正在显示外接设备真实视频；LUT 与辅助仅作用于本机。"
                } catch { if self.sourceID == identifier { self.stop(failure: error.localizedDescription) } }
            }
        }
        relay.configure(fps: live.assist.maximumFPS, rotation: rotation); receiver = relay
        operation = Task {
            do {
                try Task.checkCancellation()
                try await engine.start(device: device.id, sourceID: identifier, receiver: relay)
                guard sourceID == identifier, !Task.isCancelled else { engine.stop(identifier); return }
                isStarting = false; isRunning = true
                watchdog = Task {
                    while !Task.isCancelled, sourceID == identifier {
                        do { try await Task.sleep(for: .seconds(1)) } catch { return }
                        if let last = frameTimes.last {
                            if ProcessInfo.processInfo.systemUptime - last > 4 { stop(failure: "外接视频已停止输出，画面已清除，请检查设备并重新开始。"); return }
                        } else if live.state != .playing {
                            do { try await Task.sleep(for: .seconds(4)) } catch { return }
                            if sourceID == identifier && live.state != .playing { stop(failure: "外接设备未输出可显示的视频帧。"); return }
                        }
                    }
                }
            } catch { if sourceID == identifier { stop(failure: error is CancellationError ? nil : error.localizedDescription) } }
        }
    }
    private func saveObservation(result: String, detail: String) {
        guard let device = activeDevice else { return }
        CameraAdapterObservations.shared.save(.init(id: "uvc:" + device.id, name: device.name, model: device.model, firmware: nil,
            connection: "系统外接 UVC 视频", date: Date(), result: result,
            detail: "型号为系统发现的视频输入设备，不据此推测 HDMI 源相机型号。" + detail,
            features: frameCount > 0 ? ["真实视频帧显示", "本机监看 LUT", "LUT 前显示帧亮度分析"] : []))
    }
    func stop(failure: String? = nil) {
        if activeDevice != nil { saveObservation(result: failure == nil ? "监看已停止" : "监看中断或不可用", detail: "本次已显示 \(frameCount) 帧。" + (failure ?? "")) }
        activeDevice = nil
        operation?.cancel(); operation = nil; watchdog?.cancel(); watchdog = nil; receiver?.stop(); receiver = nil
        if let identifier = sourceID { sourceID = nil; live.endMonitorSource(identifier, failure: failure); engine.stop(identifier) }
        isStarting = false; isRunning = false; frameTimes = []; fps = 0; format = "当前未接收外接视频"
        if let failure { message = failure } else { message = "监看已停止，外接视频资源已释放。" }
    }
}

struct MonitorSourcePreview: View {
    @ObserveInjection var inject

    @ObservedObject var live: CameraLiveViewStore
    let emptyTitle: String
    var body: some View {
        ZStack {
            Color.black
            if live.state == .playing, let image = live.image {
                Image(uiImage: image).resizable().scaledToFit().overlay {
                    if let overlay = live.analysis?.overlay { Image(uiImage: overlay).resizable().interpolation(.none).scaledToFit() }
                    if live.assist.grid {
                        Canvas { context, size in
                            var path = Path()
                            for fraction in [1.0 / 3, 2.0 / 3] {
                                path.move(to: CGPoint(x: size.width * fraction, y: 0)); path.addLine(to: CGPoint(x: size.width * fraction, y: size.height))
                                path.move(to: CGPoint(x: 0, y: size.height * fraction)); path.addLine(to: CGPoint(x: size.width, y: size.height * fraction))
                            }
                            context.stroke(path, with: .color(.white.opacity(0.6)), lineWidth: 1)
                        }.aspectRatio(image.size, contentMode: .fit)
                    }
                }
            } else { VStack(spacing: 12) { Image(systemName: "video.slash"); Text(live.error ?? emptyTitle).multilineTextAlignment(.center) }.foregroundStyle(.white).padding() }
        }.aspectRatio(live.image?.size ?? CGSize(width: 16, height: 9), contentMode: .fit).clipShape(RoundedRectangle(cornerRadius: 16))
        .enableInjection()
    }
}

struct ExternalCameraMonitorView: View {
    @ObserveInjection var inject

    @StateObject private var store = ExternalCameraMonitorStore()
    var body: some View {
        ExternalCameraMonitorContent(store: store)
        .enableInjection()
    }
}

private struct ExternalCameraMonitorContent: View {
    @ObserveInjection var inject

    @ObservedObject var store: ExternalCameraMonitorStore
    @StateObject private var luts = CameraLUTStore(namespace: "monitor.external")
    @ObservedObject private var live: CameraLiveViewStore
    @Environment(\.scenePhase) private var scenePhase
    init(store: ExternalCameraMonitorStore) { self.store = store; live = store.live }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("USB 外接视频监看").font(.title2.bold())
                Text("使用系统发现的 UVC 视频设备；相机需提供 UVC 输出，或经 HDMI 采集设备转换。此入口不将 USB 传图设备视作视频输入，支持情况按系统、采集设备和信号分别确认。")
                    .font(.footnote).foregroundStyle(.secondary)
                Button("授权并发现外接视频") { store.discover() }.disabled(store.isRunning || store.isStarting)
                ForEach(store.devices) { device in
                    VStack(alignment: .leading) {
                        Button(device.name + " · 开始监看") { store.start(device) }.disabled(store.isStarting || store.isRunning)
                        Text("系统型号：" + device.model + " · 固件未读取 · 当前连接待实机验证").font(.caption).foregroundStyle(.secondary)
                    }
                }
                MonitorSourcePreview(live: live, emptyTitle: "等待外接视频")
                Text(store.message).font(.footnote)
                Text(store.format + String(format: " · 当前显示 %.1f fps", store.fps)).font(.caption).foregroundStyle(.secondary)
                if store.isStarting { ProgressView() }
                Button("停止并释放外接视频") { store.stop() }.disabled(!store.isStarting && !store.isRunning)
                Picker("画面方向", selection: $store.rotation) { ForEach(0..<4, id: \.self) { Text("\($0 * 90)°").tag($0) } }
                CameraLUTControls(store: luts)
                if let error = live.previewError { Text(error).font(.caption).foregroundStyle(.orange) }
                MonitorAssistPanel(liveView: live, signalDescription: "系统转换后的外接视频显示亮度")
                Text("不录制手机摄像头、麦克风或监看画面。曝光与对焦在相机端操作；监看效果不等于机身录制文件已处理。")
                    .font(.caption).foregroundStyle(.secondary)
            }.padding(18)
        }.navigationTitle("USB 视频监看")
            .task { await luts.loadIfNeeded(); live.setLUT(luts.configuration) }
            .onChange(of: luts.selection) { _, _ in live.setLUT(luts.configuration) }
            .onChange(of: live.assist.maximumFPS) { _, _ in store.configure() }
            .onChange(of: store.rotation) { _, _ in store.configure() }
            .onDisappear { store.stop() }
            .onChange(of: scenePhase) { _, phase in if phase != .active && (store.isStarting || store.isRunning) { store.stop() } }
        .enableInjection()
    }
}
