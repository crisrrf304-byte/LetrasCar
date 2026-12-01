import AVFoundation

/// Reproduce silencio mezclado con Spotify para que iOS no suspenda la app
/// en segundo plano y así pueda ir actualizando la letra en CarPlay.
/// (Truco válido para uso personal; Apple no lo aceptaría en la App Store.)
final class BackgroundKeeper: NSObject {
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
    private lazy var silence: AVAudioPCMBuffer = {
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44_100)!
        buffer.frameLength = 44_100
        if let channel = buffer.floatChannelData?[0] {
            channel.update(repeating: 0, count: Int(buffer.frameLength))
        }
        return buffer
    }()
    private(set) var isRunning = false
    /// Cuántas veces hubo que revivir el audio (para diagnóstico).
    private(set) var restarts = 0

    override init() {
        super.init()
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(handleInterruption(_:)),
                           name: AVAudioSession.interruptionNotification, object: nil)
        center.addObserver(self, selector: #selector(handleReset),
                           name: AVAudioSession.mediaServicesWereResetNotification, object: nil)
        // Al conectar/desconectar CarPlay, Bluetooth o cambiar la salida de audio,
        // iOS detiene el motor de audio: hay que volver a encenderlo.
        center.addObserver(self, selector: #selector(handleChange),
                           name: .AVAudioEngineConfigurationChange, object: engine)
        center.addObserver(self, selector: #selector(handleChange),
                           name: AVAudioSession.routeChangeNotification, object: nil)
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        revive()
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        player.stop()
        engine.stop()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    /// Se llama seguido desde el motor: si el audio se cayó, lo revive.
    func ensureRunning() {
        guard isRunning else { return }
        if !engine.isRunning || !player.isPlaying {
            restarts += 1
            revive()
        }
    }

    private func revive() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try session.setActive(true)
            if !engine.isRunning {
                engine.prepare()
                try engine.start()
            }
        } catch {
            print("No se pudo iniciar el audio de fondo: \(error)")
            return
        }
        player.stop()
        player.scheduleBuffer(silence, at: nil, options: .loops)
        player.play()
    }

    @objc private func handleInterruption(_ note: Notification) {
        guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              AVAudioSession.InterruptionType(rawValue: raw) == .ended else { return }
        DispatchQueue.main.async { self.ensureRunning() }
    }

    @objc private func handleChange() {
        // Pequeña espera para que iOS termine de cambiar la ruta de audio.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self.ensureRunning() }
    }

    @objc private func handleReset() {
        DispatchQueue.main.async {
            guard self.isRunning else { return }
            self.restarts += 1
            self.revive()
        }
    }
}
