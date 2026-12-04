import SwiftUI
import UIKit

struct ContentView: View {
    @StateObject private var vm = CameraViewModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ZStack {
            Color.appBackground.ignoresSafeArea()

            VStack(spacing: 0) {
                TopBarView(vm: vm)
                PreviewArea(vm: vm)
                BottomBarView(vm: vm)
            }

            if vm.permissionDenied {
                PermissionOverlay()
            }

            // Замок экрана: никаких кнопок на главном экране, только перехватчик во время записи.
            if vm.isTouchLocked {
                TouchLockOverlay { vm.unlockTouches() }
                    .transition(.opacity)
            }
        }
        .overlay(alignment: .top) {
            if let toast = vm.toast {
                ToastView(toast: toast)
                    .padding(.top, 8)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.25), value: vm.toast)
        .animation(.easeInOut(duration: 0.2), value: vm.isTouchLocked)
        .sheet(isPresented: $vm.showSettings) {
            SettingsView()
        }
        .statusBarHidden(true)
        .task { await vm.prepare() }
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
        .onChange(of: scenePhase) { _, newPhase in vm.scenePhaseChanged(newPhase) }
    }
}

// MARK: - Верхняя панель

struct TopBarView: View {
    @ObservedObject var vm: CameraViewModel

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                SegmentedControl(
                    items: CaptureMode.allCases,
                    selection: vm.mode,
                    title: { $0.title },
                    onSelect: { vm.setMode($0) }
                )
                IconButton(systemName: "gearshape.fill") {
                    vm.showSettings = true
                }
            }

            HStack(spacing: 8) {
                SegmentedControl(
                    items: VideoQuality.allCases,
                    selection: vm.effectiveQuality,
                    title: { $0.title },
                    onSelect: { vm.setQuality($0) }
                )
                .frame(width: 118)
                .opacity(vm.mode == .dual ? 0.45 : 1)
                .allowsHitTesting(vm.mode == .single)

                FPSBadge(fps: vm.fps)

                if vm.settings.enableAudioMeter {
                    AudioMeterView(level: vm.audioLevel, clipping: vm.audioClipping)
                }

                Spacer(minLength: 0)

                if vm.settings.enableHorizonLockFeature {
                    IconButton(systemName: vm.horizonLockActive ? "level.fill" : "level",
                               isActive: vm.horizonLockActive) {
                        vm.toggleHorizonLock()
                    }
                }
                IconButton(
                    systemName: vm.torchOn ? "flashlight.on.fill" : "flashlight.off.fill",
                    isActive: vm.torchOn,
                    isEnabled: vm.torchAvailable
                ) {
                    vm.toggleTorch()
                }
            }

            if vm.mode == .dual {
                SegmentedControl(
                    items: MultiLayout.allCases,
                    selection: vm.layoutState.layout,
                    title: { $0.title },
                    onSelect: { vm.setLayout($0) }
                )
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 10)
        // Панель блокируется во время записи и отсчёта
        .disabled(vm.isRecording || vm.countdown != nil)
        .opacity((vm.isRecording || vm.countdown != nil) ? 0.45 : 1)
        .animation(.easeInOut(duration: 0.2), value: vm.isRecording)
    }
}

// MARK: - Видоискатель

struct PreviewArea: View {
    @ObservedObject var vm: CameraViewModel

    var body: some View {
        ZStack {
            Color.black

            if vm.mode == .single {
                SingleCameraPreview(session: vm.single.session, vm: vm)
            } else {
                MultiCamPreview(vm: vm)
            }

            FrameGuideOverlay(guide: vm.settings.frameGuide, safeVisible: vm.safeZoneVisible)
                .allowsHitTesting(false)

            if vm.horizonLockActive && vm.settings.enableHorizonLockFeature {
                HorizonLineView()
            }

            FocusOverlay(vm: vm)

            // Верхние бейджи
            VStack {
                HStack(alignment: .top) {
                    if vm.isRecording { RecBadge() }
                    Spacer()
                }
                Spacer()
            }
            .padding(10)
            .allowsHitTesting(false)

            if vm.isAELocked {
                VStack {
                    AELockBadge().padding(.top, 10)
                    Spacer()
                }
                .allowsHitTesting(false)
            }

            // Кнопки зума
            VStack {
                Spacer()
                HStack {
                    if vm.mode == .dual {
                        ZoomControlsView(vm: vm)
                        Spacer(minLength: 0)
                    } else {
                        Spacer(minLength: 0)
                        ZoomControlsView(vm: vm)
                        Spacer(minLength: 0)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 14)
            }

            if let value = vm.countdown {
                CountdownOverlay(value: value)
            }
            if vm.isBusy {
                ProgressView().tint(.white)
            }
        }
        .aspectRatio(9.0 / 16.0, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Нижняя панель

struct BottomBarView: View {
    @ObservedObject var vm: CameraViewModel

    var body: some View {
        HStack {
            HStack(spacing: 6) {
                Circle()
                    .fill(Color.red)
                    .frame(width: 8, height: 8)
                    .opacity(vm.isRecording ? 1 : 0.25)
                Text(vm.timeString)
                    .font(.system(size: 20, weight: .medium, design: .monospaced))
                    .foregroundStyle(.white)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            // Альтернатива тройному тапу: долгое нажатие на таймер (только при записи и включённой настройке)
            .onLongPressGesture(minimumDuration: 0.8) {
                vm.lockTouches()
            }

            RecordButton(isRecording: vm.isRecording || vm.countdown != nil) { vm.recordButtonTapped() }
                .disabled(vm.isBusy || vm.isSaving)
                .opacity((vm.isBusy || vm.isSaving) ? 0.5 : 1)

            Button {
                vm.switchOrSwapCamera()
            } label: {
                Image(systemName: "arrow.triangle.2.circlepath.camera")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 52, height: 52)
                    .background(Color.white.opacity(0.1), in: Circle())
            }
            .buttonStyle(.plain)
            .disabled(vm.isBusy)
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.horizontal, 20)
        .padding(.top, 10)
        .padding(.bottom, 14)
    }
}

// MARK: - Компоненты

struct SegmentedControl<Item: Hashable>: View {
    let items: [Item]
    let selection: Item
    let title: (Item) -> String
    let onSelect: (Item) -> Void

    var body: some View {
        HStack(spacing: 4) {
            ForEach(items, id: \.self) { item in
                let selected = (item == selection)
                Button {
                    onSelect(item)
                } label: {
                    Text(title(item))
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .foregroundStyle(selected ? Color.black : Color.white.opacity(0.75))
                        .background(selected ? Color.white : Color.clear, in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(Color.white.opacity(0.08), in: Capsule())
    }
}

struct IconButton: View {
    let systemName: String
    var isActive = false
    var isEnabled = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(isActive ? Color.black : Color.white)
                .frame(width: 34, height: 34)
                .background(isActive ? Color.yellow : Color.white.opacity(0.1), in: Circle())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.35)
    }
}

struct FPSBadge: View {
    let fps: Int

    var body: some View {
        let dot: Color = fps >= 58 ? .green : (fps > 0 ? .orange : .gray)
        HStack(spacing: 4) {
            Circle().fill(dot).frame(width: 7, height: 7)
            Text("\(fps) FPS")
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                .foregroundStyle(.white)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 8)
        .background(Color.white.opacity(0.1), in: Capsule())
    }
}

struct RecordButton: View {
    let isRecording: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .strokeBorder(Color.white, lineWidth: 4)
                    .frame(width: 78, height: 78)
                RoundedRectangle(cornerRadius: isRecording ? 8 : 30, style: .continuous)
                    .fill(Color.red)
                    .frame(width: isRecording ? 30 : 60, height: isRecording ? 30 : 60)
            }
        }
        .buttonStyle(.plain)
        .animation(.easeInOut(duration: 0.2), value: isRecording)
    }
}

struct RecBadge: View {
    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(Color.red).frame(width: 8, height: 8)
            Text("REC")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(.white)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Color.black.opacity(0.5), in: Capsule())
    }
}

struct ToastView: View {
    let toast: CameraViewModel.Toast

    var body: some View {
        Label(toast.text, systemImage: toast.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(toast.isError ? Color.red.opacity(0.9) : Color.green.opacity(0.9), in: Capsule())
            .padding(.horizontal, 16)
    }
}

struct PermissionOverlay: View {
    var body: some View {
        ZStack {
            Color.appBackground.ignoresSafeArea()
            VStack(spacing: 14) {
                Image(systemName: "video.slash.fill")
                    .font(.system(size: 40))
                    .foregroundStyle(.white.opacity(0.8))
                Text("Нет доступа к камере")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(.white)
                Text("Разрешите доступ к камере и микрофону в настройках.")
                    .font(.system(size: 15))
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.white.opacity(0.7))
                Button("Открыть настройки") {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(.white)
                .foregroundStyle(.black)
            }
            .padding(32)
        }
    }
}
