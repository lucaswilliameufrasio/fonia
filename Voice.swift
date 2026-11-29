import AVFoundation
import AppKit
import CoreAudio
import SwiftUI

struct MicrophoneChoice: Identifiable, Equatable {
    var id: String
    var name: String
}

func captureMicrophones() -> [MicrophoneChoice] {
    let discovery = AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone], mediaType: .audio, position: .unspecified)
    var choices: [MicrophoneChoice] = []
    for device in discovery.devices {
        choices.append(MicrophoneChoice(id: device.uniqueID, name: device.localizedName))
    }
    return choices
}

@MainActor
final class Voice: ObservableObject {
    enum State: Equatable { case idle, requesting, running, failed(String) }
    @Published private(set) var state = State.idle
    @Published var preset: VoicePreset {
        didSet {
            defaults.set(preset.rawValue, forKey: "voicePreset")
            mix.apply(preset)
        }
    }
    @Published var destinationUID: String {
        didSet { defaults.set(destinationUID, forKey: "voiceDestinationUID") }
    }
    @Published var microphoneUID: String {
        didSet { defaults.set(microphoneUID, forKey: "microphoneUID") }
    }
    @Published var monitorEnabled: Bool {
        didSet { defaults.set(monitorEnabled, forKey: "monitorEnabled") }
    }
    @Published var monitorUID: String {
        didSet { defaults.set(monitorUID, forKey: "monitorUID") }
    }
    @Published var voiceVolume: Float {
        didSet {
            defaults.set(voiceVolume, forKey: "voiceVolume")
            mix.voiceVolume = voiceVolume
            mix.applyVoiceVolume()
        }
    }
    @Published var monitorVolume: Float {
        didSet {
            defaults.set(monitorVolume, forKey: "monitorVolume")
            mix.setMonitorVolume(monitorVolume)
        }
    }
    @Published var pushToTalk: Bool {
        didSet {
            defaults.set(pushToTalk, forKey: "pushToTalk")
            onBindingsChanged()
        }
    }
    @Published var muteChord: KeyChord {
        didSet { save(muteChord, key: "muteChord") }
    }
    @Published var talkChord: KeyChord {
        didSet { save(talkChord, key: "talkChord") }
    }
    @Published private(set) var outputs: [OutputEndpoint] = []
    @Published private(set) var microphones: [MicrophoneChoice] = []
    @Published private(set) var inputLevel: Float = 0
    @Published private(set) var droppedAudio = false
    @Published private(set) var transmitting = true
    @Published private(set) var activeSounds = Set<URL>()
    @Published private(set) var setup = Setup.idle
    @Published private(set) var driverPresent = VirtualMicSetup.driverPresent()
    @Published var message = ""

    var onSpeech: (Float) -> Void = { _ in }
    var onEngine: (Bool) -> Void = { _ in }
    var onBindingsChanged: () -> Void = {}

    enum Setup { case idle, downloading, waiting, removing, failed(String) }

    let mix = CallMix()
    private let defaults = UserDefaults.standard
    private var session = UUID()
    private var previewOutput: UInt32?
    private var talkHeld = false
    private var package: URL?
    private var installerObserver: NSObjectProtocol?

    init() {
        VirtualMicSetup.sweepPackages(root: VirtualMicSetup.cacheRoot(), keeping: nil)
        if let raw = defaults.string(forKey: "voicePreset"), let stored = VoicePreset(rawValue: raw) {
            preset = stored
        } else {
            preset = .deep
        }
        destinationUID = defaults.string(forKey: "voiceDestinationUID") ?? ""
        microphoneUID = defaults.string(forKey: "microphoneUID") ?? ""
        if defaults.object(forKey: "monitorEnabled") == nil {
            monitorEnabled = true
        } else {
            monitorEnabled = defaults.bool(forKey: "monitorEnabled")
        }
        monitorUID = defaults.string(forKey: "monitorUID") ?? ""
        voiceVolume = defaults.object(forKey: "voiceVolume") as? Float ?? 1
        monitorVolume = defaults.object(forKey: "monitorVolume") as? Float ?? 0.7
        pushToTalk = defaults.bool(forKey: "pushToTalk")
        muteChord = Self.loadChord(defaults, key: "muteChord") ?? KeyChord(keyCode: 46, modifiers: KeyModifier([.control, .option]).rawValue, label: "M")
        talkChord = Self.loadChord(defaults, key: "talkChord") ?? KeyChord(keyCode: nil, modifiers: KeyModifier([.control, .option]).rawValue, label: "segurar")
        mix.voiceVolume = voiceVolume
        mix.monitorVolume = monitorVolume
        mix.onLevel = { [weak self] level, dropped in
            guard let self else { return }
            self.inputLevel = min(max(level * 4, 0), 1)
            if dropped {
                self.droppedAudio = true
            }
            if self.mix.running {
                self.onSpeech(level)
            }
        }
        mix.onSounds = { [weak self] sounds in
            self?.activeSounds = sounds
        }
        mix.onInterrupted = { [weak self] text in
            guard let self else { return }
            self.state = .failed(text)
            self.onEngine(false)
        }
        refresh()
    }

    var destinationID: UInt32 {
        outputID(uid: destinationUID, in: outputs) ?? 0
    }

    var monitorID: UInt32 {
        if let match = outputID(uid: monitorUID, in: outputs) {
            return match
        }
        return FoniaOutput()
    }

    var monitorName: String {
        if monitorID != 0 {
            for output in outputs where output.id == monitorID {
                return output.name
            }
        }
        return "saída padrão do Mac"
    }

    var menuSymbol: String {
        if state == .running {
            return transmitting ? "mic.fill" : "mic.slash.fill"
        }
        return "slider.vertical.3"
    }

    var callReady: Bool {
        hasCallInterface(in: outputs) || driverPresent
    }

    func refresh() {
        driverPresent = VirtualMicSetup.driverPresent()
        outputs = currentOutputs()
        microphones = captureMicrophones()
        if case .removing = setup, preferredCallTarget(in: outputs) == nil, !driverPresent {
            setup = .idle
            discardPackage()
        }
        if (state == .running || state == .requesting), previewOutput == nil, destinationID == 0 {
            stop()
            state = .failed("A saída foi desconectada. Reconecte o dispositivo ou escolha outra saída.")
            return
        }
        if destinationID == 0, let preferred = preferredCallTarget(in: outputs) {
            destinationUID = preferred.uid
        }
        if let preferred = preferredCallTarget(in: outputs), case .waiting = setup, state != .running, state != .requesting {
            destinationUID = preferred.uid
            setup = .idle
        }
    }

    func configureCalls(_ action: DriverAction = .install) async {
        if case .downloading = setup {
            return
        }
        setup = .downloading
        do {
            let package = try await VirtualMicSetup.download(action)
            guard NSWorkspace.shared.open(package) else {
                VirtualMicSetup.removePackage(at: package)
                throw VoiceRouteError("Não foi possível abrir o Instalador do macOS.")
            }
            self.package = package
            watchInstaller()
            setup = action == .install ? .waiting : .removing
            refresh()
        } catch {
            setup = .failed(error.localizedDescription)
        }
    }

    func start(preview: Bool = false) async {
        if mix.running || state == .requesting {
            return
        }
        let route = preview ? FoniaOutput() : destinationID
        if route == 0 || (preview && isVirtual(route)) {
            state = .failed(preview
                ? "Selecione os fones como saída padrão do Mac para ouvir o teste."
                : "Escolha para onde enviar a voz.")
            return
        }
        if let selected = microphones.first(where: { $0.id == microphoneUID }), selected.name.hasPrefix("BlackHole") {
            state = .failed("Escolha um microfone físico. BlackHole não pode ser a entrada.")
            return
        }
        previewOutput = preview ? route : nil
        let token = UUID()
        session = token
        state = .requesting
        droppedAudio = false
        let allowed = await AVCaptureDevice.requestAccess(for: .audio)
        if session != token {
            return
        }
        if !allowed {
            state = .failed("Permita o microfone em Ajustes do Sistema → Privacidade e Segurança → Microfone.")
            previewOutput = nil
            return
        }
        let inputID = FoniaInput()
        if inputID == route && isVirtual(inputID) {
            state = .failed("Escolha um microfone físico como entrada padrão do Mac.")
            previewOutput = nil
            return
        }
        let monitor = (!preview && monitorEnabled) ? monitorID : nil
        do {
            try mix.start(
                microphoneID: microphoneUID.isEmpty ? nil : microphoneUID,
                destination: route,
                monitor: monitor,
                preset: preset)
            transmitting = pushToTalk ? talkHeld : true
            mix.transmitting = transmitting
            mix.voiceVolume = voiceVolume
            mix.applyVoiceVolume()
            state = .running
            onEngine(true)
            if preview {
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(5))
                    guard let self, self.session == token else { return }
                    self.stop()
                }
            }
        } catch {
            state = .failed("Não foi possível iniciar a voz: \(error.localizedDescription)")
            previewOutput = nil
            onEngine(false)
        }
    }

    func stop() {
        session = UUID()
        mix.stop()
        previewOutput = nil
        transmitting = true
        inputLevel = 0
        state = .idle
        onEngine(false)
    }

    func toggleTransmission() {
        if state != .running {
            Task { await start() }
            return
        }
        transmitting.toggle()
        mix.transmitting = transmitting
        mix.applyVoiceVolume()
    }

    func setPushToTalk(_ held: Bool) {
        if !pushToTalk {
            return
        }
        talkHeld = held
        if held && state != .running && state != .requesting {
            transmitting = true
            Task { await start() }
            return
        }
        transmitting = held
        mix.transmitting = held
        mix.applyVoiceVolume()
    }

    func playSound(_ url: URL, volume: Float) {
        let preview = monitorEnabled ? monitorID : FoniaOutput()
        do {
            try mix.play(url, volume: volume, previewDevice: state == .running ? destinationID : preview)
            message = ""
        } catch {
            message = error.localizedDescription
        }
    }

    func stopSound(_ url: URL) {
        mix.stopSound(url)
    }

    func stopSounds() {
        mix.stopSounds()
    }

    private func isVirtual(_ id: UInt32) -> Bool {
        for output in outputs where output.id == id {
            return output.kind != .physical
        }
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyTransportType, mScope: kAudioObjectPropertyScopeGlobal, mElement: 0)
        var transport: UInt32 = 0
        var size = UInt32(MemoryLayout.size(ofValue: transport))
        let status = AudioObjectGetPropertyData(id, &address, 0, nil, &size, &transport)
        return status != noErr || transport == kAudioDeviceTransportTypeVirtual || transport == kAudioDeviceTransportTypeAggregate
    }

    private func watchInstaller() {
        if installerObserver != nil {
            return
        }
        installerObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: .main) { [weak self] note in
            let application = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            if application?.bundleIdentifier == "com.apple.installer" {
                Task { @MainActor in
                    self?.discardPackage()
                }
            }
        }
    }

    private func discardPackage() {
        if let package {
            VirtualMicSetup.removePackage(at: package)
        }
        package = nil
    }

    private func save(_ chord: KeyChord, key: String) {
        if let data = try? JSONEncoder().encode(chord) {
            defaults.set(data, forKey: key)
        }
        onBindingsChanged()
    }

    private static func loadChord(_ defaults: UserDefaults, key: String) -> KeyChord? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(KeyChord.self, from: data)
    }
}

struct VoicePanel: View {
    @ObservedObject var voice: Voice
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("Voz", selection: $voice.preset) {
                ForEach(VoicePreset.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            Picker("Microfone", selection: $voice.microphoneUID) {
                Text("Padrão do Mac").tag("")
                ForEach(voice.microphones) { microphone in
                    Text(microphone.name).tag(microphone.id)
                }
            }.disabled(voice.state == .running || voice.state == .requesting)
            Picker("Enviar para", selection: $voice.destinationUID) {
                Text("Escolha uma saída").tag("")
                ForEach(voice.outputs) { output in
                    Text(output.kind == .physical ? output.name : "\(output.name) · virtual").tag(output.uid)
                }
            }.disabled(voice.state == .running || voice.state == .requesting)
            Toggle("Ouvir nos fones", isOn: $voice.monitorEnabled)
            if voice.monitorEnabled {
                Picker("Monitor", selection: $voice.monitorUID) {
                    Text("Saída padrão do Mac").tag("")
                    ForEach(voice.outputs) { output in
                        Text(output.name).tag(output.uid)
                    }
                }.disabled(voice.state == .running || voice.state == .requesting)
                Slider(value: $voice.monitorVolume, in: 0...1).accessibilityLabel("Volume do monitor")
                Text("Você se ouve em \(voice.monitorName). Alto-falantes podem realimentar o microfone.")
                    .font(.caption)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Slider(value: $voice.voiceVolume, in: 0...1).accessibilityLabel("Volume da voz")
            ProgressView(value: voice.inputLevel).accessibilityLabel("Nível do microfone")
            if voice.droppedAudio {
                Text("Parte do áudio do microfone foi descartada para não atrasar a voz.").font(.caption)
            }
            switch voice.state {
            case .running:
                HStack(spacing: 6) {
                    Circle()
                        .fill(.orange)
                        .frame(width: 8, height: 8)
                        .accessibilityHidden(true)
                    Text(voice.transmitting ? "Microfone aberto" : "Microfone aberto · voz mutada")
                        .font(.caption)
                }
                Button(voice.transmitting ? "Mutar voz" : "Voltar a falar") { voice.toggleTransmission() }
                Button("Desativar microfone") { voice.stop() }
            case .requesting:
                Button("Cancelar ativação") { voice.stop() }
            default:
                if case let .failed(message) = voice.state {
                    Text(message).font(.callout)
                }
                Button("Ativar microfone") { Task { await voice.start() } }.disabled(voice.destinationID == 0)
                Button("Ouvir teste de 5 segundos") { Task { await voice.start(preview: true) } }
                Text("O teste usa a saída padrão. Prefira fones para evitar microfonia.").font(.caption)
            }
            if !voice.message.isEmpty {
                Text(voice.message).font(.caption)
            }
        }.onAppear { voice.refresh() }
    }
}

struct DriverPanel: View {
    @ObservedObject var voice: Voice
    @State private var confirmingRemoval = false
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if hasCallInterface(in: voice.outputs) {
                Text("Uma interface virtual já pode receber a chamada. Escolha-a em Enviar para. O instalador abaixo continua sendo o BlackHole 2ch.").font(.caption).fixedSize(horizontal: false, vertical: true)
            }
            if preferredCallTarget(in: voice.outputs)?.kind == .blackHole2ch || voice.driverPresent && voice.outputs.contains(where: { $0.kind == .blackHole2ch }) {
                removal
            } else if voice.driverPresent && preferredCallTarget(in: voice.outputs) == nil {
                Text("BlackHole 2ch instalado. A saída ainda não apareceu no macOS. Se você acabou de instalar, reinicie o Mac; não é preciso reinstalar.").font(.caption).fixedSize(horizontal: false, vertical: true)
            } else {
                switch voice.setup {
                case .downloading:
                    Text("Baixando BlackHole 2ch…").font(.caption)
                case .waiting:
                    Text("Conclua a instalação do BlackHole 2ch. Se a saída não aparecer, reinicie o Mac.").font(.caption)
                    Button("Reabrir instalador") { Task { await voice.configureCalls() } }
                default:
                    if case let .failed(message) = voice.setup {
                        Text(message).font(.caption)
                    }
                    Text("Para usar a voz em chamadas, instale a interface virtual BlackHole 2ch ou escolha outra interface já presente no Mac.").font(.caption).fixedSize(horizontal: false, vertical: true)
                    Button("Instalar interface para chamadas…") { Task { await voice.configureCalls() } }
                }
            }
        }.onAppear { voice.refresh() }
    }

    @ViewBuilder private var removal: some View {
        switch voice.setup {
        case .downloading:
            Text("Verificando pacote oficial…").font(.caption)
        default:
            if case .removing = voice.setup {
                Text("Conclua a remoção no Instalador do macOS.").font(.caption)
            }
            if case let .failed(message) = voice.setup {
                Text(message).font(.caption)
            }
            Button("Remover BlackHole 2ch…") { confirmingRemoval = true }
                .disabled(voice.state == .requesting)
                .alert("Remover o BlackHole 2ch deste Mac?", isPresented: $confirmingRemoval) {
                    Button("Cancelar", role: .cancel) {}
                    Button("Abrir desinstalador", role: .destructive) {
                        voice.stop()
                        Task { await voice.configureCalls(.remove) }
                    }
                } message: {
                    Text("A interface deixará de funcionar em todos os apps. O desinstalador reinicia o áudio do Mac e pode interromper chamadas e gravações.")
                }
        }
    }
}
