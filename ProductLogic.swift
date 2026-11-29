import Foundation

enum TapHold: Equatable {
    case release
    case update(Float)
    case connect(Float)
}

func tapHold(level: Float, editing: Bool, connected: Bool) -> TapHold {
    if level >= 0.999 {
        if editing && connected {
            return .update(1)
        }
        return .release
    }
    if connected {
        return .update(level)
    }
    return .connect(level)
}

func renderedGain(user: Float, ducking: Bool, amount: Float) -> Float {
    let clamped = min(max(user, 0), 1)
    if !ducking {
        return clamped
    }
    return clamped * min(max(amount, 0), 1)
}

enum TransportKind: Equatable {
    case virtual
    case aggregate
    case other
}

enum InterfaceKind: Equatable {
    case blackHole2ch
    case blackHole16ch
    case blackHole
    case virtual
    case physical
}

func interfaceKind(uid: String, transport: TransportKind) -> InterfaceKind {
    if uid.hasPrefix("BlackHole2ch") {
        return .blackHole2ch
    }
    if uid.hasPrefix("BlackHole16ch") {
        return .blackHole16ch
    }
    if uid.hasPrefix("BlackHole") {
        return .blackHole
    }
    if transport == .virtual || transport == .aggregate {
        return .virtual
    }
    return .physical
}

struct OutputEndpoint: Identifiable, Equatable {
    var id: UInt32
    var uid: String
    var name: String
    var kind: InterfaceKind
}

func preferredCallTarget(in outputs: [OutputEndpoint]) -> OutputEndpoint? {
    let order: [InterfaceKind] = [.blackHole2ch, .blackHole16ch, .blackHole]
    for kind in order {
        for output in outputs where output.kind == kind {
            return output
        }
    }
    return nil
}

func hasCallInterface(in outputs: [OutputEndpoint]) -> Bool {
    for output in outputs where output.kind != .physical {
        return true
    }
    return false
}

struct ReleaseVersion: Comparable, Equatable {
    var major: Int
    var minor: Int
    var patch: Int
    var channel: Int
    var sequence: Int

    static func < (lhs: ReleaseVersion, rhs: ReleaseVersion) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        if lhs.patch != rhs.patch { return lhs.patch < rhs.patch }
        if lhs.channel != rhs.channel { return lhs.channel < rhs.channel }
        return lhs.sequence < rhs.sequence
    }
}

func parseRelease(_ raw: String) -> ReleaseVersion? {
    var text = raw
    if text.hasPrefix("v") {
        text.removeFirst()
    }
    let pieces = text.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
    let numbers = pieces[0].split(separator: ".").compactMap { Int($0) }
    if numbers.count != 3 || pieces[0].split(separator: ".").count != 3 {
        return nil
    }
    var channel = 3
    var sequence = 0
    if pieces.count == 2 {
        let pre = pieces[1].split(separator: ".").map(String.init)
        if pre.count != 2 {
            return nil
        }
        switch pre[0] {
        case "alpha":
            channel = 0
        case "beta":
            channel = 1
        case "rc":
            channel = 2
        default:
            return nil
        }
        guard let value = Int(pre[1]) else { return nil }
        sequence = value
    }
    return ReleaseVersion(major: numbers[0], minor: numbers[1], patch: numbers[2], channel: channel, sequence: sequence)
}

struct RemoteRelease: Equatable {
    var tag: String
    var page: URL
}

func newestRelease(in data: Data, newerThan current: String) -> RemoteRelease? {
    guard let local = parseRelease(current),
          let rows = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
        return nil
    }
    var best: (ReleaseVersion, RemoteRelease)?
    for row in rows {
        guard let tag = row["tag_name"] as? String,
              let page = row["html_url"] as? String,
              let url = URL(string: page),
              let version = parseRelease(tag),
              version > local else {
            continue
        }
        if best == nil || version > best!.0 {
            best = (version, RemoteRelease(tag: tag, page: url))
        }
    }
    return best?.1
}

func currentReleaseTag(version: String, prerelease: String?, build: String) -> String {
    if let prerelease, !prerelease.isEmpty {
        return "v\(version)-\(prerelease).\(build)"
    }
    return "v\(version)"
}

struct NoiseGate {
    var open = false

    mutating func process(samples: UnsafeMutablePointer<Float>, count: Int, threshold: Float = 0.02, close: Float = 0.008) -> Float {
        if count <= 0 {
            return 0
        }
        var energy: Float = 0
        for index in 0..<count {
            let sample = samples[index]
            energy += sample * sample
        }
        let rms = sqrt(energy / Float(count))
        if rms >= threshold {
            open = true
        } else if rms <= close {
            open = false
        }
        if !open {
            for index in 0..<count {
                samples[index] = 0
            }
        }
        return rms
    }
}

struct SpeechDuck {
    var active = false
    private var loudSince: TimeInterval?
    private var quietSince: TimeInterval?

    mutating func note(level: Float, at time: TimeInterval, enabled: Bool) -> Bool {
        if !enabled {
            loudSince = nil
            quietSince = nil
            let changed = active
            active = false
            return changed
        }
        if level >= 0.02 {
            quietSince = nil
            if loudSince == nil {
                loudSince = time
            }
            if let loudSince, time - loudSince >= 0.08, !active {
                active = true
                return true
            }
            return false
        }
        loudSince = nil
        if quietSince == nil {
            quietSince = time
        }
        if let quietSince, time - quietSince >= 0.35, active {
            active = false
            return true
        }
        return false
    }
}

func stalePackageNames(_ names: [String], keeping: String?) -> [String] {
    var stale: [String] = []
    for name in names where name != keeping {
        stale.append(name)
    }
    return stale
}

struct KeyChord: Codable, Equatable {
    var keyCode: UInt32?
    var modifiers: UInt
    var label: String
}

func chordTitle(_ chord: KeyChord) -> String {
    let flags = KeyModifier(rawValue: chord.modifiers)
    var parts: [String] = []
    if flags.contains(.control) { parts.append("⌃") }
    if flags.contains(.option) { parts.append("⌥") }
    if flags.contains(.shift) { parts.append("⇧") }
    if flags.contains(.command) { parts.append("⌘") }
    if chord.keyCode != nil {
        parts.append(chord.label)
    }
    if parts.isEmpty {
        return "Sem atalho"
    }
    return parts.joined()
}

struct KeyModifier: OptionSet {
    var rawValue: UInt
    static let command = KeyModifier(rawValue: 1 << 20)
    static let shift = KeyModifier(rawValue: 1 << 17)
    static let option = KeyModifier(rawValue: 1 << 19)
    static let control = KeyModifier(rawValue: 1 << 18)
}

func modifierChord(held: UInt, wanted: UInt) -> Bool {
    let mask = KeyModifier.command.rawValue | KeyModifier.shift.rawValue | KeyModifier.option.rawValue | KeyModifier.control.rawValue
    return (held & mask) == (wanted & mask) && (wanted & mask) != 0
}
