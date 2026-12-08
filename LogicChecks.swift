import CoreGraphics
import Foundation

@main
struct LogicChecks {
    static func main() throws {
        precondition(tapHold(level: 1, editing: true, connected: true) == .update(1))
        precondition(tapHold(level: 1, editing: false, connected: true) == .release)
        precondition(tapHold(level: 0.4, editing: true, connected: true) == .update(0.4))
        precondition(tapHold(level: 0.4, editing: false, connected: false) == .connect(0.4))
        precondition(renderedGain(user: 1, ducking: true, amount: 0.35) == 0.35)
        precondition(renderedGain(user: 0.5, ducking: false, amount: 0.35) == 0.5)
        precondition(renderedGain(user: 0.8, ducking: true, amount: 0.35, protected: true) == 0.8)
        precondition(renderedGain(user: 0.8, ducking: true, amount: 0.35, soloed: false, soloing: true) == 0)
        precondition(renderedGain(user: 0.8, ducking: true, amount: 0.35, soloed: true, soloing: true) == 0.8)
        precondition(interfaceKind(uid: "BlackHole2ch_UID", transport: .other) == .blackHole2ch)
        precondition(interfaceKind(uid: "BlackHole16ch_UID", transport: .virtual) == .blackHole16ch)
        precondition(interfaceKind(uid: "Renamed-by-user", transport: .virtual) == .virtual)
        precondition(interfaceKind(uid: "BuiltInSpeaker", transport: .other) == .physical)
        let outputs = [
            OutputEndpoint(id: 1, uid: "BuiltIn", name: "Alto-falantes", kind: .physical),
            OutputEndpoint(id: 2, uid: "BlackHole16ch_UID", name: "Loop", kind: .blackHole16ch),
            OutputEndpoint(id: 3, uid: "BlackHole2ch_UID", name: "Outro nome", kind: .blackHole2ch)
        ]
        precondition(preferredCallTarget(in: outputs)?.uid == "BlackHole2ch_UID")
        precondition(hasCallInterface(in: outputs))
        precondition(!hasCallInterface(in: [outputs[0]]))
        let local = try release("v0.1.0-alpha.5")
        let stable = try release("v0.1.0")
        let newerAlpha = try release("v0.1.0-alpha.6")
        precondition(local < stable && local < newerAlpha)
        precondition(parseRelease("v0.1") == nil)
        let payload = Data(#"[{"tag_name":"v0.1.0-alpha.4","html_url":"https://example.test/4"},{"tag_name":"v0.1.0-alpha.6","html_url":"https://example.test/6"}]"#.utf8)
        let offer = newestRelease(in: payload, newerThan: "v0.1.0-alpha.5")
        precondition(offer?.tag == "v0.1.0-alpha.6")
        precondition(newestRelease(in: payload, newerThan: "v0.1.0") == nil)
        precondition(currentReleaseTag(version: "0.1.0", prerelease: "alpha", build: "5") == "v0.1.0-alpha.5")
        precondition(currentReleaseTag(version: "0.1.0", prerelease: nil, build: "5") == "v0.1.0")
        var gate = NoiseGate()
        var silence: [Float] = [0, 0, 0, 0]
        silence.withUnsafeMutableBufferPointer { buffer in
            let level = gate.process(samples: buffer.baseAddress!, count: buffer.count)
            precondition(level == 0 && !gate.open && buffer.allSatisfy { $0 == 0 })
        }
        var tone = [Float](repeating: 0.25, count: 8)
        tone.withUnsafeMutableBufferPointer { buffer in
            _ = gate.process(samples: buffer.baseAddress!, count: buffer.count)
            precondition(gate.open && buffer.allSatisfy { $0 == 0.25 })
        }
        var duck = SpeechDuck()
        precondition(!duck.note(level: 0.05, at: 0, enabled: true))
        precondition(duck.note(level: 0.05, at: 0.08, enabled: true) && duck.active)
        precondition(!duck.note(level: 0, at: 0.2, enabled: true))
        precondition(duck.note(level: 0, at: 0.2 + 0.35, enabled: true) && !duck.active)
        precondition(stalePackageNames(["keep", "stale"], keeping: "keep") == ["stale"])
        let chord = KeyChord(keyCode: 46, modifiers: KeyModifier([.control, .option]).rawValue, label: "M")
        precondition(chordTitle(chord) == "⌃⌥M")
        precondition(modifierChord(held: chord.modifiers, wanted: chord.modifiers))
        precondition(!modifierChord(held: KeyModifier.control.rawValue, wanted: chord.modifiers))
        let data = try JSONEncoder().encode(chord)
        let decoded = try JSONDecoder().decode(KeyChord.self, from: data)
        precondition(decoded == chord)
        let mute = chord
        let same = KeyChord(keyCode: 46, modifiers: mute.modifiers, label: "M")
        let other = KeyChord(keyCode: 3, modifiers: mute.modifiers, label: "F")
        precondition(chordsConflict(mute, same))
        precondition(!chordsConflict(mute, other))
        precondition(!chordsConflict(mute, KeyChord(keyCode: nil, modifiers: mute.modifiers, label: "segurar")))
        let clash = firstChordClash(among: [
            ChordOwner(name: "Mudo", chord: mute),
            ChordOwner(name: "Risada", chord: same)
        ])
        precondition(clash == ChordClash(first: "Mudo", second: "Risada"))
        precondition(modifierOnlyTalkNeedsTrust(pushToTalk: true, chord: KeyChord(keyCode: nil, modifiers: mute.modifiers, label: "segurar")))
        precondition(!modifierOnlyTalkNeedsTrust(pushToTalk: true, chord: mute))
        precondition(!modifierOnlyTalkNeedsTrust(pushToTalk: false, chord: KeyChord(keyCode: nil, modifiers: mute.modifiers, label: "segurar")))
        precondition(hotkeyWasRejected(-9878))
        precondition(!hotkeyWasRejected(0))
        let secondary = CGRect(x: 1440, y: 80, width: 1440, height: 800)
        let button = CGRect(x: 2100, y: 856, width: 24, height: 24)
        let panel = menuPanelFrame(button: button, content: CGSize(width: 360, height: 500), visible: secondary)
        precondition(panel.minX >= secondary.minX && panel.maxX <= secondary.maxX)
        precondition(panel.minY >= secondary.minY && panel.maxY <= secondary.maxY + 0.5)
        precondition(panel.width == 360 && panel.height == 500)
        precondition(abs(panel.midX - button.midX) < 1)
        let cramped = menuPanelFrame(button: button, content: CGSize(width: 360, height: 900), visible: CGRect(x: 0, y: 0, width: 800, height: 200))
        precondition(cramped.height < 900 && cramped.maxY <= 200 && cramped.minY >= 0)
        let edge = menuPanelFrame(button: CGRect(x: 0, y: 400, width: 20, height: 20), content: CGSize(width: 360, height: 200), visible: CGRect(x: 0, y: 0, width: 500, height: 500))
        precondition(edge.minX >= 8)
        precondition(screenIndex(containing: CGPoint(x: 2000, y: 400), frames: [CGRect(x: 0, y: 0, width: 1440, height: 900), secondary]) == 1)
        precondition(screenIndex(containing: CGPoint(x: 10, y: 10), frames: [secondary]) == nil)
        var recent = rememberRecent([], source: RecentSource(id: "a", name: "A", iconPath: nil), limit: 2)
        recent = rememberRecent(recent, source: RecentSource(id: "b", name: "B", iconPath: nil), limit: 2)
        recent = rememberRecent(recent, source: RecentSource(id: "a", name: "A2", iconPath: nil), limit: 2)
        precondition(recent.map(\.id) == ["a", "b"] && recent[0].name == "A2")
        precondition(uniqueFileName("clip.caf", existing: ["clip.caf"]) == "clip 2.caf")
        precondition(uniqueFileName("clip 2.caf", existing: ["clip.caf", "clip 2.caf"]) == "clip 3.caf")
        precondition(renamedSoundFile("  nova  ", pathExtension: "caf") == "nova.caf")
        precondition(renamedSoundFile("../x", pathExtension: "caf") == nil)
        let grouped = groupedFileNames(["b.wav", "a.wav", "c.wav"], groups: ["b.wav": "Alertas", "a.wav": "Alertas"], query: "")
        precondition(grouped.map(\.name) == ["Alertas", ""])
        precondition(grouped[0].files == ["b.wav", "a.wav"])
        precondition(groupedFileNames(["a.wav"], groups: [:], query: "zzz").isEmpty)
        precondition(trimmedProfileName("  Chamada ") == "Chamada")
        precondition(trimmedProfileName("   ") == nil)
        let openGate = gateLimits(threshold: 0)
        precondition(openGate.open == 0 && openGate.close < 0)
        let tightGate = gateLimits(threshold: 0.05)
        precondition(tightGate.open == 0.05 && abs(tightGate.close - 0.02) < 0.0001)
        let assets = [
            ReleaseAsset(name: "Fonia-v0.1.0-alpha.10-macOS-arm64-adhoc.zip", download: URL(string: "https://github.com/example/adhoc.zip")!),
            ReleaseAsset(name: "Fonia-v0.1.0-alpha.10-macOS-arm64-adhoc.zip.sha256", download: URL(string: "https://github.com/example/adhoc.zip.sha256")!),
            ReleaseAsset(name: "Fonia-v0.1.0-alpha.10-macOS-universal.zip", download: URL(string: "https://github.com/example/universal.zip")!),
            ReleaseAsset(name: "Fonia-v0.1.0-alpha.10-macOS-universal.zip.sha256", download: URL(string: "https://github.com/example/universal.zip.sha256")!)
        ]
        precondition(preferredArchive(in: assets, architecture: "arm64")?.zip.name == "Fonia-v0.1.0-alpha.10-macOS-universal.zip")
        precondition(preferredArchive(in: [assets[0], assets[1]], architecture: "x86_64") == nil)
        precondition(checksumDigest(in: "abc123  Fonia.zip\n", matching: "Fonia.zip") == "abc123")
        precondition(trustedDownloadURL(URL(string: "https://release-assets.github.com/file")!))
        precondition(!trustedDownloadURL(URL(string: "http://github.com/file")!))
        precondition(!trustedDownloadURL(URL(string: "https://example.test/file")!))
        precondition(updateDecision(trustedURL: true, checksumOK: true, bundleIdentifier: "com.github.lucaswilliameufrasio.fonia", currentIsDeveloperID: true, incomingAdHoc: true) == .refuseAdHocOverDeveloperID)
        precondition(updateDecision(trustedURL: true, checksumOK: true, bundleIdentifier: "com.github.lucaswilliameufrasio.fonia", currentIsDeveloperID: false, incomingAdHoc: true) == .install)
        precondition(updateDecision(trustedURL: false, checksumOK: true, bundleIdentifier: "com.github.lucaswilliameufrasio.fonia", currentIsDeveloperID: false, incomingAdHoc: false) == .refuseUntrustedURL)
        let profile = SessionProfile(id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!, name: "Chamada", routes: ["app": "uid"], levels: ["app": 0.4], callAppID: "app", duckExclusions: ["music"], destinationUID: "bh", monitorUID: "", monitorEnabled: true, preset: "Grave", pitchCents: -100, gateThreshold: 0.03)
        let encoded = try JSONEncoder().encode(profile)
        let decodedProfile = try JSONDecoder().decode(SessionProfile.self, from: encoded)
        precondition(decodedProfile == profile)
        precondition(canonicalBundleIdentifier("com.google.Chrome.helper") == "com.google.Chrome")
        precondition(canonicalBundleIdentifier("com.vendor.App.helper.gpu") == "com.vendor.App")
        precondition(canonicalProcessName("Google Chrome Helper (Renderer)") == "Google Chrome")
        precondition(canonicalProcessName("Música") == "Música")
        let releasePayload = Data(#"[{"tag_name":"v0.1.0-alpha.10","html_url":"https://example.test/10","assets":[{"name":"Fonia.zip","browser_download_url":"https://github.com/example/Fonia.zip"}]}]"#.utf8)
        let fetched = newestRelease(in: releasePayload, newerThan: "v0.1.0-alpha.9")
        precondition(fetched?.assets.first?.name == "Fonia.zip")
        print("Regras de volume, interface, versão, gate e atalho verificadas.")
    }

    private static func release(_ tag: String) throws -> ReleaseVersion {
        guard let version = parseRelease(tag) else {
            throw CheckError()
        }
        return version
    }
}

private struct CheckError: Error {}
