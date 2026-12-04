import SwiftUI
import AVFoundation

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss

    // Инструменты на экране
    @AppStorage(SettingsKey.enableZoomControls) private var enableZoomControls = true
    @AppStorage(SettingsKey.enableHorizonLockFeature) private var enableHorizonLockFeature = true
    @AppStorage(SettingsKey.enableTapFocus) private var enableTapFocus = true
    @AppStorage(SettingsKey.enableAudioMeter) private var enableAudioMeter = true
    @AppStorage(SettingsKey.enableTouchLock) private var enableTouchLock = false

    // Кадр и таймер
    @AppStorage(SettingsKey.frameGuide) private var frameGuideRaw = FrameGuide.off.rawValue
    @AppStorage(SettingsKey.startTimer) private var startTimerSeconds = 0

    // Видео и звук
    @AppStorage(SettingsKey.videoCodec) private var videoCodecRaw = VideoCodecChoice.h264.rawValue
    @AppStorage(SettingsKey.bitrateTier) private var bitrateRaw = BitrateTier.standard.rawValue
    @AppStorage(SettingsKey.micChoice) private var micRaw = AudioInputManager.autoID
    @AppStorage(SettingsKey.mirrorFront) private var mirrorFront = true

    @State private var micChoices: [MicOption] = []
    @State private var currentMicName: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("Кнопки зума (0.5x – 5x)", isOn: $enableZoomControls)
                    Toggle("Блокировка горизонта (HorizonLock)", isOn: $enableHorizonLockFeature)
                    Toggle("Фокус и экспозиция по тапу", isOn: $enableTapFocus)
                    Toggle("Индикатор уровня звука", isOn: $enableAudioMeter)
                    Toggle("Блокировка экрана при записи (тройной тап)", isOn: $enableTouchLock)
                } header: {
                    Text("Инструменты на экране")
                } footer: {
                    Text("Выключите всё, чтобы вернуть максимально чистый экран камеры.")
                }

                Section("Кадр и таймер") {
                    Picker("Разметка кадра", selection: $frameGuideRaw) {
                        ForEach(FrameGuide.allCases) { guide in
                            Text(guide.title).tag(guide.rawValue)
                        }
                    }
                    Picker("Таймер старта записи", selection: $startTimerSeconds) {
                        Text("Выкл").tag(0)
                        Text("3 сек").tag(3)
                        Text("5 сек").tag(5)
                    }
                }

                Section {
                    Picker("Видеокодек", selection: $videoCodecRaw) {
                        ForEach(VideoCodecChoice.allCases) { codec in
                            Text(codec.title).tag(codec.rawValue)
                        }
                    }
                    Picker("Битрейт записи", selection: $bitrateRaw) {
                        ForEach(BitrateTier.allCases) { tier in
                            Text(tier.title).tag(tier.rawValue)
                        }
                    }
                    Picker("Микрофон", selection: $micRaw) {
                        ForEach(micOptions) { option in
                            Text(option.title).tag(option.id)
                        }
                    }
                    Toggle("Зеркалирование фронтальной камеры", isOn: $mirrorFront)
                } header: {
                    Text("Видео и звук")
                } footer: {
                    Text("Петличка и другие внешние микрофоны появляются в списке сразу после подключения. Сейчас активен: \(currentMicName ?? "—").")
                }
            }
            .navigationTitle("Настройки")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Готово") { dismiss() }
                }
            }
            .onAppear { refreshMics() }
            .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)) { _ in
                refreshMics()
            }
        }
    }

    private func refreshMics() {
        micChoices = AudioInputManager.availableOptions()
        currentMicName = AudioInputManager.currentInputName()
    }

    /// Доступные микрофоны + текущий выбор (даже если этот микрофон сейчас не подключён).
    private var micOptions: [MicOption] {
        var options = micChoices
        if options.isEmpty { options = [MicOption(id: AudioInputManager.autoID, title: "Авто")] }
        if !options.contains(where: { $0.id == micRaw }) {
            options.append(MicOption(id: micRaw, title: "Выбранный микрофон (не подключён)"))
        }
        return options
    }
}
