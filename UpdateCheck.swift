import AppKit
import CryptoKit
import Foundation
import Security

enum BuildSignature: Equatable {
    case developerID(String)
    case adHoc
    case unknown(String)

    var detail: String {
        switch self {
        case .developerID(let name):
            return "Assinado com \(name). A permissão do microfone e o item de início permanecem neste identificador."
        case .adHoc:
            return "Assinatura ad hoc. A permissão do microfone e o item de início podem ser pedidos de novo a cada build. Um ZIP notarizado com Developer ID mantém os dois."
        case .unknown(let reason):
            return reason
        }
    }
}

func currentArchitecture() -> String {
    #if arch(arm64)
    return "arm64"
    #elseif arch(x86_64)
    return "x86_64"
    #else
    return "unknown"
    #endif
}

func currentBuildSignature() -> BuildSignature {
    signature(of: Bundle.main.bundleURL)
}

func signature(of bundle: URL) -> BuildSignature {
    var code: SecStaticCode?
    let created = SecStaticCodeCreateWithPath(bundle as CFURL, [], &code)
    guard created == errSecSuccess, let code else {
        return .unknown("Sem assinatura legível (\(created)).")
    }
    var information: CFDictionary?
    let copied = SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &information)
    guard copied == errSecSuccess, let information else {
        return .unknown("Sem detalhes da assinatura (\(copied)).")
    }
    let dictionary = information as NSDictionary
    let certificates = dictionary[kSecCodeInfoCertificates as String] as? [SecCertificate] ?? []
    guard let certificate = certificates.first else {
        return .adHoc
    }
    var name: CFString?
    SecCertificateCopyCommonName(certificate, &name)
    let text = (name as String?) ?? "certificado"
    if text.contains("Developer ID") {
        return .developerID(text)
    }
    return .unknown(text)
}

enum UpdateLookup {
    static func fetch(current: String) async -> Result<RemoteRelease?, Error> {
        var request = URLRequest(url: URL(string: "https://api.github.com/repos/lucaswilliameufrasio/fonia/releases?per_page=20")!)
        request.setValue("Fonia", forHTTPHeaderField: "User-Agent")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                return .failure(VoiceRouteError("O GitHub não devolveu a lista de versões."))
            }
            return .success(newestRelease(in: data, newerThan: current))
        } catch {
            return .failure(error)
        }
    }
}

enum UpdateInstaller {
    @MainActor
    static func install(_ release: RemoteRelease, current: BuildSignature) async -> String {
        guard let archive = preferredArchive(in: release.assets, architecture: currentArchitecture()) else {
            return "Essa versão não tem um ZIP para este Mac."
        }
        if !trustedDownloadURL(archive.zip.download) || !trustedDownloadURL(archive.checksum.download) {
            return "O endereço do download não é do GitHub."
        }
        do {
            let zip = try await download(archive.zip.download)
            let checksum = try await download(archive.checksum.download)
            let digest = checksumDigest(in: String(decoding: checksum, as: UTF8.self), matching: archive.zip.name)
            let actual = SHA256.hash(data: zip).map { String(format: "%02x", $0) }.joined()
            if digest == nil || actual != digest {
                return "O SHA-256 do download não confere com a release."
            }
            return try await installVerified(zip, named: archive.zip.name, current: current)
        } catch {
            return error.localizedDescription
        }
    }

    @MainActor
    private static func installVerified(_ zip: Data, named name: String, current: BuildSignature) async throws -> String {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let zipURL = root.appendingPathComponent(name)
        try zip.write(to: zipURL)
        let extracted = root.appendingPathComponent("app", isDirectory: true)
        try FileManager.default.createDirectory(at: extracted, withIntermediateDirectories: true)
        try run("/usr/bin/ditto", ["-x", "-k", zipURL.path, extracted.path])
        guard let app = firstApp(in: extracted) else {
            return "O ZIP não contém Fonia.app."
        }
        let identifier = Bundle(url: app)?.bundleIdentifier ?? ""
        let incoming = signature(of: app)
        let incomingAdHoc: Bool
        switch incoming {
        case .adHoc:
            incomingAdHoc = true
        case .developerID:
            incomingAdHoc = false
        case .unknown:
            return "A atualização não tem uma assinatura reconhecida."
        }
        let currentIsDeveloperID: Bool
        if case .developerID = current {
            currentIsDeveloperID = true
        } else {
            currentIsDeveloperID = false
        }
        switch updateDecision(trustedURL: true, checksumOK: true, bundleIdentifier: identifier, currentIsDeveloperID: currentIsDeveloperID, incomingAdHoc: incomingAdHoc) {
        case .install:
            break
        case .refuseAdHocOverDeveloperID:
            return "Esta cópia é notarizada. A atualização publicada é ad hoc e apagaria o microfone e o item de início já autorizados."
        case .refuseIdentity:
            return "O aplicativo baixado não é o Fonia."
        case .refuseChecksum, .refuseUntrustedURL:
            return "A atualização não passou na verificação."
        }
        try replaceInstalledCopy(with: app)
        let note = incomingAdHoc
            ? "Atualização ad hoc instalada em Aplicativos. O macOS pode pedir de novo o microfone e o item de início."
            : "Atualização notarizada instalada em Aplicativos."
        do {
            try relaunch()
        } catch {
            return "A atualização foi instalada em Aplicativos, mas não reabriu sozinha. Abra o Fonia de novo. A cópia anterior ficou como Fonia-previous.app. \(error.localizedDescription)"
        }
        return note
    }

    private static func replaceInstalledCopy(with verified: URL) throws {
        let applications = URL(fileURLWithPath: "/Applications", isDirectory: true)
        if !FileManager.default.isWritableFile(atPath: applications.path) {
            throw VoiceRouteError("Não foi possível gravar em Aplicativos.")
        }
        let destination = applications.appendingPathComponent("Fonia.app")
        let incoming = applications.appendingPathComponent("Fonia-incoming.app")
        let previous = applications.appendingPathComponent("Fonia-previous.app")
        if FileManager.default.fileExists(atPath: incoming.path) {
            try FileManager.default.removeItem(at: incoming)
        }
        if FileManager.default.fileExists(atPath: previous.path) {
            try FileManager.default.removeItem(at: previous)
        }
        try FileManager.default.copyItem(at: verified, to: incoming)
        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.moveItem(at: destination, to: previous)
        }
        do {
            try FileManager.default.moveItem(at: incoming, to: destination)
        } catch {
            if FileManager.default.fileExists(atPath: previous.path) && !FileManager.default.fileExists(atPath: destination.path) {
                try? FileManager.default.moveItem(at: previous, to: destination)
            }
            throw VoiceRouteError("Não foi possível substituir o Fonia em Aplicativos.")
        }
    }

    private static func relaunch() throws {
        let applications = URL(fileURLWithPath: "/Applications/Fonia.app", isDirectory: true)
        let previous = URL(fileURLWithPath: "/Applications/Fonia-previous.app", isDirectory: true)
        let pid = ProcessInfo.processInfo.processIdentifier
        let script = """
        while kill -0 \(pid) >/dev/null 2>&1; do
          sleep 0.2
        done
        rm -rf \(shellQuote(previous.path))
        open \(shellQuote(applications.path))
        """
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("fonia-relaunch-\(pid).zsh")
        try script.write(to: file, atomically: true, encoding: .utf8)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = [file.path]
        try process.run()
        NSApplication.shared.terminate(nil)
    }

    private static func download(_ url: URL) async throws -> Data {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 180
        let transfer = LimitedTransfer(limit: 80 * 1024 * 1024)
        let session = URLSession(configuration: configuration, delegate: transfer, delegateQueue: nil)
        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        request.setValue("Fonia", forHTTPHeaderField: "User-Agent")
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            if transfer.exceeded {
                throw VoiceRouteError("O arquivo da atualização passou de 80 MB.")
            }
            throw error
        }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200, !data.isEmpty else {
            throw VoiceRouteError("O download da atualização falhou.")
        }
        return data
    }

    private static func firstApp(in directory: URL) -> URL? {
        guard let contents = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else {
            return nil
        }
        for url in contents where url.pathExtension == "app" {
            return url
        }
        for url in contents {
            var directory = ObjCBool(false)
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &directory), directory.boolValue, let nested = firstApp(in: url) {
                return nested
            }
        }
        return nil
    }

    private static func run(_ launch: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: launch)
        process.arguments = arguments
        try process.run()
        process.waitUntilExit()
        if process.terminationStatus != 0 {
            throw VoiceRouteError("Não foi possível abrir o pacote da atualização.")
        }
    }

    private static func shellQuote(_ path: String) -> String {
        "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

private final class LimitedTransfer: NSObject, URLSessionDataDelegate {
    private let limit: Int
    private let lock = NSLock()
    private var received = 0
    private var overLimit = false

    init(limit: Int) {
        self.limit = limit
    }

    var exceeded: Bool {
        lock.lock()
        defer { lock.unlock() }
        return overLimit
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        if response.expectedContentLength > Int64(limit) {
            lock.lock()
            overLimit = true
            lock.unlock()
            completionHandler(.cancel)
            return
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        received += data.count
        if received > limit {
            overLimit = true
        }
        let stop = overLimit
        lock.unlock()
        if stop {
            dataTask.cancel()
        }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        if let url = request.url, trustedDownloadURL(url) {
            completionHandler(request)
        } else {
            completionHandler(nil)
        }
    }
}

func installedReleaseTag() -> String {
    let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
    let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
    let channel = Bundle.main.object(forInfoDictionaryKey: "FoniaPrerelease") as? String
    return currentReleaseTag(version: version, prerelease: channel, build: build)
}
