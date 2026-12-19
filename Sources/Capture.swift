import RealityKit
import SwiftUI

/// Capture guidée Object Capture (LiDAR) : détection de la boîte, tours autour de l'objet, retournement, puis reconstruction sur l'iPhone.
@Observable @MainActor
final class Capture {
    var session: ObjectCaptureSession?
    var etat: ObjectCaptureSession.CaptureState = .initializing
    var retours: Set<ObjectCaptureSession.Feedback> = []
    var tours = 0
    var scan: ScanLocal

    init(scan: ScanLocal) { self.scan = scan }

    func demarrer() {
        let s = ObjectCaptureSession()
        var conf = ObjectCaptureSession.Configuration()
        conf.checkpointDirectory = Store.dossier(scan.id).appendingPathComponent("Checkpoint")
        conf.isOverCaptureEnabled = true
        s.start(imagesDirectory: Store.dossier(scan.id).appendingPathComponent("Images"), configuration: conf)
        session = s
        etat = s.state
        Task { for await e in s.stateUpdates { self.etat = e } }
        Task { for await f in s.feedbackUpdates { self.retours = f } }
        // filet : l'état peut changer avant l'abonnement (bloqué sur « initializing ») ; on relit aussi la session
        Task {
            while let cur = self.session, !annule {
                if self.cle(cur.state) != self.cle { self.etat = cur.state }
                try? await Task.sleep(for: .milliseconds(300))
            }
        }
    }
    var annule = false

    /// Clé comparable de l'état (CaptureState porte une erreur, non Equatable).
    var cle: String { cle(etat) }
    func cle(_ etat: ObjectCaptureSession.CaptureState) -> String {
        switch etat { case .initializing: "init"; case .ready: "ready"; case .detecting: "detect"; case .capturing: "capture"; case .finishing: "finish"; case .completed: "done"; case .failed: "failed"; @unknown default: "autre" }
    }

    func arreter() { annule = true; session?.cancel(); session = nil }
}

struct VueCapture: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var fermer
    @State var capture: Capture
    @State private var reconstruction = false

    var body: some View {
        ZStack {
            if let s = capture.session {
                ObjectCaptureView(session: s).ignoresSafeArea()
            } else {
                Color.black.ignoresSafeArea()
            }
            VStack {
                HStack {
                    Button { capture.arreter(); store.supprimer(capture.scan); fermer() } label: { Ico("x", 20).padding(10).background(.ultraThinMaterial, in: Circle()) }
                    Spacer()
                    if capture.tours > 0 { Text("Tour \(capture.tours + 1)").font(.footnote.weight(.semibold)).padding(.horizontal, 10).padding(.vertical, 6).background(.ultraThinMaterial, in: Capsule()) }
                }.padding()
                Spacer()
                if let t = texteRetour { Text(t).font(.callout).padding(10).background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10)) }
                commandes.padding(.bottom, 30)
            }
        }
        .onAppear { capture.demarrer() }
        .onChange(of: capture.session?.userCompletedScanPass ?? false) { _, fini in if fini { capture.tours += 1 } }
        .onChange(of: capture.cle) { _, _ in
            if case .completed = capture.etat { reconstruire() }
            if case .failed(let err) = capture.etat, !capture.annule { var s = capture.scan; s.etat = .erreur; s.erreur = err.localizedDescription; store.maj(s); fermer() }
        }
        .fullScreenCover(isPresented: $reconstruction) { VueReconstruction(scan: capture.scan) { fermer() } }
        .statusBarHidden()
    }

    @ViewBuilder var commandes: some View {
        switch capture.etat {
        case .ready:
            gros("Viser l'objet", "scan-line") { _ = capture.session?.startDetecting() }
        case .detecting:
            HStack(spacing: 12) {
                petit("Recommencer", "refresh-cw") { capture.session?.resetDetection() }
                gros("Commencer la capture", "check") { capture.session?.startCapturing() }
            }
        case .capturing:
            if capture.session?.userCompletedScanPass == true {
                VStack(spacing: 10) {
                    Text("Tour terminé. Retourne l'objet pour scanner le dessous, ou termine.").font(.callout).multilineTextAlignment(.center).padding(.horizontal)
                    HStack(spacing: 12) {
                        petit("Objet retourné", "rotate-3d") { capture.session?.beginNewScanPassAfterFlip() }
                        petit("Même position", "refresh-cw") { capture.session?.beginNewScanPass() }
                    }
                    gros("Terminer et reconstruire", "box") { capture.session?.finish() }
                }
            } else {
                petit("Terminer maintenant", "box") { capture.session?.finish() }
            }
        case .finishing:
            ProgressView("Finalisation…").padding().background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
        default:
            ProgressView().padding().background(.ultraThinMaterial, in: Circle())
        }
    }

    var texteRetour: String? {
        let r = capture.retours
        if r.contains(.objectTooClose) { return "Trop près de l'objet" }
        if r.contains(.objectTooFar) { return "Trop loin de l'objet" }
        if r.contains(.movingTooFast) { return "Bouge plus lentement" }
        if r.contains(.environmentLowLight) { return "Manque de lumière" }
        if r.contains(.environmentTooDark) { return "Trop sombre" }
        if r.contains(.outOfFieldOfView) { return "Garde l'objet dans le cadre" }
        if case .detecting = capture.etat { return "Ajuste la boîte autour de l'objet" }
        if case .ready = capture.etat { return "Pose l'objet sur une surface dégagée, bien éclairée" }
        return nil
    }

    func gros(_ t: String, _ i: String, _ a: @escaping () -> Void) -> some View {
        Button(action: a) { Label { Text(t) } icon: { Ico(i) }.font(.headline).padding(.horizontal, 20).padding(.vertical, 14) }
            .buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
    }
    func petit(_ t: String, _ i: String, _ a: @escaping () -> Void) -> some View {
        Button(action: a) { Label { Text(t) } icon: { Ico(i, 16) }.padding(.horizontal, 14).padding(.vertical, 10) }
            .buttonStyle(.bordered).buttonBorderShape(.capsule).tint(.white)
    }

    func reconstruire() {
        capture.session = nil // libère la mémoire avant la photogrammétrie
        reconstruction = true
    }
}

/// Reconstruction PhotogrammetrySession sur l'iPhone (détail « reduced », seul disponible sur iOS).
struct VueReconstruction: View {
    @Environment(Store.self) private var store
    let scan: ScanLocal
    let fini: () -> Void
    @State private var fraction = 0.0
    @State private var erreur: String?

    var body: some View {
        VStack(spacing: 20) {
            Spacer()
            Ico(erreur == nil ? "box" : "triangle-alert", 48).foregroundStyle(.tint)
            if let erreur {
                Text("Reconstruction impossible").font(.title3.bold())
                Text(erreur).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                Button("Fermer") { fini() }.buttonStyle(.borderedProminent)
            } else {
                Text("Reconstruction du modèle 3D").font(.title3.bold())
                ProgressView(value: fraction).padding(.horizontal, 40)
                Text("\(Int(fraction * 100)) % · garde l'appli ouverte").font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding()
        .interactiveDismissDisabled()
        .task { await lancer() }
    }

    func lancer() async {
        var s = scan
        s.etat = .reconstruction; store.maj(s)
        UIApplication.shared.isIdleTimerDisabled = true
        defer { UIApplication.shared.isIdleTimerDisabled = false }
        do {
            var conf = PhotogrammetrySession.Configuration()
            conf.checkpointDirectory = Store.dossier(s.id).appendingPathComponent("Checkpoint")
            let ps = try PhotogrammetrySession(input: Store.dossier(s.id).appendingPathComponent("Images"), configuration: conf)
            try ps.process(requests: [.modelFile(url: Store.modele(s.id), detail: .reduced)])
            for try await sortie in ps.outputs {
                switch sortie {
                case .requestProgress(_, let f): fraction = f
                case .requestError(_, let e): throw e
                case .processingCancelled: throw CancellationError()
                case .processingComplete:
                    s.etat = .pret; store.maj(s); store.nettoyer(s.id)
                    if store.configure { Task { await store.envoyer(s) } }
                    fini(); return
                default: break
                }
            }
        } catch {
            s.etat = .erreur; s.erreur = error.localizedDescription; store.maj(s)
            erreur = error.localizedDescription
        }
    }
}
