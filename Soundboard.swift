import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

struct SoundLibrary {
    let folder: URL

    func list() throws -> [URL] {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    func add(_ source: URL) throws {
        let file = try AVAudioFile(forReading: source)
        guard file.length > 0, (1...2).contains(file.processingFormat.channelCount) else {
            throw VoiceRouteError("Escolha um clipe mono ou estéreo com áudio.")
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let destination = folder.appendingPathComponent(source.lastPathComponent)
        guard !FileManager.default.fileExists(atPath: destination.path) else {
            throw VoiceRouteError("Já existe um som com o nome \(source.lastPathComponent).")
        }
        try FileManager.default.copyItem(at: source, to: destination)
    }
}

struct ClipBinding {
    var url: URL
    var chord: KeyChord
}

@MainActor
final class Soundboard: ObservableObject {
    private let library = SoundLibrary(folder: URL.applicationSupportDirectory.appending(path: "Fonia/Sons", directoryHint: .isDirectory))
    private let defaults = UserDefaults.standard
    @Published private(set) var sounds: [URL] = []
    @Published var message = ""
    @Published var volumes: [String: Float] {
        didSet { store(volumes, key: "soundVolumes") }
    }
    @Published var hotkeys: [String: KeyChord] {
        didSet {
            store(hotkeys, key: "soundHotkeys")
            onBindingsChanged()
        }
    }
    var playRequest: (URL, Float) -> Void = { _, _ in }
    var onBindingsChanged: () -> Void = {}
    private var engine: AVAudioEngine?
    private var observer: NSObjectProtocol?
    private var generation = UUID()
    private var playingOnce: URL?

    init() {
        volumes = [:]
        hotkeys = [:]
        if let data = defaults.data(forKey: "soundVolumes"),
           let decoded = try? JSONDecoder().decode([String: Float].self, from: data) {
            volumes = decoded
        }
        if let data = defaults.data(forKey: "soundHotkeys"),
           let decoded = try? JSONDecoder().decode([String: KeyChord].self, from: data) {
            hotkeys = decoded
        }
    }

    var clipBindings: [ClipBinding] {
        var bindings: [ClipBinding] = []
        for sound in sounds {
            if let chord = hotkeys[sound.lastPathComponent] {
                bindings.append(ClipBinding(url: sound, chord: chord))
            }
        }
        return bindings
    }

    func reload() {
        do {
            sounds = try library.list()
        } catch {
            message = error.localizedDescription
        }
        onBindingsChanged()
    }

    func add(_ urls: [URL]) {
        var failures: [String] = []
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer {
                if scoped {
                    url.stopAccessingSecurityScopedResource()
                }
            }
            do {
                try library.add(url)
            } catch {
                failures.append("\(url.lastPathComponent): \(error.localizedDescription)")
            }
        }
        message = failures.joined(separator: "\n")
        reload()
    }

    func remove(_ url: URL) {
        hotkeys.removeValue(forKey: url.lastPathComponent)
        volumes.removeValue(forKey: url.lastPathComponent)
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            message = error.localizedDescription
        }
        reload()
    }

    func volume(for url: URL) -> Float {
        volumes[url.lastPathComponent] ?? 1
    }

    func setVolume(_ url: URL, _ value: Float) {
        volumes[url.lastPathComponent] = min(max(value, 0), 1)
    }

    func play(_ url: URL) {
        playRequest(url, volume(for: url))
    }

    func setHotkey(_ url: URL, _ chord: KeyChord?) {
        if let chord {
            hotkeys[url.lastPathComponent] = chord
        } else {
            hotkeys.removeValue(forKey: url.lastPathComponent)
        }
    }

    func playOnce(_ url: URL, to device: AudioDeviceID) {
        stopOnce()
        let audio = AVAudioEngine()
        let token = generation
        do {
            let file = try AVAudioFile(forReading: url)
            try selectVoiceOutput(device, engine: audio)
            let player = AVAudioPlayerNode()
            audio.attach(player)
            audio.connect(player, to: audio.mainMixerNode, format: file.processingFormat)
            try audio.start()
            engine = audio
            playingOnce = url
            message = ""
            observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: audio, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.generation == token else { return }
                    self.stopOnce()
                    self.message = "A saída de áudio mudou. Toque o som novamente."
                }
            }
            player.scheduleFile(file, at: nil, completionCallbackType: .dataPlayedBack) { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.generation == token else { return }
                    self.stopOnce()
                }
            }
            player.play()
        } catch {
            audio.stop()
            message = "Não foi possível tocar o som: \(error.localizedDescription)"
        }
    }

    var playing: URL? { playingOnce }

    func stop() {
        stopOnce()
    }

    private func stopOnce() {
        generation = UUID()
        if let observer {
            NotificationCenter.default.removeObserver(observer)
        }
        observer = nil
        engine?.stop()
        engine = nil
        playingOnce = nil
    }

    private func store<Value: Encodable>(_ value: Value, key: String) {
        if let data = try? JSONEncoder().encode(value) {
            defaults.set(data, forKey: key)
        }
    }
}

struct SoundboardButton: View {
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Button("Painel de sons", systemImage: "square.grid.2x2") {
            NSApp.activate(ignoringOtherApps: true)
            openWindow(id: "sounds")
        }
    }
}

struct SoundboardPanel: View {
    @ObservedObject var board: Soundboard
    @ObservedObject var voice: Voice
    @StateObject private var capture = ChordCapture()
    @State private var importing = false
    @State private var capturing: URL?
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Meus sons").font(.title2.bold())
                Spacer()
                if !board.sounds.isEmpty {
                    importButton
                }
                if !voice.activeSounds.isEmpty {
                    Button("Parar sons") { voice.stopSounds() }
                }
            }.padding()
            Divider()
            if !board.message.isEmpty || !voice.message.isEmpty {
                Text([board.message, voice.message].filter { !$0.isEmpty }.joined(separator: "\n"))
                    .font(.callout).padding(.horizontal)
            }
            if board.sounds.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "square.grid.2x2").font(.largeTitle).foregroundStyle(.secondary)
                    Text("Adicione seu primeiro som").font(.headline)
                    Text("Cada clipe vira um botão. Dá para tocar vários ao mesmo tempo.").foregroundStyle(.secondary)
                    importButton.buttonStyle(.borderedProminent)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 140))], spacing: 18) {
                        ForEach(board.sounds, id: \.self) { url in
                            soundButton(url)
                        }
                    }.padding()
                }
            }
            Divider()
            HStack {
                Label(footer, systemImage: "cable.connector").foregroundStyle(.secondary)
                Spacer()
                if !voice.callReady {
                    SettingsLink { Text("Configurar…") }
                }
            }.font(.callout).padding(12)
        }.frame(minWidth: 460, minHeight: 320)
        .onAppear { board.reload(); voice.refresh() }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.audio], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls):
                board.add(urls)
            case .failure(let error):
                board.message = error.localizedDescription
            }
        }
    }

    private var footer: String {
        if voice.state == .running, let output = voice.outputs.first(where: { $0.uid == voice.destinationUID }) {
            return "Enviando para \(output.name)"
        }
        if voice.monitorEnabled {
            return "Prévia na saída de monitor"
        }
        return "Prévia na saída padrão do Mac"
    }

    private var importButton: some View {
        Button("Importar sons…", systemImage: "plus") { importing = true }
    }

    private func soundButton(_ url: URL) -> some View {
        let active = voice.activeSounds.contains(url)
        return VStack(spacing: 6) {
            Button { board.play(url) } label: {
                VStack(spacing: 6) {
                    Image(systemName: active ? "waveform" : "play.fill")
                        .font(.title2).foregroundStyle(.white)
                        .frame(width: 58, height: 58)
                        .background(Circle().fill(padColor(url)))
                    Text(url.deletingPathExtension().lastPathComponent)
                        .lineLimit(2, reservesSpace: true).multilineTextAlignment(.center)
                    if let chord = board.hotkeys[url.lastPathComponent] {
                        Text(chordTitle(chord)).font(.caption2).foregroundStyle(.secondary)
                    }
                }.frame(maxWidth: .infinity).contentShape(Rectangle())
            }.buttonStyle(.plain)
            .accessibilityLabel("Tocar \(url.deletingPathExtension().lastPathComponent)")
            .contextMenu {
                Button("Remover da biblioteca") { board.remove(url) }
                Button(board.hotkeys[url.lastPathComponent] == nil ? "Definir atalho" : "Trocar atalho") {
                    capturing = url
                    capture.start { chord in
                        if let chord {
                            board.setHotkey(url, chord)
                        }
                        capturing = nil
                    }
                }
                if board.hotkeys[url.lastPathComponent] != nil {
                    Button("Remover atalho") { board.setHotkey(url, nil) }
                }
                if active {
                    Button("Parar este som") { voice.stopSound(url) }
                }
            }
            Slider(value: Binding(get: { board.volume(for: url) }, set: { board.setVolume(url, $0) }), in: 0...1)
                .accessibilityLabel("Volume de \(url.deletingPathExtension().lastPathComponent)")
            if capturing == url && capture.listening {
                Text("Pressione o atalho. Esc cancela.").font(.caption2)
            }
        }
    }

    private func padColor(_ url: URL) -> Color {
        let palette: [Color] = [.indigo, .teal, .purple, .blue, .pink]
        let slot = abs(url.lastPathComponent.utf8.reduce(0) { ($0 &* 31 &+ Int($1)) % palette.count })
        return palette[slot]
    }
}
