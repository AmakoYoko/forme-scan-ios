import QuickLook
import RealityKit
import SwiftUI
import UniformTypeIdentifiers

struct Accueil: View {
    @Environment(Store.self) private var store
    @State private var capture: Capture?
    @State private var reglages = false
    @State private var importer = false
    @State private var apercu: URL?
    @State private var direct = false

    var body: some View {
        NavigationStack {
            List {
                if !ObjectCaptureSession.isSupported {
                    Label { Text("Cet appareil ne permet pas Object Capture (iPhone Pro avec LiDAR et iOS 17 requis).") } icon: { Ico("triangle-alert") }.foregroundStyle(.orange)
                }
                if !store.configure {
                    Button { reglages = true } label: { Label { Text("Relier l'appli à Forme") } icon: { Ico("settings") } }
                }
                Section {
                    ForEach(store.scans) { s in ligne(s) }
                        .onDelete { i in i.map { store.scans[$0] }.forEach(store.supprimer) }
                } header: { if !store.scans.isEmpty { Text("Scans") } } footer: {
                    if store.scans.isEmpty { Text("« Scan en direct » : maillage LiDAR plus grossier, affiché en 3D en temps réel sur Forme (pièces, meubles, gros volumes).\n\nPose l'objet sur une surface dégagée et bien éclairée, puis touche « Scanner ». Le modèle est envoyé dans Forme › Scans.") }
                }
            }
            .navigationTitle("Forme Scan")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button { reglages = true } label: { Ico("settings") } }
                ToolbarItem(placement: .topBarTrailing) { Button { importer = true } label: { Ico("file-up") } }
            }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 8) {
                    Button { capture = Capture(scan: store.nouveau()) } label: {
                        Label { Text("Scanner un objet") } icon: { Ico("scan-line", 20) }.font(.headline).frame(maxWidth: .infinity).padding(.vertical, 8)
                    }
                    .buttonStyle(.borderedProminent).controlSize(.large)
                    .disabled(!ObjectCaptureSession.isSupported)
                    Button { direct = true } label: {
                        Label { Text("Scan en direct dans Forme") } icon: { Ico("radio", 18) }.frame(maxWidth: .infinity).padding(.vertical, 4)
                    }
                    .buttonStyle(.bordered).controlSize(.large)
                    .disabled(!store.configure)
                }.padding()
            }
            .fullScreenCover(isPresented: $direct) { VueDirect(store: store) }
            .fullScreenCover(item: $capture) { c in VueCapture(capture: c).environment(store) }
            .sheet(isPresented: $reglages) { Reglages().environment(store) }
            .sheet(item: $apercu) { u in Apercu(url: u).ignoresSafeArea() }
            .fileImporter(isPresented: $importer, allowedContentTypes: [UTType(filenameExtension: "usdz") ?? .data]) { r in
                if case .success(let u) = r { store.importer(u) }
            }
            .alert(store.message ?? "", isPresented: Binding(get: { store.message != nil }, set: { if !$0 { store.message = nil } })) { Button("OK") {} }
        }
    }

    func ligne(_ s: ScanLocal) -> some View {
        HStack(spacing: 12) {
            Ico(icone(s), 22).foregroundStyle(couleur(s))
            VStack(alignment: .leading, spacing: 2) {
                Text(s.titre).font(.body.weight(.medium))
                Text(s.erreur ?? libelle(s)).font(.caption).foregroundStyle(s.erreur == nil ? Color.secondary : Color.orange).lineLimit(2)
            }
            Spacer()
            if s.etat == .envoi { ProgressView() }
            if (s.etat == .pret || s.etat == .envoye), FileManager.default.fileExists(atPath: Store.modele(s.id).path) {
                Button { apercu = Store.modele(s.id) } label: { Ico("eye") }.buttonStyle(.borderless)
            }
            if s.etat == .pret, store.configure {
                Button { Task { await store.envoyer(s) } } label: { Ico("upload") }.buttonStyle(.borderless)
            }
        }
        .contextMenu {
            if let u = store.lienForme(s) { Link(destination: u) { Label { Text("Ouvrir dans Forme") } icon: { Ico("box") } } }
            if s.etat == .envoye { Button { Task { await store.envoyer(s) } } label: { Label { Text("Renvoyer") } icon: { Ico("upload") } } }
            if FileManager.default.fileExists(atPath: Store.modele(s.id).path) { ShareLink(item: Store.modele(s.id)) }
            Button(role: .destructive) { store.supprimer(s) } label: { Label { Text("Supprimer") } icon: { Ico("trash-2") } }
        }
    }

    func icone(_ s: ScanLocal) -> String {
        switch s.etat { case .envoye: "circle-check"; case .erreur: "triangle-alert"; case .pret: "box"; case .envoi: "upload"; default: "loader" }
    }
    func couleur(_ s: ScanLocal) -> Color { s.etat == .erreur ? .orange : s.etat == .envoye ? .green : .accentColor }
    func libelle(_ s: ScanLocal) -> String {
        let d = s.cree.formatted(date: .abbreviated, time: .shortened)
        switch s.etat { case .envoye: return "Dans Forme · \(d)"; case .pret: return "Prêt à envoyer · \(d)"; case .envoi: return "Envoi…"; case .reconstruction: return "Reconstruction…"; default: return d }
    }
}

extension URL: @retroactive Identifiable { public var id: String { absoluteString } }
extension Capture: Identifiable { var id: String { scan.id } }

struct Reglages: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var fermer
    @State private var test: String?
    var body: some View {
        @Bindable var store = store
        NavigationStack {
            Form {
                Section {
                    TextField("Adresse", text: $store.adresse).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    SecureField("Jeton", text: $store.jeton).textInputAutocapitalization(.never).autocorrectionDisabled()
                } header: { Text("Forme") } footer: { Text("Dans Forme › Scans › Appairer l'iPhone : touche « Configurer l'appli » depuis l'iPhone, ou copie le jeton ici.") }
                Section {
                    Button { Task { test = await store.tester() } } label: { Label { Text("Tester la connexion") } icon: { Ico("refresh-cw") } }
                    if let test { Text(test).foregroundStyle(.secondary) }
                }
            }
            .navigationTitle("Réglages").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("OK") { fermer() } } }
        }
    }
}

/// Aperçu AR Quick Look du USDZ.
struct Apercu: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> QLPreviewController { let c = QLPreviewController(); c.dataSource = context.coordinator; return c }
    func updateUIViewController(_ c: QLPreviewController, context: Context) {}
    func makeCoordinator() -> Coord { Coord(url: url) }
    final class Coord: NSObject, QLPreviewControllerDataSource {
        let url: URL
        init(url: URL) { self.url = url }
        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem { url as NSURL }
    }
}
