import SwiftUI

struct CameraLiveViewContext: Equatable {
    let active: Bool
    let connectionID: UUID
    let busy: Bool
    let paused: Bool
    let retryID: UUID
}

@MainActor
final class CameraLiveViewStore: ObservableObject {
    enum State { case idle, starting, waiting, playing, failed }

    @Published private(set) var image: UIImage?
    @Published private(set) var state: State = .idle
    @Published private(set) var error: String?
    @Published private(set) var previewError: String?
    @Published private(set) var retryID = UUID()
    @Published var isPaused = false {
        didSet { if isPaused { stopImmediately() } }
    }
    @Published var assist = MonitorConfiguration()
    @Published private(set) var analysis: MonitorAnalysis?
    private let analyzer = MonitorAnalyzer()
    private var analyzedAt = Date.distantPast
    @Published var poseGuide = PoseGuideConfiguration() {
        didSet {
            if !poseGuide.enabled { cancelPoseAnalysis() }
            else if !oldValue.enabled {
                poseAnalyzedAt = .distantPast
                if let latestFrame { schedulePoseAnalysis(latestFrame, ticket: requestID) }
            }
        }
    }
    @Published private(set) var poseObservation: PoseGuideObservation?
    @Published private(set) var poseError: String?
    private let poseAnalyzer = PoseGuideAnalyzer()
    private var poseAnalyzedAt = Date.distantPast
    private var poseTask: Task<Void, Never>?
    private var poseAttemptID = UUID()

    private var operation: Task<Void, Never>?
    private var streamClient: CameraClient?
    private var streamRetryID: UUID?
    private var subscribers: [UUID: CheckedContinuation<Void, Never>] = [:]
    private var delayedStop: Task<Void, Never>?
    private var requestID = UUID()
    private let renderer = CameraLUTRenderer()
    private var lutConfiguration = CameraLUTConfiguration.original
    private var lutVersion = UUID()
    private var latestFrame: Data?
    private var frameVersion = UUID()
    private var previewTask: Task<Void, Never>?

    func setLUT(_ configuration: CameraLUTConfiguration) {
        lutConfiguration = configuration
        lutVersion = UUID()
        previewError = nil
        previewTask?.cancel()
        guard let data = latestFrame else { return }
        let ticket = requestID
        let frame = frameVersion
        let version = lutVersion
        previewTask = Task { [weak self] in
            do {
                try await self?.renderFrame(data, ticket: ticket, frame: frame, version: version)
            } catch {
                guard let self, self.requestID == ticket, self.frameVersion == frame,
                      self.lutVersion == version, !Task.isCancelled, !(error is CancellationError) else { return }
                self.previewError = error.localizedDescription
            }
        }
    }

    private func clearFrames() {
        cancelPoseAnalysis()
        previewTask?.cancel()
        previewTask = nil
        latestFrame = nil
        frameVersion = UUID()
        image = nil
        analysis = nil
        previewError = nil
    }

    private func cancelPoseAnalysis() {
        poseTask?.cancel(); poseTask = nil; poseAttemptID = UUID()
        poseObservation = nil; poseError = nil; poseAnalyzedAt = .distantPast
    }

    private func schedulePoseAnalysis(_ data: Data, ticket: UUID) {
        let hot = [.serious, .critical].contains(ProcessInfo.processInfo.thermalState)
        guard poseGuide.enabled, poseTask == nil,
              Date().timeIntervalSince(poseAnalyzedAt) >= (hot ? 0.7 : 0.3) else { return }
        poseAnalyzedAt = Date()
        let attempt = UUID(); poseAttemptID = attempt
        poseTask = Task { [weak self] in
            guard let self else { return }
            defer { if self.poseAttemptID == attempt { self.poseTask = nil } }
            do {
                let result = try await self.poseAnalyzer.analyze(data)
                guard self.requestID == ticket, self.poseAttemptID == attempt,
                      self.poseGuide.enabled, !Task.isCancelled else { return }
                self.poseObservation = result; self.poseError = nil
            } catch {
                guard self.requestID == ticket, self.poseAttemptID == attempt,
                      self.poseGuide.enabled, !Task.isCancelled, !(error is CancellationError) else { return }
                self.poseObservation = nil
                self.poseError = "人体识别暂不可用，可继续参考白色姿势轮廓。"
            }
        }
    }

    private func renderFrame(_ data: Data, ticket: UUID, frame: UUID, version: UUID) async throws {
        let configuration = lutConfiguration
        do {
            let rendered = try await renderer.render(data, configuration: configuration)
            try Task.checkCancellation()
            guard requestID == ticket, frameVersion == frame, lutVersion == version else { return }
            image = rendered.image
            schedulePoseAnalysis(data, ticket: ticket)
            if !assist.waveform && !assist.falseColor && !assist.peaking && !assist.zebra {
                if analysis != nil { analysis = nil }
            } else if Date().timeIntervalSince(analyzedAt) > 0.2 {
                let configuration = assist
                let result = try? await analyzer.analyze(data, configuration: configuration)
                guard requestID == ticket, frameVersion == frame, lutVersion == version, !Task.isCancelled else { return }
                analysis = result; analyzedAt = Date()
            }
            if previewError != nil { previewError = nil }
            if state != .playing { state = .playing }
        } catch {
            if Task.isCancelled || error is CancellationError { throw CancellationError() }
            guard requestID == ticket, frameVersion == frame, lutVersion == version else { return }
            let original = try await renderer.render(data, configuration: .original)
            try Task.checkCancellation()
            guard requestID == ticket, frameVersion == frame, lutVersion == version else { return }
            image = original.image
            schedulePoseAnalysis(data, ticket: ticket)
            let message = "当前 LUT 无法预览，已显示原画。\(error.localizedDescription)"
            if previewError != message { previewError = message }
            if state != .playing { state = .playing }
        }
    }

    func retry() {
        isPaused = false
        retryID = UUID()
    }

    func beginMonitorSource() -> UUID {
        stopImmediately()
        requestID = UUID(); clearFrames(); error = nil; state = .starting; analyzedAt = .distantPast
        return requestID
    }

    func receiveMonitorFrame(_ data: Data, sourceID: UUID) async throws {
        guard requestID == sourceID else { return }
        latestFrame = data; frameVersion = UUID()
        try await renderFrame(data, ticket: sourceID, frame: frameVersion, version: lutVersion)
    }

    func endMonitorSource(_ sourceID: UUID, failure: String? = nil) {
        guard requestID == sourceID else { return }
        requestID = UUID(); clearFrames(); error = failure; state = failure == nil ? .idle : .failed
    }

    func run(client: CameraClient?, stopImmediately: Bool = false) async {
        guard !Task.isCancelled else { return }
        guard let client, !isPaused else {
            if stopImmediately { self.stopImmediately() }
            return
        }
        let subscriber = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else { continuation.resume(); return }
                subscribers[subscriber] = continuation
                startSessionIfNeeded(client)
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.removeSubscriber(subscriber) }
        }
    }

    private func removeSubscriber(_ id: UUID) {
        subscribers.removeValue(forKey: id)?.resume()
        guard subscribers.isEmpty, operation != nil, state != .failed, delayedStop == nil else { return }
        // Keep the hardware session briefly while pages replace their subscribers.
        delayedStop = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(1500)) } catch { return }
            guard let self, self.subscribers.isEmpty else { return }
            if self.state == .failed { self.delayedStop = nil; return }
            self.stopImmediately()
        }
    }

    func stopImmediately() {
        delayedStop?.cancel(); delayedStop = nil
        let pending = Array(subscribers.values)
        subscribers.removeAll()
        pending.forEach { $0.resume() }
        operation?.cancel()
        // Retain the task until its cleanup completes. A replacement session
        // always awaits it before sending another live-view start command.
        streamClient = nil; streamRetryID = nil; requestID = UUID()
        clearFrames(); error = nil; state = .idle
    }

    private func startSessionIfNeeded(_ client: CameraClient) {
        delayedStop?.cancel(); delayedStop = nil
        if streamClient === client, streamRetryID == retryID {
            if operation != nil || state == .failed { return }
        }
        let previous = operation
        previous?.cancel()
        streamClient = client; streamRetryID = retryID
        let ticket = UUID()
        requestID = ticket
        clearFrames()
        error = nil
        state = .idle
        state = .starting
        operation = Task { [weak self] in
            guard let self else { return }
            if let previous { await previous.value }
            guard self.requestID == ticket, !Task.isCancelled else { return }
            guard !self.subscribers.isEmpty else {
                self.operation = nil; self.streamClient = nil; self.state = .idle
                return
            }
            do {
                try Task.checkCancellation()
                try await client.startLiveView()
                var unavailableFrames = 0
                while !Task.isCancelled {
                    try Task.checkCancellation()
                    guard self.requestID == ticket else { break }
                    if self.subscribers.isEmpty {
                        try await Task.sleep(for: .milliseconds(100))
                        continue
                    }
                    let frameStarted = Date()
                    let frameData = try await client.liveViewFrame()
                    if let data = frameData {
                        unavailableFrames = 0
                        self.latestFrame = data
                        self.frameVersion = UUID()
                        try await self.renderFrame(data, ticket: ticket, frame: self.frameVersion, version: self.lutVersion)
                        let hot = [.serious, .critical].contains(ProcessInfo.processInfo.thermalState)
                        let fps = hot ? min(5, self.assist.maximumFPS) : max(1, self.assist.maximumFPS)
                        let wait = 1 / Double(fps) - Date().timeIntervalSince(frameStarted)
                        if wait > 0 { try await Task.sleep(for: .seconds(wait)) }
                    } else {
                        unavailableFrames += 1
                        self.clearFrames()
                        self.state = .waiting
                        guard unavailableFrames < 8 else {
                            throw CameraError.message("相机暂未提供取景画面，请回到拍摄模式后重试取景。")
                        }
                        try await Task.sleep(for: .seconds(1))
                    }
                }
            } catch {
                if self.requestID == ticket, !Task.isCancelled, !(error is CancellationError) {
                    self.clearFrames()
                    self.error = error.localizedDescription
                    self.state = .failed
                }
            }
            // Cleanup must run in a fresh task even when the frame loop was cancelled.
            let stopError = await Task { () -> String? in
                do { try await client.stopLiveView(); return nil }
                catch { return error.localizedDescription }
            }.value
            if self.requestID == ticket {
                self.operation = nil
                self.clearFrames()
                if let stopError, self.error == nil {
                    self.error = stopError
                    self.state = .failed
                } else if self.state != .failed {
                    self.state = .idle
                }
            }
        }
    }
}

struct CameraLiveViewPanel: View {
    @ObserveInjection var inject

    @ObservedObject var camera: CameraStore
    @ObservedObject var liveView: CameraLiveViewStore
    @ObservedObject var luts: CameraLUTStore
    let connect: () -> Void
    let chooseRecipe: () -> Void
    let allowsFullScreen: Bool
    @State private var isFullScreen = false
    @ObservedObject private var capture: CameraCaptureStore
    @ObservedObject private var transfers: CameraTransferStore
    @Environment(\.scenePhase) private var scenePhase

    init(camera: CameraStore, liveView: CameraLiveViewStore, luts: CameraLUTStore, connect: @escaping () -> Void, chooseRecipe: @escaping () -> Void, allowsFullScreen: Bool = true) {
        self.camera = camera; self.liveView = liveView; self.luts = luts; self.connect = connect; self.chooseRecipe = chooseRecipe; self.capture = camera.capture; self.transfers = camera.transfers; self.allowsFullScreen = allowsFullScreen
    }

    private var showingFrame: Bool {
        camera.isConnected && !liveView.isPaused && liveView.state == .playing
    }

    private var status: String {
        if !camera.isConnected { return "未连接" }
        if camera.isBusy { return liveView.state == .playing ? "实时 · 同步中" : "同步中" }
        if liveView.isPaused { return "已暂停" }
        switch liveView.state {
        case .idle: return "准备取景"
        case .starting: return "正在开启"
        case .waiting: return "等待画面"
        case .playing: return "实时"
        case .failed: return "读取失败"
        }
    }

    private var explanation: String {
        if !camera.isConnected { return "连接相机后，即可查看实时画面。" }
        if camera.isBusy { return "正在与相机同步设置，取景会话保持连接。" }
        if liveView.isPaused { return "点击继续取景，重新接收相机画面。" }
        if let error = liveView.error { return error }
        if liveView.state == .waiting { return "暂未收到画面，正在等待相机恢复取景…" }
        return "正在开启相机取景，请稍候…"
    }

    var body: some View {
        AppCard {
            VStack(spacing: 16) {
                HStack {
                    Label("实时取景", systemImage: "viewfinder")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    HStack(spacing: 6) {
                        if showingFrame {
                            Circle().fill(AppStyle.accent).frame(width: 6, height: 6)
                        }
                        Text(status).font(.caption.weight(.medium))
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(AppStyle.inset, in: Capsule())
                    if allowsFullScreen {
                    Button { isFullScreen = true } label: {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .frame(width: 44, height: 44)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("全屏取景")
                    }
                }
                Color(white: 0.06)
                    .aspectRatio(liveView.image.map { $0.size.width / max(1, $0.size.height) } ?? 3.0 / 2.0, contentMode: .fit)
                    .overlay { preview }
                    .clipShape(RoundedRectangle(cornerRadius: 22))
                PoseGuideControls(liveView: liveView)
                CameraLUTControls(store: luts)
                if let error = liveView.previewError {
                    Label(error, systemImage: "exclamationmark.circle")
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if camera.isConnected {
                    HStack(spacing: 12) {
                        Button {
                            if liveView.state == .failed { camera.retryLiveView() }
                            else { liveView.isPaused.toggle() }
                        } label: {
                            Label(liveView.state == .failed ? "重试取景" : liveView.isPaused ? "继续取景" : "暂停取景",
                                  systemImage: liveView.state == .failed ? "arrow.clockwise" : liveView.isPaused ? "play.fill" : "pause.fill")
                        }
                        .buttonStyle(AppSecondaryButtonStyle())
                        .disabled(camera.isBusy)
                        Spacer(minLength: 0)
                        Button(action: chooseRecipe) {
                            Label("选择配方", systemImage: "slider.horizontal.3")
                        }
                        .buttonStyle(AppPrimaryButtonStyle())
                    }
                } else {
                    Button(action: connect) {
                        Label("连接相机", systemImage: "wifi").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(AppPrimaryButtonStyle())
                    .disabled(camera.isBusy)
                }
            }
        }
        .fullScreenCover(isPresented: $isFullScreen) {
            ZStack {
                Color.black.ignoresSafeArea()
                preview
                    .ignoresSafeArea()
            }
            .overlay(alignment: .topTrailing) {
                Button { isFullScreen = false } label: {
                    Image(systemName: "arrow.down.right.and.arrow.up.left")
                        .font(.headline)
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                        .background(.black.opacity(0.6), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("退出全屏")
                .padding(16)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if liveView.poseGuide.enabled {
                    VStack(spacing: 10) {
                        PoseGuideControls(liveView: liveView, compact: true)
                        Button { capture.shoot(transfers: camera.transfers) } label: {
                            Label("拍摄", systemImage: "camera.fill").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(!camera.isConnected || camera.isBusy || capture.isBusy || capture.recordingMayBeActive || capture.requiresCaptureConfirmation)
                    }
                    .padding(14)
                    .foregroundStyle(.white)
                    .background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 18))
                    .frame(maxWidth: 500)
                    .padding(16)
                }
            }
            .statusBarHidden(true)
            .persistentSystemOverlays(.hidden)
            .task(id: fullScreenContext) {
                let context = fullScreenContext
                await liveView.run(client: context.active && !context.busy && !context.paused ? camera.liveViewClient : nil,
                                   stopImmediately: context.busy || context.paused || scenePhase == .background || !camera.isConnected)
            }
        }
        .enableInjection()
    }

    private var fullScreenContext: CameraLiveViewContext {
        .init(active: camera.isConnected && scenePhase == .active && !capture.reviewing, connectionID: camera.albumSessionID,
              busy: capture.requiresExclusiveAccess || transfers.isReceivingPhoto,
              paused: liveView.isPaused, retryID: liveView.retryID)
    }

    private var preview: some View {
        GeometryReader { geometry in
            if showingFrame, let image = liveView.image {
                let scale = min(geometry.size.width / max(1, image.size.width), geometry.size.height / max(1, image.size.height))
                let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(width: size.width, height: size.height)
                    .overlay {
                        if let overlay = liveView.analysis?.overlay {
                            Image(uiImage: overlay).resizable().interpolation(.none).scaledToFit()
                        }
                        if liveView.assist.grid {
                            Canvas { context, size in
                                var path = Path()
                                for fraction in [1.0 / 3, 2.0 / 3] {
                                    path.move(to: CGPoint(x: size.width * fraction, y: 0)); path.addLine(to: CGPoint(x: size.width * fraction, y: size.height))
                                    path.move(to: CGPoint(x: 0, y: size.height * fraction)); path.addLine(to: CGPoint(x: size.width, y: size.height * fraction))
                                }
                                context.stroke(path, with: .color(.white.opacity(0.5)), lineWidth: 1)
                            }.aspectRatio(image.size, contentMode: .fit)
                        }
                        if liveView.poseGuide.enabled {
                            PoseGuideOverlay(configuration: $liveView.poseGuide, observation: liveView.poseObservation)
                                .aspectRatio(image.size, contentMode: .fit)
                        }
                    }
                    .frame(width: geometry.size.width, height: geometry.size.height)
                    .clipped()
                    .contentShape(Rectangle())
                    .onTapGesture { point in
                        let origin = CGPoint(x: (geometry.size.width - size.width) / 2, y: (geometry.size.height - size.height) / 2)
                        guard !camera.isBusy, !(liveView.poseGuide.enabled && liveView.poseGuide.adjusting),
                              CGRect(origin: origin, size: size).contains(point) else { return }
                        capture.focus(at: CGPoint(x: (point.x - origin.x) / size.width, y: (point.y - origin.y) / size.height), imageSize: image.size, transfers: camera.transfers)
                    }
                    .accessibilityLabel("相机实时画面，轻点选择对焦位置")
            } else if liveView.poseGuide.enabled {
                PhotoGuideViewfinder(configuration: $liveView.poseGuide)
                    .aspectRatio(3.0 / 2.0, contentMode: .fit)
                    .frame(width: geometry.size.width, height: geometry.size.height)
            } else {
                VStack(spacing: 14) {
                    if camera.isConnected && !camera.isBusy && !liveView.isPaused
                        && [.starting, .waiting, .idle].contains(liveView.state) {
                        ProgressView().tint(.white)
                    } else {
                        Image(systemName: liveView.state == .failed ? "exclamationmark.triangle" : "viewfinder")
                            .font(.system(size: 34, weight: .light))
                    }
                    Text(status).font(.headline)
                    Text(explanation)
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.65))
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .foregroundStyle(.white)
                .padding(20)
                .frame(width: geometry.size.width, height: geometry.size.height)
            }
        }
    }
}
