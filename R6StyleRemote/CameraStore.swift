import SwiftUI

@MainActor
final class CameraStore: ObservableObject {
    let liveView = CameraLiveViewStore()
    let transfers = CameraTransferStore()
    let capture = CameraCaptureStore()
    @Published private(set) var deviceID = ""
    @Published private(set) var lastSyncedAt: Date?
    @Published private(set) var capabilities: [CameraCapability] = []
    @Published private(set) var telemetry: [String: JSONValue] = [:]
    @Published private(set) var telemetryErrors: [String: String] = [:]
    @Published private(set) var isReadingLens = false
    private var telemetryRequests: [String: Date] = [:]
    private var lensTask: Task<Void, Never>?
    @Published private(set) var recipes: [Recipe]
    @Published private(set) var albumSessionID = UUID()
    @Published private(set) var snapshot: CameraSnapshot?
    @Published private(set) var cameraName: String?
    @Published private(set) var firmware: String?
    @Published private(set) var isBusy = false
    @Published private(set) var applying: StyleSlot?
    @Published private(set) var notice = "连接相机后，点选一套配方。"
    @Published private(set) var noticeKind: NoticeKind = .info
    @Published private(set) var pairingRequest: CameraPairingRequest?

    enum NoticeKind { case info, success, error }

    private var isApplyingComparison = false
    private var isUpdatingParameter = false
    private var client: CameraClient?
    private var operation: Task<Void, Never>?
    private var closingTask: Task<Void, Never>?
    private var sessionID = UUID()
    private var passiveSessionID: UUID?
    private var pairingSessionID: UUID?
    private var lastConnection: CameraConnection?
    private var reconnectTask: Task<Void, Never>?
    private var isForeground = false
    private var autoReconnectEnabled = false
    private var reconnectAttempt = 0
    private var connectionBeganAt: Date?
    private var interruptedWrite = false
    private let recipeKey = "camera.recipes.v1"

    var isConnected: Bool { cameraName != nil && client != nil }
    var albumClient: CameraClient? { isConnected ? client : nil }
    var liveViewClient: CameraClient? { isConnected ? client : nil }

    init() {
        if let data = UserDefaults.standard.data(forKey: recipeKey),
           let saved = try? JSONDecoder().decode([Recipe].self, from: data),
           saved.count == StyleSlot.allCases.count,
           Set(saved.map(\.id)).count == saved.count,
           saved.allSatisfy({ (2500...10000).contains($0.kelvin) && $0.kelvin % 100 == 0 && (-9...9).contains($0.exposureThirds) }) {
            recipes = StyleSlot.allCases.compactMap { id in saved.first { $0.id == id } }
        } else {
            recipes = Recipe.defaults
        }
        let defaults = UserDefaults.standard
        let address = defaults.string(forKey: "camera.lastSuccessfulAddress")
            ?? defaults.string(forKey: "camera.lastAddress") ?? ""
        autoReconnectEnabled = defaults.object(forKey: "camera.autoReconnectEnabled") as? Bool ?? !address.isEmpty
        if let saved = DeviceProfiles.shared.connection(for: address) { lastConnection = saved }
        else if !address.isEmpty, !defaults.bool(forKey: "camera.requiresAccount") {
            lastConnection = CameraConnection(address: address, username: "", password: "")
        }
    }

    func save(_ recipe: Recipe) {
        guard !isBusy, let index = recipes.firstIndex(where: { $0.id == recipe.id }) else { return }
        recipes[index] = recipe
        if let data = try? JSONEncoder().encode(recipes) { UserDefaults.standard.set(data, forKey: recipeKey) }
    }

    func resumeConnection() {
        guard !isForeground else { return }
        isForeground = true
        guard autoReconnectEnabled, !isBusy, !isConnected else { return }
        guard let connection = lastConnection else {
            if UserDefaults.standard.bool(forKey: "camera.requiresAccount") {
                notice = "请重新输入相机账号和密码以连接。"
            }
            return
        }
        startConnection(connection, automatic: true)
    }

    func connect(_ connection: CameraConnection) {
        guard !isBusy else { return }
        autoReconnectEnabled = true
        reconnectAttempt = 0
        UserDefaults.standard.set(true, forKey: "camera.autoReconnectEnabled")
        startConnection(connection, automatic: false)
    }

    func retryLiveView() {
        guard isConnected, !isBusy, !capture.isBusy, !transfers.isReceivingPhoto else { return }
        // A paused request queue cannot serve a new frame. Only an explicit retry
        // should open a replacement session after consecutive failures.
        if !autoReconnectEnabled, let lastConnection {
            connect(lastConnection)
        } else {
            liveView.retry()
        }
    }

    func confirmPairing(_ request: CameraPairingRequest) throws {
        guard !isBusy, pairingRequest?.id == request.id, pairingSessionID == sessionID,
              let connection = lastConnection else { return }
        try request.save()
        pairingRequest = nil
        pairingSessionID = nil
        connect(connection)
    }

    func cancelPairing() {
        guard pairingRequest != nil else { return }
        pairingRequest = nil
        pairingSessionID = nil
        notice = "已取消证书配对，可重新连接相机后再次确认。"
        noticeKind = .info
    }

    private func startConnection(_ connection: CameraConnection, automatic: Bool) {
        guard !isBusy else { return }
        disconnect(replacingConnection: true)
        let pendingClose = closingTask
        lastConnection = connection
        let ticket = sessionID
        isBusy = true
        notice = automatic ? "正在自动重连相机…" : "正在连接相机…"
        noticeKind = .info
        operation = Task {
            do {
                if let pendingClose { await pendingClose.value }
                try Task.checkCancellation()
                guard ticket == sessionID else { return }
                closingTask = nil
                let camera = try CameraClient(connection: connection, onRequestsPaused: { [weak self] reason in
                    Task { @MainActor [weak self] in
                        guard let self, self.sessionID == ticket else { return }
                        if case .unresponsive = reason { self.disconnect(replacingConnection: true) }
                        self.pauseAutomaticRequests(reason: reason.localizedDescription)
                    }
                })
                client = camera
                let connected = try await camera.connect()
                try Task.checkCancellation()
                guard ticket == sessionID else { return }
                let remembered = DeviceProfiles.shared.devices.first { $0.address == connection.address.trimmingCharacters(in: .whitespacesAndNewlines) }
                if let remembered, remembered.id != connected.identifier {
                    throw CameraError.message("该地址的相机身份已变化，连接已停止。请核对机身后，在设备设置中解除旧配对，再连接新设备。")
                }
                try await camera.finishPreviousSession(for: connected.identifier)
                try Task.checkCancellation()
                guard ticket == sessionID else { return }
                let available = await camera.capabilities()
                try Task.checkCancellation()
                guard ticket == sessionID else { return }
                capabilities = available
                albumSessionID = UUID()
                cameraName = connected.name
                firmware = connected.firmware
                deviceID = connected.identifier
                capture.attach(camera)
                DeviceProfiles.shared.remember(connection: connection, name: connected.name, firmware: connected.firmware, identifier: connected.identifier)
                CameraAdapterObservations.shared.save(.init(id: "ccapi:" + connected.identifier, name: connected.name, model: connected.name, firmware: connected.firmware,
                    connection: "局域网 CCAPI", date: Date(), result: "已读取设备目录与机型", detail: "当前模式的能力来自设备返回；目录开放不等同于每项操作已实测。",
                    features: capabilities.map { $0.id + " · " + [$0.canRead ? "读取" : nil, $0.canWrite ? "写入" : nil, $0.canExecute ? "执行" : nil].compactMap { $0 }.joined(separator: " / ") }))
                transfers.attach(client: camera, deviceID: connected.identifier)
                connectionBeganAt = Date()
                let defaults = UserDefaults.standard
                defaults.set(connection.address.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "camera.lastSuccessfulAddress")
                defaults.set(!connection.username.isEmpty, forKey: "camera.requiresAccount")
                notice = "已连接，可按需读取相机设置。"
                if interruptedWrite { notice += " 上次设置操作已中断，请核对后重新应用。" }
                noticeKind = interruptedWrite ? .info : .success
                interruptedWrite = false
            } catch {
                guard ticket == sessionID else { return }
                if let camera = client { await camera.close() }
                guard ticket == sessionID else { return }
                client = nil
                clearTelemetry()
                cameraName = nil
                firmware = nil
                snapshot = nil
                if let failure = error as? CameraTrustError, case .pairing(let request) = failure {
                    pairingRequest = request
                    pairingSessionID = ticket
                }
                notice = error.localizedDescription
                noticeKind = .error
                if let scheduling = error as? CameraRequestSchedulingError {
                    switch scheduling {
                    case .directoryUnavailable, .unresponsive: pauseAutomaticRequests(reason: scheduling.localizedDescription)
                    case .paused: pauseAutomaticRequests()
                    case .deferred: break
                    }
                } else if Self.isConnectionLoss(error) {
                    pauseAutomaticRequests(reason: "\(error.localizedDescription) 已暂停自动重连，请手动连接。")
                }
            }
            guard ticket == sessionID else { return }
            isBusy = false
            operation = nil
        }
    }

    private static func isConnectionLoss(_ error: Error) -> Bool {
        if let error = error as? CameraError, case .connectionLost = error { return true }
        return false
    }

    private func scheduleReconnect() {
        guard isForeground, autoReconnectEnabled, !isConnected, !isBusy,
              lastConnection != nil, reconnectTask == nil else { return }
        guard reconnectAttempt < 3 else { pauseAutomaticRequests(); return }
        let ticket = sessionID
        let delay = [3, 6, 12][reconnectAttempt]
        reconnectAttempt += 1
        notice = "相机暂时离线，\(delay) 秒后自动重连。请保持相机开机并连接同一 Wi-Fi。"
        noticeKind = .info
        reconnectTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) }
            catch { return }
            guard let self, !Task.isCancelled, ticket == self.sessionID else { return }
            self.reconnectTask = nil
            guard self.isForeground, self.autoReconnectEnabled, !self.isBusy,
                  !self.isConnected, let connection = self.lastConnection else { return }
            self.startConnection(connection, automatic: true)
        }
    }

    private func pauseAutomaticRequests(reason: String? = nil) {
        reconnectTask?.cancel(); reconnectTask = nil
        autoReconnectEnabled = false
        UserDefaults.standard.set(false, forKey: "camera.autoReconnectEnabled")
        notice = reason ?? "相机连续请求失败，已暂停自动请求和重连。请检查机身状态后手动重新连接。"
        noticeKind = .error
    }

    func refreshPassive() async {
        guard autoReconnectEnabled, isConnected, !isBusy, !capture.isBusy, capture.recordingMayBeActive,
              let camera = client, isForeground, passiveSessionID != sessionID else { return }
        let ticket = sessionID
        passiveSessionID = ticket
        defer { if passiveSessionID == ticket { passiveSessionID = nil } }
        if await camera.requestsArePaused() {
            if ticket == sessionID { pauseAutomaticRequests() }
            return
        }
        guard await camera.allowsBackgroundRequests(), ticket == sessionID else { return }
        await capture.refreshRecording(reportUnavailable: false)
        guard ticket == sessionID, !isBusy, !capture.isBusy else { return }
        if capture.recordingMayBeActive { await transfers.pauseForCamera() }
        else { transfers.resumeAfterCamera() }
    }

    private func acceptTelemetry(_ information: CameraTelemetrySnapshot) {
        for (resource, requestedAt) in information.requestedAt {
            guard requestedAt >= (telemetryRequests[resource] ?? .distantPast) else { continue }
            telemetryRequests[resource] = requestedAt
            telemetry[resource] = information.values[resource]
            telemetryErrors[resource] = information.errors[resource]
        }
    }

    private func clearTelemetry() {
        lensTask?.cancel(); lensTask = nil; isReadingLens = false
        lastSyncedAt = nil
        telemetry = [:]; telemetryErrors = [:]; telemetryRequests = [:]
    }

    func refreshLens() {
        guard isConnected, !isBusy, !capture.isBusy, !isReadingLens, let camera = client else { return }
        let resource = "devicestatus/lens", ticket = sessionID
        guard capabilities.contains(where: { $0.id == resource && $0.canRead }) else { return }
        let requestedAt = Date()
        isReadingLens = true
        lensTask = Task {
            defer { if ticket == sessionID { isReadingLens = false; lensTask = nil } }
            do {
                let value = try await camera.readLensInformation()
                try Task.checkCancellation()
                guard ticket == sessionID else { return }
                acceptTelemetry(.init(values: [resource: value], requestedAt: [resource: requestedAt]))
            } catch {
                guard ticket == sessionID, !Task.isCancelled else { return }
                acceptTelemetry(.init(errors: [resource: error.localizedDescription], requestedAt: [resource: requestedAt]))
            }
        }
    }

    func refresh() { perform(recipe: nil) }
    func refresh(parameters: Set<CameraParameter>) {
        perform(recipe: nil, requested: parameters)
    }
    func apply(_ recipe: Recipe) {
        let saved = CameraRecipeLibrary.shared.recipes.first { $0.slot == recipe.id && $0.kelvin == recipe.kelvin && $0.exposureThirds == recipe.exposureThirds }
            ?? SavedCameraRecipe.make(recipe)
        if !CameraRecipeLibrary.shared.recipes.contains(where: { $0.id == saved.id }) { CameraRecipeLibrary.shared.save(saved) }
        applySaved(saved, slotConfirmed: false)
    }

    func applyComparison(_ comparison: ComparisonRecipe) {
        applyFields(title: comparison.title, versionID: nil, slotConfirmed: true,
                    parameters: [.style, .whiteBalance, .temperature, .exposure]) { snapshot, _ in
            guard let exposure = snapshot.exposure.exposureValue(thirds: 0) else { throw CameraError.message("当前模式不支持所需曝光补偿，尚未写入。") }
            return [.style: .string(comparison.style), .whiteBalance: .string("colortemp"),
                    .temperature: snapshot.temperature.value.text == nil ? .number(Double(comparison.kelvin)) : .string(String(comparison.kelvin)), .exposure: exposure]
        }
    }

    func set(_ parameter: CameraParameter, value: JSONValue) {
        perform(recipe: nil, parameter: (parameter, value))
    }

    private func perform(recipe: Recipe?, comparison: ComparisonRecipe? = nil,
                         parameter: (kind: CameraParameter, value: JSONValue)? = nil,
                         requested: Set<CameraParameter>? = nil) {
        guard !isBusy, !capture.isBusy, !capture.recordingMayBeActive, let camera = client, isConnected else { return }
        let ticket = sessionID
        isBusy = true
        applying = recipe?.id
        isApplyingComparison = comparison != nil
        isUpdatingParameter = parameter != nil
        let title = recipe?.id.title ?? comparison?.title
        notice = parameter.map { "正在设置\($0.kind.title)，完成后将读取相机确认…" }
            ?? title.map { "正在应用\($0)，完成后将读取相机确认…" } ?? "正在读取相机当前值…"
        noticeKind = .info
        operation = Task {
            do {
                await transfers.pauseForCamera()
                try Task.checkCancellation()
                guard ticket == sessionID else { return }
                let actual: CameraSnapshot
                if let recipe { actual = try await camera.apply(recipe) }
                else if let comparison { actual = try await camera.apply(comparison) }
                else if let parameter { actual = try await camera.set(parameter.kind, value: parameter.value) }
                else { actual = try await camera.readSnapshot(parameters: requested ?? Set(CameraParameter.allCases)) }
                try Task.checkCancellation()
                guard ticket == sessionID else { return }
                snapshot = actual.parameters.isEmpty ? nil : actual
                let reading = recipe == nil && comparison == nil && parameter == nil
                let received = requested.map { $0.intersection(actual.parameters.keys) } ?? Set(actual.parameters.keys)
                if !received.isEmpty { lastSyncedAt = Date() }
                if reading, requested == nil {
                    CameraRecipeLibrary.shared.reconcile(deviceID: deviceID, snapshot: actual)
                    let information = try await camera.readTelemetry()
                    try Task.checkCancellation()
                    guard ticket == sessionID else { return }
                    acceptTelemetry(information)
                }
                if reading, received.isEmpty {
                    notice = "本次未读取到可用参数，可继续取景。"
                    noticeKind = .info
                } else {
                    notice = parameter.map { "\($0.kind.title)已更新并读回确认。" }
                        ?? title.map { "\($0)已应用，风格、色温和曝光补偿均已读回确认。" } ?? "已读取 \(received.count) 项可用参数。"
                    noticeKind = .success
                }
            } catch {
                let known = await camera.knownSettings()
                guard ticket == sessionID, !Task.isCancelled else { return }
                snapshot = known
                notice = error.localizedDescription
                if parameter != nil || title != nil { notice += " 请同步设置核对实际值。" }
                noticeKind = .error
            }
            guard ticket == sessionID else { return }
            isBusy = false
            applying = nil
            isApplyingComparison = false
            isUpdatingParameter = false
            operation = nil
            transfers.resumeAfterCamera()
        }
    }

    func applySaved(_ recipe: SavedCameraRecipe, slotConfirmed: Bool, omitting: Set<String> = []) {
        let compatibility = recipe.compatibilityErrors(model: cameraName, firmware: firmware)
        guard compatibility.isEmpty else { notice = compatibility.joined(separator: "\n"); noticeKind = .error; return }
        guard !isBusy, !capture.isBusy, !capture.recordingMayBeActive, isConnected else { return }
        guard CameraRecipeLibrary.shared.retainVersion(recipe) else {
            notice = CameraRecipeLibrary.shared.error ?? "配方版本未能保存，尚未发送任何设置。"; noticeKind = .error; return
        }
        applyFields(title: recipe.name, versionID: recipe.versionID, slotConfirmed: recipe.slot == nil || slotConfirmed,
                    parameters: Set(recipe.configuredParameterKeys.compactMap(CameraParameter.init(rawValue:)))) { actual, differences in
            let application = recipe.plan(for: actual, omitting: omitting)
            differences = application.omissions
            guard application.canApply else {
                throw CameraError.message((application.errors + [differences["手动设置"]].compactMap { $0 }).joined(separator: "\n"))
            }
            return application.commands
        }
    }

    func restore(_ record: RecipeApplicationRecord) {
        guard record.deviceID == deviceID else { notice = "请连接应用记录对应的设备后恢复。"; noticeKind = .error; return }
        applyFields(title: "恢复：" + record.title, versionID: nil, slotConfirmed: false,
                    parameters: Set(record.before.keys)) { _, _ in
            var fields = record.before
            if fields[.whiteBalance]?.text != "colortemp" { fields.removeValue(forKey: .temperature) }
            return fields
        }
    }

    private func applyFields(title: String, versionID: String?, slotConfirmed: Bool,
                             parameters: Set<CameraParameter>,
                             fields: @escaping (CameraSnapshot, inout [String: String]) throws -> [CameraParameter: JSONValue]) {
        guard !isBusy, !capture.isBusy, !capture.recordingMayBeActive, let camera = client, isConnected else { return }
        let ticket = sessionID
        isBusy = true; isUpdatingParameter = true; noticeKind = .info; notice = "正在检查并应用\(title)…"
        var record: RecipeApplicationRecord?
        operation = Task {
            var shouldReconnect = false
            var writeSubmitted = false
            do {
                await transfers.pauseForCamera()
                let before = try await camera.readSnapshot(parameters: parameters)
                try Task.checkCancellation()
                guard ticket == sessionID else { return }
                snapshot = before
                var omissions: [String: String] = [:]
                let desired = try fields(before, &omissions)
                guard !desired.isEmpty else { throw CameraError.message("没有可恢复或可应用的参数，尚未写入。") }
                for (parameter, value) in desired {
                    guard before.setting(for: parameter)?.supports(value) == true else { throw CameraError.message("\(parameter.title)当前不可写，尚未写入任何设置。") }
                }
                let previous = desired.keys.reduce(into: [CameraParameter: JSONValue]()) { $0[$1] = before.setting(for: $1)?.value }
                record = RecipeApplicationRecord(id: UUID(), date: Date(), title: title, versionID: versionID, deviceID: deviceID,
                                                 before: previous, desired: desired, actual: [:], status: "状态待确认", detail: "已保存应用前快照；写入中断时需重新读取。", omittedFields: omissions, slotNeedsVerification: !slotConfirmed)
                if let record, !CameraRecipeLibrary.shared.record(record) {
                    throw CameraError.message("应用前快照未能保存，尚未发送任何设置。" + (CameraRecipeLibrary.shared.error ?? ""))
                }
                writeSubmitted = true
                let actual = try await camera.applyFields(desired, before: before)
                try Task.checkCancellation()
                guard ticket == sessionID else { return }
                snapshot = actual; lastSyncedAt = Date()
                record?.actual = desired
                record?.status = omissions.isEmpty ? (slotConfirmed ? "完整应用" : "参数已应用，槽位内容待核对")
                    : (slotConfirmed ? "调整版已应用" : "调整版已应用，槽位内容待核对")
                record?.detail = "全部要求的参数已逐项读回确认。未配置字段保持当前值。" + (desired[.whiteBalanceShift] == nil ? "白平衡偏移未写入。" : "BA / GM 偏移已按声明写入并读回。") + (slotConfirmed ? "槽位前置条件由用户在本次设备上核对或无需槽位。" : "槽位内容尚无核对证据。")
                let manual = omissions.removeValue(forKey: "手动设置")
                if manual != nil {
                    record?.status = "自动参数已应用，待手动设置" + (slotConfirmed ? "" : "，槽位待核对")
                    record?.detail = "自动参数已读回确认。手动项目未写入，也不参与自动恢复。"
                }
                if !omissions.isEmpty { record?.detail += "\n用户接受的差异：" + omissions.keys.sorted().map { $0 + "：" + (omissions[$0] ?? "") }.joined(separator: "；") }
                notice = record?.status ?? "参数已应用"; noticeKind = .success
                if let manual { notice += "\n" + manual }
                if let versionID, let recipe = (CameraRecipeLibrary.shared.recipes + CameraRecipeLibrary.shared.versions + CameraRecipeLibrary.shared.favorites).first(where: { $0.versionID == versionID }) { CameraRecipeLibrary.shared.used(recipe) }
            } catch {
                let known = await camera.knownSettings()
                record?.status = writeSubmitted ? "部分应用或待确认" : "尚未应用"
                record?.detail = error.localizedDescription
                if ticket == sessionID {
                    snapshot = known
                    for key in record?.desired.keys.map({ $0 }) ?? [] {
                        record?.actual[key] = known?.setting(for: key)?.value
                    }
                    notice = error.localizedDescription; noticeKind = .error
                    if Self.isConnectionLoss(error) {
                        await camera.close()
                        guard ticket == sessionID else { return }
                        client = nil; clearTelemetry(); cameraName = nil; firmware = nil; snapshot = nil
                        capture.detach(); transfers.detach(keepEnabled: true); albumSessionID = UUID()
                        interruptedWrite = true; shouldReconnect = true
                    }
                }
            }
            if let record, !CameraRecipeLibrary.shared.record(record), ticket == sessionID {
                notice += " 应用记录未保存：" + (CameraRecipeLibrary.shared.error ?? "请检查存储空间。")
                noticeKind = .info
            }
            guard ticket == sessionID else { return }
            isBusy = false; isUpdatingParameter = false; applying = nil; operation = nil; transfers.resumeAfterCamera()
            if shouldReconnect { scheduleReconnect() }
        }
    }

    func disconnect(background: Bool = false, replacingConnection: Bool = false) {
        liveView.stopImmediately()
        pairingRequest = nil
        pairingSessionID = nil
        let hadConnection = client != nil
        let wasWriting = applying != nil || isApplyingComparison || isUpdatingParameter
        if let began = connectionBeganAt, Date().timeIntervalSince(began) >= 60 { reconnectAttempt = 0 }
        connectionBeganAt = nil
        if background {
            isForeground = false
        } else if !replacingConnection {
            autoReconnectEnabled = false
            UserDefaults.standard.set(false, forKey: "camera.autoReconnectEnabled")
        }
        if wasWriting { interruptedWrite = true }
        reconnectTask?.cancel()
        reconnectTask = nil
        sessionID = UUID()
        albumSessionID = UUID()
        operation?.cancel()
        operation = nil
        transfers.detach(keepEnabled: background || replacingConnection)
        if let camera = client {
            let previousClose = closingTask
            closingTask = Task {
                if let previousClose { await previousClose.value }
                await camera.close()
            }
        }
        capture.detach()
        clearTelemetry()
        client = nil
        cameraName = nil
        firmware = nil
        snapshot = nil
        isBusy = false
        applying = nil
        isApplyingComparison = false
        isUpdatingParameter = false
        noticeKind = .info
        if wasWriting {
            notice = "操作已中断，已发出的设置可能已生效。重新连接后请查看相机当前值。"
        } else if background && hadConnection {
            notice = "App 已进入后台，返回后将自动连接相机。"
        } else {
            notice = "连接相机后，点选一套配方。"
        }
    }
}
