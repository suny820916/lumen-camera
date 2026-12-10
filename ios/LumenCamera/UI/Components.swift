import SwiftUI

// MARK: - top bar

/// Flash on the left, the mode's key setting in the centre, the controls chevron and Settings
/// on the right. No plates behind the glyphs: a soft shadow keeps them readable.
struct TopBar<Centre: View>: View {
    let flash: FlashMode
    let flashAvailable: Bool
    let controlsOpen: Bool
    let rotation: Double
    let onFlash: () -> Void
    let onChevron: () -> Void
    let onSettings: () -> Void
    @ViewBuilder let centre: () -> Centre

    var body: some View {
        HStack(spacing: 0) {
            if flashAvailable {
                GlyphButton(system: flashSymbol(flash), tint: flash == .off ? .white : LumenColors.accent, rotation: rotation,
                            label: "Flash \(flash.rawValue)", action: onFlash)
            } else {
                Color.clear.frame(width: 44, height: 44)
            }
            Spacer(minLength: 4)
            centre()
            Spacer(minLength: 4)
            GlyphButton(system: "chevron.up", tint: controlsOpen ? LumenColors.accent : .white, rotation: controlsOpen ? 180 : 0,
                        label: controlsOpen ? "Hide controls" : "Show controls", action: onChevron)
            GlyphButton(system: "gearshape", tint: .white, rotation: rotation, label: "Settings", action: onSettings)
        }
        .padding(.horizontal, 8)
        .frame(height: 52)
    }
}

func flashSymbol(_ f: FlashMode) -> String {
    switch f {
    case .off: return "bolt.slash.fill"
    case .auto: return "bolt.badge.automatic.fill"
    case .on: return "bolt.fill"
    case .torch: return "flashlight.on.fill"
    }
}

struct GlyphButton: View {
    let system: String
    var tint: Color = .white
    var rotation: Double = 0
    let label: String
    var size: CGFloat = 19
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: system)
                .font(.system(size: size, weight: .medium))
                .foregroundStyle(tint)
                .overlayShadow()
                .turned(rotation)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel(label)
    }
}

/// Small capsule in the top bar (recording time, video format, aperture, Night, RAW).
struct StatusPill: View {
    let text: String
    var active = false
    let label: String
    var filled: Color? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        let bg = filled ?? (active ? LumenColors.accent : Color.clear)
        let fg: Color = filled != nil ? .white : (active ? .black : .white)
        let pill = Text(text)
            .font(LumenType.control)
            .foregroundStyle(fg)
            .padding(.horizontal, 11)
            .padding(.vertical, 5)
            .background(Capsule().fill(bg))
            .overlay(Capsule().stroke(.white.opacity(active || filled != nil ? 0 : 0.75), lineWidth: 1))
            .shadow(color: .black.opacity(active || filled != nil ? 0 : 0.35), radius: 2)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        if let action {
            Button { Haptics.tap(); action() } label: { pill }
                .buttonStyle(PressableStyle())
                .accessibilityLabel(label)
        } else {
            pill.accessibilityLabel(label)
        }
    }
}

// MARK: - quick control strip

struct QuickItem: Identifiable {
    let control: QuickControl
    let symbol: String
    let label: String
    let active: Bool
    var id: String { control.rawValue }
}

/// Replaces the mode carousel while the chevron is open.
struct ControlStrip: View {
    let items: [QuickItem]
    let selected: QuickControl?
    let rotation: Double
    let onSelect: (QuickControl) -> Void

    var body: some View {
        CenteredRow(height: 64) {
            HStack(spacing: 6) {
                ForEach(items) { it in
                    let sel = it.control == selected
                    Button { onSelect(it.control) } label: {
                        VStack(spacing: 3) {
                            Image(systemName: it.symbol)
                                .font(.system(size: 18, weight: .medium))
                                .foregroundStyle(sel ? .black : (it.active ? LumenColors.accent : .white))
                                .frame(width: 40, height: 40)
                                .background(Circle().fill(sel ? LumenColors.accent : Color.black.opacity(0.28)))
                                .turned(rotation)
                            Text(it.label)
                                .font(LumenType.controlSmall)
                                .foregroundStyle(sel || it.active ? LumenColors.accent : .white)
                                .overlayShadow()
                                .lineLimit(1)
                        }
                        .frame(minWidth: 56)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PressableStyle())
                    .accessibilityLabel("Control \(it.control.rawValue)")
                }
            }
            .padding(.horizontal, 16)
        }
    }
}

/// A row of choices (Off / Auto / On …) for the selected quick control.
struct ChoiceRow<T: Hashable>: View {
    let options: [(String, T)]
    let selected: T
    let labelPrefix: String
    let onSelect: (T) -> Void
    @Namespace private var ns

    var body: some View {
        CenteredRow(height: 48) {
            HStack(spacing: 4) {
                ForEach(options.indices, id: \.self) { i in
                    let opt = options[i]
                    let sel = opt.1 == selected
                    Button {
                        Haptics.tick()
                        withAnimation(Motion.snappy) { onSelect(opt.1) }
                    } label: {
                        Text(opt.0)
                            .font(LumenType.control)
                            .foregroundStyle(sel ? .black : .white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background {
                                if sel { Capsule().fill(LumenColors.accent).matchedGeometryEffect(id: "sel", in: ns) }
                            }
                            .contentShape(Capsule())
                    }
                    .buttonStyle(PressableStyle(scale: 0.95))
                    .accessibilityLabel("\(labelPrefix) \(opt.0)")
                }
            }
            .padding(4)
            .background(Capsule().fill(Color.black.opacity(0.32)))
            .padding(.horizontal, 16)
        }
    }
}

/// Horizontal ruler dial: drag to move through `labels`, a detent tick per step.
struct RulerDial: View {
    let labels: [String]
    let index: Int
    var label = "Dial"
    let onIndex: (Int) -> Void
    @State private var startIndex: Int?
    private let spacing: CGFloat = 12

    var body: some View {
        let idx = min(max(index, 0), max(0, labels.count - 1))
        VStack(spacing: 2) {
            Text(labels.isEmpty ? "" : labels[idx])
                .font(LumenType.mono)
                .foregroundStyle(LumenColors.accent)
                .overlayShadow()
                .contentTransition(.numericText())
                .animation(Motion.snappy, value: idx)
            Canvas { ctx, size in
                let cx = size.width / 2
                for i in labels.indices {
                    let x = cx + CGFloat(i - idx) * spacing
                    if x < -2 || x > size.width + 2 { continue }
                    let fadeEdge: CGFloat = 1 - min(1, abs(x - cx) / (size.width / 2))
                    let major = i % 3 == 0
                    let base: CGFloat = major ? 0.95 : 0.55
                    let alpha = Double(base * (0.25 + 0.75 * fadeEdge))
                    var p = Path()
                    p.move(to: CGPoint(x: x, y: i == idx ? 2 : (major ? 7 : 13)))
                    p.addLine(to: CGPoint(x: x, y: size.height - 3))
                    let c: Color = i == idx ? LumenColors.accent : Color.white.opacity(alpha)
                    ctx.stroke(p, with: .color(c), style: StrokeStyle(lineWidth: i == idx ? 2.5 : 1.3, lineCap: .round))
                }
            }
            .frame(height: 30)
            .shadow(color: .black.opacity(0.4), radius: 1.5)
        }
        .padding(.vertical, 4)
        .padding(.horizontal, 12)
        .contentShape(Rectangle())
        .gesture(
                DragGesture(minimumDistance: 2)
                    .onChanged { v in
                        if startIndex == nil { startIndex = idx }
                        let steps = Int((-v.translation.width / spacing).rounded())
                        let n = min(max((startIndex ?? idx) + steps, 0), labels.count - 1)
                        if n != idx {
                            Haptics.tick()
                            onIndex(n)
                        }
                    }
                    .onEnded { _ in startIndex = nil }
        )
        .accessibilityElement()
        .accessibilityLabel(label)
        .accessibilityValue(labels.isEmpty ? "" : labels[idx])
        .accessibilityAdjustableAction { dir in
            switch dir {
            case .increment: if idx + 1 < labels.count { onIndex(idx + 1) }
            case .decrement: if idx > 0 { onIndex(idx - 1) }
            @unknown default: break
            }
        }
    }
}

// MARK: - zoom

/// Lens pills; drag sideways (or long-press a pill) for the continuous zoom wheel.
struct ZoomControl: View {
    let stops: [ZoomStop]
    let factor: CGFloat
    let range: ClosedRange<CGFloat>
    let rotation: Double
    let onStop: (ZoomStop) -> Void
    let onFactor: (CGFloat) -> Void
    @State private var wheel = false
    @State private var startFactor: CGFloat?
    @State private var hideTask: Task<Void, Never>?

    var body: some View {
        ZStack {
            if wheel {
                ZoomWheel(stops: stops, factor: factor, range: range)
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
            } else if !stops.isEmpty {
                let active = stops.min { abs($0.factor - factor) < abs($1.factor - factor) }
                HStack(spacing: 4) {
                    ForEach(stops) { s in
                        let sel = s == active
                        Button { Haptics.tick(); onStop(s) } label: {
                            Text(sel ? Format.zoom(factor) : ZoomStop.label(s.factor))
                                .font(.system(size: sel ? 13 : 12, weight: .semibold).monospacedDigit())
                                .foregroundStyle(sel ? LumenColors.accent : .white)
                                .turned(rotation)
                                .frame(width: 42, height: 42)
                                .background(Circle().fill(Color.black.opacity(sel ? 0.4 : 0.24)))
                                .scaleEffect(sel ? 1 : 0.82)
                                .animation(Motion.bouncy, value: sel)
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .simultaneousGesture(LongPressGesture(minimumDuration: 0.35).onEnded { _ in Haptics.tap(); showWheel() })
                        .accessibilityLabel("Zoom \(ZoomStop.label(s.factor))")
                    }
                }
                .padding(4)
                .background(Capsule().fill(Color.black.opacity(0.16)))
                .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 58)
        .contentShape(Rectangle())
        .simultaneousGesture(
            DragGesture(minimumDistance: 8)
                .onChanged { v in
                    guard abs(v.translation.width) > abs(v.translation.height) else { return }
                    if startFactor == nil { startFactor = factor; showWheel(keep: true) }
                    // logarithmic: equal drags give equal zoom ratios
                    let lo: CGFloat = max(range.lowerBound, 0.1)
                    let hi: CGFloat = max(range.upperBound, lo + 0.01)
                    let perPt: CGFloat = log(hi / lo) / 360
                    let start: CGFloat = startFactor ?? factor
                    let scaled: CGFloat = start * exp(-v.translation.width * perPt)
                    let nf: CGFloat = min(max(scaled, lo), hi)
                    let before = stops.filter { $0.factor <= factor }.count
                    let after = stops.filter { $0.factor <= nf }.count
                    if before != after { Haptics.tick() }
                    onFactor(nf)
                }
                .onEnded { _ in
                    startFactor = nil
                    showWheel()
                }
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Zoom wheel")
    }

    private func showWheel(keep: Bool = false) {
        withAnimation(Motion.fade) { wheel = true }
        hideTask?.cancel()
        guard !keep else { return }
        hideTask = Task {
            try? await Task.sleep(nanoseconds: 1_600_000_000)
            if !Task.isCancelled { withAnimation(Motion.fade) { wheel = false } }
        }
    }
}

private struct ZoomWheel: View {
    let stops: [ZoomStop]
    let factor: CGFloat
    let range: ClosedRange<CGFloat>

    var body: some View {
        Canvas { ctx, size in
            let cx = size.width / 2
            let lo: CGFloat = max(range.lowerBound, 0.1)
            let hi: CGFloat = max(range.upperBound, lo + 0.01)
            let pxPerLn: CGFloat = size.width / 2.2
            func x(_ v: CGFloat) -> CGFloat { cx + log(v / factor) * pxPerLn }
            // minor ticks every 0.1 below 2×, every 0.5 to 10×, every 1 above
            var v: CGFloat = (lo * 10).rounded(.up) / 10
            while v <= hi + 0.001 {
                let px = x(v)
                if px >= 0 && px <= size.width {
                    var p = Path()
                    p.move(to: CGPoint(x: px, y: size.height - 16))
                    p.addLine(to: CGPoint(x: px, y: size.height - 8))
                    let fade: CGFloat = 1 - min(1, abs(px - cx) / (size.width / 2))
                    ctx.stroke(p, with: .color(Color.white.opacity(Double(0.25 + 0.5 * fade))), lineWidth: 1)
                }
                v += v < 2 ? 0.1 : (v < 10 ? 0.5 : 1)
            }
            for s in stops {
                let px = x(s.factor)
                guard px >= 0 && px <= size.width else { continue }
                var p = Path()
                p.move(to: CGPoint(x: px, y: size.height - 22))
                p.addLine(to: CGPoint(x: px, y: size.height - 6))
                ctx.stroke(p, with: .color(.white), lineWidth: 2)
                ctx.draw(Text(ZoomStop.label(s.factor)).font(LumenType.controlSmall).foregroundColor(.white),
                         at: CGPoint(x: px, y: size.height - 32))
            }
            var c = Path()
            c.move(to: CGPoint(x: cx, y: 4))
            c.addLine(to: CGPoint(x: cx, y: size.height - 4))
            ctx.stroke(c, with: .color(LumenColors.accent), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
        }
        .overlay(alignment: .top) {
            Text(Format.zoom(factor))
                .font(LumenType.control).foregroundStyle(.black)
                .padding(.horizontal, 8).padding(.vertical, 2)
                .background(Capsule().fill(LumenColors.accent))
                .offset(y: -10)
        }
        .shadow(color: .black.opacity(0.5), radius: 1.5)
        .padding(.horizontal, 8)
    }
}

// MARK: - modes

/// Mode names on a strip that follows the finger; tap or swipe to change, MORE for lenses.
struct ModeCarousel: View {
    let modes: [CaptureMode]
    let current: CaptureMode
    let enabled: Bool
    let onSelect: (CaptureMode) -> Void
    let onMore: () -> Void
    @State private var drag: CGFloat = 0
    @State private var widths: [CaptureMode: CGFloat] = [:]
    private let gap: CGFloat = 22

    var body: some View {
        GeometryReader { geo in
            let idx = modes.firstIndex(of: current) ?? 0
            let w = { (m: CaptureMode) in widths[m] ?? 60 }
            let before = modes.prefix(idx).reduce(CGFloat(0)) { $0 + w($1) + gap }
            let offset = geo.size.width / 2 - before - w(current) / 2 + drag
            HStack(spacing: gap) {
                ForEach(modes) { m in
                    Button { if enabled && m != current { Haptics.tick(); onSelect(m) } } label: {
                        Text(m.title)
                            .font(.system(size: 13, weight: .semibold))
                            .kerning(0.8)
                            .foregroundStyle(m == current ? LumenColors.accent : .white)
                            .overlayShadow()
                            .fixedSize()
                            .padding(.vertical, 10)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .background(GeometryReader { g in Color.clear.preference(key: ModeWidthKey.self, value: [m: g.size.width]) })
                    .accessibilityAddTraits(m == current ? .isSelected : [])
                    .accessibilityLabel("Mode \(m.rawValue)")
                }
                Button { Haptics.tap(); onMore() } label: {
                    Text("MORE")
                        .font(.system(size: 13, weight: .semibold)).kerning(0.8)
                        .foregroundStyle(LumenColors.textDim).overlayShadow().fixedSize()
                        .padding(.vertical, 10)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("More modes")
            }
            .offset(x: offset)
            // full-width hit area: on wide screens the names sit beyond the row's own width
            .frame(width: geo.size.width, height: geo.size.height, alignment: .leading)
            .animation(Motion.standard, value: current)
            .animation(Motion.standard, value: drag == 0)
            .onPreferenceChange(ModeWidthKey.self) { widths = $0 }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 6)
                    .onChanged { v in if enabled { drag = v.translation.width } }
                    .onEnded { v in
                        defer { drag = 0 }
                        guard enabled else { return }
                        let step = Int((-(v.predictedEndTranslation.width) / 70).rounded())
                        let j = min(max(idx + max(-2, min(2, step)), 0), modes.count - 1)
                        if j != idx { Haptics.tick(); onSelect(modes[j]) }
                    }
            )
        }
        .frame(height: 40)
        .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.12),
                                     .init(color: .black, location: 0.88), .init(color: .clear, location: 1)],
                             startPoint: .leading, endPoint: .trailing))
        .opacity(enabled ? 1 : 0.35)
    }
}

private struct ModeWidthKey: PreferenceKey {
    static var defaultValue: [CaptureMode: CGFloat] = [:]
    static func reduce(value: inout [CaptureMode: CGFloat], nextValue: () -> [CaptureMode: CGFloat]) {
        value.merge(nextValue()) { $1 }
    }
}

/// Vertical mode list for the landscape side rail (iPad).
struct ModeColumn: View {
    let modes: [CaptureMode]
    let current: CaptureMode
    let enabled: Bool
    let onSelect: (CaptureMode) -> Void
    let onMore: () -> Void

    var body: some View {
        VStack(alignment: .trailing, spacing: 14) {
            ForEach(modes) { m in
                Button { if enabled { Haptics.tick(); onSelect(m) } } label: {
                    Text(m.title).font(.system(size: 13, weight: .semibold)).kerning(0.8)
                        .foregroundStyle(m == current ? LumenColors.accent : .white).overlayShadow()
                }
                .accessibilityAddTraits(m == current ? .isSelected : [])
                .accessibilityLabel("Mode \(m.rawValue)")
            }
            Button { Haptics.tap(); onMore() } label: {
                Text("MORE").font(.system(size: 13, weight: .semibold)).kerning(0.8).foregroundStyle(LumenColors.textDim)
            }
            .accessibilityLabel("More modes")
        }
        .animation(Motion.standard, value: current)
        .opacity(enabled ? 1 : 0.35)
    }
}

extension CaptureMode {
    var title: String {
        switch self {
        case .astro: return "NIGHT SKY"
        case .proVideo: return "PRO VIDEO"
        default: return rawValue
        }
    }
}

// MARK: - shutter

struct ShutterCluster: View {
    let vertical: Bool
    let mode: CaptureMode
    let recording: Bool
    let busy: Bool
    let progress: Float
    let countdown: Int
    let thumbnail: UIImage?
    let rotation: Double
    let flipEnabled: Bool
    var height: CGFloat = 108
    let onShutter: () -> Void
    let onSportsBurstStart: (() -> Void)?
    let onSportsBurstEnd: (() -> Void)?
    let onGallery: () -> Void
    let onFlip: () -> Void

    var body: some View {
        let thumb = Thumbnail(image: thumbnail, rotation: rotation, action: onGallery).opacity(recording ? 0 : 1)
        let shutter = ShutterButton(mode: mode, recording: recording, busy: busy, progress: progress,
                                   countdown: countdown, action: onShutter,
                                   longPressStart: onSportsBurstStart,
                                   longPressEnd: onSportsBurstEnd)
        let flip = GlyphButton(system: "arrow.triangle.2.circlepath", tint: .white, rotation: rotation, label: "Switch camera", size: 21) {
            Haptics.tap(); onFlip()
        }
        .frame(width: 52, height: 52)
        .background(Circle().fill(Color.black.opacity(0.28)))
        .opacity(flipEnabled && !recording ? 1 : 0.3)
        .disabled(!flipEnabled || recording)
        if vertical {
            VStack(spacing: 28) { flip; shutter; thumb }.frame(width: 96)
        } else {
            HStack {
                thumb
                Spacer()
                shutter
                Spacer()
                flip
            }
            .padding(.horizontal, 32)
            .frame(height: height)
        }
    }
}

private struct Thumbnail: View {
    let image: UIImage?
    let rotation: Double
    let action: () -> Void

    var body: some View {
        Button { Haptics.tap(); action() } label: {
            ZStack {
                RoundedRectangle(cornerRadius: 10).fill(Color.black.opacity(0.3))
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                        .frame(width: 52, height: 52)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                        .transition(.scale(scale: 0.6).combined(with: .opacity))
                        .id(image)
                }
                RoundedRectangle(cornerRadius: 10).stroke(.white.opacity(0.9), lineWidth: 1.5)
            }
            .frame(width: 52, height: 52)
            .turned(rotation)
            .animation(Motion.bouncy, value: image)
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel("Gallery")
    }
}

/// White disc for photos, red for video (morphs into a rounded square while recording),
/// pale blue for Night sky; a progress arc runs round the ring during long captures.
struct ShutterButton: View {
    let mode: CaptureMode
    let recording: Bool
    let busy: Bool
    let progress: Float
    let countdown: Int
    let action: () -> Void
    let longPressStart: (() -> Void)?
    let longPressEnd: (() -> Void)?
    @State private var burstHolding = false
    @State private var sportsTouching = false
    @State private var pressEpoch = 0

    var body: some View {
        Group {
            if mode == .sportsPhoto {
                ShutterFace(mode: mode, recording: recording, busy: busy, progress: progress,
                            countdown: countdown, burstHolding: burstHolding)
                    .contentShape(Circle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { _ in
                                guard !busy else { return }
                                guard !sportsTouching else { return }
                                sportsTouching = true
                                pressEpoch += 1
                                let epoch = pressEpoch
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.28) {
                                    guard sportsTouching, pressEpoch == epoch, !burstHolding else { return }
                                    burstHolding = true
                                    Haptics.heavy()
                                    longPressStart?()
                                }
                            }
                            .onEnded { _ in
                                guard sportsTouching else { return }
                                sportsTouching = false
                                pressEpoch += 1
                                if burstHolding {
                                    burstHolding = false
                                    longPressEnd?()
                                    Haptics.confirm()
                                } else if !busy {
                                    action()
                                }
                            }
                    )
            } else {
                Button(action: action) {
                    ShutterFace(mode: mode, recording: recording, busy: busy, progress: progress,
                                countdown: countdown, burstHolding: false)
                }
                .buttonStyle(ShutterPressStyle())
            }
        }
        .accessibilityLabel(mode == .sportsPhoto ? "Shutter. Tap for single photo, hold for sports burst" : "Shutter")
        .accessibilityValue(mode.isVideo ? (recording ? "Stop recording" : "Record") :
                            (burstHolding ? "Sports burst active" : "Take photo"))
    }
}

private struct ShutterPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .environment(\.shutterPressed, configuration.isPressed)
            .animation(Motion.snappy, value: configuration.isPressed)
    }
}

private struct ShutterPressedKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var shutterPressed: Bool {
        get { self[ShutterPressedKey.self] }
        set { self[ShutterPressedKey.self] = newValue }
    }
}

private struct ShutterFace: View {
    let mode: CaptureMode
    let recording: Bool
    let busy: Bool
    let progress: Float
    let countdown: Int
    let burstHolding: Bool
    @Environment(\.shutterPressed) private var pressed

    var body: some View {
        let fill: Color = mode.isVideo ? LumenColors.record
            : (mode == .astro ? Color(red: 0.84, green: 0.88, blue: 1) : .white)
        ZStack {
            Circle().stroke(burstHolding ? LumenColors.accent : Color.white, lineWidth: burstHolding ? 5 : 4)
                .frame(width: 76, height: 76)
            if busy && progress > 0 {
                Circle().trim(from: 0, to: CGFloat(min(max(progress, 0), 1)))
                    .stroke(LumenColors.accent, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .frame(width: 76, height: 76)
                    .animation(.linear(duration: 0.2), value: progress)
            }
            RoundedRectangle(cornerRadius: recording ? 7 : 31)
                .fill(busy && !recording ? fill.opacity(0.55) : fill)
                .frame(width: recording ? 30 : 62, height: recording ? 30 : 62)
                .scaleEffect(burstHolding ? 0.78 : (pressed ? 0.86 : 1))
            if countdown > 0 {
                Text("\(countdown)").font(.system(size: 28, weight: .bold).monospacedDigit()).foregroundStyle(.black)
                    .contentTransition(.numericText(countsDown: true))
            }
        }
        .frame(width: 80, height: 80)
        .contentShape(Circle())
        .animation(Motion.bouncy, value: recording)
        .animation(Motion.snappy, value: countdown)
    }
}

// MARK: - Pro chips

struct ProValue: Identifiable {
    let param: ProParam
    let value: String
    let auto: Bool
    var available = true
    var id: String { param.rawValue }
}

struct ProChips: View {
    let values: [ProValue]
    let selected: ProParam?
    let onSelect: (ProParam) -> Void
    let onReset: (ProParam) -> Void
    let onPresets: () -> Void

    var body: some View {
        CenteredRow(height: 52) {
            HStack(spacing: 4) {
                ForEach(values) { v in
                    let sel = v.param == selected
                    Button { Haptics.tick(); onSelect(v.param) } label: {
                        VStack(spacing: 1) {
                            Text(v.param.rawValue).font(LumenType.controlSmall)
                                .foregroundStyle(sel ? .black.opacity(0.7) : LumenColors.textDim)
                            Text(v.value).font(LumenType.control)
                                .foregroundStyle(sel ? .black : (v.auto ? .white : LumenColors.accent))
                        }
                        .frame(minWidth: 52)
                        .padding(.horizontal, 6).padding(.vertical, 5)
                        .background(RoundedRectangle(cornerRadius: 10).fill(sel ? LumenColors.accent : Color.black.opacity(0.3)))
                        .opacity(v.available ? 1 : 0.45)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .simultaneousGesture(LongPressGesture(minimumDuration: 0.5).onEnded { _ in Haptics.heavy(); onReset(v.param) })
                    .accessibilityLabel("Pro \(v.param.rawValue)")
                    .accessibilityValue(v.value)
                }
                Button { Haptics.tap(); onPresets() } label: {
                    VStack(spacing: 1) {
                        Text("PRESETS").font(LumenType.controlSmall).foregroundStyle(LumenColors.textDim)
                        Image(systemName: "square.stack").font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                    }
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Color.black.opacity(0.3)))
                }
                .accessibilityLabel("Pro presets")
            }
            .padding(.horizontal, 12)
        }
    }
}

/// A horizontally scrolling row that sits centred when its content is narrower than the
/// screen (iPad, landscape) and scrolls when it is wider (small phones).
struct CenteredRow<Content: View>: View {
    let height: CGFloat
    @ViewBuilder let content: () -> Content

    var body: some View {
        GeometryReader { geo in
            ScrollView(.horizontal, showsIndicators: false) {
                content()
                    .frame(minWidth: geo.size.width)
                    .frame(height: geo.size.height)
            }
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        }
        .frame(height: height)
    }
}

/// Transient hint above the zoom pills (saved, busy, errors).
struct Hint: View {
    let text: String?

    var body: some View {
        ZStack {
            if let text, !text.isEmpty {
                Text(text)
                    .font(LumenType.footnote.weight(.medium))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 14).padding(.vertical, 7)
                    .background(.ultraThinMaterial, in: Capsule())
                    .environment(\.colorScheme, .dark)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .id(text)
            }
        }
        .animation(Motion.standard, value: text)
        .frame(minHeight: 34)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("Hint")
    }
}

/// Focus square with the sun (exposure) slider; turns into AE/AF LOCK on a long press.
struct FocusIndicator: View {
    let focus: FocusPoint?
    let evFraction: CGFloat   // -1 … 1
    @State private var appear = false

    var body: some View {
        GeometryReader { geo in
            if let f = focus {
                let side: CGFloat = 76
                let x = min(max(f.point.x, side / 2 + 4), geo.size.width - side / 2 - 30)
                let y = min(max(f.point.y, side / 2 + 24), geo.size.height - side / 2 - 4)
                ZStack {
                    RoundedRectangle(cornerRadius: 4)
                        .stroke(LumenColors.accent, lineWidth: 1.3)
                        .frame(width: side, height: side)
                        .scaleEffect(appear ? 1 : 1.35)
                        .opacity(appear ? 1 : 0)
                    // sun slider on the right edge
                    let track: CGFloat = side + 34
                    let sy = -evFraction * track / 2
                    Path { p in
                        let c = track / 2
                        p.move(to: CGPoint(x: 0.5, y: 0)); p.addLine(to: CGPoint(x: 0.5, y: max(0, c + sy - 12)))
                        p.move(to: CGPoint(x: 0.5, y: min(track, c + sy + 12))); p.addLine(to: CGPoint(x: 0.5, y: track))
                    }
                    .stroke(LumenColors.accent.opacity(0.8), lineWidth: 1)
                    .frame(width: 1, height: track)
                    .offset(x: side / 2 + 16)
                    Image(systemName: "sun.max.fill")
                        .font(.system(size: 15))
                        .foregroundStyle(LumenColors.accent)
                        .offset(x: side / 2 + 16, y: sy)
                    if f.locked {
                        Text("AE/AF LOCK")
                            .font(LumenType.controlSmall).foregroundStyle(.black)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(RoundedRectangle(cornerRadius: 4).fill(LumenColors.accent))
                            .offset(y: -side / 2 - 18)
                            .transition(.opacity.combined(with: .scale(scale: 0.8)))
                    }
                }
                .shadow(color: .black.opacity(0.35), radius: 1.5)
                .position(x: x, y: y)
                .onAppear { appear = false; withAnimation(Motion.bouncy) { appear = true } }
                .onChange(of: f.epoch) { _, _ in appear = false; withAnimation(Motion.bouncy) { appear = true } }
                .accessibilityElement()
                .accessibilityLabel(f.locked ? "AE/AF lock" : "Focus")
            }
        }
        .allowsHitTesting(false)
        .animation(Motion.fade, value: focus?.locked)
    }
}

struct InfoText: View {
    let text: String
    var color: Color = .white

    var body: some View {
        Text(text)
            .font(LumenType.caption.monospacedDigit())
            .foregroundStyle(color)
            .overlayShadow()
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
    }
}
