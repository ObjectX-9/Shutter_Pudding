import SwiftUI

struct CameraCapability: Identifiable, Sendable {
    let id: String
    let canRead: Bool
    let canWrite: Bool
    let canExecute: Bool
}

@MainActor
final class CameraCaptureStore: ObservableObject {
    enum Recording: String { case unknown = "待确认", stopped = "未录制", recording = "录制中", manuallyStopped = "用户确认已停止" }
    @Published private(set) var isBusy = false
    @Published private(set) var requiresExclusiveAccess = false
    @Published var reviewing = false
    @Published private(set) var message = "拍摄命令仅发送一次。"
    @Published private(set) var recording: Recording = .unknown
    @Published private(set) var recordingMayBeActive = false
    @Published private(set) var recordingObservedAt: Date?
    @Published private(set) var candidates: [CameraPhoto] = []
    @Published private(set) var countdown: Int?
    @Published private(set) var sequenceRemaining = 0
    @Published private(set) var focusPoint: CGPoint?
    private var client: CameraClient?
    private var operation: Task<Void, Never>?
    private var session = UUID()
    private var readingRecording = false
    var canStartRecording: Bool { !recordingMayBeActive && (recording == .stopped || recording == .manuallyStopped) }
    @Published private(set) var requiresCaptureConfirmation = false

    func attach(_ client: CameraClient) {
        detach(); self.client = client
    }
    func detach() {
        operation?.cancel(); operation = nil; session = UUID(); client = nil
        isBusy = false; requiresExclusiveAccess = false; reviewing = false; countdown = nil; sequenceRemaining = 0; candidates = []; focusPoint = nil
        recording = .unknown; recordingObservedAt = nil; manuallyCheckedAt = nil
        if recordingMayBeActive { message = "连接已中断，录制可能仍在继续；请在机身确认。" }
    }
    func cancelSequence() {
        guard operation != nil else { return }
        operation?.cancel(); countdown = nil; sequenceRemaining = 0
        message = "已取消后续操作；已发送的快门、对焦或录像指令仍可能生效，请核对机身。"
    }

    func shoot(transfers: CameraTransferStore, delay: Int = 0, count: Int = 1, interval: Int = 3) {
        guard !isBusy, !recordingMayBeActive, !requiresCaptureConfirmation, let client else { return }
        let ticket = session
        isBusy = true; requiresExclusiveAccess = true; candidates = []
        operation = Task {
            defer {
                if ticket == session { isBusy = false; requiresExclusiveAccess = false; countdown = nil; sequenceRemaining = 0; operation = nil; transfers.resumeAfterCamera() }
            }
            do {
                await transfers.pauseForCamera()
                try await client.stopLiveView()
                for second in (0..<max(0, delay)).reversed() {
                    countdown = second + 1; try await Task.sleep(for: .seconds(1))
                }
                countdown = nil
                var before = try await allPhotos(client)
                for shot in 0..<max(1, min(count, 999)) {
                    try Task.checkCancellation()
                    guard ticket == session else { return }
                    sequenceRemaining = count - shot
                    message = "正在发送快门…"
                    requiresCaptureConfirmation = true
                    do { try await client.capturePhoto(autofocus: true) }
                    catch {
                        message = "快门结果不明，正在核对新素材；不会重复触发。\(error.localizedDescription)"
                        candidates = (try? await allPhotos(client))?.filter { !Set(before.map(\.id)).contains($0.id) } ?? []
                        throw error
                    }
                    message = "快门请求已接收，正在核对候选照片。"
                    var additions: [CameraPhoto] = []
                    for _ in 0..<6 {
                        try await Task.sleep(for: .milliseconds(600))
                        let current = try await allPhotos(client)
                        additions = current.filter { !Set(before.map(\.id)).contains($0.id) }
                        if !additions.isEmpty { before = current; break }
                    }
                    candidates = additions
                    guard !additions.isEmpty else { message = "未确认新素材，请在相机或相册核对，再点击「已核对结果」。"; return }
                    requiresCaptureConfirmation = false
                    message = "发现 \(additions.count) 个候选素材，请自行确认归属。"
                    if shot + 1 < count { try await Task.sleep(for: .seconds(max(1, interval))) }
                }
            } catch {
                if ticket == session {
                    message = Task.isCancelled ? "后续拍摄已取消，已发送的快门可能生效，请核对。" : "\(message) \(error.localizedDescription)"
                }
            }
        }
    }

    func acknowledgeStopped() { recording = .manuallyStopped; recordingMayBeActive = false; recordingObservedAt = nil; manuallyCheckedAt = Date(); message = "用户已在机身确认停止录像，未自动取得设备状态。" }

    func acknowledgeCapture() { requiresCaptureConfirmation = false; message = "已核对拍摄结果，可再次发起拍摄。" }

    func focus(transfers: CameraTransferStore) {
        guard !isBusy, let client else { return }
        isBusy = true
        let ticket = session
        operation = Task {
            defer { if ticket == session { isBusy = false; operation = nil; if !recordingMayBeActive { transfers.resumeAfterCamera() } } }
            do {
                await transfers.pauseForCamera()
                try Task.checkCancellation()
                guard ticket == session else { return }
                try await client.autofocus()
                if ticket == session { message = "自动对焦指令已发送；请观察画面或机身的实际合焦反馈。" }
            }
            catch { if ticket == session { message = error.localizedDescription } }
        }
    }

    func focus(at point: CGPoint, imageSize: CGSize, transfers: CameraTransferStore) {
        guard !isBusy, let client else { return }
        isBusy = true; let ticket = session
        operation = Task {
            defer { if ticket == session { isBusy = false; operation = nil; if !recordingMayBeActive { transfers.resumeAfterCamera() } } }
            do {
                await transfers.pauseForCamera()
                try Task.checkCancellation()
                guard ticket == session else { return }
                try await client.positionFocus(normalized: point, imageSize: imageSize)
                if ticket == session { focusPoint = point; message = "对焦框位置指令已发送，合焦状态请观察画面。" }
            } catch { if ticket == session { message = error.localizedDescription } }
        }
    }

    func record(start: Bool, transfers: CameraTransferStore) {
        guard !isBusy, let client else { return }
        guard !start || canStartRecording else { message = "录制状态待确认或仍在录制。请先读取状态，或在机身确认停止后再开始。"; return }
        isBusy = true; let ticket = session
        operation = Task {
            var submitted = false
            defer { if ticket == session { isBusy = false; operation = nil; if !recordingMayBeActive { transfers.resumeAfterCamera() } } }
            do {
                await transfers.pauseForCamera()
                try Task.checkCancellation()
                guard ticket == session else { return }
                if let observation = try await client.recordingObservation() {
                    guard ticket == session else { return }
                    let superseded = recording == .manuallyStopped && observation.receivedAt < (manuallyCheckedAt ?? .distantPast)
                    if !superseded {
                        acceptRecording(observation)
                        if start && observation.active { message = "设备已返回正在录制，未重复发送开始指令。"; return }
                    }
                }
                try Task.checkCancellation()
                guard ticket == session else { return }
                let submittedAt = Date()
                recordingMayBeActive = true
                recording = .unknown; recordingObservedAt = nil
                submitted = true
                try await client.recordMovie(start: start)
                guard ticket == session else { return }
                message = "\(start ? "开始" : "停止")录像指令已发送，正在等待设备状态。"
                for _ in 0..<5 {
                    let observation = try await client.recordingObservation(after: submittedAt)
                    try Task.checkCancellation()
                    guard ticket == session else { return }
                    if let observation {
                        acceptRecording(observation)
                        if observation.active == start { message = "相机事件确认：\(recording.rawValue)"; return }
                    }
                    try await Task.sleep(for: .milliseconds(500))
                }
                message = "未取得可确认的录像状态，请在机身核对；指令不会自动重发。"
            } catch { if ticket == session { message = (submitted ? "录像结果待确认：" : "尚未提交录像指令：") + error.localizedDescription } }
        }
    }

    func refreshRecording(reportUnavailable: Bool = true) async {
        guard !isBusy, !readingRecording, let client else { return }
        let ticket = session
        readingRecording = true
        defer { readingRecording = false }
        do {
            if !reportUnavailable, !(await client.allowsBackgroundRequests()) { return }
            let observation = try await client.recordingObservation(background: !reportUnavailable)
            try Task.checkCancellation()
            guard ticket == session, !isBusy else { return }
            if let observation {
                // A manual check can supersede an older cached event, but never a newer one.
                if recording == .manuallyStopped, let manual = manuallyCheckedAt, observation.receivedAt < manual { return }
                acceptRecording(observation)
            } else if reportUnavailable, recording == .unknown { message = "此次未返回录制状态事件，请在机身核对。" }
        } catch { if reportUnavailable, ticket == session, !Task.isCancelled, !isBusy { message = "录制状态读取失败：" + error.localizedDescription } }
    }

    private var manuallyCheckedAt: Date?
    private func acceptRecording(_ observation: CameraRecordingObservation) {
        recording = observation.active ? .recording : .stopped
        recordingMayBeActive = observation.active
        recordingObservedAt = observation.receivedAt
    }

    private func allPhotos(_ client: CameraClient) async throws -> [CameraPhoto] {
        var photos: [CameraPhoto] = []
        for folder in try await client.photoDirectories() {
            // A capture comparison is bounded to the current final page of each directory.
            photos += try await client.photoPage(directory: folder).photos
        }
        return photos
    }
}

struct CameraCaptureControls: View {
    @ObserveInjection var inject

    @ObservedObject var camera: CameraStore
    @ObservedObject var capture: CameraCaptureStore
    let movie: Bool
    @State private var delay = 0
    @State private var shots = 1
    @State private var interval = 3
    @StateObject private var review = CameraAlbumStore()
    @State private var selected: CameraPhoto?
    var body: some View {
        AppCard {
            VStack(alignment: .leading, spacing: 16) {
                Text(capture.message).font(.footnote)
                if let seconds = capture.countdown { Text("\(seconds)").font(.largeTitle.monospacedDigit()).frame(maxWidth: .infinity) }
                if movie {
                    LabeledContent("录制状态", value: capture.recording.rawValue)
                    if let date = capture.recordingObservedAt {
                        Text("设备事件最近确认：" + date.formatted(date: .omitted, time: .standard)).font(.caption).foregroundStyle(.secondary)
                    }
                    HStack {
                        Button("开始录像") { capture.record(start: true, transfers: camera.transfers) }.disabled(!capture.canStartRecording)
                        Button("停止录像") { capture.record(start: false, transfers: camera.transfers) }
                    }.buttonStyle(AppSecondaryButtonStyle())
                    Button("只读取录制状态") { Task { await capture.refreshRecording(); if !capture.recordingMayBeActive { camera.transfers.resumeAfterCamera() } } }
                    Button("已在机身确认停止录像") { capture.acknowledgeStopped(); camera.transfers.resumeAfterCamera() }
                    Text("请在机身切换至视频模式；状态待确认期间限制参数写入和重复开始。")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Picker("倒计时", selection: $delay) { ForEach([0, 2, 5, 10], id: \.self) { Text($0 == 0 ? "立即" : "\($0) 秒").tag($0) } }
                    DisclosureGroup("间隔拍摄") {
                        Stepper("张数 \(shots)", value: $shots, in: 1...999)
                        Stepper("间隔 \(interval) 秒（从上次结果确认后计算）", value: $interval, in: 1...3600)
                        Text("保持前台；退出、后台或取消即停止后续命令。结果不明确时停止序列。彼此独立的快门只发送一次。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    HStack {
                        Button { capture.shoot(transfers: camera.transfers, delay: delay, count: shots, interval: interval) } label: { Label("遥控拍摄", systemImage: "camera.fill") }
                            .buttonStyle(AppPrimaryButtonStyle())
                            .disabled(capture.recordingMayBeActive || capture.requiresCaptureConfirmation)
                        Button("自动对焦") { capture.focus(transfers: camera.transfers) }.buttonStyle(AppSecondaryButtonStyle())
                    }
                    if capture.requiresCaptureConfirmation {
                        Text("上次快门结果待确认。请查看候选素材或机身，再确认可继续拍摄。")
                            .font(.caption).foregroundStyle(.secondary)
                        Button("已核对拍摄结果") { capture.acknowledgeCapture() }.font(.caption)
                    }
                    ForEach(capture.candidates) { photo in
                        Button(photo.filename + " · 候选素材") {
                            Task { await review.attach(client: camera.albumClient, session: camera.albumSessionID); selected = photo }
                        }
                    }
                }
            }.disabled(!camera.isConnected || camera.isBusy || capture.isBusy)
            if capture.isBusy {
                ProgressView()
                Button("取消后续操作") { capture.cancelSequence() }
            }
        }
        .task(id: camera.albumSessionID.uuidString + String(movie)) {
            guard movie, camera.isConnected else { return }
            while !Task.isCancelled && camera.isConnected {
                if !camera.isBusy && !capture.isBusy {
                    await capture.refreshRecording(reportUnavailable: false)
                    if !capture.isBusy {
                        if capture.recordingMayBeActive { await camera.transfers.pauseForCamera() }
                        else { camera.transfers.resumeAfterCamera() }
                    }
                }
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
            }
        }
        .onDisappear { capture.cancelSequence() }
        .onChange(of: movie) { _, _ in capture.cancelSequence() }
        .onChange(of: selected) { _, value in capture.reviewing = value != nil }
        .fullScreenCover(item: $selected) { photo in CameraPhotoDetailView(photo: photo, album: review, transfers: camera.transfers) }
        .enableInjection()
    }
}
