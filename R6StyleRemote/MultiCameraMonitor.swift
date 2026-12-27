import SwiftUI

@MainActor
private final class MultiCameraSession: ObservableObject, Identifiable {
    let id: String
    let camera: CameraStore
    let owned: Bool
    var live: CameraLiveViewStore { camera.liveView }
    let luts: CameraLUTStore
    init(device: RememberedDevice, primary: CameraStore) {
        id = device.id
        owned = primary.deviceID != device.id || !primary.isConnected
        camera = owned ? CameraStore() : primary
        luts = CameraLUTStore(namespace: "multi." + device.id)
        if owned, let connection = DeviceProfiles.shared.connection(for: device.address) { camera.connect(connection) }
    }
    func close() { camera.capture.cancelSequence(); if owned { camera.disconnect() } }
}

struct MultiCameraMonitorView: View {
    @ObserveInjection var inject

    @ObservedObject var primary: CameraStore
    @ObservedObject private var profiles = DeviceProfiles.shared
    @State private var selection: Set<String> = []
    @State private var sessions: [MultiCameraSession] = []
    @Environment(\.scenePhase) private var scenePhase
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("最多四台已配对的 R6 二代。机身须处于手机可同时访问的网络；此入口使用 Wi-Fi / 局域网 CCAPI。不同设备的延迟、模式与录制状态分别显示。")
                    .font(.footnote).foregroundStyle(.secondary)
                ForEach(profiles.devices) { device in
                    Toggle(device.name + " · " + device.address, isOn: Binding(get: { selection.contains(device.id) }, set: { enabled in
                        if enabled, selection.count < 4 { selection.insert(device.id) } else { selection.remove(device.id) }
                    })).disabled(!sessions.isEmpty)
                }
                HStack {
                    Button("连接所选机身") {
                        sessions = profiles.devices.filter { selection.contains($0.id) }.map { MultiCameraSession(device: $0, primary: primary) }
                    }.disabled(selection.isEmpty || !sessions.isEmpty)
                    Button("停止并释放会话") { stop() }.disabled(sessions.isEmpty)
                }.buttonStyle(.bordered)
                if !sessions.isEmpty {
                    HStack {
                        Button("开始全部录像") { for session in sessions { session.camera.capture.record(start: true, transfers: session.camera.transfers) } }
                        Button("停止全部录像") { for session in sessions { session.camera.capture.record(start: false, transfers: session.camera.transfers) } }
                    }.buttonStyle(.bordered)
                    Text("群组命令分别提交，不保证同步曝光或同时开始；单台失败不会被其他机身的结果覆盖。")
                        .font(.caption).foregroundStyle(.secondary)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 300))], spacing: 16) {
                        ForEach(sessions) { session in MultiCameraTile(session: session) }
                    }
                }
            }.padding(16)
        }.navigationTitle("多机监看")
            .onDisappear { stop() }
            .onChange(of: scenePhase) { _, phase in if phase != .active { stop() } }
        .enableInjection()
    }
    private func stop() { sessions.forEach { $0.close() }; sessions = [] }
}

private struct MultiCameraTile: View {
    @ObserveInjection var inject

    let session: MultiCameraSession
    @ObservedObject private var camera: CameraStore
    @ObservedObject private var capture: CameraCaptureStore
    @ObservedObject private var live: CameraLiveViewStore
    @ObservedObject private var luts: CameraLUTStore
    @ObservedObject private var transfers: CameraTransferStore
    @Environment(\.scenePhase) private var scenePhase
    @State private var movie = true
    init(session: MultiCameraSession) {
        self.session = session; camera = session.camera; capture = session.camera.capture; live = session.live; luts = session.luts; transfers = session.camera.transfers
    }
    private var context: CameraLiveViewContext {
        .init(active: camera.isConnected && scenePhase == .active && !capture.reviewing, connectionID: camera.albumSessionID,
              busy: capture.requiresExclusiveAccess || transfers.isReceivingPhoto, paused: live.isPaused, retryID: live.retryID)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(camera.cameraName ?? "正在连接…").font(.headline)
            Text(camera.notice).font(.caption).foregroundStyle(.secondary)
            CameraLiveViewPanel(camera: camera, liveView: live, luts: luts, connect: {}, chooseRecipe: {}, allowsFullScreen: false)
            Toggle("显示视频控制", isOn: $movie)
            CameraCaptureControls(camera: camera, capture: capture, movie: movie)
        }
        .task { await luts.loadIfNeeded() }
        .onChange(of: luts.selection, initial: true) { _, _ in if context.active { live.setLUT(luts.configuration) } }
        .task(id: context) {
            let client = context.active && !context.busy && !context.paused ? camera.liveViewClient : nil
            if client != nil { live.setLUT(luts.configuration) }
            await live.run(client: client, stopImmediately: context.busy || context.paused || scenePhase == .background || !camera.isConnected)
        }
        .sheet(item: Binding(get: { camera.pairingRequest }, set: { if $0 == nil { camera.cancelPairing() } })) { request in
            CameraPairingView(request: request, confirm: { try camera.confirmPairing(request) }, cancel: { camera.cancelPairing() })
        }
        .enableInjection()
    }
}
