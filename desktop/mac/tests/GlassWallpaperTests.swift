import CoreGraphics
import Foundation

@main struct GlassWallpaperTests {
    static func main() {
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
        let source = CGContext(data: nil, width: 160, height: 100, bitsPerComponent: 8,
                               bytesPerRow: 0, space: colorSpace,
                               bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        source.setFillColor(gray: 0, alpha: 1)
        source.fill(CGRect(x: 0, y: 0, width: 160, height: 100))
        source.setFillColor(gray: 1, alpha: 1)
        source.fill(CGRect(x: 80, y: 0, width: 80, height: 100))
        let original = source.makeImage()!
        var loaded: [String] = []
        let wallpaper = GlassWallpaper { theme in
            loaded.append(theme)
            return theme == "missing" ? nil : original
        }
        let canvas = CGSize(width: 160, height: 90)
        precondition(wallpaper.sharp(for: "graphite") == nil && loaded.isEmpty,
                     "Graphite must not load artwork")
        precondition(wallpaper.frosted(for: "sample", canvas: .zero, transparency: 0) == nil,
                     "An unmeasured window must not render a blur")
        precondition(wallpaper.sharp(for: "sample") === original)
        let full = wallpaper.frosted(for: "sample", canvas: canvas, transparency: 0)!
        precondition(full !== original && full.width == original.width && full.height == original.height,
                     "Frosted image must be materialized without resizing the source")
        precondition(wallpaper.frosted(for: "sample", canvas: canvas, transparency: 0) === full,
                     "Repeated draws must reuse the same raster")
        precondition(wallpaper.frosted(for: "sample", canvas: CGSize(width: 160, height: 80), transparency: 0) === full,
                     "An aspect-fill crop at the same scale must only reposition the raster")
        let zoomed = wallpaper.frosted(for: "sample", canvas: CGSize(width: 320, height: 180), transparency: 0)!
        let half = wallpaper.frosted(for: "sample", canvas: canvas, transparency: 50)!
        precondition(half === zoomed, "Half of 16 points at 1x is the same source radius as 16 points at 2x")
        precondition(wallpaper.frosted(for: "sample", canvas: canvas, transparency: 100) === original,
                     "Crystal-clear glass must use the original image without a filter")

        func gray(_ image: CGImage, x: Int) -> UInt8 {
            let dot = image.cropping(to: CGRect(x: x, y: 50, width: 1, height: 1))!
            let ctx = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                space: colorSpace, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            ctx.draw(dot, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return ctx.data!.load(as: UInt8.self)
        }
        precondition(gray(full, x: 68) > gray(half, x: 68) && gray(half, x: 68) > gray(original, x: 68),
                     "Full frost must soften more than half frost without softening the original")
        precondition(gray(full, x: 159) > 250, "Blur must extend edge pixels, not sample a dark or transparent border")
        precondition(loaded == ["sample"], "Scrolling, resizing and adjusting transparency must not decode the JPG again")
        precondition(wallpaper.frosted(for: "missing", canvas: canvas, transparency: 0) == nil,
                     "Do not reuse another theme's pixels when its asset is missing")
        precondition(wallpaper.frosted(for: "missing", canvas: canvas, transparency: 0) == nil && loaded == ["sample", "missing"],
                     "Do not keep reloading a missing asset on telemetry updates")
        precondition(wallpaper.frosted(for: "new", canvas: canvas, transparency: 0) !== full,
                     "Changing the theme must invalidate the blur even at the same radius")
        print("Glass wallpaper cache, radius, pixel dimensions, edges, and theme invalidation passed")
    }
}
