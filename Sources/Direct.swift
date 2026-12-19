import ARKit
import RealityKit
import SwiftUI

/// Scan « en direct » : reconstruction de surface ARKit (LiDAR), chaque morceau de maillage (ARMeshAnchor) est poussé vers Forme,
/// qui l'affiche en 3D en temps réel ; « Terminer » fait assembler le scan côté Forme.
@MainActor
final class Direct: NSObject, ObservableObject, ARSessionDelegate {
    @Published var sid: String?
    @Published var morceaux = 0
    @Published var faces = 0
    @Published var erreur: String?
    @Published var envoisEnAttente = 0
    let store: Store
    let vue = ARView(frame: .zero, cameraMode: .ar, automaticallyConfigureSession: false)
    private var aEnvoyer: [UUID: ARMeshAnchor] = [:]
    private var facesParAncre: [UUID: Int] = [:]
    private var enVol = Set<UUID>()
    private var derniereEnvoi: [UUID: Date] = [:]
    private var dernierePose = Date.distantPast
    private var minuterie: Timer?

    init(store: Store) { self.store = store; super.init() }

    func demarrer() {
        let conf = ARWorldTrackingConfiguration()
        guard ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh) else { erreur = "LiDAR requis pour le scan en direct"; return }
        conf.sceneReconstruction = .mesh
        conf.environmentTexturing = .none
        vue.debugOptions.insert(.showSceneUnderstanding)
        vue.environment.sceneUnderstanding.options = [.occlusion]
        vue.session.delegate = self
        vue.session.run(conf)
        UIApplication.shared.isIdleTimerDisabled = true
        Task {
            do {
                let r = try await store.requete("scan/v1/direct", methode: "POST", json: ["titre": "Scan en direct du \(Date.now.formatted(date: .abbreviated, time: .shortened))"])
                sid = r["id"] as? String
            } catch { erreur = "Forme injoignable : \(error.localizedDescription)" }
        }
        minuterie = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in Task { @MainActor in self?.pousser() } }
    }

    func arreter() {
        minuterie?.invalidate(); minuterie = nil
        vue.session.pause()
        UIApplication.shared.isIdleTimerDisabled = false
    }

    // ---- ARSessionDelegate (appelé hors du fil principal)
    nonisolated func session(_ session: ARSession, didAdd anchors: [ARAnchor]) { recevoir(anchors) }
    nonisolated func session(_ session: ARSession, didUpdate anchors: [ARAnchor]) { recevoir(anchors) }
    nonisolated func session(_ session: ARSession, didRemove anchors: [ARAnchor]) {
        let ids = anchors.compactMap { ($0 as? ARMeshAnchor)?.identifier }
        Task { @MainActor in for id in ids { self.retirer(id) } }
    }
    nonisolated func session(_ session: ARSession, didUpdate frame: ARFrame) {
        let m = frame.camera.transform
        Task { @MainActor in self.envoyerPose(m) }
    }
    nonisolated private func recevoir(_ anchors: [ARAnchor]) {
        let m = anchors.compactMap { $0 as? ARMeshAnchor }
        guard !m.isEmpty else { return }
        Task { @MainActor in
            for a in m { self.aEnvoyer[a.identifier] = a; self.facesParAncre[a.identifier] = a.geometry.faces.count }
            self.morceaux = self.facesParAncre.count
            self.faces = self.facesParAncre.values.reduce(0, +)
        }
    }

    private func retirer(_ id: UUID) {
        aEnvoyer[id] = nil; facesParAncre[id] = nil; morceaux = facesParAncre.count
        guard let sid else { return }
        Task { try? await store.requete("scan/v1/direct/\(sid)/ancres/\(id.uuidString)", methode: "DELETE") }
    }

    private func envoyerPose(_ m: simd_float4x4) {
        guard let sid, Date.now.timeIntervalSince(dernierePose) > 0.2 else { return }
        dernierePose = .now
        let t = [m.columns.0, m.columns.1, m.columns.2, m.columns.3].flatMap { [$0.x, $0.y, $0.z, $0.w] }.map(Double.init)
        Task { try? await store.requete("scan/v1/direct/\(sid)/pose", methode: "PUT", json: ["m": t]) }
    }

    /// Envoie les morceaux modifiés : au plus 3 en vol, chaque morceau au plus toutes les 0,8 s.
    private func pousser() {
        guard let sid else { return }
        envoisEnAttente = aEnvoyer.count
        for (id, a) in aEnvoyer where enVol.count < 3 && !enVol.contains(id) && Date.now.timeIntervalSince(derniereEnvoi[id] ?? .distantPast) > 0.8 {
            aEnvoyer[id] = nil
            enVol.insert(id); derniereEnvoi[id] = .now
            let corps = Self.encoder(a)
            Task {
                defer { self.enVol.remove(id) }
                do { _ = try await store.requete("scan/v1/direct/\(sid)/ancres/\(id.uuidString)", methode: "PUT", corps: corps) }
                catch { if self.aEnvoyer[id] == nil { self.aEnvoyer[id] = a } } // réessai au tour suivant
            }
        }
    }

    /// 16 float32 (matrice colonne), u32 nb sommets, u32 nb faces, sommets float32×3, faces u32×3.
    nonisolated static func encoder(_ a: ARMeshAnchor) -> Data {
        let g = a.geometry
        var d = Data(capacity: 72 + g.vertices.count * 12 + g.faces.count * 12)
        let t = a.transform
        for c in [t.columns.0, t.columns.1, t.columns.2, t.columns.3] { for x in [c.x, c.y, c.z, c.w] { var v = x; d.append(Data(bytes: &v, count: 4)) } }
        var nv = UInt32(g.vertices.count), nf = UInt32(g.faces.count)
        d.append(Data(bytes: &nv, count: 4)); d.append(Data(bytes: &nf, count: 4))
        let vs = g.vertices, base = vs.buffer.contents()
        for i in 0..<vs.count { d.append(Data(bytes: base.advanced(by: vs.offset + vs.stride * i), count: 12)) }
        let f = g.faces, fb = f.buffer.contents(), n = f.count * f.indexCountPerPrimitive
        if f.bytesPerIndex == 4 { d.append(Data(bytes: fb, count: n * 4)) }
        else { for i in 0..<n { var v = UInt32(fb.advanced(by: i * f.bytesPerIndex).assumingMemoryBound(to: UInt16.self).pointee); d.append(Data(bytes: &v, count: 4)) } }
        return d
    }

    /// Dernier envoi de tous les morceaux, puis assemblage côté Forme.
    func terminer() async -> String? {
        guard let sid else { return nil }
        vue.session.pause()
        for a in (vue.session.currentFrame?.anchors ?? []).compactMap({ $0 as? ARMeshAnchor }) { aEnvoyer[a.identifier] = a }
        for (id, a) in aEnvoyer { _ = try? await store.requete("scan/v1/direct/\(sid)/ancres/\(id.uuidString)", methode: "PUT", corps: Self.encoder(a)) }
        aEnvoyer.removeAll()
        while !enVol.isEmpty { try? await Task.sleep(for: .milliseconds(100)) }
        do { let r = try await store.requete("scan/v1/direct/\(sid)/fin", methode: "POST", json: [:]); arreter(); return r["scan"] as? String }
        catch { erreur = error.localizedDescription; return nil }
    }

    func annuler() {
        arreter()
        if let sid { Task { _ = try? await store.requete("scan/v1/direct/\(sid)", methode: "DELETE") } }
    }
}

struct ARVue: UIViewRepresentable {
    let vue: ARView
    func makeUIView(context: Context) -> ARView { vue }
    func updateUIView(_ uiView: ARView, context: Context) {}
}

struct VueDirect: View {
    @Environment(\.dismiss) private var fermer
    @StateObject var direct: Direct
    init(store: Store) { _direct = StateObject(wrappedValue: Direct(store: store)) }
    @State private var fin = false

    var body: some View {
        ZStack {
            ARVue(vue: direct.vue).ignoresSafeArea()
            VStack {
                HStack {
                    Button { direct.annuler(); fermer() } label: { Ico("x", 20).padding(10).background(.ultraThinMaterial, in: Circle()) }
                    Spacer()
                    HStack(spacing: 6) {
                        Circle().fill(direct.sid == nil ? Color.orange : Color.red).frame(width: 8, height: 8)
                        Text(direct.sid == nil ? "Connexion…" : "En direct dans Forme").font(.footnote.weight(.semibold))
                    }.padding(.horizontal, 10).padding(.vertical, 6).background(.ultraThinMaterial, in: Capsule())
                }.padding()
                Spacer()
                if let e = direct.erreur { Text(e).font(.callout).padding(10).background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10)) }
                Text("\(direct.morceaux) morceaux · \(direct.faces.formatted()) faces").font(.footnote).padding(8).background(.ultraThinMaterial, in: Capsule())
                Button {
                    fin = true
                    Task { let id = await direct.terminer(); fin = false; if id != nil { direct.store.message = "Scan envoyé dans Forme › Scans"; fermer() } }
                } label: {
                    Label { Text(fin ? "Assemblage…" : "Terminer") } icon: { Ico("check") }.font(.headline).padding(.horizontal, 24).padding(.vertical, 14)
                }
                .buttonStyle(.borderedProminent).buttonBorderShape(.capsule).disabled(fin || direct.sid == nil || direct.morceaux == 0)
                .padding(.bottom, 30)
            }
        }
        .onAppear { direct.demarrer() }
        .onDisappear { direct.arreter() }
        .statusBarHidden()
    }
}
