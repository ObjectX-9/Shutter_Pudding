import SwiftUI
@_exported import Inject

#if DEBUG
import InjectionBundle
#endif

@main
struct R6StyleRemoteApp: App {
    @StateObject private var camera = CameraStore()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            ContentView(camera: camera)
                .tint(.primary)
                .onChange(of: scenePhase, initial: true) { _, phase in
                    if phase == .active {
                        camera.resumeConnection()
                    } else if phase == .background {
                        camera.disconnect(background: true)
                    }
                }
        }
    }
}
