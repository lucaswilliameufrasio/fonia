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

func currentBuildSignature() -> BuildSignature {
    var code: SecStaticCode?
    let created = SecStaticCodeCreateWithPath(Bundle.main.bundleURL as CFURL, [], &code)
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

func installedReleaseTag() -> String {
    let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
    let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
    let channel = Bundle.main.object(forInfoDictionaryKey: "FoniaPrerelease") as? String
    return currentReleaseTag(version: version, prerelease: channel, build: build)
}
