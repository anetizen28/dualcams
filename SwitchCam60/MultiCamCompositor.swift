import CoreImage
import CoreVideo
import CoreGraphics

/// Собирает кадр для записи размером 1080x1920 (GPU, Core Image).
/// PiP: в файле только одна (текущая) камера на весь кадр — вторая камера НЕ пишется.
/// Сплит: две камеры, верх/низ ровно 50/50.
/// HorizonLock применяется к каждому исходному кадру до раскладки.
/// Используется только из одной очереди — потокобезопасность не требуется.
final class MultiCamCompositor {
    let outputSize: CGSize
    private let context = CIContext(options: [.cacheIntermediates: false])
    private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)

    init(outputSize: CGSize) {
        self.outputSize = outputSize
    }

    private func image(_ buffer: CVPixelBuffer, isFront: Bool, horizon: CGFloat?, frontMirrored: Bool) -> CIImage {
        var result = CIImage(cvPixelBuffer: buffer)
        if let theta = horizon {
            let sign: CGFloat = (isFront && !frontMirrored) ? 1 : -1
            result = result.leveled(by: sign * theta)
        }
        return result
    }

    func render(primary: CVPixelBuffer?, primaryIsFront: Bool,
                secondary: CVPixelBuffer?, secondaryIsFront: Bool,
                state: MultiLayoutState, horizon: CGFloat?, frontMirrored: Bool,
                into out: CVPixelBuffer) {
        let width = outputSize.width
        let height = outputSize.height
        let full = CGRect(x: 0, y: 0, width: width, height: height)
        let black = CIImage(color: CIColor.black).cropped(to: full)
        var result = black

        switch state.layout {
        case .pip:
            if let primary {
                result = image(primary, isFront: primaryIsFront, horizon: horizon, frontMirrored: frontMirrored)
                    .aspectFilled(to: full)
                    .composited(over: black)
            }
        case .split:
            // В координатах Core Image начало внизу: верхняя половина имеет бОльший y.
            let topRect = CGRect(x: 0, y: height / 2, width: width, height: height / 2)
            let bottomRect = CGRect(x: 0, y: 0, width: width, height: height / 2)
            if let primary {
                result = image(primary, isFront: primaryIsFront, horizon: horizon, frontMirrored: frontMirrored)
                    .aspectFilled(to: topRect)
                    .composited(over: result)
            }
            if let secondary {
                result = image(secondary, isFront: secondaryIsFront, horizon: horizon, frontMirrored: frontMirrored)
                    .aspectFilled(to: bottomRect)
                    .composited(over: result)
            }
        }

        context.render(result.cropped(to: full), to: out, bounds: full, colorSpace: colorSpace)
    }
}
