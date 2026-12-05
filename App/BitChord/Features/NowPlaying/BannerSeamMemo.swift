import SwiftUI
import Theming

/// The mesh backdrop re-read from what the banner shows (`ArtworkMesh.matchingBanner`), remembered
/// until the mesh, the cover or the banner's size changes: the player's body runs far more often
/// than any of them does.
@MainActor
final class BannerSeamMemo {
    private var key: (mesh: ArtworkMesh, image: ObjectIdentifier, size: CGSize)?
    private var value: ArtworkMesh?

    /// `mesh` with its seam row matched to `image` filling a banner of `bannerSize`; `mesh` itself
    /// when there is no cover to read or no banner.
    func mesh(_ mesh: ArtworkMesh?, image: UIImage?, bannerSize: CGSize) -> ArtworkMesh? {
        guard let mesh, let image, let cgImage = image.cgImage,
              bannerSize.width > 0, bannerSize.height > 0 else { return mesh }
        if let key, key.mesh == mesh, key.image == ObjectIdentifier(image), key.size == bannerSize { return value }
        let matched = ArtworkPixels(image: cgImage, fittingLongestSide: ArtworkMesh.decodePixels)
            .map { mesh.matchingBanner(pixels: $0, frame: bannerSize) } ?? mesh
        key = (mesh, ObjectIdentifier(image), bannerSize)
        value = matched
        return matched
    }
}
