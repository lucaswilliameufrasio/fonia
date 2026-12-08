import AVFoundation
import Foundation

@MainActor
final class CallMix {
    let effects = VoiceEffects()
    private(set) var running = false
    private(set) var activeSounds = Set<URL>()
    var onSounds: (Set<URL>) -> Void = { _ in }
    var onLevel: (Float, Bool) -> Void = { _, _ in }
    var onInterrupted: (String) -> Void = { _ in }
    var voiceVolume: Float = 1
    var monitorVolume: Float = 0.7
    var transmitting = true
    private(set) var pitchOffset: Float = 0

    private var callEngine: AVAudioEngine?
    private var monitorEngine: AVAudioEngine?
    private var previewEngine: AVAudioEngine?
    private var microphone: MicFeed?
    private var bus: AVAudioMixerNode?
    private var limiter: AVAudioUnit?
    private var monitorPlayer: AVAudioPlayerNode?
    private var players: [URL: AVAudioPlayerNode] = [:]
    private var tokens: [URL: UUID] = [:]
    private var soundVolumes: [URL: Float] = [:]
    private var observer: NSObjectProtocol?

    func start(microphoneID: String?, destination: UInt32, monitor: UInt32?, preset: VoicePreset, pitchOffset: Float = 0, gateThreshold: Float = 0.02) throws {
        let resume = activeSounds.compactMap { url in soundVolumes[url].map { (url, $0) } }
        teardown()
        let audio = AVAudioEngine()
        let microphone = MicFeed()
        let bus = AVAudioMixerNode()
        let limiter = LimitedMix.make()
        try microphone.configure(uniqueID: microphoneID)
        try selectVoiceOutput(destination, engine: audio)
        audio.attach(bus)
        audio.attach(limiter)
        audio.attach(microphone.player)
        effects.connect(in: audio, source: microphone.player, format: microphone.format, destination: bus)
        audio.connect(bus, to: limiter, format: microphone.format)
        let limits = gateLimits(threshold: gateThreshold)
        microphone.setGate(open: limits.open, close: limits.close)
        self.pitchOffset = pitchOffset
        effects.apply(preset, pitchOffset: pitchOffset)
        audio.connect(limiter, to: audio.mainMixerNode, format: microphone.format)
        try audio.start()
        microphone.player.play()
        microphone.capture.startRunning()
        guard microphone.capture.isRunning else {
            audio.stop()
            microphone.stop()
            throw VoiceRouteError("O microfone não iniciou. Confira a entrada nos Ajustes de Som.")
        }
        microphone.onLevel = { [weak self] level, dropped in
            Task { @MainActor in self?.onLevel(level, dropped) }
        }
        callEngine = audio
        self.bus = bus
        self.limiter = limiter
        self.microphone = microphone
        running = true
        applyVoiceVolume()
        if let monitor, monitor != 0, monitor != destination {
            startMonitor(monitor, format: microphone.format, source: limiter)
        }
        observe(audio)
        for (url, volume) in resume {
            try? play(url, volume: volume, previewDevice: destination)
        }
    }

    func stop() {
        teardown()
    }

    func apply(_ preset: VoicePreset, pitchOffset: Float) {
        self.pitchOffset = pitchOffset
        effects.apply(preset, pitchOffset: pitchOffset)
        applyVoiceVolume()
    }

    func setGate(threshold: Float) {
        let limits = gateLimits(threshold: threshold)
        microphone?.setGate(open: limits.open, close: limits.close)
    }

    func applyVoiceVolume() {
        effects.gain.outputVolume = transmitting ? effects.boost * voiceVolume : 0
    }

    func setMonitorVolume(_ value: Float) {
        monitorVolume = value
        monitorEngine?.mainMixerNode.outputVolume = value
    }

    func play(_ url: URL, volume: Float, previewDevice: UInt32) throws {
        soundVolumes[url] = volume
        if running, let engine = callEngine, let bus {
            try enqueue(url, volume: volume, engine: engine, mixer: bus)
            return
        }
        if previewDevice == 0 {
            throw VoiceRouteError("Escolha uma saída para ouvir o som.")
        }
        let engine = try preview(on: previewDevice)
        guard let mixer = previewEngine?.mainMixerNode else {
            throw VoiceRouteError("Não foi possível preparar a prévia.")
        }
        try enqueue(url, volume: volume, engine: engine, mixer: mixer)
    }

    func stopSound(_ url: URL) {
        tokens[url] = UUID()
        players[url]?.stop()
        players.removeValue(forKey: url)
        activeSounds.remove(url)
        publishSounds()
        stopPreviewIfIdle()
    }

    func stopSounds() {
        for url in Array(activeSounds) {
            stopSound(url)
        }
    }

    private func preview(on device: UInt32) throws -> AVAudioEngine {
        if let previewEngine, previewEngine.isRunning {
            return previewEngine
        }
        let engine = AVAudioEngine()
        try selectVoiceOutput(device, engine: engine)
        try engine.start()
        previewEngine = engine
        observe(engine)
        return engine
    }

    private func enqueue(_ url: URL, volume: Float, engine: AVAudioEngine, mixer: AVAudioNode) throws {
        let token = UUID()
        tokens[url] = token
        if let existing = players[url] {
            existing.stop()
            engine.detach(existing)
        }
        let player = AVAudioPlayerNode()
        let file = try AVAudioFile(forReading: url)
        engine.attach(player)
        engine.connect(player, to: mixer, format: file.processingFormat)
        players[url] = player
        activeSounds.insert(url)
        publishSounds()
        player.scheduleFile(file, at: nil, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.tokens[url] == token else { return }
                self.stopSound(url)
            }
        }
        player.volume = volume
        player.play()
    }

    private func startMonitor(_ device: UInt32, format: AVAudioFormat, source: AVAudioNode) {
        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        do {
            try selectVoiceOutput(device, engine: engine)
            engine.attach(player)
            engine.connect(player, to: engine.mainMixerNode, format: format)
            engine.mainMixerNode.outputVolume = monitorVolume
            try engine.start()
            player.play()
        } catch {
            engine.stop()
            return
        }
        source.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            guard let copy = Self.copy(buffer) else { return }
            player.scheduleBuffer(copy, completionHandler: nil)
        }
        monitorEngine = engine
        monitorPlayer = player
    }

    private func observe(_ engine: AVAudioEngine) {
        if let observer {
            NotificationCenter.default.removeObserver(observer)
        }
        observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.teardown()
                self.onInterrupted("A configuração de áudio mudou. Confira o destino e reative a voz.")
            }
        }
    }

    private func publishSounds() {
        onSounds(activeSounds)
    }

    private func stopPreviewIfIdle() {
        if activeSounds.isEmpty && !running {
            previewEngine?.stop()
            previewEngine = nil
        }
    }

    private func teardown() {
        if let observer {
            NotificationCenter.default.removeObserver(observer)
        }
        observer = nil
        limiter?.removeTap(onBus: 0)
        microphone?.onLevel = nil
        microphone?.stop()
        microphone = nil
        callEngine?.stop()
        callEngine = nil
        monitorEngine?.stop()
        monitorEngine = nil
        monitorPlayer = nil
        previewEngine?.stop()
        previewEngine = nil
        players.removeAll()
        tokens.removeAll()
        activeSounds.removeAll()
        running = false
        bus = nil
        limiter = nil
        publishSounds()
    }

    private static func copy(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let copy = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: buffer.frameLength),
              let source = buffer.floatChannelData,
              let destination = copy.floatChannelData else {
            return nil
        }
        copy.frameLength = buffer.frameLength
        let frames = Int(buffer.frameLength)
        let channels = Int(buffer.format.channelCount)
        if frames == 0 || channels == 0 {
            return copy
        }
        for channel in 0..<channels {
            destination[channel].update(from: source[channel], count: frames)
        }
        return copy
    }
}
