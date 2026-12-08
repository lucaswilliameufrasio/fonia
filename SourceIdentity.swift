import AppKit

struct SourceIdentity {
    let id: String
    let name: String
    let icon: URL?

    // Chromium and Electron may expose only an unregistered helper PID.
    static func owner(of executable: URL) -> URL? {
        var cursor = executable
        var app: URL?
        while cursor.path != "/" && !cursor.path.isEmpty {
            if cursor.pathExtension.lowercased() == "app" { app = cursor }
            cursor.deleteLastPathComponent()
        }
        return app
    }

    static func resolve(pid: Int32, object: UInt32) -> Self {
        let running = NSRunningApplication(processIdentifier: pid)
        let executable = FoniaExecutablePath(pid).map { URL(fileURLWithPath: $0) } ?? running?.executableURL
        let rawIdentifier = running?.bundleIdentifier ?? FoniaBundleIdentifier(object)
        let identifier = rawIdentifier.map(canonicalBundleIdentifier)
        let owner = executable.flatMap(owner(of:))
            ?? running?.bundleURL.flatMap(owner(of:))
            ?? identifier.flatMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }.flatMap(owner(of:))
        if let owner {
            return described(owner)
        }
        let fallback = executable?.path ?? identifier
        let rawName = running?.localizedName ?? executable?.lastPathComponent ?? rawIdentifier ?? "Fonte não identificada (\(pid))"
        return Self(id: fallback ?? "pid:\(pid)", name: canonicalProcessName(rawName), icon: nil)
    }

    private static func described(_ owner: URL) -> Self {
        let bundle = Bundle(url: owner)
        let title = bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
            ?? bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String
        let identifier = bundle?.bundleIdentifier.map(canonicalBundleIdentifier) ?? owner.path
        let name = title.flatMap { $0.isEmpty ? nil : $0 } ?? owner.deletingPathExtension().lastPathComponent
        return Self(id: identifier, name: canonicalProcessName(name), icon: owner)
    }
}
