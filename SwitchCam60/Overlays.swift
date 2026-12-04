import SwiftUI
import UIKit

// MARK: - Разметка кадра

struct FrameGuideOverlay: View {
    let guide: FrameGuide
    let safeVisible: Bool

    var body: some View {
        switch guide {
        case .off:
            Color.clear
        case .grid:
            GridLinesOverlay()
        case .center:
            CenterMarkOverlay()
        case .safeZone:
            if safeVisible { SafeZoneOverlay() } else { Color.clear }
        }
    }
}

struct GridLinesOverlay: View {
    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            Path { p in
                for i in 1...2 {
                    let x = w * CGFloat(i) / 3
                    p.move(to: CGPoint(x: x, y: 0))
                    p.addLine(to: CGPoint(x: x, y: h))
                    let y = h * CGFloat(i) / 3
                    p.move(to: CGPoint(x: 0, y: y))
                    p.addLine(to: CGPoint(x: w, y: y))
                }
            }
            .stroke(Color.white.opacity(0.4), lineWidth: 0.8)
        }
    }
}

struct CenterMarkOverlay: View {
    var body: some View {
        GeometryReader { geo in
            let c = CGPoint(x: geo.size.width / 2, y: geo.size.height / 2)
            Path { p in
                p.move(to: CGPoint(x: c.x - 14, y: c.y))
                p.addLine(to: CGPoint(x: c.x + 14, y: c.y))
                p.move(to: CGPoint(x: c.x, y: c.y - 14))
                p.addLine(to: CGPoint(x: c.x, y: c.y + 14))
                p.addEllipse(in: CGRect(x: c.x - 26, y: c.y - 26, width: 52, height: 52))
            }
            .stroke(Color.white.opacity(0.7), lineWidth: 1)
        }
    }
}

/// Безопасные зоны 9:16 для TikTok / Reels: сверху ~14%, снизу ~22%, справа ~14%.
struct SafeZoneOverlay: View {
    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let top = h * 0.14
            let bottom = h * 0.22
            let right = w * 0.14
            let left = w * 0.04
            let safe = CGRect(x: left, y: top, width: w - left - right, height: h - top - bottom)

            ZStack(alignment: .topLeading) {
                Path { p in
                    p.addRect(CGRect(x: 0, y: 0, width: w, height: h))
                    p.addRect(safe)
                }
                .fill(Color.red.opacity(0.2), style: FillStyle(eoFill: true))

                Rectangle()
                    .strokeBorder(Color.white.opacity(0.75), style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
                    .frame(width: safe.width, height: safe.height)
                    .offset(x: safe.minX, y: safe.minY)

                Text("Безопасная зона 9:16")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.85))
                    .offset(x: safe.minX + 8, y: safe.minY + 6)
            }
        }
    }
}

// MARK: - HorizonLock

/// Тонкая линия горизонта по центру: наклоняется вместе с реальным креном, зелёная при ровном уровне (< 1°).
/// Превью остаётся «сырым»; в .mp4 кадры записываются уже выровненными.
struct HorizonLineView: View {
    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { _ in
            let theta = MotionManager.shared.rollAngle
            let isLevel = abs(theta) < (1.0 * .pi / 180.0)
            GeometryReader { geo in
                Rectangle()
                    .fill(isLevel ? Color.green : Color.white.opacity(0.85))
                    .frame(width: geo.size.width * 0.6, height: 1.5)
                    .rotationEffect(.radians(-theta))
                    .position(x: geo.size.width / 2, y: geo.size.height / 2)
            }
        }
        .allowsHitTesting(false)
    }
}

// MARK: - Фокус и экспозиция

struct FocusOverlay: View {
    @ObservedObject var vm: CameraViewModel

    var body: some View {
        GeometryReader { geo in
            if let focus = vm.focusIndicator {
                let origin = geo.frame(in: .global).origin
                let x = focus.windowPoint.x - origin.x
                let y = focus.windowPoint.y - origin.y
                let sliderX = x > geo.size.width - 80 ? x - 52 : x + 52
                let sliderY = min(max(y, 80), geo.size.height - 80)

                FocusBox(locked: vm.isAELocked)
                    .position(x: x, y: y)
                    .id(focus.id)
                if !vm.isAELocked {
                    ExposureIndicator(bias: vm.exposureBias)
                        .position(x: sliderX, y: sliderY)
                }
            }
        }
        .allowsHitTesting(false)
    }
}

struct FocusBox: View {
    let locked: Bool
    @State private var appeared = false

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 4)
                .strokeBorder(Color.yellow, lineWidth: 1.5)
                .frame(width: 72, height: 72)
            if locked {
                Image(systemName: "lock.fill")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.yellow)
                    .offset(y: 50)
            }
        }
        .scaleEffect(appeared ? 1 : 1.35)
        .onAppear {
            withAnimation(.easeOut(duration: 0.2)) { appeared = true }
        }
    }
}

/// Вертикальный ползунок: от −2 до +2 EV. Менять значение — вертикальным свайпом по видоискателю после тапа.
struct ExposureIndicator: View {
    let bias: Float

    var body: some View {
        let height: CGFloat = 130
        let fraction = CGFloat((bias + 2) / 4)   // 0 — внизу (−2), 1 — вверху (+2)
        ZStack {
            Capsule()
                .fill(Color.yellow.opacity(0.6))
                .frame(width: 2, height: height)
            Image(systemName: "sun.max.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.yellow)
                .offset(y: height / 2 - fraction * height)
        }
        .frame(width: 28, height: height + 20)
    }
}

struct AELockBadge: View {
    var body: some View {
        Text("AE/AF LOCK")
            .font(.system(size: 12, weight: .bold))
            .foregroundStyle(.black)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(Color.yellow, in: Capsule())
    }
}

// MARK: - Зум

struct ZoomControlsView: View {
    @ObservedObject var vm: CameraViewModel

    private func format(_ v: CGFloat) -> String {
        let rounded = (Double(v) * 10).rounded() / 10
        return rounded == rounded.rounded() ? String(format: "%.0f", rounded) : String(format: "%.1f", rounded)
    }

    var body: some View {
        if vm.settings.enableZoomControls, let info = vm.zoomInfo {
            let current = vm.zoomDisplay
            let activePreset = info.presets.last(where: { $0 <= current + 0.05 }) ?? info.presets.first ?? 1
            HStack(spacing: 4) {
                ForEach(info.presets, id: \.self) { preset in
                    let isActive = (preset == activePreset)
                    Button {
                        vm.setZoom(preset, ramp: true)
                    } label: {
                        Text(format(isActive ? current : preset) + (isActive ? "×" : ""))
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(isActive ? Color.yellow : Color.white)
                            .frame(minWidth: 34, minHeight: 34)
                            .padding(.horizontal, isActive ? 4 : 0)
                            .background(Color.black.opacity(isActive ? 0.55 : 0.35), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(4)
            .background(Color.black.opacity(0.25), in: Capsule())
        }
    }
}

// MARK: - Индикатор звука

struct AudioMeterView: View {
    let level: Float
    let clipping: Bool

    var body: some View {
        let color: Color = (clipping || level > 0.97) ? .red : (level > 0.8 ? .yellow : .green)
        HStack(spacing: 4) {
            Image(systemName: "mic.fill")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.white.opacity(0.8))
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.15))
                    Capsule().fill(color)
                        .frame(width: geo.size.width * CGFloat(max(0, min(1, level))))
                }
            }
            .frame(width: 30, height: 6)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 8)
        .background(Color.white.opacity(0.1), in: Capsule())
        .animation(.linear(duration: 0.08), value: level)
    }
}

// MARK: - Обратный отсчёт и замок экрана

struct CountdownOverlay: View {
    let value: Int

    var body: some View {
        Text("\(value)")
            .font(.system(size: 160, weight: .bold, design: .rounded))
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.5), radius: 12)
            .id(value)
            .transition(.scale.combined(with: .opacity))
            .animation(.easeOut(duration: 0.25), value: value)
            .allowsHitTesting(false)
    }
}

/// Прозрачный перехватчик касаний на весь экран. Снятие — удержание пальца в центре 1.2 с (круговой прогресс).
struct TouchLockOverlay: View {
    let onUnlock: () -> Void
    @State private var progress: CGFloat = 0
    @State private var holdTask: Task<Void, Never>?

    var body: some View {
        GeometryReader { geo in
            let center = CGPoint(x: geo.size.width / 2, y: geo.size.height / 2)
            ZStack {
                Color.black.opacity(0.001)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                let distance = hypot(value.location.x - center.x, value.location.y - center.y)
                                if distance < 80 { beginHold() } else { cancelHold() }
                            }
                            .onEnded { _ in cancelHold() }
                    )

                if progress > 0 {
                    ZStack {
                        Circle().stroke(Color.white.opacity(0.25), lineWidth: 5)
                        Circle()
                            .trim(from: 0, to: progress)
                            .stroke(Color.white, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                        Image(systemName: "lock.open.fill")
                            .font(.system(size: 22))
                            .foregroundStyle(.white)
                    }
                    .frame(width: 84, height: 84)
                    .position(center)
                    .allowsHitTesting(false)
                }

                Image(systemName: "lock.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.75))
                    .padding(6)
                    .background(Color.black.opacity(0.35), in: Circle())
                    .position(x: 28, y: 28)
                    .allowsHitTesting(false)
            }
        }
        .ignoresSafeArea()
    }

    private func beginHold() {
        guard holdTask == nil else { return }
        holdTask = Task { @MainActor in
            let start = Date()
            while !Task.isCancelled {
                let p = CGFloat(Date().timeIntervalSince(start) / 1.2)
                progress = min(p, 1)
                if p >= 1 {
                    holdTask = nil
                    progress = 0
                    onUnlock()
                    return
                }
                try? await Task.sleep(nanoseconds: 16_000_000)
            }
        }
    }

    private func cancelHold() {
        holdTask?.cancel()
        holdTask = nil
        progress = 0
    }
}
