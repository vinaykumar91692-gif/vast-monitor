import CoreImage
import ImageIO

/// Holds only the current theme and its last frosted raster. Every glass surface in a window
/// samples that raster instead of running its own full-wallpaper filter during compositing.
final class GlassWallpaper {
    private let load: (String) -> CGImage?
    private var theme: String?
    private var original: CGImage?
    private var blurred: (radius: CGFloat, image: CGImage)?
    // Work in display-referred sRGB like the former SwiftUI image blur. Linear-light
    // averaging would make the bright wallpaper highlights bleed through the dark glass.
    private lazy var context = CIContext(options: [
        .workingColorSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
        .cacheIntermediates: false
    ])

    init(load: @escaping (String) -> CGImage? = GlassWallpaper.loadArtwork) {
        self.load = load
    }

    func sharp(for theme: String) -> CGImage? {
        if theme != self.theme {
            self.theme = theme
            original = theme == "graphite" ? nil : load(theme)
            blurred = nil
        }
        return original
    }

    func frosted(for theme: String, canvas: CGSize, transparency: Double) -> CGImage? {
        guard canvas.width > 0, canvas.height > 0, let original = sharp(for: theme) else { return nil }
        // Convert the original 0–16 pt blur to source pixels using the same aspect-fill scale
        // as the clear background. The crop and scroll offset don't affect the filter.
        let scale = max(canvas.width / CGFloat(original.width), canvas.height / CGFloat(original.height))
        let radius = 16 * (1 - min(100, max(0, transparency)) / 100) / scale
        guard radius > 0 else { return original }
        if let blurred, blurred.radius == radius { return blurred.image }

        let source = CIImage(cgImage: original)
        let image = source.clampedToExtent().applyingGaussianBlur(sigma: radius)
        guard let raster = context.createCGImage(image, from: source.extent) else { return original }
        blurred = (radius, raster)
        return raster
    }

    private static func loadArtwork(_ theme: String) -> CGImage? {
        guard let url = Bundle.main.url(forResource: theme, withExtension: "jpg", subdirectory: "bg"),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }
}
