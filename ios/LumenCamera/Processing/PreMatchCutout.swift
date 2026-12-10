import Foundation
import CoreImage
import CoreVideo
import ImageIO
import UniformTypeIdentifiers
import Vision

/// SAGI V0.7.1 PRE-MATCH player cutout + standardizer.
///
/// The original photo is never modified. This processor creates a second,
/// transparent PNG using Apple's on-device Vision person segmentation, then
/// standardizes the player onto a fixed 1080x1920 transparent canvas for SAGI
/// PRE-MATCH / vMix. The original photo is still saved separately and untouched.
enum PreMatchCutout {
    private static let ciContext = CIContext(options: [.cacheIntermediates: false])

    // SAGI player-card master canvas. Portrait 9:16 keeps one standard asset for
    // PRE-MATCH, vMix graphics and later social/video reuse.
    private static let canvasSize = CGSize(width: 1080, height: 1920)
    private static let targetWidthRatio: CGFloat = 0.82
    private static let targetHeightRatio: CGFloat = 0.88
    private static let bottomMarginRatio: CGFloat = 0.05

    enum CutoutError: LocalizedError {
        case invalidImage
        case noPerson
        case renderFailed
        case encodeFailed

        var errorDescription: String? {
            switch self {
            case .invalidImage: return "无法读取阵容照片"
            case .noPerson: return "未识别到球员"
            case .renderFailed: return "球员抠图渲染失败"
            case .encodeFailed: return "透明 PNG 编码失败"
            }
        }
    }

    /// Runs Vision away from the main actor, then saves the transparent PNG in Files.
    static func generateAndSave(from encodedPhoto: Data) async -> Result<URL, Error> {
        await Task.detached(priority: .userInitiated) {
            do {
                let png = try renderTransparentPNG(from: encodedPhoto)
                let url = try saveToFiles(png)
                return .success(url)
            } catch {
                return .failure(error)
            }
        }.value
    }

    private static func renderTransparentPNG(from data: Data) throws -> Data {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw CutoutError.invalidImage
        }

        let orientation = exifOrientation(from: source)

        // PRE-MATCH is a one-player-at-a-time workflow, so semantic person
        // segmentation is the safest first production step: it works fully on-device,
        // preserves hair/kit edges well, and has been available since iOS 15.
        let request = VNGeneratePersonSegmentationRequest()
        request.qualityLevel = .accurate
        request.outputPixelFormat = kCVPixelFormatType_OneComponent8

        // Human rectangle is used only for geometry: it gives us a stable body box
        // for consistent player scale/position. Segmentation still provides the pixels.
        let humanRequest = VNDetectHumanRectanglesRequest()
        humanRequest.upperBodyOnly = false

        let handler = VNImageRequestHandler(cgImage: cgImage, orientation: orientation, options: [:])
        try handler.perform([request, humanRequest])

        guard let observation = request.results?.first else {
            throw CutoutError.noPerson
        }

        // Vision's segmentation mask is lower resolution than the source. Match Apple's
        // recommended composition path: orient the source, scale the mask to the source
        // extent, then blend against a transparent background.
        var original = CIImage(cgImage: cgImage).oriented(orientation)
        let e = original.extent
        original = original.transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY))

        var mask = CIImage(cvPixelBuffer: observation.pixelBuffer)
        let scaleX = original.extent.width / max(mask.extent.width, 1)
        let scaleY = original.extent.height / max(mask.extent.height, 1)
        mask = mask
            .transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))
            .cropped(to: original.extent)

        let transparent = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0))
            .cropped(to: original.extent)

        let cutout = original.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: transparent,
            kCIInputMaskImageKey: mask,
        ])

        let standardized = standardize(
            cutout: cutout,
            human: humanRequest.results?.max(by: {
                $0.boundingBox.width * $0.boundingBox.height < $1.boundingBox.width * $1.boundingBox.height
            })?.boundingBox,
            sourceExtent: original.extent
        )

        guard let rendered = ciContext.createCGImage(
            standardized,
            from: CGRect(origin: .zero, size: canvasSize)
        ) else {
            throw CutoutError.renderFailed
        }

        let out = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            out,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            throw CutoutError.encodeFailed
        }

        CGImageDestinationAddImage(destination, rendered, [
            kCGImagePropertyOrientation as String: 1
        ] as CFDictionary)

        guard CGImageDestinationFinalize(destination) else {
            throw CutoutError.encodeFailed
        }

        return out as Data
    }

    /// Fits the detected player onto the fixed SAGI transparent canvas without
    /// stretching. The player is horizontally centered and bottom-aligned so a batch
    /// of different players drops into the same vMix card without manual resizing.
    private static func standardize(
        cutout: CIImage,
        human normalizedBox: CGRect?,
        sourceExtent: CGRect
    ) -> CIImage {
        let sourceBox: CGRect
        if let normalizedBox, normalizedBox.width > 0.02, normalizedBox.height > 0.02 {
            sourceBox = CGRect(
                x: normalizedBox.minX * sourceExtent.width,
                y: normalizedBox.minY * sourceExtent.height,
                width: normalizedBox.width * sourceExtent.width,
                height: normalizedBox.height * sourceExtent.height
            )
        } else {
            // Safe fallback: never fail the capture just because body detection missed.
            sourceBox = sourceExtent
        }

        let maxPlayerWidth = canvasSize.width * targetWidthRatio
        let maxPlayerHeight = canvasSize.height * targetHeightRatio
        let scale = min(maxPlayerWidth / max(sourceBox.width, 1),
                        maxPlayerHeight / max(sourceBox.height, 1))

        let scaledBox = CGRect(
            x: sourceBox.minX * scale,
            y: sourceBox.minY * scale,
            width: sourceBox.width * scale,
            height: sourceBox.height * scale
        )

        let desiredCenterX = canvasSize.width / 2
        let desiredBottom = canvasSize.height * bottomMarginRatio
        let dx = desiredCenterX - scaledBox.midX
        let dy = desiredBottom - scaledBox.minY

        let placed = cutout
            .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            .transformed(by: CGAffineTransform(translationX: dx, y: dy))

        let canvas = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0))
            .cropped(to: CGRect(origin: .zero, size: canvasSize))

        return placed
            .composited(over: canvas)
            .cropped(to: CGRect(origin: .zero, size: canvasSize))
    }

    private static func exifOrientation(from source: CGImageSource) -> CGImagePropertyOrientation {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let number = properties[kCGImagePropertyOrientation] as? NSNumber,
              let orientation = CGImagePropertyOrientation(rawValue: number.uint32Value) else {
            return .up
        }
        return orientation
    }

    private static func saveToFiles(_ png: Data) throws -> URL {
        guard let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
            throw CutoutError.encodeFailed
        }

        let directory = documents.appendingPathComponent("PRE-MATCH Cutouts", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss-SSS"
        let stamp = formatter.string(from: Date())
        let suffix = UUID().uuidString.prefix(6)
        let url = directory.appendingPathComponent("PREMATCH-PLAYER-STD-\(stamp)-\(suffix).png")
        try png.write(to: url, options: .atomic)
        return url
    }
}
