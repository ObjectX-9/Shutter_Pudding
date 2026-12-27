import Foundation
import CoreGraphics
import ImageIO
import Security
import CryptoKit
import OSLog

struct CameraPairingRequest: Identifiable, Sendable {
    let id = UUID()
    let address: String
    let certificate: Data
    let previousFingerprint: String?

    var fingerprint: String { Self.fingerprint(certificate) }

    static func fingerprint(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02X", $0) }.joined(separator: ":")
    }

    func save() throws { try CameraCertificateStore.save(certificate, address: address) }
}

enum CameraTrustError: LocalizedError {
    case pairing(CameraPairingRequest)
    case invalid(String)

    var errorDescription: String? {
        switch self {
        case .pairing: return "相机证书尚未配对或已变化，请确认后重新配对。"
        case .invalid(let message): return message
        }
    }
}

private enum CameraCertificateStore {
    private static func query(_ address: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "com.zhuling.R6StyleRemote.camera-certificates",
         kSecAttrAccount as String: address]
    }

    static func load(address: String) throws -> Data? {
        var request = query(address)
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else {
            throw CameraTrustError.invalid("无法读取已配对的相机证书，请解锁手机后重试。")
        }
        return data
    }

    static func save(_ certificate: Data, address: String) throws {
        let request = query(address)
        var status = SecItemUpdate(request as CFDictionary,
                                   [kSecValueData as String: certificate] as CFDictionary)
        if status == errSecItemNotFound {
            var record = request
            record[kSecValueData as String] = certificate
            record[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            status = SecItemAdd(record as CFDictionary, nil)
        }
        guard status == errSecSuccess else {
            throw CameraTrustError.invalid("相机证书保存失败，请解锁手机后重新配对。")
        }
    }
}

struct CameraConnection: Sendable {
    let address: String
    let username: String
    let password: String
    var rememberCredentials = false
}

struct CameraOrigin: Equatable, Sendable {
    let scheme: String
    let host: String
    let port: Int
    let protocolRoot: String
    var address: String { "\(scheme)://\(host):\(port)" + protocolRoot }

    init?(_ url: URL, protocolRoot: String = "/ccapi") {
        guard let scheme = url.scheme?.lowercased(), let host = url.host?.lowercased() else { return nil }
        self.scheme = scheme
        self.host = host
        self.protocolRoot = protocolRoot
        port = url.port ?? (scheme == "https" ? 443 : 80)
    }
}

// The main screen, multi-camera view, discovery and certificate checks must not
// open competing connections to the same body. Different cameras stay independent.
final class CameraConnectionManager: @unchecked Sendable {
    static let shared = CameraConnectionManager()
    private init() {}
    private let lock = NSLock()
    private var owners: [String: ObjectIdentifier] = [:]
    private var pendingStops: [String: (liveView: Bool, polling: Bool)] = [:]

    fileprivate func rememberStops(for device: String, liveView: Bool, polling: Bool) {
        guard liveView || polling else { return }
        lock.withLock { pendingStops[device] = (liveView, polling) }
    }

    fileprivate func takeStops(for device: String) -> (liveView: Bool, polling: Bool)? {
        lock.withLock { pendingStops.removeValue(forKey: device) }
    }

    func reserve(_ url: URL, for owner: CCAPISessionDelegate) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        return lock.withLock {
            guard owners[host] == nil else { return false }
            owners[host] = ObjectIdentifier(owner)
            return true
        }
    }

    fileprivate func release(_ owner: CCAPISessionDelegate) {
        lock.withLock { owners = owners.filter { $0.value != ObjectIdentifier(owner) } }
    }
}

class CCAPISessionDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var invalidation: CheckedContinuation<Void, Never>?

    func invalidate(_ session: URLSession) async {
        await withCheckedContinuation { continuation in
            lock.withLock { invalidation = continuation }
            session.invalidateAndCancel()
        }
    }

    func urlSession(_ session: URLSession, didBecomeInvalidWithError error: Error?) {
        CameraConnectionManager.shared.release(self)
        let waiter = lock.withLock {
            defer { invalidation = nil }
            return invalidation
        }
        waiter?.resume()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

class CameraSessionDelegate: CCAPISessionDelegate, @unchecked Sendable {
    let origin: CameraOrigin
    let username: String
    let password: String
    private let trustLock = NSLock()
    private var storedTrustFailure: CameraTrustError?
    private let certificateOnly: Bool
    private var verifiedProbe = false
    var certificateVerified: Bool { trustLock.withLock { verifiedProbe } }

    var trustFailure: CameraTrustError? {
        trustLock.lock()
        defer { trustLock.unlock() }
        return storedTrustFailure
    }

    private func recordTrustFailure(_ error: CameraTrustError?) {
        trustLock.lock()
        storedTrustFailure = error
        trustLock.unlock()
    }

    init(origin: CameraOrigin, username: String, password: String, certificateOnly: Bool = false) {
        self.origin = origin
        self.username = username
        self.password = password
        self.certificateOnly = certificateOnly
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let space = challenge.protectionSpace
        if space.authenticationMethod == NSURLAuthenticationMethodServerTrust {
            // Preserve the camera CA and date checks before offering a new leaf for pairing.
            guard origin.scheme == "https",
                  space.host.lowercased() == origin.host, space.port == origin.port,
                  let trust = space.serverTrust,
                  let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
                  let leaf = chain.first,
                  let file = Bundle.main.url(forResource: "CanonCameraRoot", withExtension: "cer"),
                  let bundledData = try? Data(contentsOf: file),
                  let certificate = SecCertificateCreateWithData(nil, (AppSecureStorage.read("authority:" + origin.address) ?? bundledData) as CFData),
                  SecTrustSetPolicies(trust, SecPolicyCreateBasicX509()) == errSecSuccess,
                  SecTrustSetAnchorCertificates(trust, [certificate] as CFArray) == errSecSuccess,
                  SecTrustSetAnchorCertificatesOnly(trust, true) == errSecSuccess,
                  SecTrustEvaluateWithError(trust, nil) else {
                recordTrustFailure(.invalid("相机证书校验失败，请检查相机日期、时间及证书后重试。"))
                completionHandler(.cancelAuthenticationChallenge, nil)
                return
            }
            do {
                let pairedData = try CameraCertificateStore.load(address: origin.address)
                let presented = SecCertificateCopyData(leaf) as Data
                guard pairedData == presented else {
                    recordTrustFailure(.pairing(CameraPairingRequest(address: origin.address,
                        certificate: presented, previousFingerprint: pairedData.map(CameraPairingRequest.fingerprint))))
                    completionHandler(.cancelAuthenticationChallenge, nil)
                    return
                }
            } catch {
                recordTrustFailure(.invalid(error.localizedDescription))
                completionHandler(.cancelAuthenticationChallenge, nil)
                return
            }
            recordTrustFailure(nil)
            if certificateOnly {
                // End the fresh handshake before URLSession sends an HTTP request.
                trustLock.withLock { verifiedProbe = true }
                completionHandler(.cancelAuthenticationChallenge, nil)
                return
            }
            completionHandler(.useCredential, URLCredential(trust: trust))
            return
        }
        guard space.host.lowercased() == origin.host,
              space.port == origin.port,
              space.protocol?.lowercased() == origin.scheme else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }
        let isDigest = space.authenticationMethod == NSURLAuthenticationMethodHTTPDigest
        let isSecureBasic = origin.scheme == "https" && space.authenticationMethod == NSURLAuthenticationMethodHTTPBasic
        guard isDigest || isSecureBasic, challenge.previousFailureCount == 0, !username.isEmpty else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        completionHandler(.useCredential, URLCredential(user: username, password: password, persistence: .none))
    }
}

struct CameraTransferProgress: Sendable {
    let receivedBytes: Int64
    let expectedBytes: Int64

    var fraction: Double? {
        expectedBytes > 0 ? min(Double(receivedBytes) / Double(expectedBytes), 1) : nil
    }
}

private final class CameraDownloadDelegate: CameraSessionDelegate, URLSessionDownloadDelegate, @unchecked Sendable {
    private let maximumBytes: Int64?
    private let progress: (@Sendable (CameraTransferProgress) -> Void)?
    private let lock = NSLock()
    private var exceededLimit = false
    private var lastProgressUpdate: TimeInterval?

    var isTooLarge: Bool {
        lock.lock()
        defer { lock.unlock() }
        return exceededLimit
    }

    init(authentication: CameraSessionDelegate, maximumBytes: Int64?,
         progress: (@Sendable (CameraTransferProgress) -> Void)?) {
        self.maximumBytes = maximumBytes
        self.progress = progress
        super.init(origin: authentication.origin, username: authentication.username, password: authentication.password)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        if let maximumBytes, max(totalBytesWritten, totalBytesExpectedToWrite) > maximumBytes {
            lock.lock()
            exceededLimit = true
            lock.unlock()
            downloadTask.cancel()
            return
        }
        guard let progress else { return }
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock()
        let isComplete = totalBytesExpectedToWrite > 0 && totalBytesWritten >= totalBytesExpectedToWrite
        let shouldReport = isComplete || (lastProgressUpdate.map { now - $0 >= 0.1 } ?? true)
        if shouldReport { lastProgressUpdate = now }
        lock.unlock()
        guard shouldReport else { return }
        progress(CameraTransferProgress(receivedBytes: totalBytesWritten, expectedBytes: totalBytesExpectedToWrite))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {}
}

private struct CameraEndpoint: Sendable {
    let url: URL
    let version: Int
    let canGet: Bool
    let canPut: Bool
    let canPost: Bool
    let canDelete: Bool
}

struct ConnectedCamera: Sendable {
    let name: String
    let identifier: String
    let firmware: String?
}

struct CameraPhotoChanges: Sendable {
    var changed = false
    var requiresReview = false
    var urls: Set<URL> = []
}

struct CameraTelemetrySnapshot: Sendable {
    var values: [String: JSONValue] = [:]
    var errors: [String: String] = [:]
    var requestedAt: [String: Date] = [:]
}

struct CameraRecordingObservation: Sendable {
    let active: Bool
    let polledAt: Date
    let receivedAt: Date
}

enum CameraRequestSchedulingError: LocalizedError {
    case deferred
    case paused
    case unresponsive
    case directoryUnavailable(Int)

    var errorDescription: String? {
        switch self {
        case .deferred: return "取景或相机退避期间，已暂停非必要查询。"
        case .paused: return "相机请求连续失败，已暂停自动请求；请检查机身和连接后手动重新连接。"
        case .unresponsive: return "相机响应超时，已停止请求和自动重连。请确认机身 CCAPI 状态后手动连接。"
        case .directoryUnavailable(let status):
            return "相机已响应，但 CCAPI 入口返回 HTTP \(status)。已暂停自动重连，请稍后手动连接。"
        }
    }
}

actor CameraClient {
    private enum RequestPurpose { case standard, directory, parameter, background, content, liveViewStart, liveView, cleanup }
    private static let log = Logger(subsystem: "com.zhuling.R6StyleRemote", category: "CCAPI")
    private struct RequestWaiter {
        let id: UUID
        let continuation: CheckedContinuation<Void, Error>
    }
    private let root: URL
    private let session: URLSession
    private let sessionDelegate: CameraSessionDelegate
    private let onRequestsPaused: @Sendable (CameraRequestSchedulingError) -> Void
    private var awaitingLiveView = false
    private var backgroundSuspended = false
    private var liveViewEnabled = false
    private var liveViewStarted = false
    private var useBasicFrames = false
    private var receivedFrame = false
    private var initialFrame: Data?
    private var liveGeometry: CGRect?
    private var liveOrientation: CGImagePropertyOrientation = .up
    private var geometryDate = Date.distantPast
    private var liveViewInUse = false
    private var liveViewClosing = false
    private var closeCompleted = false
    private var closeWaiters: [CheckedContinuation<Void, Never>] = []
    private var liveViewWaiters: [CheckedContinuation<Void, Never>] = []
    private var contentInUse = false
    private var contentClosed = false
    private var contentWaiters: [CheckedContinuation<Void, Never>] = []
    private var endpoints: [String: CameraEndpoint] = [:]
    private var settings: [CameraParameter: CameraSetting] = [:]
    private var pendingPhotoChanges = CameraPhotoChanges()
    private var latestRecordingObservation: CameraRecordingObservation?
    private var requestOwner: UUID?
    private var requestWaiters: [RequestWaiter] = []
    private var transientFailures = 0
    private var pauseReason: CameraRequestSchedulingError?
    private var requestsPaused: Bool { pauseReason != nil }
    private var pollingUsed = false
    private var attemptedPollingRecovery = false
    private var verifiedDevice: String?
    private var liveViewNeedsStop = false

    func requestsArePaused() -> Bool { requestsPaused }

    func pauseRequestsAfterFailures(_ reason: CameraRequestSchedulingError = .paused) {
        guard !requestsPaused else { return }
        pauseReason = reason
        onRequestsPaused(reason)
    }

    func allowsBackgroundRequests() -> Bool {
        !backgroundSuspended && !awaitingLiveView && !requestsPaused && !contentClosed && !liveViewClosing && !liveViewEnabled && !liveViewInUse
    }

    func releaseLiveViewPriority() { awaitingLiveView = false }

    private func checkRequestAdmission(_ purpose: RequestPurpose) throws {
        try Task.checkCancellation()
        if case .unresponsive? = pauseReason { throw CameraRequestSchedulingError.unresponsive }
        guard purpose != .cleanup else { return }
        if contentClosed || liveViewClosing { throw CancellationError() }
        if let pauseReason { throw pauseReason }
        if purpose == .background, !allowsBackgroundRequests() { throw CameraRequestSchedulingError.deferred }
    }

    private func acquireRequest(_ id: UUID) async throws {
        try Task.checkCancellation()
        if requestOwner == nil { requestOwner = id; return }
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                requestWaiters.append(RequestWaiter(id: id, continuation: continuation))
            }
        } onCancel: {
            Task { await self.cancelRequestWaiter(id) }
        }
    }

    private func cancelRequestWaiter(_ id: UUID) {
        guard let index = requestWaiters.firstIndex(where: { $0.id == id }) else { return }
        requestWaiters.remove(at: index).continuation.resume(throwing: CancellationError())
    }

    private func releaseRequest(_ id: UUID) {
        guard requestOwner == id else { return }
        if requestWaiters.isEmpty { requestOwner = nil }
        else {
            let next = requestWaiters.removeFirst()
            requestOwner = next.id; next.continuation.resume()
        }
    }

    private func recordTransientFailure() {
        transientFailures += 1
        if transientFailures >= 4 { pauseRequestsAfterFailures() }
    }

    private static func cameraMessage(_ data: Data) -> String? {
        let message = (try? JSONDecoder().decode(JSONValue.self, from: data))?["message"]?.text
        return message?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func isDeviceBusy(_ response: HTTPURLResponse, data: Data) -> Bool {
        response.statusCode == 503 && cameraMessage(data)?.lowercased() == "device busy"
    }

    private static func isDeviceBusy(_ response: HTTPURLResponse, result: Any) -> Bool {
        guard response.statusCode == 503 else { return false }
        if let data = result as? Data { return isDeviceBusy(response, data: data) }
        guard let file = result as? URL, let handle = try? FileHandle(forReadingFrom: file) else { return false }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 4096) else { return false }
        return isDeviceBusy(response, data: data)
    }

    // Only reads and an explicitly rejected live-view start may be retried.
    // Never replay shutter, recording or settings writes.
    private func scheduledRequest<Value>(purpose: RequestPurpose, retryIfBusy: Bool,
                                         operation: () async throws -> (Value, URLResponse)) async throws -> (Value, URLResponse) {
        let delays = [1, 2, 4]
        var retries = 0
        while true {
            try checkRequestAdmission(purpose)
            // A parameter waiting for the camera must not hold the live-view request slot.
            if retries > 0 { try await Task.sleep(for: .seconds(delays[retries - 1])) }
            let id = UUID()
            try await acquireRequest(id)
            defer { releaseRequest(id) }
            try checkRequestAdmission(purpose)
            do {
                // Preserve cleanup for an interrupted POST, but never send "off" after a rejection.
                if purpose == .liveViewStart { liveViewNeedsStop = true }
                let result = try await operation()
                if let response = result.1 as? HTTPURLResponse, purpose != .cleanup {
                    let success = (200...299).contains(response.statusCode)
                    if purpose == .liveViewStart {
                        liveViewNeedsStop = success
                        backgroundSuspended = !success
                    }
                    if !success, purpose == .liveViewStart || purpose == .liveView, let data = result.0 as? Data {
                        let stage = purpose == .liveViewStart ? "start" : "frame"
                        let reason = String((Self.cameraMessage(data) ?? "no message").prefix(96))
                        Self.log.error("Live view \(stage, privacy: .public) HTTP \(response.statusCode) \(reason, privacy: .public)")
                    }
                    if purpose == .background, [502, 504].contains(response.statusCode) {
                        backgroundSuspended = true
                        return result
                    }
                    if Self.isDeviceBusy(response, result: result.0) {
                        if purpose != .parameter && purpose != .background && purpose != .liveViewStart { recordTransientFailure() }
                        if let file = result.0 as? URL, requestsPaused || (retryIfBusy && retries < delays.count) {
                            try? FileManager.default.removeItem(at: file)
                        }
                        if let pauseReason { throw pauseReason }
                        if retryIfBusy, retries < delays.count {
                            retries += 1
                            continue
                        }
                        if purpose == .background { backgroundSuspended = true }
                    } else if purpose == .directory, [502, 504].contains(response.statusCode) {
                        let reason = CameraRequestSchedulingError.directoryUnavailable(response.statusCode)
                        pauseRequestsAfterFailures(reason)
                        throw reason
                    } else if purpose != .parameter {
                        if [502, 504].contains(response.statusCode) { recordTransientFailure() }
                        else { transientFailures = 0 }
                    }
                }
                return result
            } catch {
                if purpose == .parameter { throw error }
                if purpose == .background {
                    if !Task.isCancelled, error is URLError { backgroundSuspended = true }
                    throw error
                }
                if !Task.isCancelled, (error as? URLError)?.code == .timedOut {
                    // A timed-out request may still occupy the camera. Do not open
                    // another socket, probe a frame, or submit further cleanup calls.
                    if !liveViewClosing { pauseRequestsAfterFailures(.unresponsive) }
                    pauseReason = .unresponsive
                    throw CameraRequestSchedulingError.unresponsive
                }
                if !Task.isCancelled, purpose != .cleanup, let failure = error as? URLError,
                   [.cannotConnectToHost, .cannotFindHost, .networkConnectionLost, .notConnectedToInternet, .dnsLookupFailed].contains(failure.code) {
                    recordTransientFailure()
                }
                if let pauseReason, purpose != .cleanup, !Task.isCancelled { throw pauseReason }
                throw error
            }
        }
    }

    private func scheduledData(_ request: URLRequest, purpose: RequestPurpose = .standard) async throws -> (Data, URLResponse) {
        let read = request.httpMethod == nil || request.httpMethod == "GET"
        let polling = read && request.url == endpoints["event/polling"]?.url
        return try await scheduledRequest(purpose: purpose, retryIfBusy: (read && purpose != .cleanup) || purpose == .liveViewStart) {
            guard polling else { return try await session.data(for: request) }
            let result = try await session.data(for: request)
            if let http = result.1 as? HTTPURLResponse, (200...299).contains(http.statusCode) { pollingUsed = true }
            guard (result.1 as? HTTPURLResponse)?.statusCode == 503,
                  !attemptedPollingRecovery,
                  let json = try? JSONDecoder().decode(JSONValue.self, from: result.0),
                  json["message"]?.text == "Already started" else { return result }

            // Stay inside the same request slot. Only a confirmed stale event
            // session warrants a reset, never a generic busy response.
            attemptedPollingRecovery = true
            for resource in ["event/polling", "event/monitoring"] {
                guard let stop = stopEventRequest(resource) else { continue }
                try checkRequestAdmission(purpose)
                _ = try await session.data(for: stop)
            }
            try checkRequestAdmission(purpose)
            let recovered = try await session.data(for: request)
            if let http = recovered.1 as? HTTPURLResponse, (200...299).contains(http.statusCode) { pollingUsed = true }
            return recovered
        }
    }

    private func stopEventRequest(_ resource: String) -> URLRequest? {
        guard let endpoint = endpoints[resource], endpoint.canDelete else { return nil }
        var request = URLRequest(url: endpoint.url, timeoutInterval: 3)
        request.httpMethod = "DELETE"
        return request
    }

    private static let style = "shooting/settings/picturestyle"
    private static let whiteBalance = "shooting/settings/wb"
    private static let temperature = "shooting/settings/colortemperature"
    private static let exposure = "shooting/settings/exposure"

    init(connection: CameraConnection, certificateOnly: Bool = false,
         onRequestsPaused: @escaping @Sendable (CameraRequestSchedulingError) -> Void = { _ in }) throws {
        self.onRequestsPaused = onRequestsPaused
        let address = connection.address.trimmingCharacters(in: .whitespacesAndNewlines)
        let input = address.contains("://") ? address : "http://" + address
        guard var components = URLComponents(string: input),
              let scheme = components.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = components.host?.lowercased(), Self.isLocalHost(host),
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil,
              components.port.map({ (1...65535).contains($0) }) ?? true else {
            throw CameraError.message("请输入相机显示的局域网地址，包含端口；账号和密码请填写在下方。")
        }
        let path = components.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard path.isEmpty || path == "ccapi" else {
            throw CameraError.message("请使用相机显示的 CCAPI 地址，路径应为 /ccapi。")
        }
        components.path = "/ccapi"
        guard let url = components.url, let origin = CameraOrigin(url) else {
            throw CameraError.message("相机地址格式不正确。")
        }
        root = url
        let configuration = URLSessionConfiguration.ephemeral
        configuration.allowsCellularAccess = false
        configuration.waitsForConnectivity = false
        // Serializing tasks alone still leaves separate idle TLS connections on the camera.
        configuration.httpMaximumConnectionsPerHost = 1
        configuration.httpShouldUsePipelining = false
        configuration.timeoutIntervalForRequest = 12
        configuration.timeoutIntervalForResource = 180 // Allow full-size photo transfers.
        configuration.urlCredentialStorage = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        let delegate = CameraSessionDelegate(origin: origin, username: connection.username, password: connection.password,
                                             certificateOnly: certificateOnly)
        guard CameraConnectionManager.shared.reserve(url, for: delegate) else {
            throw CameraError.message("该相机已有连接或正在检测。请先断开现有连接或等待检测结束。")
        }
        sessionDelegate = delegate
        session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
    }

    deinit { session.invalidateAndCancel() }

    private static func isLocalHost(_ host: String) -> Bool {
        if host.hasSuffix(".local") { return true }
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        let octets = parts.compactMap { Int($0) }
        guard octets.count == 4, octets.allSatisfy({ (0...255).contains($0) }) else { return false }
        return octets[0] == 10 || (octets[0] == 192 && octets[1] == 168)
            || (octets[0] == 172 && (16...31).contains(octets[1]))
            || (octets[0] == 169 && octets[1] == 254)
    }

    nonisolated static func importAuthority(_ data: Data, address: String, protocolRoot: String = "/ccapi") throws {
        let value = address.contains("://") ? address : "https://" + address
        guard data.count < 65_536, let url = URL(string: value), let origin = CameraOrigin(url, protocolRoot: protocolRoot), origin.scheme == "https",
              SecCertificateCreateWithData(nil, data as CFData) != nil else { throw CameraError.message("请选择有效的 DER .cer 证书和 HTTPS 相机地址。") }
        try AppSecureStorage.write(data, key: "authority:" + origin.address)
    }

    nonisolated static func forgetPairing(address: String, protocolRoot: String = "/ccapi") throws {
        let value = address.contains("://") ? address : "http://" + address
        guard let url = URL(string: value), let origin = CameraOrigin(url, protocolRoot: protocolRoot) else { return }
        AppSecureStorage.remove("authority:" + origin.address)
        let status = SecItemDelete([kSecClass as String: kSecClassGenericPassword,
                                   kSecAttrService as String: "com.zhuling.R6StyleRemote.camera-certificates",
                                   kSecAttrAccount as String: origin.address] as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw CameraError.message("无法移除配对证书，请解锁设备后重试。") }
    }

    func close() async {
        if liveViewClosing {
            if !closeCompleted {
                await withCheckedContinuation { closeWaiters.append($0) }
            }
            return
        }
        liveViewClosing = true
        contentClosed = true
        for task in await session.allTasks {
            if task is URLSessionDownloadTask || task.originalRequest?.httpMethod == "GET" { task.cancel() }
        }
        let waiters = contentWaiters
        contentWaiters.removeAll()
        waiters.forEach { $0.resume() }
        await acquireLiveView()
        if liveViewNeedsStop { try? await configureLiveView(size: "off") }
        liveViewEnabled = false; liveViewStarted = false
        if pollingUsed { try? await stopPolling() }
        if let verifiedDevice {
            CameraConnectionManager.shared.rememberStops(for: verifiedDevice, liveView: liveViewNeedsStop, polling: pollingUsed)
        }
        await sessionDelegate.invalidate(session)
        endpoints.removeAll()
        releaseLiveView()
        closeCompleted = true
        let closingWaiters = closeWaiters
        closeWaiters.removeAll()
        closingWaiters.forEach { $0.resume() }
    }

    // A timeout blocks even cleanup traffic. Finish only our own outstanding
    // stops after the next connection has verified the same camera identity.
    func finishPreviousSession(for identifier: String) async throws {
        try checkRequestAdmission(.standard)
        verifiedDevice = identifier
        guard let pending = CameraConnectionManager.shared.takeStops(for: identifier) else { return }
        liveViewNeedsStop = pending.liveView
        pollingUsed = pending.polling
        await acquireLiveView()
        defer { releaseLiveView() }
        try checkLiveViewCancellation()
        if liveViewNeedsStop, endpoints["shooting/liveview"]?.canPost == true {
            try await configureLiveView(size: "off")
        }
        try checkRequestAdmission(.standard)
        if pollingUsed { try await stopPolling() }
    }

    private func stopPolling() async throws {
        guard let stop = stopEventRequest("event/polling") else { pollingUsed = false; return }
        let (_, response) = try await scheduledData(stop, purpose: .cleanup)
        if let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) {
            pollingUsed = false
        }
    }

    func connect() async throws -> ConnectedCamera {
        let listing = try await request(root, purpose: .directory)
        var discovered: [String: CameraEndpoint] = [:]
        discover(listing, into: &discovered)
        endpoints = discovered
        let information = try await get("deviceinformation")
        guard let name = information["productname"]?.text else {
            throw CameraError.message("无法确认相机型号，已停止连接。")
        }
        let normalized = name.lowercased().filter { $0.isLetter || $0.isNumber }
        guard normalized.contains("eosr6markii") || normalized.contains("eosr6mark2") || normalized == "canoneosr6m2" else {
            throw CameraError.message("本项目的三个槽位按 EOS R6 Mark II 配置，当前连接到 \(name)。")
        }
        let identifier = name + ":" + (information["serialnumber"]?.text ?? root.absoluteString)
        awaitingLiveView = true
        return ConnectedCamera(name: name, identifier: identifier,
                               firmware: information["firmwareversion"]?.text)
    }

    static func checkCertificate(for connection: CameraConnection) async throws {
        let probe = try CameraClient(connection: CameraConnection(address: connection.address, username: "", password: ""),
                                     certificateOnly: true)
        do {
            try await probe.verifyCertificate()
            await probe.close()
        } catch {
            await probe.close()
            throw error
        }
    }

    private func verifyCertificate() async throws {
        guard root.scheme?.lowercased() == "https" else {
            throw CameraError.message("当前地址使用 HTTP，没有可检测的 HTTPS 证书。")
        }
        var probe = URLRequest(url: root, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
        probe.setValue("application/json", forHTTPHeaderField: "Accept")
        do {
            // A fresh client checks the current TLS certificate without reading camera settings.
            _ = try await scheduledData(probe)
            try Task.checkCancellation()
            guard sessionDelegate.certificateVerified else { throw CameraError.message("未取得相机的实际证书。") }
        } catch {
            if Task.isCancelled { throw CancellationError() }
            if let failure = sessionDelegate.trustFailure { throw failure }
            if sessionDelegate.certificateVerified { return }
            if let reason = error as? CameraRequestSchedulingError, case .unresponsive = reason {
                throw CameraError.message("证书检测超时，请确认相机已开启 CCAPI，并与手机连接同一 Wi-Fi。")
            }
            throw error
        }
    }

    private func discover(_ json: JSONValue, into result: inout [String: CameraEndpoint]) {
        switch json {
        case .object(let object):
            if let link = object["url"]?.text ?? object["path"]?.text,
               let url = URL(string: link, relativeTo: root)?.absoluteURL,
               CameraOrigin(url) == CameraOrigin(root), url.user == nil, url.password == nil,
               url.query == nil, url.fragment == nil {
                let parts = url.path.split(separator: "/").map(String.init)
                if parts.count >= 3, parts[0] == "ccapi", parts[1].hasPrefix("ver"),
                   let version = Int(parts[1].dropFirst(3)) {
                    let key = parts.dropFirst(2).joined(separator: "/")
                    let endpoint = CameraEndpoint(url: url, version: version,
                                                  canGet: object["get"]?.boolean == true,
                                                  canPut: object["put"]?.boolean == true,
                                                  canPost: object["post"]?.boolean == true,
                                                  canDelete: object["delete"]?.boolean == true)
                    if result[key].map({ $0.version < version }) ?? true {
                        result[key] = endpoint
                    }
                }
            }
            for child in object.values { discover(child, into: &result) }
        case .array(let array):
            for child in array { discover(child, into: &result) }
        default: break
        }
    }

    func startLiveView() async throws {
        await acquireLiveView()
        defer { awaitingLiveView = false; releaseLiveView() }
        try checkLiveViewCancellation()
        if liveViewStarted { return }
        guard let settings = endpoints["shooting/liveview"], settings.canPost,
              let frame = endpoints["shooting/liveview/flip"], frame.canGet else {
            throw CameraError.message("当前相机未开放实时取景接口。")
        }
        guard !contentInUse else {
            throw CameraError.message("相机正在读取照片，请稍后重试取景。")
        }
        useBasicFrames = false
        receivedFrame = false
        initialFrame = nil
        liveGeometry = nil
        do {
            do { try await configureLiveView(size: "medium") }
            catch let error as CameraContentError where error.status == 400 {
                try await configureLiveView(size: "small")
            }
        } catch let error as CameraError {
            guard case .connectionLost = error, liveViewNeedsStop else { throw error }
            // The camera may already be streaming despite a lost POST response.
            // Verify with one read, never replay the start command.
            try checkLiveViewCancellation()
            var probe = URLRequest(url: frame.url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 6)
            probe.setValue("image/jpeg", forHTTPHeaderField: "Accept")
            do {
                let (data, response) = try await scheduledRequest(purpose: .liveView, retryIfBusy: false) {
                    try await session.data(for: probe)
                }
                guard (response as? HTTPURLResponse)?.statusCode == 200,
                      data.count <= 4_000_000, data.starts(with: [0xff, 0xd8]) else {
                    throw CameraError.connectionLost("相机未确认开启取景，读取首帧也未成功。")
                }
                initialFrame = data
            } catch { throw liveViewRequestError(error) }
        }
        try checkLiveViewCancellation()
        liveViewEnabled = true
        liveViewStarted = true
    }

    func liveViewFrame() async throws -> Data? {
        await acquireLiveView()
        defer { releaseLiveView() }
        try checkLiveViewCancellation()
        guard liveViewEnabled, let endpoint = endpoints["shooting/liveview/flip"], endpoint.canGet else {
            throw CancellationError()
        }
        if let initialFrame {
            self.initialFrame = nil
            receivedFrame = true
            return initialFrame
        }
        let detail = endpoints["shooting/liveview/flipdetail"].flatMap { $0.canGet && !useBasicFrames ? $0 : nil }
        let url = detail.map { contentQuery($0.url, values: ["kind": "both"]) } ?? endpoint.url
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: receivedFrame ? 4 : 8)
        request.setValue("application/octet-stream,image/jpeg", forHTTPHeaderField: "Accept")
        do {
            var (data, response) = try await scheduledData(request, purpose: .liveView)
            try checkLiveViewCancellation()
            if detail != nil, let http = response as? HTTPURLResponse,
               http.statusCode == 404 || (http.statusCode == 503 && Self.cameraMessage(data) == "Mode not supported") {
                useBasicFrames = true
                liveGeometry = nil
                request.url = endpoint.url
                (data, response) = try await scheduledData(request, purpose: .liveView)
                try checkLiveViewCancellation()
            }
            guard let http = response as? HTTPURLResponse else {
                throw CameraError.message("未收到相机的取景响应。")
            }
            try checkLiveViewResponse(http, data: data)
            guard !data.isEmpty else { liveGeometry = nil; return nil }
            if detail != nil && !useBasicFrames {
                let jpeg = try parseLiveDetail(data)
                receivedFrame = jpeg != nil
                return jpeg
            }
            liveGeometry = nil
            guard data.count <= 4_000_000, data.starts(with: [0xff, 0xd8]) else {
                throw CameraError.message("相机返回的取景画面格式无法识别。")
            }
            receivedFrame = true
            return data
        } catch {
            throw liveViewRequestError(error)
        }
    }

    func stopLiveView() async throws {
        await acquireLiveView()
        defer { releaseLiveView() }
        guard !liveViewClosing, !contentClosed, liveViewNeedsStop else { return }
        defer {
            liveViewEnabled = false; liveViewStarted = false
            liveGeometry = nil; initialFrame = nil
        }
        try await configureLiveView(size: "off")
    }

    private func acquireLiveView() async {
        if !liveViewInUse { liveViewInUse = true; return }
        await withCheckedContinuation { liveViewWaiters.append($0) }
    }

    private func releaseLiveView() {
        if liveViewWaiters.isEmpty { liveViewInUse = false }
        else { liveViewWaiters.removeFirst().resume() }
    }

    private func checkLiveViewCancellation() throws {
        try Task.checkCancellation()
        if liveViewClosing || contentClosed { throw CancellationError() }
    }

    private func configureLiveView(size: String) async throws {
        guard let endpoint = endpoints["shooting/liveview"], endpoint.canPost else {
            throw CameraError.message("相机未开放取景控制接口。")
        }
        var request = URLRequest(url: endpoint.url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: size == "off" ? 4 : 8)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(JSONValue.object([
            "liveviewsize": .string(size), "cameradisplay": .string("keep")
        ]))
        do {
            let (data, response) = try await scheduledData(request, purpose: size == "off" ? .cleanup : .liveViewStart)
            guard let http = response as? HTTPURLResponse else {
                throw CameraError.message("未收到相机的取景控制响应。")
            }
            if size == "off", http.statusCode == 503,
               (try? JSONDecoder().decode(JSONValue.self, from: data))?["message"]?.text == "Live view not started" {
                liveViewNeedsStop = false
                return
            }
            try checkLiveViewResponse(http, data: data)
            if size == "off" { liveViewNeedsStop = false }
        } catch { throw liveViewRequestError(error) }
    }

    private func checkLiveViewResponse(_ response: HTTPURLResponse, data: Data) throws {
        guard response.statusCode != 200 else { return }
        let message: String
        switch response.statusCode {
        case 400: message = "相机不支持当前取景设置。"
        case 401, 403: message = "相机拒绝取景访问，请重新连接并检查账号。"
        case 404: message = "相机未提供当前取景接口，请重新连接。"
        case 502, 504:
            throw CameraError.connectionLost("相机 CCAPI 服务暂不可用（HTTP \(response.statusCode)），请保持相机开机并重新连接。")
        case 409, 423, 503:
            if Self.isDeviceBusy(response, data: data) {
                message = "相机正忙，请退出机身菜单或等待拍摄结束后重试。"
            } else if Self.cameraMessage(data) == "Mode not supported" {
                message = "相机当前模式不支持取景（503 · Mode not supported）。请回到拍摄画面后重试取景。"
            } else if Self.cameraMessage(data) == "During shooting or recording" {
                message = "相机正在拍摄或录制，请结束后重试取景。"
            } else if Self.cameraMessage(data) == "Live view not started" {
                message = "相机尚未开启实时取景，请重试取景。"
            } else {
                message = "相机当前状态不允许取景（HTTP \(response.statusCode)）。"
            }
        default: message = "取景请求失败（HTTP \(response.statusCode)），请重试。"
        }
        throw CameraContentError(status: response.statusCode, message: message)
    }

    private func liveViewRequestError(_ error: Error) -> Error {
        if Task.isCancelled || contentClosed { return CancellationError() }
        if let failure = sessionDelegate.trustFailure { return failure }
        guard let error = error as? URLError else { return error }
        switch error.code {
        case .cancelled: return CancellationError()
        case .timedOut: return CameraError.connectionLost("实时画面读取超时，请检查相机和 Wi-Fi 后重试。")
        case .notConnectedToInternet, .cannotConnectToHost, .cannotFindHost, .networkConnectionLost:
            return CameraError.connectionLost("实时画面连接已中断，请检查相机和 Wi-Fi。")
        case .userAuthenticationRequired, .userCancelledAuthentication:
            return CameraError.message("相机账号验证失败，请重新连接。")
        default: return CameraError.message("无法读取实时画面：\(error.localizedDescription)")
        }
    }

    func photoDirectories(background: Bool = false) async throws -> [URL] {
        await acquireContent()
        defer { releaseContent() }
        try checkContentCancellation()
        guard let endpoint = endpoints["contents"], endpoint.canGet else {
            throw CameraError.message("相机未开放照片浏览接口。")
        }
        let storageListing = try await contentJSON(endpoint.url, background: background)
        let storages = try contentLinks(storageListing, under: endpoint.url)
        var directories: [URL] = []
        for storage in storages {
            do {
                let listing = try await contentJSON(storage, background: background)
                directories += try contentLinks(listing, under: storage)
            } catch let error as CameraContentError where [404, 409].contains(error.status) {
                continue
            }
        }
        return Array(Set(directories)).sorted {
            let order = $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent)
            return order == .orderedSame ? $0.absoluteString < $1.absoluteString : order == .orderedDescending
        }
    }

    func photoPage(directory: URL, page: Int? = nil, background: Bool = false) async throws -> CameraPhotoPage {
        await acquireContent()
        defer { releaseContent() }
        try checkContentCancellation()
        let current: Int
        if let page { current = page }
        else {
            let count = try await contentJSON(contentQuery(directory, values: ["kind": "number"]), background: background)
            guard let pages = count["pagenumber"]?.number, pages >= 0, pages <= Double(Int32.max) else {
                throw CameraError.message("相机未返回有效的照片页数，请刷新后重试。")
            }
            current = Int(pages)
        }
        guard current > 0 else { return CameraPhotoPage(photos: [], nextPage: nil) }
        let listing = try await contentJSON(contentQuery(directory, values: ["kind": "list", "page": String(current)]), background: background)
        let photos = try contentLinks(listing, under: directory)
            .filter { CameraPhoto.supportedExtensions.contains($0.pathExtension.lowercased()) }
            .map { CameraPhoto(url: $0) }
            .sorted { $0.filename.localizedStandardCompare($1.filename) == .orderedDescending }
        return CameraPhotoPage(photos: photos, nextPage: current > 1 ? current - 1 : nil)
    }

    private static func photoIdentity(_ info: JSONValue) throws -> String? {
        var values: [String: JSONValue] = [:]
        let sizeKeys = ["filesize", "size"]
        let identityKeys = ["datetime", "date", "capturedate", "lastmodified", "creationdate", "modificationdate", "fileid", "objectid"]
        func collect(_ node: JSONValue) {
            guard case .object(let fields) = node else { return }
            for (key, value) in fields {
                let normalized = key.lowercased()
                if (sizeKeys + identityKeys + ["storageid"]).contains(normalized) { values[normalized] = value }
                else { collect(value) }
            }
        }
        collect(info)
        let sizes = sizeKeys.compactMap { values[$0]?.number }.filter { $0.isFinite && $0 >= 0 && $0.rounded() == $0 }
        if !sizes.isEmpty && sizes.allSatisfy({ $0 == 0 }) { throw CameraContentError(status: 409, message: "相机文件尚未写入完成，稍后重新读取。") }
        func meaningful(_ value: JSONValue?) -> Bool {
            switch value {
            case .string(let text):
                let normalized = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let content = normalized.filter { $0.isLetter || $0.isNumber }
                return !content.isEmpty && content.contains(where: { $0 != "0" }) && !["unknown", "none", "null", "unavailable", "na", "undefined"].contains(content)
            case .number(let number): return number.isFinite && number > 0
            default: return false
            }
        }
        guard sizes.contains(where: { $0 > 0 }), identityKeys.contains(where: { meaningful(values[$0]) }) else { return nil }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        return SHA256.hash(data: try encoder.encode(JSONValue.object(values))).map { String(format: "%02x", $0) }.joined()
    }

    func identifyPhoto(_ photo: CameraPhoto, background: Bool = false) async throws -> CameraPhoto {
        await acquireContent()
        defer { releaseContent() }
        try checkContentCancellation()
        let info = try await contentJSON(contentQuery(photo.url, values: ["kind": "info"]), background: background)
        let identity = try Self.photoIdentity(info)
        if let expected = photo.resourceID, identity != expected { throw CameraError.message("相机资源已变化，请刷新相册后重新选择；未改用同路径的新文件。") }
        return CameraPhoto(url: photo.url, resourceID: identity)
    }

    func photoThumbnail(_ photo: CameraPhoto) async throws -> Data {
        await acquireContent()
        defer { releaseContent() }
        try checkContentCancellation()
        let file = try await downloadPhoto(photo, kind: "thumbnail")
        defer { try? FileManager.default.removeItem(at: file) }
        let size = (try FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.intValue ?? 0
        guard size <= 4_000_000 else { throw CameraError.message("相机返回的缩略图过大。") }
        return try Data(contentsOf: file)
    }

    func pollPhotoEvents() async throws -> Bool { try await photoEvents().changed }

    func photoEvents() async throws -> CameraPhotoChanges {
        _ = try await cameraEvents(background: true)
        let changes = pendingPhotoChanges; pendingPhotoChanges = .init()
        return changes
    }

    private func rememberPhotoChanges(_ value: JSONValue) {
        guard case .object(let fields) = value else { return }
        func populated(_ value: JSONValue) -> Bool {
            switch value {
            case .null: return false
            case .array(let items): return !items.isEmpty
            case .object(let items): return !items.isEmpty
            case .string(let text): return !text.isEmpty
            case .bool(let flag): return flag
            case .number(let number): return number != 0
            }
        }
        func collect(_ value: JSONValue) {
            switch value {
            case .string(let text):
                guard let contents = endpoints["contents"], let url = URL(string: text, relativeTo: root)?.absoluteURL,
                      CameraOrigin(url) == CameraOrigin(root), url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
                      url.path.hasPrefix(contents.url.path + "/"), !url.pathComponents.contains(".."), !url.pathComponents.contains("."),
                      CameraPhoto.supportedExtensions.contains(url.pathExtension.lowercased()) else { return }
                pendingPhotoChanges.urls.insert(url)
            case .array(let items): for item in items { collect(item) }
            case .object(let items): for item in items.values { collect(item) }
            default: break
            }
        }
        let storageEvents: Set<String> = ["storagechanged", "storageremoved", "storageadded", "addedstorages", "removedstorages", "changedstorages", "cardformat"]
        for (key, value) in fields where populated(value) {
            let name = key.lowercased()
            if name.contains("content") {
                pendingPhotoChanges.changed = true; collect(value)
                if name.contains("deleted") || name.contains("removed") { pendingPhotoChanges.requiresReview = true }
            }
            if storageEvents.contains(name) { pendingPhotoChanges.changed = true; pendingPhotoChanges.requiresReview = true }
        }
    }

    func checkTransferAvailability(automatic: Bool = false) throws {
        try checkContentCancellation()
        if requestsPaused { throw CameraRequestSchedulingError.paused }
        if awaitingLiveView || (!automatic && (liveViewEnabled || liveViewInUse)) { throw CameraRequestSchedulingError.deferred }
    }

    func downloadOriginal(_ photo: CameraPhoto, maximumBytes: Int64,
                          progress: (@Sendable (CameraTransferProgress) -> Void)? = nil) async throws -> URL {
        await acquireContent()
        defer { releaseContent() }
        try checkTransferAvailability()
        if let expected = photo.resourceID {
            let info = try await contentJSON(contentQuery(photo.url, values: ["kind": "info"]))
            guard try Self.photoIdentity(info) == expected else { throw CameraError.message("相机资源已变化，旧任务不会下载同名新文件。请重新选择素材。") }
        }
        let file = try await downloadPhoto(photo, kind: "main", maximumBytes: maximumBytes, progress: progress)
        do {
            let bytes = (try FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.int64Value ?? 0
            guard bytes > 0 else { throw CameraError.message("相机返回了空文件，请重试。") }
            guard bytes <= maximumBytes else {
                throw CameraError.message("原片超过单张大小限制，请调整限制后重试。")
            }
            if let identity = photo.resourceID {
                let latest = try await contentJSON(contentQuery(photo.url, values: ["kind": "info"]))
                guard try Self.photoIdentity(latest) == identity else { throw CameraError.message("资源在下载期间发生变化，未保存为完成原片；请重新选择素材。") }
            }
            return file
        } catch {
            try? FileManager.default.removeItem(at: file)
            throw error
        }
    }

    func photoContent(_ photo: CameraPhoto) async throws -> CameraPhotoContent {
        await acquireContent()
        defer { releaseContent() }
        try checkContentCancellation()
        let file = try await downloadPhoto(photo, kind: "main")
        defer { try? FileManager.default.removeItem(at: file) }
        let content = CameraPhotoContent.read(file: file, photo: photo)
        try checkContentCancellation()
        if content.image != nil { return content }
        let previewFile: URL
        do { previewFile = try await downloadPhoto(photo, kind: "display") }
        catch let error as CameraContentError where [400, 404].contains(error.status) && photo.isRAW {
            previewFile = try await downloadPhoto(photo, kind: "embedded")
        }
        defer { try? FileManager.default.removeItem(at: previewFile) }
        guard let image = CameraPhotoContent.preview(file: previewFile) else {
            throw CameraError.message("暂时无法显示这张照片的大图，请选择其他照片。")
        }
        return CameraPhotoContent(image: image, metadata: content.metadata)
    }

    private func acquireContent() async {
        if !contentInUse { contentInUse = true; return }
        await withCheckedContinuation { contentWaiters.append($0) }
    }

    private func releaseContent() {
        if contentWaiters.isEmpty { contentInUse = false }
        else { contentWaiters.removeFirst().resume() }
    }

    private func checkContentCancellation() throws {
        try Task.checkCancellation()
        if contentClosed { throw CancellationError() }
    }

    private func contentLinks(_ json: JSONValue, under parent: URL) throws -> [URL] {
        guard let links = json["path"]?.array ?? json["url"]?.array else {
            throw CameraError.message("相机返回的照片目录格式无法识别。")
        }
        return try links.map { value in
            guard let link = value.text,
                  let url = URL(string: link, relativeTo: parent.appendingPathComponent(""))?.absoluteURL,
                  CameraOrigin(url) == CameraOrigin(root), url.user == nil, url.password == nil,
                  url.query == nil, url.fragment == nil,
                  url.path.hasPrefix(parent.path + "/"),
                  url.pathComponents.count == parent.pathComponents.count + 1,
                  !url.pathComponents.contains(".."), !url.pathComponents.contains(".") else {
                throw CameraError.message("相机返回了无效的照片地址，请重新连接。")
            }
            return url
        }
    }

    private func contentQuery(_ url: URL, values: [String: String]) -> URL {
        var components = URLComponents(url: url, resolvingAgainstBaseURL: true)!
        components.queryItems = values.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        return components.url!
    }

    private func contentRequest(_ url: URL) throws -> URLRequest {
        try checkContentCancellation()
        guard let endpoint = endpoints["contents"], endpoint.canGet,
              CameraOrigin(url) == CameraOrigin(root), url.user == nil, url.password == nil,
              url.fragment == nil,
              url.path == endpoint.url.path || url.path.hasPrefix(endpoint.url.path + "/"),
              !url.pathComponents.contains(".."), !url.pathComponents.contains(".") else {
            throw CameraError.message("照片地址不属于当前相机，请刷新相册。")
        }
        return URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
    }

    private func contentJSON(_ url: URL, background: Bool = false) async throws -> JSONValue {
        if !background, liveViewEnabled { try await stopLiveView() }
        var request = try contentRequest(url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        do {
            let (data, response) = try await scheduledData(request, purpose: background ? .background : .content)
            try checkContentResponse(response)
            try checkContentCancellation()
            guard data.count < 2_000_000 else { throw CameraError.message("相机目录过大，请重新连接后重试。") }
            return try JSONDecoder().decode(JSONValue.self, from: data)
        } catch { throw photoRequestError(error) }
    }

    private func downloadPhoto(_ photo: CameraPhoto, kind: String, maximumBytes: Int64? = nil,
                               progress: (@Sendable (CameraTransferProgress) -> Void)? = nil) async throws -> URL {
        if liveViewEnabled { try await stopLiveView() }
        let url = contentQuery(photo.url, values: ["kind": kind])
        var request = try contentRequest(url)
        request.setValue("*/*", forHTTPHeaderField: "Accept")
        let delegate = CameraDownloadDelegate(authentication: sessionDelegate, maximumBytes: maximumBytes, progress: progress)
        do {
            let (file, response) = try await scheduledRequest(purpose: .content, retryIfBusy: true) {
                try await session.download(for: request, delegate: delegate)
            }
            do {
                try checkContentResponse(response)
                try checkContentCancellation()
                let size = (try FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.int64Value ?? 0
                guard size > 0, response.expectedContentLength < 0 || size == response.expectedContentLength else {
                    throw CameraError.message("照片文件未完整下载，请重试。")
                }
                guard response.mimeType != "application/json", response.mimeType != "text/html" else {
                    throw CameraError.message("相机未返回照片文件，请稍后重试。")
                }
                return file
            } catch {
                try? FileManager.default.removeItem(at: file)
                throw error
            }
        } catch {
            if let failure = delegate.trustFailure, !Task.isCancelled { throw failure }
            if delegate.isTooLarge, !Task.isCancelled {
                throw CameraError.message("原片超过单张大小限制，请调整限制后重试。")
            }
            throw photoRequestError(error)
        }
    }

    private func checkContentResponse(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else { throw CameraError.message("未收到相机的照片响应。") }
        guard http.statusCode == 200 else {
            let message: String
            switch http.statusCode {
            case 401, 403: message = "相机拒绝访问，请重新连接并检查账号。"
            case 404: message = "照片或目录已不存在，请刷新相册。"
            case 409, 423, 503: message = "相机当前状态不允许读取照片（HTTP \(http.statusCode)）。"
            case 400: message = "相机不支持这张照片的预览格式。"
            default: message = "读取照片失败（HTTP \(http.statusCode)），请重试。"
            }
            throw CameraContentError(status: http.statusCode, message: message)
        }
    }

    private func photoRequestError(_ error: Error) -> Error {
        if Task.isCancelled || contentClosed { return CancellationError() }
        if let failure = sessionDelegate.trustFailure { return failure }
        if let error = error as? URLError {
            switch error.code {
            case .cancelled: return CancellationError()
            case .timedOut: return CameraError.connectionLost("照片读取超时，请保持相机开机并重试。")
            case .notConnectedToInternet, .cannotConnectToHost, .cannotFindHost, .networkConnectionLost:
                return CameraError.connectionLost("与相机的连接已中断，请检查 Wi-Fi 后重试。")
            default: return CameraError.message("无法读取相机照片：\(error.localizedDescription)")
            }
        }
        return error
    }

    private struct ParameterReadFailure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    func knownSettings() -> CameraSnapshot? {
        settings.isEmpty ? nil : CameraSnapshot(parameters: settings)
    }

    func readSnapshot(parameters requested: Set<CameraParameter>) async throws -> CameraSnapshot {
        var requested = requested
        if requested.contains(where: { $0.pictureStyleID != nil }) { requested.insert(.style) }
        // Never use an older value to confirm a write or validate a requested field.
        for parameter in requested { settings[parameter] = nil }
        var networkFailures = 0
        for parameter in CameraParameter.allCases where requested.contains(parameter) {
            try Task.checkCancellation()
            guard let endpoint = endpoints[parameter.resource], endpoint.canGet, endpoint.canPut else { continue }
            do {
                _ = try await setting(parameter.resource)
                networkFailures = 0
            } catch {
                if Task.isCancelled || error is CancellationError { throw CancellationError() }
                if error is CameraRequestSchedulingError || error is CameraTrustError { throw error }
                if error is ParameterReadFailure {
                    networkFailures += 1
                    if networkFailures >= 2 { break }
                } else {
                    // A mode-dependent rejection applies only to this field.
                    networkFailures = 0
                }
            }
        }
        return CameraSnapshot(parameters: settings)
    }

    func set(_ parameter: CameraParameter, value: JSONValue) async throws -> CameraSnapshot {
        let current = try await setting(parameter.resource)
        guard current.supports(value) else {
            throw CameraError.message("相机当前不允许设置\(parameter.title)，请检查拍摄模式后同步当前设置。")
        }
        if current.value != value {
            try await put(parameter.resource, value: value)
        }
        let actual = try await readSnapshot(parameters: parameter == .whiteBalance ? [.whiteBalance, .temperature] : [parameter])
        guard actual.setting(for: parameter)?.value == value else {
            throw CameraError.message("\(parameter.title)读回值与选择不一致，请核对相机当前设置。")
        }
        return actual
    }

    func apply(_ recipe: Recipe) async throws -> CameraSnapshot {
        try await apply(styleValue: recipe.id.cameraValue, kelvin: recipe.kelvin, exposureThirds: recipe.exposureThirds)
    }

    func apply(_ comparison: ComparisonRecipe) async throws -> CameraSnapshot {
        try await apply(styleValue: comparison.style, kelvin: comparison.kelvin, exposureThirds: 0)
    }

    private func apply(styleValue: String, kelvin: Int, exposureThirds: Int) async throws -> CameraSnapshot {
        let required: Set<CameraParameter> = [.style, .whiteBalance, .temperature, .exposure]
        let before = try await readSnapshot(parameters: required)
        let style = JSONValue.string(styleValue)
        let whiteBalance = JSONValue.string("colortemp")
        let temperature: JSONValue = before.temperature.value.text == nil
            ? .number(Double(kelvin)) : .string(String(kelvin))
        guard before.style.supports(style) else {
            throw CameraError.message("相机当前无法选择所选照片风格，尚未写入任何设置。")
        }
        guard before.whiteBalance.supports(whiteBalance), before.temperature.supports(temperature) else {
            throw CameraError.message("当前模式不支持这套配方的 \(kelvin) K 色温，尚未写入任何设置。")
        }
        guard let exposure = before.exposure.exposureValue(thirds: exposureThirds) else {
            throw CameraError.message("当前模式无法设置 \(Recipe.exposureLabel(exposureThirds))。请使用 Av / P，或将 M 档的 ISO 设为 Auto 后重试；尚未写入任何设置。")
        }
        let commands: [(String, String, JSONValue)] = [
            (Self.style, "照片风格", style),
            (Self.whiteBalance, "白平衡模式", whiteBalance),
            (Self.temperature, "色温", temperature),
            (Self.exposure, "曝光补偿", exposure)
        ]
        var written: [String] = []
        do {
            for (resource, title, desired) in commands {
                try Task.checkCancellation()
                let current = try await setting(resource)
                guard current.supports(desired) else {
                    throw CameraError.message("相机当前不允许设置\(title)，请检查拍摄模式。")
                }
                if current.value != desired {
                    // Record the attempt before sending: a timeout does not prove the camera rejected it.
                    written.append(title)
                    try await put(resource, value: desired)
                    let actual = try await setting(resource)
                    guard actual.value == desired else {
                        throw CameraError.message("\(title)读回值与配方不一致。")
                    }
                }
            }
            let actual = try await readSnapshot(parameters: required)
            guard actual.style.value == style, actual.whiteBalance.value == whiteBalance,
                  actual.temperature.value == temperature, actual.exposure.value == exposure else {
                throw CameraError.message("相机最终读回值与配方不一致。")
            }
            return actual
        } catch {
            if Task.isCancelled { throw CancellationError() }
            guard !written.isEmpty else { throw error }
            throw CameraError.message("配方未完整确认。已尝试设置：\(written.joined(separator: "、"))。\(error.localizedDescription) 请查看相机当前值，再重试。")
        }
    }

    func applyFields(_ fields: [CameraParameter: JSONValue], before: CameraSnapshot) async throws -> CameraSnapshot {
        for (parameter, value) in fields {
            guard let setting = before.setting(for: parameter), setting.supports(value),
                  endpoints[parameter.resource]?.canPut == true else {
                throw CameraError.message("\(parameter.title)当前不可写，尚未发送任何参数。")
            }
        }
        let ordered = [CameraParameter.style, .whiteBalance, .temperature, .exposure]
            + CameraParameter.allCases.filter { ![.style, .whiteBalance, .temperature, .exposure].contains($0) }
        for parameter in ordered where fields[parameter] != nil {
            // White balance must precede Kelvin; all fields were checked before the first write.
            if parameter == .temperature, let mode = fields[.whiteBalance] {
                let current = try await setting(Self.whiteBalance)
                if current.value != mode { try await put(Self.whiteBalance, value: mode) }
            }
            guard let value = fields[parameter] else { continue }
            let current = try await setting(parameter.resource)
            guard current.supports(value) else { throw CameraError.message("\(parameter.title)在写入期间变为受限。") }
            if current.value != value { try await put(parameter.resource, value: value) }
            guard try await setting(parameter.resource).value == value else { throw CameraError.message("\(parameter.title)读回不一致。") }
        }
        let actual = try await readSnapshot(parameters: Set(fields.keys))
        guard fields.allSatisfy({ actual.setting(for: $0.key)?.value == $0.value }) else { throw CameraError.message("最终参数读回不一致。") }
        return actual
    }

    func capabilities() -> [CameraCapability] {
        endpoints.map { CameraCapability(id: $0.key, canRead: $0.value.canGet, canWrite: $0.value.canPut, canExecute: $0.value.canPost) }.sorted { $0.id < $1.id }
    }

    func readTelemetry() async throws -> CameraTelemetrySnapshot {
        var result = CameraTelemetrySnapshot()
        for resource in ["devicestatus/battery", "devicestatus/lens", "devicestatus/temperature", "shooting/information/recordable", "shooting/control/moviemode", "shooting/settings/shootingmodedial", "shooting/settings/shootingmodedial/movie", "shooting/settings/shootingmode"] where endpoints[resource]?.canGet == true {
            try Task.checkCancellation()
            result.requestedAt[resource] = Date()
            do { result.values[resource] = try await get(resource, purpose: .parameter) }
            catch {
                if Task.isCancelled || error is CancellationError { throw CancellationError() }
                if error is CameraRequestSchedulingError || error is CameraTrustError { throw error }
                result.errors[resource] = error.localizedDescription
                if error is ParameterReadFailure { break }
            }
        }
        return result
    }

    func readLensInformation() async throws -> JSONValue {
        try Task.checkCancellation()
        return try await get("devicestatus/lens", purpose: .parameter)
    }

    func executeControl(_ resource: String, body: [String: JSONValue], method: String = "POST") async throws -> JSONValue {
        guard let endpoint = endpoints[resource], (method == "POST" ? endpoint.canPost : endpoint.canPut) else {
            throw CameraError.message("当前相机未开放此控制接口。")
        }
        return try await request(endpoint.url, method: method, body: .object(body))
    }

    func capturePhoto(autofocus: Bool) async throws {
        _ = try await executeControl("shooting/control/shutterbutton", body: ["af": .bool(autofocus)])
    }

    func autofocus() async throws {
        var failure: Error?
        do {
            _ = try await executeControl("shooting/control/af", body: ["action": .string("start")])
            try await Task.sleep(for: .milliseconds(500))
        } catch { failure = error }
        let release = Task { try await self.executeControl("shooting/control/af", body: ["action": .string("stop")]) }
        _ = try await release.value
        if let failure { throw failure }
    }

    private func parseLiveDetail(_ data: Data) throws -> Data? {
        guard data.count <= 6_000_000 else { throw CameraError.message("详细取景帧过大。") }
        let bytes = [UInt8](data)
        var cursor = 0
        var jpeg: Data?
        var geometry: CGRect?
        while cursor + 9 <= bytes.count {
            guard bytes[cursor] == 255, bytes[cursor + 1] == 0 else { throw CameraError.message("详细取景帧头无效。") }
            let kind = bytes[cursor + 2]
            let length = (0..<4).reduce(0) { ($0 << 8) | Int(bytes[cursor + 3 + $1]) }
            let start = cursor + 7, end = start + length
            guard length <= 6_000_000, end + 2 <= bytes.count, bytes[end] == 255, bytes[end + 1] == 255 else { throw CameraError.message("详细取景帧不完整。") }
            let packet = data.subdata(in: start..<end)
            if kind == 0, packet.starts(with: [255, 216]) { jpeg = packet }
            if kind == 1, let value = try? JSONDecoder().decode(JSONValue.self, from: packet) { geometry = Self.findGeometry(value) }
            cursor = end + 2
        }
        liveGeometry = geometry; geometryDate = Date()
        liveOrientation = .up
        if let jpeg, let source = CGImageSourceCreateWithData(jpeg as CFData, nil),
           let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any],
           let orientation = properties[kCGImagePropertyOrientation as String] as? UInt32,
           let value = CGImagePropertyOrientation(rawValue: orientation) { liveOrientation = value }
        guard jpeg != nil else { throw CameraError.message("详细取景未包含 JPEG 画面。") }
        return jpeg
    }

    private static func findGeometry(_ value: JSONValue) -> CGRect? {
        guard case .object(let fields) = value else { return nil }
        if let image = fields["image"], let x = image["positionx"]?.number, let y = image["positiony"]?.number,
           let width = image["positionwidth"]?.number, let height = image["positionheight"]?.number,
           [x, y, width, height].allSatisfy({ $0.isFinite && abs($0) < 1_000_000 }), width > 0, height > 0 {
            return CGRect(x: x, y: y, width: width, height: height)
        }
        for child in fields.values { if let rectangle = findGeometry(child) { return rectangle } }
        return nil
    }

    func positionFocus(normalized point: CGPoint, imageSize: CGSize) async throws {
        guard liveViewEnabled, let geometry = liveGeometry, Date().timeIntervalSince(geometryDate) < 2,
              (0...1).contains(point.x), (0...1).contains(point.y), imageSize.width > 0, imageSize.height > 0 else {
            throw CameraError.message("点击对焦需要相机返回有效的取景坐标信息，请恢复取景后重试。")
        }
        let raw: CGPoint
        switch liveOrientation {
        case .up: raw = point
        case .upMirrored: raw = CGPoint(x: 1 - point.x, y: point.y)
        case .down: raw = CGPoint(x: 1 - point.x, y: 1 - point.y)
        case .downMirrored: raw = CGPoint(x: point.x, y: 1 - point.y)
        case .leftMirrored: raw = CGPoint(x: point.y, y: point.x)
        case .right: raw = CGPoint(x: point.y, y: 1 - point.x)
        case .rightMirrored: raw = CGPoint(x: 1 - point.y, y: 1 - point.x)
        case .left: raw = CGPoint(x: 1 - point.y, y: point.x)
        @unknown default: throw CameraError.message("当前取景方向未适配，未发送对焦坐标。")
        }
        let x = geometry.minX + (geometry.width - 1) * raw.x
        let y = geometry.minY + (geometry.height - 1) * raw.y
        _ = try await executeControl("shooting/liveview/afframeposition", body: ["positionx": .number(x.rounded()), "positiony": .number(y.rounded())], method: "PUT")
    }

    func recordMovie(start: Bool) async throws {
        _ = try await executeControl("shooting/control/recbutton", body: ["action": .string(start ? "start" : "stop")])
    }

    func cameraEvents(background: Bool = false) async throws -> JSONValue {
        guard endpoints["event/polling"]?.canGet == true else { return .null }
        let polledAt = Date()
        let value = try await get("event/polling", purpose: background ? .background : .standard)
        rememberPhotoChanges(value)
        if let active = Self.recordingState(value), polledAt >= (latestRecordingObservation?.polledAt ?? .distantPast) {
            latestRecordingObservation = .init(active: active, polledAt: polledAt, receivedAt: Date())
        }
        return value
    }

    func recordingObservation(after date: Date? = nil, background: Bool = false) async throws -> CameraRecordingObservation? {
        _ = try await cameraEvents(background: background)
        guard let observation = latestRecordingObservation else { return nil }
        if let date, observation.polledAt < date { return nil }
        return observation
    }

    private static func recordingState(_ value: JSONValue) -> Bool? {
        guard let button = value["recbutton"] else { return nil }
        let values = [button.text, button["action"]?.text, button["status"]?.text, button["value"]?.text].compactMap { $0?.lowercased() }
        let active = values.contains { ["start", "recording", "on"].contains($0) }
        let stopped = values.contains { ["stop", "stopped", "off"].contains($0) }
        guard active != stopped else { return nil }
        return active
    }

    private func setting(_ resource: String) async throws -> CameraSetting {
        let parameter = CameraParameter.allCases.first { $0.resource == resource }
        if let parameter { settings[parameter] = nil }
        let json = try await get(resource, purpose: .parameter)
        let current = try CameraSetting(json)
        if let parameter { settings[parameter] = current }
        return current
    }

    private func get(_ resource: String, purpose: RequestPurpose = .standard) async throws -> JSONValue {
        guard let endpoint = endpoints[resource], endpoint.canGet else {
            throw CameraError.message("相机未提供所需的读取接口。")
        }
        do { return try await request(endpoint.url, purpose: purpose) }
        catch CameraError.connectionLost(let message) where purpose == .parameter {
            throw ParameterReadFailure(message: message)
        }
    }

    private func put(_ resource: String, value: JSONValue) async throws {
        guard let endpoint = endpoints[resource], endpoint.canPut else {
            throw CameraError.message("相机未提供所需的写入接口。")
        }
        if let parameter = CameraParameter.allCases.first(where: { $0.resource == resource }) {
            settings[parameter] = nil
            if parameter == .whiteBalance { settings[.temperature] = nil }
        }
        _ = try await request(endpoint.url, value: value)
    }

    private func request(_ url: URL, value: JSONValue? = nil, method: String? = nil, body: JSONValue? = nil,
                         purpose: RequestPurpose = .standard) async throws -> JSONValue {
        try Task.checkCancellation()
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let value {
            request.httpMethod = "PUT"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(JSONValue.object(["value": value]))
        }
        if let method { request.httpMethod = method }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(body)
        }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await scheduledData(request, purpose: purpose)
        } catch let error as URLError {
            if Task.isCancelled { throw CancellationError() }
            if let failure = sessionDelegate.trustFailure { throw failure }
            switch error.code {
            case .timedOut:
                throw CameraError.connectionLost("相机响应超时。请确认相机未休眠，并仍连接相机 Wi-Fi。")
            case .userAuthenticationRequired, .userCancelledAuthentication:
                throw CameraError.message("相机账号验证失败，请检查 CCAPI 用户名和密码。")
            case .notConnectedToInternet, .cannotConnectToHost, .cannotFindHost, .networkConnectionLost:
                throw CameraError.connectionLost("无法连接相机。请检查 Wi-Fi、相机屏幕上的地址，以及 iOS 的本地网络权限。")
            default: throw error
            }
        }
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else {
            throw CameraError.message("未收到相机的 HTTP 响应。")
        }
        guard (200...299).contains(http.statusCode) else {
            switch http.statusCode {
            case 401, 403: throw CameraError.message("相机拒绝访问，请检查 CCAPI 账号和密码。")
            case 404: throw CameraError.message("找不到 CCAPI 接口，请使用相机屏幕上显示的完整地址。")
            case 502, 504:
                throw CameraError.connectionLost("相机 CCAPI 服务暂不可用（HTTP \(http.statusCode)），请保持相机开机并重新连接。")
            case 409, 423, 503:
                if Self.isDeviceBusy(http, data: data) {
                    throw CameraError.message("相机正忙，请等待拍摄完成后重试。")
                }
                if Self.cameraMessage(data) == "Mode not supported" {
                    throw CameraError.message("当前拍摄模式不支持此操作。")
                }
                throw CameraError.message("相机当前状态不允许此操作（HTTP \(http.statusCode)）。")
            case 300...399: throw CameraError.message("相机地址发生重定向，请重新填写相机显示的 CCAPI 地址。")
            default: throw CameraError.message("相机拒绝了请求（HTTP \(http.statusCode)），请检查拍摄模式。")
            }
        }
        if data.isEmpty { return .null }
        guard data.count < 2_000_000 else {
            throw CameraError.message("相机响应超出预期，请检查地址。")
        }
        do { return try JSONDecoder().decode(JSONValue.self, from: data) }
        catch { throw CameraError.message("相机响应不是预期的 CCAPI 数据，请检查地址。") }
    }
}
