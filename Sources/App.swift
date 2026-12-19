import SwiftUI

@main
struct FormeScanApp: App {
    @State private var store = Store()
    var body: some Scene {
        WindowGroup {
            Accueil()
                .environment(store)
                .tint(Color(red: 0.30, green: 0.64, blue: 1.0))
                .onOpenURL { store.ouvrir($0) }
        }
    }
}

/// Icône Lucide (catalogue Lucide.xcassets, rendu en modèle).
struct Ico: View {
    let nom: String
    var taille: CGFloat = 18
    init(_ nom: String, _ taille: CGFloat = 18) { self.nom = nom; self.taille = taille }
    var body: some View {
        Image(nom).renderingMode(.template).resizable().scaledToFit().frame(width: taille, height: taille)
    }
}
