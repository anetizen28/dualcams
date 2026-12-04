import SwiftUI
import AVFoundation
import Photos
import UIKit

@MainActor
final class CameraViewModel: ObservableObject {

    struct Toast: Equatable {
        let id = UUID()
        let text: String
        let isError: Bool
    }

    struct FocusIndicator: Equatable {
        let id = UUID()
        let windowPoint: CGPoint
        let side: CameraSide
    }

    // MARK: UI-состояние
    @Published private(set) var mode: CaptureMode = .single
    @Published private(set) var quality: VideoQuality = .hd1080
    @Published private(set) var layoutState = MultiLayoutState()
    @Published private(set) var isRecording = false
    @Published private(set) var isBusy = false
    @Published private(set) var isSaving = false
    @Published private(set) var elapsed: TimeInterval = 0
    @Published private(set) var fps = 0
    @Published private(set) var audioLevel: Float = 0
    @Published private(set) var audioClipping = false
    @Published private(set) var torchOn = false
    @Published private(set) var torchAvailable = true
    @Published private(set) var cameraSummary = ""
    @Published private(set) var toast: Toast?
    @Published private(set) var permissionDenied = false
    @Published private(set) var multiPreviewVersion = 0

    @Published private(set) var settings = AppSettings.load()
    @Published private(set) var zoomDisplay: CGFloat = 1
    @Published private(set) var zoomInfo: ZoomInfo?
    @Published private(set) var horizonLockActive = false
    @Published private(set) var focusIndicator: FocusIndicator?
    @Published private(set) var exposureBias: Float = 0
    @Published private(set) var isAELocked = false
    @Published private(set) var countdown: Int?
    @Published private(set) var isTouchLocked = false
    @Published var showSettings = false

    // MARK: Движки
    let single = SingleCameraEngine()
    let multi = MultiCamEngine()

    private var generation = 0
    private var timerTask: Task<Void, Never>?
    private var toastTask: Task<Void, Never>?
    private var focusHideTask: Task<Void, Never>?
    private var countdownTask: Task<Void, Never>?
    private var pinchBase: CGFloat?
    private var panBaseBias: Float = 0
    private var focusSide: CameraSide = .back

    init() {
        bindEngines()
        NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.reloadSettings() }
        }
        NotificationCenter.default.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
            let reason = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            Task { @MainActor in self?.audioRouteChanged(reasonValue: reason) }
        }
    }

    var effectiveQuality: VideoQuality { mode == .dual ? .hd1080 : quality }

    var timeString: String {
        let s = Int(elapsed)
        let h = s / 3600, m = (s % 3600) / 60, sec = s % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%02d:%02d", m, sec)
    }

    /// Безопасная зона 9:16 показывается только на зуме 1x (в режиме 2 камер — тоже только на 1x).
    var safeZoneVisible: Bool {
        settings.frameGuide == .safeZone && abs(zoomDisplay - 1.0) < 0.05
    }

    private func bindEngines() {
        single.onFPS = { [weak self] value in Task { @MainActor in self?.fps = value } }
        multi.onFPS = { [weak self] value in Task { @MainActor in self?.fps = value } }
        single.onCameraInfo = { [weak self] info in Task { @MainActor in self?.apply(info) } }
        single.onRecordingError = { [weak self] text in Task { @MainActor in self?.recordingFailed(text) } }
        multi.onRecordingError = { [weak self] text in Task { @MainActor in self?.recordingFailed(text) } }
        single.onZoomInfo = { [weak self] info in
            Task { @MainActor in
                guard let self, self.mode == .single else { return }
                self.zoomInfo = info
            }
        }
        single.onAudioLevel = { [weak self] level, clipping in
            Task { @MainActor in self?.receiveAudio(level, clipping) }
        }
        multi.onAudioLevel = { [weak self] level, clipping in
            Task { @MainActor in self?.receiveAudio(level, clipping) }
        }
    }

    private func receiveAudio(_ level: Float, _ clipping: Bool) {
        guard settings.enableAudioMeter else { return }
        audioLevel = level
        audioClipping = clipping
    }

    private func apply(_ info: EngineStartInfo) {
        cameraSummary = info.summary
        torchAvailable = info.hasTorch
        if !info.hasTorch { torchOn = false }
    }

    // MARK: - Настройки

    private func reloadSettings() {
        let old = settings
        let new = AppSettings.load()
        guard new != old else { return }
        settings = new

        if !new.enableZoomControls && old.enableZoomControls {
            // Зум выключен — возвращаем 1x.
            zoomDisplay = 1
            single.setZoom(display: 1, ramp: false)
            multi.setZoom(display: 1)
        }
        if !new.enableHorizonLockFeature {
            if horizonLockActive { setHorizon(false) }
            MotionManager.shared.stop()
        }
        if !new.enableTapFocus && old.enableTapFocus {
            resetFocusAndExposure()
        }
        if new.enableAudioMeter != old.enableAudioMeter {
            single.setAudioMeter(new.enableAudioMeter)
            multi.setAudioMeter(new.enableAudioMeter)
            if !new.enableAudioMeter { audioLevel = 0; audioClipping = false }
        }
        if !new.enableTouchLock { isTouchLocked = false }
        if new.micChoice != old.micChoice {
            AudioInputManager.apply(new.micChoice)
            if let name = AudioInputManager.currentInputName() { showToast("Микрофон: \(name)", isError: false) }
        }
        if new.mirrorFront != old.mirrorFront {
            single.refreshMirror()
            multi.refreshMirror()
        }
    }

    /// Петличку подключили/отключили: применяем выбор заново и показываем, какой микрофон активен.
    /// Во время записи вход не трогаем — смена формата звука на лету сломала бы файл.
    private func audioRouteChanged(reasonValue: UInt?) {
        guard let reasonValue,
              let reason = AVAudioSession.RouteChangeReason(rawValue: reasonValue),
              reason == .newDeviceAvailable || reason == .oldDeviceUnavailable,
              !isRecording else { return }
        AudioInputManager.apply(settings.micChoice)
        if let name = AudioInputManager.currentInputName() {
            showToast("Микрофон: \(name)", isError: false)
        }
    }

    private func syncEngineFlags() {
        single.setAudioMeter(settings.enableAudioMeter)
        multi.setAudioMeter(settings.enableAudioMeter)
        single.setHorizonLock(horizonLockActive)
        multi.setHorizonLock(horizonLockActive)
    }

    // MARK: - Разрешения и старт

    func prepare() async {
        let videoOK = await AVCaptureDevice.requestAccess(for: .video)
        _ = await AVCaptureDevice.requestAccess(for: .audio)
        _ = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        permissionDenied = !videoOK
        guard videoOK else { return }
        AudioInputManager.configureSession()
        AudioInputManager.apply(settings.micChoice)
        syncEngineFlags()
        activate()
    }

    func scenePhaseChanged(_ phase: ScenePhase) {
        if phase == .background {
            cancelCountdown()
            if isRecording { stopRecording() }
            isTouchLocked = false
        }
    }

    // MARK: - Режимы

    func setMode(_ newMode: CaptureMode) {
        guard !isRecording, newMode != mode else { return }
        if newMode == .dual && !MultiCamEngine.isSupported {
            showToast("Это устройство не поддерживает запись двух камер одновременно.", isError: true)
            return
        }
        mode = newMode
        activate()
    }

    func setQuality(_ newQuality: VideoQuality) {
        guard !isRecording, mode == .single, newQuality != quality else { return }
        quality = newQuality
        single.applyQuality(newQuality)
    }

    func setLayout(_ layout: MultiLayout) {
        layoutState.layout = layout
        multi.updateLayout(layoutState)
    }

    func setCorner(_ corner: PiPCorner) {
        layoutState.corner = corner
        multi.updateLayout(layoutState)
    }

    private func activate() {
        generation += 1
        let gen = generation
        let target = mode
        let q = effectiveQuality
        let single = self.single
        let multi = self.multi

        isBusy = true
        fps = 0
        audioLevel = 0
        torchOn = false
        cameraSummary = ""
        zoomDisplay = 1
        zoomInfo = nil
        isAELocked = false
        focusIndicator = nil
        exposureBias = 0
        multi.updateLayout(layoutState)

        switch target {
        case .single:
            multi.stop { [weak self] in
                Task { @MainActor in
                    guard let self, gen == self.generation else { return }
                    single.start(quality: q) { result in
                        Task { @MainActor in self.activationFinished(result, generation: gen) }
                    }
                }
            }
        case .dual:
            single.stop { [weak self] in
                Task { @MainActor in
                    guard let self, gen == self.generation else { return }
                    multi.start { result in
                        Task { @MainActor in self.activationFinished(result, generation: gen) }
                    }
                }
            }
        }
    }

    private func activationFinished(_ result: Result<EngineStartInfo, Error>, generation gen: Int) {
        guard gen == generation else { return }
        isBusy = false
        switch result {
        case .success(let info):
            apply(info)
            multiPreviewVersion += 1
            syncEngineFlags()
            if mode == .dual {
                zoomInfo = ZoomInfo(minDisplay: 1, maxDisplay: MultiCamEngine.maxZoom, presets: [1, 2, 3])
                multi.refreshMirror()
            }
        case .failure(let error):
            showToast(error.localizedDescription, isError: true)
            if mode == .dual {
                mode = .single
                activate()
            }
        }
    }

    // MARK: - Кнопки верхней панели

    func toggleTorch() {
        guard torchAvailable else { return }
        torchOn.toggle()
        if mode == .single { single.setTorch(torchOn) } else { multi.setTorch(torchOn) }
    }

    func toggleHorizonLock() {
        guard settings.enableHorizonLockFeature else { return }
        setHorizon(!horizonLockActive)
    }

    private func setHorizon(_ on: Bool) {
        horizonLockActive = on
        if on { MotionManager.shared.start() } else { MotionManager.shared.stop() }
        single.setHorizonLock(on)
        multi.setHorizonLock(on)
    }

    // MARK: - Смена камеры / обмен местами

    /// 1 камера: переключает объектив (в т.ч. во время записи). 2 камеры: меняет картинки местами.
    func switchOrSwapCamera() {
        guard !isTouchLocked else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        switch mode {
        case .single:
            isAELocked = false
            focusIndicator = nil
            zoomDisplay = 1
            single.switchCamera()
        case .dual:
            layoutState.isSwapped.toggle()
            multi.updateLayout(layoutState)
        }
    }

    func swapCameras() {
        guard mode == .dual else { return }
        switchOrSwapCamera()
    }

    // MARK: - Зум

    func setZoom(_ value: CGFloat, ramp: Bool) {
        guard settings.enableZoomControls, let info = zoomInfo else { return }
        let clamped = min(max(value, info.minDisplay), info.maxDisplay)
        zoomDisplay = clamped
        switch mode {
        case .single: single.setZoom(display: clamped, ramp: ramp)
        case .dual: multi.setZoom(display: clamped)
        }
    }

    func pinchBegan() { pinchBase = zoomDisplay }

    func pinchChanged(_ scale: CGFloat) {
        guard let base = pinchBase else { return }
        setZoom(base * scale, ramp: false)
    }

    func pinchEnded() { pinchBase = nil }

    // MARK: - Фокус, экспозиция, AE/AF LOCK

    func handleFocusTap(windowPoint: CGPoint, devicePoint: CGPoint, side: CameraSide) {
        guard settings.enableTapFocus, !isTouchLocked else { return }
        isAELocked = false       // короткий тап снимает блокировку
        exposureBias = 0
        focusSide = side
        focusIndicator = FocusIndicator(windowPoint: windowPoint, side: side)
        sendFocus(devicePoint: devicePoint, side: side, lock: false)
        scheduleFocusHide()
        UISelectionFeedbackGenerator().selectionChanged()
    }

    func handleFocusLongPress(windowPoint: CGPoint, devicePoint: CGPoint, side: CameraSide) {
        guard settings.enableTapFocus, !isTouchLocked else { return }
        exposureBias = 0
        focusSide = side
        focusIndicator = FocusIndicator(windowPoint: windowPoint, side: side)
        isAELocked = true
        sendFocus(devicePoint: devicePoint, side: side, lock: true)
        scheduleFocusHide()
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }

    private func sendFocus(devicePoint: CGPoint, side: CameraSide, lock: Bool) {
        switch mode {
        case .single: single.focus(devicePoint: devicePoint, lock: lock)
        case .dual: multi.focus(devicePoint: devicePoint, side: side, lock: lock)
        }
    }

    func exposurePanBegan() { panBaseBias = exposureBias }

    func exposurePanChanged(_ translationY: CGFloat) {
        guard focusIndicator != nil, !isAELocked else { return }
        // 60 pt вертикального свайпа = 1 EV, вверх — ярче.
        let value = max(-2, min(2, panBaseBias - Float(translationY) / 60))
        exposureBias = value
        switch mode {
        case .single: single.setExposureBias(value)
        case .dual: multi.setExposureBias(value, side: focusSide)
        }
        scheduleFocusHide()
    }

    func exposurePanEnded() { scheduleFocusHide() }

    private func scheduleFocusHide() {
        focusHideTask?.cancel()
        focusHideTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            guard !Task.isCancelled else { return }
            self?.focusIndicator = nil
        }
    }

    private func resetFocusAndExposure() {
        focusHideTask?.cancel()
        focusIndicator = nil
        isAELocked = false
        exposureBias = 0
        single.resetFocus()
        multi.resetFocus()
    }

    // MARK: - Запись, таймер старта

    func recordButtonTapped() {
        if countdown != nil {
            cancelCountdown()
            return
        }
        if isRecording {
            stopRecording()
            return
        }
        guard !isBusy, !isSaving, !permissionDenied else { return }
        let delay = settings.startTimerSeconds
        if delay > 0 { beginCountdown(delay) } else { startRecording() }
    }

    private func beginCountdown(_ seconds: Int) {
        countdownTask?.cancel()
        countdown = seconds
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        countdownTask = Task { [weak self] in
            var remaining = seconds
            while remaining > 0 {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled, let self else { return }
                remaining -= 1
                if remaining > 0 {
                    self.countdown = remaining
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                }
            }
            guard !Task.isCancelled, let self else { return }
            self.countdown = nil
            self.startRecording()
        }
    }

    private func cancelCountdown() {
        countdownTask?.cancel()
        countdownTask = nil
        countdown = nil
    }

    private func startRecording() {
        guard !isBusy, !isSaving, !permissionDenied, !isRecording else { return }
        multi.updateLayout(layoutState)
        switch mode {
        case .single: single.startRecording()
        case .dual: multi.startRecording()
        }
        isRecording = true
        elapsed = 0
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        startTimer()
    }

    func stopRecording() {
        guard isRecording else { return }
        isRecording = false
        isTouchLocked = false     // при остановке записи замок сбрасывается автоматически
        isSaving = true
        stopTimer()
        UIImpactFeedbackGenerator(style: .rigid).impactOccurred()

        let handler: @Sendable (Result<URL, Error>) -> Void = { [weak self] result in
            Task { @MainActor in await self?.finishRecording(result) }
        }
        switch mode {
        case .single: single.stopRecording(completion: handler)
        case .dual: multi.stopRecording(completion: handler)
        }
    }

    private func recordingFailed(_ text: String) {
        guard isRecording else { return }
        isRecording = false
        isTouchLocked = false
        stopTimer()
        showToast(text, isError: true)
    }

    private func finishRecording(_ result: Result<URL, Error>) async {
        switch result {
        case .success(let url):
            do {
                try await PhotoSaver.saveVideo(at: url)
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                showToast("Сохранено в Фото", isError: false)
            } catch {
                UINotificationFeedbackGenerator().notificationOccurred(.error)
                showToast(error.localizedDescription, isError: true)
            }
            try? FileManager.default.removeItem(at: url)
        case .failure(let error):
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            showToast(error.localizedDescription, isError: true)
        }
        isSaving = false
    }

    // MARK: - Замок экрана (только во время записи)

    func lockTouches() {
        guard settings.enableTouchLock, isRecording, !isTouchLocked else { return }
        isTouchLocked = true
        UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
    }

    func unlockTouches() {
        guard isTouchLocked else { return }
        isTouchLocked = false
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }

    // MARK: - Таймер записи и уведомления

    private func startTimer() {
        timerTask?.cancel()
        let start = Date()
        timerTask = Task { [weak self] in
            while !Task.isCancelled {
                self?.elapsed = Date().timeIntervalSince(start)
                try? await Task.sleep(nanoseconds: 200_000_000)
            }
        }
    }

    private func stopTimer() {
        timerTask?.cancel()
        timerTask = nil
    }

    private func showToast(_ text: String, isError: Bool) {
        let t = Toast(text: text, isError: isError)
        toast = t
        toastTask?.cancel()
        toastTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            guard !Task.isCancelled else { return }
            if self?.toast?.id == t.id { self?.toast = nil }
        }
    }
}
