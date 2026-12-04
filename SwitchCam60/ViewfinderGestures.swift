import UIKit
import AVFoundation

struct ViewfinderGestureConfig: Equatable {
    var tapFocus = false        // короткий тап = фокус/экспозиция, долгое нажатие = AE/AF LOCK
    var doubleTapSwap = false   // «2 камеры»: двойной тап = обмен камер
    var tripleTapLock = false   // тройной тап = замок экрана (только во время записи и если включено в настройках)
    var zoom = false            // pinch-to-zoom
    var exposurePan = false     // вертикальный свайп после тапа = компенсация экспозиции
}

/// Набор UIKit-жестов на видоискателе. UIKit выбран вместо цепочки SwiftUI-жестов, потому что:
/// даёт точку касания, умеет «одинарный тап ждёт двойной/тройной» и позволяет включать жесты по одному.
/// Координаты касания переводятся в точки интереса камеры через captureDevicePointConverted
/// (учитывает поворот на 90°, зеркалирование фронталки и videoGravity).
@MainActor
final class ViewfinderGestureController: NSObject, UIGestureRecognizerDelegate {
    var config = ViewfinderGestureConfig() {
        didSet { if config != oldValue { applyConfig() } }
    }
    var side: CameraSide = .back
    var layerProvider: (() -> AVCaptureVideoPreviewLayer?)?

    var onTap: ((_ windowPoint: CGPoint, _ devicePoint: CGPoint, _ side: CameraSide) -> Void)?
    var onLongPress: ((_ windowPoint: CGPoint, _ devicePoint: CGPoint, _ side: CameraSide) -> Void)?
    var onDoubleTap: (() -> Void)?
    var onTripleTap: (() -> Void)?
    var onPinchBegan: (() -> Void)?
    var onPinchChanged: ((_ scale: CGFloat) -> Void)?
    var onPinchEnded: (() -> Void)?
    var onPanBegan: (() -> Void)?
    var onPanChanged: ((_ translationY: CGFloat) -> Void)?
    var onPanEnded: (() -> Void)?

    private weak var view: UIView?
    private let singleTap = UITapGestureRecognizer()
    private let doubleTap = UITapGestureRecognizer()
    private let tripleTap = UITapGestureRecognizer()
    private let longPress = UILongPressGestureRecognizer()
    private let pinch = UIPinchGestureRecognizer()
    private let pan = UIPanGestureRecognizer()

    init(view: UIView) {
        self.view = view
        super.init()

        singleTap.numberOfTapsRequired = 1
        doubleTap.numberOfTapsRequired = 2
        tripleTap.numberOfTapsRequired = 3
        longPress.minimumPressDuration = 0.5
        pan.maximumNumberOfTouches = 1

        singleTap.addTarget(self, action: #selector(handleSingleTap(_:)))
        doubleTap.addTarget(self, action: #selector(handleDoubleTap(_:)))
        tripleTap.addTarget(self, action: #selector(handleTripleTap(_:)))
        longPress.addTarget(self, action: #selector(handleLongPress(_:)))
        pinch.addTarget(self, action: #selector(handlePinch(_:)))
        pan.addTarget(self, action: #selector(handlePan(_:)))

        // Одинарный тап ждёт, пока не откажут двойной и тройной (если они включены).
        singleTap.require(toFail: doubleTap)
        doubleTap.require(toFail: tripleTap)

        let all: [UIGestureRecognizer] = [singleTap, doubleTap, tripleTap, longPress, pinch, pan]
        for recognizer in all {
            recognizer.delegate = self
            recognizer.cancelsTouchesInView = false
            view.addGestureRecognizer(recognizer)
        }
        applyConfig()
    }

    private func applyConfig() {
        singleTap.isEnabled = config.tapFocus
        longPress.isEnabled = config.tapFocus
        doubleTap.isEnabled = config.doubleTapSwap
        tripleTap.isEnabled = config.tripleTapLock
        pinch.isEnabled = config.zoom
        pan.isEnabled = config.exposurePan
    }

    private func devicePoint(for point: CGPoint, in view: UIView) -> CGPoint {
        if let layer = layerProvider?() {
            return layer.captureDevicePointConverted(fromLayerPoint: point)
        }
        return CGPoint(x: point.x / max(view.bounds.width, 1), y: point.y / max(view.bounds.height, 1))
    }

    @objc private func handleSingleTap(_ g: UITapGestureRecognizer) {
        guard g.state == .ended, let view else { return }
        let p = g.location(in: view)
        onTap?(view.convert(p, to: nil), devicePoint(for: p, in: view), side)
    }

    @objc private func handleDoubleTap(_ g: UITapGestureRecognizer) {
        guard g.state == .ended else { return }
        onDoubleTap?()
    }

    @objc private func handleTripleTap(_ g: UITapGestureRecognizer) {
        guard g.state == .ended else { return }
        onTripleTap?()
    }

    @objc private func handleLongPress(_ g: UILongPressGestureRecognizer) {
        guard g.state == .began, let view else { return }
        let p = g.location(in: view)
        onLongPress?(view.convert(p, to: nil), devicePoint(for: p, in: view), side)
    }

    @objc private func handlePinch(_ g: UIPinchGestureRecognizer) {
        switch g.state {
        case .began: onPinchBegan?()
        case .changed: onPinchChanged?(g.scale)
        case .ended, .cancelled, .failed: onPinchEnded?()
        default: break
        }
    }

    @objc private func handlePan(_ g: UIPanGestureRecognizer) {
        guard let view else { return }
        switch g.state {
        case .began: onPanBegan?()
        case .changed: onPanChanged?(g.translation(in: view).y)
        case .ended, .cancelled, .failed: onPanEnded?()
        default: break
        }
    }

    nonisolated func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                                       shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        gestureRecognizer is UIPinchGestureRecognizer || other is UIPinchGestureRecognizer
    }
}
