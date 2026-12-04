import SwiftUI
import AVFoundation
import UIKit

// MARK: - Подключение жестов видоискателя к вьюмодели

extension ViewfinderGestureController {
    func wire(to vm: CameraViewModel, side: CameraSide, enabled: Bool) {
        self.side = side

        var c = ViewfinderGestureConfig()
        if enabled {
            c.tapFocus = vm.settings.enableTapFocus
            c.doubleTapSwap = (vm.mode == .dual)
            c.tripleTapLock = vm.settings.enableTouchLock && vm.isRecording
            c.zoom = vm.settings.enableZoomControls && vm.zoomInfo != nil
            c.exposurePan = vm.settings.enableTapFocus && vm.focusIndicator != nil && !vm.isAELocked
        }
        config = c

        onTap = { [weak vm] windowPoint, devicePoint, side in
            vm?.handleFocusTap(windowPoint: windowPoint, devicePoint: devicePoint, side: side)
        }
        onLongPress = { [weak vm] windowPoint, devicePoint, side in
            vm?.handleFocusLongPress(windowPoint: windowPoint, devicePoint: devicePoint, side: side)
        }
        onDoubleTap = { [weak vm] in vm?.swapCameras() }
        onTripleTap = { [weak vm] in vm?.lockTouches() }
        onPinchBegan = { [weak vm] in vm?.pinchBegan() }
        onPinchChanged = { [weak vm] scale in vm?.pinchChanged(scale) }
        onPinchEnded = { [weak vm] in vm?.pinchEnded() }
        onPanBegan = { [weak vm] in vm?.exposurePanBegan() }
        onPanChanged = { [weak vm] translationY in vm?.exposurePanChanged(translationY) }
        onPanEnded = { [weak vm] in vm?.exposurePanEnded() }
    }
}

// MARK: - Режим «1 камера»: AVCaptureVideoPreviewLayer как backing-слой UIView

/// layerClass = AVCaptureVideoPreviewLayer: размер слоя всегда равен bounds вида (его ведёт UIKit).
final class CameraPreviewUIView: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }

    var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    private(set) var gestures: ViewfinderGestureController!
    private var session: AVCaptureSession?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        clipsToBounds = true
        previewLayer.videoGravity = .resizeAspectFill
        gestures = ViewfinderGestureController(view: self)
        gestures.layerProvider = { [weak self] in self?.previewLayer }

        NotificationCenter.default.addObserver(self, selector: #selector(handleReconfigured),
                                               name: .singleCameraReconfigured, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(handleSessionStarted(_:)),
                                               name: .captureSessionDidStart, object: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Привязывает актуальную сессию к слою превью (вызывать на главном потоке).
    func bind(_ newSession: AVCaptureSession) {
        session = newSession
        if previewLayer.session !== newSession {
            previewLayer.session = newSession
        }
        applyConnectionSettings()
    }

    @objc private func handleReconfigured() {
        DispatchQueue.main.async { [weak self] in
            self?.refresh(forceRebind: false)
        }
    }

    @objc private func handleSessionStarted(_ note: Notification) {
        let started = note.object as? AVCaptureSession
        DispatchQueue.main.async { [weak self] in
            guard let self, let current = self.session, started === current else { return }
            self.refresh(forceRebind: true)
        }
    }

    private func refresh(forceRebind: Bool) {
        guard let session else { return }
        if forceRebind {
            previewLayer.session = nil
        }
        if previewLayer.session !== session {
            previewLayer.session = session
        }
        applyConnectionSettings()
    }

    /// Соединение превью пересоздаётся при каждой смене входа — настройки нужно ставить заново.
    private func applyConnectionSettings() {
        guard let connection = previewLayer.connection else { return }
        if connection.isVideoRotationAngleSupported(90) {
            connection.videoRotationAngle = 90
        }
        if connection.isVideoMirroringSupported {
            let position = connection.inputPorts.first?.sourceDevicePosition ?? .back
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = (position == .front) && AppSettings.mirrorFront
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        applyConnectionSettings()
    }
}

struct SingleCameraPreview: UIViewRepresentable {
    let session: AVCaptureSession
    let vm: CameraViewModel

    func makeUIView(context: Context) -> CameraPreviewUIView {
        let view = CameraPreviewUIView()
        view.bind(session)
        view.gestures.wire(to: vm, side: .back, enabled: true)
        return view
    }

    func updateUIView(_ uiView: CameraPreviewUIView, context: Context) {
        let session = self.session
        DispatchQueue.main.async {
            uiView.bind(session)
        }
        uiView.gestures.wire(to: vm, side: .back, enabled: true)
    }
}

// MARK: - Режим «2 камеры»: хост для готового AVCaptureVideoPreviewLayer (NoConnection)

/// Держит внешний слой превью и на каждой раскладке растягивает его на bounds.
final class PreviewLayerHostView: UIView {
    private var hostedLayer: CALayer?
    private(set) var gestures: ViewfinderGestureController!

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        clipsToBounds = true
        gestures = ViewfinderGestureController(view: self)
        gestures.layerProvider = { [weak self] in self?.hostedLayer as? AVCaptureVideoPreviewLayer }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func setLayer(_ newLayer: CALayer?) {
        guard hostedLayer !== newLayer else { return }
        if let old = hostedLayer, old.superlayer === layer {
            old.removeFromSuperlayer()
        }
        hostedLayer = newLayer
        if let newLayer {
            (newLayer as? AVCaptureVideoPreviewLayer)?.videoGravity = .resizeAspectFill
            layer.addSublayer(newLayer)   // если слой был в другом хосте — он переедет сюда
            fitLayer()
        }
    }

    private func fitLayer() {
        guard let hostedLayer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        hostedLayer.frame = bounds
        CATransaction.commit()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        fitLayer()
    }
}

struct PreviewLayerView: UIViewRepresentable {
    let layer: CALayer?
    let side: CameraSide
    let vm: CameraViewModel
    let gesturesEnabled: Bool

    func makeUIView(context: Context) -> PreviewLayerHostView {
        let view = PreviewLayerHostView()
        view.setLayer(layer)
        view.gestures.wire(to: vm, side: side, enabled: gesturesEnabled)
        return view
    }

    func updateUIView(_ uiView: PreviewLayerHostView, context: Context) {
        uiView.setLayer(layer)
        uiView.gestures.wire(to: vm, side: side, enabled: gesturesEnabled)
    }
}

/// «2 камеры»: PiP (основная на весь контейнер, вторая — в круглом «кружке», тап = смена камер,
/// перетаскивание по углам) и Сплит (VStack пополам). Геометрия PiP та же, что в записи (PiPGeometry).
/// Двойной тап по видоискателю = обмен камер, одинарный тап/удержание — фокус и AE/AF LOCK.
struct MultiCamPreview: View {
    @ObservedObject var vm: CameraViewModel
    @State private var dragOffset: CGSize = .zero

    var body: some View {
        let _ = vm.multiPreviewVersion   // слои появляются после старта сессии — обновляемся по этому счётчику
        let layers = vm.multi.previewLayers
        let state = vm.layoutState
        let primary: AVCaptureVideoPreviewLayer? = state.isSwapped ? layers?.front : layers?.back
        let secondary: AVCaptureVideoPreviewLayer? = state.isSwapped ? layers?.back : layers?.front
        let primarySide: CameraSide = state.isSwapped ? .front : .back
        let secondarySide: CameraSide = state.isSwapped ? .back : .front

        ZStack {
            Color.black
            switch state.layout {
            case .pip:
                pipView(primary: primary, secondary: secondary,
                        primarySide: primarySide, secondarySide: secondarySide, corner: state.corner)
            case .split:
                splitView(primary: primary, secondary: secondary,
                          primarySide: primarySide, secondarySide: secondarySide)
            }
        }
    }

    private func splitView(primary: AVCaptureVideoPreviewLayer?, secondary: AVCaptureVideoPreviewLayer?,
                           primarySide: CameraSide, secondarySide: CameraSide) -> some View {
        VStack(spacing: 2) {
            PreviewLayerView(layer: primary, side: primarySide, vm: vm, gesturesEnabled: true)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            PreviewLayerView(layer: secondary, side: secondarySide, vm: vm, gesturesEnabled: true)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func pipView(primary: AVCaptureVideoPreviewLayer?, secondary: AVCaptureVideoPreviewLayer?,
                         primarySide: CameraSide, secondarySide: CameraSide, corner: PiPCorner) -> some View {
        GeometryReader { geo in
            let size = geo.size
            let mini = PiPGeometry.rect(in: size, corner: corner)
            let border = mini.width * PiPGeometry.borderFraction

            ZStack(alignment: .topLeading) {
                PreviewLayerView(layer: primary, side: primarySide, vm: vm, gesturesEnabled: true)
                    .frame(width: size.width, height: size.height)

                ZStack {
                    PreviewLayerView(layer: secondary, side: secondarySide, vm: vm, gesturesEnabled: false)
                    Color.clear.contentShape(Rectangle())
                }
                .frame(width: mini.width, height: mini.height)
                .clipShape(Circle())
                .overlay(
                    Circle().strokeBorder(Color.white.opacity(0.9), lineWidth: border)
                )
                .offset(x: mini.minX + dragOffset.width, y: mini.minY + dragOffset.height)
                .onTapGesture {
                    vm.swapCameras()
                }
                .gesture(
                    DragGesture(minimumDistance: 8)
                        .onChanged { value in
                            dragOffset = value.translation
                        }
                        .onEnded { value in
                            let center = CGPoint(x: mini.midX + value.translation.width,
                                                 y: mini.midY + value.translation.height)
                            let target = PiPGeometry.nearestCorner(toCenter: center, in: size)
                            withAnimation(.easeOut(duration: 0.2)) {
                                vm.setCorner(target)
                                dragOffset = .zero
                            }
                        }
                )
            }
            .frame(width: size.width, height: size.height, alignment: .topLeading)
        }
    }
}
