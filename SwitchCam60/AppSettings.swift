import Foundation

/// Ключи совпадают с @AppStorage в SettingsView, поэтому движки читают те же значения из UserDefaults.
enum SettingsKey {
    static let enableZoomControls = "enableZoomControls"
    static let enableHorizonLockFeature = "enableHorizonLockFeature"
    static let enableTapFocus = "enableTapFocus"
    static let enableAudioMeter = "enableAudioMeter"
    static let enableTouchLock = "enableTouchLock"
    static let frameGuide = "frameGuide"
    static let startTimer = "startTimerSeconds"
    static let videoCodec = "videoCodec"
    static let bitrateTier = "bitrateTier"
    static let micChoice = "micChoice"
    static let mirrorFront = "mirrorFrontCamera"
}

enum FrameGuide: String, CaseIterable, Identifiable {
    case off, grid, safeZone, center
    var id: String { rawValue }
    var title: String {
        switch self {
        case .off: return "Выкл"
        case .grid: return "Сетка 3×3"
        case .safeZone: return "Безопасная зона 9:16 (только на 1x)"
        case .center: return "Центр"
        }
    }
}

enum VideoCodecChoice: String, CaseIterable, Identifiable {
    case h264, hevc
    var id: String { rawValue }
    var title: String { self == .h264 ? "H.264" : "HEVC (H.265)" }
}

enum BitrateTier: String, CaseIterable, Identifiable {
    case standard, high, max
    var id: String { rawValue }
    var title: String {
        switch self {
        case .standard: return "Стандарт (16 Мбит/с)"
        case .high: return "Высокий (28 Мбит/с)"
        case .max: return "Максимум (50 Мбит/с)"
        }
    }
    var bitsPerSecond: Int {
        switch self {
        case .standard: return 16_000_000
        case .high: return 28_000_000
        case .max: return 50_000_000
        }
    }
}

struct AppSettings: Equatable {
    var enableZoomControls = true
    var enableHorizonLockFeature = true
    var enableTapFocus = true
    var enableAudioMeter = true
    var enableTouchLock = false
    var frameGuide: FrameGuide = .off
    var startTimerSeconds = 0
    var videoCodec: VideoCodecChoice = .h264
    var bitrateTier: BitrateTier = .standard
    var micChoice: String = "auto"
    var mirrorFront = true

    static func registerDefaults() {
        UserDefaults.standard.register(defaults: [
            SettingsKey.enableZoomControls: true,
            SettingsKey.enableHorizonLockFeature: true,
            SettingsKey.enableTapFocus: true,
            SettingsKey.enableAudioMeter: true,
            SettingsKey.enableTouchLock: false,
            SettingsKey.frameGuide: FrameGuide.off.rawValue,
            SettingsKey.startTimer: 0,
            SettingsKey.videoCodec: VideoCodecChoice.h264.rawValue,
            SettingsKey.bitrateTier: BitrateTier.standard.rawValue,
            SettingsKey.micChoice: "auto",
            SettingsKey.mirrorFront: true
        ])
    }

    static func load() -> AppSettings {
        let d = UserDefaults.standard
        func flag(_ key: String, _ fallback: Bool) -> Bool { (d.object(forKey: key) as? Bool) ?? fallback }
        var s = AppSettings()
        s.enableZoomControls = flag(SettingsKey.enableZoomControls, true)
        s.enableHorizonLockFeature = flag(SettingsKey.enableHorizonLockFeature, true)
        s.enableTapFocus = flag(SettingsKey.enableTapFocus, true)
        s.enableAudioMeter = flag(SettingsKey.enableAudioMeter, true)
        s.enableTouchLock = flag(SettingsKey.enableTouchLock, false)
        s.frameGuide = FrameGuide(rawValue: d.string(forKey: SettingsKey.frameGuide) ?? "") ?? .off
        s.startTimerSeconds = (d.object(forKey: SettingsKey.startTimer) as? Int) ?? 0
        s.videoCodec = VideoCodecChoice(rawValue: d.string(forKey: SettingsKey.videoCodec) ?? "") ?? .h264
        s.bitrateTier = BitrateTier(rawValue: d.string(forKey: SettingsKey.bitrateTier) ?? "") ?? .standard
        s.micChoice = d.string(forKey: SettingsKey.micChoice) ?? "auto"
        s.mirrorFront = flag(SettingsKey.mirrorFront, true)
        return s
    }

    /// Быстрый доступ для движков/превью (без загрузки всей структуры).
    static var mirrorFront: Bool {
        (UserDefaults.standard.object(forKey: SettingsKey.mirrorFront) as? Bool) ?? true
    }
}
