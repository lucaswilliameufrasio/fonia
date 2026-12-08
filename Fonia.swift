import AppKit
import Combine
import ServiceManagement
import SwiftUI

@main
enum Fonia {
    @MainActor
    static func main() {
        let application = NSApplication.shared
        let delegate = FoniaDelegate()
        application.delegate = delegate
        application.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) {
            application.run()
        }
    }
}

private final class MenuPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
private final class FoniaDelegate: NSObject, NSApplicationDelegate {
    private let mixer = Mixer()
    private let voice = Voice()
    private let board = Soundboard()
    private var statusItem: NSStatusItem?
    private var menuPanel: MenuPanel?
    private var menuHosting: NSHostingView<FoniaMenuView>?
    private var menuAnchorTop: CGFloat = 0
    private var menuAnchorButtonFrame: NSRect = .zero
    private var dismissGlobalMonitor: Any?
    private var dismissLocalMonitor: Any?
    private var voiceWindow: NSWindow?
    private var soundsWindow: NSWindow?
    private var settingsWindow: NSWindow?
    private var cancellables = Set<AnyCancellable>()

    func applicationDidFinishLaunching(_ notification: Notification) {
        board.playRequest = { [weak voice] url, volume in
            voice?.playSound(url, volume: volume)
        }
        voice.onSpeech = { [weak mixer] level in
            mixer?.noteSpeech(level)
        }
        voice.onEngine = { [weak mixer] open in
            mixer?.setVoiceOpen(open)
        }
        voice.onBindingsChanged = { [weak self] in
            self?.syncHotkeys()
        }
        board.onBindingsChanged = { [weak self] in
            self?.syncHotkeys()
        }
        board.reload()
        FoniaObserve { [weak mixer, weak voice] in
            Task { @MainActor in
                mixer?.refresh()
                voice?.refresh()
            }
        }
        syncHotkeys()
        installMainMenu()
        installStatusItem()
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        HotkeyCenter.shared.ensureFlagsMonitor()
    }

    func applicationWillTerminate(_ notification: Notification) {
        removeDismissMonitors()
        FoniaIgnore()
    }

    private func installMainMenu() {
        let mainMenu = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu(title: "Fonia")
        let settingsItem = NSMenuItem(title: "Ajustes…", action: #selector(openSettingsWindow), keyEquivalent: ",")
        settingsItem.target = self
        appMenu.addItem(settingsItem)
        appMenu.addItem(.separator())
        let quitItem = NSMenuItem(title: "Encerrar Fonia", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appMenu.addItem(quitItem)
        appItem.submenu = appMenu
        mainMenu.addItem(appItem)

        let windowItem = NSMenuItem()
        let windowMenu = NSMenu(title: "Janela")
        windowMenu.addItem(NSMenuItem(title: "Fechar", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"))
        windowItem.submenu = windowMenu
        mainMenu.addItem(windowItem)
        NSApp.mainMenu = mainMenu
    }

    private func installStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            button.target = self
            button.action = #selector(toggleMenuPanel(_:))
            button.toolTip = "Fonia"
        }
        statusItem = item
        updateStatusSymbol()

        voice.$state
            .sink { [weak self] _ in
                Task { @MainActor in
                    self?.updateStatusSymbol()
                    self?.resizeMenuPanelIfVisible()
                }
            }
            .store(in: &cancellables)

        voice.$transmitting
            .sink { [weak self] _ in
                Task { @MainActor in
                    self?.updateStatusSymbol()
                }
            }
            .store(in: &cancellables)

        mixer.objectWillChange
            .sink { [weak self] _ in
                Task { @MainActor in
                    self?.resizeMenuPanelIfVisible()
                }
            }
            .store(in: &cancellables)
    }

    private func updateStatusSymbol() {
        guard let button = statusItem?.button else {
            return
        }
        let image = NSImage(systemSymbolName: voice.menuSymbol, accessibilityDescription: "Fonia")
        image?.isTemplate = true
        button.image = image
    }

    private func ensureMenuPanel() -> MenuPanel {
        if let existing = menuPanel {
            return existing
        }
        let rootView = FoniaMenuView(
            mixer: mixer,
            voice: voice,
            onOpenVoice: { [weak self] in self?.openVoiceWindow() },
            onOpenSounds: { [weak self] in self?.openSoundsWindow() },
            onOpenSettings: { [weak self] in self?.openSettingsWindow() },
            onQuit: { NSApplication.shared.terminate(nil) }
        )
        let hosting = NSHostingView(rootView: rootView)
        hosting.translatesAutoresizingMaskIntoConstraints = false

        let effect = NSVisualEffectView()
        effect.material = .popover
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = 14
        effect.layer?.cornerCurve = .continuous
        effect.layer?.masksToBounds = true
        effect.addSubview(hosting)

        NSLayoutConstraint.activate([
            hosting.leadingAnchor.constraint(equalTo: effect.leadingAnchor),
            hosting.trailingAnchor.constraint(equalTo: effect.trailingAnchor),
            hosting.topAnchor.constraint(equalTo: effect.topAnchor),
            hosting.bottomAnchor.constraint(equalTo: effect.bottomAnchor),
        ])

        let panel = MenuPanel(
            contentRect: NSRect(x: 0, y: 0, width: 360, height: 240),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .popUpMenu
        panel.collectionBehavior = [.transient, .moveToActiveSpace, .ignoresCycle]
        panel.isReleasedWhenClosed = false
        panel.contentView = effect

        menuHosting = hosting
        menuPanel = panel
        return panel
    }

    @objc private func toggleMenuPanel(_ sender: AnyObject?) {
        if let panel = menuPanel, panel.isVisible {
            closeMenuPanel()
            return
        }
        openMenuPanel()
    }

    private func openMenuPanel() {
        guard let button = statusItem?.button, let buttonWindow = button.window else {
            return
        }
        mixer.refresh()
        voice.refresh()
        let panel = ensureMenuPanel()
        let buttonInWindow = button.convert(button.bounds, to: nil)
        let buttonScreen = buttonWindow.convertToScreen(buttonInWindow)
        menuAnchorButtonFrame = buttonScreen
        menuAnchorTop = buttonScreen.minY - 6
        positionMenuPanel(panel)
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        installDismissMonitors()
    }

    private func closeMenuPanel() {
        removeDismissMonitors()
        menuPanel?.orderOut(nil)
    }

    private func resizeMenuPanelIfVisible() {
        guard let panel = menuPanel, panel.isVisible else {
            return
        }
        positionMenuPanel(panel)
    }

    private func syncHotkeys() {
        let rejected = registerHotkeys(voice: voice, board: board) { [weak self] in
            self?.toggleMenuPanel(nil)
        }
        var names: [UInt32: String] = [1: "Mudo", 2: "Push-to-talk", 3: "Mixer"]
        var index: UInt32 = 10
        for binding in board.clipBindings {
            names[index] = binding.url.deletingPathExtension().lastPathComponent
            index += 1
        }
        if rejected.isEmpty {
            voice.shortcutWarning = ""
        } else {
            var own: [String] = []
            var system: [String] = []
            for failure in rejected {
                let label = names[failure.id] ?? "Atalho \(failure.id)"
                if failure.status == hotkeyClashInApp {
                    own.append(label)
                } else {
                    system.append(label)
                }
            }
            var parts: [String] = []
            if !own.isEmpty {
                parts.append("\(own.joined(separator: ", ")) repete um atalho deste app.")
            }
            if !system.isEmpty {
                parts.append("O macOS recusou \(system.joined(separator: ", ")). O atalho pode estar em uso por outro aplicativo.")
            }
            voice.shortcutWarning = parts.joined(separator: " ")
        }
    }

    private func positionMenuPanel(_ panel: MenuPanel) {
        guard let hosting = menuHosting else {
            return
        }
        hosting.layoutSubtreeIfNeeded()
        let screen = statusItem?.button?.window?.screen ?? screenFor(rect: menuAnchorButtonFrame) ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let frame = menuPanelFrame(button: menuAnchorButtonFrame, content: hosting.fittingSize, visible: visible)
        if panel.frame != frame {
            panel.setFrame(frame, display: true)
        }
    }

    private func screenFor(rect: NSRect) -> NSScreen? {
        let center = NSPoint(x: rect.midX, y: rect.midY)
        for screen in NSScreen.screens {
            if screen.frame.contains(center) {
                return screen
            }
        }
        for screen in NSScreen.screens {
            if screen.frame.intersects(rect) {
                return screen
            }
        }
        return nil
    }

    private func installDismissMonitors() {
        removeDismissMonitors()
        dismissGlobalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor in
                self?.closeMenuPanel()
            }
        }
        dismissLocalMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self, let panel = self.menuPanel, panel.isVisible else {
                return event
            }
            if event.type == .keyDown {
                if event.keyCode == 53 {
                    self.closeMenuPanel()
                    return nil
                }
                return event
            }
            if let window = event.window {
                if window === panel {
                    return event
                }
                if window === self.statusItem?.button?.window {
                    return event
                }
                if window.level.rawValue >= NSWindow.Level.popUpMenu.rawValue {
                    return event
                }
            }
            self.closeMenuPanel()
            return event
        }
    }

    private func removeDismissMonitors() {
        if let monitor = dismissGlobalMonitor {
            NSEvent.removeMonitor(monitor)
            dismissGlobalMonitor = nil
        }
        if let monitor = dismissLocalMonitor {
            NSEvent.removeMonitor(monitor)
            dismissLocalMonitor = nil
        }
    }

    private func openVoiceWindow() {
        closeMenuPanel()
        if let existing = voiceWindow {
            NSApp.activate(ignoringOtherApps: true)
            existing.makeKeyAndOrderFront(nil)
            return
        }
        let root = ScrollView {
            VoicePanel(voice: voice)
                .padding(20)
                .frame(maxWidth: 420)
        }
        .frame(minWidth: 380, minHeight: 420)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 640),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Modificador de voz"
        window.isReleasedWhenClosed = false
        window.contentViewController = NSHostingController(rootView: root)
        window.center()
        voiceWindow = window
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    private func openSoundsWindow() {
        closeMenuPanel()
        if let existing = soundsWindow {
            NSApp.activate(ignoringOtherApps: true)
            existing.makeKeyAndOrderFront(nil)
            return
        }
        let root = SoundboardPanel(board: board, voice: voice)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 560, height: 420),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Painel de sons"
        window.isReleasedWhenClosed = false
        window.contentViewController = NSHostingController(rootView: root)
        window.center()
        soundsWindow = window
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    @objc private func openSettingsWindow() {
        closeMenuPanel()
        if let existing = settingsWindow {
            NSApp.activate(ignoringOtherApps: true)
            existing.makeKeyAndOrderFront(nil)
            return
        }
        let hosting = NSHostingController(rootView: FoniaSettings(voice: voice, mixer: mixer))
        hosting.sizingOptions = .preferredContentSize
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 500, height: 640),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "Ajustes do Fonia"
        window.isReleasedWhenClosed = false
        window.contentViewController = hosting
        window.center()
        settingsWindow = window
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }
}

private struct FoniaMenuView: View {
    @ObservedObject var mixer: Mixer
    @ObservedObject var voice: Voice
    var onOpenVoice: () -> Void
    var onOpenSounds: () -> Void
    var onOpenSettings: () -> Void
    var onQuit: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Saída do Mac").font(.headline)
            if mixer.master >= 0 {
                Fader(name: mixer.outputName, level: Binding(get: { mixer.master }, set: mixer.setMaster))
            } else {
                VStack(alignment: .leading, spacing: 3) {
                    Text(mixer.outputName)
                    Text("\(mixer.outputName) não declara um volume geral ao macOS. O controle fica no próprio aparelho. Ajuste cada aplicativo abaixo.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Divider()
            Text("Aplicativos").font(.headline)
            if mixer.ducking {
                Text("Apps abaixados enquanto você fala.").font(.caption).foregroundStyle(.secondary)
            }
            if mixer.sources.isEmpty && mixer.idleRecents.isEmpty {
                Text("Nenhum aplicativo tocando agora.").foregroundStyle(.secondary)
            } else if mixer.sources.count + mixer.idleRecents.count <= 5 {
                sourceRows
            } else {
                ScrollView { sourceRows }.frame(height: 320)
            }
            if !mixer.message.isEmpty {
                Text(mixer.message).font(.callout)
                Button("Dispensar") { mixer.message = "" }
            }
            Divider()
            VoiceButton(voice: voice, action: onOpenVoice)
            HStack {
                SoundboardButton(action: onOpenSounds)
                Spacer()
                Button { onOpenSettings() } label: { Image(systemName: "gearshape") }
                    .accessibilityLabel("Ajustes do Fonia").help("Ajustes do Fonia")
                    .keyboardShortcut(",", modifiers: .command)
                Button { onQuit() } label: { Image(systemName: "power") }
                    .accessibilityLabel("Encerrar Fonia").help("Encerrar Fonia")
            }
        }
        .padding(16)
        .frame(width: 360)
        .fixedSize(horizontal: false, vertical: true)
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor).opacity(0.5), lineWidth: 0.5)
                .allowsHitTesting(false)
        )
    }

    private var sourceRows: some View {
        VStack(spacing: 10) {
            ForEach(mixer.sources) { source in
                fader(for: source, idle: false)
            }
            if !mixer.idleRecents.isEmpty {
                Text("Recentes").font(.caption).foregroundStyle(.secondary)
                ForEach(mixer.idleRecents) { recent in
                    fader(for: mixer.source(for: recent), idle: true)
                }
            }
        }
    }

    private func fader(for source: Source, idle: Bool) -> some View {
        let muted = mixer.levels[source.id] == 0
        let solo = mixer.soloID == source.id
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
                Button(solo ? "Solo" : "Solo") { mixer.toggleSolo(source.id) }
                    .font(.caption.weight(solo ? .bold : .regular))
                    .foregroundStyle(solo ? Color.accentColor : Color.secondary)
                    .accessibilityLabel(solo ? "Tirar solo de \(source.name)" : "Solo de \(source.name)")
            }
            if idle {
                Text("Sem áudio agora. O volume fica guardado para a próxima reprodução.").font(.caption2).foregroundStyle(.secondary)
            }
            if mixer.callAppID == source.id {
                Text("App da chamada. Não abaixa enquanto você fala.").font(.caption2).foregroundStyle(.secondary)
            } else if mixer.duckExclusions.contains(source.id) {
                Text("Não abaixa enquanto você fala.").font(.caption2).foregroundStyle(.secondary)
            }
            Menu(mixer.routeTitle(for: source)) {
                Button("Saída do Mac") { mixer.setRoute(source, nil) }
                ForEach(mixer.endpoints) { endpoint in
                    Button(endpoint.kind == .physical ? endpoint.name : "\(endpoint.name) · virtual") {
                        mixer.setRoute(source, endpoint.uid)
                    }
                }
                Divider()
                Button(mixer.callAppID == source.id ? "Deixar de ser o app da chamada" : "Este é o app da chamada") {
                    mixer.toggleCallApp(source.id)
                }
                Button(mixer.duckExclusions.contains(source.id) ? "Voltar a abaixar este app" : "Não abaixar este app") {
                    mixer.toggleExclusion(source.id)
                }
            }.controlSize(.small)
            .accessibilityLabel("Saída de \(source.name)")
        }
    }
}

@MainActor
private func registerHotkeys(voice: Voice, board: Soundboard, openMixer: @escaping () -> Void) -> [RejectedHotkey] {
    var actions: [(id: UInt32, chord: KeyChord, press: () -> Void, release: (() -> Void)?)] = []
    var claimed: [KeyChord] = []
    var rejected: [RejectedHotkey] = []
    func claim(_ id: UInt32, _ chord: KeyChord, press: @escaping () -> Void, release: (() -> Void)?) {
        if chord.keyCode == nil {
            return
        }
        for existing in claimed where chordsConflict(existing, chord) {
            rejected.append(RejectedHotkey(id: id, status: hotkeyClashInApp))
            return
        }
        claimed.append(chord)
        actions.append((id, chord, press, release))
    }
    if !voice.pushToTalk {
        claim(1, voice.muteChord, press: { [weak voice] in voice?.toggleTransmission() }, release: nil)
    }
    if voice.pushToTalk {
        claim(2, voice.talkChord, press: { [weak voice] in voice?.setPushToTalk(true) }, release: { [weak voice] in voice?.setPushToTalk(false) })
    }
    if voice.mixerChord.keyCode != nil {
        claim(3, voice.mixerChord, press: openMixer, release: nil)
    }
    var index: UInt32 = 10
    for binding in board.clipBindings {
        let url = binding.url
        claim(index, binding.chord, press: { [weak board] in board?.play(url) }, release: nil)
        index += 1
    }
    let talk = voice.pushToTalk && voice.talkChord.keyCode == nil ? voice.talkChord : nil
    let system = HotkeyCenter.shared.replace(actions, talk: talk) { [weak voice] held in
        voice?.setPushToTalk(held)
    }
    return rejected + system
}

struct VoiceButton: View {
    @ObservedObject var voice: Voice
    var action: () -> Void

    var body: some View {
        Button {
            action()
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
    @State private var installingUpdate = false
    @State private var offer: RemoteRelease?
    @State private var profiles: [SessionProfile] = []
    @State private var profileName = ""
    @State private var trusted = accessibilityTrusted()
    private enum CaptureTarget { case mute, talk, mixer }
    @State private var target: CaptureTarget?

    var body: some View {
        ScrollView {
        Form {
            Section("Geral") {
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
                Toggle("Lembrar volume por aplicativo", isOn: $mixer.rememberLevels)
                Toggle("Abaixar outros apps enquanto você fala", isOn: $mixer.duckEnabled)
                if mixer.duckEnabled {
                    Slider(value: $mixer.duckAmount, in: 0.1...0.8).accessibilityLabel("Quanto os outros apps abaixam")
                    Text("O volume dos aplicativos cai para \(Int((mixer.duckAmount * 100).rounded()))% enquanto há voz no microfone. O app da chamada fica de fora.").font(.caption)
                    Picker("App da chamada", selection: $mixer.callAppID) {
                        Text("Nenhum").tag("")
                        ForEach(knownApps) { app in
                            Text(app.name).tag(app.id)
                        }
                    }
                    if knownApps.isEmpty {
                        Text("Abra um aplicativo com áudio para escolher quem não abaixa.").font(.caption)
                    } else {
                        ForEach(knownApps) { app in
                            Toggle("Não abaixar \(app.name)", isOn: Binding(
                                get: { mixer.duckExclusions.contains(app.id) },
                                set: { enabled in
                                    if enabled != mixer.duckExclusions.contains(app.id) {
                                        mixer.toggleExclusion(app.id)
                                    }
                                }
                            ))
                        }
                    }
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
                Button(capture.listening && target == .mixer ? "Pressione o atalho…" : "Abrir o mixer: \(chordTitle(voice.mixerChord))") {
                    target = .mixer
                    capture.start { chord in
                        if let chord {
                            voice.mixerChord = chord
                        }
                        target = nil
                    }
                }
                Button("Sem atalho para o mixer") {
                    voice.mixerChord = KeyChord(keyCode: nil, modifiers: 0, label: "")
                }
                if modifierOnlyTalkNeedsTrust(pushToTalk: voice.pushToTalk, chord: voice.talkChord) && !trusted {
                    Text("Segurar só Control e Option precisa de Acesso de Acessibilidade. Sem isso, o push-to-talk só funciona com o Fonia em foco.")
                        .font(.caption).fixedSize(horizontal: false, vertical: true)
                    Button("Permitir Acesso de Acessibilidade") { promptForAccessibility() }
                }
                if !voice.shortcutWarning.isEmpty {
                    Text(voice.shortcutWarning).font(.caption).fixedSize(horizontal: false, vertical: true)
                }
            }
            Section("Perfis") {
                TextField("Nome do perfil", text: $profileName)
                Button("Salvar ajustes atuais") { saveProfile() }
                if profiles.isEmpty {
                    Text("Um perfil guarda rotas, volumes, voz, tom e quem não abaixa.").font(.caption)
                }
                ForEach(profiles) { profile in
                    HStack {
                        Text(profile.name)
                        Spacer()
                        Button("Aplicar") { apply(profile) }
                        Button("Apagar") { delete(profile) }
                    }
                }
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
                            offer = release
                            if let release {
                                if preferredArchive(in: release.assets, architecture: currentArchitecture()) != nil {
                                    updateMessage = "Há uma versão mais nova: \(release.tag)."
                                } else {
                                    updateMessage = "Há uma versão mais nova: \(release.tag). O arquivo publicado não serve para este Mac."
                                    NSWorkspace.shared.open(release.page)
                                }
                            } else {
                                updateMessage = "Esta é a versão mais nova publicada."
                            }
                        case .failure(let error):
                            offer = nil
                            updateMessage = error.localizedDescription
                        }
                    }
                }.disabled(checkingUpdate)
                if offer != nil {
                    Button(installingUpdate ? "Instalando…" : "Baixar e instalar") {
                        guard let offer else {
                            return
                        }
                        installingUpdate = true
                        Task {
                            updateMessage = await UpdateInstaller.install(offer, current: signature)
                            installingUpdate = false
                        }
                    }.disabled(installingUpdate)
                    Button("Abrir a página da versão") {
                        if let offer {
                            NSWorkspace.shared.open(offer.page)
                        }
                    }
                }
                if !updateMessage.isEmpty {
                    Text(updateMessage).font(.caption).fixedSize(horizontal: false, vertical: true)
                }
            }
        }.formStyle(.grouped).frame(width: 480)
        }.frame(width: 500, height: 640)
        .onAppear {
            NSApp.activate(ignoringOtherApps: true)
            status = SMAppService.mainApp.status
            signature = currentBuildSignature()
            trusted = accessibilityTrusted()
            HotkeyCenter.shared.ensureFlagsMonitor()
            loadProfiles()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            status = SMAppService.mainApp.status
            trusted = accessibilityTrusted()
            HotkeyCenter.shared.ensureFlagsMonitor()
        }
    }

    private var knownApps: [RecentSource] {
        var items = mixer.recents
        for source in mixer.sources where !items.contains(where: { $0.id == source.id }) {
            items.append(RecentSource(id: source.id, name: source.name, iconPath: source.icon?.path))
        }
        return items
    }

    private func loadProfiles() {
        guard let data = UserDefaults.standard.data(forKey: "sessionProfiles"),
              let decoded = try? JSONDecoder().decode([SessionProfile].self, from: data) else {
            profiles = []
            return
        }
        profiles = decoded
    }

    private func storeProfiles() {
        if let data = try? JSONEncoder().encode(profiles) {
            UserDefaults.standard.set(data, forKey: "sessionProfiles")
        }
    }

    private func saveProfile() {
        guard let name = trimmedProfileName(profileName) else {
            errorMessage = "Dê um nome de até 40 caracteres ao perfil."
            return
        }
        errorMessage = ""
        profiles.append(SessionProfile(
            id: UUID(),
            name: name,
            routes: mixer.routes,
            levels: mixer.capturedLevels(),
            callAppID: mixer.callAppID,
            duckExclusions: mixer.duckExclusions,
            destinationUID: voice.destinationUID,
            monitorUID: voice.monitorUID,
            monitorEnabled: voice.monitorEnabled,
            preset: voice.preset.rawValue,
            pitchCents: voice.pitchOffset,
            gateThreshold: voice.gateThreshold))
        storeProfiles()
        profileName = ""
    }

    private func apply(_ profile: SessionProfile) {
        voice.beginRouteEdit()
        mixer.apply(routes: profile.routes, levels: profile.levels, callAppID: profile.callAppID, duckExclusions: profile.duckExclusions)
        if let preset = VoicePreset(rawValue: profile.preset) {
            voice.preset = preset
        }
        voice.pitchOffset = profile.pitchCents
        voice.gateThreshold = profile.gateThreshold
        voice.monitorEnabled = profile.monitorEnabled
        voice.monitorUID = profile.monitorUID
        voice.destinationUID = profile.destinationUID
        voice.endRouteEdit()
    }

    private func delete(_ profile: SessionProfile) {
        profiles.removeAll { $0.id == profile.id }
        storeProfiles()
    }
}
