import AppKit
import ServiceManagement
import SwiftUI

@main
struct Fonia: App {
    @StateObject private var mixer: Mixer
    @StateObject private var voice: Voice
    @StateObject private var board: Soundboard
    init() {
        let mixer = Mixer()
        let voice = Voice()
        let board = Soundboard()
        _mixer = StateObject(wrappedValue: mixer)
        _voice = StateObject(wrappedValue: voice)
        _board = StateObject(wrappedValue: board)
        board.playRequest = { [weak voice] url, volume in
            voice?.playSound(url, volume: volume)
        }
        voice.onSpeech = { [weak mixer] level in
            mixer?.noteSpeech(level)
        }
        voice.onEngine = { [weak mixer] open in
            mixer?.setVoiceOpen(open)
        }
        voice.onBindingsChanged = { [weak voice, weak board] in
            guard let voice, let board else { return }
            registerHotkeys(voice: voice, board: board)
        }
        board.onBindingsChanged = { [weak voice, weak board] in
            guard let voice, let board else { return }
            registerHotkeys(voice: voice, board: board)
        }
        board.reload()
        FoniaObserve {
            mixer.refresh()
            voice.refresh()
        }
        registerHotkeys(voice: voice, board: board)
    }

    var body: some Scene {
        MenuBarExtra {
            menu
        } label: {
            Image(systemName: voice.menuSymbol)
        }.menuBarExtraStyle(.window)
        Window("Modificador de voz", id: "voice") {
            ScrollView {
                VoicePanel(voice: voice)
                    .padding(20)
                    .frame(maxWidth: 420)
            }
            .frame(minWidth: 380, minHeight: 420)
        }.defaultSize(width: 420, height: 640)
        Window("Painel de sons", id: "sounds") {
            SoundboardPanel(board: board, voice: voice)
        }.defaultSize(width: 560, height: 420)
        Settings {
            FoniaSettings(voice: voice, mixer: mixer)
        }.windowResizability(.contentSize)
    }

    private var menu: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Saída do Mac").font(.headline)
            if mixer.master >= 0 {
                Fader(name: mixer.outputName, level: Binding(get: { mixer.master }, set: mixer.setMaster))
            } else {
                VStack(alignment: .leading, spacing: 3) {
                    Text(mixer.outputName)
                    Text("Sem ajuste geral pelo macOS. Use os controles por aplicativo.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Divider()
            Text("Aplicativos").font(.headline)
            if mixer.ducking {
                Text("Apps abaixados enquanto você fala.").font(.caption).foregroundStyle(.secondary)
            }
            if mixer.sources.isEmpty {
                Text("Nenhum aplicativo tocando agora.").foregroundStyle(.secondary)
            } else if mixer.sources.count <= 5 {
                sourceRows
            } else {
                ScrollView { sourceRows }.frame(height: 320)
            }
            if !mixer.message.isEmpty {
                Text(mixer.message).font(.callout)
                Button("Dispensar") { mixer.message = "" }
            }
            Divider()
            VoiceButton(voice: voice)
            HStack {
                SoundboardButton()
                Spacer()
                SettingsLink { Image(systemName: "gearshape") }
                    .accessibilityLabel("Ajustes do Fonia").help("Ajustes do Fonia")
                    .keyboardShortcut(",", modifiers: .command)
                Button { NSApplication.shared.terminate(nil) } label: { Image(systemName: "power") }
                    .accessibilityLabel("Encerrar Fonia").help("Encerrar Fonia")
            }
        }
        .padding(16)
        .frame(width: 360)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var sourceRows: some View {
        VStack(spacing: 10) {
            ForEach(mixer.sources) { source in
                fader(for: source)
            }
        }
    }

    private func fader(for source: Source) -> some View {
        let muted = mixer.levels[source.id] == 0
        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .center) {
                if let icon = source.icon {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: icon.path))
                        .resizable().frame(width: 16, height: 16)
                        .accessibilityHidden(true)
                }
                Button { mixer.toggleMute(source) } label: {
                    Image(systemName: muted ? "speaker.slash.fill" : "speaker.wave.2")
                }.accessibilityLabel("\(muted ? "Restaurar volume de" : "Silenciar") \(source.name)")
                Fader(name: source.name, level: Binding(
                    get: { mixer.levels[source.id] ?? 1 },
                    set: { mixer.setLevel(source, $0) })) { editing in
                    mixer.setEditing(source.id, editing)
                }
            }
            Menu(mixer.routeTitle(for: source)) {
                Button("Saída do Mac") { mixer.setRoute(source, nil) }
                ForEach(mixer.endpoints) { endpoint in
                    Button(endpoint.kind == .physical ? endpoint.name : "\(endpoint.name) · virtual") {
                        mixer.setRoute(source, endpoint.uid)
                    }
                }
            }.controlSize(.small)
            .accessibilityLabel("Saída de \(source.name)")
        }
    }
}

@MainActor
private func registerHotkeys(voice: Voice, board: Soundboard) {
    var actions: [(id: UInt32, chord: KeyChord, press: () -> Void, release: (() -> Void)?)] = []
    if !voice.pushToTalk {
        actions.append((1, voice.muteChord, { [weak voice] in voice?.toggleTransmission() }, nil))
    }
    if voice.pushToTalk, voice.talkChord.keyCode != nil {
        actions.append((
            2,
            voice.talkChord,
            { [weak voice] in voice?.setPushToTalk(true) },
            { [weak voice] in voice?.setPushToTalk(false) }))
    }
    var index: UInt32 = 10
    for binding in board.clipBindings {
        let url = binding.url
        actions.append((index, binding.chord, { [weak board] in board?.play(url) }, nil))
        index += 1
    }
    let talk = voice.pushToTalk && voice.talkChord.keyCode == nil ? voice.talkChord : nil
    HotkeyCenter.shared.replace(actions, talk: talk) { [weak voice] held in
        voice?.setPushToTalk(held)
    }
}

struct VoiceButton: View {
    @Environment(\.openWindow) private var openWindow
    @ObservedObject var voice: Voice

    var body: some View {
        Button {
            NSApp.activate(ignoringOtherApps: true)
            openWindow(id: "voice")
        } label: {
            Label(voice.state == .running ? "Modificador de voz · microfone ativo" : "Modificador de voz", systemImage: "waveform")
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityHint("Abre uma janela que pode ser fechada pelo botão do macOS")
    }
}

struct Fader: View {
    let name: String
    @Binding var level: Float
    var onEditing: (Bool) -> Void = { _ in }
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(name).lineLimit(1)
                Spacer()
                Text("\(Int((level * 100).rounded()))%").monospacedDigit().foregroundStyle(.secondary)
            }
            Slider(value: $level, in: 0...1, onEditingChanged: onEditing).accessibilityLabel(name)
        }
    }
}

private struct FoniaSettings: View {
    @ObservedObject var voice: Voice
    @ObservedObject var mixer: Mixer
    @StateObject private var capture = ChordCapture()
    @State private var status = SMAppService.mainApp.status
    @State private var errorMessage = ""
    @State private var signature = currentBuildSignature()
    @State private var updateMessage = ""
    @State private var checkingUpdate = false
    private enum CaptureTarget { case mute, talk }
    @State private var target: CaptureTarget?

    var body: some View {
        Form {
            Section("Geral") {
                Toggle("Lembrar volume por aplicativo", isOn: $mixer.rememberLevels)
                Toggle("Abaixar outros apps enquanto você fala", isOn: $mixer.duckEnabled)
                if mixer.duckEnabled {
                    Slider(value: $mixer.duckAmount, in: 0.1...0.8).accessibilityLabel("Quanto os outros apps abaixam")
                    Text("O volume dos aplicativos cai para \(Int((mixer.duckAmount * 100).rounded()))% enquanto há voz no microfone.").font(.caption)
                }
                Toggle("Iniciar com o Mac", isOn: Binding(
                    get: { status == .enabled || status == .requiresApproval },
                    set: { enabled in
                        do {
                            if enabled {
                                try SMAppService.mainApp.register()
                            } else {
                                try SMAppService.mainApp.unregister()
                            }
                            errorMessage = ""
                        } catch {
                            errorMessage = "Não foi possível alterar o início automático. Mova o Fonia para Aplicativos e confira os Itens de Início do macOS. \(error.localizedDescription)"
                        }
                        status = SMAppService.mainApp.status
                    }))
                Text("Abre o mixer na barra de menus quando você inicia a sessão. O microfone continua desligado.").font(.caption)
                if !errorMessage.isEmpty {
                    Text(errorMessage)
                }
                if status == .requiresApproval || !errorMessage.isEmpty {
                    Button("Abrir Itens de Início do macOS") { SMAppService.openSystemSettingsLoginItems() }
                }
            }
            Section("Atalhos") {
                Toggle("Push-to-talk", isOn: $voice.pushToTalk)
                Text(voice.pushToTalk
                     ? "Segure \(chordTitle(voice.talkChord)) para falar. Soltar muta a voz e mantém o microfone aberto até você desativar."
                     : "\(chordTitle(voice.muteChord)) muta ou reativa a voz. Se o microfone estiver desligado, o atalho liga.")
                    .font(.caption).fixedSize(horizontal: false, vertical: true)
                if voice.pushToTalk {
                    Button(capture.listening && target == .talk ? "Pressione o atalho…" : "Atalho de falar: \(chordTitle(voice.talkChord))") {
                        target = .talk
                        capture.start { chord in
                            if let chord {
                                voice.talkChord = chord
                            }
                            target = nil
                        }
                    }
                    Button("Usar Control+Option") {
                        voice.talkChord = KeyChord(keyCode: nil, modifiers: KeyModifier([.control, .option]).rawValue, label: "segurar")
                    }
                } else {
                    Button(capture.listening && target == .mute ? "Pressione o atalho…" : "Atalho de mudo: \(chordTitle(voice.muteChord))") {
                        target = .mute
                        capture.start { chord in
                            if let chord {
                                voice.muteChord = chord
                            }
                            target = nil
                        }
                    }
                }
                Text("Esc cancela a gravação do atalho. O atalho de um som fica no botão direito do painel de sons.").font(.caption)
            }
            Section("Microfone para chamadas") { DriverPanel(voice: voice) }
            Section("Atualização") {
                Text("Versão \(installedReleaseTag())").font(.callout)
                Text(signature.detail).font(.caption).fixedSize(horizontal: false, vertical: true)
                Button(checkingUpdate ? "Consultando…" : "Procurar atualização") {
                    checkingUpdate = true
                    Task {
                        let result = await UpdateLookup.fetch(current: installedReleaseTag())
                        checkingUpdate = false
                        switch result {
                        case .success(let release):
                            if let release {
                                updateMessage = "Há uma versão mais nova: \(release.tag)."
                                NSWorkspace.shared.open(release.page)
                            } else {
                                updateMessage = "Esta é a versão mais nova publicada."
                            }
                        case .failure(let error):
                            updateMessage = error.localizedDescription
                        }
                    }
                }.disabled(checkingUpdate)
                if !updateMessage.isEmpty {
                    Text(updateMessage).font(.caption)
                }
            }
        }.formStyle(.grouped).frame(width: 480).fixedSize(horizontal: false, vertical: true)
        .onAppear {
            NSApp.activate(ignoringOtherApps: true)
            status = SMAppService.mainApp.status
            signature = currentBuildSignature()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            status = SMAppService.mainApp.status
        }
    }
}
