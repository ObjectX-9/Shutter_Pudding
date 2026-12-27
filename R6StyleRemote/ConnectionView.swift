import SwiftUI
import UniformTypeIdentifiers

struct ConnectionView: View {
    @ObserveInjection var inject

    let connect: (CameraConnection) -> Void
    var prepareUSB: () -> Void = {}
    @Environment(\.dismiss) private var dismiss
    @AppStorage("camera.lastAddress") private var lastAddress = ""
    @State private var address = ""
    @State private var usesAccount = false
    @State private var username = ""
    @State private var password = ""
    @State private var rememberCredentials = false
    @State private var cameraPrepared = false
    @State private var networkPrepared = false
    @State private var permissionPrepared = false
    @State private var importingAuthority = false
    @State private var authority: Data?
    @State private var authorityMessage: String?
    @State private var checkingCertificate = false
    @State private var certificateMessage: String?
    @State private var certificatePairingRequest: CameraPairingRequest?
    @State private var certificateConnection: CameraConnection?
    @ObservedObject private var profiles = DeviceProfiles.shared

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 16) {
                        Image(systemName: "camera.fill")
                            .font(.system(size: 26))
                            .foregroundStyle(Color(uiColor: .systemBackground))
                            .frame(width: 60, height: 60)
                            .background(Color.primary, in: RoundedRectangle(cornerRadius: 20))
                        VStack(alignment: .leading, spacing: 7) {
                            Text("相机，准备好了吗？")
                                .font(.title3.weight(.bold))
                            Text("连接之后，带上喜欢的色彩出发。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 8)
                    .listRowBackground(Color.clear)
                }
                Section("佳能原生 Wi-Fi") {
                    NavigationLink {
                        CanonWirelessMonitorView(prepareConnection: prepareUSB)
                    } label: {
                        Label("自动发现与机身配对", systemImage: "wifi")
                    }
                    Text("EOS R6 Mark II · 机身选择「连接至 EOS Utility」· 无需 CCAPI 地址")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("USB-C 直连") {
                    NavigationLink {
                        CanonUSBMonitorView(prepareConnection: prepareUSB)
                    } label: {
                        Label("佳能 USB 遥控与取景", systemImage: "cable.connector")
                    }
                    Text("EOS R6 Mark II · 数据线直连 iPhone · 取景、快门、参数与原文件导入")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if !profiles.devices.isEmpty {
                    Section("已连接的设备") {
                        ForEach(profiles.devices) { device in
                            Button(device.name + " · " + device.address) {
                                address = device.address
                                if let saved = profiles.connection(for: device.address) {
                                    username = saved.username; password = saved.password
                                    usesAccount = !saved.username.isEmpty; rememberCredentials = saved.rememberCredentials
                                }
                            }
                        }
                    }
                }
                Section("局域网设备发现") {
                    CCAPIDiscoveryPanel(address: address) { candidate in
                        address = candidate.address
                        usesAccount = false; username = ""; password = ""; rememberCredentials = false
                        authority = nil; authorityMessage = nil
                    }
                }
                Section("先准备相机") {
                    instruction("1", "在相机通信菜单的「高级连接」中进入 Camera Control API。R6 二代需使用支持 CCAPI 的固件。")
                    instruction("2", "让 iPhone 连上相机的 Wi-Fi，或让两者连接同一路由器。相机 Wi-Fi 没有互联网也可以使用。")
                    instruction("3", "相机切到拍照模式。需要曝光补偿时，使用 Av / P 或 M + Auto ISO。")
                    Link("佳能官方 CCAPI 说明", destination: URL(string: "https://asia.canon/en/campaign/developerresources/sdk")!)
                }
                Section("连接准备状态") {
                    Toggle("机身已启用 CCAPI", isOn: $cameraPrepared)
                    Toggle("手机与相机网络可互通", isOn: $networkPrepared)
                    Toggle("已允许本地网络权限", isOn: $permissionPrepared)
                    Button("打开 iOS 权限设置") { if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) } }
                    Text("状态由本人核对；最终连接以相机返回为准。")
                }
                Section {
                    TextField("http://192.168.0.1:8080/ccapi", text: $address)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityLabel("相机 CCAPI 地址")
                } header: {
                    Text("相机显示的完整地址")
                } footer: {
                    Text("端口以相机屏幕显示为准。首次连接时，请允许 iOS 的「本地网络」访问。")
                    Text("HTTPS 证书变化时，App 会提示确认新证书，配对后即可继续使用。")
                }
                Section {
                    Button { checkingCertificate = true } label: {
                        HStack {
                            Label("检测证书变化", systemImage: "checkmark.shield")
                            Spacer()
                            if checkingCertificate { ProgressView() }
                        }
                    }
                    .disabled(address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    if let certificateMessage {
                        Text(certificateMessage).font(.footnote).textSelection(.enabled)
                    }
                } footer: {
                    Text("检测当前 HTTPS 证书是否与已配对证书一致；发现变化后，请核对指纹并确认重新配对。")
                }
                Section {
                    Toggle("相机启用了账号验证", isOn: $usesAccount)
                    if usesAccount {
                        TextField("CCAPI 用户名", text: $username)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        SecureField("CCAPI 密码", text: $password)
                        Toggle("在系统钥匙串中记住账号", isOn: $rememberCredentials)
                    }
                } footer: {
                    Text("填写相机 CCAPI 的账号，与 Wi-Fi 密码不同。仅在开启记住账号后保存到系统钥匙串，可在设备设置中解除配对。")
                }
                Section("其他设备的 HTTPS 证书") {
                    Button("导入从本人机身取得的根证书 .cer") { importingAuthority = true }
                    Text("使用相机官方导出方式取得证书并核对来源。导入前会展示 SHA-256 指纹；导入后仍校验证书链、有效期和机身证书身份。")
                        .font(.caption)
                    if let authorityMessage { Text(authorityMessage).font(.footnote) }
                }
                Section {
                    Button {
                        lastAddress = address.trimmingCharacters(in: .whitespacesAndNewlines)
                        connect(CameraConnection(address: lastAddress,
                                                 username: usesAccount ? username : "",
                                                 password: usesAccount ? password : "",
                                                 rememberCredentials: rememberCredentials))
                        dismiss()
                    } label: {
                        Text("连接并读取相机")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(AppPrimaryButtonStyle())
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                    .disabled(address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || (usesAccount && username.isEmpty))
                } footer: {
                    Text("连接时只读取相机型号和相关设置；点击配方后才更改风格、白平衡和曝光补偿。")
                }
            }
            .disabled(checkingCertificate)
            .scrollContentBackground(.hidden)
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("连接相机")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
            }
            .onAppear { address = lastAddress }
            .onChange(of: address) { _, _ in certificateMessage = nil }
            .task(id: checkingCertificate) {
                guard checkingCertificate else { return }
                await checkCertificate()
            }
            .sheet(item: $certificatePairingRequest) { request in
                CameraPairingView(request: request, confirm: {
                    guard let connection = certificateConnection else { return }
                    try request.save()
                    certificatePairingRequest = nil
                    lastAddress = connection.address
                    connect(connection)
                    dismiss()
                }, cancel: { certificatePairingRequest = nil })
                    .presentationDragIndicator(.visible)
                    .presentationCornerRadius(32)
            }
            .fileImporter(isPresented: $importingAuthority, allowedContentTypes: [.data]) { result in
                do {
                    let url = try result.get(); let access = url.startAccessingSecurityScopedResource()
                    defer { if access { url.stopAccessingSecurityScopedResource() } }
                    let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                    guard size < 65_536 else { throw CameraError.message("证书文件过大。") }
                    authority = try Data(contentsOf: url)
                } catch { authorityMessage = error.localizedDescription }
            }
            .alert("确认信任本人机身的根证书", isPresented: Binding(get: { authority != nil }, set: { if !$0 { authority = nil } })) {
                Button("取消", role: .cancel) { authority = nil }
                Button("已核对来源并信任") {
                    do { if let authority { try CameraClient.importAuthority(authority, address: address); authorityMessage = "已保存此地址的根证书。" } }
                    catch { authorityMessage = error.localizedDescription }
                    authority = nil
                }
            } message: { Text(authority.map(CameraPairingRequest.fingerprint) ?? "") }
        }
        .enableInjection()
    }

    private func checkCertificate() async {
        certificateMessage = nil
        let connection = CameraConnection(address: address.trimmingCharacters(in: .whitespacesAndNewlines),
                                          username: usesAccount ? username : "",
                                          password: usesAccount ? password : "",
                                          rememberCredentials: rememberCredentials)
        defer { checkingCertificate = false }
        do {
            try await CameraClient.checkCertificate(for: connection)
            try Task.checkCancellation()
            certificateMessage = "证书未变化，与已配对证书一致。"
        } catch {
            guard !Task.isCancelled else { return }
            if let failure = error as? CameraTrustError, case .pairing(let request) = failure {
                certificateConnection = connection
                certificatePairingRequest = request
            } else {
                certificateMessage = error.localizedDescription
            }
        }
    }

    private func instruction(_ number: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text(number)
                .font(.subheadline.bold().monospacedDigit())
                .foregroundStyle(Color(uiColor: .systemBackground))
                .frame(width: 28, height: 28)
                .background(Color.primary, in: Circle())
                .accessibilityHidden(true)
            Text(text).font(.subheadline)
        }
        .padding(.vertical, 4)
    }
}

struct CameraPairingView: View {
    @ObserveInjection var inject

    let request: CameraPairingRequest
    let confirm: () throws -> Void
    let cancel: () -> Void
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(request.previousFingerprint == nil ? "这台相机尚未配对" : "相机的证书已变化")
                        .font(.headline)
                    Text("请核对相机屏幕上的地址，确认这是你的相机。")
                        .font(.subheadline).foregroundStyle(.secondary)
                    Text(request.address).font(.subheadline.monospaced()).textSelection(.enabled)
                }
                Section("新证书指纹 · SHA-256") {
                    Text(request.fingerprint)
                        .font(.footnote.monospaced()).textSelection(.enabled)
                }
                if let previous = request.previousFingerprint {
                    Section("上次配对的证书指纹") {
                        Text(previous)
                            .font(.footnote.monospaced()).foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                }
                Section {
                    Button("确认是我的相机并配对") {
                        do { try confirm() }
                        catch { self.error = error.localizedDescription }
                    }
                    if let error { Text(error).font(.footnote).foregroundStyle(.red) }
                } footer: {
                    Text("仅在确认相机身份，且本次证书变化符合你的操作时继续。确认后会记住新证书并重新连接。")
                }
            }
            .navigationTitle("重新配对相机")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消", action: cancel) }
            }
        }
        .enableInjection()
    }
}


private struct DiscoveredCCAPIDevice: Identifiable, Sendable {
    let address: String
    let name: String
    let firmware: String?
    let detail: String
    var id: String { address }
}

private final class CCAPIDiscoveryProbe: @unchecked Sendable {
    private let session: URLSession
    private let delegate: CCAPISessionDelegate
    init() {
        let delegate = CCAPISessionDelegate(); self.delegate = delegate
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpMaximumConnectionsPerHost = 1
        configuration.allowsCellularAccess = false; configuration.waitsForConnectivity = false
        configuration.timeoutIntervalForRequest = 2.5; configuration.timeoutIntervalForResource = 4
        configuration.httpCookieStorage = nil; configuration.urlCredentialStorage = nil; configuration.urlCache = nil
        session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
    }
    func close() async { await delegate.invalidate(session) }
    private func json(_ url: URL) async throws -> (Int, JSONValue?) {
        try Task.checkCancellation()
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 2.5)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (stream, response) = try await session.bytes(for: request)
        guard let response = response as? HTTPURLResponse else { return (0, nil) }
        guard response.statusCode == 200 else { return (response.statusCode, nil) }
        guard response.expectedContentLength <= 1_000_000 else { throw CameraError.message("发现响应过大。") }
        var data = Data()
        for try await byte in stream {
            try Task.checkCancellation()
            guard data.count < 1_000_000 else { throw CameraError.message("发现响应过大。") }
            data.append(byte)
        }
        return (200, try JSONDecoder().decode(JSONValue.self, from: data))
    }
    private func informationURL(_ value: JSONValue, root: URL) -> URL? {
        var candidates: [URL] = []
        func collect(_ value: JSONValue, depth: Int) {
            guard depth < 12 else { return }
            switch value {
            case .object(let fields):
                if fields["get"]?.boolean == true, let link = fields["path"]?.text ?? fields["url"]?.text,
                   let url = URL(string: link, relativeTo: root.appendingPathComponent(""))?.absoluteURL,
                   CameraOrigin(url) == CameraOrigin(root), url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
                   url.path.range(of: "^/ccapi/ver[0-9]+/deviceinformation$", options: .regularExpression) != nil {
                    candidates.append(url)
                }
                for child in fields.values { collect(child, depth: depth + 1) }
            case .array(let values): for child in values { collect(child, depth: depth + 1) }
            default: break
            }
        }
        collect(value, depth: 0)
        return candidates.sorted { $0.path.compare($1.path, options: .numeric) == .orderedDescending }.first
    }
    func inspect(_ root: URL) async -> DiscoveredCCAPIDevice? {
        guard !Task.isCancelled, CameraConnectionManager.shared.reserve(root, for: delegate) else { return nil }
        do {
            let (status, listing) = try await json(root)
            if [401, 403].contains(status) {
                return .init(address: root.absoluteString, name: "需要认证的候选地址", firmware: nil, detail: "尚未确认设备类型；选择后按普通连接流程核对，扫描未发送账号。")
            }
            guard status == 200, let listing, let information = informationURL(listing, root: root) else { return nil }
            let (informationStatus, value) = try await json(information)
            try Task.checkCancellation()
            if [401, 403].contains(informationStatus) {
                return .init(address: root.absoluteString, name: "已发现 CCAPI 目录", firmware: nil, detail: "设备信息需要认证；选择地址后填写机身 CCAPI 账号。")
            }
            guard informationStatus == 200, let name = value?["productname"]?.text, !name.isEmpty else {
                return .init(address: root.absoluteString, name: "已发现 CCAPI 目录", firmware: nil, detail: "未取得完整设备信息；连接时再核对型号与能力。")
            }
            return .init(address: root.absoluteString, name: String(name.prefix(100)), firmware: value?["firmwareversion"]?.text.map { String($0.prefix(100)) },
                         detail: "型号由该地址返回。发现只读取目录与设备信息，机型适配仍以普通连接检查为准。")
        } catch let error as URLError {
            guard !Task.isCancelled else { return nil }
            let certificateErrors: [URLError.Code] = [.serverCertificateUntrusted, .serverCertificateHasUnknownRoot, .serverCertificateHasBadDate, .serverCertificateNotYetValid]
            if root.scheme == "https", certificateErrors.contains(error.code) {
                return .init(address: root.absoluteString, name: "HTTPS 证书需核对的候选地址", firmware: nil, detail: "未确认是相机。发现过程未信任证书；选择后核对机身地址与证书，使用普通配对流程。")
            }
            return nil
        } catch { return nil }
    }
}

@MainActor
private final class CCAPIDiscoveryStore: ObservableObject {
    @Published private(set) var candidates: [DiscoveredCCAPIDevice] = []
    @Published private(set) var searching = false
    @Published private(set) var cancelling = false
    @Published private(set) var completed = 0
    @Published private(set) var total = 0
    @Published private(set) var message: String?
    private var operation: Task<Void, Never>?
    func start(prefix: String, first: String, last: String, port: String, secure: Bool) {
        guard !searching else { return }
        let pieces = prefix.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ".", omittingEmptySubsequences: false)
        let numbers = pieces.compactMap { Int($0) }
        guard pieces.count == 3, numbers.count == 3, numbers.allSatisfy({ (0...255).contains($0) }),
              numbers[0] == 10 || (numbers[0] == 192 && numbers[1] == 168) || (numbers[0] == 172 && (16...31).contains(numbers[1])) || (numbers[0] == 169 && numbers[1] == 254),
              let first = Int(first), let last = Int(last), first >= 1, last <= 254, first <= last,
              let port = Int(port), (1...65535).contains(port) else {
            message = "请输入私有 IPv4 网段前三段、1–254 的起止地址，以及机身显示的端口。"; return
        }
        let subnet = numbers.map(String.init).joined(separator: ".")
        let targets = (first...last).compactMap { host in URL(string: "\(secure ? "https" : "http")://\(subnet).\(host):\(port)/ccapi") }
        candidates = []; completed = 0; total = targets.count; message = nil; searching = true; cancelling = false
        let probe = CCAPIDiscoveryProbe()
        operation = Task {
            defer { searching = false; operation = nil }
            await withTaskGroup(of: DiscoveredCCAPIDevice?.self) { group in
                var next = 0
                for _ in 0..<min(8, targets.count) {
                    let target = targets[next]; next += 1
                    group.addTask { await probe.inspect(target) }
                }
                for await result in group {
                    guard !Task.isCancelled else { group.cancelAll(); break }
                    completed += 1
                    if let result, !candidates.contains(where: { $0.id == result.id }) {
                        candidates.append(result)
                        candidates.sort { $0.address.compare($1.address, options: .numeric) == .orderedAscending }
                    }
                    if next < targets.count {
                        let target = targets[next]; next += 1
                        group.addTask { await probe.inspect(target) }
                    }
                }
            }
            await probe.close()
            message = Task.isCancelled ? "已停止发现，保留已取得的候选地址。" : candidates.isEmpty
                ? "未发现匹配目录。请检查 Wi-Fi、本地网络权限、IP 范围、端口和 HTTP/HTTPS；仍可直接填写机身地址。"
                : "已完成所选范围；选择候选地址后，再由普通连接核对型号、证书和当前能力。"
        }
    }
    func cancel() { guard searching else { return }; cancelling = true; operation?.cancel() }
}

private struct CCAPIDiscoveryPanel: View {
    @ObserveInjection var inject

    let address: String
    let select: (DiscoveredCCAPIDevice) -> Void
    @StateObject private var store = CCAPIDiscoveryStore()
    @State private var prefix = ""
    @State private var first = "1"
    @State private var last = "254"
    @State private var port = "8080"
    @State private var secure = false
    @Environment(\.scenePhase) private var scenePhase
    var body: some View {
        DisclosureGroup("按指定 IP 范围发现 CCAPI") {
            VStack(alignment: .leading, spacing: 14) {
                TextField("网段前三段，例如 192.168.1", text: $prefix).keyboardType(.decimalPad).disabled(store.searching)
                HStack {
                    TextField("起始地址", text: $first).keyboardType(.numberPad)
                    Text("至")
                    TextField("结束地址", text: $last).keyboardType(.numberPad)
                }.disabled(store.searching)
                TextField("CCAPI 端口，以机身为准", text: $port).keyboardType(.numberPad).disabled(store.searching)
                Picker("协议", selection: $secure) { Text("HTTP").tag(false); Text("HTTPS").tag(true) }.pickerStyle(.segmented).disabled(store.searching)
                if !store.searching {
                    Button("开始发现所选范围") { store.start(prefix: prefix, first: first, last: last, port: port, secure: secure) }
                }
                if store.searching {
                    ProgressView(value: Double(store.completed), total: Double(max(1, store.total)))
                    Text("已检查 \(store.completed) / \(store.total) 个地址").font(.caption)
                    Button(store.cancelling ? "正在停止…" : "停止发现") { store.cancel() }.disabled(store.cancelling)
                }
                if let message = store.message { Text(message).font(.caption).foregroundStyle(.secondary) }
                ForEach(store.candidates) { candidate in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(candidate.name).font(.headline)
                        Text(candidate.address).font(.caption.monospaced())
                        if let firmware = candidate.firmware { Text("固件：" + firmware).font(.caption) }
                        Text(candidate.detail).font(.caption).foregroundStyle(.secondary)
                        Button("使用此候选地址") { store.cancel(); select(candidate) }
                    }.padding(.vertical, 6)
                }
                Text("仅在本人可访问的局域网中按所选范围读取 CCAPI；最多 254 个地址、同时 8 项。发现不配对、不发送账号，也不更改机身设置。HTTPS 不会在扫描中跳过证书检查。")
                    .font(.caption).foregroundStyle(.secondary)
            }.padding(.top, 8)
        }
        .task(id: address) {
            guard !store.searching, prefix.isEmpty,
                  let components = URLComponents(string: address.contains("://") ? address : "http://" + address),
                  let host = components.host else { return }
            let pieces = host.split(separator: ".")
            if pieces.count == 4 { prefix = pieces.prefix(3).joined(separator: "."); secure = components.scheme == "https"; port = String(components.port ?? (secure ? 443 : 80)) }
        }
        .onDisappear { store.cancel() }
        .onChange(of: scenePhase) { _, phase in if phase == .background { store.cancel() } }
        .enableInjection()
    }
}
