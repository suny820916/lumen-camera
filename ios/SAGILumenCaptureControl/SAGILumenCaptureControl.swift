import SwiftUI
import WidgetKit

@main
struct SAGILumenCaptureControlBundle: WidgetBundle {
    var body: some Widget {
        SAGILumenCaptureControl()
    }
}

@available(iOSApplicationExtension 18.0, *)
struct SAGILumenCaptureControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.sagisports.lumen.capture-control") {
            ControlWidgetButton(action: SAGILumenCaptureIntent()) {
                Label("SAGI Lumen 抓拍", systemImage: "camera.shutter.button")
            }
        }
        .displayName("SAGI Lumen 抓拍")
        .description("从控制中心、锁屏、操作按钮或 Camera Control 快速进入 SAGI Lumen。")
    }
}
