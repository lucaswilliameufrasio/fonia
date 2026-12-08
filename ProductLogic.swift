import CoreGraphics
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

func renderedGain(user: Float, ducking: Bool, amount: Float, protected: Bool = false, soloed: Bool = false, soloing: Bool = false) -> Float {
    let clamped = min(max(user, 0), 1)
    if soloing && !soloed {
        return 0
    }
    if soloed || !ducking || protected {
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

struct ReleaseAsset: Equatable {
    var name: String
    var download: URL
}

struct RemoteRelease: Equatable {
    var tag: String
    var page: URL
    var assets: [ReleaseAsset]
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
            best = (version, RemoteRelease(tag: tag, page: url, assets: releaseAssets(in: row)))
        }
    }
    return best?.1
}

func releaseAssets(in row: [String: Any]) -> [ReleaseAsset] {
    guard let items = row["assets"] as? [[String: Any]] else {
        return []
    }
    var assets: [ReleaseAsset] = []
    for item in items {
        guard let name = item["name"] as? String,
              let raw = item["browser_download_url"] as? String,
              let download = URL(string: raw) else {
            continue
        }
        assets.append(ReleaseAsset(name: name, download: download))
    }
    return assets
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

func modifierMask() -> UInt {
    KeyModifier.command.rawValue | KeyModifier.shift.rawValue | KeyModifier.option.rawValue | KeyModifier.control.rawValue
}

func chordsConflict(_ lhs: KeyChord, _ rhs: KeyChord) -> Bool {
    guard let left = lhs.keyCode, let right = rhs.keyCode else {
        return false
    }
    return left == right && (lhs.modifiers & modifierMask()) == (rhs.modifiers & modifierMask())
}

struct ChordOwner: Equatable {
    var name: String
    var chord: KeyChord
}

struct ChordClash: Equatable {
    var first: String
    var second: String
}

func firstChordClash(among owners: [ChordOwner]) -> ChordClash? {
    for index in owners.indices {
        for other in owners.indices where other > index {
            if chordsConflict(owners[index].chord, owners[other].chord) {
                return ChordClash(first: owners[index].name, second: owners[other].name)
            }
        }
    }
    return nil
}

func modifierOnlyTalkNeedsTrust(pushToTalk: Bool, chord: KeyChord) -> Bool {
    pushToTalk && chord.keyCode == nil && (chord.modifiers & modifierMask()) != 0
}

func hotkeyWasRejected(_ status: Int32) -> Bool {
    status != 0
}

func menuPanelFrame(button: CGRect, content: CGSize, visible: CGRect, margin: CGFloat = 8) -> CGRect {
    let width = max(360, ceil(content.width))
    let wanted = max(120, ceil(content.height))
    let minX = visible.minX + margin
    let maxX = max(minX, visible.maxX - width - margin)
    let preferredX = button.midX - width / 2
    let originX = min(max(preferredX, minX), maxX).rounded()
    let top = min(button.minY - 6, visible.maxY - margin)
    let bottom = visible.minY + margin
    let available = max(120, top - bottom)
    let height = min(wanted, available)
    let originY = max(bottom, top - height).rounded()
    return CGRect(x: originX, y: originY, width: width, height: height)
}

func screenIndex(containing point: CGPoint, frames: [CGRect]) -> Int? {
    for index in frames.indices {
        if frames[index].contains(point) {
            return index
        }
    }
    return nil
}

struct RecentSource: Codable, Equatable, Identifiable {
    var id: String
    var name: String
    var iconPath: String?
}

func rememberRecent(_ current: [RecentSource], source: RecentSource, limit: Int) -> [RecentSource] {
    var next = current.filter { $0.id != source.id }
    next.insert(source, at: 0)
    if limit > 0 && next.count > limit {
        next = Array(next.prefix(limit))
    }
    return next
}

func uniqueFileName(_ name: String, existing: Set<String>) -> String {
    if !existing.contains(name) {
        return name
    }
    let file = name as NSString
    var base = file.deletingPathExtension
    let ext = file.pathExtension
    if let space = base.lastIndex(of: " ") {
        let suffix = base[base.index(after: space)...]
        if Int(suffix) != nil {
            base = String(base[..<space])
        }
    }
    var index = 2
    while true {
        let candidate = ext.isEmpty ? "\(base) \(index)" : "\(base) \(index).\(ext)"
        if !existing.contains(candidate) {
            return candidate
        }
        index += 1
    }
}

func renamedSoundFile(_ raw: String, pathExtension: String) -> String? {
    var name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if name.isEmpty || name.count > 120 || name.hasPrefix(".") {
        return nil
    }
    if name.contains("/") || name.contains(":") || name.contains("\\") {
        return nil
    }
    if !pathExtension.isEmpty && !name.lowercased().hasSuffix("." + pathExtension.lowercased()) {
        name += "." + pathExtension
    }
    return name
}

func groupedFileNames(_ names: [String], groups: [String: String], query: String) -> [(name: String, files: [String])] {
    let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    var buckets: [String: [String]] = [:]
    for name in names {
        let title = (name as NSString).deletingPathExtension
        if !needle.isEmpty && !title.lowercased().contains(needle) && !(groups[name] ?? "").lowercased().contains(needle) {
            continue
        }
        let group = groups[name]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        buckets[group, default: []].append(name)
    }
    var ordered: [(name: String, files: [String])] = []
    let named = buckets.keys.filter { !$0.isEmpty }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    for name in named {
        ordered.append((name, buckets[name] ?? []))
    }
    if let loose = buckets[""], !loose.isEmpty {
        ordered.append(("", loose))
    }
    return ordered
}

func trimmedProfileName(_ name: String) -> String? {
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty || trimmed.count > 40 {
        return nil
    }
    return trimmed
}

struct SessionProfile: Codable, Equatable, Identifiable {
    var id: UUID
    var name: String
    var routes: [String: String]
    var levels: [String: Float]
    var callAppID: String
    var duckExclusions: [String]
    var destinationUID: String
    var monitorUID: String
    var monitorEnabled: Bool
    var preset: String
    var pitchCents: Float
    var gateThreshold: Float
}

func gateLimits(threshold: Float) -> (open: Float, close: Float) {
    let open = min(max(threshold, 0), 0.2)
    if open <= 0 {
        return (0, -1)
    }
    return (open, open * 0.4)
}

func preferredArchive(in assets: [ReleaseAsset], architecture: String) -> (zip: ReleaseAsset, checksum: ReleaseAsset)? {
    let arch = architecture.lowercased()
    var matches: [ReleaseAsset] = []
    for asset in assets where asset.name.lowercased().hasSuffix(".zip") {
        let name = asset.name.lowercased()
        if name.contains(arch) || name.contains("universal") {
            matches.append(asset)
        }
    }
    var chosen: ReleaseAsset?
    for asset in matches where !asset.name.lowercased().contains("adhoc") {
        chosen = asset
        break
    }
    if chosen == nil {
        chosen = matches.first
    }
    guard let chosen else {
        return nil
    }
    let checksumName = chosen.name + ".sha256"
    for asset in assets where asset.name == checksumName {
        return (chosen, asset)
    }
    return nil
}

func checksumDigest(in text: String, matching fileName: String) -> String? {
    for raw in text.split(whereSeparator: \.isNewline) {
        let parts = raw.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        if parts.count < 2 {
            continue
        }
        var name = parts[1]
        if name.hasPrefix("*") {
            name.removeFirst()
        }
        if name == fileName || name.hasSuffix("/" + fileName) {
            return parts[0].lowercased()
        }
    }
    return nil
}

func trustedDownloadURL(_ url: URL) -> Bool {
    guard url.scheme == "https", let host = url.host?.lowercased() else {
        return false
    }
    if host == "github.com" || host == "release-assets.github.com" || host == "objects.githubusercontent.com" || host == "github-releases.githubusercontent.com" {
        return true
    }
    return host.hasSuffix(".githubusercontent.com")
}

enum UpdateInstallDecision: Equatable {
    case install
    case refuseAdHocOverDeveloperID
    case refuseIdentity
    case refuseChecksum
    case refuseUntrustedURL
}

func updateDecision(trustedURL: Bool, checksumOK: Bool, bundleIdentifier: String, currentIsDeveloperID: Bool, incomingAdHoc: Bool) -> UpdateInstallDecision {
    if !trustedURL {
        return .refuseUntrustedURL
    }
    if !checksumOK {
        return .refuseChecksum
    }
    if bundleIdentifier != "com.github.lucaswilliameufrasio.fonia" {
        return .refuseIdentity
    }
    if currentIsDeveloperID && incomingAdHoc {
        return .refuseAdHocOverDeveloperID
    }
    return .install
}

func canonicalBundleIdentifier(_ identifier: String) -> String {
    let suffixes = [".helper", ".Helper", ".gpu", ".renderer", ".plugin"]
    var current = identifier
    var changed = true
    while changed {
        changed = false
        for suffix in suffixes {
            if current.hasSuffix(suffix) && current.count > suffix.count {
                current.removeLast(suffix.count)
                changed = true
            }
        }
    }
    return current
}

func canonicalProcessName(_ name: String) -> String {
    let markers = [" Helper", " helper"]
    for marker in markers {
        if let range = name.range(of: marker) {
            let head = name[..<range.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
            if !head.isEmpty {
                return String(head)
            }
        }
    }
    return name
}
