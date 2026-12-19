# Forme Scan

Appli iOS (iPhone Pro avec LiDAR, iOS 17 ou plus) : scan 3D d'objets avec Object Capture (RealityKit), reconstruction sur l'iPhone, envoi du USDZ dans **Forme › Scans** (forme.lamas.one), qui le convertit en GLB texturé et en STL imprimable.

- Appairage : Forme › Scans › « Appairer l'iPhone » (lien `formescan://config?url=…&jeton=…`).
- API : `POST /scan/v1/scans?titre=&appareil=` (corps USDZ, `Authorization: Bearer <jeton>`), `GET /scan/v1/ping`.
- Build : GitHub Actions (XcodeGen, IPA non signé, SideStore re-signe), source SideStore publiée sur la release `latest`.
