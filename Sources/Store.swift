import Foundation
import Observation
import Security
import UIKit

/// Un scan local : dossier Documents/Scans/<id>/ avec Images/, Checkpoint/, modele.usdz et infos.json.
struct ScanLocal: Codable, Identifiable, Hashable {
    var id: String
    var titre: String
    var cree: Date
    var etat: Etat
    var erreur: String?
    var idForme: String?
    enum Etat: String, Codable { case capture, reconstruction, pret, envoi, envoye, erreur }
}

@Observable @MainActor
final class Store {
    var scans: [ScanLocal] = []
    var adresse: String = UserDefaults.standard.string(forKey: "adresse") ?? "https://forme.lamas.one" { didSet { UserDefaults.standard.set(adresse, forKey: "adresse") } }
    var jeton: String = Trousseau.lire() ?? "" { didSet { Trousseau.ecrire(jeton) } }
    var message: String?
    var progression: [String: Double] = [:]

    static let racine: URL = {
        let u = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Scans", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }()
    static func dossier(_ id: String) -> URL { racine.appendingPathComponent(id, isDirectory: true) }
    static func modele(_ id: String) -> URL { dossier(id).appendingPathComponent("modele.usdz") }

    var configure: Bool { !jeton.isEmpty && URL(string: adresse) != nil }

    init() { charger() }

    func charger() {
        let ids = (try? FileManager.default.contentsOfDirectory(atPath: Self.racine.path)) ?? []
        scans = ids.compactMap { id in
            guard let d = try? Data(contentsOf: Self.dossier(id).appendingPathComponent("infos.json")) else { return nil }
            guard var s = try? JSONDecoder().decode(ScanLocal.self, from: d) else { return nil }
            // un traitement interrompu (appli tuée) ne reprend pas tout seul
            if s.etat == .reconstruction || s.etat == .envoi {
                let modele = FileManager.default.fileExists(atPath: Self.modele(id).path)
                s.etat = modele ? .pret : .erreur
                s.erreur = modele ? nil : "Traitement interrompu"
            }
            if s.etat == .capture { s.etat = .erreur; s.erreur = "Capture interrompue" }
            return s
        }.sorted { $0.cree > $1.cree }
    }

    func maj(_ s: ScanLocal) {
        if let i = scans.firstIndex(where: { $0.id == s.id }) { scans[i] = s } else { scans.insert(s, at: 0) }
        if let d = try? JSONEncoder().encode(s) { try? d.write(to: Self.dossier(s.id).appendingPathComponent("infos.json")) }
    }

    func nouveau() -> ScanLocal {
        let id = UUID().uuidString.lowercased()
        try? FileManager.default.createDirectory(at: Self.dossier(id).appendingPathComponent("Images"), withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: Self.dossier(id).appendingPathComponent("Checkpoint"), withIntermediateDirectories: true)
        let f = DateFormatter(); f.locale = Locale(identifier: "fr_FR"); f.dateFormat = "d MMM HH:mm"
        let s = ScanLocal(id: id, titre: "Scan du \(f.string(from: .now))", cree: .now, etat: .capture)
        maj(s)
        return s
    }

    func supprimer(_ s: ScanLocal) {
        try? FileManager.default.removeItem(at: Self.dossier(s.id))
        scans.removeAll { $0.id == s.id }
    }

    /// Libère la place prise par les photos une fois le modèle obtenu.
    func nettoyer(_ id: String) {
        for sous in ["Images", "Checkpoint"] { try? FileManager.default.removeItem(at: Self.dossier(id).appendingPathComponent(sous)) }
    }

    /// Fichier USDZ ouvert depuis Fichiers ou le menu Partager : devient un scan prêt à envoyer.
    func importer(_ url: URL) {
        let acces = url.startAccessingSecurityScopedResource()
        defer { if acces { url.stopAccessingSecurityScopedResource() } }
        var s = nouveau()
        nettoyer(s.id)
        do {
            try FileManager.default.copyItem(at: url, to: Self.modele(s.id))
            s.titre = url.deletingPathExtension().lastPathComponent
            s.etat = .pret
        } catch { s.etat = .erreur; s.erreur = error.localizedDescription }
        maj(s)
    }

    func ouvrir(_ url: URL) {
        if url.isFileURL { importer(url); return }
        guard url.scheme == "formescan", url.host == "config",
              let q = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return }
        if let a = q.first(where: { $0.name == "url" })?.value { adresse = a }
        if let j = q.first(where: { $0.name == "jeton" })?.value { jeton = j }
        message = "Appli reliée à \(adresse)"
    }

    // ---- envoi vers Forme
    func tester() async -> String {
        do {
            var r = URLRequest(url: try base().appendingPathComponent("scan/v1/ping"))
            r.setValue("Bearer \(jeton)", forHTTPHeaderField: "Authorization")
            let (_, rep) = try await URLSession.shared.data(for: r)
            return (rep as? HTTPURLResponse)?.statusCode == 200 ? "Connexion à Forme OK" : "Jeton refusé"
        } catch { return "Forme injoignable : \(error.localizedDescription)" }
    }

    private func base() throws -> URL {
        guard let u = URL(string: adresse.trimmingCharacters(in: .whitespaces)), u.scheme?.hasPrefix("http") == true else { throw URLError(.badURL) }
        return u
    }

    func envoyer(_ s0: ScanLocal) async {
        var s = s0
        s.etat = .envoi; s.erreur = nil; maj(s)
        do {
            var c = URLComponents(url: try base().appendingPathComponent("scan/v1/scans"), resolvingAgainstBaseURL: false)!
            c.queryItems = [.init(name: "titre", value: s.titre), .init(name: "appareil", value: UIDevice.current.name)]
            var r = URLRequest(url: c.url!)
            r.httpMethod = "POST"
            r.timeoutInterval = 600
            r.setValue("Bearer \(jeton)", forHTTPHeaderField: "Authorization")
            r.setValue("model/vnd.usdz+zip", forHTTPHeaderField: "Content-Type")
            let (data, rep) = try await URLSession.shared.upload(for: r, fromFile: Self.modele(s.id))
            let code = (rep as? HTTPURLResponse)?.statusCode ?? 0
            let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            guard code == 200 else { throw NSError(domain: "Forme", code: code, userInfo: [NSLocalizedDescriptionKey: (json?["error"] as? String) ?? "erreur \(code)"]) }
            s.idForme = json?["id"] as? String
            s.etat = .envoye
            message = "Envoyé dans Forme › Scans"
        } catch {
            s.etat = .pret; s.erreur = "Envoi impossible : \(error.localizedDescription)"
        }
        maj(s)
    }

    /// Requête JSON vers Forme avec le jeton de l'appli (corps JSON ou binaire).
    @discardableResult
    func requete(_ chemin: String, methode: String, json: [String: Any]? = nil, corps: Data? = nil) async throws -> [String: Any] {
        var r = URLRequest(url: try base().appendingPathComponent(chemin))
        r.httpMethod = methode
        r.timeoutInterval = 60
        r.setValue("Bearer \(jeton)", forHTTPHeaderField: "Authorization")
        if let json { r.httpBody = try JSONSerialization.data(withJSONObject: json); r.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        if let corps { r.httpBody = corps; r.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type") }
        let (data, rep) = try await URLSession.shared.data(for: r)
        let code = (rep as? HTTPURLResponse)?.statusCode ?? 0
        let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard code == 200 else { throw NSError(domain: "Forme", code: code, userInfo: [NSLocalizedDescriptionKey: (obj["error"] as? String) ?? "erreur \(code)"]) }
        return obj
    }

    func lienForme(_ s: ScanLocal) -> URL? {
        guard let id = s.idForme, let b = try? base() else { return nil }
        return URL(string: "#scan/\(id)", relativeTo: b)
    }
}

enum Trousseau {
    static let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "one.lamas.formescan", kSecAttrAccount as String: "jeton"]
    static func lire() -> String? {
        var q = q; q[kSecReturnData as String] = true
        var r: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &r) == errSecSuccess, let d = r as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }
    static func ecrire(_ v: String) {
        SecItemDelete(q as CFDictionary)
        guard !v.isEmpty else { return }
        var q = q; q[kSecValueData as String] = Data(v.utf8); q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(q as CFDictionary, nil)
    }
}
