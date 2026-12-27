import SwiftUI
import CryptoKit
import UniformTypeIdentifiers

struct XCDeviceProfile: Identifiable, Codable {
    var id = UUID()
    var name = "XC 相机"
    var address = ""
    var model: String?
    var firmware: String?
    var protocolVersion: String?
    var lastRead: Date?
    var hasCredentials = false
}

struct XCOperationRecord: Identifiable, Codable {
    let id: UUID
    let profileID: UUID
    let model: String
    let firmware: String?
    let deviceFingerprint: String?
    let date: Date
    let title: String
    let before: [String: String]
    let desired: [String: String]
    var actual: [String: String]
    var status: String
    var detail: String
    var isRecordingCommand: Bool
}

@MainActor
final class XCDeviceLibrary: ObservableObject {
    static let shared = XCDeviceLibrary()
    @Published private(set) var profiles: [XCDeviceProfile]
    @Published private(set) var history: [XCOperationRecord]
    @Published private(set) var message: String?
    private struct Storage: Codable { let profiles: [XCDeviceProfile]; let history: [XCOperationRecord] }
    private struct Credentials: Codable { let username: String; let password: String }
    private let file: URL
    init() {
        file = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("xc-devices.json")
        let saved = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Storage.self, from: $0) }
        profiles = saved?.profiles ?? []; history = saved?.history ?? []
    }
    func credentials(_ profile: XCDeviceProfile) -> (String, String)? {
        guard profile.hasCredentials, let data = AppSecureStorage.read("xc:" + profile.id.uuidString), let value = try? JSONDecoder().decode(Credentials.self, from: data) else { return nil }
        return (value.username, value.password)
    }
    func remember(_ profile: XCDeviceProfile, username: String, password: String, remember: Bool) throws {
        var value = profile
        if remember && !username.isEmpty {
            try AppSecureStorage.write(JSONEncoder().encode(Credentials(username: username, password: password)), key: "xc:" + profile.id.uuidString)
            value.hasCredentials = true
        } else { AppSecureStorage.remove("xc:" + profile.id.uuidString); value.hasCredentials = false }
        let previous = profiles
        profiles.removeAll { $0.id == value.id }; profiles.insert(value, at: 0)
        do { try persist() } catch { profiles = previous; throw error }
    }
    @discardableResult func record(_ value: XCOperationRecord) -> Bool {
        let previous = history
        if let index = history.firstIndex(where: { $0.id == value.id }) { history[index] = value } else { history.insert(value, at: 0) }
        do { try persist(); return true } catch { history = previous; message = error.localizedDescription; return false }
    }
    func forget(_ profile: XCDeviceProfile) throws {
        try CameraClient.forgetPairing(address: profile.address, protocolRoot: XCClient.protocolRoot)
        AppSecureStorage.remove("xc:" + profile.id.uuidString)
        let previous = profiles; profiles.removeAll { $0.id == profile.id }
        do { try persist() } catch { profiles = previous; throw error }
    }
    private func persist() throws {
        try JSONEncoder().encode(Storage(profiles: profiles, history: history)).write(to: file, options: .atomic); message = nil
    }
}

struct XCInformation: Sendable {
    let fields: [String: String]
    let date: Date
    var model: String? { fields["c.1.type"] }
    var firmware: String? { fields["s.firmware"] }
    var protocolVersion: String? { fields["s.protocol"] }
    var deviceFingerprint: String? {
        guard let value = fields["s.hardware.address"], !value.isEmpty else { return nil }
        return SHA256.hash(data: Data(((model ?? "") + ":" + value).utf8)).map { String(format: "%02x", $0) }.joined()
    }
    static let declaredModels = ["CR-N100", "CR-N300", "CR-N350", "CR-N400", "CR-N500", "CR-N700", "CR-X300", "EOS C50", "EOS C70", "EOS C80", "EOS C300 Mark III", "EOS C400", "EOS C500 Mark II", "XF605"]
    var knownModel: Bool {
        func normalized(_ value: String) -> String {
            value.lowercased().filter { $0.isLetter || $0.isNumber }.replacingOccurrences(of: "canon", with: "").replacingOccurrences(of: "eos", with: "").replacingOccurrences(of: "mark", with: "mk")
        }
        guard let model else { return false }
        return Self.declaredModels.contains { normalized($0) == normalized(model) }
    }
    func choices(_ key: String) -> [String] { (fields[key + ".list"] ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty && $0 != "?" } }
    var jpegStreams: [String] {
        let descriptions = (fields["v.list"] ?? "").split(separator: ",").map(String.init).filter { $0.hasPrefix("jpg:") }
        return descriptions.compactMap { value -> String? in
            let pieces = value.split(separator: ":", omittingEmptySubsequences: false)
            guard pieces.count >= 2, pieces[1].range(of: "^[0-9]{2,5}x[0-9]{2,5}$", options: .regularExpression) != nil else { return nil }
            return "jpg:" + String(pieces[1])
        }.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
    }
    var recordingLabel: String {
        switch fields["f.rec.status"] {
        case "rec": return "录制中（设备返回）"
        case "idle": return "未录制（设备返回）"
        case .some(let state): return "录制状态：" + state + "（设备返回）"
        case nil: return "录制状态未返回"
        }
    }
    static let parameterNames = [
        "c.1.me.diaphragm": "光圈协议值", "c.1.me.shutter": "快门协议值", "c.1.me.iso": "ISO",
        "c.1.me.gain": "增益协议值", "c.1.ae.brightness": "自动曝光亮度协议值", "c.1.nd.filter": "ND 协议值",
        "c.1.wb": "白平衡模式", "c.1.wb.kelvin": "色温 K", "c.1.focus": "对焦模式"
    ]
}

struct XCProtocolError: LocalizedError {
    let httpStatus: Int
    let livescopeStatus: Int?
    var errorDescription: String? {
        if httpStatus == 401 { return "XC 认证失败或当前账号缺少相应权限，请核对相机用户与访问权限。" }
        if httpStatus == 404 { return "此设备未开放请求的 XC 接口；不能将 CCAPI 地址用于 XC。" }
        if let code = livescopeStatus {
            let messages = [301: "控制权不可用，请在相机确认其他控制端。", 302: "设备中不存在指定相机。", 303: "相机当前不可控制。", 401: "此机型未开放请求的 XC 命令。", 403: "参数不被当前机型或模式接受。", 404: "相机执行超时，结果需要重新读取。", 406: "当前请求缺少机型要求的参数或会话。", 407: "当前会话不允许此操作。", 408: "相机存在冲突操作，请停止其他控制端的相应请求。", 409: "相机正在转移素材，暂不可操作。", 501: "XC 会话已失效，请重新连接。", 503: "相机连接数已满。", 507: "账号缺少相应权限。", 508: "相机暂时拒绝连接。", 509: "相机处于待机状态。", 510: "相机正在进入待机。", 511: "相机正在从待机恢复。"]
            return "XC \(code)：" + (messages[code] ?? "相机拒绝请求，请在机身检查。")
        }
        return "XC HTTP \(httpStatus)：未取得有效相机响应。"
    }
}

private final class XCRequestHandle: @unchecked Sendable {
    private let lock = NSLock()
    private var task: URLSessionTask?
    private var cancelled = false
    func install(_ task: URLSessionTask) { lock.lock(); self.task = task; let cancel = cancelled; lock.unlock(); if cancel { task.cancel() } }
    func cancel() { lock.lock(); cancelled = true; let task = task; lock.unlock(); task?.cancel() }
}

private final class XCSessionDelegate: CameraSessionDelegate, URLSessionDataDelegate, @unchecked Sendable {
    private struct Pending {
        let continuation: CheckedContinuation<(Data, URLResponse), Error>
        let maximumBytes: Int
        var data = Data()
        var response: URLResponse?
        var error: Error?
    }
    private let requestLock = NSLock()
    private var requests: [Int: Pending] = [:]
    func register(_ task: URLSessionDataTask, maximumBytes: Int, continuation: CheckedContinuation<(Data, URLResponse), Error>) {
        requestLock.lock(); requests[task.taskIdentifier] = .init(continuation: continuation, maximumBytes: maximumBytes); requestLock.unlock()
    }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        requestLock.lock()
        guard var pending = requests[dataTask.taskIdentifier] else { requestLock.unlock(); completionHandler(.cancel); return }
        pending.response = response
        let oversized = response.expectedContentLength > Int64(pending.maximumBytes)
        if oversized { pending.error = CameraError.message("XC 响应超过本机处理上限，已停止接收。") }
        requests[dataTask.taskIdentifier] = pending; requestLock.unlock()
        completionHandler(oversized ? .cancel : .allow)
    }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        requestLock.lock()
        guard var pending = requests[dataTask.taskIdentifier] else { requestLock.unlock(); return }
        let oversized = data.count > pending.maximumBytes - pending.data.count
        if oversized { pending.error = CameraError.message("XC 响应超过本机处理上限，已停止接收。") }
        else if pending.error == nil { pending.data.append(data) }
        requests[dataTask.taskIdentifier] = pending; requestLock.unlock()
        if oversized { dataTask.cancel() }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        requestLock.lock(); let pending = requests.removeValue(forKey: task.taskIdentifier); requestLock.unlock()
        guard let pending else { return }
        if let failure = pending.error ?? error { pending.continuation.resume(throwing: failure) }
        else if let response = pending.response { pending.continuation.resume(returning: (pending.data, response)) }
        else { pending.continuation.resume(throwing: URLError(.badServerResponse)) }
    }
}

actor XCClient {
    nonisolated static let protocolRoot = "/-wvhttp-01-/"
    private let root: URL
    private let session: URLSession
    private let delegate: XCSessionDelegate
    private var previewSession: String?
    private var videoParameter: String?
    private var closed = false
    private var occupied = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(connection: CameraConnection) throws {
        let address = connection.address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var parts = URLComponents(string: address.contains("://") ? address : "http://" + address),
              let scheme = parts.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = parts.host?.lowercased(), Self.localHost(host), parts.user == nil, parts.password == nil,
              parts.query == nil, parts.fragment == nil, parts.port.map({ (1...65535).contains($0) }) ?? true,
              ["", "/", Self.protocolRoot, String(Self.protocolRoot.dropLast())].contains(parts.path) else {
            throw CameraError.message("请填写 XC 相机的局域网 HTTP / HTTPS 地址与端口，账号单独填写。")
        }
        parts.path = Self.protocolRoot
        guard let url = parts.url, let origin = CameraOrigin(url, protocolRoot: Self.protocolRoot) else { throw CameraError.message("XC 地址无效。") }
        root = url
        delegate = XCSessionDelegate(origin: origin, username: connection.username, password: connection.password)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.allowsCellularAccess = false; configuration.waitsForConnectivity = false
        configuration.timeoutIntervalForRequest = 6; configuration.timeoutIntervalForResource = 10
        configuration.httpMaximumConnectionsPerHost = 1; configuration.httpShouldUsePipelining = false
        configuration.httpCookieStorage = nil; configuration.urlCredentialStorage = nil; configuration.urlCache = nil
        configuration.httpShouldSetCookies = false
        session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
    }
    private static func localHost(_ host: String) -> Bool {
        if host.hasSuffix(".local") { return true }
        let pieces = host.split(separator: ".", omittingEmptySubsequences: false), numbers = pieces.compactMap { Int($0) }
        return pieces.count == 4 && numbers.count == 4 && numbers.allSatisfy { (0...255).contains($0) } &&
            (numbers[0] == 10 || numbers[0] == 192 && numbers[1] == 168 || numbers[0] == 172 && (16...31).contains(numbers[1]) || numbers[0] == 169 && numbers[1] == 254)
    }
    private func acquire() async { if occupied { await withCheckedContinuation { waiters.append($0) } } else { occupied = true } }
    private func release() { if waiters.isEmpty { occupied = false } else { waiters.removeFirst().resume() } }
    private func check() throws { try Task.checkCancellation(); if closed { throw CameraError.message("XC 连接已关闭。") } }
    private func request(_ resource: String, values: [URLQueryItem] = [], jpeg: Bool = false) async throws -> Data {
        var parts = URLComponents(url: root.appendingPathComponent(resource), resolvingAgainstBaseURL: false)!
        if !values.isEmpty { parts.queryItems = values }
        var request = URLRequest(url: parts.url!, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData)
        request.httpShouldUsePipelining = false; request.httpShouldHandleCookies = false
        request.setValue(jpeg ? "image/jpeg" : "text/plain", forHTTPHeaderField: "Accept")
        let result: (Data, URLResponse)
        do {
            let handle = XCRequestHandle()
            result = try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    let task = session.dataTask(with: request)
                    delegate.register(task, maximumBytes: jpeg ? 8_000_000 : 2_000_000, continuation: continuation)
                    handle.install(task); task.resume()
                }
            } onCancel: { handle.cancel() }
        } catch { if let failure = delegate.trustFailure { throw failure }; throw error }
        let (data, response) = result
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else { throw CameraError.message("XC 返回了无效响应。") }
        let status = http.value(forHTTPHeaderField: "Livescope-Status").flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        guard http.statusCode == 200, status == 0 else { throw XCProtocolError(httpStatus: http.statusCode, livescopeStatus: status) }
        guard data.count <= (jpeg ? 8_000_000 : 2_000_000) else { throw CameraError.message("XC 响应超过当前处理范围。") }
        if jpeg {
            guard http.mimeType?.lowercased() == "image/jpeg", data.starts(with: [255, 216]) else { throw CameraError.message("XC 未返回 JPEG 视频帧。") }
        }
        return data
    }
    private func parse(_ data: Data) throws -> [String: String] {
        guard let text = String(data: data, encoding: .utf8) else { throw CameraError.message("XC 状态文本不是有效 UTF-8。") }
        var fields: [String: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            guard let separator = line.firstIndex(of: "=") else { continue }
            var key = String(line[..<separator]).trimmingCharacters(in: .whitespaces)
            var value = String(line[line.index(after: separator)...]).trimmingCharacters(in: .whitespaces)
            if key.hasSuffix(":") { key.removeLast() } else if value.hasPrefix("=") { value.removeFirst() }
            if !key.isEmpty, key.count < 200, value.count <= 100_000 { fields[key] = value }
        }
        return fields
    }
    private func info() async throws -> XCInformation {
        let data = try await request("info.cgi")
        let fields = try parse(data)
        guard let model = fields["c.1.type"], !model.isEmpty else { throw CameraError.message("XC 未返回相机型号，未启用控制。") }
        return .init(fields: fields, date: Date())
    }
    func information() async throws -> XCInformation { await acquire(); defer { release() }; try check(); return try await info() }
    func write(_ desired: [String: String], expected: [String: String], fingerprint: String?) async throws -> XCInformation {
        await acquire(); defer { release() }; try check()
        let before = try await info()
        guard before.knownModel, !desired.isEmpty else { throw CameraError.message("当前机型没有 XC 参数映射，尚未写入。") }
        guard fingerprint == before.deviceFingerprint, expected.allSatisfy({ before.fields[$0.key] == $0.value }) else { throw CameraError.message("相机或应用前参数已变化，请重新读取并核对；尚未写入。") }
        if desired["f.rec"] == "on", before.fields["f.rec.status"] != "idle" { throw CameraError.message("相机未返回未录制状态，尚未发送开始指令。") }
        for (key, value) in desired {
            let supportedKey = XCInformation.parameterNames[key] != nil || key == "f.rec"
            guard supportedKey, before.choices(key).contains(value) else { throw CameraError.message("\(XCInformation.parameterNames[key] ?? key)未返回当前可选值，尚未写入。") }
        }
        try check()
        let response = try await request("control.cgi", values: desired.keys.sorted().map { .init(name: $0, value: desired[$0]) })
        let result = try parse(response)
        guard !desired.keys.contains(where: { result[$0] == "?" }) else { throw CameraError.message("XC 已接收请求，但当前模式禁用了目标值；请重新读取实际状态。") }
        return try await info()
    }
    func startPreview(parameter: String) async throws {
        await acquire(); defer { release() }; try check()
        let current = try await info()
        guard current.knownModel, current.jpegStreams.contains(parameter) else { throw CameraError.message("未返回适用于此设备的 JPEG 取景配置。") }
        if let identifier = previewSession { _ = try await request("close.cgi", values: [.init(name: "s", value: identifier)]); previewSession = nil }
        try check()
        do {
            let opened = try parse(await request("open.cgi", values: [.init(name: "s.priority", value: "0"), .init(name: "v", value: parameter)]))
            guard let identifier = opened["s"], !identifier.isEmpty else { throw CameraError.message("XC 未返回监看会话，未开始取景。") }
            previewSession = identifier
        } catch let error as XCProtocolError where error.httpStatus == 404 || error.livescopeStatus == 401 {
            previewSession = nil
        }
        videoParameter = parameter
    }
    func frame() async throws -> Data {
        await acquire(); defer { release() }; try check()
        guard let videoParameter else { throw CameraError.message("XC 监看尚未启动。") }
        let query: [URLQueryItem] = previewSession.map { [.init(name: "s", value: $0)] } ?? [.init(name: "v", value: videoParameter)]
        return try await request("image.cgi", values: query, jpeg: true)
    }
    func stopPreview() async throws {
        await acquire(); defer { release() }
        videoParameter = nil
        if let identifier = previewSession { previewSession = nil; _ = try await request("close.cgi", values: [.init(name: "s", value: identifier)]) }
    }
    func close() async {
        closed = true
        await acquire(); defer { release() }
        videoParameter = nil
        if let identifier = previewSession {
            previewSession = nil
            _ = try? await request("close.cgi", values: [.init(name: "s", value: identifier)])
        }
        session.invalidateAndCancel()
    }
}

@MainActor
final class XCCameraStore: ObservableObject {
    let live = CameraLiveViewStore()
    @Published private(set) var information: XCInformation?
    @Published private(set) var profile: XCDeviceProfile?
    @Published private(set) var isConnected = false
    @Published private(set) var isBusy = false
    @Published private(set) var monitoring = false
    @Published private(set) var message = "XC 与 R6 二代 CCAPI 分别连接。请先在相机启用 XC 和相应用户权限。"
    @Published private(set) var pairingRequest: CameraPairingRequest?
    @Published private(set) var recordingUncertain = false
    private var client: XCClient?
    private var generation = UUID()
    private var operation: Task<Void, Never>?
    private var preview: Task<Void, Never>?
    private var sourceID: UUID?
    private var retryConnection: (XCDeviceProfile, String, String, Bool)?

    func connect(_ profile: XCDeviceProfile, username: String, password: String, remember: Bool) {
        guard !isBusy else { return }
        disconnect()
        let ticket = generation
        retryConnection = (profile, username, password, remember)
        isBusy = true; message = "正在读取 XC 型号与固件…"
        operation = Task {
            var candidate: XCClient?
            do {
                let value = try XCClient(connection: .init(address: profile.address, username: username, password: password)); candidate = value
                let info = try await value.information()
                guard generation == ticket, !Task.isCancelled else { await value.close(); return }
                var saved = profile
                saved.model = info.model; saved.firmware = info.firmware; saved.protocolVersion = info.protocolVersion; saved.lastRead = info.date
                try XCDeviceLibrary.shared.remember(saved, username: username, password: password, remember: remember)
                client = value; information = info; self.profile = saved; isConnected = true
                saveObservation(profile: saved, information: info, result: "型号与 XC 状态已读取", detail: "控制参数按当前可选列表启用；JPEG 取景需单独开启并接收画面。")
                recordingUncertain = info.fields["f.rec.status"] != "idle"
                message = info.knownModel ? "已读取设备。当前为 XC 独立映射，尚未经过本项目真机验证；写入仍需当前可选值与读回。" : "型号已读取，但缺少本项目 XC 映射；仅显示状态，未启用写入或监看。"
            } catch {
                if let candidate { await candidate.close() }
                if generation == ticket {
                    if case CameraTrustError.pairing(let request) = error { pairingRequest = request }
                    message = error.localizedDescription
                }
            }
            if generation == ticket { isBusy = false; operation = nil }
        }
    }
    func confirmPairing(_ request: CameraPairingRequest) throws {
        guard pairingRequest?.id == request.id, let retry = retryConnection else { return }
        try request.save(); pairingRequest = nil
        connect(retry.0, username: retry.1, password: retry.2, remember: retry.3)
    }
    func cancelPairing() { pairingRequest = nil; retryConnection = nil; message = "已取消 XC 证书配对。" }
    func refresh() {
        guard !isBusy, let client else { return }
        let ticket = generation; isBusy = true
        operation = Task {
            defer { if ticket == generation { isBusy = false; operation = nil } }
            do {
                let current = try await client.information()
                guard ticket == generation else { return }
                information = current; recordingUncertain = current.fields["f.rec.status"] != "idle"
                message = "已更新设备状态；未重发任何快门或录像操作。"
            } catch { if ticket == generation { message = error.localizedDescription } }
        }
    }
    func set(_ key: String, value: String) { perform([key: value], title: XCInformation.parameterNames[key] ?? key, recording: false) }
    func record(start: Bool) {
        guard !start || information?.fields["f.rec.status"] == "idle" && !recordingUncertain else { message = "录制可能仍在继续，先核对设备状态；不会重复发送开始指令。"; return }
        perform(["f.rec": start ? "on" : "off"], title: start ? "开始录像" : "停止录像", recording: true)
    }
    func restore(_ record: XCOperationRecord) {
        guard !record.isRecordingCommand, !record.before.isEmpty, record.profileID == profile?.id,
              let fingerprint = record.deviceFingerprint, fingerprint == information?.deviceFingerprint else { message = "无法可靠确认原设备或记录不可恢复，未发送写入。"; return }
        perform(record.before, title: "恢复：" + record.title, recording: false)
    }
    private func perform(_ desired: [String: String], title: String, recording: Bool) {
        guard !isBusy, let client, let profile, information?.knownModel == true else { return }
        let ticket = generation; isBusy = true
        operation = Task {
            var receipt: XCOperationRecord?
            var dispatched = false
            defer { if ticket == generation { isBusy = false; operation = nil } }
            do {
                await pausePreview()
                let current = try await client.information()
                guard ticket == generation else { return }
                information = current
                guard current.knownModel else { throw CameraError.message("相机型号已变化，尚未写入。") }
                for (key, value) in desired where !current.choices(key).contains(value) { throw CameraError.message("\(key)未提供目标可选值 \(value)，尚未写入。") }
                if recording && desired["f.rec"] == "on", current.fields["f.rec.status"] != "idle" { throw CameraError.message("相机未确认未录制，尚未发送开始指令。") }
                var previous = desired.keys.reduce(into: [String: String]()) { values, key in if let value = current.fields[key] { values[key] = value } }
                if recording { previous["f.rec.status"] = current.fields["f.rec.status"] }
                receipt = .init(id: UUID(), profileID: profile.id, model: current.model ?? "未返回", firmware: current.firmware, deviceFingerprint: current.deviceFingerprint,
                                date: Date(), title: title, before: previous, desired: desired, actual: [:], status: "待确认", detail: "已保存操作前参数；录像命令不会自动重放。", isRecordingCommand: recording)
                if let receipt, !XCDeviceLibrary.shared.record(receipt) { throw CameraError.message("操作前记录未保存，未发送控制。") }
                try Task.checkCancellation(); dispatched = true
                if recording { recordingUncertain = true }
                let actual = try await client.write(desired, expected: previous, fingerprint: current.deviceFingerprint)
                guard ticket == generation else { return }
                information = actual
                receipt?.actual = desired.keys.reduce(into: [:]) { if let value = actual.fields[$1] { $0[$1] = value } }
                if recording {
                    receipt?.actual["f.rec.status"] = actual.fields["f.rec.status"]
                    let matches = desired["f.rec"] == "on" ? actual.fields["f.rec.status"] == "rec" : actual.fields["f.rec.status"] == "idle"
                    receipt?.status = matches ? "设备状态已确认" : "录制结果待确认"
                    recordingUncertain = !matches || actual.fields["f.rec.status"] != "idle"
                    receipt?.detail = actual.recordingLabel + "；不会因超时自动重发。"
                } else {
                    let matches = desired.allSatisfy { actual.fields[$0.key] == $0.value }
                    receipt?.status = matches ? "参数已读回一致" : "部分应用或待确认"
                    receipt?.detail = "按当前模式提供的可选值提交，未自动更改拍摄模式或 ISO。"
                }
                message = receipt?.status ?? "已读取状态"
            } catch {
                if let actual = try? await client.information(), ticket == generation {
                    information = actual
                    receipt?.actual = desired.keys.reduce(into: [:]) { if let value = actual.fields[$1] { $0[$1] = value } }
                    recordingUncertain = (recording && dispatched) || actual.fields["f.rec.status"] != "idle"
                    if recording { receipt?.actual["f.rec.status"] = actual.fields["f.rec.status"] }
                }
                receipt?.status = dispatched ? "操作结果待确认" : "尚未应用"; receipt?.detail = error.localizedDescription
                if ticket == generation { message = error.localizedDescription + (dispatched ? " 请先刷新或在机身核对；不会自动重发。" : "") }
            }
            if let receipt {
                if !XCDeviceLibrary.shared.record(receipt), ticket == generation { message += " 操作结果未能保存到本机。" }
                if ticket == generation, let information { saveObservation(profile: profile, information: information, result: receipt.status, detail: receipt.title + "：" + receipt.detail) }
            }
        }
    }
    private func saveObservation(profile: XCDeviceProfile, information: XCInformation, result: String, detail: String) {
        let features = XCInformation.parameterNames.keys.sorted().filter { !information.choices($0).isEmpty }.map { (XCInformation.parameterNames[$0] ?? $0) + "（当前返回可选列表）" }
        CameraAdapterObservations.shared.save(.init(id: "xc:" + profile.id.uuidString, name: profile.name, model: information.model, firmware: information.firmware,
            connection: profile.address.lowercased().hasPrefix("https://") ? "XC HTTPS" : "XC HTTP", date: Date(), result: result, detail: detail, features: features))
    }
    func startMonitoring(parameter: String) {
        guard !isBusy, !monitoring, let client else { return }
        let ticket = generation, identifier = live.beginMonitorSource(); sourceID = identifier; monitoring = true
        preview = Task {
            do {
                try await client.startPreview(parameter: parameter)
                var received = false
                while !Task.isCancelled, ticket == generation, sourceID == identifier {
                    let started = Date()
                    let data = try await client.frame()
                    try Task.checkCancellation()
                    try await live.receiveMonitorFrame(data, sourceID: identifier)
                    if !received, ticket == generation, let profile, let information {
                        received = true; saveObservation(profile: profile, information: information, result: "已接收 XC JPEG 取景", detail: "配置 " + parameter + "；画面来自设备，LUT 与辅助仅作用于本机。")
                    }
                    let hot = [.serious, .critical].contains(ProcessInfo.processInfo.thermalState)
                    let fps = hot ? min(5, live.assist.maximumFPS) : max(1, live.assist.maximumFPS)
                    let wait = 1 / Double(fps) - Date().timeIntervalSince(started)
                    if wait > 0 { try await Task.sleep(for: .seconds(wait)) }
                }
            } catch {
                if ticket == generation, sourceID == identifier, !Task.isCancelled {
                    live.endMonitorSource(identifier, failure: error.localizedDescription); message = error.localizedDescription
                }
            }
            let failure = await Task { () -> String? in do { try await client.stopPreview(); return nil } catch { return error.localizedDescription } }.value
            if ticket == generation, sourceID == identifier {
                sourceID = nil; monitoring = false
                live.endMonitorSource(identifier, failure: failure)
                if let failure { message = "监看关闭未获确认：" + failure }
            }
        }
    }
    func stopMonitoring() { preview?.cancel(); if let identifier = sourceID { live.endMonitorSource(identifier) } }
    private func pausePreview() async {
        let task = preview; task?.cancel(); if let task { await task.value }; preview = nil
    }
    func disconnect() {
        generation = UUID(); operation?.cancel(); operation = nil; preview?.cancel(); preview = nil
        if let identifier = sourceID { live.endMonitorSource(identifier) }; sourceID = nil
        if let client { Task { await client.close() } }; client = nil
        isConnected = false; isBusy = false; monitoring = false; pairingRequest = nil; retryConnection = nil
        message = recordingUncertain ? "XC 已断开；相机可能仍在录制，请在机身确认。" : "XC 已断开，监看已停止。"
    }
}

struct XCCameraView: View {
    @ObserveInjection var inject

    @StateObject private var store = XCCameraStore()
    var body: some View {
        XCCameraContent(store: store)
        .enableInjection()
    }
}

private struct XCCameraContent: View {
    @ObserveInjection var inject

    @ObservedObject var store: XCCameraStore
    @ObservedObject private var live: CameraLiveViewStore
    @StateObject private var luts = CameraLUTStore(namespace: "monitor.xc")
    @ObservedObject private var library = XCDeviceLibrary.shared
    @State private var editing = XCDeviceProfile()
    @State private var username = ""
    @State private var password = ""
    @State private var remember = false
    @State private var stream = ""
    @State private var importingAuthority = false
    @State private var message: String?
    @Environment(\.scenePhase) private var scenePhase
    init(store: XCCameraStore) { self.store = store; live = store.live }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("Cinema EOS / XC 独立连接").font(.title2.bold())
                NavigationLink("XC 多机同屏与分组录像") { XCCameraGroupView() }
                Text("使用相机的 XC 局域网地址，按机型与当前返回能力启用。XC 官方列出的兼容机型不代表本项目已经完成真机验证。R6 二代继续通过 CCAPI 连接。")
                    .font(.footnote).foregroundStyle(.secondary)
                rememberedDevices
                connectionControls
                if store.isBusy { ProgressView() }
                Text(store.message).font(.footnote)
                if let information = store.information {
                deviceInformation(information)
                monitorControls(information)
                recordingControls(information)
                    parameterControls(information)
                }
                historySection
                if let message { Text(message).font(.footnote).foregroundStyle(.secondary) }
                if let message = library.message { Text(message).font(.footnote).foregroundStyle(.red) }
            }.padding(18)
        }.navigationTitle("XC 相机")
            .task { await luts.loadIfNeeded(); live.setLUT(luts.configuration) }
            .onChange(of: luts.selection) { _, _ in live.setLUT(luts.configuration) }
            .onDisappear { store.disconnect() }
            .onChange(of: scenePhase) { _, phase in if phase != .active { store.disconnect() } }
            .sheet(item: Binding(get: { store.pairingRequest }, set: { if $0 == nil { store.cancelPairing() } })) { request in
                CameraPairingView(request: request, confirm: { try store.confirmPairing(request) }, cancel: { store.cancelPairing() })
            }
            .fileImporter(isPresented: $importingAuthority, allowedContentTypes: [.data]) { result in
                do {
                    let url = try result.get(); let access = url.startAccessingSecurityScopedResource(); defer { if access { url.stopAccessingSecurityScopedResource() } }
                    guard (try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) < 65_536 else { throw CameraError.message("证书文件过大。") }
                    try CameraClient.importAuthority(Data(contentsOf: url), address: editing.address, protocolRoot: XCClient.protocolRoot)
                    message = "XC 根证书已保存；连接后仍需核对设备证书。"
                } catch { message = error.localizedDescription }
            }
        .enableInjection()
    }
    private var rememberedDevices: some View {
        VStack(alignment: .leading, spacing: 14) {
                DisclosureGroup("已记住的 XC 设备") {
                    ForEach(library.profiles) { profile in
                        HStack {
                            Button(profile.name + " · " + (profile.model ?? "未读取") + " · " + profile.address) {
                                editing = profile; let credentials = library.credentials(profile); username = credentials?.0 ?? ""; password = credentials?.1 ?? ""; remember = profile.hasCredentials
                            }
                            Spacer()
                            Button("解除配对", role: .destructive) {
                                do { if store.profile?.id == profile.id { store.disconnect() }; try library.forget(profile) } catch { message = error.localizedDescription }
                            }.disabled(store.isBusy)
                        }.padding(.vertical, 6)
                    }
                    Button("添加另一台设备") { editing = .init(); username = ""; password = ""; remember = false }
                }
        }
    }
    private var connectionControls: some View {
        VStack(alignment: .leading, spacing: 14) {
                TextField("本机备注名称", text: $editing.name).textFieldStyle(.roundedBorder)
                TextField("http(s)://相机局域网地址:端口", text: $editing.address).textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL).textFieldStyle(.roundedBorder)
                TextField("XC 用户名", text: $username).textInputAutocapitalization(.never).autocorrectionDisabled().textFieldStyle(.roundedBorder)
                SecureField("XC 密码", text: $password).textFieldStyle(.roundedBorder)
                Toggle("在钥匙串记住本设备账号", isOn: $remember)
                HStack {
                    Button("读取并连接 XC") { store.connect(editing, username: username, password: password, remember: remember) }.disabled(store.isBusy || editing.address.isEmpty)
                    Button("断开") { store.disconnect() }.disabled(!store.isConnected && !store.isBusy)
                    Button("刷新状态") { store.refresh() }.disabled(!store.isConnected || store.isBusy)
                }.buttonStyle(.bordered)
                Button("导入此 XC 设备的受信根证书") { importingAuthority = true }.disabled(editing.address.isEmpty || store.isBusy)
        }
    }
    private func deviceInformation(_ information: XCInformation) -> some View {
        VStack(alignment: .leading, spacing: 14) {
                    LabeledContent("控制对应的会话", value: store.profile?.name ?? "未连接")
                    LabeledContent("设备型号", value: information.model ?? "未返回")
                    LabeledContent("固件 / XC 版本", value: (information.firmware ?? "未返回") + " / " + (information.protocolVersion ?? "未返回"))
                    LabeledContent("最近读取", value: information.date.formatted())
                    Text("证据：设备状态读取；连接方式：XC HTTP / HTTPS；本项目控制与延迟仍待真机验证。")
                        .font(.caption).foregroundStyle(.secondary)
        }
    }
    private func monitorControls(_ information: XCInformation) -> some View {
        VStack(alignment: .leading, spacing: 14) {
                    MonitorSourcePreview(live: live, emptyTitle: "选择相机返回的 JPEG 配置后开始监看")
                    Picker("设备提供的 JPEG 配置", selection: $stream) {
                        Text("请选择").tag("")
                        ForEach(information.jpegStreams, id: \.self) { Text($0).tag($0) }
                    }
                    if information.jpegStreams.isEmpty { Text("当前设备未列出可用的 JPEG 取景配置，不能据此承诺视频监看。").font(.caption) }
                    HStack {
                        Button("开始 XC 监看") { store.startMonitoring(parameter: stream) }.disabled(!store.isConnected || store.isBusy || store.monitoring || !information.knownModel || !information.jpegStreams.contains(stream))
                        Button("停止监看") { store.stopMonitoring() }.disabled(!store.monitoring)
                    }.buttonStyle(.bordered)
                    CameraLUTControls(store: luts)
                    MonitorAssistPanel(liveView: live, signalDescription: "XC JPEG 回传亮度")
                    if let previewError = live.previewError { Text(previewError).font(.caption).foregroundStyle(.orange) }
        }
    }
    private func recordingControls(_ information: XCInformation) -> some View {
        VStack(alignment: .leading, spacing: 14) {
                    Text(information.recordingLabel).font(.headline)
                    HStack {
                        Button("开始录像") { store.record(start: true) }.disabled(store.recordingUncertain || !information.choices("f.rec").contains("on"))
                        Button("停止录像") { store.record(start: false) }.disabled(!information.choices("f.rec").contains("off"))
                    }.buttonStyle(.bordered).disabled(store.isBusy || !store.isConnected || !information.knownModel)
                    Text("指令提交后以设备状态确认；超时不自动重复。断开监看不会替你停止相机录像。")
                        .font(.caption).foregroundStyle(.secondary)
        }
    }
    private func parameterControls(_ information: XCInformation) -> some View {
                    DisclosureGroup("独立参数映射与当前可选值") {
                        ForEach(XCInformation.parameterNames.keys.sorted(), id: \.self) { key in
                            VStack(alignment: .leading, spacing: 6) {
                                LabeledContent(XCInformation.parameterNames[key] ?? key, value: information.fields[key] ?? "未返回")
                                let choices = information.choices(key)
                                if choices.isEmpty { Text("未返回安全的当前可选列表，仅显示读取值。").font(.caption).foregroundStyle(.secondary) }
                                else {
                                    Menu("选择并写入当前支持的值") { ForEach(choices, id: \.self) { value in Button(value) { store.set(key, value: value) } } }
                                        .disabled(!store.isConnected || store.isBusy || !information.knownModel)
                                }
                            }.padding(.vertical, 6)
                        }
                        Text("协议数值按设备原样显示，不沿用 CCAPI 的取值和单位；参数不会暗中切换曝光模式或 Auto ISO。取景会在控制操作前暂停，可主动恢复。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
    }
    private var historySection: some View {
        DisclosureGroup("XC 操作与恢复历史") {
            ForEach(library.history.filter { $0.profileID == store.profile?.id }) { record in
                historyRow(record)
            }
        }
    }
    private func historyRow(_ record: XCOperationRecord) -> some View {
        DisclosureGroup("\(record.title) · \(record.status)") {
            Text(record.date.formatted()).font(.caption)
            Text("\(record.model) / \(record.firmware ?? "固件未返回")").font(.caption)
            Text(record.detail).font(.footnote)
            if let state = record.actual["f.rec.status"] { LabeledContent("录制状态读回", value: state) }
            ForEach(record.desired.keys.sorted(), id: \.self) { key in
                Text(historyField(key, record: record)).font(.caption)
            }
            if !record.isRecordingCommand {
                Button("恢复这次操作前的参数") { store.restore(record) }
                    .disabled(!store.isConnected || store.isBusy || record.deviceFingerprint == nil || record.deviceFingerprint != store.information?.deviceFingerprint)
            }
        }
    }
    private func historyField(_ key: String, record: XCOperationRecord) -> String {
        let before = record.before[key] ?? "未返回"
        let desired = record.desired[key] ?? ""
        let actual = record.actual[key] ?? "待确认"
        return "\(key)：\(before) → \(desired)；读回 \(actual)"
    }

}

@MainActor
private final class XCCameraGroupMember: Identifiable {
    let id: UUID
    let profile: XCDeviceProfile
    let store = XCCameraStore()
    let luts: CameraLUTStore
    init(_ profile: XCDeviceProfile) {
        id = profile.id; self.profile = profile; luts = CameraLUTStore(namespace: "monitor.xc." + profile.id.uuidString)
        if profile.hasCredentials, XCDeviceLibrary.shared.credentials(profile) == nil { return }
        let credentials = XCDeviceLibrary.shared.credentials(profile)
        store.connect(profile, username: credentials?.0 ?? "", password: credentials?.1 ?? "", remember: profile.hasCredentials)
    }
}

struct XCCameraGroupView: View {
    @ObserveInjection var inject

    @ObservedObject private var library = XCDeviceLibrary.shared
    @State private var selection: Set<UUID> = []
    @State private var members: [XCCameraGroupMember] = []
    @State private var message: String?
    @Environment(\.scenePhase) private var scenePhase
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("XC 多机独立会话").font(.title2.bold())
                Text("最多四台已保存的 XC 设备，须位于手机同时可达的网络。每机使用自己的状态、JPEG 配置与监看 LUT；取景和录像结果按单台确认。")
                    .font(.footnote).foregroundStyle(.secondary)
                ForEach(library.profiles) { profile in
                    Toggle(profile.name + " · " + (profile.model ?? "型号未读取") + " · " + profile.address, isOn: Binding(get: { selection.contains(profile.id) }, set: { selected in
                        if selected && selection.count < 4 { selection.insert(profile.id) } else { selection.remove(profile.id) }
                    })).disabled(!members.isEmpty)
                }
                if library.profiles.isEmpty { Text("请先在单机 XC 入口完成连接并保存设备。").font(.footnote) }
                Text("未保存账号的机身仅可使用机身已允许的访客访问；需要账号时请先在单机入口连接并保存凭据。")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button("连接所选机身") { members = library.profiles.filter { selection.contains($0.id) }.map(XCCameraGroupMember.init) }.disabled(selection.isEmpty || !members.isEmpty)
                    Button("断开所有会话") { stop() }.disabled(members.isEmpty)
                }.buttonStyle(.bordered)
                if !members.isEmpty {
                    HStack {
                        Button("开始已就绪机身监看") {
                            var count = 0
                            for member in members {
                                if member.store.isConnected, !member.store.isBusy, !member.store.monitoring, let stream = member.store.information?.jpegStreams.first {
                                    member.store.startMonitoring(parameter: stream); count += 1
                                }
                            }
                            message = "已向 \(count) 台机身提交取景请求；未就绪设备保持原状态，最终结果分别显示。"
                        }
                        Button("停止全部监看") { members.forEach { $0.store.stopMonitoring() } }
                    }.buttonStyle(.bordered)
                    HStack {
                        Button("开始已就绪机身录像") { record(start: true) }
                        Button("停止可控制机身录像") { record(start: false) }
                    }.buttonStyle(.bordered)
                    Text("群组指令逐台提交，不承诺同步开始或同时停止。退出监看不自动停止机内录制；结果不明的机身先核对状态。")
                        .font(.caption).foregroundStyle(.secondary)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 300))], spacing: 18) { ForEach(members) { XCCameraGroupTile(member: $0) } }
                }
                if let message { Text(message).font(.footnote) }
            }.padding(18)
        }.navigationTitle("XC 多机监看")
            .onDisappear { stop() }
            .onChange(of: scenePhase) { _, phase in if phase != .active { stop() } }
        .enableInjection()
    }
    private func record(start: Bool) {
        var count = 0
        for member in members {
            let store = member.store
            if store.isConnected, !store.isBusy, store.information?.knownModel == true,
               store.information?.choices("f.rec").contains(start ? "on" : "off") == true,
               !start || !store.recordingUncertain && store.information?.fields["f.rec.status"] == "idle" {
                store.record(start: start); count += 1
            }
        }
        message = "已向 \(count) 台就绪机身提交\(start ? "开始" : "停止")录像请求；每台以设备返回状态为准，失败或不明结果不会自动重发。"
    }
    private func stop() { members.forEach { $0.store.disconnect() }; members = [] }
}

private struct XCCameraGroupTile: View {
    @ObserveInjection var inject

    let member: XCCameraGroupMember
    @ObservedObject private var store: XCCameraStore
    @ObservedObject private var live: CameraLiveViewStore
    @ObservedObject private var luts: CameraLUTStore
    @State private var stream = ""
    @State private var pairing = false
    init(member: XCCameraGroupMember) { self.member = member; store = member.store; live = member.store.live; luts = member.luts }
    var body: some View {
        AppCard {
            VStack(alignment: .leading, spacing: 12) {
                deviceHeader
                MonitorSourcePreview(live: live, emptyTitle: "等待此机身取景")
                connectionStatus
                monitorControls
                recordingControls
                CameraLUTControls(store: luts)
                MonitorAssistPanel(liveView: live, signalDescription: "此机身 XC JPEG 回传亮度")
                if let error = live.previewError { Text(error).font(.caption).foregroundStyle(.orange) }
            }
        }
        .task { await luts.loadIfNeeded(); live.setLUT(luts.configuration) }
        .onChange(of: luts.selection) { _, _ in live.setLUT(luts.configuration) }
        .sheet(isPresented: $pairing) {
            if let request = store.pairingRequest {
                CameraPairingView(request: request, confirm: { try store.confirmPairing(request); pairing = false }, cancel: { store.cancelPairing(); pairing = false })
            }
        }
        .enableInjection()
    }
    private var deviceDescription: String {
        let model: String = store.information?.model ?? member.profile.model ?? "未读取型号"
        let firmware: String = store.information?.firmware ?? "固件未返回"
        return "\(model) / \(firmware)"
    }
    private var deviceHeader: some View {
        VStack(alignment: .leading, spacing: 12) {
                Text(member.profile.name).font(.headline)
                Text(member.profile.address).font(.caption2).foregroundStyle(.secondary)
                Text(deviceDescription).font(.caption)
        }
    }
    private var connectionStatus: some View {
        VStack(alignment: .leading, spacing: 12) {
                Text(store.message).font(.caption).foregroundStyle(.secondary)
                if store.isBusy { ProgressView() }
                if member.profile.hasCredentials && XCDeviceLibrary.shared.credentials(member.profile) == nil { Text("此设备账号暂不可读，请解锁后通过单机入口重新连接。").font(.caption).foregroundStyle(.orange) }
                if store.pairingRequest != nil { Button("核对此机身证书") { pairing = true } }
        }
    }
    private var monitorControls: some View {
        VStack(alignment: .leading, spacing: 12) {
                Picker("JPEG 配置", selection: $stream) {
                    Text("请选择").tag("")
                    ForEach(store.information?.jpegStreams ?? [], id: \.self) { Text($0).tag($0) }
                }
                HStack {
                    Button("开始监看") { store.startMonitoring(parameter: stream) }.disabled(stream.isEmpty || store.monitoring || store.isBusy || !store.isConnected)
                    Button("暂停") { store.stopMonitoring() }.disabled(!store.monitoring)
                    Button("刷新状态") { store.refresh() }.disabled(store.isBusy || !store.isConnected)
                }.buttonStyle(.bordered)
        }
    }
    private var recordingControls: some View {
        VStack(alignment: .leading, spacing: 12) {
                Text(store.information?.recordingLabel ?? "录制状态未读取").font(.caption.weight(.semibold))
                HStack {
                    Button("开始录像") { store.record(start: true) }.disabled(store.recordingUncertain || store.information?.choices("f.rec").contains("on") != true)
                    Button("停止录像") { store.record(start: false) }.disabled(store.information?.choices("f.rec").contains("off") != true)
                }.buttonStyle(.bordered).disabled(store.isBusy || !store.isConnected || store.information?.knownModel != true)
        }
    }

}
