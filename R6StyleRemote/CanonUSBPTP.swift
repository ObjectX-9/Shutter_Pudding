import Foundation
import ImageCaptureCore

@MainActor
protocol CanonPTPTransport: AnyObject {
    var isValid: Bool { get }
    var didFail: ((Error) -> Void)? { get set }
    func transact(_ opcode: UInt16, parameters: [UInt32], payload: Data?, timeout: Double) async throws -> Data
    func invalidate(_ error: Error)
}

extension CanonPTPTransport {
    func send(_ opcode: UInt16, parameters: [UInt32] = [], payload: Data? = nil, timeout: Double = 12) async throws -> Data {
        try await transact(opcode, parameters: parameters, payload: payload, timeout: timeout)
    }
    func invalidate() { invalidate(CameraError.message("相机会话已关闭。")) }
}

// Protocol identifiers cross-referenced with gphoto/libgphoto2 camlibs/ptp2/ptp.h.
// The transport and parsers below use Apple's public ImageCaptureCore API.
enum CanonUSBCode {
    static let deviceInfo: UInt16 = 0x1001
    static let remoteMode: UInt16 = 0x9114
    static let eventMode: UInt16 = 0x9115
    static let events: UInt16 = 0x9116
    static let setProperty: UInt16 = 0x9110
    static let keepAwake: UInt16 = 0x911D
    static let press: UInt16 = 0x9128
    static let release: UInt16 = 0x9129
    static let viewfinder: UInt16 = 0x9153
    static let autofocus: UInt16 = 0x9154
    static let cancelAF: UInt16 = 0x9160
    static let driveLens: UInt16 = 0x9155
    static let output: UInt32 = 0xD1B0
    static let evfMode: UInt32 = 0xD1B1
    static let recording: UInt32 = 0xD1B8
    static let driveMode: UInt32 = 0xD106
    static let destination: UInt32 = 0xD11C
}

struct CanonUSBPTPError: LocalizedError {
    let operation: UInt16
    let response: UInt16
    var isBusy: Bool { response == 0x2019 || response == 0xA102 }
    var errorDescription: String? {
        let detail: String
        switch response {
        case 0x2005: detail = "机身未支持此指令"
        case 0x200F: detail = "机身拒绝访问，请检查模式与权限"
        case 0x2019, 0xA102: detail = "机身正忙或画面尚未准备好"
        case 0x201D: detail = "参数不被当前模式接受"
        case 0x201E: detail = "会话未打开"
        case 0x200C: detail = "存储卡空间不足"
        default: detail = "相机返回错误"
        }
        return String(format: "%@（PTP 指令 0x%04X，响应 0x%04X）", detail, operation, response)
    }
}

struct CanonUSBReader {
    let data: Data
    var offset = 0
    var remaining: Int { data.count - offset }
    mutating func integer<T: FixedWidthInteger>(_ type: T.Type = T.self) throws -> T {
        let count = MemoryLayout<T>.size
        guard remaining >= count else { throw CameraError.message("USB 相机返回的数据不完整。") }
        var value: T = 0
        for index in 0..<count { value |= T(truncatingIfNeeded: data[offset + index]) << (index * 8) }
        offset += count
        return value
    }
    mutating func bytes(_ count: Int) throws -> Data {
        guard count >= 0, count <= remaining else { throw CameraError.message("USB 数据长度无效。") }
        defer { offset += count }
        return data.subdata(in: offset..<(offset + count))
    }
    mutating func string() throws -> String {
        let count = Int(try integer(UInt8.self))
        guard count > 0 else { return "" }
        let bytes = try bytes(count * 2)
        guard let text = String(data: bytes, encoding: .utf16LittleEndian) else { throw CameraError.message("USB 相机文字编码无效。") }
        return text.trimmingCharacters(in: CharacterSet(charactersIn: "\0"))
    }
    mutating func codes() throws -> Set<UInt16> {
        let count = Int(try integer(UInt32.self))
        guard count <= 16_384, count <= remaining / 2 else { throw CameraError.message("USB 能力列表长度无效。") }
        var values = Set<UInt16>()
        for _ in 0..<count { values.insert(try integer(UInt16.self)) }
        return values
    }
    static func word(_ value: UInt32) -> Data {
        var little = value.littleEndian
        return withUnsafeBytes(of: &little) { Data($0) }
    }
    static func short(_ value: UInt16) -> Data {
        var little = value.littleEndian
        return withUnsafeBytes(of: &little) { Data($0) }
    }
}

struct CanonUSBDeviceInfo {
    let manufacturer: String
    let model: String
    let firmware: String
    let serial: String
    let operations: Set<UInt16>
    init(_ data: Data) throws {
        var reader = CanonUSBReader(data: data)
        _ = try reader.integer(UInt16.self)
        _ = try reader.integer(UInt32.self)
        _ = try reader.integer(UInt16.self)
        _ = try reader.string()
        _ = try reader.integer(UInt16.self)
        operations = try reader.codes()
        for _ in 0..<4 { _ = try reader.codes() }
        manufacturer = try reader.string()
        model = try reader.string()
        firmware = try reader.string()
        serial = try reader.string()
    }
}

@MainActor
final class CanonUSBPTPLink: CanonPTPTransport {
    private final class Command {
        let id: UUID
        let opcode: UInt16
        let transaction: UInt32
        let packet: Data
        let payload: Data?
        let timeout: Double
        var continuation: CheckedContinuation<Data, Error>?
        var timer: Task<Void, Never>?
        init(id: UUID, opcode: UInt16, transaction: UInt32, packet: Data, payload: Data?, timeout: Double,
             continuation: CheckedContinuation<Data, Error>) {
            self.id = id; self.opcode = opcode; self.transaction = transaction; self.packet = packet
            self.payload = payload; self.timeout = timeout; self.continuation = continuation
        }
        func finish(_ result: Result<Data, Error>) {
            let value = continuation; continuation = nil
            value?.resume(with: result)
        }
    }
    let device: ICCameraDevice
    var didFail: ((Error) -> Void)?
    private var transaction: UInt32 = 0
    private var queue: [Command] = []
    private var current: Command?
    private(set) var isValid = true

    init(device: ICCameraDevice) { self.device = device }

    func transact(_ opcode: UInt16, parameters: [UInt32], payload: Data?, timeout: Double) async throws -> Data {
        try Task.checkCancellation()
        guard isValid, parameters.count <= 5 else { throw CameraError.message("USB 会话已关闭，请重新连接相机。") }
        transaction &+= 1
        if transaction == 0 { transaction = 1 }
        let sequence = transaction, identifier = UUID()
        var packet = CanonUSBReader.word(UInt32(12 + parameters.count * 4))
        packet += CanonUSBReader.short(1)
        packet += CanonUSBReader.short(opcode)
        packet += CanonUSBReader.word(sequence)
        for parameter in parameters { packet += CanonUSBReader.word(parameter) }
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                queue.append(Command(id: identifier, opcode: opcode, transaction: sequence, packet: packet,
                                     payload: payload, timeout: timeout, continuation: continuation))
                advance()
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.cancel(identifier) }
        }
    }

    private func cancel(_ identifier: UUID) {
        if let current, current.id == identifier {
            // ImageCaptureCore has no per-command cancel API. Keep the bus occupied
            // until its callback arrives; never overlap the next transaction.
            current.finish(.failure(CancellationError()))
        } else if let index = queue.firstIndex(where: { $0.id == identifier }) {
            queue.remove(at: index).finish(.failure(CancellationError()))
        }
    }

    func invalidate(_ error: Error = CameraError.message("USB 相机已断开。")) {
        guard isValid else { return }
        isValid = false
        current?.timer?.cancel(); current?.finish(.failure(error)); current = nil
        let pending = queue; queue.removeAll()
        pending.forEach { $0.finish(.failure(error)) }
    }

    private func advance() {
        guard isValid, current == nil, !queue.isEmpty else { return }
        let command = queue.removeFirst(); current = command
        command.timer = Task { [weak self, weak command] in
            guard let command else { return }
            do { try await Task.sleep(for: .seconds(command.timeout)) } catch { return }
            guard let self, self.current === command else { return }
            let failure = CameraError.message(String(format: "USB 指令 0x%04X 超时，会话已停止；已提交的拍摄或录像结果需在机身核对。", command.opcode))
            self.invalidate(failure)
            self.didFail?(failure)
        }
        device.requestSendPTPCommand(command.packet, outData: command.payload) { [weak self, weak command] data, response, error in
            Task { @MainActor in
                guard let self, let command, self.current === command, self.isValid else { return }
                command.timer?.cancel()
                do {
                    if let error { throw error }
                    var reader = CanonUSBReader(data: response)
                    let length = Int(try reader.integer(UInt32.self))
                    let kind = try reader.integer(UInt16.self)
                    let code = try reader.integer(UInt16.self)
                    let transaction = try reader.integer(UInt32.self)
                    guard kind == 3, length >= 12, length <= response.count, transaction == command.transaction else {
                        throw CameraError.message("USB 响应与当前事务不匹配，请重新连接。")
                    }
                    guard code == 0x2001 else { throw CanonUSBPTPError(operation: command.opcode, response: code) }
                    var payload = data
                    if data.count >= 12 {
                        var container = CanonUSBReader(data: data)
                        let size = Int(try container.integer(UInt32.self))
                        let type = try container.integer(UInt16.self)
                        let opcode = try container.integer(UInt16.self)
                        let identifier = try container.integer(UInt32.self)
                        if size == data.count, type == 2, opcode == command.opcode, identifier == command.transaction {
                            payload = data.subdata(in: 12..<data.count)
                        }
                    }
                    command.finish(.success(payload))
                } catch {
                    command.finish(.failure(error))
                    if !(error is CanonUSBPTPError) {
                        self.invalidate(error)
                        self.didFail?(error)
                        return
                    }
                }
                self.current = nil
                self.advance()
            }
        }
    }
}

enum CanonUSBProperty: UInt32, CaseIterable, Identifiable {
    case aperture = 0xD101, shutter = 0xD102, iso = 0xD103, compensation = 0xD104
    case whiteBalance = 0xD109, temperature = 0xD10A, pictureStyle = 0xD110
    case driveMode = 0xD106, destination = 0xD11C
    var id: UInt32 { rawValue }
    var title: String {
        switch self {
        case .aperture: return "光圈"
        case .shutter: return "快门"
        case .iso: return "ISO"
        case .compensation: return "曝光补偿"
        case .whiteBalance: return "白平衡"
        case .temperature: return "色温"
        case .pictureStyle: return "照片风格"
        case .driveMode: return "驱动模式"
        case .destination: return "照片保存目标"
        }
    }
    private func stops(_ code: Int) -> Double {
        let magnitude = abs(code)
        let fraction: Double
        switch magnitude % 8 {
        case 3: fraction = 1 / 3
        case 4: fraction = 0.5
        case 5: fraction = 2 / 3
        default: fraction = Double(magnitude % 8) / 8
        }
        return (Double(magnitude / 8) + fraction) * (code < 0 ? -1 : 1)
    }
    func label(_ value: UInt32) -> String {
        switch self {
        case .temperature: return "\(value) K"
        case .driveMode:
            if value == 0 { return "单拍" }
        case .destination:
            return value == 4 ? "电脑内存（暂不支持拍摄）" : "机身存储卡目标 \(value)"
        case .pictureStyle:
            if let name = [0x81: "标准", 0x82: "人像", 0x83: "风光", 0x84: "中性", 0x85: "可靠设置", 0x86: "单色", 0x87: "自动", 0x88: "精致细节", 0x21: "用户定义 1", 0x22: "用户定义 2", 0x23: "用户定义 3"][Int(value)] { return name }
        case .whiteBalance:
            if let name = [0: "自动", 1: "日光", 2: "阴天", 3: "钨丝灯", 4: "荧光灯", 5: "闪光灯", 6: "自定义", 8: "阴影", 9: "色温", 23: "自动白色优先"][Int(value)] { return name }
        case .aperture:
            if value > 0, value < 128 {
                let calculated = pow(2, (stops(Int(value)) - 1) / 2)
                let standard: [Double] = [1, 1.1, 1.2, 1.4, 1.6, 1.8, 2, 2.2, 2.5, 2.8, 3.2, 3.5, 4, 4.5, 5, 5.6, 6.3, 6.7, 7.1, 8, 9, 9.5, 10, 11, 13, 14, 16, 18, 19, 20, 22, 25, 27, 29, 32, 36, 38, 40, 45, 51, 54, 57, 64, 72, 76, 81, 91]
                let nearest = standard.min { abs(log($0 / calculated)) < abs(log($1 / calculated)) } ?? calculated
                return String(format: "f/%g", nearest)
            }
        case .iso:
            if value == 0 { return "自动" }
            if value >= 0x28, value <= 0xA8 {
                let calculated = 100 * pow(2, stops(Int(value)) - 9)
                let standards = [6, 8, 10, 12, 16, 20, 25, 32, 40, 50, 64, 80, 100, 125, 160, 200, 250, 320, 400, 500, 640, 800, 1000, 1250, 1600, 2000, 2500, 3200, 4000, 5000, 6400, 8000, 10000, 12800, 16000, 20000, 25600, 32000, 40000, 51200, 64000, 80000, 102400]
                if let nearest = standards.min(by: { abs(log(Double($0) / calculated)) < abs(log(Double($1) / calculated)) }) { return "\(nearest)" }
            }
        case .shutter:
            if value == 0 { return "自动" }
            if value == 4 || value == 0x0C { return "B 门" }
            if value >= 0x10, value <= 0xB0 {
                let seconds = pow(2, 7 - stops(Int(value)))
                let durations: [Double] = [1, 1.3, 1.5, 1.6, 2, 2.5, 3, 3.2, 4, 5, 6, 6.3, 8, 10, 13, 15, 20, 25, 30]
                let denominators: [Double] = [1.3, 1.5, 1.6, 2, 2.5, 3, 3.2, 4, 5, 6, 8, 10, 13, 15, 20, 25, 30, 40, 45, 50, 60, 80, 90, 100, 125, 160, 180, 200, 250, 320, 350, 400, 500, 640, 750, 800, 1000, 1250, 1500, 1600, 2000, 2500, 3000, 3200, 4000, 5000, 6000, 6400, 8000, 10000, 12800, 16000, 20000, 25600, 32000, 64000]
                if seconds >= 1 {
                    let nearest = durations.min { abs(log($0 / seconds)) < abs(log($1 / seconds)) } ?? seconds
                    return String(format: "%g 秒", nearest)
                }
                let denominator = 1 / seconds
                let nearest = denominators.min { abs(log($0 / denominator)) < abs(log($1 / denominator)) } ?? denominator
                return String(format: "1/%g 秒", nearest)
            }
        case .compensation:
            let code = Int(Int8(bitPattern: UInt8(truncatingIfNeeded: value)))
            let thirds = stops(code) * 3
            if abs(thirds - thirds.rounded()) < 0.001 { return Recipe.exposureLabel(Int(thirds.rounded())) }
            return String(format: "%+.1f EV", stops(code))
        }
        return String(format: "0x%X", value)
    }
}
