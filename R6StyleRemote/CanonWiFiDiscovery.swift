import SwiftUI
import Network

struct CanonWiFiCandidate: Identifiable {
    let id: String
    let name: String
    let endpoint: NWEndpoint
}

@MainActor
final class CanonWiFiDiscovery: ObservableObject {
    @Published private(set) var cameras: [CanonWiFiCandidate] = []
    @Published private(set) var searching = false
    @Published private(set) var message = "在机身选择「连接至 EOS Utility」并添加设备，让手机加入相机热点或同一局域网。"
    private var browser: NWBrowser?
    private var deadline: Task<Void, Never>?
    private var generation = UUID()

    func start() {
        stop(); cameras = []; searching = true
        let ticket = generation
        let parameters = NWParameters.tcp
        parameters.prohibitedInterfaceTypes = [.cellular]
        let discovery = NWBrowser(for: .bonjour(type: "_ptp._tcp", domain: nil), using: parameters)
        browser = discovery
        message = "正在发现局域网相机；首次使用请允许「本地网络」权限。"
        discovery.browseResultsChangedHandler = { [weak self] results, _ in
            Task { @MainActor in
                guard let self, self.generation == ticket else { return }
                self.cameras = results.compactMap { result in
                    guard case .service(let name, let type, let domain, _) = result.endpoint else { return nil }
                    return CanonWiFiCandidate(id: name + "." + type + "." + domain,
                                              name: String(name.prefix(120)), endpoint: result.endpoint)
                }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
                self.message = self.cameras.isEmpty ? "等待机身发布配对服务，请保持相机在添加设备界面。" : "已发现相机候选。选择你的 R6 二代，再在机身确认配对；型号会在连接后核对。"
            }
        }
        discovery.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in
                guard let self, self.generation == ticket else { return }
                if case .failed(let error) = state {
                    self.stop(); self.message = "无法发现相机：\(error.localizedDescription)。请检查本地网络权限和 Wi-Fi。"
                }
            }
        }
        discovery.start(queue: .main)
        deadline = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(30)) } catch { return }
            guard let self, self.generation == ticket else { return }
            let found = !self.cameras.isEmpty
            self.stop()
            if !found { self.message = "尚未发现相机。请使用「连接至 EOS Utility」而非 CCAPI 或「连接至手机」，并确认手机和相机在同一网络后重试。" }
        }
    }

    func stop() {
        generation = UUID(); deadline?.cancel(); deadline = nil
        browser?.cancel(); browser = nil; searching = false
    }
}
