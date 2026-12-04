import SwiftUI
import CoreImage
import CoreMedia
import AVFoundation

extension Color {
    /// #121214
    static let appBackground = Color(red: 18.0 / 255.0, green: 18.0 / 255.0, blue: 20.0 / 255.0)
}

extension CIImage {
    /// Масштабирует с сохранением пропорций так, чтобы заполнить rect (aspect fill), и обрезает по rect.
    func aspectFilled(to rect: CGRect) -> CIImage {
        let e = extent
        guard e.width > 0, e.height > 0 else { return self }
        let scale = max(rect.width / e.width, rect.height / e.height)
        let scaled = transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let dx = rect.midX - scaled.extent.midX
        let dy = rect.midY - scaled.extent.midY
        return scaled
            .transformed(by: CGAffineTransform(translationX: dx, y: dy))
            .cropped(to: rect)
    }
}

/// Копия CMSampleBuffer с PTS (и DTS), уменьшенным на offset.
func retimedSampleBuffer(_ sampleBuffer: CMSampleBuffer, subtracting offset: CMTime) -> CMSampleBuffer? {
    var count: CMItemCount = 0
    CMSampleBufferGetSampleTimingInfoArray(sampleBuffer, entryCount: 0, arrayToFill: nil, entriesNeededOut: &count)
    guard count > 0 else { return nil }

    var timing = [CMSampleTimingInfo](
        repeating: CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: .invalid, decodeTimeStamp: .invalid),
        count: count
    )
    CMSampleBufferGetSampleTimingInfoArray(sampleBuffer, entryCount: count, arrayToFill: &timing, entriesNeededOut: &count)

    for i in 0..<count {
        timing[i].presentationTimeStamp = CMTimeSubtract(timing[i].presentationTimeStamp, offset)
        if timing[i].decodeTimeStamp.isValid {
            timing[i].decodeTimeStamp = CMTimeSubtract(timing[i].decodeTimeStamp, offset)
        }
    }

    var result: CMSampleBuffer?
    let status = CMSampleBufferCreateCopyWithNewTiming(
        allocator: kCFAllocatorDefault,
        sampleBuffer: sampleBuffer,
        sampleTimingEntryCount: count,
        sampleTimingArray: &timing,
        sampleBufferOut: &result
    )
    return status == noErr ? result : nil
}

// MARK: - HorizonLock (GPU, Core Image)

extension CIImage {
    /// Поворачивает изображение вокруг центра на `radians` (положительный — против часовой в системе CI)
    /// и увеличивает ровно настолько, чтобы не появлялись чёрные углы. На ровном горизонте масштаб = 1.
    /// Для портрета 9:16 фиксированных ~1.22x хватает лишь до ~8°; для 35–40° нужно ~1.8x,
    /// поэтому масштаб считается по текущему углу.
    func leveled(by radians: CGFloat) -> CIImage {
        let e = extent
        guard e.width > 0, e.height > 0, abs(radians) > 0.0005 else { return self }
        let c = abs(cos(radians))
        let s = abs(sin(radians))
        let scale = max(c + (e.height / e.width) * s, c + (e.width / e.height) * s) * 1.01
        let transform = CGAffineTransform(translationX: -e.midX, y: -e.midY)
            .concatenating(CGAffineTransform(rotationAngle: radians))
            .concatenating(CGAffineTransform(scaleX: scale, y: scale))
            .concatenating(CGAffineTransform(translationX: e.midX, y: e.midY))
        return transformed(by: transform).cropped(to: e)
    }
}

// MARK: - Зум: сопоставление кнопок 0.5x / 1x / 2x / 5x с реальным videoZoomFactor

struct ZoomMap {
    /// videoZoomFactor, соответствующий «1x» (у tripleCamera/dualWide 1.0 — это 0.5x, а 1x — первый switchOver).
    let mainFactor: CGFloat
    let minDisplay: CGFloat
    let maxDisplay: CGFloat
    let presets: [CGFloat]

    init(device: AVCaptureDevice) {
        let switchOvers = device.virtualDeviceSwitchOverVideoZoomFactors.map { CGFloat(truncating: $0) }
        let types = device.constituentDevices.map { $0.deviceType }
        let hasUltra = (types.first == .builtInUltraWideCamera)
        let main: CGFloat = (hasUltra && !switchOvers.isEmpty) ? max(1, switchOvers[0]) : 1
        mainFactor = main
        minDisplay = device.minAvailableVideoZoomFactor / main
        maxDisplay = min(device.maxAvailableVideoZoomFactor / main, 15)

        // Оптическая «длина» телеобъектива относительно основной камеры.
        var tele: CGFloat?
        if let index = types.firstIndex(of: .builtInTelephotoCamera), index >= 1, index - 1 < switchOvers.count {
            tele = switchOvers[index - 1] / main
        }

        var candidates: [CGFloat] = []
        if hasUltra { candidates.append(0.5) }
        candidates.append(1)
        candidates.append(2)
        if let t = tele, t >= 2.5 {
            let rounded = (t * 2).rounded() / 2   // 3x, 5x ...
            if !candidates.contains(rounded) { candidates.append(rounded) }
        }
        let minVal = minDisplay
let maxVal = maxDisplay
presets = candidates.filter { $0 >= minVal - 0.01 && $0 <= maxVal + 0.01 }
    }
}

// MARK: - Фокус / экспозиция / блокировки

enum DeviceFocus {
    /// Тап: точка интереса + непрерывные режимы (lock == false) либо одиночная наводка перед фиксацией (lock == true).
    static func focus(device: AVCaptureDevice, point: CGPoint, lock: Bool) {
        do { try device.lockForConfiguration() } catch { return }
        if device.isFocusPointOfInterestSupported { device.focusPointOfInterest = point }
        let focusMode: AVCaptureDevice.FocusMode = lock ? .autoFocus : .continuousAutoFocus
        if device.isFocusModeSupported(focusMode) { device.focusMode = focusMode }
        if device.isExposurePointOfInterestSupported { device.exposurePointOfInterest = point }
        let exposureMode: AVCaptureDevice.ExposureMode = lock ? .autoExpose : .continuousAutoExposure
        if device.isExposureModeSupported(exposureMode) { device.exposureMode = exposureMode }
        if device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
            device.whiteBalanceMode = .continuousAutoWhiteBalance
        }
        device.setExposureTargetBias(0, completionHandler: nil)
        device.unlockForConfiguration()
    }

    /// Долгое нажатие: фиксируем фокус, экспозицию и баланс белого.
    static func lockAll(device: AVCaptureDevice) {
        do { try device.lockForConfiguration() } catch { return }
        if device.isFocusModeSupported(.locked) { device.focusMode = .locked }
        if device.isExposureModeSupported(.locked) { device.exposureMode = .locked }
        if device.isWhiteBalanceModeSupported(.locked) { device.whiteBalanceMode = .locked }
        device.unlockForConfiguration()
    }

    /// Возврат в непрерывные AF/AE/AWB (центр кадра, компенсация 0).
    static func resetContinuous(device: AVCaptureDevice) {
        do { try device.lockForConfiguration() } catch { return }
        if device.isFocusPointOfInterestSupported { device.focusPointOfInterest = CGPoint(x: 0.5, y: 0.5) }
        if device.isFocusModeSupported(.continuousAutoFocus) { device.focusMode = .continuousAutoFocus }
        if device.isExposurePointOfInterestSupported { device.exposurePointOfInterest = CGPoint(x: 0.5, y: 0.5) }
        if device.isExposureModeSupported(.continuousAutoExposure) { device.exposureMode = .continuousAutoExposure }
        if device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
            device.whiteBalanceMode = .continuousAutoWhiteBalance
        }
        device.setExposureTargetBias(0, completionHandler: nil)
        device.unlockForConfiguration()
    }

    static func setBias(_ bias: Float, on device: AVCaptureDevice) {
        do { try device.lockForConfiguration() } catch { return }
        let clamped = min(max(bias, device.minExposureTargetBias), device.maxExposureTargetBias)
        device.setExposureTargetBias(clamped, completionHandler: nil)
        device.unlockForConfiguration()
    }
}
