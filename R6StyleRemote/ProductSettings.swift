import SwiftUI
import Security

struct RememberedDevice: Identifiable, Codable {
    let id: String
    var name: String
    var address: String
    var firmware: String?
    var lastConnected: Date
    var hasCredentials: Bool
}

enum AppSecureStorage {
    static func read(_ key: String) -> Data? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: "com.zhuling.R6StyleRemote.credentials",
                                    kSecAttrAccount as String: key, kSecReturnData as String: true,
                                    kSecMatchLimit as String: kSecMatchLimitOne]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else { return nil }
        return result as? Data
    }
    static func write(_ data: Data, key: String) throws {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: "com.zhuling.R6StyleRemote.credentials",
                                    kSecAttrAccount as String: key]
        var status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var item = query; item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw CameraError.message("无法保存安全凭据，请解锁设备后重试。") }
    }
    static func remove(_ key: String) {
        SecItemDelete([kSecClass as String: kSecClassGenericPassword,
                       kSecAttrService as String: "com.zhuling.R6StyleRemote.credentials",
                       kSecAttrAccount as String: key] as CFDictionary)
    }
}

@MainActor
final class DeviceProfiles: ObservableObject {
    static let shared = DeviceProfiles()
    @Published private(set) var devices: [RememberedDevice]
    @Published private(set) var message: String?
    private struct Credential: Codable { let username: String; let password: String }
    init() {
        devices = UserDefaults.standard.data(forKey: "camera.deviceProfiles")
            .flatMap { try? JSONDecoder().decode([RememberedDevice].self, from: $0) } ?? []
    }
    func remember(connection: CameraConnection, name: String, firmware: String?, identifier: String) {
        let address = connection.address.trimmingCharacters(in: .whitespacesAndNewlines)
        var hasCredentials = false
        if connection.rememberCredentials, !connection.username.isEmpty {
            do {
                try AppSecureStorage.write(JSONEncoder().encode(Credential(username: connection.username, password: connection.password)), key: "camera:" + address)
                hasCredentials = true
            } catch { message = error.localizedDescription }
        } else { AppSecureStorage.remove("camera:" + address) }
        devices.removeAll { $0.id == identifier }
        devices.insert(RememberedDevice(id: identifier, name: name, address: address, firmware: firmware, lastConnected: Date(), hasCredentials: hasCredentials), at: 0)
        persist()
    }
    func connection(for address: String) -> CameraConnection? {
        guard let device = devices.first(where: { $0.address == address }) else { return nil }
        if device.hasCredentials {
            guard let data = AppSecureStorage.read("camera:" + address), let credentials = try? JSONDecoder().decode(Credential.self, from: data) else { return nil }
            return CameraConnection(address: address, username: credentials.username, password: credentials.password, rememberCredentials: true)
        }
        return CameraConnection(address: address, username: "", password: "")
    }
    func forget(_ device: RememberedDevice) {
        AppSecureStorage.remove("camera:" + device.address)
        do { try CameraClient.forgetPairing(address: device.address) }
        catch { message = error.localizedDescription; return }
        devices.removeAll { $0.id == device.id }; persist()
        if UserDefaults.standard.string(forKey: "camera.lastSuccessfulAddress") == device.address {
            UserDefaults.standard.removeObject(forKey: "camera.lastSuccessfulAddress")
            UserDefaults.standard.removeObject(forKey: "camera.lastAddress")
            UserDefaults.standard.set(false, forKey: "camera.autoReconnectEnabled")
        }
    }
    private func persist() {
        if let data = try? JSONEncoder().encode(devices) { UserDefaults.standard.set(data, forKey: "camera.deviceProfiles") }
    }
}

struct ProductSettingsView: View {
    @ObserveInjection var inject

    @ObservedObject var camera: CameraStore
    @ObservedObject private var devices = DeviceProfiles.shared
    @AppStorage("privacy.allowDiagnostics") private var diagnostics = false
    @AppStorage("notifications.transferComplete") private var completionNotice = true
    @State private var message: String?
    @State private var diagnosticURL: URL?
    var body: some View {
        Form {
            Section("设备与配对") {
                ForEach(devices.devices) { device in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(device.name).font(.headline)
                        Text(device.address).font(.caption)
                        Text(device.lastConnected.formatted()).font(.caption2)
                        HStack {
                            Button("连接") { if let connection = devices.connection(for: device.address) { camera.connect(connection) } }
                            Button("解除本机配对", role: .destructive) { camera.disconnect(); devices.forget(device) }
                        }.disabled(camera.isBusy)
                    }
                }
                Text("解除配对清除此 App 保存的证书和账号；相机端通信设置在机身管理。")
                if let message = devices.message { Text(message).foregroundStyle(.red) }
            }
            Section("多设备") {
                NavigationLink("USB-C / 外接相机原文件导入") { USBPhotoImportView() }
                NavigationLink("USB 外接视频 / HDMI 采集监看") { ExternalCameraMonitorView() }
                NavigationLink("多机实时监看与分组录像") { MultiCameraMonitorView(primary: camera) }
                NavigationLink("Cinema EOS / XC 独立连接与监看") { XCCameraView() }
                Text("CCAPI、系统 USB 外接视频与 XC 分别适配。各入口显示实际读取能力及验证范围，不由一种连接推导其他连接支持。")
                    .font(.caption)
            }
            Section("能力与适配") {
                NavigationLink("各连接方式的能力与观测记录") { CameraAdapterObservationsView() }
                NavigationLink("查看当前设备功能列表") { DeviceCapabilitiesView(camera: camera) }
                if let date = camera.lastSyncedAt { LabeledContent("最近同步", value: date.formatted()) }
            }
            Section("隐私与权限") {
                Button("打开系统权限设置") { if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) } }
                Text("本地网络用于连接相机；选片使用系统照片选择器；保存到照片库时请求添加权限。外接视频监看单独请求系统摄像头权限，不接入手机内置摄像头或麦克风。")
                Toggle("允许生成不含照片与身份信息的诊断", isOn: $diagnostics)
                Toggle("App 内显示传输完成提示", isOn: $completionNotice)
            }
            Section("缓存与数据") {
                NavigationLink("私有跨设备同步与原文件备份") { UserDataSyncView() }
                Button("清理预览缓存") {
                    do {
                        let directory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
                        for url in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) { try FileManager.default.removeItem(at: url) }
                        URLCache.shared.removeAllCachedResponses(); message = "预览缓存已清理；原片和处理副本保留。"
                    } catch { message = error.localizedDescription }
                }
                NavigationLink("本地素材数据") {
                    List(LocalPhotoLibrary.shared.records) { record in
                        NavigationLink(record.url.lastPathComponent) { LocalPhotoInfoEditor(url: record.url) }
                    }.navigationTitle("素材数据")
                }
            }
            Section("反馈与应用信息") {
                Text("快门布丁 · " + (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""))
                if diagnostics {
                    Button("预览诊断信息") {
                        let text = "机型：\(camera.cameraName ?? "未连接")\n固件：\(camera.firmware ?? "未读取")\n接口数量：\(camera.capabilities.count)\n最近同步：\(camera.lastSyncedAt?.formatted() ?? "无")\n不包含照片、位置、账号、证书、序列号和网络地址。"
                        message = text
                        let url = FileManager.default.temporaryDirectory.appendingPathComponent("快门布丁诊断.txt")
                        do { try text.write(to: url, atomically: true, encoding: .utf8); diagnosticURL = url } catch { message = error.localizedDescription }
                    }
                    if let diagnosticURL { ShareLink(item: diagnosticURL) { Text("主动分享诊断与反馈") } }
                }
                if let message { Text(message).font(.footnote).textSelection(.enabled) }
            }
        }.navigationTitle("设置与设备")
        .enableInjection()
    }
}

extension JSONValue {
    var displayText: String {
        switch self {
        case .string(let value): return value
        case .number(let value): return String(format: "%g", value)
        case .bool(let value): return value ? "是" : "否"
        case .array(let values): return values.map(\.displayText).joined(separator: "、")
        case .object(let values): return values.keys.sorted().map { $0 + ": " + (values[$0]?.displayText ?? "") }.joined(separator: " · ")
        case .null: return "未读取"
        }
    }
}

struct CameraAdapterObservation: Identifiable, Codable {
    let id: String
    let name: String
    let model: String?
    let firmware: String?
    let connection: String
    let date: Date
    let result: String
    let detail: String
    let features: [String]
}

@MainActor
final class CameraAdapterObservations: ObservableObject {
    static let shared = CameraAdapterObservations()
    @Published private(set) var items: [CameraAdapterObservation]
    @Published private(set) var error: String?
    private let file: URL
    init() {
        file = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("camera-adapter-observations.json")
        items = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([CameraAdapterObservation].self, from: $0) } ?? []
    }
    func save(_ observation: CameraAdapterObservation) {
        let previous = items
        items.removeAll { $0.id == observation.id }; items.insert(observation, at: 0)
        do { try JSONEncoder().encode(items).write(to: file, options: .atomic); error = nil }
        catch { items = previous; self.error = "连接观测记录未保存：" + error.localizedDescription }
    }
}

struct CameraAdapterObservationsView: View {
    @ObserveInjection var inject

    @ObservedObject private var library = CameraAdapterObservations.shared
    var body: some View {
        List {
            Section {
                Text("按设备与连接方式保留最近一次观测。设备返回能力、一次操作读回和独立机型验收分别理解；这里的观测不代表该型号、全部固件或所有模式都已验证。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            ForEach(library.items) { item in
                Section(item.name) {
                    LabeledContent("设备 / 输入型号", value: item.model ?? "未读取")
                    LabeledContent("固件", value: item.firmware ?? "未读取")
                    LabeledContent("连接方式", value: item.connection)
                    LabeledContent("观测时间", value: item.date.formatted())
                    LabeledContent("最近结果", value: item.result)
                    Text(item.detail).font(.footnote)
                    if !item.features.isEmpty {
                        DisclosureGroup("当前返回或观测到的能力") { ForEach(item.features, id: \.self) { Text($0).font(.caption) } }
                    }
                    Text("来源：系统或设备响应；未进行独立验收。").font(.caption).foregroundStyle(.secondary)
                }
            }
            if library.items.isEmpty { ContentUnavailableView("尚无连接观测", systemImage: "camera.metering.unknown", description: Text("实际连接设备并读取状态或接收画面后记录。")) }
            if let error = library.error { Text(error).font(.footnote).foregroundStyle(.red) }
        }.navigationTitle("连接能力与观测")
        .enableInjection()
    }
}

struct DeviceCapabilitiesView: View {
    @ObserveInjection var inject

    @ObservedObject var camera: CameraStore
    private var mode: String {
        ["shooting/settings/shootingmodedial", "shooting/settings/shootingmode", "shooting/settings/shootingmodedial/movie"].compactMap {
            camera.telemetry[$0]?["value"]?.displayText
        }.filter { !$0.isEmpty && $0 != "null" }.joined(separator: " · ")
    }
    var body: some View {
        Form {
            Section("本次设备与模式") {
                LabeledContent("型号", value: camera.cameraName ?? "未连接")
                LabeledContent("固件", value: camera.firmware ?? "未读取")
                LabeledContent("模式（设备返回）", value: mode.isEmpty ? "未取得" : mode)
                if let date = camera.lastSyncedAt { LabeledContent("读取时间", value: date.formatted()) }
                if camera.isConnected {
                    Button("重新读取当前模式能力") { camera.refresh() }.disabled(camera.isBusy)
                } else { Button("连接相机") { PhotographyNavigation.open("connection") } }
                Text("支持表示当前已读能力允许本客户端操作；目录声明、当前值读取和实际操作记录分别呈现。机身切换模式后请重新读取。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("可调整参数") {
                ForEach(CameraParameter.allCases) { parameter in
                    let state = parameterState(parameter)
                    capabilityRow(parameter.title, status: state.0, detail: state.1)
                }
            }
            Section("拍摄、取景与素材") {
                command("实时取景", resources: ["shooting/liveview"], requireRead: false)
                command("取景画面接收", resources: ["shooting/liveview/flipdetail", "shooting/liveview/flip"], requireRead: true)
                command("遥控快门", resources: ["shooting/control/shutterbutton"], requireRead: false)
                command("自动对焦指令", resources: ["shooting/control/af"], requireRead: false)
                command("点击对焦位置", resources: ["shooting/liveview/afframeposition"], requireRead: false)
                command("录像开始与停止", resources: ["shooting/control/recbutton"], requireRead: false)
                command("相机素材", resources: ["contents"], requireRead: true)
                command("素材与录制状态事件", resources: ["event/polling"], requireRead: true)
            }
            Section("接口原始目录") {
                DisclosureGroup("全部 \(camera.capabilities.count) 项资源") {
                    ForEach(camera.capabilities) { item in
                        VStack(alignment: .leading, spacing: 5) {
                            Text(item.id).font(.caption.monospaced())
                            Text([item.canRead ? "读取" : nil, item.canWrite ? "写入" : nil, item.canExecute ? "执行" : nil].compactMap { $0 }.joined(separator: " / "))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }.navigationTitle("设备功能与限制")
        .enableInjection()
    }
    private func parameterState(_ parameter: CameraParameter) -> (String, String) {
        guard camera.isConnected else { return ("未验证", "连接后读取当前设备能力。") }
        guard let endpoint = camera.capabilities.first(where: { $0.id == parameter.resource }) else { return ("不可用", "此设备目录未提供对应资源。") }
        guard let setting = camera.snapshot?.setting(for: parameter) else { return ("未验证", "目录已提供资源，但本次未取得有效的当前值与范围。") }
        let current = "当前值：" + parameter.label(for: setting.value)
        guard endpoint.canWrite else { return ("受限", current + "；设备目录只开放读取。") }
        if parameter == .temperature, camera.snapshot?.whiteBalance.value.text != "colortemp" {
            return ("受限", current + "；需先主动切换到 K 白平衡，不会自动改变模式。")
        }
        let options = setting.selectableValues
        guard options.contains(where: { $0 != setting.value }) || setting.hasEditableComponents else {
            return ("受限", current + "；当前模式未提供可切换选项，或此结构尚无参数编辑器。")
        }
        return ("支持", current + (setting.hasEditableComponents ? "；机身已返回各坐标的范围与步长，提交时仍检查并读回。" : "；本次返回 \(options.count) 个可选值，提交时仍检查并读回。"))
    }
    @ViewBuilder private func command(_ title: String, resources: [String], requireRead: Bool) -> some View {
        if !camera.isConnected { capabilityRow(title, status: "未验证", detail: "连接后读取设备目录。") }
        else {
            let present = camera.capabilities.filter { resources.contains($0.id) }
            let available = present.contains { requireRead ? $0.canRead : ($0.canExecute || $0.canWrite) }
            capabilityRow(title, status: available ? "未验证" : "不可用", detail: available
                ? "设备目录已开放；该项仍受机身模式、镜头及忙碌状态限制。实际执行结果在对应操作页显示，不由目录认定实测通过。"
                : "本次目录未开放本客户端所需的方法。")
        }
    }
    private func capabilityRow(_ title: String, status: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack { Text(title).font(.headline); Spacer(); Text(status).font(.caption.weight(.semibold)) }
            Text(detail).font(.caption).foregroundStyle(.secondary)
        }.padding(.vertical, 3)
    }
}
