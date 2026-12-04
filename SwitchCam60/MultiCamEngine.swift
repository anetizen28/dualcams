import AVFoundation
import CoreImage
import UIKit

/// Режим 2: AVCaptureMultiCamSession (приоритет 60 fps), обе камеры работают одновременно.
/// PiP: в файл пишется только текущая камера, переключение мгновенное и непрерывное.
/// Сплит: обе камеры в один файл (ведущая — основная, фронтальная даёт «последний кадр»).
/// Задняя камера — .builtInWideAngleCamera (чтобы не превышать hardwareCost), цифровой зум 1x–3x.
final class MultiCamEngine: NSObject,
                            AVCaptureVideoDataOutputSampleBufferDelegate,
                            AVCaptureAudioDataOutputSampleBufferDelegate,
                            @unchecked Sendable {

    static var isSupported: Bool { AVCaptureMultiCamSession.isMultiCamSupported }
    static let outputSize = CGSize(width: 1080, height: 1920)
    static let maxZoom: CGFloat = 3.0

    var onFPS: (@Sendable (Int) -> Void)?
    var onRecordingError: (@Sendable (String) -> Void)?
    var onAudioLevel: (@Sendable (Float, Bool) -> Void)?

    // MARK: Очереди
    private let sessionQueue = DispatchQueue(label: "com.switchcam.multi.session")
    /// Одна серийная очередь: кадры ОБЕИХ камер, звук, композитинг и запись.
    private let captureQueue = DispatchQueue(label: "com.switchcam.multi.capture", qos: .userInitiated)

    // MARK: Общие данные под замком
    private let stateLock = NSLock()
    private var _previewLayers: (back: AVCaptureVideoPreviewLayer, front: AVCaptureVideoPreviewLayer)?
    private var _layoutState = MultiLayoutState()
    private var _horizonEnabled = false
    private var _meterEnabled = false
    private var _frontMirrored = true
    private var latestFront: CVPixelBuffer?

    var previewLayers: (back: AVCaptureVideoPreviewLayer, front: AVCaptureVideoPreviewLayer)? {
        stateLock.lock(); defer { stateLock.unlock() }
        return _previewLayers
    }

    func updateLayout(_ state: MultiLayoutState) {
        stateLock.lock(); _layoutState = state; stateLock.unlock()
    }

    func setHorizonLock(_ on: Bool) {
        stateLock.lock(); _horizonEnabled = on; stateLock.unlock()
    }

    func setAudioMeter(_ on: Bool) {
        stateLock.lock(); _meterEnabled = on; stateLock.unlock()
    }

    private struct Flags {
        var layout: MultiLayoutState
        var horizon: Bool
        var meter: Bool
        var frontMirrored: Bool
    }

    private func currentFlags() -> Flags {
        stateLock.lock(); defer { stateLock.unlock() }
        return Flags(layout: _layoutState, horizon: _horizonEnabled, meter: _meterEnabled, frontMirrored: _frontMirrored)
    }

    // MARK: Сессия (sessionQueue)
    private var session: AVCaptureMultiCamSession?
    private var backDevice: AVCaptureDevice?
    private var frontDevice: AVCaptureDevice?
    private var backOutputRef: AVCaptureVideoDataOutput?
    private var frontOutputRef: AVCaptureVideoDataOutput?
    private var audioOutputRef: AVCaptureAudioDataOutput?
    private var frontConnections: [AVCaptureConnection] = []
    private var activeFPS = 30
    private var torchWanted = false
    private var wantsRunning = false
    private var summary = ""
    private var desiredZoom: CGFloat = 1.0
    private var focusToken = 0

    // MARK: Запись (captureQueue)
    private var recordingRequested = false
    private var recorder: RecordingWriter?
    private var lastVideoPTS: CMTime?
    private let compositor = MultiCamCompositor(outputSize: MultiCamEngine.outputSize)
    private let audioMeter = AudioMeter()
    private var fpsCount = 0
    private var fpsWindowStart = CACurrentMediaTime()

    override init() {
        super.init()
        NotificationCenter.default.addObserver(forName: .captureSessionRuntimeError, object: nil, queue: nil) { [weak self] note in
            guard let self else { return }
            self.sessionQueue.async {
                guard let s = self.session, (note.object as? AVCaptureSession) === s else { return }
                if self.wantsRunning && !s.isRunning { s.startRunning() }
            }
        }
    }

    private struct Built {
        let session: AVCaptureMultiCamSession
        let backOutput: AVCaptureVideoDataOutput
        let frontOutput: AVCaptureVideoDataOutput
        let audioOutput: AVCaptureAudioDataOutput?
        let backLayer: AVCaptureVideoPreviewLayer
        let frontLayer: AVCaptureVideoPreviewLayer
        let backDevice: AVCaptureDevice
        let frontDevice: AVCaptureDevice
        let frontConnections: [AVCaptureConnection]
        let fps: Int
        let frontFPS: Int
        let height: Int
    }

    // MARK: - Старт / стоп

    func start(completion: @escaping @Sendable (Result<EngineStartInfo, Error>) -> Void) {
        sessionQueue.async {
            guard Self.isSupported else {
                completion(.failure(EngineError.multiCamUnsupported))
                return
            }
            do {
                if self.session == nil {
                    let built = try self.buildWithFallback()
                    self.install(built)
                }
                self.wantsRunning = true
                if let s = self.session, !s.isRunning { s.startRunning() }
                self.applyZoom(self.desiredZoom)
                completion(.success(EngineStartInfo(summary: self.summary, hasTorch: self.backDevice?.hasTorch ?? false)))
            } catch {
                completion(.failure(error))
            }
        }
    }

    func stop(completion: @escaping @Sendable () -> Void) {
        sessionQueue.async {
            self.wantsRunning = false
            self.torchWanted = false
            self.applyTorch()
            if let s = self.session {
                if s.isRunning { s.stopRunning() }
                self.backOutputRef?.setSampleBufferDelegate(nil, queue: nil)
                self.frontOutputRef?.setSampleBufferDelegate(nil, queue: nil)
                self.audioOutputRef?.setSampleBufferDelegate(nil, queue: nil)
            }
            self.session = nil
            self.backDevice = nil
            self.frontDevice = nil
            self.backOutputRef = nil
            self.frontOutputRef = nil
            self.audioOutputRef = nil
            self.frontConnections = []
            self.stateLock.lock()
            self._previewLayers = nil
            self.latestFront = nil
            self.stateLock.unlock()
            completion()
        }
    }

    func setTorch(_ on: Bool) {
        sessionQueue.async {
            self.torchWanted = on
            self.applyTorch()
        }
    }

    private func applyTorch() {
        guard let device = backDevice, device.hasTorch else { return }
        do {
            try device.lockForConfiguration()
            device.torchMode = (torchWanted && device.isTorchModeSupported(.on)) ? .on : .off
            device.unlockForConfiguration()
        } catch {}
    }

    // MARK: - Зум (цифровой, задняя камера, 1x–3x)

    func setZoom(display: CGFloat) {
        sessionQueue.async {
            self.applyZoom(display)
        }
    }

    private func applyZoom(_ display: CGFloat) {
        desiredZoom = min(max(display, 1.0), Self.maxZoom)
        guard let device = backDevice else { return }
        let factor = min(max(desiredZoom, device.minAvailableVideoZoomFactor), device.maxAvailableVideoZoomFactor)
        do {
            try device.lockForConfiguration()
            if device.isRampingVideoZoom { device.cancelVideoZoomRamp() }
            device.videoZoomFactor = factor
            device.unlockForConfiguration()
        } catch {}
    }

    // MARK: - Фокус / экспозиция (для выбранной камеры)

    private func device(for side: CameraSide) -> AVCaptureDevice? {
        side == .back ? backDevice : frontDevice
    }

    func focus(devicePoint: CGPoint, side: CameraSide, lock: Bool) {
        sessionQueue.async {
            guard let device = self.device(for: side) else { return }
            self.focusToken += 1
            let token = self.focusToken
            DeviceFocus.focus(device: device, point: devicePoint, lock: lock)
            if lock {
                self.sessionQueue.asyncAfter(deadline: .now() + 0.7) {
                    guard token == self.focusToken, let current = self.device(for: side) else { return }
                    DeviceFocus.lockAll(device: current)
                }
            }
        }
    }

    func setExposureBias(_ bias: Float, side: CameraSide) {
        sessionQueue.async {
            guard let device = self.device(for: side) else { return }
            DeviceFocus.setBias(bias, on: device)
        }
    }

    func resetFocus() {
        sessionQueue.async {
            self.focusToken += 1
            if let d = self.backDevice { DeviceFocus.resetContinuous(device: d) }
            if let d = self.frontDevice { DeviceFocus.resetContinuous(device: d) }
        }
    }

    // MARK: - Зеркалирование фронтальной камеры

    func refreshMirror() {
        sessionQueue.async {
            let mirrored = AppSettings.mirrorFront
            for connection in self.frontConnections where connection.isVideoMirroringSupported {
                connection.automaticallyAdjustsVideoMirroring = false
                connection.isVideoMirrored = mirrored
            }
            self.stateLock.lock()
            self._frontMirrored = mirrored
            self.stateLock.unlock()
        }
    }

    // MARK: - Построение сессии

    /// Приоритет — 60 fps на ОБЕИХ камерах: 1080p/60 -> 720p/60 -> 1080p/30 -> 720p/30.
    /// План принимается, только если обе камеры реально дают целевой FPS и сессия укладывается
    /// в hardwareCost/systemPressureCost <= 1.0. Последний план принимается как есть.
    private func buildWithFallback() throws -> Built {
        let plans: [(height: Int, fps: Int)] = [(1080, 60), (720, 60), (1080, 30), (720, 30)]
        var lastError: Error = EngineError.hardwareCostExceeded
        for (index, plan) in plans.enumerated() {
            do {
                let built = try build(maxHeight: plan.height, targetFPS: plan.fps)
                let isLast = (index == plans.count - 1)
                let fpsOK = built.fps >= plan.fps && built.frontFPS >= plan.fps
                let costOK = built.session.hardwareCost <= 1.0 && built.session.systemPressureCost <= 1.0
                if costOK && (fpsOK || isLast) {
                    return built
                }
                lastError = EngineError.hardwareCostExceeded
            } catch {
                lastError = error
            }
        }
        throw lastError
    }

    private func install(_ built: Built) {
        session = built.session
        backDevice = built.backDevice
        frontDevice = built.frontDevice
        backOutputRef = built.backOutput
        frontOutputRef = built.frontOutput
        audioOutputRef = built.audioOutput
        frontConnections = built.frontConnections
        activeFPS = built.fps
        summary = "\(built.height)p · \(built.fps) fps · 2 камеры"
        stateLock.lock()
        _previewLayers = (built.backLayer, built.frontLayer)
        _frontMirrored = AppSettings.mirrorFront
        stateLock.unlock()
    }

    private func build(maxHeight: Int, targetFPS: Int) throws -> Built {
        guard let back = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back) else {
            throw EngineError.noCamera
        }
        let frontCandidate = AVCaptureDevice.default(.builtInTrueDepthCamera, for: .video, position: .front)
            ?? AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front)
        guard let front = frontCandidate else { throw EngineError.noCamera }

        guard let backPick = selectFormat(for: back, maxHeight: maxHeight, targetFPS: targetFPS),
              let frontPick = selectFormat(for: front, maxHeight: maxHeight, targetFPS: targetFPS) else {
            throw EngineError.noMultiCamFormat
        }
        try apply(backPick, to: back)
        try apply(frontPick, to: front)

        let session = AVCaptureMultiCamSession()
        session.automaticallyConfiguresApplicationAudioSession = false

        let backPipe: (AVCaptureVideoDataOutput, AVCaptureVideoPreviewLayer, [AVCaptureConnection])
        let frontPipe: (AVCaptureVideoDataOutput, AVCaptureVideoPreviewLayer, [AVCaptureConnection])
        let audioOutput: AVCaptureAudioDataOutput?

        session.beginConfiguration()
        do {
            backPipe = try addVideoPipeline(to: session, device: back, mirrored: false)
            frontPipe = try addVideoPipeline(to: session, device: front, mirrored: AppSettings.mirrorFront)
            audioOutput = addAudioPipeline(to: session)
        } catch {
            session.commitConfiguration()
            throw error
        }
        session.commitConfiguration()

        let height = Int(CMVideoFormatDescriptionGetDimensions(backPick.format.formatDescription).height)
        return Built(session: session, backOutput: backPipe.0, frontOutput: frontPipe.0, audioOutput: audioOutput,
                     backLayer: backPipe.1, frontLayer: frontPipe.1, backDevice: back, frontDevice: front,
                     frontConnections: frontPipe.2, fps: backPick.fps, frontFPS: frontPick.fps, height: height)
    }

    private struct FormatPick {
        let format: AVCaptureDevice.Format
        let fps: Int
    }

    /// Только форматы с isMultiCamSupported == true; 1080p (или ближайший ниже) с нужным FPS.
    private func selectFormat(for device: AVCaptureDevice, maxHeight: Int, targetFPS: Int) -> FormatPick? {
        var candidates: [AVCaptureDevice.Format] = []
        var bestHeight: Int32 = 0
        for f in device.formats {
            guard f.isMultiCamSupported else { continue }
            let sub = CMFormatDescriptionGetMediaSubType(f.formatDescription)
            guard sub == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange ||
                  sub == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange else { continue }
            let d = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
            guard Int(d.height) <= maxHeight else { continue }
            candidates.append(f)
            if d.height > bestHeight { bestHeight = d.height }
        }

        var best: FormatPick?
        var bestWidth: Int32 = 0
        var bestBinned = false
        for f in candidates {
            let d = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
            guard d.height == bestHeight else { continue }
            let maxFPS = f.videoSupportedFrameRateRanges.map { $0.maxFrameRate }.max() ?? 30
            let fps = Int(min(Double(targetFPS), maxFPS).rounded(.down))
            var better = false
            if let current = best {
                if fps != current.fps { better = fps > current.fps }
                else if d.width != bestWidth { better = d.width > bestWidth }
                else { better = f.isVideoBinned && !bestBinned }
            } else {
                better = true
            }
            if better {
                best = FormatPick(format: f, fps: fps)
                bestWidth = d.width
                bestBinned = f.isVideoBinned
            }
        }
        return best
    }

    private func apply(_ pick: FormatPick, to device: AVCaptureDevice) throws {
        try device.lockForConfiguration()
        defer { device.unlockForConfiguration() }
        device.activeFormat = pick.format
        var duration = CMTime(value: 1, timescale: CMTimeScale(max(1, pick.fps)))
        if let range = pick.format.videoSupportedFrameRateRanges.first(where: { $0.maxFrameRate >= Double(pick.fps) }),
           CMTimeCompare(duration, range.minFrameDuration) < 0 {
            duration = range.minFrameDuration
        }
        device.activeVideoMinFrameDuration = duration
        device.activeVideoMaxFrameDuration = duration
    }

    private func configure(_ connection: AVCaptureConnection, mirrored: Bool) {
        if connection.isVideoRotationAngleSupported(90) {
            connection.videoRotationAngle = 90
        }
        if connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = mirrored
        }
    }

    private func addVideoPipeline(to session: AVCaptureMultiCamSession, device: AVCaptureDevice, mirrored: Bool) throws
        -> (AVCaptureVideoDataOutput, AVCaptureVideoPreviewLayer, [AVCaptureConnection]) {

        let input = try AVCaptureDeviceInput(device: device)
        guard session.canAddInput(input) else { throw EngineError.cannotAdd("вход камеры") }
        session.addInputWithNoConnections(input)

        guard let port = input.ports(for: .video, sourceDeviceType: device.deviceType,
                                     sourceDevicePosition: device.position).first else {
            throw EngineError.cannotAdd("порт камеры")
        }

        let output = AVCaptureVideoDataOutput()
        output.videoSettings = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        ]
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: captureQueue)
        guard session.canAddOutput(output) else { throw EngineError.cannotAdd("видеовыход") }
        session.addOutputWithNoConnections(output)

        let dataConnection = AVCaptureConnection(inputPorts: [port], output: output)
        guard session.canAddConnection(dataConnection) else { throw EngineError.cannotAdd("соединение камеры") }
        session.addConnection(dataConnection)
        configure(dataConnection, mirrored: mirrored)

        let layer = AVCaptureVideoPreviewLayer(sessionWithNoConnection: session)
        layer.videoGravity = .resizeAspectFill
        let previewConnection = AVCaptureConnection(inputPort: port, videoPreviewLayer: layer)
        guard session.canAddConnection(previewConnection) else { throw EngineError.cannotAdd("соединение превью") }
        session.addConnection(previewConnection)
        configure(previewConnection, mirrored: mirrored)

        return (output, layer, [dataConnection, previewConnection])
    }

    private func addAudioPipeline(to session: AVCaptureMultiCamSession) -> AVCaptureAudioDataOutput? {
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
              let mic = AVCaptureDevice.default(for: .audio),
              let input = try? AVCaptureDeviceInput(device: mic),
              session.canAddInput(input) else { return nil }
        session.addInputWithNoConnections(input)
        guard let port = input.ports.first(where: { $0.mediaType == .audio }) else { return nil }

        let output = AVCaptureAudioDataOutput()
        output.setSampleBufferDelegate(self, queue: captureQueue)
        guard session.canAddOutput(output) else { return nil }
        session.addOutputWithNoConnections(output)

        let connection = AVCaptureConnection(inputPorts: [port], output: output)
        guard session.canAddConnection(connection) else { return nil }
        session.addConnection(connection)
        return output
    }

    // MARK: - Запись

    func startRecording() {
        captureQueue.async {
            self.recorder?.discard()
            self.recorder = nil
            self.lastVideoPTS = nil
            self.recordingRequested = true
        }
    }

    func stopRecording(completion: @escaping @Sendable (Result<URL, Error>) -> Void) {
        captureQueue.async {
            self.recordingRequested = false
            guard let rec = self.recorder else {
                completion(.failure(EngineError.noFrames))
                return
            }
            self.recorder = nil
            rec.finish(completion)
        }
    }

    private func abortRecording(_ message: String) {
        recordingRequested = false
        recorder?.discard()
        recorder = nil
        onRecordingError?(message)
    }

    // MARK: - Делегаты

    private enum CameraSource { case back, front }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        if output === backOutputRef {
            handleVideo(sampleBuffer, source: .back)
        } else if output === frontOutputRef {
            handleVideo(sampleBuffer, source: .front)
        } else if output === audioOutputRef {
            handleAudio(sampleBuffer)
        }
    }

    private func tickFPS() {
        fpsCount += 1
        let now = CACurrentMediaTime()
        let elapsed = now - fpsWindowStart
        if elapsed >= 1.0 {
            let value = Int((Double(fpsCount) / elapsed).rounded())
            fpsCount = 0
            fpsWindowStart = now
            onFPS?(value)
        }
    }

    /// PiP: в файл пишется ТОЛЬКО текущая камера, ведущая по таймингам — она же.
    ///      Смена камеры мгновенная: обе камеры уже работают, просто меняется ведущая — паузы и склейки нет.
    /// Сплит: ведущая — основная, на каждый её кадр склеиваются обе половины.
    private func handleVideo(_ sampleBuffer: CMSampleBuffer, source: CameraSource) {
        guard let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let flags = currentFlags()
        let state = flags.layout

        if source == .front {
            stateLock.lock()
            latestFront = buffer
            stateLock.unlock()
        }

        let driver: CameraSource = (state.layout == .pip && state.isSwapped) ? .front : .back
        guard source == driver else { return }

        tickFPS()
        guard recordingRequested else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)

        if recorder == nil {
            do {
                var audioSettings: [String: Any]?
                if let ao = audioOutputRef, ao.connection(with: .audio) != nil {
                    audioSettings = (ao.recommendedAudioSettingsForAssetWriter(writingTo: .mp4) as? [String: Any])
                        ?? RecordingWriter.fallbackAudioSettings
                }
                let settings = AppSettings.load()
                let rec = try RecordingWriter(
                    width: Int(MultiCamEngine.outputSize.width),
                    height: Int(MultiCamEngine.outputSize.height),
                    fps: activeFPS,
                    pixelFormat: kCVPixelFormatType_32BGRA,
                    audioSettings: audioSettings,
                    startTime: pts,
                    codec: settings.videoCodec == .hevc ? .hevc : .h264,
                    bitrate: settings.bitrateTier.bitsPerSecond
                )
                try rec.start()
                recorder = rec
                lastVideoPTS = nil
            } catch {
                abortRecording(error.localizedDescription)
                return
            }
        }
        guard let rec = recorder else { return }
        if rec.hasFailed {
            abortRecording(rec.error?.localizedDescription ?? "Ошибка записи")
            return
        }

        // PTS должны строго расти (при смене камеры кадр с «опоздавшим» PTS просто пропускаем).
        if let last = lastVideoPTS, CMTimeCompare(pts, last) <= 0 { return }
        guard let pool = rec.adaptor.pixelBufferPool else { return }

        var output: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &output) == kCVReturnSuccess,
              let outBuffer = output else { return }

        let horizon: CGFloat? = flags.horizon ? CGFloat(MotionManager.shared.rollAngle) : nil

        switch state.layout {
        case .pip:
            compositor.render(primary: buffer, primaryIsFront: source == .front,
                              secondary: nil, secondaryIsFront: false,
                              state: state, horizon: horizon, frontMirrored: flags.frontMirrored, into: outBuffer)
        case .split:
            stateLock.lock()
            let front = latestFront
            stateLock.unlock()
            let primary: CVPixelBuffer? = state.isSwapped ? front : buffer
            let secondary: CVPixelBuffer? = state.isSwapped ? buffer : front
            compositor.render(primary: primary, primaryIsFront: state.isSwapped,
                              secondary: secondary, secondaryIsFront: !state.isSwapped,
                              state: state, horizon: horizon, frontMirrored: flags.frontMirrored, into: outBuffer)
        }

        if rec.appendVideo(outBuffer, at: pts) {
            lastVideoPTS = pts
        }
    }

    private func handleAudio(_ sampleBuffer: CMSampleBuffer) {
        if currentFlags().meter {
            audioMeter.process(sampleBuffer) { level, clipping in
                onAudioLevel?(level, clipping)
            }
        }
        guard recordingRequested, let rec = recorder, rec.hasAudio else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        guard CMTimeCompare(pts, rec.startTime) >= 0 else { return }
        rec.appendAudio(sampleBuffer)
    }
}
