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
        voice.onBindingsChanged = { [weak voice, weak board] in
            guard let voice, let board else {
                return
            }
            registerHotkeys(voice: voice, board: board)
        }
        board.onBindingsChanged = { [weak voice, weak board] in
            guard let voice, let board else {
                return
            }
            registerHotkeys(voice: voice, board: board)
        }
        board.reload()
        FoniaObserve { [weak mixer, weak voice] in
            Task { @MainActor in
                mixer?.refresh()
                voice?.refresh()
            }
        }
        registerHotkeys(voice: voice, board: board)
        installMainMenu()
        installStatusItem()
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

    private func positionMenuPanel(_ panel: MenuPanel) {
        guard let hosting = menuHosting else {
            return
        }
        hosting.layoutSubtreeIfNeeded()
        let fit = hosting.fittingSize
        let width = max(360, ceil(fit.width))
        let height = max(120, ceil(fit.height))

        let screen = screenFor(rect: menuAnchorButtonFrame) ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let margin: CGFloat = 8
        let preferredX = round(menuAnchorButtonFrame.midX - width / 2)
        let minX = visible.minX + margin
        let maxX = max(minX, visible.maxX - width - margin)
        let clampedX = min(max(preferredX, minX), maxX)
        let topY = min(menuAnchorTop, visible.maxY - margin)
        let originY = max(visible.minY + margin, topY - height)
        let finalHeight = min(height, max(120, topY - originY))

        let frame = NSRect(x: clampedX, y: originY, width: width, height: finalHeight)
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
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 520),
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
