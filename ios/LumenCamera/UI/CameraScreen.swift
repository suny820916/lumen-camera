import AVKit
import SwiftUI

private let apertures: [Float] = [1.4, 1.8, 2, 2.2, 2.8, 3.5, 4, 4.5, 5.6, 6.3, 8, 11, 16]

struct CameraScreen: View {
    @ObservedObject var vm: CameraViewModel
    @ObservedObject var motion: DeviceMotion

    // blurred still that bridges mode / lens / camera switches (and flips for the front camera)
    @State private var freeze: UIImage?
    @State private var freezeOpacity: Double = 0
    @State private var flipAngle: Double = 0
    @State private var freezeEpoch = -1
    @State private var blink: Double = 0

    /// Glyphs turn with the phone (the iPhone layout stays portrait); on iPad the whole
    /// interface rotates instead, so glyphs stay upright.
    private var rotation: Double { UIDevice.current.userInterfaceIdiom == .pad ? 0 : motion.iconRotation }

    var body: some View {
        GeometryReader { geo in
            let wide = geo.size.width > geo.size.height && geo.size.width >= 560
            ZStack {
                Color.black
                if wide { wideLayout(geo) } else { tallLayout(geo) }
                if vm.permissionDenied { PermissionView() }
            }
            .onAppear { updateScreenRatio(geo.size) }
            .onChange(of: geo.size) { _, s in updateScreenRatio(s) }
        }
        .ignoresSafeArea()
        .sheet(isPresented: sheetBinding([.settings, .hardware, .more])) {
            SettingsView(vm: vm, start: settingsStart) { vm.sheet = nil }
                .presentationBackground(Color.black)
                .preferredColorScheme(.dark)
        }
        .sheet(isPresented: sheetBinding([.presets])) {
            PresetsView(vm: vm)
                .presentationDetents([.medium, .large])
                .presentationBackground(Color.black)
                .preferredColorScheme(.dark)
        }
        .fullScreenCover(isPresented: sheetBinding([.gallery])) {
            GalleryView(onClose: { vm.sheet = nil }, onChanged: { vm.refreshThumbnail() })
                .presentationBackground(.clear)
                .preferredColorScheme(.dark)
        }
        .modifier(HardwareShutter(enabled: vm.ready && vm.sheet == nil, action: { vm.shutter() }))
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .onChange(of: vm.sessionEpoch) { _, _ in endTransition(after: 0.14) }
        .onChange(of: vm.shutterTick) { _, _ in
            blink = 0.7
            withAnimation(.easeOut(duration: 0.16)) { blink = 0 }
        }
        .onChange(of: vm.sheet) { old, new in if old == .gallery && new == nil { vm.refreshThumbnail() } }
    }

    private var settingsStart: SettingsPage? {
        switch vm.sheet {
        case .hardware: return SettingsPage.hardware
        case .more: return SettingsPage.lenses
        default: return nil
        }
    }

    /// The window's safe area (notch, Dynamic Island, home indicator). Read from UIKit because
    /// this screen lays itself out edge to edge.
    private var windowInsets: UIEdgeInsets {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let window = scenes.flatMap { $0.windows }.first { $0.isKeyWindow } ?? scenes.first?.windows.first
        return window?.safeAreaInsets ?? .zero
    }

    private func sheetBinding(_ kinds: Set<Sheet>) -> Binding<Bool> {
        Binding(get: { vm.sheet.map { kinds.contains($0) } ?? false },
                set: { if !$0, let s = vm.sheet, kinds.contains(s) { vm.sheet = nil } })
    }

    private func updateScreenRatio(_ s: CGSize) {
        guard s.width > 0, s.height > 0 else { return }
        PhotoAspect.screenRatio = max(s.width, s.height) / min(s.width, s.height)
    }

    /// Long / short side of what the preview shows.
    private var previewRatio: CGFloat {
        if vm.mode.isVideo, let v = vm.selectedVideo { return CGFloat(max(v.width, v.height)) / CGFloat(max(1, min(v.width, v.height))) }
        if vm.mode.isVideo { return 16.0 / 9.0 }
        return vm.settings.aspect.sensorRatio
    }

    // MARK: - transitions

    private func beginTransition(flip: Bool) {
        guard let cg = vm.service.latestSnapshot else { return }
        freeze = UIImage(cgImage: cg)
        freezeEpoch = vm.sessionEpoch
        freezeOpacity = 1
        if flip {
            flipAngle = 0
            withAnimation(.easeIn(duration: 0.18)) { flipAngle = 90 }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
                flipAngle = -90
                withAnimation(.easeOut(duration: 0.22)) { flipAngle = 0 }
            }
        }
        // never leave a frozen frame up
        let epoch = freezeEpoch
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            if freeze != nil && freezeEpoch == epoch { endTransition(after: 0) }
        }
    }

    private func endTransition(after delay: Double) {
        guard freeze != nil else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            withAnimation(.easeOut(duration: 0.26)) { freezeOpacity = 0 }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.27) { if freezeOpacity == 0 { freeze = nil } }
        }
    }

    private func selectMode(_ m: CaptureMode) {
        guard m != vm.mode, !vm.recording, !vm.busy else { return }
        beginTransition(flip: false)
        withAnimation(Motion.standard) { vm.setMode(m) }
    }

    private func selectZoom(_ s: ZoomStop) {
        if let id = s.lensID, id != vm.currentLensID, !vm.front, !vm.mode.isVideo, vm.mode != .portrait {
            beginTransition(flip: false)
        }
        vm.selectZoom(s)
    }

    private func flip() {
        guard vm.canFlip, !vm.recording, !vm.busy else { return }
        beginTransition(flip: true)
        vm.flipCamera()
    }

    // MARK: - portrait phones (and iPads held upright)

    @ViewBuilder
    private func tallLayout(_ geo: GeometryProxy) -> some View {
        let W = geo.size.width, H = geo.size.height
        let ins = windowInsets
        let top = max(geo.safeAreaInsets.top, ins.top), bottom = max(geo.safeAreaInsets.bottom, ins.bottom)
        let short = H < 700
        let ratio = previewRatio
        let pvW = min(W, H / ratio)
        let pvH = pvW * ratio
        let below: CGFloat = short ? 128 : 150      // modes + shutter, under the preview when there is room
        let y: CGFloat = pvH >= H - 8 ? 0 : max(top, min(top + 52, H - bottom - below - pvH))
        ZStack(alignment: .topLeading) {
            previewStack
                .frame(width: pvW, height: pvH)
                .clipped()
                .offset(x: (W - pvW) / 2, y: y)
                .animation(Motion.standard, value: pvH)
            VStack(spacing: 0) {
                // iPadOS keeps the top-centre edge for its own window controls: start lower there
                topBar.padding(.top, max(top, UIDevice.current.userInterfaceIdiom == .pad ? 30 : 6))
                statusLine
                Spacer(minLength: 0)
                bottomControls(short: short, showModes: true, showShutter: true)
                    .padding(.bottom, max(bottom, 8))
            }
            .frame(width: W, height: H)
        }
        .frame(width: W, height: H)
    }

    // MARK: - landscape (iPad)

    @ViewBuilder
    private func wideLayout(_ geo: GeometryProxy) -> some View {
        let W = geo.size.width, H = geo.size.height
        let wi = windowInsets
        let inset = EdgeInsets(top: wi.top, leading: max(geo.safeAreaInsets.leading, wi.left),
                               bottom: wi.bottom, trailing: max(geo.safeAreaInsets.trailing, wi.right))
        let railL: CGFloat = 72, railR: CGFloat = 210
        let availW = W - railL - railR - inset.leading - inset.trailing
        let ratio = previewRatio
        let pvH = min(H, availW / ratio)
        let pvW = pvH * ratio
        HStack(spacing: 0) {
            VStack {
                GlyphButton(system: "gearshape", rotation: rotation, label: "Settings") { vm.sheet = .settings }
                Spacer()
                if flashAvailable {
                    GlyphButton(system: flashSymbol(vm.flash), tint: vm.flash == .off ? .white : LumenColors.accent,
                                rotation: rotation, label: "Flash \(vm.flash.rawValue)") { vm.cycleFlash() }
                }
                Spacer()
                GlyphButton(system: "chevron.up", tint: vm.controlsOpen ? LumenColors.accent : .white, rotation: vm.controlsOpen ? 180 : 0,
                            label: vm.controlsOpen ? "Hide controls" : "Show controls") { vm.toggleControls() }
            }
            .padding(.vertical, 24)
            .frame(width: railL)
            ZStack {
                previewStack.frame(width: pvW, height: pvH).clipped()
                    .animation(Motion.standard, value: pvW)
                VStack(spacing: 0) {
                    centreStatus.padding(.top, max(inset.top, 30))
                    statusLine
                    Spacer()
                    bottomControls(short: true, showModes: false, showShutter: false).padding(.bottom, 12)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            HStack(spacing: 8) {
                ModeColumn(modes: CameraViewModel.modes, current: vm.mode, enabled: !vm.recording && !vm.busy && !vm.sportsBursting,
                           onSelect: selectMode, onMore: { vm.sheet = .more })
                    .frame(maxWidth: .infinity, alignment: .trailing)
                shutterCluster(vertical: true, height: 108)
            }
            .frame(width: railR)
        }
        .padding(.leading, inset.leading)
        .padding(.trailing, inset.trailing)
        .frame(width: W, height: H)
    }

    // MARK: - pieces

    private var flashAvailable: Bool {
        guard let c = vm.config, !vm.recording else { return false }
        if vm.mode == .preMatchPhoto || vm.mode == .preMatchVideo { return false }
        return vm.mode.isVideo ? c.hasTorch : (!c.flashModes.isEmpty || c.hasTorch)
    }

    private var topBar: some View {
        TopBar(flash: vm.flash, flashAvailable: flashAvailable, controlsOpen: vm.controlsOpen, rotation: rotation,
               onFlash: { vm.cycleFlash() }, onChevron: { vm.toggleControls() }, onSettings: { Haptics.tap(); vm.sheet = .settings }) {
            centreStatus
        }
    }

    @ViewBuilder
    private var centreStatus: some View {
        Group {
            if vm.recording {
                StatusPill(text: Format.timecode(vm.recordSeconds) + (vm.gyroRecording ? "  GYRO" : ""), label: "Recording time",
                           filled: LumenColors.record)
            } else if vm.mode == .preMatchPhoto {
                StatusPill(text: vm.preMatchMetering ? "PRE-MATCH · 测光中" : "PRE-MATCH · 照片 · 2× · CUTOUT",
                           active: vm.preMatchExposureLocked, label: "PRE-MATCH lineup photo with automatic player cutout")
            } else if vm.mode == .preMatchVideo, let v = vm.selectedVideo {
                StatusPill(text: vm.preMatchMetering
                           ? "PRE-MATCH · 测光中"
                           : "PRE-MATCH · \(Format.videoResolution(v.width, v.height))\(v.fps) · \(vm.preMatchClipLength.label)",
                           active: vm.preMatchExposureLocked, label: "PRE-MATCH lineup video")
            } else if vm.mode.isVideo, let v = vm.selectedVideo {
                HStack(spacing: 6) {
                    StatusPill(text: Format.videoResolution(v.width, v.height), label: "Video resolution") { vm.cycleVideoResolution() }
                    StatusPill(text: "\(v.fps)", label: "Video frame rate") { vm.cycleVideoFps() }
                }
            } else if vm.mode == .sportsPhoto {
                StatusPill(text: vm.sportsBursting
                           ? "SPORTS BURST · 松手停止"
                           : "\(vm.sportsPreset.rawValue) · 1/\(vm.sportsPreset.denominator) · 点按单张 / 长按连拍",
                           active: true, label: "Sports photo preset")
            } else if vm.mode == .portrait {
                StatusPill(text: String(format: "ƒ %.1f", vm.settings.portraitAperture), active: vm.quick == .aperture,
                           label: "Portrait aperture") {
                    if !vm.controlsOpen { vm.toggleControls() }
                    if vm.quick != .aperture { vm.selectQuick(.aperture) }
                }
            } else if vm.mode == .astro {
                StatusPill(text: "Tripod · \(vm.settings.astroFrames) frames", label: "Night sky frames") { vm.sheet = .settings }
            } else if vm.mode == .photo && (vm.night || vm.nightSuggested) {
                StatusPill(text: "Night", active: vm.night, label: "Night mode") { vm.toggleNight() }
            } else if vm.mode == .pro, vm.config?.bayerRaw == true || vm.config?.proRAW == true {
                StatusPill(text: "RAW", active: vm.settings.saveRaw, label: "RAW") { vm.settings.saveRaw.toggle() }
            } else {
                Color.clear.frame(width: 1, height: 1)
            }
        }
        .transition(.opacity)
        .animation(Motion.fade, value: vm.recording)
        .animation(Motion.fade, value: vm.mode)
    }

    @ViewBuilder
    private var statusLine: some View {
        VStack(spacing: 2) {
            if (vm.mode.isPro || vm.mode == .astro) && vm.live.iso > 0 {
                InfoText(text: "ISO \(Int(vm.live.iso))  ·  \(Format.shutter(vm.live.shutter))  ·  ƒ" +
                         String(format: "%.1f", vm.live.aperture) + "  ·  \(Int(vm.live.kelvin))K")
            }
            if vm.thermalWarning { InfoText(text: "iPhone is warm — performance may be limited", color: LumenColors.accent) }
        }
    }

    private var previewStack: some View {
        ZStack {
            if vm.cameraAvailable {
                CameraPreview(service: vm.service,
                              onTap: { vm.tapFocus(at: $0) },
                              onLongPress: { vm.lockFocus(at: $0) },
                              onPinch: { vm.pinch($0) },
                              onSwipe: { dir in
                                  let ms = CameraViewModel.modes
                                  if let i = ms.firstIndex(of: vm.mode), ms.indices.contains(i + dir) {
                                      Haptics.tick()
                                      selectMode(ms[i + dir])
                                  }
                              },
                              onExposureDrag: { vm.dragExposure(by: $0) },
                              focusActive: { vm.focus != nil })
            } else {
                NoCameraPlaceholder()
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 30).onEnded { v in
                        let ms = CameraViewModel.modes
                        let dir = v.translation.width < 0 ? 1 : -1
                        if abs(v.translation.width) > 50, let i = ms.firstIndex(of: vm.mode), ms.indices.contains(i + dir) {
                            Haptics.tick()
                            selectMode(ms[i + dir])
                        }
                    })
            }
            ViewfinderOverlays(grid: vm.settings.grid, level: vm.settings.level, roll: motion.roll,
                               histogram: vm.settings.histogram, waveform: vm.settings.waveform, analysis: vm.analysis)
            if vm.mode == .preMatchPhoto || vm.mode == .preMatchVideo {
                PreMatchGuideOverlay().allowsHitTesting(false)
            }
            FocusIndicator(focus: vm.focus, evFraction: evFraction)
            if let a = vm.astroPreview {
                Image(uiImage: a).resizable().scaledToFill().allowsHitTesting(false)
            }
            if let f = freeze {
                Image(uiImage: f).resizable().scaledToFill()
                    .blur(radius: 16, opaque: true)
                    .opacity(freezeOpacity)
                    .rotation3DEffect(.degrees(flipAngle), axis: (x: 0, y: 1, z: 0), perspective: 0.4)
                    .allowsHitTesting(false)
            }
            Color.black.opacity(blink).allowsHitTesting(false)
        }
    }

    private var evFraction: CGFloat {
        guard let r = vm.config?.evRange else { return 0 }
        let hi = max(abs(r.lowerBound), abs(r.upperBound), 0.1)
        return CGFloat(vm.controls.ev / min(hi, 4))
    }

    @ViewBuilder
    private func bottomControls(short: Bool, showModes: Bool, showShutter: Bool) -> some View {
        VStack(spacing: 0) {
            Hint(text: vm.busy ? (vm.busyText.isEmpty ? nil : vm.busyText) : vm.message)
                .padding(.bottom, 4)
            if vm.mode == .sportsPhoto && !vm.controlsOpen {
                SportsPhotoBar(vm: vm).transition(.opacity)
            }
            if vm.mode == .matchVideo && !vm.controlsOpen && !vm.recording {
                MatchVideoBar(vm: vm).transition(.opacity)
            }
            if (vm.mode == .preMatchPhoto || vm.mode == .preMatchVideo) && !vm.controlsOpen && !vm.recording {
                PreMatchMediaBar(vm: vm).transition(.opacity)
            }
            if vm.mode.isPro, let cfg = vm.config, !vm.controlsOpen {
                ProPanel(vm: vm, config: cfg).transition(.opacity)
            }
            if vm.controlsOpen, let q = vm.quick {
                quickOptions(q)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            } else {
                ZoomControl(stops: vm.zoomStops, factor: vm.zoomFactor, range: vm.zoomRange, rotation: rotation,
                            onStop: selectZoom, onFactor: { vm.setZoomFactor($0) })
                    .allowsHitTesting(!vm.sportsBursting)
                    .opacity(vm.sportsBursting ? 0.55 : 1)
                    .transition(.opacity)
            }
            if showModes {
                ZStack {
                    if vm.controlsOpen {
                        ControlStrip(items: quickItems, selected: vm.quick, rotation: rotation) { vm.selectQuick($0) }
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    } else {
                        ModeCarousel(modes: CameraViewModel.modes, current: vm.mode, enabled: !vm.recording && !vm.busy && !vm.sportsBursting,
                                     onSelect: selectMode, onMore: { vm.sheet = .more })
                            .opacity(vm.recording ? 0 : 1)
                            .transition(.move(edge: .top).combined(with: .opacity))
                    }
                }
                .frame(height: 64)
            } else if vm.controlsOpen {
                ControlStrip(items: quickItems, selected: vm.quick, rotation: rotation) { vm.selectQuick($0) }
            }
            if showShutter { shutterCluster(vertical: false, height: short ? 92 : 108) }
        }
        .animation(Motion.standard, value: vm.controlsOpen)
        .animation(Motion.standard, value: vm.quick)
    }

    private func shutterCluster(vertical: Bool, height: CGFloat) -> some View {
        ShutterCluster(vertical: vertical, mode: vm.mode, recording: vm.recording,
                       busy: vm.busy ||
                           (vm.footballMetering && (vm.mode == .sportsPhoto || vm.mode == .matchVideo)) ||
                           (vm.preMatchMetering && (vm.mode == .preMatchPhoto || vm.mode == .preMatchVideo)),
                       progress: vm.progress,
                       countdown: vm.countdown, thumbnail: vm.thumbnail, rotation: rotation, flipEnabled: vm.canFlip,
                       height: height,
                       onShutter: { vm.shutter() },
                       onSportsBurstStart: vm.mode == .sportsPhoto ? { vm.startSportsStillBurst() } : nil,
                       onSportsBurstEnd: vm.mode == .sportsPhoto ? { vm.stopSportsStillBurst() } : nil,
                       onGallery: { vm.sheet = .gallery },
                       onFlip: flip)
    }

    // MARK: - quick controls

    private func flashOptions() -> [(String, FlashMode)] {
        if vm.mode.isVideo { return [("Off", .off), ("Torch", .torch)] }
        let hasFlash = !(vm.config?.flashModes.isEmpty ?? true)
        var list: [(String, FlashMode)] = [("Off", .off)]
        if hasFlash { list += [("Auto", .auto), ("On", .on)] }
        if vm.config?.hasTorch == true { list.append(("Torch", .torch)) }
        return list
    }

    private func evStops() -> [Float] {
        let r: ClosedRange<Float> = vm.config?.evRange ?? (-2.0)...2.0
        let lo = max(-4, r.lowerBound), hi = min(4, r.upperBound)
        var list: [Float] = []
        var v = (lo * 3).rounded(.up) / 3
        while v <= hi + 0.001 { list.append(v); v += 1.0 / 3.0 }
        return list
    }

    private func evIndex(_ list: [Float]) -> Int {
        list.firstIndex { abs($0 - vm.controls.ev) < 0.17 } ?? list.count / 2
    }

    private func sizeKey(_ m: VideoModeOption) -> String { "\(m.width)x\(m.height)" }

    /// The four largest video sizes as (label, key).
    private func formatSizes() -> [(String, String)] {
        var seen = Set<String>()
        var list: [VideoModeOption] = []
        for m in vm.videoModes where !seen.contains(sizeKey(m)) {
            seen.insert(sizeKey(m))
            list.append(m)
        }
        list.sort { Int($0.width) * Int($0.height) > Int($1.width) * Int($1.height) }
        return list.prefix(4).map { (Format.videoResolution($0.width, $0.height), sizeKey($0)) }
    }

    private func formatRates(_ sel: VideoModeOption) -> [(String, String)] {
        let same = vm.videoModes.filter { $0.width == sel.width && $0.height == sel.height }
        return same.sorted { $0.fps < $1.fps }.map { ("\($0.fps) fps", $0.id) }
    }

    private func pickSize(_ key: String, near sel: VideoModeOption) {
        let same = vm.videoModes.filter { sizeKey($0) == key }
        if let m = same.min(by: { abs($0.fps - sel.fps) < abs($1.fps - sel.fps) }) { vm.settings.videoModeKey = m.id }
    }

    private var quickItems: [QuickItem] {
        var items: [QuickItem] = []
        let m = vm.mode
        if flashAvailable {
            items.append(QuickItem(control: .flash, symbol: flashSymbol(vm.flash), label: "Flash", active: vm.flash != .off))
        }
        if m == .photo { items.append(QuickItem(control: .night, symbol: "moon.stars.fill", label: "Night", active: vm.night)) }
        if m == .portrait {
            items.append(QuickItem(control: .aperture, symbol: "camera.aperture",
                                   label: String(format: "ƒ%.1f", vm.settings.portraitAperture), active: true))
        }
        if !m.isVideo {
            items.append(QuickItem(control: .aspect, symbol: "aspectratio", label: vm.settings.aspect.rawValue,
                                   active: vm.settings.aspect != .r4x3))
        } else {
            items.append(QuickItem(control: .format, symbol: "film", label: "Format", active: false))
        }
        items.append(QuickItem(control: .exposure, symbol: "plusminus.circle", label: "Exposure", active: abs(vm.controls.ev) > 0.01))
        if !m.isVideo {
            items.append(QuickItem(control: .timer, symbol: "timer", label: vm.settings.timerSeconds == 0 ? "Timer" : "\(vm.settings.timerSeconds) s",
                                   active: vm.settings.timerSeconds != 0))
        }
        return items
    }

    @ViewBuilder
    private func quickOptions(_ q: QuickControl) -> some View {
        VStack(spacing: 2) {
            switch q {
            case .flash:
                ChoiceRow(options: flashOptions(), selected: vm.flash, labelPrefix: "Flash") { vm.setFlash($0) }
            case .night:
                ChoiceRow(options: [("Off", false), ("On", true)], selected: vm.night, labelPrefix: "Night") { on in
                    if on != vm.night { vm.toggleNight() }
                }
            case .aperture:
                let idx = apertures.firstIndex { $0 >= vm.settings.portraitAperture - 0.01 } ?? 4
                RulerDial(labels: apertures.map { String(format: "ƒ %.1f", $0) }, index: idx, label: "Aperture dial") {
                    vm.setAperture(apertures[$0])
                }
            case .aspect:
                ChoiceRow(options: PhotoAspect.allCases.map { ($0.rawValue, $0) }, selected: vm.settings.aspect, labelPrefix: "Aspect") {
                    vm.setAspect($0)
                }
            case .format:
                if let sel = vm.selectedVideo {
                    ChoiceRow(options: formatSizes(), selected: sizeKey(sel), labelPrefix: "Resolution") { key in
                        pickSize(key, near: sel)
                    }
                    ChoiceRow(options: formatRates(sel), selected: sel.id, labelPrefix: "Frame rate") {
                        vm.settings.videoModeKey = $0
                    }
                }
            case .exposure:
                let list = evStops()
                RulerDial(labels: list.map { Format.ev($0) }, index: evIndex(list), label: "Exposure dial") { vm.setExposure(list[$0]) }
            case .timer:
                ChoiceRow(options: [("Off", 0), ("3 s", 3), ("10 s", 10)], selected: vm.settings.timerSeconds, labelPrefix: "Timer") {
                    vm.setTimer($0)
                }
            }
        }
        .padding(.bottom, 4)
    }
}

// MARK: - SAGI Match Video

struct MatchVideoBar: View {
    @ObservedObject var vm: CameraViewModel

    var body: some View {
        HStack(spacing: 6) {
            Button {
                vm.selectMatchExposureMode(.autoProtect)
            } label: {
                Text("自动防爆")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(vm.matchExposureMode == .autoProtect ? Color.black : Color.white)
                    .padding(.horizontal, 9).padding(.vertical, 7)
                    .background(Capsule().fill(vm.matchExposureMode == .autoProtect ? LumenColors.accent : Color.black.opacity(0.42)))
            }
            Button {
                vm.selectMatchExposureMode(.nd180)
            } label: {
                Text("ND 180°")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(vm.matchExposureMode == .nd180 ? Color.black : Color.white)
                    .padding(.horizontal, 9).padding(.vertical, 7)
                    .background(Capsule().fill(vm.matchExposureMode == .nd180 ? LumenColors.accent : Color.black.opacity(0.42)))
            }
            Button {
                vm.toggleMatchWBLock()
            } label: {
                Text(vm.matchWBLock ? "WB锁" : "AWB")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(vm.matchWBLock ? Color.black : Color.white)
                    .padding(.horizontal, 9).padding(.vertical, 7)
                    .background(Capsule().fill(vm.matchWBLock ? LumenColors.accent : Color.black.opacity(0.42)))
            }
            Button {
                vm.remeasureFootballExposure()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(Color.white)
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(Color.black.opacity(0.42)))
            }
            .accessibilityLabel("重新测光")
        }
        .buttonStyle(PressableStyle())
        .padding(.horizontal, 10)
        .padding(.vertical, 2)
    }
}

// MARK: - SAGI PRE-MATCH MEDIA

struct PreMatchMediaBar: View {
    @ObservedObject var vm: CameraViewModel

    var body: some View {
        HStack(spacing: 6) {
            Button {
                if vm.mode != .preMatchPhoto { vm.setMode(.preMatchPhoto) }
            } label: {
                Text("阵容照片")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(vm.mode == .preMatchPhoto ? Color.black : Color.white)
                    .padding(.horizontal, 9).padding(.vertical, 7)
                    .background(Capsule().fill(vm.mode == .preMatchPhoto ? LumenColors.accent : Color.black.opacity(0.42)))
            }

            Button {
                if vm.mode != .preMatchVideo { vm.setMode(.preMatchVideo) }
            } label: {
                Text("阵容视频")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(vm.mode == .preMatchVideo ? Color.black : Color.white)
                    .padding(.horizontal, 9).padding(.vertical, 7)
                    .background(Capsule().fill(vm.mode == .preMatchVideo ? LumenColors.accent : Color.black.opacity(0.42)))
            }

            if vm.mode == .preMatchVideo {
                ForEach(PreMatchClipLength.allCases) { length in
                    Button {
                        vm.setPreMatchClipLength(length)
                    } label: {
                        Text(length.label)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(vm.preMatchClipLength == length ? Color.black : Color.white)
                            .padding(.horizontal, 8).padding(.vertical, 7)
                            .background(Capsule().fill(vm.preMatchClipLength == length ? LumenColors.accent : Color.black.opacity(0.42)))
                    }
                }
            } else {
                Text("2×")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 9).padding(.vertical, 7)
                    .background(Capsule().fill(Color.black.opacity(0.42)))
            }

            Button {
                vm.remeasurePreMatchMedia()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(Color.white)
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(Color.black.opacity(0.42)))
            }
            .accessibilityLabel("PRE-MATCH重新测光")
        }
        .buttonStyle(PressableStyle())
        .padding(.horizontal, 10)
        .padding(.vertical, 2)
    }
}

struct PreMatchGuideOverlay: View {
    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let frameW = min(w * 0.58, h * 0.48)
            let frameH = min(h * 0.76, frameW * 1.65)
            let x = (w - frameW) / 2
            let y = (h - frameH) / 2
            ZStack {
                RoundedRectangle(cornerRadius: 24)
                    .stroke(Color.white.opacity(0.48), style: StrokeStyle(lineWidth: 1.2, dash: [7, 7]))
                    .frame(width: frameW, height: frameH)
                    .position(x: w / 2, y: h / 2)

                Path { p in
                    let eyeY = y + frameH * 0.23
                    p.move(to: CGPoint(x: x + frameW * 0.18, y: eyeY))
                    p.addLine(to: CGPoint(x: x + frameW * 0.82, y: eyeY))
                    p.move(to: CGPoint(x: w / 2, y: y))
                    p.addLine(to: CGPoint(x: w / 2, y: y + frameH))
                }
                .stroke(Color.white.opacity(0.32), lineWidth: 1)

                VStack(spacing: 2) {
                    Text("PRE-MATCH")
                        .font(.system(size: 11, weight: .bold))
                    Text("头部保持在线内 · 身体居中")
                        .font(.system(size: 9, weight: .medium))
                }
                .foregroundStyle(Color.white.opacity(0.82))
                .padding(.horizontal, 8).padding(.vertical, 5)
                .background(Capsule().fill(Color.black.opacity(0.28)))
                .position(x: w / 2, y: max(24, y - 14))
            }
        }
    }
}

// MARK: - SAGI Sports Photo

struct SportsPhotoBar: View {
    @ObservedObject var vm: CameraViewModel

    var body: some View {
        HStack(spacing: 8) {
            ForEach(SportsPhotoPreset.allCases) { preset in
                Button {
                    vm.selectSportsPreset(preset)
                } label: {
                    VStack(spacing: 1) {
                        Text(preset.rawValue)
                            .font(.system(size: 13, weight: .semibold))
                        Text("1/\(preset.denominator)")
                            .font(.system(size: 11, weight: .medium))
                            .opacity(0.82)
                    }
                    .foregroundStyle(vm.sportsPreset == preset ? Color.black : Color.white)
                    .frame(minWidth: 74)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(vm.sportsPreset == preset ? LumenColors.accent : Color.black.opacity(0.42)))
                    .overlay(Capsule().stroke(.white.opacity(vm.sportsPreset == preset ? 0 : 0.55), lineWidth: 1))
                }
                .buttonStyle(PressableStyle())
                .accessibilityLabel("\(preset.rawValue) 1/\(preset.denominator)")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 2)
    }
}

// MARK: - Pro panel

private let isoStops: [Float] = [25, 32, 40, 50, 64, 80, 100, 125, 160, 200, 250, 320, 400, 500, 640, 800, 1000, 1250,
                                 1600, 2000, 2500, 3200, 4000, 5000, 6400, 8000, 10000, 12800]
private let shutterStops: [Double] = [24000, 16000, 12000, 8000, 6000, 4000, 3000, 2000, 1500, 1000, 750, 500, 350, 250,
                                      180, 125, 90, 60, 45, 30, 20, 15, 10, 8, 6, 4].map { 1 / $0 } + [0.3, 0.5, 0.8, 1, 1.5, 2, 3, 4, 6, 8, 10, 15, 20, 30]

struct ProPanel: View {
    @ObservedObject var vm: CameraViewModel
    let config: CameraService.ConfigResult

    var body: some View {
        let c = vm.controls
        let isoList = isoStops.filter { config.isoRange.contains($0) }
        // video: shutter angle (cinema convention), 180° = 1/(2·fps)
        let angleFps: Int? = (vm.mode == .proVideo || vm.mode == .matchVideo) ? vm.selectedVideo?.fps : nil
        let shList = shutterList(angleFps)
        let shLabel: (Double) -> String = { t in Self.shutterLabel(t, angleFps) }
        let evList = stride(from: max(-4, config.evRange.lowerBound), through: min(4, config.evRange.upperBound) + 0.001,
                            by: 1.0 / 3.0).map { Float($0) }
        let kList = Array(stride(from: Float(2000), through: 10000, by: 100))
        let focusSteps = 48
        let manual = config.customExposure
        VStack(spacing: 2) {
            switch vm.proParam {
            case .iso:
                if manual && !isoList.isEmpty {
                    let idx = c.iso.map { v in 1 + (isoList.firstIndex { $0 >= v } ?? isoList.count - 1) } ?? 0
                    RulerDial(labels: ["A"] + isoList.map { "\(Int($0))" }, index: idx, label: "ISO dial") { i in
                        var n = c; n.iso = i == 0 ? nil : isoList[i - 1]; vm.setControls(n)
                    }
                } else { note("This camera does not let apps set ISO. Use EV to brighten or darken.") }
            case .shutter:
                if manual && !shList.isEmpty {
                    let idx = c.shutter.map { v in 1 + (shList.firstIndex { $0 >= v * 0.999 } ?? shList.count - 1) } ?? 0
                    RulerDial(labels: ["A"] + shList.map(shLabel), index: idx, label: "Shutter dial") { i in
                        var n = c; n.shutter = i == 0 ? nil : shList[i - 1]; vm.setControls(n)
                    }
                } else { note("This camera does not let apps set the shutter speed. Use EV instead.") }
            case .ev:
                let idx = evList.firstIndex { abs($0 - c.ev) < 0.17 } ?? (evList.count / 2)
                RulerDial(labels: evList.map { Format.ev($0) }, index: idx, label: "EV dial") { i in
                    var n = c; n.ev = evList[i]; vm.setControls(n)
                }
            case .focus:
                if config.manualFocus {
                    let idx = c.lens.map { 1 + Int(($0 * Float(focusSteps)).rounded()) } ?? 0
                    RulerDial(labels: ["AF"] + (0...focusSteps).map { focusLabel(Float($0) / Float(focusSteps)) }, index: idx,
                              label: "Focus dial") { i in
                        var n = c; n.lens = i == 0 ? nil : Float(i - 1) / Float(focusSteps); vm.setControls(n)
                    }
                } else { note("Fixed-focus lens") }
            case .wb:
                if config.manualWB {
                    let idx = c.kelvin.map { v in 1 + (kList.firstIndex { $0 >= v } ?? kList.count - 1) } ?? 0
                    RulerDial(labels: ["AWB"] + kList.map { "\(Int($0))K" }, index: idx, label: "White balance dial") { i in
                        var n = c; n.kelvin = i == 0 ? nil : kList[i - 1]; vm.setControls(n)
                    }
                    if c.kelvin != nil {
                        let tints = Array(stride(from: Float(-50), through: 50, by: 5))
                        RulerDial(labels: tints.map { String(format: "Tint %+d", Int($0)) },
                                  index: tints.firstIndex { $0 >= c.tint } ?? 10, label: "Tint dial") { i in
                            var n = c; n.tint = tints[i]; vm.setControls(n)
                        }
                    }
                } else { note("Manual white balance is not supported on this camera") }
            case nil:
                EmptyView()
            }
            ProChips(values: chipValues(c, manual: manual, isoOK: !isoList.isEmpty, shOK: !shList.isEmpty, shLabel: shLabel),
                     selected: vm.proParam,
               onSelect: { p in withAnimation(Motion.standard) { vm.selectProParam(p) } },
               onReset: { p in
                   var n = c
                   switch p {
                   case .iso: n.iso = nil
                   case .shutter: n.shutter = nil
                   case .ev: n.ev = 0
                   case .focus: n.lens = nil
                   case .wb: n.kelvin = nil; n.tint = 0
                   }
                   vm.setControls(n)
               },
               onPresets: { vm.sheet = .presets })
        }
        .padding(.vertical, 2)
    }

    private func chipValues(_ c: ManualControls, manual: Bool, isoOK: Bool, shOK: Bool, shLabel: (Double) -> String) -> [ProValue] {
        let iso: String = !manual ? "—" : (c.iso.map { "\(Int($0))" } ?? "A")
        let sh: String = !manual ? "—" : (c.shutter.map { shLabel($0) } ?? "A")
        let focus: String = !config.manualFocus ? "—" : (c.lens.map { focusLabel($0) } ?? "AF")
        let wb: String = c.kelvin.map { "\(Int($0))K" } ?? "AWB"
        return [
            ProValue(param: .iso, value: iso, auto: c.iso == nil, available: manual && isoOK),
            ProValue(param: .shutter, value: sh, auto: c.shutter == nil, available: manual && shOK),
            ProValue(param: .ev, value: Format.ev(c.ev), auto: abs(c.ev) < 0.01),
            ProValue(param: .focus, value: focus, auto: c.lens == nil, available: config.manualFocus),
            ProValue(param: .wb, value: wb, auto: c.kelvin == nil, available: config.manualWB),
        ]
    }

    private func shutterList(_ angleFps: Int?) -> [Double] {
        guard let fps = angleFps else { return shutterStops.filter { config.shutterRange.contains($0) } }
        let angles: [Double] = [11.25, 22.5, 45, 90, 144, 172.8, 180, 216, 270, 360]
        return angles.map { $0 / 360 / Double(fps) }.filter { config.shutterRange.contains($0) }
    }

    private static func shutterLabel(_ t: Double, _ angleFps: Int?) -> String {
        guard let fps = angleFps else { return Format.shutter(t) }
        let a = t * Double(fps) * 360
        return abs(a - a.rounded()) < 0.05 ? "\(Int(a.rounded()))°" : String(format: "%.1f°", a)
    }

    private func focusLabel(_ v: Float) -> String {
        if v >= 0.999 { return "∞" }
        if v <= 0.001 { return "Macro" }
        return String(format: "%.2f", v)
    }

    private func note(_ text: String) -> some View {
        Text(text).font(LumenType.footnote.weight(.medium)).foregroundStyle(.white.opacity(0.9)).overlayShadow()
            .multilineTextAlignment(.center).padding(.horizontal, 24).padding(.vertical, 8)
    }
}

/// Volume buttons, Action button and Camera Control take photos (iOS 18+).
struct HardwareShutter: ViewModifier {
    let enabled: Bool
    let action: () -> Void

    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.onCameraCaptureEvent(isEnabled: enabled) { event in
                if event.phase == .ended { action() }
            }
        } else {
            content
        }
    }
}

struct PermissionView: View {
    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "camera.aperture").font(.system(size: 54, weight: .light)).foregroundStyle(LumenColors.accent)
            Text("Lumen").font(LumenType.largeTitle).foregroundStyle(.white)
            Text("Camera access is off. Allow it in Settings to take photos and videos — everything is processed on this device.")
                .font(LumenType.subhead).foregroundStyle(LumenColors.textDim).multilineTextAlignment(.center)
            Button {
                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
            } label: {
                Text("Open Settings").font(LumenType.headline).foregroundStyle(.black)
                    .padding(.horizontal, 26).padding(.vertical, 12)
                    .background(LumenColors.accent, in: Capsule())
            }
            .buttonStyle(PressableStyle())
            .padding(.top, 6)
        }
        .padding(36)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black)
    }
}
