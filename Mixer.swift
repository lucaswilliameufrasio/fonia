import AppKit
import CoreAudio
import SwiftUI

struct Source: Identifiable, Equatable {
    let id: String
    let name: String
    let icon: URL?
    var objects: [NSNumber]
}

@MainActor
final class Mixer: ObservableObject {
    private struct SavedLevel: Codable {
        let level: Float
        let beforeMute: Float?
    }

    private let defaults = UserDefaults.standard
    private var saved = [String: SavedLevel]()
    private var beforeMute = [String: Float]()
    private var editing = Set<String>()
    private var routed = [String: UInt32]()
    private var speech = SpeechDuck()
    private var voiceOpen = false

    @Published var rememberLevels: Bool {
        didSet {
            defaults.set(rememberLevels, forKey: "rememberLevels")
            if rememberLevels {
                for key in levels.keys {
                    remember(key)
                }
            } else {
                saved.removeAll()
                defaults.removeObject(forKey: "savedLevels")
            }
        }
    }
    @Published var duckEnabled: Bool {
        didSet {
            defaults.set(duckEnabled, forKey: "duckEnabled")
            if !duckEnabled {
                _ = speech.note(level: 0, at: 0, enabled: false)
                ducking = false
                reapply()
            }
        }
    }
    @Published var duckAmount: Float {
        didSet {
            defaults.set(duckAmount, forKey: "duckAmount")
            if ducking {
                reapply()
            }
        }
    }
    @Published var callAppID: String {
        didSet {
            defaults.set(callAppID, forKey: "callAppID")
            reapply()
        }
    }
    @Published var duckExclusions: [String] {
        didSet {
            if let data = try? JSONEncoder().encode(duckExclusions) {
                defaults.set(data, forKey: "duckExclusions")
            }
            reapply()
        }
    }
    @Published var soloID: String?
    @Published private(set) var recents: [RecentSource] = []
    @Published private(set) var ducking = false
    @Published private(set) var sources = [Source]()
    @Published private(set) var levels = [String: Float]()
    @Published private(set) var endpoints = [OutputEndpoint]()
    @Published private(set) var outputName = ""
    @Published private(set) var master: Float = -1
    @Published var message = ""
    @Published var routes: [String: String] {
        didSet { saveRoutes() }
    }

    private var output: UInt32 = 0
    private var channels = [String: FoniaChannel]()

    init() {
        FoniaRecover()
        Mixer.migrateLegacy(UserDefaults.standard)
        rememberLevels = UserDefaults.standard.bool(forKey: "rememberLevels")
        if defaults.object(forKey: "duckEnabled") == nil {
            duckEnabled = true
        } else {
            duckEnabled = defaults.bool(forKey: "duckEnabled")
        }
        duckAmount = defaults.object(forKey: "duckAmount") as? Float ?? 0.35
        callAppID = defaults.string(forKey: "callAppID") ?? ""
        if let data = defaults.data(forKey: "duckExclusions"),
           let decoded = try? JSONDecoder().decode([String].self, from: data) {
            duckExclusions = decoded
        } else {
            duckExclusions = []
        }
        if let data = defaults.data(forKey: "recentSources"),
           let decoded = try? JSONDecoder().decode([RecentSource].self, from: data) {
            recents = decoded
        }
        routes = [:]
        if let data = defaults.data(forKey: "routes"),
           let decoded = try? JSONDecoder().decode([String: String].self, from: data) {
            routes = decoded
        }
        if rememberLevels, let data = defaults.data(forKey: "savedLevels"),
           let decoded = try? JSONDecoder().decode([String: SavedLevel].self, from: data) {
            saved = decoded.filter { (0...1).contains($0.value.level) }
        }
        refresh()
    }

    func refresh() {
        let defaultDevice = FoniaOutput()
        let nextEndpoints = currentOutputs()
        if endpoints != nextEndpoints {
            endpoints = nextEndpoints
        }
        var groups = [String: Source]()
        for object in FoniaProcesses() {
            let pid = FoniaPID(object.uint32Value)
            if pid <= 0 || pid == ProcessInfo.processInfo.processIdentifier {
                continue
            }
            let identity = SourceIdentity.resolve(pid: pid, object: object.uint32Value)
            let key = identity.id
            if !FoniaActive(object.uint32Value) && channels[key] == nil {
                continue
            }
            var source = groups[key] ?? Source(id: key, name: identity.name, icon: identity.icon, objects: [])
            source.objects.append(object)
            groups[key] = source
        }
        for key in Array(channels.keys) {
            let source = groups[key]
            let desired = source.map { device(for: $0, fallback: defaultDevice) } ?? 0
            let previous = sources.first { $0.id == key }
            let objectsChanged = Set(previous?.objects ?? []) != Set(source?.objects ?? [])
            let deviceChanged = routed[key] != desired
            if source == nil || desired == 0 || objectsChanged || deviceChanged {
                channels.removeValue(forKey: key)?.stop()
                routed.removeValue(forKey: key)
                if let source, desired != 0 {
                    let gain = playbackGain(for: key)
                    if gain < 0.999 || editing.contains(key) {
                        connect(source, device: desired, value: gain >= 0.999 ? 1 : gain)
                    }
                } else {
                    levels.removeValue(forKey: key)
                    beforeMute.removeValue(forKey: key)
                }
            }
        }
        if rememberLevels && defaultDevice != 0 {
            for source in groups.values where channels[source.id] == nil {
                if let setting = saved[source.id], setting.level < 1 {
                    beforeMute[source.id] = setting.beforeMute
                    levels[source.id] = setting.level
                    push(source)
                }
            }
        }
        output = defaultDevice
        let nextOutputName = FoniaOutputName(defaultDevice)
        if outputName != nextOutputName {
            outputName = nextOutputName
        }
        let nextMaster = FoniaVolume(defaultDevice)
        if master != nextMaster {
            master = nextMaster
        }
        let nextSources = groups.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        if sources != nextSources {
            sources = nextSources
        }
        var nextRecents = recents
        for source in nextSources {
            nextRecents = rememberRecent(nextRecents, source: RecentSource(id: source.id, name: source.name, iconPath: source.icon?.path), limit: 8)
        }
        if nextRecents != recents {
            recents = nextRecents
            if let data = try? JSONEncoder().encode(recents) {
                defaults.set(data, forKey: "recentSources")
            }
        }
    }

    var idleRecents: [RecentSource] {
        let playing = Set(sources.map(\.id))
        return recents.filter { !playing.contains($0.id) }
    }

    func source(for recent: RecentSource) -> Source {
        if let playing = sources.first(where: { $0.id == recent.id }) {
            return playing
        }
        return Source(id: recent.id, name: recent.name, icon: recent.iconPath.map { URL(fileURLWithPath: $0) }, objects: [])
    }

    func capturedLevels() -> [String: Float] {
        var result = [String: Float]()
        for (key, value) in saved {
            result[key] = value.level
        }
        for (key, value) in levels {
            result[key] = value
        }
        return result
    }

    func apply(routes nextRoutes: [String: String], levels nextLevels: [String: Float], callAppID nextCall: String, duckExclusions nextExclusions: [String]) {
        soloID = nil
        routes = nextRoutes
        var stored = [String: SavedLevel]()
        var live = [String: Float]()
        for (key, value) in nextLevels {
            let clamped = min(max(value, 0), 1)
            stored[key] = SavedLevel(level: clamped, beforeMute: nil)
            live[key] = clamped
        }
        saved = stored
        levels = live
        if rememberLevels, let data = try? JSONEncoder().encode(saved) {
            defaults.set(data, forKey: "savedLevels")
        }
        callAppID = nextCall
        duckExclusions = nextExclusions
        reapply()
    }

    func setMaster(_ value: Float) {
        guard output == FoniaOutput(), FoniaSetVolume(output, value) else {
            message = output != FoniaOutput() || output == 0
                ? "A saída mudou ou foi desconectada. Selecione uma saída em Ajustes do Sistema → Som."
                : "Esta saída não aceitou o ajuste. Use o controle do dispositivo ou o volume por aplicativo."
            refresh()
            return
        }
        master = value
    }

    func setLevel(_ source: Source, _ value: Float) {
        let previous = userGain(source.id)
        let clamped = min(max(value, 0), 1)
        if clamped == 0 && previous > 0 {
            beforeMute[source.id] = previous
        }
        if clamped > 0 {
            beforeMute.removeValue(forKey: source.id)
        }
        if clamped >= 0.999 {
            levels.removeValue(forKey: source.id)
        } else {
            levels[source.id] = clamped
        }
        remember(source.id)
        if source.objects.isEmpty {
            return
        }
        push(source)
    }

    func setEditing(_ id: String, _ active: Bool) {
        if active {
            editing.insert(id)
            return
        }
        editing.remove(id)
        guard let source = sources.first(where: { $0.id == id }) else { return }
        push(source)
    }

    func toggleMute(_ source: Source) {
        let muted = userGain(source.id) == 0
        setLevel(source, muted ? (beforeMute[source.id] ?? 1) : 0)
    }

    func setRoute(_ source: Source, _ uid: String?) {
        if let uid, !uid.isEmpty {
            routes[source.id] = uid
        } else {
            routes.removeValue(forKey: source.id)
        }
        push(source)
    }

    func toggleSolo(_ id: String) {
        soloID = soloID == id ? nil : id
        reapply()
    }

    func toggleCallApp(_ id: String) {
        callAppID = callAppID == id ? "" : id
    }

    func toggleExclusion(_ id: String) {
        if let index = duckExclusions.firstIndex(of: id) {
            duckExclusions.remove(at: index)
        } else {
            duckExclusions.append(id)
        }
    }

    func protects(_ id: String) -> Bool {
        id == callAppID || duckExclusions.contains(id)
    }

    func routeTitle(for source: Source) -> String {
        guard let uid = routes[source.id], let match = endpoints.first(where: { $0.uid == uid }) else {
            return "Saída do Mac"
        }
        return match.name
    }

    func noteSpeech(_ level: Float) {
        let time = Date().timeIntervalSinceReferenceDate
        let changed = speech.note(level: level, at: time, enabled: duckEnabled && voiceOpen)
        if changed {
            ducking = speech.active
            reapply()
        }
    }

    func setVoiceOpen(_ open: Bool) {
        voiceOpen = open
        if !open {
            _ = speech.note(level: 0, at: 0, enabled: false)
            if ducking {
                ducking = false
                reapply()
            }
        }
    }

    private func userGain(_ id: String) -> Float {
        levels[id] ?? 1
    }

    private func playbackGain(for id: String) -> Float {
        renderedGain(
            user: userGain(id),
            ducking: ducking,
            amount: duckAmount,
            protected: protects(id),
            soloed: soloID == id,
            soloing: soloID != nil)
    }

    private func reapply() {
        for source in sources {
            push(source)
        }
    }

    private func push(_ source: Source) {
        if source.objects.isEmpty {
            return
        }
        let user = userGain(source.id)
        let gain = playbackGain(for: source.id)
        let connected = channels[source.id] != nil
        let dragging = editing.contains(source.id) && user >= 0.999
        let target = device(for: source, fallback: output == 0 ? FoniaOutput() : output)
        if target == 0 {
            return
        }
        switch tapHold(level: gain, editing: dragging, connected: connected) {
        case .release:
            channels.removeValue(forKey: source.id)?.stop()
            routed.removeValue(forKey: source.id)
        case .update(let value):
            if routed[source.id] != target {
                channels.removeValue(forKey: source.id)?.stop()
                connect(source, device: target, value: value)
            } else {
                channels[source.id]?.setLevel(value)
            }
        case .connect(let value):
            connect(source, device: target, value: value)
        }
    }

    private func device(for source: Source, fallback: UInt32) -> UInt32 {
        guard let uid = routes[source.id], let match = outputID(uid: uid, in: endpoints) else {
            return fallback
        }
        return match
    }

    private func remember(_ key: String) {
        guard rememberLevels, !key.hasPrefix("pid:") else { return }
        saved[key] = levels[key].map { SavedLevel(level: $0, beforeMute: beforeMute[key]) }
        if let data = try? JSONEncoder().encode(saved) {
            defaults.set(data, forKey: "savedLevels")
        }
    }

    private func saveRoutes() {
        if let data = try? JSONEncoder().encode(routes) {
            defaults.set(data, forKey: "routes")
        }
    }

    private static func migrateLegacy(_ defaults: UserDefaults) {
        if defaults.object(forKey: "rememberLevels") != nil {
            return
        }
        guard let legacy = UserDefaults().persistentDomain(forName: "local.fonia.mixer") else {
            return
        }
        if let remember = legacy["rememberLevels"] as? Bool {
            defaults.set(remember, forKey: "rememberLevels")
        }
        if let levels = legacy["savedLevels"] as? Data {
            defaults.set(levels, forKey: "savedLevels")
        }
    }

    private func connect(_ source: Source, device: UInt32, value: Float) {
        do {
            channels[source.id] = try FoniaChannel(source.objects, output: device, gain: value)
            routed[source.id] = device
        } catch {
            levels.removeValue(forKey: source.id)
            routed.removeValue(forKey: source.id)
            let failure = error as NSError
            if device == 0 || !FoniaOutputs().contains(NSNumber(value: device)) {
                message = "A saída mudou ou foi desconectada. Selecione uma saída em Ajustes do Sistema → Som e tente ajustar o volume novamente."
            } else if failure.domain == NSOSStatusErrorDomain &&
                        [Int(kAudioDevicePermissionsError), -54, 0x7065726d].contains(failure.code) {
                message = "O acesso ao áudio de \(source.name) foi negado. Autorize o Fonia em Privacidade e Segurança → Gravação de Tela e Áudio do Sistema."
            } else {
                message = "Não foi possível capturar \(source.name) (Core Audio: \(failure.code)). Inicie a reprodução no aplicativo e tente ajustar o volume novamente."
            }
        }
    }
}
