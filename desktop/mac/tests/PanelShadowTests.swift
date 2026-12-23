import CoreGraphics
import SwiftUI

@main struct PanelShadowTests {
    @MainActor static func main() {
        let dark = PanelShadow.raster(dark: true)!
        let light = PanelShadow.raster(dark: false)!
        precondition(dark === PanelShadow.raster(dark: true), "All dark cards must reuse the same raster")
        precondition(light === PanelShadow.raster(dark: false), "All light cards must reuse the same raster")
        precondition(dark.width == light.width && dark.height == light.height)
        precondition(dark.width > 2 * Int(PanelShadow.margin * PanelShadow.scale),
                     "The raster needs room for the opaque card and transparent shadow margins")

        func alpha(_ image: CGImage, x: Int, y: Int) -> UInt8 {
            let dot = image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1))!
            let context = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                    space: CGColorSpaceCreateDeviceRGB(),
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            context.clear(CGRect(x: 0, y: 0, width: 1, height: 1))
            context.draw(dot, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return context.data!.load(fromByteOffset: 3, as: UInt8.self)
        }
        let x = dark.width / 2
        let upperEdge = Int(PanelShadow.margin * PanelShadow.scale)
        let below = dark.height - upperEdge + Int(4 * PanelShadow.scale)
        let above = upperEdge - Int(4 * PanelShadow.scale)
        precondition(alpha(dark, x: x, y: dark.height / 2) == 255)
        precondition(alpha(dark, x: 0, y: 0) == 0 && alpha(light, x: x, y: 0) == 0,
                     "Shadow must not introduce an opaque rectangle or clipped edge")
        let darkBelow = alpha(dark, x: x, y: below)
        let lightBelow = alpha(light, x: x, y: below)
        precondition(darkBelow > lightBelow && lightBelow > 0,
                     "Artwork must keep both appearances’ soft shadow and distinct strengths")
        precondition(darkBelow > alpha(dark, x: x, y: above), "Preserve the downward shadow offset")
        print("Shared panel shadow pixels, appearance strengths, and offset passed")
    }
}
