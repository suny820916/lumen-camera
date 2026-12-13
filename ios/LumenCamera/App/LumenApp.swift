import SwiftUI

@main
struct LumenApp: App {
    @StateObject private var vm = CameraViewModel()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            CameraScreen(vm: vm, motion: vm.motion)
                .preferredColorScheme(.dark)
                .task {
                    await vm.start()
                    applyPendingHardwareLaunch()
                }
                .onReceive(NotificationCenter.default.publisher(for: SAGILumenHardwareLaunch.requestedNotification)) { _ in
                    applyPendingHardwareLaunch()
                }
                .onChange(of: phase) { _, p in
                    switch p {
                    case .active: vm.onActive()
                    case .background: vm.onBackground()
                    default: break
                    }
                }
        }
    }

    @MainActor
    private func applyPendingHardwareLaunch() {
        guard vm.ready else { return }
        guard SAGILumenHardwareLaunch.consumePendingMode() == SAGILumenHardwareLaunch.sportsPhotoMode else { return }
        vm.setMode(.sportsPhoto)
    }
}
