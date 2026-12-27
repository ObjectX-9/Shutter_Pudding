import SwiftUI
import ImageCaptureCore

// A callback may arrive after a cable is removed or a request has timed out.
// Keep continuation ownership in one place so those callbacks cannot resume twice.
@MainActor
private final class CanonUSBCompletion<Value> {
    private var continuation: CheckedContinuation<Value, Error>?
    private var timer: Task<Void, Never>?
    init(_ continuation: CheckedContinuation<Value, Error>, seconds: Double, timeout: @escaping () -> Void) {
        self.continuation = continuation
        timer = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            guard let self, self.continuation != nil else { return }
            timeout()
            self.finish(.failure(CameraError.message("USB 请求超时，请检查相机与数据线。")))
        }
    }
    func finish(_ result: Result<Value, Error>) {
        let saved = continuation; continuation = nil
        timer?.cancel(); timer = nil
        saved?.resume(with: result)
    }
}

@MainActor
final class CanonUSBStore: NSObject, ObservableObject, ICDeviceBrowserDelegate, ICCameraDeviceDelegate {
    static let shared = CanonUSBStore()
    static let wireless = CanonUSBStore(wireless: true)
    let isWireless: Bool
    @Published private(set) var wirelessCamera: CanonWiFiCandidate?
    @Published private(set) var devices: [ICCameraDevice] = []
    @Published private(set) var selected: ICCameraDevice?
    @Published private(set) var model = "佳能 USB 相机"
    @Published private(set) var firmware = ""
    @Published private(set) var message = "关闭相机 Wi-Fi，USB 连接模式选择「照片导入／遥控」，再用数据线连接 iPhone。"
    @Published private(set) var isDiscovering = false
    @Published private(set) var isConnecting = false
    @Published private(set) var isClosing = false
    @Published private(set) var isReady = false
    @Published private(set) var isBusy = false
    @Published private(set) var isStreaming = false
    @Published private(set) var isImporting = false
    @Published private(set) var properties: [UInt32: UInt32] = [:]
    @Published private(set) var options: [UInt32: [UInt32]] = [:]
    @Published private(set) var files: [ICCameraFile] = []
    @Published private(set) var fraction = 0.0
    @Published private(set) var fps = 0.0
    @Published private(set) var captureNeedsReview = UserDefaults.standard.bool(forKey: "usb.captureNeedsReview")
    @Published private(set) var recordingUncertain = false
    let live = CameraLiveViewStore()

    private let browser = ICDeviceBrowser()
    private var generation = UUID()
    private var discoveryID = UUID()
    private var link: (any CanonPTPTransport)?
    private var info: CanonUSBDeviceInfo?
    private var operation: Task<Void, Never>?
    private var polling: Task<Void, Never>?
    private var stream: Task<Void, Never>?
    private var closing: Task<Void, Never>?
    private var progress: Progress?
    private var download: CanonUSBCompletion<String>?
    private var progressWatch: Task<Void, Never>?
    private var propertyRevisions: [UInt32: Int] = [:]
    private var blockedDevices = Set<ObjectIdentifier>()
    private var sessionRequested = false
    private var captureStarted: Date?
    private var recordingTarget: UInt32?
    private var lastKeepAwake = Date.distantPast
    private var receipts = UserDefaults.standard.dictionary(forKey: "usb.importReceipts") as? [String: String] ?? [:]

    override init() { isWireless = false; super.init() }
    private init(wireless: Bool) {
        isWireless = wireless; super.init()
        model = "佳能无线相机"
        message = "在相机选择「连接至 EOS Utility」并添加设备，让 iPhone 加入相机热点或同一局域网，然后开始发现。"
    }
    var hasSelectedCamera: Bool { selected != nil || wirelessCamera != nil }
    var connectionName: String { isWireless ? "无线" : "USB" }

    var canControl: Bool { isReady && !isBusy && !isClosing && !isImporting }
    var canLiveView: Bool { supports(CanonUSBCode.viewfinder) && properties[CanonUSBCode.output] != nil && properties[CanonUSBCode.evfMode] != nil && supports(CanonUSBCode.setProperty) }
    var canCapture: Bool {
        supports(CanonUSBCode.press) && supports(CanonUSBCode.release) && !captureNeedsReview && !recordingUncertain
            && recording == false && properties[CanonUSBProperty.shutter.rawValue] != nil
            && properties[CanonUSBCode.driveMode] == 0 && canSaveToCard
            && ![UInt32(4), 12].contains(properties[CanonUSBProperty.shutter.rawValue] ?? 0)
    }
    var canSaveToCard: Bool {
        guard let destination = properties[CanonUSBCode.destination] else { return false }
        return destination > 0 && destination != 4
    }
    var canFocus: Bool { supports(CanonUSBCode.autofocus) && isStreaming }
    var recording: Bool? {
        guard let value = properties[CanonUSBCode.recording] else { return nil }
        if value == 0 { return false }
        if value == 3 || value == 4 { return true }
        return nil
    }
    var canRecord: Bool { supports(CanonUSBCode.setProperty) && recording != nil && !recordingUncertain }
    var recipes: [Recipe] {
        if let data = UserDefaults.standard.data(forKey: "camera.recipes.v1"), let values = try? JSONDecoder().decode([Recipe].self, from: data) { return values }
        return Recipe.defaults
    }
    func supports(_ opcode: UInt16) -> Bool { info?.operations.contains(opcode) == true }
    func value(_ property: CanonUSBProperty) -> UInt32? { properties[property.rawValue] }
    func choices(_ property: CanonUSBProperty) -> [UInt32] {
        let values = options[property.rawValue] ?? []
        // This adapter saves photographs on the camera card. Do not offer a
        // host-RAM-only target without implementing its transfer handshake.
        return property == .destination ? values.filter { $0 > 0 && $0 != 4 } : values
    }
    func canWrite(_ property: CanonUSBProperty) -> Bool {
        canControl && supports(CanonUSBCode.setProperty) && value(property) != nil
            && (property == .temperature ? value(.whiteBalance) == 9 : choices(property).contains { $0 != value(property) })
    }

    func discover() {
        guard !isDiscovering, !isClosing else { return }
        isDiscovering = true; browser.delegate = self
        let ticket = UUID(); discoveryID = ticket
        message = "请允许访问外接相机素材与控制权限。"
        browser.requestContentsAuthorization { [weak self] status in
            Task { @MainActor in
                guard let self, self.discoveryID == ticket else { return }
                guard status == .authorized else { self.isDiscovering = false; self.message = "外接相机素材权限未开启，请到 iOS 设置中允许后重试。"; return }
                self.browser.requestControlAuthorization { [weak self] control in
                    Task { @MainActor in
                        guard let self, self.discoveryID == ticket else { return }
                        guard control == .authorized else { self.isDiscovering = false; self.message = "外接相机控制权限未开启，请到 iOS 设置中允许后重试。"; return }
                        self.browser.start()
                        self.message = "正在发现佳能 USB 相机；请保持手机解锁，并关闭其他占用相机的 App。"
                    }
                }
            }
        }
    }

    func connect(_ device: ICCameraDevice) {
        guard selected == nil, !isConnecting, !isClosing else { return }
        guard !blockedDevices.contains(ObjectIdentifier(device)) else { message = "上一次 USB 会话未确认关闭，请重新插拔数据线后再连接。"; return }
        guard !device.hasOpenSession else { message = "相机正被其他会话使用，请先关闭其他 USB 相机入口。"; return }
        selected = device; device.delegate = self
        isConnecting = true; isBusy = true
        let ticket = UUID(); generation = ticket
        message = "正在打开 USB 会话…"
        operation = Task { [weak self] in
            guard let self else { return }
            do {
                try self.check(ticket)
                try await self.openSession(device)
                try self.check(ticket)
                let transport = CanonUSBPTPLink(device: device)
                self.link = transport
                transport.didFail = { [weak self] error in
                    guard let self, self.generation == ticket else { return }
                    self.disconnect(error.localizedDescription)
                }
                var details = try CanonUSBDeviceInfo(await transport.send(CanonUSBCode.deviceInfo))
                try self.check(ticket)
                self.model = details.model; self.firmware = details.firmware
                let normalized = details.model.uppercased()
                guard device.usbVendorID == 0x04A9, details.manufacturer.uppercased().contains("CANON"),
                      normalized.contains("R6M2") || normalized.contains("R6 MARK II") || normalized.contains("R6 MARK2") else {
                    throw CameraError.message("已识别 \(details.model)，当前 USB 遥控适配 EOS R6 Mark II；此机型请使用原文件导入入口。")
                }
                guard details.operations.contains(CanonUSBCode.remoteMode), details.operations.contains(CanonUSBCode.eventMode), details.operations.contains(CanonUSBCode.events) else {
                    throw CameraError.message("机身未开放佳能 USB 遥控指令，请确认 USB 模式为「照片导入／遥控」。")
                }
                self.info = details
                _ = try await transport.send(CanonUSBCode.remoteMode, parameters: [1])
                try self.check(ticket)
                details = try CanonUSBDeviceInfo(await transport.send(CanonUSBCode.deviceInfo))
                self.info = details
                _ = try await transport.send(CanonUSBCode.eventMode, parameters: [1])
                for _ in 0..<8 {
                    try self.check(ticket)
                    try await self.refresh(transport)
                    if !self.properties.isEmpty { break }
                    try await Task.sleep(for: .milliseconds(250))
                }
                try self.check(ticket)
                self.refreshFiles(device)
                self.isConnecting = false; self.isBusy = false; self.isReady = true; self.operation = nil
                self.message = "USB 已连接 \(details.model) · 参数以机身返回为准。"
                self.startPolling(ticket)
            } catch {
                guard self.generation == ticket else { return }
                self.isConnecting = false; self.isBusy = false; self.operation = nil
                self.disconnect(error.localizedDescription)
            }
        }
    }

    func connect(_ candidate: CanonWiFiCandidate) {
        guard isWireless, !hasSelectedCamera, !isConnecting, !isClosing else { return }
        wirelessCamera = candidate; isConnecting = true; isBusy = true
        let ticket = UUID(); generation = ticket
        let transport = CanonWiFiPTPLink(endpoint: candidate.endpoint)
        link = transport
        transport.didFail = { [weak self] error in
            guard let self, self.generation == ticket else { return }
            self.disconnect(error.localizedDescription)
        }
        message = "正在连接 \(candidate.name)。首次连接请在机身确认「快门布丁 iPhone」，最长等待 60 秒。"
        operation = Task { [weak self] in
            guard let self else { return }
            do {
                try await transport.open(); try self.check(ticket)
                var details = try CanonUSBDeviceInfo(await transport.send(CanonUSBCode.deviceInfo))
                try self.check(ticket)
                self.model = details.model; self.firmware = details.firmware
                let name = details.model.uppercased()
                guard details.manufacturer.uppercased().contains("CANON"),
                      name.contains("R6M2") || name.contains("R6 MARK II") || name.contains("R6 MARK2") else {
                    throw CameraError.message("已识别 \(details.model)，当前原生无线适配 EOS R6 Mark II，未发送机身控制指令。")
                }
                guard details.operations.contains(CanonUSBCode.remoteMode), details.operations.contains(CanonUSBCode.eventMode), details.operations.contains(CanonUSBCode.events) else {
                    throw CameraError.message("当前连接未开放佳能遥控能力，请在机身使用「连接至 EOS Utility」模式。")
                }
                self.info = details
                _ = try await transport.send(CanonUSBCode.remoteMode, parameters: [1])
                try self.check(ticket)
                details = try CanonUSBDeviceInfo(await transport.send(CanonUSBCode.deviceInfo))
                self.info = details
                _ = try await transport.send(CanonUSBCode.eventMode, parameters: [1])
                for _ in 0..<8 {
                    try self.check(ticket); try await self.refresh(transport)
                    if !self.properties.isEmpty { break }
                    try await Task.sleep(for: .milliseconds(250))
                }
                try self.check(ticket)
                self.isConnecting = false; self.isBusy = false; self.isReady = true; self.operation = nil
                self.message = "无线已连接 \(details.model)，可开启实时取景。后续请在机身选择已保存的配对。"
                self.startPolling(ticket)
            } catch {
                guard self.generation == ticket else { return }
                self.operation = nil; self.isConnecting = false; self.isBusy = false
                self.disconnect(error.localizedDescription)
            }
        }
    }

    private func openSession(_ device: ICCameraDevice) async throws {
        guard !device.hasOpenSession else { throw CameraError.message("相机会话已被占用，请退出其他相机 App 并重新插线。") }
        sessionRequested = true
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let completion = CanonUSBCompletion(continuation, seconds: 15) { [weak self] in
                if self?.devices.contains(where: { $0 === device }) == true { self?.blockedDevices.insert(ObjectIdentifier(device)) }
            }
            device.requestOpenSession(options: nil) { error in
                Task { @MainActor in
                    if let error { completion.finish(.failure(error)) }
                    else { completion.finish(.success(())) }
                }
            }
        }
    }

    func disconnect(_ reason: String? = nil) {
        guard !isClosing, hasSelectedCamera || link != nil else { return }
        let device = selected
        isClosing = true; isReady = false; isConnecting = false
        generation = UUID()
        let pending = operation, eventTask = polling, frameTask = stream, transport = link
        if isImporting { transport?.invalidate() }
        pending?.cancel(); eventTask?.cancel(); frameTask?.cancel(); progress?.cancel()
        download?.finish(.failure(CancellationError())); download = nil
        polling = nil; operation = nil
        message = (reason ?? "\(connectionName)会话已关闭。") + (recording == true || recordingUncertain ? " 机身录像可能继续，请在相机上核对并停止。" : "")
        closing = Task { [weak self] in
            await pending?.value; await eventTask?.value; await frameTask?.value
            if let transport, transport.isValid {
                if self?.info?.operations.contains(CanonUSBCode.eventMode) == true { _ = try? await transport.send(CanonUSBCode.eventMode, parameters: [0], timeout: 3) }
                if transport.isValid, self?.info?.operations.contains(CanonUSBCode.remoteMode) == true { _ = try? await transport.send(CanonUSBCode.remoteMode, parameters: [0], timeout: 3) }
                if let wireless = transport as? CanonWiFiPTPLink { await wireless.close() }
                else { transport.invalidate() }
            }
            let closed: Bool
            if let device { closed = await self?.closeSession(device) ?? false }
            else { closed = true }
            guard let self else { return }
            if let device, !closed, self.devices.contains(where: { $0 === device }) {
                self.blockedDevices.insert(ObjectIdentifier(device)); self.message += " 会话关闭未确认，请重新插拔数据线后再连接。"
            }
            self.link = nil; self.info = nil; self.selected = nil; self.stream = nil; self.closing = nil
            self.wirelessCamera = nil
            self.sessionRequested = false
            self.properties = [:]; self.propertyRevisions = [:]; self.options = [:]; self.files = []
            self.recordingTarget = nil; self.recordingUncertain = false
            self.isBusy = false; self.isStreaming = false; self.isImporting = false; self.isClosing = false; self.fps = 0
        }
    }

    private func closeSession(_ device: ICCameraDevice) async -> Bool {
        guard sessionRequested else { return true }
        if !device.hasOpenSession, !blockedDevices.contains(ObjectIdentifier(device)) { return true }
        do {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let completion = CanonUSBCompletion(continuation, seconds: 6, timeout: {})
                device.requestCloseSession(options: nil) { error in
                    Task { @MainActor in
                        if let error { completion.finish(.failure(error)) }
                        else { completion.finish(.success(())) }
                    }
                }
            }
            return !blockedDevices.contains(ObjectIdentifier(device))
        } catch { return false }
    }

    func stop() {
        let ticket = UUID(); discoveryID = ticket; isDiscovering = false
        disconnect()
        let pending = closing
        Task { [weak self] in
            await pending?.value
            guard let self, self.discoveryID == ticket else { return }
            self.browser.stop(); self.devices = []
        }
    }
    private func check(_ ticket: UUID) throws {
        try Task.checkCancellation()
        guard generation == ticket else { throw CancellationError() }
    }
    private func startPolling(_ ticket: UUID) {
        polling?.cancel()
        polling = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled, self.generation == ticket, let transport = self.link, transport.isValid {
                do {
                    try await self.refresh(transport)
                    try self.check(ticket)
                    if let device = self.selected { self.refreshFiles(device) }
                    if self.isStreaming, self.supports(CanonUSBCode.keepAwake), Date().timeIntervalSince(self.lastKeepAwake) > 20 {
                        _ = try await transport.send(CanonUSBCode.keepAwake)
                        self.lastKeepAwake = Date()
                    }
                    try await Task.sleep(for: .milliseconds(750))
                } catch is CancellationError { return }
                catch let error as CanonUSBPTPError where error.isBusy {
                    do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
                } catch {
                    guard self.generation == ticket else { return }
                    self.disconnect(error.localizedDescription); return
                }
            }
        }
    }

    private func refresh(_ transport: any CanonPTPTransport) async throws {
        let data = try await transport.send(CanonUSBCode.events)
        guard link === transport, !isClosing else { return }
        var reader = CanonUSBReader(data: data)
        guard data.count <= 16_777_216 else { throw CameraError.message("USB 事件数据过大。") }
        while reader.remaining >= 8 {
            let size = Int(try reader.integer(UInt32.self)), kind = try reader.integer(UInt32.self)
            guard size >= 8, size - 8 <= reader.remaining else { throw CameraError.message("USB 事件记录不完整。") }
            var body = CanonUSBReader(data: try reader.bytes(size - 8))
            if kind == 0, size == 8 { break }
            if kind == 0xC189, body.remaining >= 5 {
                let property = try body.integer(UInt32.self)
                guard CanonUSBProperty(rawValue: property) != nil || [CanonUSBCode.output, CanonUSBCode.evfMode, CanonUSBCode.recording, CanonUSBCode.driveMode, CanonUSBCode.destination].contains(property) else { continue }
                let value: UInt32
                switch scalarWidth(property) {
                case 1: value = UInt32(try body.integer(UInt8.self))
                case 2: value = UInt32(try body.integer(UInt16.self))
                default: value = try body.integer(UInt32.self)
                }
                properties[property] = value
                propertyRevisions[property, default: 0] += 1
                if property == CanonUSBCode.recording, recordingTarget == nil || recordingTarget == value { recordingUncertain = false }
            } else if kind == 0xC18A, body.remaining >= 12 {
                let property = try body.integer(UInt32.self), type = try body.integer(UInt32.self), count = Int(try body.integer(UInt32.self))
                guard CanonUSBProperty(rawValue: property) != nil, type == 3, count <= 4096, count <= body.remaining / 4 else { continue }
                var values: [UInt32] = []
                for _ in 0..<count { values.append(scalar(try body.integer(UInt32.self), property: property)) }
                options[property] = Array(Set(values)).sorted()
            }
        }
    }
    private func scalar(_ value: UInt32, property: UInt32) -> UInt32 {
        switch scalarWidth(property) {
        case 1: return value & 0xFF
        case 2: return value & 0xFFFF
        default: return value
        }
    }
    private func scalarWidth(_ property: UInt32) -> Int {
        if property == CanonUSBProperty.whiteBalance.rawValue || property == CanonUSBProperty.pictureStyle.rawValue || property == CanonUSBProperty.compensation.rawValue { return 1 }
        return property == CanonUSBCode.output || property == CanonUSBCode.destination || property == CanonUSBProperty.temperature.rawValue ? 4 : 2
    }

    private func perform(_ action: @escaping (any CanonPTPTransport, UUID) async throws -> Void) {
        guard canControl, let transport = link else { return }
        let ticket = generation; isBusy = true
        operation = Task { [weak self] in
            guard let self else { return }
            defer { if self.generation == ticket { self.isBusy = false; self.operation = nil } }
            do { try await action(transport, ticket) }
            catch { if self.generation == ticket { self.message = error is CancellationError ? "操作已取消。" : error.localizedDescription } }
        }
    }
    private func write(_ property: UInt32, _ value: UInt32, using transport: any CanonPTPTransport) async throws {
        var payload = CanonUSBReader.word(12)
        payload += CanonUSBReader.word(property); payload += CanonUSBReader.word(value)
        _ = try await transport.send(CanonUSBCode.setProperty, payload: payload)
    }
    private func writeAndConfirm(_ property: UInt32, _ value: UInt32, using transport: any CanonPTPTransport, ticket: UUID) async throws {
        try check(ticket)
        try await refresh(transport)
        try check(ticket)
        if properties[property] == value { return }
        let revision = propertyRevisions[property, default: 0]
        try await write(property, value, using: transport)
        for _ in 0..<12 {
            try check(ticket)
            try await refresh(transport)
            if propertyRevisions[property, default: 0] > revision, properties[property] == value { return }
            try await Task.sleep(for: .milliseconds(200))
        }
        throw CameraError.message("写入已发送，但机身尚未确认目标值；请核对当前读数后再操作。")
    }
    func set(_ property: CanonUSBProperty, to value: UInt32) {
        guard canWrite(property), property == .temperature ? (2500...10000).contains(value) && value % 100 == 0 : choices(property).contains(value) else { return }
        if property == .temperature, !choices(property).isEmpty, !choices(property).contains(value) {
            message = "当前机身模式未提供这个色温值，请选择机身允许的值。"; return
        }
        perform { [weak self] transport, ticket in
            guard let self else { return }
            try await self.writeAndConfirm(property.rawValue, value, using: transport, ticket: ticket)
            self.message = "机身已确认：\(property.title) · \(property.label(value))"
        }
    }

    func apply(_ recipe: Recipe) {
        let slot = UInt32(0x20 + recipe.id.slotNumber)
        let code = Int((Double(recipe.exposureThirds) * 8 / 3).rounded())
        let compensation = UInt32(UInt8(bitPattern: Int8(clamping: code)))
        guard choices(.pictureStyle).contains(slot), choices(.whiteBalance).contains(9),
              choices(.compensation).contains(compensation), (2500...10000).contains(recipe.kelvin), recipe.kelvin % 100 == 0,
              value(.temperature) != nil else { message = "当前机身模式不支持这组槽位、色温或曝光补偿，请先切换拍摄模式。"; return }
        guard choices(.temperature).isEmpty || choices(.temperature).contains(UInt32(recipe.kelvin)) else { message = "当前机身模式不支持配方中的色温。"; return }
        perform { [weak self] transport, ticket in
            guard let self else { return }
            self.message = "正在逐项写入配方，请勿操作机身…"
            do {
                for (property, value) in [(CanonUSBProperty.pictureStyle, slot), (.whiteBalance, 9), (.temperature, UInt32(recipe.kelvin)), (.compensation, compensation)] {
                    try await self.writeAndConfirm(property.rawValue, value, using: transport, ticket: ticket)
                }
                self.message = "机身已确认 \(recipe.id.title) 的槽位、色温和曝光补偿；请核对该槽位中预装的照片风格。"
            } catch { throw CameraError.message("配方未全部确认，已生效的参数保留，请核对机身读数。\(error.localizedDescription)") }
        }
    }

    func autofocus() {
        guard canFocus else { return }
        perform { [weak self] transport, _ in
            _ = try await transport.send(CanonUSBCode.autofocus)
            self?.message = "已发送自动对焦，请通过画面核对焦点。"
        }
    }
    func capture() {
        guard canCapture else { return }
        perform { [weak self] transport, ticket in
            guard let self else { return }
            self.captureNeedsReview = true; UserDefaults.standard.set(true, forKey: "usb.captureNeedsReview")
            self.captureStarted = Date()
            var result: Error?
            do { _ = try await transport.send(CanonUSBCode.press, parameters: [3, 0]) } catch { result = error }
            // Release is cleanup, not another exposure. Do it even if the caller was cancelled.
            let releaseError = await Task { @MainActor () -> Error? in
                guard transport.isValid else { return CameraError.message("相机已断开，无法确认快门释放。") }
                do { _ = try await transport.send(CanonUSBCode.release, parameters: [3]); return nil } catch { return error }
            }.value
            try self.check(ticket)
            if let failure = result ?? releaseError { throw CameraError.message("拍摄结果待核对，不会自动重拍。\(failure.localizedDescription)") }
            self.message = "快门指令已接受，等待机身新增文件；未收到文件前请勿重复拍摄。"
        }
    }
    func acknowledgeCapture() {
        guard !isBusy else { return }
        captureStarted = nil; captureNeedsReview = false
        UserDefaults.standard.set(false, forKey: "usb.captureNeedsReview")
        message = "已由你核对拍摄结果，可以再次拍摄。"
    }
    func toggleRecording() {
        guard canRecord, let wasRecording = recording else { return }
        perform { [weak self] transport, ticket in
            guard let self else { return }
            let desired: UInt32 = wasRecording ? 0 : 4
            self.recordingUncertain = true; self.recordingTarget = desired
            do {
                try await self.writeAndConfirm(CanonUSBCode.recording, desired, using: transport, ticket: ticket)
                self.recordingUncertain = false; self.recordingTarget = nil
                self.message = wasRecording ? "机身已确认停止录像。" : "机身已确认正在录像，原文件保存在存储卡。"
            } catch {
                self.recordingUncertain = true
                throw CameraError.message("录像状态待机身确认，不会重发切换指令。\(error.localizedDescription)")
            }
        }
    }
    func refreshState() {
        perform { [weak self] transport, ticket in
            guard let self else { return }
            try await self.refresh(transport); try self.check(ticket)
            if let device = self.selected { self.refreshFiles(device) }
            self.message = self.isWireless ? "已重新读取机身状态。" : "已重新读取机身事件与文件目录。"
        }
    }

    func startLiveView() {
        guard canLiveView, stream == nil else { return }
        perform { [weak self] transport, ticket in
            guard let self, let output = self.properties[CanonUSBCode.output], let mode = self.properties[CanonUSBCode.evfMode] else { return }
            do {
                if mode != 1 { try await self.write(CanonUSBCode.evfMode, 1, using: transport) }
                try self.check(ticket)
                if output & 2 == 0 { try await self.write(CanonUSBCode.output, output | 2, using: transport) }
                try self.check(ticket)
                let sourceID = self.live.beginMonitorSource()
                self.isStreaming = true; self.fps = 0; self.lastKeepAwake = .distantPast
                self.stream = Task { [weak self] in
                    guard let self else { return }
                    var failure: String?
                    var lastFrame = Date(), sample = Date(), frames = 0
                    do {
                        while !Task.isCancelled {
                            try self.check(ticket)
                            let start = Date()
                            do {
                                let data = try await transport.send(CanonUSBCode.viewfinder, parameters: [0x00200000, 0, 0], timeout: 10)
                                if let jpeg = try self.jpeg(in: data) {
                                    try await self.live.receiveMonitorFrame(jpeg, sourceID: sourceID)
                                    lastFrame = Date(); frames += 1
                                    if Date().timeIntervalSince(sample) >= 1 { self.fps = Double(frames) / Date().timeIntervalSince(sample); frames = 0; sample = Date() }
                                }
                            } catch let error as CanonUSBPTPError where error.isBusy { /* Read-only not-ready responses can be polled. */ }
                            guard Date().timeIntervalSince(lastFrame) < 10 else { throw CameraError.message("相机未在 10 秒内返回 JPEG 取景画面；请退出机身菜单并检查拍摄模式。") }
                            let thermal = ProcessInfo.processInfo.thermalState
                            let limit = thermal == .serious || thermal == .critical ? 5 : max(1, min(30, self.live.assist.maximumFPS))
                            let delay = max(0.02, 1 / Double(limit) - Date().timeIntervalSince(start))
                            try await Task.sleep(for: .seconds(delay))
                        }
                    } catch is CancellationError { }
                    catch { failure = error.localizedDescription }
                    let cleanupError = await self.restoreViewfinder(transport, output: output, mode: mode)
                    self.live.endMonitorSource(sourceID, failure: failure)
                    if self.generation == ticket {
                        self.isStreaming = false; self.stream = nil; self.fps = 0
                        self.message = [failure ?? "取景已停止。", cleanupError].compactMap { $0 }.joined(separator: " ")
                    }
                }
                self.message = "\(self.connectionName)取景已开启，正在等待机身画面…"
            } catch {
                let cleanup = await self.restoreViewfinder(transport, output: output, mode: mode)
                throw CameraError.message([error.localizedDescription, cleanup].compactMap { $0 }.joined(separator: " "))
            }
        }
    }
    private func restoreViewfinder(_ transport: any CanonPTPTransport, output: UInt32, mode: UInt32) async -> String? {
        await Task { @MainActor () -> String? in
            guard transport.isValid else { return "\(self.connectionName)已中断，请在机身核对取景输出。" }
            do {
                try await self.write(CanonUSBCode.output, output, using: transport)
                try await self.write(CanonUSBCode.evfMode, mode, using: transport)
                return nil
            } catch { return "取景输出恢复未确认：\(error.localizedDescription)" }
        }.value
    }
    func stopLiveView() {
        guard canControl, let running = stream else { return }
        perform { _, _ in running.cancel(); await running.value }
    }
    private func jpeg(in data: Data) throws -> Data? {
        guard data.count <= 16_777_216 else { throw CameraError.message("USB 取景帧过大。") }
        var reader = CanonUSBReader(data: data)
        while reader.remaining >= 8 {
            let length = Int(try reader.integer(UInt32.self)), kind = try reader.integer(UInt32.self)
            guard length >= 8, length - 8 <= reader.remaining else { throw CameraError.message("USB 取景帧结构不完整。") }
            let body = try reader.bytes(length - 8)
            if [UInt32(1), 9, 11].contains(kind), body.count >= 4, body[0] == 0xFF, body[1] == 0xD8 { return body }
        }
        return nil
    }

    func fileKey(_ file: ICCameraFile) -> String {
        let serial = info?.serial ?? ""
        let identity = serial.isEmpty ? selected?.uuidString : serial
        let trustworthy = identity != nil && file.creationDate != nil && file.fileSize > 0 && file.name != nil
        let scope = trustworthy ? identity! : generation.uuidString + ":" + String(describing: ObjectIdentifier(file))
        return scope + ":\(file.ptpObjectHandle):\(file.fileSize):\(file.creationDate?.timeIntervalSince1970 ?? 0):" + (file.name ?? "")
    }
    private func refreshFiles(_ device: ICCameraDevice) {
        guard selected === device else { return }
        files = (device.mediaFiles ?? []).compactMap { $0 as? ICCameraFile }.sorted { ($0.creationDate ?? .distantPast) > ($1.creationDate ?? .distantPast) }
    }
    func importFiles(_ values: [ICCameraFile]) {
        guard !values.isEmpty, recording == false, !recordingUncertain else { return }
        let requested = values.filter { item in files.contains { $0 === item } }
        guard requested.count == values.count else { return }
        perform { [weak self] transport, ticket in
            guard let self else { return }
            self.isImporting = true; self.fraction = 0
            let events = self.polling, frames = self.stream
            events?.cancel(); frames?.cancel()
            await events?.value; await frames?.value
            self.polling = nil
            defer {
                self.progressWatch?.cancel(); self.progressWatch = nil; self.progress = nil; self.download = nil
                if self.generation == ticket { self.isImporting = false; self.startPolling(ticket) }
            }
            for (index, file) in requested.enumerated() {
                try self.check(ticket)
                let identity = self.fileKey(file)
                if let existing = self.receipts[identity], FileManager.default.fileExists(atPath: existing) {
                    self.fraction = Double(index + 1) / Double(requested.count); continue
                }
                let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("USBImports/" + UUID().uuidString, isDirectory: true)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                do {
                    let free = try folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage ?? 0
                    guard file.fileSize >= 0, free > 50_000_000, file.fileSize < free - 50_000_000 else { throw CameraError.message("手机存储空间不足，未开始导入。") }
                    self.message = "正在导入 \(index + 1)/\(requested.count)：" + (file.name ?? "原文件")
                    let name: String = try await withCheckedThrowingContinuation { continuation in
                        let completion = CanonUSBCompletion(continuation, seconds: 3600) { [weak self] in
                            self?.progress?.cancel()
                            if self?.generation == ticket { self?.disconnect("USB 文件读取超时，已关闭会话，请核对文件后重新连接。") }
                        }
                        self.download = completion
                        self.progress = file.requestDownload(options: [.downloadsDirectoryURL: folder, .overwrite: false, .deleteAfterSuccessfulDownload: false]) { name, error in
                            Task { @MainActor in
                                if let error { completion.finish(.failure(error)) }
                                else if let name { completion.finish(.success(name)) }
                                else { completion.finish(.failure(CameraError.message("相机未返回已保存的文件名。"))) }
                            }
                        }
                        self.progressWatch?.cancel()
                        self.progressWatch = Task { [weak self] in
                            var observed = -1.0, lastProgress = Date()
                            while !Task.isCancelled, let self, self.generation == ticket {
                                let reported = self.progress?.fractionCompleted ?? 0
                                let current = reported.isFinite ? min(1, max(0, reported)) : 0
                                if current > observed { observed = current; lastProgress = Date() }
                                self.fraction = (Double(index) + current) / Double(requested.count)
                                if Date().timeIntervalSince(lastProgress) > 30 {
                                    self.disconnect("USB 文件读取停滞，已关闭会话；未完成的文件不会加入本地作品。")
                                    return
                                }
                                do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
                            }
                        }
                    }
                    try self.check(ticket)
                    self.progressWatch?.cancel(); self.progressWatch = nil
                    let target = folder.appendingPathComponent(URL(fileURLWithPath: name).lastPathComponent)
                    let bytes = try target.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                    guard bytes > 0, file.fileSize == 0 || Int64(bytes) == file.fileSize else { throw CameraError.message("文件大小不完整，未加入本地作品。") }
                    try LocalPhotoLibrary.shared.register(target)
                    self.receipts[identity] = target.path
                    UserDefaults.standard.set(self.receipts, forKey: "usb.importReceipts")
                    self.fraction = Double(index + 1) / Double(requested.count)
                } catch {
                    // Keep partial files isolated; they are never registered as finished imports.
                    throw error
                }
            }
            self.message = "已完成 \(requested.count) 项原文件导入，可在「近期作品与传输」查看。"
        }
    }
    func cancelImport() {
        guard isImporting else { return }
        // Closing the session prevents ImageCaptureCore's unfinished download from
        // overlapping the next PTP command, even when cancellation is delayed.
        disconnect("导入已取消，存储卡原文件保留；已完成的文件仍可在本地作品查看。")
    }

    func deviceBrowser(_ browser: ICDeviceBrowser, didAdd device: ICDevice, moreComing: Bool) {
        guard isDiscovering, let camera = device as? ICCameraDevice, camera.usbVendorID == 0x04A9 else { return }
        if !devices.contains(where: { $0 === camera }) { devices.append(camera) }
    }
    func deviceBrowser(_ browser: ICDeviceBrowser, didRemove device: ICDevice, moreGoing: Bool) {
        removed(device)
    }
    private func removed(_ device: ICDevice) {
        blockedDevices.remove(ObjectIdentifier(device))
        devices.removeAll { $0 === device }
        guard selected === device else { return }
        link?.invalidate()
        disconnect("USB 数据线已断开；未确认的拍摄、录像请在机身核对。")
    }
    func device(_ device: ICDevice, didOpenSessionWithError error: Error?) { }
    func device(_ device: ICDevice, didCloseSessionWithError error: Error?) {
        guard selected === device, !isClosing else { return }
        link?.invalidate()
        disconnect(error?.localizedDescription ?? "相机关闭了 USB 会话，请重新连接。")
    }
    func didRemove(_ device: ICDevice) { removed(device) }
    func cameraDevice(_ camera: ICCameraDevice, didAdd items: [ICCameraItem]) {
        guard selected === camera else { return }
        refreshFiles(camera)
        if let started = captureStarted, items.compactMap({ $0 as? ICCameraFile }).contains(where: { ($0.creationDate ?? .distantPast).timeIntervalSince(started) >= -2 }) {
            captureStarted = nil
            message = "机身报告新增文件，请核对文件后确认拍摄结果。"
        }
    }
    func cameraDevice(_ camera: ICCameraDevice, didRemove items: [ICCameraItem]) { refreshFiles(camera) }
    func cameraDevice(_ camera: ICCameraDevice, didRenameItems items: [ICCameraItem]) { refreshFiles(camera) }
    func cameraDevice(_ camera: ICCameraDevice, didReceiveThumbnail thumbnail: CGImage?, for item: ICCameraItem, error: Error?) { }
    func cameraDevice(_ camera: ICCameraDevice, didReceiveMetadata metadata: [AnyHashable: Any]?, for item: ICCameraItem, error: Error?) { }
    func cameraDeviceDidChangeCapability(_ camera: ICCameraDevice) { }
    func cameraDevice(_ camera: ICCameraDevice, didReceivePTPEvent eventData: Data) { }
    func deviceDidBecomeReady(withCompleteContentCatalog device: ICCameraDevice) { refreshFiles(device) }
    func cameraDeviceDidRemoveAccessRestriction(_ device: ICDevice) { }
    func cameraDeviceDidEnableAccessRestriction(_ device: ICDevice) {
        if selected === device { disconnect("相机访问受限，请解锁手机和相机后重新连接。") }
    }
}
