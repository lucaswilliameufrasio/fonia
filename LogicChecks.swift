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
