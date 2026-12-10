import AVKit
import ImageIO
import Photos
import SwiftUI
import UIKit

/// Async PhotoKit loading used by the gallery and the shutter thumbnail.
enum GalleryImages {
    static func image(_ a: PHAsset, side: CGFloat, exact: Bool = false) async -> UIImage? {
        await withCheckedContinuation { (cont: CheckedContinuation<UIImage?, Never>) in
            let o = PHImageRequestOptions()
            o.deliveryMode = .highQualityFormat   // exactly one callback
            o.resizeMode = exact ? .exact : .fast
            o.isNetworkAccessAllowed = true
            PHImageManager.default().requestImage(for: a, targetSize: CGSize(width: side, height: side),
                                                  contentMode: .aspectFit, options: o) { img, _ in
                cont.resume(returning: img)
            }
        }
    }

    static func playerItem(_ a: PHAsset) async -> AVPlayerItem? {
        await withCheckedContinuation { (cont: CheckedContinuation<AVPlayerItem?, Never>) in
            let o = PHVideoRequestOptions()
            o.isNetworkAccessAllowed = true
            o.deliveryMode = .automatic
            PHImageManager.default().requestPlayerItem(forVideo: a, options: o) { item, _ in cont.resume(returning: item) }
        }
    }

    static func videoURL(_ a: PHAsset) async -> URL? {
        await withCheckedContinuation { (cont: CheckedContinuation<URL?, Never>) in
            let o = PHVideoRequestOptions()
            o.isNetworkAccessAllowed = true
            o.version = .original
            PHImageManager.default().requestAVAsset(forVideo: a, options: o) { asset, _, _ in
                cont.resume(returning: (asset as? AVURLAsset)?.url)
            }
        }
    }

    /// Capture details read from the file's EXIF.
    static func details(_ a: PHAsset) async -> [(String, String)] {
        var rows: [(String, String)] = []
        let f = DateFormatter()
        f.dateStyle = .full
        f.timeStyle = .short
        if let d = a.creationDate { rows.append(("Taken", f.string(from: d))) }
        let res = PHAssetResource.assetResources(for: a)
        if let name = res.first?.originalFilename { rows.append(("File", name)) }
        let mp = Double(a.pixelWidth * a.pixelHeight) / 1e6
        rows.append(("Size", String(format: "%d × %d  ·  %.1f MP", a.pixelWidth, a.pixelHeight, mp)))
        if res.contains(where: { $0.type == .alternatePhoto }) { rows.append(("RAW", "DNG kept with this photo")) }
        if a.mediaType == .video {
            rows.append(("Length", Format.timecode(Int(a.duration.rounded()))))
            return rows
        }
        let data: Data? = await withCheckedContinuation { cont in
            let o = PHImageRequestOptions()
            o.isNetworkAccessAllowed = true
            o.version = .current
            PHImageManager.default().requestImageDataAndOrientation(for: a, options: o) { d, _, _, _ in cont.resume(returning: d) }
        }
        guard let data, let src = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [String: Any] else { return rows }
        let exif = props[kCGImagePropertyExifDictionary as String] as? [String: Any] ?? [:]
        let tiff = props[kCGImagePropertyTIFFDictionary as String] as? [String: Any] ?? [:]
        if let lens = exif[kCGImagePropertyExifLensModel as String] as? String { rows.append(("Lens", lens)) }
        var exposure: [String] = []
        if let iso = (exif[kCGImagePropertyExifISOSpeedRatings as String] as? [Int])?.first { exposure.append("ISO \(iso)") }
        if let t = exif[kCGImagePropertyExifExposureTime as String] as? Double { exposure.append(Format.shutter(t)) }
        if let n = exif[kCGImagePropertyExifFNumber as String] as? Double { exposure.append(String(format: "ƒ%.1f", n)) }
        if let fl = exif[kCGImagePropertyExifFocalLenIn35mmFilm as String] as? Int { exposure.append("\(fl) mm") }
        if !exposure.isEmpty { rows.append(("Exposure", exposure.joined(separator: "  ·  "))) }
        if let sw = tiff[kCGImagePropertyTIFFSoftware as String] as? String { rows.append(("Processed by", sw)) }
        if let c = exif[kCGImagePropertyExifUserComment as String] as? String, !c.isEmpty { rows.append(("Notes", c)) }
        return rows
    }
}

/// In-app viewer for Lumen's own captures: swipe between them, pinch / double-tap to zoom,
/// swipe down to close, play videos, share, read capture details, delete.
struct GalleryView: View {
    let onClose: () -> Void
    let onChanged: () -> Void

    @State private var assets: [PHAsset] = []          // oldest first, newest last (swipe right = older)
    @State private var selection: String?
    @State private var grid = false
    @State private var chrome = true
    @State private var status: PHAuthorizationStatus = .notDetermined
    @State private var loaded = false
    @State private var details: [(String, String)]?
    @State private var share: [Any]?
    @State private var dismissOffset: CGFloat = 0

    private var current: PHAsset? { assets.first { $0.localIdentifier == selection } }

    var body: some View {
        ZStack {
            Color.black.opacity(1 - min(0.6, Double(dismissOffset / 600))).ignoresSafeArea()
            if !loaded {
                ProgressView().tint(.white)
            } else if status == .denied || status == .restricted {
                EmptyState(symbol: "photo.on.rectangle.angled", title: "Photo access is off",
                           text: "Lumen saves to your library either way. To see your captures here, allow access in Settings (Limited Access is enough).",
                           action: ("Open Settings", {
                               if let u = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(u) }
                           }))
            } else if assets.isEmpty {
                EmptyState(symbol: "camera", title: "No captures yet", text: "Photos and videos you take with Lumen appear here.", action: nil)
            } else if grid {
                gridView.transition(.opacity)
            } else {
                pager.transition(.opacity)
            }
            VStack(spacing: 0) {
                topBar
                Spacer()
                if !grid, current != nil { bottomBar }
            }
            .opacity(chrome || grid || assets.isEmpty ? 1 : 0)
            .animation(Motion.fade, value: chrome)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("Gallery screen")
        .statusBarHidden()
        .task { await load() }
        .sheet(isPresented: Binding(get: { details != nil }, set: { if !$0 { details = nil } })) {
            DetailsSheet(rows: details ?? []) { details = nil }
                .presentationDetents([.medium, .large])
                .presentationBackground(LumenColors.surface)
                .preferredColorScheme(.dark)
        }
        .sheet(isPresented: Binding(get: { share != nil }, set: { if !$0 { share = nil } })) {
            ShareSheet(items: share ?? []).ignoresSafeArea()
        }
    }

    private func load() async {
        status = await LumenAssets.authorize()
        if status == .authorized || status == .limited {
            await LumenAssets.seedForUITestIfAsked()
            let list = await Task.detached(priority: .userInitiated) { LumenAssets.fetch() }.value
            assets = list.reversed()
            if selection == nil || current == nil { selection = assets.last?.localIdentifier }
        }
        loaded = true
    }

    // ---- full-screen pager --------------------------------------------------------------------
    private var pager: some View {
        TabView(selection: $selection) {
            ForEach(assets, id: \.localIdentifier) { a in
                GalleryPage(asset: a, onTap: { withAnimation(Motion.fade) { chrome.toggle() } },
                            onDismissDrag: { dismissOffset = max(0, $0) },
                            onDismiss: onClose)
                    .tag(Optional(a.localIdentifier))
                    .ignoresSafeArea()
            }
        }
        .tabViewStyle(.page(indexDisplayMode: .never))
        .ignoresSafeArea()
        .offset(y: dismissOffset)
        .scaleEffect(1 - min(0.15, dismissOffset / 2000))
        .onChange(of: selection) { _, _ in Haptics.tick() }
    }

    // ---- grid ------------------------------------------------------------------------------------
    private var gridView: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 96, maximum: 180), spacing: 2)], spacing: 2) {
                    ForEach(Array(assets.reversed().enumerated()), id: \.element.localIdentifier) { i, a in
                        GridCell(asset: a)
                            .id(a.localIdentifier)
                            .accessibilityElement()
                            .accessibilityLabel("Item \(i + 1)")
                            .accessibilityAddTraits(.isButton)
                            .onTapGesture {
                                Haptics.tap()
                                selection = a.localIdentifier
                                withAnimation(Motion.standard) { grid = false; chrome = true }
                            }
                    }
                }
                .padding(.top, 60)
            }
            .onAppear { if let s = selection { proxy.scrollTo(s, anchor: .center) } }
        }
    }

    // ---- chrome -----------------------------------------------------------------------------------
    private var topBar: some View {
        HStack {
            Button { Haptics.tap(); onClose() } label: {
                Image(systemName: "xmark").font(.system(size: 17, weight: .semibold))
                    .frame(width: 44, height: 44).background(Circle().fill(Color.black.opacity(0.45))).background(.ultraThinMaterial, in: Circle())
            }
            .accessibilityLabel("Close gallery")
            Spacer()
            VStack(spacing: 1) {
                if grid {
                    Text("\(assets.count) captures").font(LumenType.headline).overlayShadow()
                } else if let a = current {
                    Text(a.creationDate.map { $0.formatted(date: .abbreviated, time: .omitted) } ?? "").font(LumenType.headline)
                        .overlayShadow()
                    Text(a.creationDate.map { $0.formatted(date: .omitted, time: .shortened) } ?? "")
                        .font(LumenType.caption).foregroundStyle(.white.opacity(0.85)).overlayShadow()
                }
            }
            Spacer()
            Button {
                Haptics.tap()
                withAnimation(Motion.standard) { grid.toggle() }
            } label: {
                Image(systemName: grid ? "rectangle" : "square.grid.3x3").font(.system(size: 17, weight: .semibold))
                    .frame(width: 44, height: 44).background(Circle().fill(Color.black.opacity(0.45))).background(.ultraThinMaterial, in: Circle())
            }
            .accessibilityLabel(grid ? "Single item" : "All captures")
            .opacity(assets.isEmpty ? 0 : 1)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }

    private var bottomBar: some View {
        HStack(spacing: 0) {
            barButton("square.and.arrow.up", "Share") {
                guard let a = current else { return }
                Task {
                    if a.mediaType == .video {
                        if let u = await GalleryImages.videoURL(a) { share = [u] }
                    } else if let img = await GalleryImages.image(a, side: 4096) {
                        share = [img]
                    }
                }
            }
            Spacer()
            barButton("info.circle", "Details") {
                guard let a = current else { return }
                Task { details = await GalleryImages.details(a) }
            }
            Spacer()
            barButton("trash", "Delete") { delete() }
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 10)
        .background(Capsule().fill(Color.black.opacity(0.45)))
        .background(.ultraThinMaterial, in: Capsule())
        .frame(maxWidth: 520)
        .padding(.horizontal, 24)
        .padding(.bottom, 12)
    }

    private func barButton(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button { Haptics.tap(); action() } label: {
            Image(systemName: symbol).font(.system(size: 20)).foregroundStyle(label == "Delete" ? LumenColors.destructive : .white)
                .frame(width: 48, height: 40)
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel(label)
    }

    /// iOS asks the user to confirm; nothing is removed without that.
    private func delete() {
        guard let a = current else { return }
        let id = a.localIdentifier
        let idx = assets.firstIndex { $0.localIdentifier == id } ?? 0
        PHPhotoLibrary.shared().performChanges({
            PHAssetChangeRequest.deleteAssets([a] as NSArray)
        }) { ok, _ in
            guard ok else { return }
            Task { @MainActor in
                Haptics.heavy()
                LumenAssets.remove([id])
                withAnimation(Motion.standard) {
                    assets.removeAll { $0.localIdentifier == id }
                    selection = assets.isEmpty ? nil : assets[max(0, min(idx, assets.count - 1))].localIdentifier
                }
                onChanged()
            }
        }
    }
}

private struct EmptyState: View {
    let symbol: String
    let title: String
    let text: String
    let action: (String, () -> Void)?

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: symbol).font(.system(size: 44, weight: .light)).foregroundStyle(LumenColors.textDim)
            Text(title).font(LumenType.title).foregroundStyle(.white)
            Text(text).font(LumenType.subhead).foregroundStyle(LumenColors.textDim).multilineTextAlignment(.center)
            if let action {
                Button(action.0, action: action.1)
                    .font(LumenType.headline).foregroundStyle(.black)
                    .padding(.horizontal, 20).padding(.vertical, 10)
                    .background(LumenColors.accent, in: Capsule())
                    .padding(.top, 6)
            }
        }
        .padding(40)
    }
}

private private struct SportsBestBadge: View {
    let label: String

    var body: some View {
        Text(label)
            .font(.system(size: 10, weight: .heavy))
            .kerning(0.5)
            .foregroundStyle(label == "BEST" ? Color.black : Color.white)
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .background(Capsule().fill(label == "BEST" ? LumenColors.accent : Color.black.opacity(0.62)))
            .overlay(Capsule().stroke(.white.opacity(label == "BEST" ? 0 : 0.7), lineWidth: 1))
            .shadow(color: .black.opacity(0.35), radius: 2)
    }
}

struct GridCell: View {
    let asset: PHAsset
    @State private var img: UIImage?

    var body: some View {
        Color(white: 0.1)
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let img { Image(uiImage: img).resizable().scaledToFill() }
            }
            .clipped()
            .overlay(alignment: .topLeading) {
                if let badge = SportsBestStore.badge(for: asset.localIdentifier) {
                    SportsBestBadge(label: badge).padding(6)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if asset.mediaType == .video {
                    Text(Format.timecode(Int(asset.duration.rounded())).replacingOccurrences(of: "00:", with: ""))
                        .font(LumenType.controlSmall).foregroundStyle(.white).overlayShadow().padding(5)
                }
            }
            .task(id: asset.localIdentifier) { img = await GalleryImages.image(asset, side: 360) }
    }
}

/// One item: a zoomable photo or a video player.
private struct GalleryPage: View {
    let asset: PHAsset
    let onTap: () -> Void
    let onDismissDrag: (CGFloat) -> Void
    let onDismiss: () -> Void
    @State private var image: UIImage?
    @State private var player: AVPlayer?

    var body: some View {
        Group {
            if asset.mediaType == .video {
                ZStack {
                    if let player {
                        VideoPlayer(player: player)
                    } else if let image {
                        Image(uiImage: image).resizable().scaledToFit()
                    }
                }
                .task(id: asset.localIdentifier) {
                    image = await GalleryImages.image(asset, side: 1024)
                    if let item = await GalleryImages.playerItem(asset) { player = AVPlayer(playerItem: item) }
                }
                .onDisappear { player?.pause() }
            } else {
                ZoomableImage(image: image, onTap: onTap, onDismissDrag: onDismissDrag, onDismiss: onDismiss)
                    .task(id: asset.localIdentifier) {
                        image = await GalleryImages.image(asset, side: 1200)
                        if let full = await GalleryImages.image(asset, side: 4096) { image = full }
                    }
            }
        }
        .background(Color.clear)
        .overlay(alignment: .topLeading) {
            if let badge = SportsBestStore.badge(for: asset.localIdentifier) {
                SportsBestBadge(label: badge)
                    .padding(.leading, 18)
                    .padding(.top, 74)
            }
        }
    }
}

/// UIScrollView-based zoom (pinch, double-tap) with swipe-down-to-close at 1×.
private struct ZoomableImage: UIViewRepresentable {
    let image: UIImage?
    let onTap: () -> Void
    let onDismissDrag: (CGFloat) -> Void
    let onDismiss: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UIScrollView {
        let sv = UIScrollView()
        sv.delegate = context.coordinator
        sv.minimumZoomScale = 1
        sv.maximumZoomScale = 6
        sv.showsVerticalScrollIndicator = false
        sv.showsHorizontalScrollIndicator = false
        sv.contentInsetAdjustmentBehavior = .never
        sv.backgroundColor = .clear
        let iv = UIImageView()
        iv.contentMode = .scaleAspectFit
        iv.isUserInteractionEnabled = true
        sv.addSubview(iv)
        context.coordinator.imageView = iv
        let dbl = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.doubleTap(_:)))
        dbl.numberOfTapsRequired = 2
        let single = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.singleTap))
        single.require(toFail: dbl)
        let pan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.pan(_:)))
        pan.delegate = context.coordinator
        context.coordinator.dismissPan = pan
        [dbl, single, pan].forEach { sv.addGestureRecognizer($0) }
        return sv
    }

    func updateUIView(_ sv: UIScrollView, context: Context) {
        context.coordinator.parent = self
        if context.coordinator.imageView?.image !== image {
            context.coordinator.imageView?.image = image
            sv.setZoomScale(1, animated: false)
        }
        context.coordinator.layout(sv)
    }

    final class Coordinator: NSObject, UIScrollViewDelegate, UIGestureRecognizerDelegate {
        var parent: ZoomableImage
        weak var imageView: UIImageView?
        weak var dismissPan: UIPanGestureRecognizer?
        init(_ p: ZoomableImage) { parent = p }

        func layout(_ sv: UIScrollView) {
            guard let iv = imageView else { return }
            if sv.zoomScale == 1 { iv.frame = sv.bounds; sv.contentSize = sv.bounds.size }
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }

        func scrollViewDidZoom(_ sv: UIScrollView) {
            guard let iv = imageView else { return }
            let dx = max(0, (sv.bounds.width - sv.contentSize.width) / 2)
            let dy = max(0, (sv.bounds.height - sv.contentSize.height) / 2)
            iv.center = CGPoint(x: sv.contentSize.width / 2 + dx, y: sv.contentSize.height / 2 + dy)
        }

        @objc func singleTap() { parent.onTap() }

        @objc func doubleTap(_ g: UITapGestureRecognizer) {
            guard let sv = g.view as? UIScrollView else { return }
            if sv.zoomScale > 1.01 {
                sv.setZoomScale(1, animated: true)
            } else {
                let p = g.location(in: imageView)
                let s: CGFloat = 2.5
                let size = CGSize(width: sv.bounds.width / s, height: sv.bounds.height / s)
                sv.zoom(to: CGRect(x: p.x - size.width / 2, y: p.y - size.height / 2, width: size.width, height: size.height), animated: true)
            }
            Task { @MainActor in Haptics.tick() }
        }

        @objc func pan(_ g: UIPanGestureRecognizer) {
            let dy = g.translation(in: g.view).y
            switch g.state {
            case .changed: parent.onDismissDrag(dy)
            case .ended, .cancelled:
                if dy > 120 || g.velocity(in: g.view).y > 900 { parent.onDismiss() }
                else { withAnimation(Motion.standard) { parent.onDismissDrag(0) } }
            default: break
            }
        }

        /// Only a mostly-downward drag at 1× starts the close gesture (sideways = next photo).
        func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
            guard g === dismissPan, let pan = g as? UIPanGestureRecognizer, let sv = g.view as? UIScrollView else { return true }
            let v = pan.velocity(in: sv)
            return sv.zoomScale <= 1.01 && v.y > 0 && abs(v.y) > abs(v.x) * 1.5
        }
    }
}

private struct DetailsSheet: View {
    let rows: [(String, String)]
    let onDone: () -> Void

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(rows.indices, id: \.self) { i in
                        LabeledContent(rows[i].0) {
                            Text(rows[i].1).multilineTextAlignment(.trailing).foregroundStyle(.white)
                        }
                        .font(LumenType.subhead)
                    }
                }
            }
            .navigationTitle("Details")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done", action: onDone) } }
            .scrollContentBackground(.hidden)
        }
        .accessibilityIdentifier("Details sheet")
        .tint(LumenColors.accent)
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}
