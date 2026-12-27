import Foundation
import Network

// PTP/IP framing (CIPA DC-005 / ISO 15740), cross-referenced with
// gphoto/libgphoto2's public ptpip.c. Pairing always uses the camera's own prompt.
@MainActor
private final class CanonPTPSocket {
    let connection: NWConnection
    private var pending: [UUID: (Error) -> Void] = [:]
    private var closed: Error?
    var onFailure: ((Error) -> Void)?

    init(endpoint: NWEndpoint) {
        let parameters = NWParameters.tcp
        parameters.prohibitedInterfaceTypes = [.cellular]
        connection = NWConnection(to: endpoint, using: parameters)
    }
    func close(_ error: Error = CancellationError()) {
        guard closed == nil else { return }
        closed = error; connection.stateUpdateHandler = nil; connection.cancel()
        let values = Array(pending.values); pending.removeAll()
        values.forEach { $0(error) }
    }
    private func request<Value>(timeout: Double?, start: (@escaping (Result<Value, Error>) -> Void) -> Void) async throws -> Value {
        if let closed { throw closed }
        let id = UUID()
        return try await withCheckedThrowingContinuation { continuation in
            var timer: Task<Void, Never>?
            pending[id] = { error in timer?.cancel(); continuation.resume(throwing: error) }
            if let timeout {
                timer = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(timeout)) } catch { return }
                    guard let self, self.pending[id] != nil else { return }
                    self.close(CameraError.message("无线相机响应超时，请核对机身配对提示后重新连接。"))
                }
            }
            start { [weak self] result in
                guard let self, self.pending.removeValue(forKey: id) != nil else { return }
                timer?.cancel(); continuation.resume(with: result)
            }
        }
    }
    func open() async throws {
        try await request(timeout: 8) { finish in
            connection.stateUpdateHandler = { [weak self] state in
                Task { @MainActor in
                    guard let self else { return }
                    switch state {
                    case .ready: finish(.success(()))
                    case .failed(let error):
                        self.close(error); self.onFailure?(error)
                    case .cancelled: self.close()
                    default: break
                    }
                }
            }
            connection.start(queue: .main)
        }
    }
    func write(_ data: Data) async throws {
        let _: Void = try await request(timeout: 8) { finish in
            connection.send(content: data, completion: .contentProcessed { error in
                Task { @MainActor in
                    if let error { finish(.failure(error)) } else { finish(.success(())) }
                }
            })
        }
    }
    private func read(_ count: Int, timeout: Double?) async throws -> Data {
        guard count >= 0, count <= 16_777_216 else { throw CameraError.message("无线 PTP 数据长度无效。") }
        var result = Data()
        while result.count < count {
            let part: Data = try await request(timeout: timeout) { finish in
                connection.receive(minimumIncompleteLength: 1, maximumLength: min(65_536, count - result.count)) { data, _, complete, error in
                    Task { @MainActor in
                        if let error { finish(.failure(error)) }
                        else if let data, !data.isEmpty { finish(.success(data)) }
                        else { finish(.failure(CameraError.message(complete ? "相机关闭了无线连接。" : "无线连接未返回数据。"))) }
                    }
                }
            }
            result.append(part)
        }
        return result
    }
    func packet(timeout: Double? = 12) async throws -> (UInt32, Data) {
        var header = CanonUSBReader(data: try await read(8, timeout: timeout))
        let length = Int(try header.integer(UInt32.self)), kind = try header.integer(UInt32.self)
        guard (8...16_777_216).contains(length) else { throw CameraError.message("无线 PTP 数据包大小无效。") }
        return (kind, try await read(length - 8, timeout: timeout))
    }
    func send(_ kind: UInt32, body: Data = Data()) async throws {
        try await write(CanonUSBReader.word(UInt32(body.count + 8)) + CanonUSBReader.word(kind) + body)
    }
}

@MainActor
final class CanonWiFiPTPLink: CanonPTPTransport {
    private(set) var isValid = true
    var didFail: ((Error) -> Void)?
    private let commands: CanonPTPSocket
    private let events: CanonPTPSocket
    private var eventTask: Task<Void, Never>?
    private var transaction: UInt32 = 0
    private var owner: UUID?
    private var waiters: [(UUID, CheckedContinuation<Void, Error>)] = []
    private var failures = 0
    private var retryAfter = ContinuousClock.now
    private var sessionOpen = false

    init(endpoint: NWEndpoint) {
        commands = CanonPTPSocket(endpoint: endpoint); events = CanonPTPSocket(endpoint: endpoint)
    }
    func open() async throws {
        try await withTaskCancellationHandler {
            try await openConnection()
        } onCancel: {
            Task { @MainActor in self.invalidate(CancellationError()) }
        }
    }

    private func openConnection() async throws {
        do {
            try await commands.open()
            let defaults = UserDefaults.standard
            let identity = UUID(uuidString: defaults.string(forKey: "canon.ptpip.clientGUID") ?? "") ?? UUID()
            defaults.set(identity.uuidString, forKey: "canon.ptpip.clientGUID")
            var bytes = identity.uuid
            var body = withUnsafeBytes(of: &bytes) { Data($0) }
            body += "快门布丁 iPhone\0".data(using: .utf16LittleEndian)!
            body += CanonUSBReader.word(0x00010000)
            try await commands.send(1, body: body)
            let (kind, response) = try await commands.packet(timeout: 60)
            guard kind == 2 else {
                throw CameraError.message(kind == 5 ? "机身未接受配对。请在相机选择「连接至 EOS Utility」并添加设备，再在机身确认「快门布丁 iPhone」。" : "未收到有效的机身配对确认。")
            }
            var ack = CanonUSBReader(data: response)
            let number = try ack.integer(UInt32.self)
            _ = try ack.bytes(16)
            guard ack.remaining >= 6 else { throw CameraError.message("相机配对响应不完整。") }
            try Task.checkCancellation()
            try await events.open(); try await events.send(3, body: CanonUSBReader.word(number))
            let (eventKind, eventBody) = try await events.packet(timeout: 8)
            guard eventKind == 4, eventBody.isEmpty else { throw CameraError.message("机身事件通道未建立。") }
            eventTask = Task { [weak self] in
                guard let self else { return }
                do {
                    while !Task.isCancelled, self.isValid {
                        let (kind, body) = try await self.events.packet(timeout: nil)
                        if kind == 13 { try await self.events.send(14) }
                        else if kind != 8 && kind != 14 { throw CameraError.message("机身返回了无法识别的事件数据。") }
                        else if body.count > 65_536 { throw CameraError.message("机身事件数据过大。") }
                    }
                } catch { if !Task.isCancelled, self.isValid { self.fail(error) } }
            }
            _ = try await send(0x1002, parameters: [1])
            sessionOpen = true
        } catch { invalidate(error); throw error }
    }

    func invalidate(_ error: Error) {
        guard isValid else { return }
        isValid = false; eventTask?.cancel(); eventTask = nil
        commands.close(error); events.close(error)
        let pending = waiters; waiters.removeAll(); owner = nil
        pending.forEach { $0.1.resume(throwing: error) }
    }
    private func fail(_ error: Error) { guard isValid else { return }; invalidate(error); didFail?(error) }
    func close() async {
        if isValid, sessionOpen { _ = try? await send(0x1003, timeout: 3) }
        invalidate(CancellationError())
    }
    private func acquire(_ id: UUID) async throws {
        try Task.checkCancellation()
        guard isValid else { throw CameraError.message("无线会话已关闭，请重新连接。") }
        if owner == nil { owner = id; return }
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                waiters.append((id, continuation))
            }
        } onCancel: {
            Task { @MainActor in
                if let index = self.waiters.firstIndex(where: { $0.0 == id }) { self.waiters.remove(at: index).1.resume(throwing: CancellationError()) }
            }
        }
    }
    private func release(_ id: UUID) {
        guard owner == id else { return }
        if waiters.isEmpty { owner = nil }
        else { let next = waiters.removeFirst(); owner = next.0; next.1.resume() }
    }
    func transact(_ opcode: UInt16, parameters: [UInt32], payload: Data?, timeout: Double) async throws -> Data {
        let id = UUID(); try await acquire(id)
        defer { release(id) }
        do {
            try Task.checkCancellation()
            guard isValid, parameters.count <= 5 else { throw CameraError.message("无线会话已关闭或参数无效。") }
            let wait = ContinuousClock.now.duration(to: retryAfter)
            if wait > .zero { try await Task.sleep(for: wait) }
            try Task.checkCancellation()
            let deadline = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(timeout)) } catch { return }
                guard let self, self.owner == id else { return }
                self.fail(CameraError.message("无线相机请求超时，已停止会话；拍摄或录像结果请在机身核对。"))
            }
            defer { deadline.cancel() }
            let sequence = opcode == 0x1002 ? 0 : transaction &+ 1
            transaction = sequence
            do {
                var request = CanonUSBReader.word(payload == nil ? 1 : 2)
                request += CanonUSBReader.short(opcode); request += CanonUSBReader.word(sequence)
                parameters.forEach { request += CanonUSBReader.word($0) }
                try await commands.send(6, body: request)
                if let payload {
                    var length = UInt64(payload.count).littleEndian
                    let total = withUnsafeBytes(of: &length) { Data($0) }
                    try await commands.send(9, body: CanonUSBReader.word(sequence) + total)
                    try await commands.send(12, body: CanonUSBReader.word(sequence) + payload)
                }
                var data = Data(), expected: UInt64?, ended = false
                while isValid {
                    let (kind, packet) = try await commands.packet()
                    if kind == 13 { try await commands.send(14); continue }
                    var reader = CanonUSBReader(data: packet)
                    if kind == 7 {
                        let response = try reader.integer(UInt16.self), received = try reader.integer(UInt32.self)
                        guard received == sequence else { throw CameraError.message("无线 PTP 响应事务不匹配。") }
                        if response != 0x2001 {
                            let error = CanonUSBPTPError(operation: opcode, response: response)
                            if error.isBusy {
                                failures += 1; retryAfter = ContinuousClock.now.advanced(by: .seconds([1, 2, 4, 8][min(failures - 1, 3)]))
                                if failures >= 4 { throw CameraError.message("机身连续忙碌，已停止无线请求，请检查机身后手动重连。") }
                            }
                            throw error
                        }
                        guard expected == nil || (ended && UInt64(data.count) == expected) else { throw CameraError.message("无线相机返回的数据不完整。") }
                        if opcode != CanonUSBCode.events && opcode != CanonUSBCode.keepAwake {
                            failures = 0; retryAfter = ContinuousClock.now
                        }
                        return data
                    }
                    guard [UInt32(9), 10, 12].contains(kind), try reader.integer(UInt32.self) == sequence else {
                        throw CameraError.message("无线 PTP 数据包类型或事务无效。")
                    }
                    if kind == 9 {
                        guard expected == nil else { throw CameraError.message("无线数据传输重复开始。") }
                        let total = try reader.integer(UInt64.self)
                        guard total <= 16_777_216 else { throw CameraError.message("无线数据超过当前取景与参数通道的大小限制。") }
                        expected = total
                    } else {
                        guard let expected, !ended, data.count + reader.remaining <= Int(expected) else { throw CameraError.message("无线数据传输长度无效。") }
                        data += try reader.bytes(reader.remaining); ended = kind == 12
                    }
                }
                throw CancellationError()
            } catch {
                if !(error is CanonUSBPTPError), isValid { fail(error) }
                throw error
            }
        }
    }
}
