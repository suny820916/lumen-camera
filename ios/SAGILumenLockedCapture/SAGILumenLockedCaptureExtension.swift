import LockedCameraCapture
import SwiftUI
import UIKit
import UniformTypeIdentifiers

@main
struct SAGILumenLockedCaptureExtension: LockedCameraCaptureExtension {
    var body: some LockedCameraCaptureExtensionScene {
        LockedCameraCaptureUIScene { session in
            SAGILumenLockedCaptureView(session: session)
        }
    }
}

private struct SAGILumenLockedCaptureView: View {
    let session: LockedCameraCaptureSession

    var body: some View {
        ZStack(alignment: .top) {
            LockedImagePicker(session: session)
                .ignoresSafeArea()

            HStack(spacing: 8) {
                Image(systemName: "camera.shutter.button.fill")
                Text("SAGI LUMEN · 抓拍")
                    .font(.system(size: 13, weight: .semibold))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(.black.opacity(0.58), in: Capsule())
            .padding(.top, 10)
        }
        .background(Color.black)
    }
}

private struct LockedImagePicker: UIViewControllerRepresentable {
    let session: LockedCameraCaptureSession

    func makeCoordinator() -> Coordinator {
        Coordinator(session: session)
    }

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.cameraDevice = .rear
        picker.mediaTypes = [UTType.image.identifier, UTType.movie.identifier]
        picker.videoQuality = .typeHigh
        picker.allowsEditing = false
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

    final class Coordinator: NSObject, UINavigationControllerDelegate, UIImagePickerControllerDelegate {
        private let session: LockedCameraCaptureSession

        init(session: LockedCameraCaptureSession) {
            self.session = session
        }

        func imagePickerController(
            _ picker: UIImagePickerController,
            didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
        ) {
            do {
                if let image = info[.originalImage] as? UIImage,
                   let data = image.jpegData(compressionQuality: 1.0) {
                    let url = session.sessionContentURL
                        .appendingPathComponent("SAGI-Lumen-\(UUID().uuidString).jpg")
                    try data.write(to: url, options: .atomic)
                } else if let source = info[.mediaURL] as? URL {
                    let ext = source.pathExtension.isEmpty ? "mov" : source.pathExtension
                    let dest = session.sessionContentURL
                        .appendingPathComponent("SAGI-Lumen-\(UUID().uuidString).\(ext)")
                    try FileManager.default.copyItem(at: source, to: dest)
                }
            } catch {
                // Keep the capture experience alive even if a single write fails.
            }
            picker.dismiss(animated: false)
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            picker.dismiss(animated: false)
        }
    }
}
