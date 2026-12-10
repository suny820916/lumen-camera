import AVFoundation
import Combine
import ImageIO
import Photos
import SwiftUI
import UIKit

enum ProParam: String, CaseIterable, Identifiable {
    case iso = "ISO", shutter = "SPEED", ev = "EV", focus = "FOCUS", wb = "WB"
    var id: String { rawValue }
}

enum SportsPhotoPreset: String, CaseIterable, Identifiable {
    case shot = "射门"
    case duel = "对抗"
    case closeup = "特写"

    var id: String { rawValue }
    var shutter: Double {
        switch self {
        case .shot: return 1.0 / 1600.0
        case .duel: return 1.0 / 1000.0
        case .closeup: return 1.0 / 640.0
        }
    }
    /// Slowest shutter the automatic low-light fallback may use.
    var lowLightLimit: Double {
        switch self {
        case .shot: return 1.0 / 800.0
        case .duel: return 1.0 / 640.0
        case .closeup: return 1.0 / 320.0
        }
    }
    var denominator: Int { Int((1.0 / shutter).rounded()) }
    var burstFrames: Int {
        switch self {
        case .shot, .duel: return 5
        case .closeup: return 3
        }
    }
}

enum MatchExposureMode: String, CaseIterable, Identifiable {
    case autoProtect = "自动防爆"
    case nd180 = "ND 180°"
    var id: String { rawValue }
}

enum PreMatchClipLength: Int, CaseIterable, Identifiable {
    case three = 3
    case five = 5
    var id: Int { rawValue }
    var label: String { "\(rawValue)秒" }
}

enum Sheet: String, Identifiable {
    case settings, hardware, more, presets, gallery
    var id: String { rawValue }
}

/// The quick controls behind the chevron (shown in a strip in place of the modes).
enum QuickControl: String, CaseIterable, Identifiable {
    case flash, night, aperture, aspect, format, exposure, timer
    var id: String { rawValue }
}

/// Tap-to-focus state: where (in preview points), whether AE/AF is locked, and an epoch so a
/// new tap restarts the indicator's animation.
struct FocusPoint: Equatable {
    let point: CGPoint
    let locked: Bool
    let epoch: Int
}

/// Thread-safe flag (read from capture code, set from the UI).
final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var v = false
    var value: Bool {
        get { lock.lock(); defer { lock.unlock() }; return v }
        set { lock.lock(); v = newValue; lock.unlock() }
    }
}

@MainActor
final class CameraViewModel: ObservableObject {
    static let modes: [CaptureMode] = [.photo, .sportsPhoto, .preMatchPhoto, .preMatchVideo, .video, .matchVideo, .pro, .proVideo, .portrait, .astro]

    // ---- state -------------------------------------------------------------------------
    @Published var ready = false
    @Published var permissionDenied = false
    @Published var mode: CaptureMode = .photo
    @Published var front = false
    @Published var night = false
    @Published var nightSuggested = false
    @Published var lenses: [Lens] = []
    @Published var currentLensID: String?
    @Published var zoomStops: [ZoomStop] = []
    @Published var zoomFactor: CGFloat = 1
    @Published var controls = ManualControls()
    @Published var flash: FlashMode = .off
    @Published var proParam: ProParam?
    @Published var sportsPreset: SportsPhotoPreset = .shot
    @Published var matchExposureMode: MatchExposureMode = .autoProtect
    @Published var matchWBLock = true
    @Published var preMatchClipLength: PreMatchClipLength = .three
    @Published var preMatchExposureLocked = false
    @Published var preMatchMetering = false
    @Published var live = LiveInfo()
    @Published var recording = false
    @Published var recordSeconds = 0
    @Published var busy = false
    @Published var busyText = ""
    @Published var progress: Float = 0
    @Published var thumbnail: UIImage?
    @Published var lastPreview: UIImage?
    @Published var message: String?
    @Published var previewAspect: CGFloat = 0.75
    @Published var astroPreview: UIImage?
    @Published var countdown = 0
    @Published var sheet: Sheet?
    @Published var presets: [ProPreset] = AppSettings.loadPresets()
    @Published var videoModes: [VideoModeOption] = []
    @Published var selectedVideo: VideoModeOption?
    @Published var analysis: FrameAnalysis?
    @Published var config: CameraService.ConfigResult?
    @Published var hardwareRows: [(String, String)] = []
    @Published var focus: FocusPoint?
    @Published var controlsOpen = false
    @Published var quick: QuickControl?
    @Published var sessionEpoch = 0
    @Published var shutterTick = 0
    @Published var cameraAvailable = true
    @Published var thermalWarning = false
    @Published var footballMetering = false
    @Published var sportsBursting = false
    @Published var settings = AppSettings.load() {
        didSet {
            settings.save()
            Haptics.enabled = settings.haptics
            settingsChanged(from: oldValue)
        }
    }

    let service = CameraService()
    let ai = AiEngine()
    let motion = DeviceMotion()
    let thermal = ThermalMonitor()
    let gyro = GyroLogger()
    private var gyroClip: GyroLogger.Clip?
    @Published var gyroRecording = false
    private(set) lazy var pipeline = PhotoPipeline(camera: service, ai: ai)
    private let astroCancel = CancelFlag()
    private var recordTimer: Timer?
    private var configToken = 0
    private let analysisInFlight = CancelFlag()
    private var bag = Set<AnyCancellable>()
    private var messageTask: Task<Void, Never>?
    private var focusTask: Task<Void, Never>?
    private var focusEpoch = 0
    // Monotonic counter for fresh camera telemetry. Football metering must never
    // lock exposure from a sample that belonged to the previous capture mode.
    private var liveSampleSerial = 0
    private var pendingSportsPresetApply = false
    private var pendingMatchPresetApply = false
    private var pendingPreMatchApply = false
    private var exposureMeterTask: Task<Void, Never>?
    private var preMatchMeterTask: Task<Void, Never>?
    private var preMatchStopTask: Task<Void, Never>?

    private var usesPhysicalLens: Bool { !front && !mode.isVideo && mode != .portrait }
    private var currentLens: Lens? { lenses.first { $0.id == currentLensID } ?? lenses.first }

    // ---- startup ------------------------------------------------------------------------
    func start() async {
        guard !ready else { return }
        guard await AVCaptureDevice.requestAccess(for: .video) else {
            permissionDenied = true
            return
        }
        _ = await AVCaptureDevice.requestAccess(for: .audio)
        Haptics.enabled = settings.haptics
        lenses = CameraService.physicalLenses()
        currentLensID = lenses.first { $0.device.deviceType == .builtInWideAngleCamera }?.id ?? lenses.first?.id
        cameraAvailable = !lenses.isEmpty || CameraService.front() != nil

        let svc = service
        svc.onLive = { @Sendable [weak self] li in
            Task { @MainActor in self?.onLive(li) }
        }
        let busyFlag = analysisInFlight
        svc.onAnalysis = { @Sendable [weak self] pb, mirrored in
            guard !busyFlag.value else { return }
            busyFlag.value = true
            let o = svc.analysisOptions
            let a = FrameAnalyzer.analyze(pb, mirrored: mirrored, peaking: o.peaking, zebras: o.zebras, waveform: o.waveform)
            busyFlag.value = false
            Task { @MainActor in self?.analysis = a }
        }
        svc.onControlZoom = { @Sendable [weak self] z in
            Task { @MainActor in self?.onControlZoom(z) }
        }
        NotificationCenter.default.publisher(for: AVCaptureSession.wasInterruptedNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.toast("Camera interrupted") }
            .store(in: &bag)
        NotificationCenter.default.publisher(for: AVCaptureSession.runtimeErrorNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.service.start() }
            .store(in: &bag)
        thermal.$state.receive(on: RunLoop.main).sink { [weak self] _ in self?.onThermal() }.store(in: &bag)

        ready = true
        motion.start()
        thermal.start()
        updateAnalysisOptions()
        reconfigure(resetZoom: true)
        service.start()
        UIApplication.shared.isIdleTimerDisabled = true
        refreshThumbnail()
    }

    func onActive() {
        guard ready else { return }
        motion.start()
        service.start()
        UIApplication.shared.isIdleTimerDisabled = true
    }

    func onBackground() {
        if recording { stopRecording() }
        astroCancel.value = true
        motion.stop()
        service.stop()
        UIApplication.shared.isIdleTimerDisabled = false
    }

    private func onLive(_ li: LiveInfo) {
        liveSampleSerial &+= 1
        live = li
        let suggest = li.ev100 < 3.5 && mode == .photo && !night
        if suggest != nightSuggested { nightSuggested = suggest }
    }

    private func onThermal() {
        thermalWarning = thermal.isWarm
        if thermal.shouldStopRecording && recording {
            stopRecording()
            toast("Recording stopped: the phone is too hot")
        }
    }

    private func onControlZoom(_ z: CGFloat) {
        controls.zoom = z
        if usesPhysicalLens {
            zoomFactor = z * (currentLens?.factor ?? 1)
        } else {
            let base = zoomStops.first { abs($0.factor - 1) < 0.01 }?.deviceZoom ?? 1
            zoomFactor = z / base
        }
    }

    // ---- session ------------------------------------------------------------------------
    private func targetDevice() -> AVCaptureDevice? {
        if front {
            return mode == .portrait ? (CameraService.depthDevice(front: true) ?? CameraService.front()) : CameraService.front()
        }
        switch mode {
        case .video:
            return CameraService.backVirtual() ?? currentLens?.device
        case .proVideo, .matchVideo, .preMatchVideo:
            // SAGI: Pro Video, Match Video and PRE-MATCH VIDEO use the physical wide camera
            // so exposure/WB/zoom remain consistent across a player lineup.
            return lenses.first { $0.device.deviceType == .builtInWideAngleCamera }?.device
                ?? currentLens?.device
                ?? CameraService.backVirtual()
        case .portrait:
            return CameraService.depthDevice(front: false) ?? currentLens?.device
        default:
            return currentLens?.device ?? CameraService.backVirtual()
        }
    }

    private func pickVideoMode(_ modes: [VideoModeOption]) -> VideoModeOption? {
        if mode == .matchVideo || mode == .preMatchVideo {
            return modes.first { $0.width == 3840 && $0.height == 2160 && $0.fps == 50 }
                ?? modes.first { $0.width == 3840 && $0.height == 2160 && $0.fps == 60 }
                ?? modes.first { $0.width == 3840 && $0.height == 2160 && $0.fps == 30 }
                ?? modes.first
        }
        return modes.first { $0.id == settings.videoModeKey }
            ?? modes.first { $0.width == 3840 && $0.height == 2160 && $0.fps == 30 }
            ?? modes.first { $0.width == 1920 && $0.fps == 30 }
            ?? modes.first
    }

    func reconfigure(resetZoom: Bool = false) {
        guard ready else { return }
        guard let device = targetDevice() else {
            if !cameraAvailable { configureWithoutCamera(resetZoom: resetZoom) }
            return
        }
        configToken += 1
        let token = configToken
        let mode = self.mode, st = settings
        let modes = mode.isVideo ? CameraService.videoModes(for: device) : videoModes
        let vmode = mode.isVideo ? pickVideoMode(modes) : nil
        let stops = usesPhysicalLens
            ? (mode == .sportsPhoto ? CameraService.sportsPhotoZoomStops(lenses) : CameraService.photoZoomStops(lenses))
            : CameraService.virtualZoomStops(device, digital: !front && mode != .portrait)
        zoomStops = stops
        if resetZoom {
            if mode == .preMatchPhoto {
                let wide = lenses.first { $0.device.deviceType == .builtInWideAngleCamera }
                let maxZoom = wide?.device.maxAvailableVideoZoomFactor ?? 1
                controls.zoom = min(2, maxZoom)
                zoomFactor = controls.zoom
            } else if mode == .preMatchVideo {
                let two = stops.min { abs($0.factor - 2) < abs($1.factor - 2) }
                controls.zoom = two?.deviceZoom ?? min(2, device.maxAvailableVideoZoomFactor)
                zoomFactor = two?.factor ?? min(2, device.maxAvailableVideoZoomFactor)
            } else if usesPhysicalLens {
                controls.zoom = 1
                zoomFactor = currentLens?.factor ?? 1
            } else {
                let one = stops.first { abs($0.factor - 1) < 0.01 } ?? stops.first
                controls.zoom = one?.deviceZoom ?? 1
                zoomFactor = one?.factor ?? 1
            }
        }
        if mode.isVideo { videoModes = modes; selectedVideo = vmode }
        let c = applyTorch(controls)
        let svc = service
        svc.queue.async { [weak self] in
            do {
                let result = try svc.configure(device: device, mode: mode, settings: st, videoMode: vmode)
                svc.apply(c)
                Task { @MainActor in
                    guard let self, token == self.configToken else { return }
                    self.sessionEpoch += 1
                    self.config = result
                    if !mode.isVideo { self.videoModes = result.videoModes }
                    self.previewAspect = mode.isVideo ? result.previewAspect : st.aspect.viewfinder
                    if self.pendingSportsPresetApply && mode == .sportsPhoto {
                        self.pendingSportsPresetApply = false
                        self.applySportsPresetExposure(self.sportsPreset, settleAfterReconfigure: true)
                    }
                    if self.pendingMatchPresetApply && mode == .matchVideo {
                        self.pendingMatchPresetApply = false
                        self.applyMatchVideoExposure()
                    }
                    if self.pendingPreMatchApply && (mode == .preMatchPhoto || mode == .preMatchVideo) {
                        self.pendingPreMatchApply = false
                        self.preparePreMatchMedia()
                    }
                    if st.photoEngine == .proRAW && !result.proRAW && !mode.isVideo {
                        self.toast("Apple ProRAW is not offered by this camera")
                    } else if mode == .astro && !result.bayerRaw {
                        self.toast("Astro stacking needs a camera with Bayer RAW")
                    } else if mode == .portrait && !result.depth && !self.ai.hasSegmenter {
                        self.toast("Portrait needs a depth camera or the portrait model")
                    }
                }
            } catch {
                Task { @MainActor in self?.toast("Camera error: \(error.localizedDescription)") }
            }
        }
    }

    /// No camera (the iOS Simulator): the interface still works end to end with a stand-in
    /// capability set, clearly labelled, so layouts and controls can be tested. Nothing is
    /// captured; the shutter explains that there is no camera.
    private func configureWithoutCamera(resetZoom: Bool) {
        let demoModes = [VideoModeOption(width: 3840, height: 2160, fps: 30), VideoModeOption(width: 3840, height: 2160, fps: 60),
                         VideoModeOption(width: 1920, height: 1080, fps: 30), VideoModeOption(width: 1920, height: 1080, fps: 60),
                         VideoModeOption(width: 1920, height: 1080, fps: 120), VideoModeOption(width: 1920, height: 1080, fps: 240)]
        zoomStops = ([0.5, 1, 2, 5] as [CGFloat]).map { ZoomStop(label: ZoomStop.label($0), lensID: nil, deviceZoom: $0 * 2, factor: $0) }
        if resetZoom { zoomFactor = 1; controls.zoom = 2 }
        videoModes = demoModes
        if mode.isVideo { selectedVideo = pickVideoMode(demoModes) }
        previewAspect = mode.isVideo ? 9.0 / 16.0 : settings.aspect.viewfinder
        config = CameraService.ConfigResult(
            previewAspect: previewAspect, videoModes: demoModes, bayerRaw: false, proRAW: false, depth: false,
            codecs: [], bitrateControl: true, maxPhotoMP: 12, minZoom: 1, maxZoom: 30,
            isoRange: 32...3200, shutterRange: (1.0 / 8000)...1, evRange: -2...2,
            manualFocus: true, manualWB: true, customExposure: true, flashModes: [], hasTorch: false)
        sessionEpoch += 1
    }

    private func applyTorch(_ c: ManualControls) -> ManualControls {
        var c = c
        c.torch = flash == .torch
        return c
    }

    private func settingsChanged(from old: AppSettings) {
        updateAnalysisOptions()
        let streams = old.photoEngine != settings.photoEngine || old.maxResolution != settings.maxResolution ||
            old.videoModeKey != settings.videoModeKey || old.videoCodec != settings.videoCodec ||
            old.videoColor != settings.videoColor || old.stabilization != settings.stabilization ||
            old.recordAudio != settings.recordAudio || old.gyroLog != settings.gyroLog
        if old.aspect != settings.aspect && !mode.isVideo { previewAspect = settings.aspect.viewfinder }
        if streams { reconfigure() }
    }

    private func updateAnalysisOptions() {
        let s = settings
        service.analysisOptions = .init(peaking: s.focusPeaking, zebras: s.zebras, waveform: s.waveform)
        service.analysisEnabled = s.histogram || s.focusPeaking || s.zebras || s.waveform
        if !service.analysisEnabled { analysis = nil }
    }

    // ---- lenses & zoom ----------------------------------------------------------------------
    func selectZoom(_ s: ZoomStop) {
        guard !sportsBursting else { return }
        if let id = s.lensID, id != currentLensID, usesPhysicalLens {
            currentLensID = id
            controls.zoom = s.deviceZoom
            zoomFactor = s.factor
            if mode == .sportsPhoto { pendingSportsPresetApply = true }
            reconfigure()
        } else {
            controls.zoom = s.deviceZoom
            zoomFactor = s.factor
            service.apply(applyTorch(controls), rampZoom: true)
        }
    }

    func pinch(_ scale: CGFloat) {
        guard !sportsBursting, scale.isFinite, scale > 0 else { return }
        if usesPhysicalLens, let first = lenses.first, let last = lenses.last {
            let maxF = min(last.factor * 6, max(30, last.factor * 2))
            let target = min(max(zoomFactor * scale, first.factor), maxF)
            let lens = lenses.last { $0.factor <= target * 1.03 } ?? first
            zoomFactor = target
            controls.zoom = max(1, target / lens.factor)
            if lens.id != currentLensID {
                currentLensID = lens.id
                reconfigure()
            } else {
                service.apply(applyTorch(controls))
            }
        } else {
            let base = zoomStops.first { abs($0.factor - 1) < 0.01 }?.deviceZoom ?? 1
            let minZ = config?.minZoom ?? 1
            let maxZ = min(config?.maxZoom ?? 10, base * 30)
            controls.zoom = min(max(controls.zoom * scale, minZ), maxZ)
            zoomFactor = controls.zoom / base
            service.apply(applyTorch(controls))
        }
    }

    var canFlip: Bool { CameraService.front() != nil && !lenses.isEmpty }

    func flipCamera() {
        guard !recording, !busy, !sportsBursting, canFlip else { return }
        focus = nil
        front.toggle()
        if front && mode == .astro { mode = .photo }
        reconfigure(resetZoom: true)
    }

    func selectLens(_ lens: Lens) {
        front = false
        if mode.isVideo || mode == .portrait { mode = .photo }
        currentLensID = lens.id
        reconfigure(resetZoom: true)
        sheet = nil
    }

    // ---- modes ------------------------------------------------------------------------------
    func setMode(_ m: CaptureMode) {
        guard !recording, !busy, !sportsBursting, m != mode else { return }
        exposureMeterTask?.cancel()
        footballMetering = false
        let wasPhysical = usesPhysicalLens
        mode = m
        proParam = nil
        quick = nil
        focus = nil
        if m != .photo { night = false }
        if !m.isPro {
            controls.iso = nil
            controls.shutter = nil
            controls.lens = nil
            controls.kelvin = nil
            controls.tint = 0
            controls.ev = 0
        }
        if m == .sportsPhoto || m == .matchVideo || m == .preMatchPhoto || m == .preMatchVideo {
            front = false
            currentLensID = lenses.first { $0.device.deviceType == .builtInWideAngleCamera }?.id ?? currentLensID
            controls.iso = nil
            controls.shutter = nil
            controls.lens = nil
            controls.kelvin = nil
            controls.tint = 0
            controls.ev = 0
            pendingSportsPresetApply = m == .sportsPhoto
            pendingMatchPresetApply = m == .matchVideo
            pendingPreMatchApply = m == .preMatchPhoto || m == .preMatchVideo
        }
        if m != .preMatchPhoto && m != .preMatchVideo {
            preMatchMeterTask?.cancel()
            preMatchMetering = false
            preMatchExposureLocked = false
        }
        if m == .astro && front { front = false }
        if flash == .torch && !m.isVideo { flash = .off }
        reconfigure(resetZoom: wasPhysical != usesPhysicalLens || m == .portrait || m == .sportsPhoto || m == .matchVideo ||
                    m == .preMatchPhoto || m == .preMatchVideo)
    }

    func selectSportsPreset(_ preset: SportsPhotoPreset) {
        guard mode == .sportsPhoto, !sportsBursting else { return }
        sportsPreset = preset
        Haptics.tick()
        applySportsPresetExposure(preset)
    }

    func selectMatchExposureMode(_ mode: MatchExposureMode) {
        guard self.mode == .matchVideo, !recording else { return }
        matchExposureMode = mode
        Haptics.tick()
        applyMatchVideoExposure()
    }

    func toggleMatchWBLock() {
        guard mode == .matchVideo, !recording else { return }
        matchWBLock.toggle()
        Haptics.tick()
        applyMatchVideoExposure()
    }

    func remeasureFootballExposure() {
        guard !recording else { return }
        if mode == .sportsPhoto {
            applySportsPresetExposure(sportsPreset)
        } else if mode == .matchVideo {
            applyMatchVideoExposure()
        }
    }

    /// SAGI V0.2.2 exposure strategy:
    /// Keep continuous AE active until the scene is actually stable, then lock football
    /// exposure. This avoids locking an overexposed first frame immediately after a mode switch.
    private func beginSceneMetering(preferredShutter: Double, sportsPreset: SportsPhotoPreset? = nil, fps: Int? = nil,
                                    waitForFreshScene: Bool = false) {
        guard let cfg = config, cfg.customExposure else {
            toast("当前镜头不支持足球模式手动曝光")
            return
        }

        var auto = controls
        auto.iso = nil
        auto.shutter = nil
        auto.ev = 0
        auto.lens = nil
        setControls(auto)

        footballMetering = true
        toast(fps == nil ? "SPORTS PHOTO · 测光中…" : "MATCH VIDEO · 测光中…")

        exposureMeterTask?.cancel()
        exposureMeterTask = Task { [weak self] in
            guard let self else { return }

            var lastSceneExposure: Double?
            var stableSamples = 0
            var lastSerial = self.liveSampleSerial

            // A mode reconfiguration can leave one or more telemetry values from the
            // previous mode in `live`. Give AE a short settling window, then consume
            // only genuinely new samples. This fixes SPORTS PHOTO opening overexposed
            // in bright snow until the user manually switches presets.
            if waitForFreshScene {
                try? await Task.sleep(nanoseconds: 450_000_000)
            }

            // Live telemetry updates every ~200 ms. Require three close *fresh* samples,
            // with a bounded fallback so the camera never gets stuck in metering state.
            for _ in 0..<12 {
                try? await Task.sleep(nanoseconds: 200_000_000)
                guard !Task.isCancelled else {
                    self.footballMetering = false
                    return
                }

                let serial = self.liveSampleSerial
                guard serial != lastSerial else { continue }
                lastSerial = serial

                let iso = self.live.iso
                let shutter = self.live.shutter
                guard iso > 0, shutter > 0 else { continue }

                let sceneExposure = Double(iso) * shutter
                if let previous = lastSceneExposure {
                    let ratio = max(sceneExposure, previous) / max(min(sceneExposure, previous), 1e-9)
                    stableSamples = ratio <= 1.12 ? stableSamples + 1 : 0
                }
                lastSceneExposure = sceneExposure

                if stableSamples >= 2 { break }
            }

            guard !Task.isCancelled,
                  let current = self.config,
                  current.customExposure else {
                self.footballMetering = false
                return
            }

            self.lockMeteredFootballExposure(preferredShutter: preferredShutter,
                                             config: current,
                                             sportsPreset: sportsPreset,
                                             fps: fps)
        }
    }

    private func protectedMatchShutter(required: Double,
                                         preferred: Double,
                                         config cfg: CameraService.ConfigResult) -> Double {
        // Standard football shutter steps keep behaviour predictable. 1/100 remains
        // the 50 fps / 180° baseline; faster steps are only a strong-light fallback.
        let denominators: [Double] = [100, 200, 400, 800, 1600, 3200, 6400, 8000]
        let candidates = denominators.map { 1.0 / $0 }.filter {
            cfg.shutterRange.contains($0) && $0 <= preferred + 1e-9 && $0 <= required + 1e-9
        }
        return candidates.max() ?? cfg.shutterRange.lowerBound
    }

    private func lockMeteredFootballExposure(preferredShutter: Double,
                                             config cfg: CameraService.ConfigResult,
                                             sportsPreset: SportsPhotoPreset?,
                                             fps: Int?) {
        let minISO = cfg.isoRange.lowerBound
        let maxISO = cfg.isoRange.upperBound
        let autoISO = live.iso > 0 ? live.iso : minISO
        let autoShutter = live.shutter > 0 ? live.shutter : preferredShutter
        let sceneExposure = max(Double(autoISO) * autoShutter, 1e-9)

        var shutter = min(max(preferredShutter, cfg.shutterRange.lowerBound), cfg.shutterRange.upperBound)
        var iso = Float(sceneExposure / max(shutter, 1e-9))
        var brightProtection = false
        var lowLight = false
        var ndTooWeak = false
        var ndTooDark = false

        if let preset = sportsPreset {
            // Bright sun: never let the requested shutter force ISO below hardware minimum.
            if iso < minISO {
                brightProtection = true
                shutter = sceneExposure / Double(minISO)
                shutter = min(max(shutter, cfg.shutterRange.lowerBound), min(preferredShutter, cfg.shutterRange.upperBound))
                iso = Float(sceneExposure / max(shutter, 1e-9))
            }

            // Low light: 3200 is a soft quality ceiling. Slow the shutter only as far as
            // the football-action floor, then allow more ISO if the scene still needs it.
            let softISO = min(maxISO, Float(3200))
            if iso > softISO {
                lowLight = true
                let needed = sceneExposure / Double(max(softISO, 1))
                shutter = min(max(needed, preferredShutter), preset.lowLightLimit)
                shutter = min(max(shutter, cfg.shutterRange.lowerBound), cfg.shutterRange.upperBound)
                iso = Float(sceneExposure / max(shutter, 1e-9))
            }
        } else if fps != nil {
            if matchExposureMode == .nd180 {
                // ND mode deliberately preserves the 180° shutter. If the filter strength
                // is wrong, tell the operator instead of silently changing motion rendering.
                ndTooWeak = iso < minISO
                ndTooDark = iso > maxISO
            } else {
                if iso < minISO {
                    brightProtection = true
                    let required = sceneExposure / Double(minISO)
                    shutter = protectedMatchShutter(required: required, preferred: preferredShutter, config: cfg)
                    iso = Float(sceneExposure / max(shutter, 1e-9))
                } else if iso > maxISO {
                    lowLight = true
                }
            }
        }

        iso = min(max(iso, minISO), maxISO)

        var next = controls
        next.shutter = shutter
        next.iso = iso
        next.lens = nil
        next.ev = 0
        if fps != nil {
            let k = live.kelvin
            next.kelvin = matchWBLock && k >= 2000 && k <= 10000 ? k : nil
            next.tint = 0
        }
        setControls(next)
        footballMetering = false

        let denom = max(1, Int((1.0 / shutter).rounded()))
        if let preset = sportsPreset {
            if brightProtection {
                toast("强光防爆光 · 1/\(denom) · ISO \(Int(iso.rounded())) · ×\(preset.burstFrames)")
            } else if lowLight {
                toast("弱光保护 · 1/\(denom) · ISO \(Int(iso.rounded())) · ×\(preset.burstFrames)")
            } else {
                toast("\(preset.rawValue) · 1/\(denom) · ISO \(Int(iso.rounded())) · ×\(preset.burstFrames)")
            }
        } else if let fps {
            let wb = matchWBLock && next.kelvin != nil ? " · WB锁" : ""
            if matchExposureMode == .nd180 {
                if ndTooWeak {
                    toast("ND不足 · 保持180° · 请加深ND\(wb)")
                } else if ndTooDark {
                    toast("ND过深/光线不足 · 保持180°\(wb)")
                } else {
                    toast("ND 180° · \(fps)fps · 1/\(denom) · ISO \(Int(iso.rounded()))\(wb)")
                }
            } else if brightProtection {
                toast("自动防爆 · 1/\(denom) · ISO \(Int(iso.rounded())) · 强光建议ND\(wb)")
            } else if lowLight {
                toast("MATCH VIDEO · 弱光 · ISO \(Int(iso.rounded()))\(wb)")
            } else {
                toast("MATCH VIDEO · \(fps)fps · 180° · ISO \(Int(iso.rounded()))\(wb)")
            }
        }
    }

    private func applySportsPresetExposure(_ preset: SportsPhotoPreset, settleAfterReconfigure: Bool = false) {
        guard mode == .sportsPhoto, let cfg = config, cfg.customExposure else {
            toast("当前镜头不支持运动摄影手动快门")
            return
        }
        let preferred = min(max(preset.shutter, cfg.shutterRange.lowerBound), cfg.shutterRange.upperBound)
        beginSceneMetering(preferredShutter: preferred, sportsPreset: preset,
                           waitForFreshScene: settleAfterReconfigure)
    }

    private func applyMatchVideoExposure() {
        guard mode == .matchVideo, let cfg = config, cfg.customExposure else {
            toast("当前镜头不支持比赛视频手动快门")
            return
        }
        let fps = selectedVideo?.fps ?? 50
        let preferred = min(max(1.0 / (Double(fps) * 2.0), cfg.shutterRange.lowerBound), cfg.shutterRange.upperBound)
        beginSceneMetering(preferredShutter: preferred, fps: fps)
    }

    func setPreMatchClipLength(_ length: PreMatchClipLength) {
        guard mode == .preMatchVideo, !recording else { return }
        preMatchClipLength = length
        Haptics.tick()
    }

    func remeasurePreMatchMedia() {
        guard mode == .preMatchPhoto || mode == .preMatchVideo, !recording else { return }
        preparePreMatchMedia()
    }

    private func preparePreMatchMedia() {
        guard mode == .preMatchPhoto || mode == .preMatchVideo else { return }
        preMatchMeterTask?.cancel()
        preMatchMetering = true
        preMatchExposureLocked = false

        var auto = controls
        auto.iso = nil
        auto.shutter = nil
        auto.lens = nil
        auto.kelvin = nil
        auto.tint = 0
        auto.ev = 0
        if mode == .preMatchPhoto {
            auto.zoom = min(2, service.device?.maxAvailableVideoZoomFactor ?? 2)
            zoomFactor = auto.zoom
        }
        setControls(auto)
        service.unlockAutoExposureAndWhiteBalance()
        toast("PRE-MATCH · 测光与白平衡…")

        preMatchMeterTask = Task { [weak self] in
            guard let self else { return }
            // Give AE/AWB enough time to settle on the fixed lineup position.
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard !Task.isCancelled, self.mode == .preMatchPhoto || self.mode == .preMatchVideo else { return }

            if self.mode == .preMatchVideo, let cfg = self.config, cfg.customExposure {
                let fps = self.selectedVideo?.fps ?? 50
                let targetShutter = min(max(1.0 / (Double(fps) * 2.0), cfg.shutterRange.lowerBound), cfg.shutterRange.upperBound)
                let autoISO = self.live.iso > 0 ? self.live.iso : cfg.isoRange.lowerBound
                let autoShutter = self.live.shutter > 0 ? self.live.shutter : targetShutter
                let sceneExposure = max(Double(autoISO) * autoShutter, 1e-9)
                var iso = Float(sceneExposure / max(targetShutter, 1e-9))
                var shutter = targetShutter

                if iso < cfg.isoRange.lowerBound {
                    iso = cfg.isoRange.lowerBound
                    shutter = min(max(sceneExposure / Double(iso), cfg.shutterRange.lowerBound), targetShutter)
                } else if iso > cfg.isoRange.upperBound {
                    iso = cfg.isoRange.upperBound
                    shutter = min(max(sceneExposure / Double(iso), targetShutter), cfg.shutterRange.upperBound)
                }

                var locked = self.controls
                locked.iso = iso
                locked.shutter = shutter
                locked.lens = nil
                locked.kelvin = self.live.kelvin > 0 ? self.live.kelvin : nil
                locked.tint = 0
                self.setControls(locked)
            } else {
                self.service.lockAutoExposureAndWhiteBalance()
            }

            self.preMatchMetering = false
            self.preMatchExposureLocked = true
            if self.mode == .preMatchPhoto {
                self.toast("阵容照片 · 2× · 曝光/WB已锁")
            } else {
                let fps = self.selectedVideo?.fps ?? 50
                self.toast("阵容视频 · 4K\(fps) · 1/\(fps * 2) · WB已锁")
            }
        }
    }

    func swipeMode(_ dir: Int) {
        guard let i = Self.modes.firstIndex(of: mode) else { return }
        let j = min(max(i + dir, 0), Self.modes.count - 1)
        if j != i { setMode(Self.modes[j]) }
    }

    func toggleNight() {
        Haptics.tap()
        night.toggle()
        nightSuggested = false
    }

    // ---- controls ---------------------------------------------------------------------------
    func setControls(_ c: ManualControls) {
        controls = c
        service.apply(applyTorch(c))
    }

    func selectProParam(_ p: ProParam) { proParam = proParam == p ? nil : p }

    func tapFocus(at layerPoint: CGPoint) {
        if controlsOpen { toggleControls(); return }
        if focus?.locked == true {   // a tap releases the lock
            clearFocus()
            return
        }
        placeFocus(layerPoint, lock: false)
    }

    func lockFocus(at layerPoint: CGPoint) {
        Haptics.confirm()
        placeFocus(layerPoint, lock: true)
    }

    private func placeFocus(_ p: CGPoint, lock: Bool) {
        let keep = mode.isPro && controls.manualExposure
        service.focus(atLayerPoint: p, keepManualExposure: keep, lock: lock)
        focusEpoch += 1
        focus = FocusPoint(point: p, locked: lock, epoch: focusEpoch)
        focusTask?.cancel()
        guard !lock else { return }
        let epoch = focusEpoch
        focusTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            guard !Task.isCancelled, let self, self.focus?.epoch == epoch else { return }
            self.clearFocus()
        }
    }

    func clearFocus() {
        focusTask?.cancel()
        focus = nil
        service.resetFocus(keepManualExposure: mode.isPro && controls.manualExposure)
    }

    /// Sun slider: drag distance (fraction of the preview height, up = brighter) to EV.
    func dragExposure(by fraction: CGFloat) {
        guard let cfg = config else { return }
        let range = cfg.evRange
        let step = Float(1.0 / 3.0)
        let raw = controls.ev + Float(-fraction) * (range.upperBound - range.lowerBound) * 0.8
        let snapped = (raw / step).rounded() * step
        let v = min(max(snapped, max(range.lowerBound, -4)), min(range.upperBound, 4))
        if abs(v - controls.ev) > 0.01 {
            Haptics.tick()
            controls.ev = v
            service.setExposureBias(v)
        }
        if let f = focus, !f.locked { placeFocusKeepAlive(f) }
    }

    func setExposure(_ ev: Float) {
        controls.ev = ev
        service.setExposureBias(ev)
    }

    /// Keeps the indicator up while the user is still adjusting it.
    private func placeFocusKeepAlive(_ f: FocusPoint) {
        focusTask?.cancel()
        let epoch = f.epoch
        focusTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            guard !Task.isCancelled, let self, self.focus?.epoch == epoch else { return }
            self.clearFocus()
        }
    }

    // ---- quick controls -----------------------------------------------------------------------
    func toggleControls() {
        Haptics.tap()
        withAnimation(Motion.standard) {
            controlsOpen.toggle()
            if !controlsOpen { quick = nil }
        }
    }

    func selectQuick(_ q: QuickControl) {
        Haptics.tick()
        withAnimation(Motion.standard) { quick = quick == q ? nil : q }
    }

    func setFlash(_ f: FlashMode) {
        flash = f
        service.apply(applyTorch(controls))
    }

    func setAspect(_ a: PhotoAspect) {
        guard a != settings.aspect else { return }
        settings.aspect = a
    }

    func setAperture(_ f: Float) { settings.portraitAperture = min(max(f, 1.4), 16) }

    func setTimer(_ t: Int) { settings.timerSeconds = t }

    /// Video resolution / frame-rate pills.
    func cycleVideoResolution() {
        guard let sel = selectedVideo else { return }
        let sizes = Array(Set(videoModes.map { "\($0.width)x\($0.height)" }))
            .compactMap { k -> (Int32, Int32)? in
                let p = k.split(separator: "x").compactMap { Int32($0) }
                return p.count == 2 ? (p[0], p[1]) : nil
            }
            .sorted { Int($0.0) * Int($0.1) > Int($1.0) * Int($1.1) }
        guard let i = sizes.firstIndex(where: { $0 == (sel.width, sel.height) }), sizes.count > 1 else { return }
        let next = sizes[(i + 1) % sizes.count]
        let m = videoModes.filter { $0.width == next.0 && $0.height == next.1 }.min { abs($0.fps - sel.fps) < abs($1.fps - sel.fps) }
        if let m { Haptics.tick(); settings.videoModeKey = m.id }
    }

    func cycleVideoFps() {
        guard let sel = selectedVideo else { return }
        let rates = videoModes.filter { $0.width == sel.width && $0.height == sel.height }.sorted { $0.fps < $1.fps }
        guard let i = rates.firstIndex(of: sel), rates.count > 1 else { return }
        Haptics.tick()
        settings.videoModeKey = rates[(i + 1) % rates.count].id
    }

    // ---- zoom wheel -----------------------------------------------------------------------------
    /// Displayed zoom range (1 = main camera).
    var zoomRange: ClosedRange<CGFloat> {
        if usesPhysicalLens, let first = lenses.first, let last = lenses.last {
            return first.factor...max(first.factor + 0.1, min(last.factor * 6, max(30, last.factor * 2)))
        }
        let base = zoomStops.first { abs($0.factor - 1) < 0.01 }?.deviceZoom ?? 1
        let lo = (config?.minZoom ?? 1) / base
        let hi = min(config?.maxZoom ?? 10, base * 30) / base
        return lo...max(lo + 0.1, hi)
    }

    func setZoomFactor(_ f: CGFloat) {
        let r = zoomRange
        let t = min(max(f, r.lowerBound), r.upperBound)
        guard zoomFactor > 0 else { return }
        pinch(t / zoomFactor)
    }

    func cycleFlash() {
        Haptics.tap()
        switch flash {
        case .off: flash = mode.isVideo ? .torch : .auto
        case .auto: flash = .on
        case .on: flash = .torch
        case .torch: flash = .off
        }
        service.apply(applyTorch(controls))
    }

    func cycleTimer() {
        settings.timerSeconds = settings.timerSeconds == 0 ? 3 : (settings.timerSeconds == 3 ? 10 : 0)
    }

    func savePreset(_ name: String) {
        let c = controls
        var list = presets.filter { $0.name != name }
        list.append(ProPreset(name: name, iso: c.iso, shutter: c.shutter, ev: c.ev, lens: c.lens, kelvin: c.kelvin, tint: c.tint))
        presets = list
        AppSettings.savePresets(list)
        toast("Preset \"\(name)\" saved")
    }

    func applyPreset(_ p: ProPreset) {
        var c = controls
        c.iso = p.iso
        c.shutter = p.shutter
        c.ev = p.ev
        c.lens = p.lens
        c.kelvin = p.kelvin
        c.tint = p.tint
        setControls(c)
        sheet = nil
    }

    func deletePreset(_ p: ProPreset) {
        presets.removeAll { $0.name == p.name }
        AppSettings.savePresets(presets)
    }

    func loadHardwareReport() {
        let svc = service
        let extra: [(String, String)] = [
            ("Imaging core", String(cString: lumen_core_version())),
            ("AI models", "denoise \(ai.hasDenoiser ? "✓" : "–") · AI zoom \(ai.hasUpscaler ? "✓" : "–") · portrait \(ai.hasSegmenter ? "✓" : "–")"),
            ("Thermal state", "\(ProcessInfo.processInfo.thermalState.rawValue) (0 nominal … 3 critical)"),
            ("", ""),
        ]
        if !cameraAvailable {
            hardwareRows = extra + [("Camera", "None on this device (Simulator): controls use stand-in values")]
            return
        }
        svc.queue.async { [weak self] in
            let rows = svc.hardwareReport()
            Task { @MainActor in self?.hardwareRows = extra + rows }
        }
    }

    /// Latest Lumen capture for the thumbnail (also after the gallery deleted something).
    func refreshThumbnail() {
        guard PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized ||
                PHPhotoLibrary.authorizationStatus(for: .readWrite) == .limited else { return }
        Task.detached(priority: .utility) {
            let first = LumenAssets.fetch().first
            guard let a = first else {
                await MainActor.run { self.thumbnail = nil }
                return
            }
            let img = await GalleryImages.image(a, side: 256)
            await MainActor.run { self.thumbnail = img }
        }
    }

    func toast(_ text: String) {
        message = text
        messageTask?.cancel()
        messageTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_600_000_000)
            if !Task.isCancelled, self?.message == text { self?.message = nil }
        }
    }

    // ---- shutter ----------------------------------------------------------------------------
    func startSportsStillBurst() {
        guard mode == .sportsPhoto, !busy, !footballMetering, !sportsBursting else {
            Haptics.reject()
            if footballMetering { toast("测光中，稳定后再拍") }
            return
        }
        sportsBursting = true
        busyText = "SPORTS BURST · 连拍中"
        message = "SPORTS BURST · 松手停止"
        service.beginSportsPhotoBurst()
        Haptics.heavy()
    }

    func stopSportsStillBurst() {
        guard sportsBursting else { return }
        sportsBursting = false
        busy = true
        busyText = "保存真实照片连拍…"
        shutterTick += 1
        let ctx = shotContext()
        Task {
            let result = await service.endSportsPhotoBurst()
            do {
                var sportsCtx = ctx
                sportsCtx.settings.photoEngine = .apple
                sportsCtx.settings.saveRaw = false
                sportsCtx.settings.maxResolution = false
                let out = try await pipeline.finishSportsBurst(ctx: sportsCtx,
                                                              frames: result.frames,
                                                              elapsed: result.elapsed)
                thumbnail = out.thumbnail ?? thumbnail
                lastPreview = out.preview ?? lastPreview
                toast(out.message)
            } catch {
                toast("SPORTS BURST 失败: \(error.localizedDescription)")
            }
            busy = false
            busyText = ""
            progress = 0
        }
    }

    func shutter() {
        guard cameraAvailable else { Haptics.reject(); toast("This device has no camera to capture with"); return }
        if sportsBursting { return }
        if preMatchMetering && (mode == .preMatchPhoto || mode == .preMatchVideo) {
            Haptics.reject()
            toast("PRE-MATCH · 测光与白平衡中")
            return
        }
        if footballMetering && (mode == .sportsPhoto || mode == .matchVideo) {
            Haptics.reject()
            toast("测光中，稳定后再拍")
            return
        }
        if busy {
            if mode == .astro { astroCancel.value = true }
            return
        }
        if mode.isVideo {
            if recording { stopRecording() } else { startRecording() }
            return
        }
        Task {
            for i in stride(from: settings.timerSeconds, to: 0, by: -1) {
                countdown = i
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
            countdown = 0
            await takePhoto()
        }
    }

    private func shotContext() -> ShotContext {
        ShotContext(settings: settings, angle: service.captureRotationAngle, mirrored: front,
                    zoom: usesPhysicalLens ? controls.zoom : 1,
                    kelvin: mode.isPro ? controls.kelvin : nil, tint: controls.tint, aspect: settings.aspect)
    }

    private func progressHandler() -> @Sendable (String, Float) -> Void {
        { @Sendable [weak self] text, p in
            Task { @MainActor in
                self?.busyText = text
                self?.progress = p
            }
        }
    }

    private func takePhoto() async {
        guard !busy else { return }
        busy = true
        busyText = mode == .astro || night ? "Hold still" : ""
        progress = 0
        Haptics.confirm()
        shutterTick += 1
        defer {
            busy = false
            busyText = ""
            progress = 0
        }
        let ctx = shotContext()
        let raw = config?.bayerRaw == true
        do {
            let out: CaptureOutput
            switch mode {
            case .sportsPhoto:
                var sportsCtx = ctx
                sportsCtx.settings.photoEngine = .apple
                sportsCtx.settings.saveRaw = false
                sportsCtx.settings.maxResolution = false
                busyText = "\(sportsPreset.rawValue) · 单张"
                out = try await pipeline.apple(ctx: sportsCtx, flash: .off, mode: .sportsPhoto, aperture: 0)
            case .preMatchPhoto:
                var portraitCtx = ctx
                portraitCtx.settings.photoEngine = .apple
                portraitCtx.settings.saveRaw = false
                busyText = "阵容照片"
                let captured = try await pipeline.apple(ctx: portraitCtx, flash: .off, mode: .preMatchPhoto, aperture: 0)
                out = CaptureOutput(
                    thumbnail: captured.thumbnail,
                    preview: captured.preview,
                    message: "阵容照片 · 2× · \(captured.message)"
                )
            case .astro:
                guard raw else { throw CameraError.noRaw }
                astroCancel.value = false
                let flag = astroCancel
                out = try await pipeline.astro(ctx: ctx, onProgress: { @Sendable [weak self] p in
                    Task { @MainActor in
                        self?.busyText = p.text
                        self?.progress = p.total > 0 ? Float(p.frame) / Float(p.total) : 0
                        if let pv = p.preview { self?.astroPreview = pv }
                    }
                }, cancelled: { flag.value })
            case .portrait:
                out = try await pipeline.apple(ctx: ctx, flash: flash, mode: .portrait, aperture: settings.portraitAperture)
            case .pro where settings.saveRaw && raw && settings.photoEngine != .proRAW:
                out = try await pipeline.proRaw(ctx: ctx)
            default:
                let lumen = (settings.photoEngine == .lumen || night || mode == .pro) && settings.photoEngine != .proRAW
                if lumen && raw && flash != .on {
                    let plan = pipeline.planBurst(night: night, settings: settings,
                                                  manualISO: mode == .pro ? controls.iso : nil,
                                                  manualShutter: mode == .pro ? controls.shutter : nil)
                    out = try await pipeline.lumenBurst(plan: plan, night: night, ctx: ctx, progress: progressHandler())
                } else {
                    out = try await pipeline.apple(ctx: ctx, flash: flash, mode: mode, aperture: 0)
                }
            }
            thumbnail = out.thumbnail ?? thumbnail
            lastPreview = out.preview ?? lastPreview
            astroPreview = nil
            toast(out.message)
        } catch {
            astroPreview = nil
            toast("Capture failed: \(error.localizedDescription)")
        }
    }

    // ---- video ------------------------------------------------------------------------------
    private func autoBitrate(_ m: VideoModeOption, _ codec: VideoCodecChoice) -> Int {
        let bpp: Double = codec == .h264 ? 0.5 : 0.35
        let v = Double(m.width) * Double(m.height) * Double(min(m.fps, 60)) * bpp
        return Int(min(max(v, 8_000_000), 800_000_000))
    }

    private func startRecording() {
        guard let vmode = selectedVideo ?? videoModes.first else { toast("No video format"); return }
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd_HHmmss"
        let prefix = mode == .preMatchVideo ? "PREMATCH" : "VID"
        let base = "\(prefix)_\(f.string(from: Date()))"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(base).mov")
        let st = settings
        let bitrate = st.bitrateMbps > 0 ? st.bitrateMbps * 1_000_000 : autoBitrate(vmode, st.videoCodec)
        let svc = service
        busy = true
        svc.queue.async { [weak self] in
            do {
                try svc.startRecording(to: url, codec: st.videoCodec, bitrate: bitrate, pcmAudio: st.pcmAudio)
                Task { @MainActor in
                    guard let self else { return }
                    self.busy = false
                    Haptics.confirm()
                    if st.gyroLog, self.gyro.available {
                        self.gyro.start()
                        self.gyroRecording = true
                        self.gyroClip = GyroLogger.Clip(name: base, startUptime: ProcessInfo.processInfo.systemUptime, front: self.front,
                                                        width: Int(vmode.width), height: Int(vmode.height), fps: vmode.fps)
                    }
                    self.recording = true
                    self.recordSeconds = 0
                    self.recordTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                        Task { @MainActor in self?.recordSeconds += 1 }
                    }
                    self.preMatchStopTask?.cancel()
                    if self.mode == .preMatchVideo {
                        let seconds = self.preMatchClipLength.rawValue
                        self.preMatchStopTask = Task { [weak self] in
                            try? await Task.sleep(nanoseconds: UInt64(seconds) * 1_000_000_000)
                            guard !Task.isCancelled, let self, self.recording, self.mode == .preMatchVideo else { return }
                            self.stopRecording()
                        }
                    }
                    let rate = self.config?.bitrateControl == true && st.videoCodec != .proRes422HQ && !st.videoCodec.isProResRAW
                        ? " · \(bitrate / 1_000_000) Mb/s" : ""
                    self.toast("\(vmode.label) · \(st.videoCodec.rawValue)\(rate) · \(st.videoColor.rawValue)")
                }
            } catch {
                Task { @MainActor in
                    self?.busy = false
                    self?.toast("Recording failed: \(error.localizedDescription)")
                }
            }
        }
    }

    private func stopRecording() {
        preMatchStopTask?.cancel()
        preMatchStopTask = nil
        Haptics.confirm()
        if gyroRecording { gyro.stop(); gyroRecording = false }
        recordTimer?.invalidate()
        recordTimer = nil
        recording = false
        busy = true
        busyText = "Saving video"
        Task {
            if let url = await service.stopRecording() {
                if let clip = gyroClip {
                    let started = service.recordingStartUptime
                    let c = GyroLogger.Clip(name: clip.name, startUptime: started > 0 ? started : clip.startUptime, front: clip.front,
                                            width: clip.width, height: clip.height, fps: clip.fps)
                    let n = gyro.sampleCount
                    if gyro.save(c) != nil { toast("Gyro data saved: Files › Lumen › Gyro (\(n) samples)") }
                    gyroClip = nil
                }
                if let t = await PhotoLibrary.videoThumbnail(url) { thumbnail = t; lastPreview = t }
                do { try await PhotoLibrary.saveVideo(url) } catch { toast("Save failed: \(error.localizedDescription)") }
            } else {
                toast("Recording failed")
            }
            busy = false
            busyText = ""
        }
    }
}
