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

    func contains(_ fileName: String) -> Bool {
        FileManager.default.fileExists(atPath: folder.appendingPathComponent(fileName).path)
    }

    func add(_ source: URL) throws {
        try write(source, to: folder.appendingPathComponent(source.lastPathComponent), replacing: false)
    }

    func replace(_ source: URL) throws {
        try write(source, to: folder.appendingPathComponent(source.lastPathComponent), replacing: true)
    }

    func addRenamed(_ source: URL) throws -> URL {
        let names = Set(try list().map(\.lastPathComponent))
        let name = uniqueFileName(source.lastPathComponent, existing: names)
        let destination = folder.appendingPathComponent(name)
        try write(source, to: destination, replacing: false)
        return destination
    }

    func rename(_ source: URL, toFileName name: String) throws -> URL {
        let destination = folder.appendingPathComponent(name)
        if destination.path != source.path && FileManager.default.fileExists(atPath: destination.path) {
            throw VoiceRouteError("Já existe um som com o nome \(name).")
        }
        try FileManager.default.moveItem(at: source, to: destination)
        return destination
    }

    private func write(_ source: URL, to destination: URL, replacing: Bool) throws {
        let file = try AVAudioFile(forReading: source)
        guard file.length > 0, (1...2).contains(file.processingFormat.channelCount) else {
            throw VoiceRouteError("Escolha um clipe mono ou estéreo com áudio.")
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if source.path == destination.path {
            return
        }
        let backup = destination.appendingPathExtension("replacing")
        let hadDestination = FileManager.default.fileExists(atPath: destination.path)
        if hadDestination {
            if !replacing {
                throw VoiceRouteError("Já existe um som com o nome \(destination.lastPathComponent).")
            }
            if FileManager.default.fileExists(atPath: backup.path) {
                try FileManager.default.removeItem(at: backup)
            }
            try FileManager.default.moveItem(at: destination, to: backup)
        }
        do {
            try FileManager.default.copyItem(at: source, to: destination)
        } catch {
            if hadDestination {
                if FileManager.default.fileExists(atPath: destination.path) {
                    try? FileManager.default.removeItem(at: destination)
                }
                try FileManager.default.moveItem(at: backup, to: destination)
            }
            throw error
        }
        if hadDestination {
            try? FileManager.default.removeItem(at: backup)
        }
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
    @Published var groups: [String: String] {
        didSet { store(groups, key: "soundGroups") }
    }
    @Published var pendingClash: URL?
    var playRequest: (URL, Float) -> Void = { _, _ in }
    var onBindingsChanged: () -> Void = {}
    private var clashQueue: [URL] = []
    private var engine: AVAudioEngine?
    private var observer: NSObjectProtocol?
    private var generation = UUID()
    private var playingOnce: URL?

    init() {
        volumes = [:]
        hotkeys = [:]
        groups = [:]
        if let data = defaults.data(forKey: "soundVolumes"),
           let decoded = try? JSONDecoder().decode([String: Float].self, from: data) {
            volumes = decoded
        }
        if let data = defaults.data(forKey: "soundHotkeys"),
           let decoded = try? JSONDecoder().decode([String: KeyChord].self, from: data) {
            hotkeys = decoded
        }
        if let data = defaults.data(forKey: "soundGroups"),
           let decoded = try? JSONDecoder().decode([String: String].self, from: data) {
            groups = decoded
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

    func importFiles(_ urls: [URL]) {
        var failures: [String] = []
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer {
                if scoped {
                    url.stopAccessingSecurityScopedResource()
                }
            }
            do {
                clashQueue.append(try stage(url))
            } catch {
                failures.append("\(url.lastPathComponent): \(error.localizedDescription)")
            }
        }
        message = failures.joined(separator: "\n")
        drainImports()
    }

    func resolveClash(replacing: Bool) {
        guard let url = pendingClash else {
            return
        }
        if !clashQueue.isEmpty {
            clashQueue.removeFirst()
        }
        do {
            if replacing {
                try library.replace(url)
            } else {
                _ = try library.addRenamed(url)
            }
            discardStaged(url)
            message = ""
        } catch {
            discardStaged(url)
            message = error.localizedDescription
        }
        pendingClash = nil
        drainImports()
    }

    func cancelClash() {
        var staged = clashQueue
        if let pendingClash {
            staged.append(pendingClash)
        }
        clashQueue.removeAll()
        pendingClash = nil
        for url in staged {
            discardStaged(url)
        }
        reload()
    }

    func rename(_ url: URL, to raw: String) {
        guard let name = renamedSoundFile(raw, pathExtension: url.pathExtension) else {
            message = "Use um nome de arquivo, sem barras."
            return
        }
        if name == url.lastPathComponent {
            return
        }
        let old = url.lastPathComponent
        do {
            let destination = try library.rename(url, toFileName: name)
            moveMeta(from: old, to: destination.lastPathComponent)
            message = ""
            reload()
        } catch {
            message = error.localizedDescription
        }
    }

    func setGroup(_ url: URL, _ group: String) {
        let cleaned = group.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.isEmpty {
            groups.removeValue(forKey: url.lastPathComponent)
        } else {
            groups[url.lastPathComponent] = String(cleaned.prefix(40))
        }
    }

    func groupNames() -> [String] {
        let names = Set(groups.values.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })
        return names.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    func remove(_ url: URL) {
        hotkeys.removeValue(forKey: url.lastPathComponent)
        volumes.removeValue(forKey: url.lastPathComponent)
        groups.removeValue(forKey: url.lastPathComponent)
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

    func setHotkey(_ url: URL, _ chord: KeyChord?, reserved: [ChordOwner] = []) {
        if let chord {
            let title = url.deletingPathExtension().lastPathComponent
            var owners = reserved
            owners.append(ChordOwner(name: title, chord: chord))
            for (name, existing) in hotkeys where name != url.lastPathComponent {
                owners.append(ChordOwner(name: (name as NSString).deletingPathExtension, chord: existing))
            }
            if let clash = firstChordClash(among: owners), clash.first == title || clash.second == title {
                message = "\(clash.first) e \(clash.second) usam o mesmo atalho."
                return
            }
            hotkeys[url.lastPathComponent] = chord
            message = ""
        } else {
            hotkeys.removeValue(forKey: url.lastPathComponent)
        }
    }

    private func stage(_ source: URL) throws -> URL {
        let file = try AVAudioFile(forReading: source)
        guard file.length > 0, (1...2).contains(file.processingFormat.channelCount) else {
            throw VoiceRouteError("Escolha um clipe mono ou estéreo com áudio.")
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = directory.appendingPathComponent(source.lastPathComponent)
        try FileManager.default.copyItem(at: source, to: destination)
        return destination
    }

    private func discardStaged(_ url: URL) {
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }

    private func drainImports() {
        while !clashQueue.isEmpty {
            let url = clashQueue[0]
            if library.contains(url.lastPathComponent) {
                pendingClash = url
                return
            }
            clashQueue.removeFirst()
            do {
                try library.add(url)
                message = ""
            } catch {
                message = "\(url.lastPathComponent): \(error.localizedDescription)"
            }
            discardStaged(url)
        }
        pendingClash = nil
        reload()
    }

    private func moveMeta(from old: String, to new: String) {
        if let volume = volumes.removeValue(forKey: old) {
            volumes[new] = volume
        }
        if let hotkey = hotkeys.removeValue(forKey: old) {
            hotkeys[new] = hotkey
        }
        if let group = groups.removeValue(forKey: old) {
            groups[new] = group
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
    var action: () -> Void
    var body: some View {
        Button("Painel de sons", systemImage: "square.grid.2x2") {
            action()
        }
    }
}

struct SoundboardPanel: View {
    @ObservedObject var board: Soundboard
    @ObservedObject var voice: Voice
    @StateObject private var capture = ChordCapture()
    @State private var importing = false
    @State private var capturing: URL?
    @State private var query = ""
    @State private var renaming: URL?
    @State private var renameDraft = ""
    @State private var grouping: URL?
    @State private var groupDraft = ""
    @State private var showingClash = false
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
            if !board.sounds.isEmpty {
                TextField("Buscar sons ou grupos", text: $query).padding(.horizontal)
            }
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
            } else if sections.isEmpty {
                Text("Nenhum som com esse nome.").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        ForEach(sections, id: \.name) { section in
                            if !section.name.isEmpty || sections.count > 1 {
                                Text(section.name.isEmpty ? "Sem grupo" : section.name).font(.headline).padding(.horizontal)
                            }
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 140))], spacing: 18) {
                                ForEach(section.sounds, id: \.self) { url in
                                    soundButton(url)
                                }
                            }.padding(.horizontal)
                        }
                    }.padding(.vertical)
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
                board.importFiles(urls)
            case .failure(let error):
                board.message = error.localizedDescription
            }
        }
        .onChange(of: board.pendingClash) { _, url in
            showingClash = url != nil
        }
        .confirmationDialog("Já existe um som com esse nome", isPresented: $showingClash, titleVisibility: .visible) {
            Button("Substituir") { board.resolveClash(replacing: true) }
            Button("Manter os dois") { board.resolveClash(replacing: false) }
            Button("Cancelar", role: .cancel) { board.cancelClash() }
        } message: {
            Text(board.pendingClash?.lastPathComponent ?? "")
        }
        .alert("Renomear som", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Nome", text: $renameDraft)
            Button("Renomear") {
                if let renaming {
                    board.rename(renaming, to: renameDraft)
                }
            }
            Button("Cancelar", role: .cancel) {}
        }
        .alert("Novo grupo", isPresented: Binding(get: { grouping != nil }, set: { if !$0 { grouping = nil } })) {
            TextField("Grupo", text: $groupDraft)
            Button("Definir") {
                if let grouping {
                    board.setGroup(grouping, groupDraft)
                }
            }
            Button("Cancelar", role: .cancel) {}
        }
    }

    private var sections: [(name: String, sounds: [URL])] {
        let byName = Dictionary(uniqueKeysWithValues: board.sounds.map { ($0.lastPathComponent, $0) })
        return groupedFileNames(board.sounds.map(\.lastPathComponent), groups: board.groups, query: query).map { section in
            (section.name, section.files.compactMap { byName[$0] })
        }
    }

    private func reservedChords() -> [ChordOwner] {
        var owners: [ChordOwner] = []
        if !voice.pushToTalk && voice.muteChord.keyCode != nil {
            owners.append(ChordOwner(name: "Mudo", chord: voice.muteChord))
        }
        if voice.pushToTalk && voice.talkChord.keyCode != nil {
            owners.append(ChordOwner(name: "Push-to-talk", chord: voice.talkChord))
        }
        if voice.mixerChord.keyCode != nil {
            owners.append(ChordOwner(name: "Mixer", chord: voice.mixerChord))
        }
        return owners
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
                Button("Renomear…") {
                    renameDraft = url.deletingPathExtension().lastPathComponent
                    renaming = url
                }
                Menu("Grupo") {
                    Button("Sem grupo") { board.setGroup(url, "") }
                    ForEach(board.groupNames(), id: \.self) { name in
                        Button(name) { board.setGroup(url, name) }
                    }
                    Button("Novo grupo…") {
                        groupDraft = board.groups[url.lastPathComponent] ?? ""
                        grouping = url
                    }
                }
                Button(board.hotkeys[url.lastPathComponent] == nil ? "Definir atalho" : "Trocar atalho") {
                    capturing = url
                    capture.start { chord in
                        if let chord {
                            board.setHotkey(url, chord, reserved: reservedChords())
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
