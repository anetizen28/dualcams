import AVFoundation

/// Пункт выбора микрофона. id хранится в настройках как строка:
/// "auto", "builtin:bottom|front|back", "port:<UID порта>" (петличка, USB, линейный вход, Bluetooth).
struct MicOption: Identifiable, Equatable {
    let id: String
    let title: String
}

/// Выбор микрофона через AVAudioSession. Сессии захвата не конфигурируют аудиосессию сами
/// (automaticallyConfiguresApplicationAudioSession = false) — это делаем мы.
enum AudioInputManager {
    static let autoID = "auto"

    static func configureSession() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playAndRecord, mode: .videoRecording, options: [.allowBluetooth, .defaultToSpeaker])
            try session.setActive(true)
        } catch {}
    }

    private static func isBluetooth(_ port: AVAudioSessionPortDescription) -> Bool {
        port.portType == .bluetoothHFP || port.portType == .bluetoothLE
    }

    private static func typeName(_ type: AVAudioSession.Port) -> String {
        switch type {
        case .headsetMic: return "гарнитурный вход / петличка"
        case .usbAudio: return "USB"
        case .lineIn: return "линейный вход"
        case .bluetoothHFP, .bluetoothLE: return "Bluetooth"
        default: return type.rawValue
        }
    }

    /// Все доступные сейчас входы: «Авто», встроенные направления и каждый внешний вход по имени.
    static func availableOptions() -> [MicOption] {
        configureSession()
        let inputs = AVAudioSession.sharedInstance().availableInputs ?? []
        var result = [MicOption(id: autoID, title: "Авто (проводной/USB, иначе встроенный)")]

        if let builtIn = inputs.first(where: { $0.portType == .builtInMic }) {
            let orientations = (builtIn.dataSources ?? []).compactMap { $0.orientation }
            if orientations.isEmpty || orientations.contains(.bottom) {
                result.append(MicOption(id: "builtin:bottom", title: "Встроенный — нижний"))
            }
            if orientations.contains(.front) {
                result.append(MicOption(id: "builtin:front", title: "Встроенный — фронтальный"))
            }
            if orientations.contains(.back) {
                result.append(MicOption(id: "builtin:back", title: "Встроенный — тыловой"))
            }
        }
        for port in inputs where port.portType != .builtInMic {
            result.append(MicOption(id: "port:" + port.uid, title: "\(port.portName) (\(typeName(port.portType)))"))
        }
        return result
    }

    /// Название входа, который сейчас реально используется.
    static func currentInputName() -> String? {
        AVAudioSession.sharedInstance().currentRoute.inputs.first?.portName
    }

    static func apply(_ choice: String) {
        configureSession()
        let session = AVAudioSession.sharedInstance()
        let inputs = session.availableInputs ?? []
        let builtIn = inputs.first(where: { $0.portType == .builtInMic })
        let externals = inputs.filter { $0.portType != .builtInMic }

        // Старые значения из прошлых версий приложения.
        var id = choice
        switch choice {
        case "bottom": id = "builtin:bottom"
        case "front": id = "builtin:front"
        case "back": id = "builtin:back"
        case "external": id = externals.first.map { "port:" + $0.uid } ?? autoID
        default: break
        }

        do {
            if id.hasPrefix("builtin:"), let builtIn {
                try session.setPreferredInput(builtIn)
                let name = String(id.dropFirst("builtin:".count))
                let wanted: AVAudioSession.Orientation = (name == "front") ? .front : (name == "back" ? .back : .bottom)
                if let source = builtIn.dataSources?.first(where: { $0.orientation == wanted }) {
                    try builtIn.setPreferredDataSource(source)
                }
                return
            }
            if id.hasPrefix("port:") {
                let uid = String(id.dropFirst("port:".count))
                if let port = externals.first(where: { $0.uid == uid }) {
                    try session.setPreferredInput(port)
                    return
                }
                // Выбранный вход сейчас не подключён — работаем как в «Авто».
            }
            // «Авто»: проводной/USB-вход, если подключён; иначе встроенный.
            // Bluetooth в «Авто» не берём — он режет качество звука (HFP).
            if let wired = externals.first(where: { !isBluetooth($0) }) {
                try session.setPreferredInput(wired)
            } else if let builtIn {
                try session.setPreferredInput(builtIn)
            } else {
                try session.setPreferredInput(nil)
            }
        } catch {}
    }
}
