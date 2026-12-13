import AppIntents
import AVFoundation
import Foundation

enum SAGILumenHardwareLaunch {
    static let pendingModeKey = "com.sagisports.lumen.hardwareLaunch.pendingMode"
    static let sportsPhotoMode = "sportsPhoto"
    static let requestedNotification = Notification.Name("com.sagisports.lumen.hardwareLaunch.requested")

    static func requestSportsPhoto() {
        UserDefaults.standard.set(sportsPhotoMode, forKey: pendingModeKey)
        NotificationCenter.default.post(name: requestedNotification, object: nil)
    }

    static func consumePendingMode() -> String? {
        let mode = UserDefaults.standard.string(forKey: pendingModeKey)
        if mode != nil {
            UserDefaults.standard.removeObject(forKey: pendingModeKey)
        }
        return mode
    }
}

@available(iOS 18.0, *)
struct SAGILumenCaptureIntent: CameraCaptureIntent {
    struct CaptureContext: Codable, Sendable {
        var mode: String = SAGILumenHardwareLaunch.sportsPhotoMode
    }

    typealias AppContext = CaptureContext

    static let title: LocalizedStringResource = "SAGI Lumen 抓拍"
    static let description = IntentDescription("从实体键、控制中心或锁屏快速打开 SAGI Lumen 抓拍。")

    @MainActor
    func perform() async throws -> some IntentResult {
        SAGILumenHardwareLaunch.requestSportsPhoto()
        return .result()
    }
}
