import SwiftUI

/// Reuse the shadow of the opaque card outline instead of casting a dynamic shadow
/// from the full composited subtree whenever a chart, number or tooltip updates.
@MainActor enum PanelShadow {
    static let cornerRadius: CGFloat = 20
    static let margin: CGFloat = 60
    static let scale: CGFloat = 2
    private static let cap = margin + cornerRadius + 5
    private static let caps = EdgeInsets(top: cap, leading: cap, bottom: cap, trailing: cap)
    private static let darkImage = make(opacity: 0.22)
    private static let lightImage = make(opacity: 0.07)

    static func raster(dark: Bool) -> CGImage? { dark ? darkImage : lightImage }

    @ViewBuilder static func backdrop(dark: Bool) -> some View {
        if let image = raster(dark: dark) {
            // Preserve the soft corners and edge falloff; stretch only the straight sections.
            Image(decorative: image, scale: scale)
                .resizable(capInsets: caps)
                .padding(-margin)
                .allowsHitTesting(false)
        } else {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(.black)
                .shadow(color: .black.opacity(dark ? 0.22 : 0.07), radius: 18, y: 8)
                .allowsHitTesting(false)
        }
    }

    private static func make(opacity: Double) -> CGImage? {
        let renderer = ImageRenderer(content:
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(.black)
                .frame(width: 100, height: 100)
                .shadow(color: .black.opacity(opacity), radius: 18, y: 8)
                .padding(margin)
        )
        renderer.scale = scale
        return renderer.cgImage
    }
}
