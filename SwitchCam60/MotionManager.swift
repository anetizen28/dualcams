import CoreMotion

/// HorizonLock: угол крена телефона в портрете.
/// Считаем по вектору гравитации (atan2(g.x, -g.y)): attitude.roll в портрете описывает вращение вокруг
/// длинной оси телефона, а не наклон картинки, поэтому для горизонта он не подходит.
/// Знак: положительный угол — телефон наклонён по часовой стрелке (если смотреть на экран).
final class MotionManager: @unchecked Sendable {
    static let shared = MotionManager()

    private let manager = CMMotionManager()
    private let queue = OperationQueue()
    private let lock = NSLock()
    private var smoothed: Double = 0
    private let limit: Double = 40.0 * .pi / 180.0

    private init() {
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .userInteractive
    }

    var isRunning: Bool { manager.isDeviceMotionActive }

    /// Угол в радианах, ограничен ±40°.
    var rollAngle: Double {
        lock.lock(); defer { lock.unlock() }
        return max(-limit, min(limit, smoothed))
    }

    func start() {
        guard manager.isDeviceMotionAvailable, !manager.isDeviceMotionActive else { return }
        manager.deviceMotionUpdateInterval = 1.0 / 100.0
        manager.startDeviceMotionUpdates(to: queue) { [weak self] motion, _ in
            guard let self, let g = motion?.gravity else { return }
            // Телефон лежит экраном вверх/вниз — угол не определён, держим последнее значение.
            guard abs(g.z) < 0.85 else { return }
            let raw = atan2(g.x, -g.y)
            self.lock.lock()
            self.smoothed += 0.25 * (raw - self.smoothed)
            self.lock.unlock()
        }
    }

    func stop() {
        manager.stopDeviceMotionUpdates()
        lock.lock(); smoothed = 0; lock.unlock()
    }
}
