import Accelerate
import AudioToolbox
import CoreMedia
import QuartzCore

struct AudioLevel {
    var rms: Float   // 0...1
    var peak: Float  // 0...1
}

/// RMS и пик из аудио-буфера (Int16 или Float32 LPCM) через Accelerate.
func measureAudioLevel(_ sampleBuffer: CMSampleBuffer) -> AudioLevel? {
    guard let format = CMSampleBufferGetFormatDescription(sampleBuffer),
          let asbdPointer = CMAudioFormatDescriptionGetStreamBasicDescription(format),
          let block = CMSampleBufferGetDataBuffer(sampleBuffer) else { return nil }
    let asbd = asbdPointer.pointee
    guard asbd.mFormatID == kAudioFormatLinearPCM else { return nil }

    var lengthAtOffset = 0
    var totalLength = 0
    var dataPointer: UnsafeMutablePointer<Int8>?
    let status = CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: &lengthAtOffset,
                                             totalLengthOut: &totalLength, dataPointerOut: &dataPointer)
    guard status == kCMBlockBufferNoErr, let dataPointer, lengthAtOffset > 0 else { return nil }

    let isFloat = (asbd.mFormatFlags & kAudioFormatFlagIsFloat) != 0
    let bits = Int(asbd.mBitsPerChannel)
    var rms: Float = 0
    var peak: Float = 0

    if isFloat && bits == 32 {
        let count = lengthAtOffset / MemoryLayout<Float>.size
        guard count > 0 else { return nil }
        dataPointer.withMemoryRebound(to: Float.self, capacity: count) { p in
            vDSP_rmsqv(p, 1, &rms, vDSP_Length(count))
            vDSP_maxmgv(p, 1, &peak, vDSP_Length(count))
        }
    } else if !isFloat && bits == 16 {
        let count = lengthAtOffset / MemoryLayout<Int16>.size
        guard count > 0 else { return nil }
        var floats = [Float](repeating: 0, count: count)
        dataPointer.withMemoryRebound(to: Int16.self, capacity: count) { p in
            vDSP_vflt16(p, 1, &floats, 1, vDSP_Length(count))
        }
        vDSP_rmsqv(floats, 1, &rms, vDSP_Length(count))
        vDSP_maxmgv(floats, 1, &peak, vDSP_Length(count))
        rms /= 32768.0
        peak /= 32768.0
    } else {
        return nil
    }
    return AudioLevel(rms: rms, peak: peak)
}

/// Копит пик между обновлениями и отдаёт уровень ~15 раз в секунду. Использовать из одной очереди.
final class AudioMeter {
    private var lastEmit = CACurrentMediaTime()
    private var peakHold: Float = 0
    private var rmsHold: Float = 0

    func process(_ sampleBuffer: CMSampleBuffer, emit: (Float, Bool) -> Void) {
        guard let level = measureAudioLevel(sampleBuffer) else { return }
        peakHold = max(peakHold, level.peak)
        rmsHold = max(rmsHold, level.rms)
        let now = CACurrentMediaTime()
        if now - lastEmit >= 1.0 / 15.0 {
            let db = 20 * log10(max(rmsHold, 0.000_001))
            let normalized = max(0, min(1, (db + 60) / 60))
            emit(normalized, peakHold >= 0.98)
            peakHold = 0
            rmsHold = 0
            lastEmit = now
        }
    }
}
