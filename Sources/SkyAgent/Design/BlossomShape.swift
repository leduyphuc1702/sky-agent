import SwiftUI

/// Original SkyAgent mark geometry: a soft circular orb with a play cutout.
/// `SkyAgentMark.svg` carries the same outline; this vector fallback keeps the
/// mark crisp when the bundled resource is unavailable.
struct SkyAgentBlossomShape: InsettableShape {
    var insetAmount: CGFloat = 0

    func path(in rect: CGRect) -> Path {
        let target = rect.insetBy(dx: insetAmount, dy: insetAmount)
        return Path(ellipseIn: target)
    }

    func inset(by amount: CGFloat) -> SkyAgentBlossomShape {
        var copy = self
        copy.insetAmount += amount
        return copy
    }
}

/// Play cutout at the heart of the SkyAgent mark.
struct SkyAgentCutoutShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX + rect.width * 0.38,
                              y: rect.minY + rect.height * 0.30))
        path.addLine(to: CGPoint(x: rect.minX + rect.width * 0.72,
                                 y: rect.minY + rect.height * 0.50))
        path.addLine(to: CGPoint(x: rect.minX + rect.width * 0.38,
                                 y: rect.minY + rect.height * 0.70))
        path.closeSubpath()
        return path
    }
}

/// Combined outer + cutout path for even-odd filling.
struct SkyAgentMarkShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = SkyAgentBlossomShape().path(in: rect)
        path.addPath(SkyAgentCutoutShape().path(in: rect))
        return path
    }
}

/// Brand mark from the bundled SVG; falls back to the vector outline.
struct BrandMarkView: View {
    var size: CGFloat
    var tint: Color = .skyAccent

    var body: some View {
        Group {
            if let nsImage = SkyResources.markImage() {
                Image(nsImage: nsImage)
                    .renderingMode(.template)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .foregroundStyle(tint)
            } else {
                SkyAgentMarkShape()
                    .fill(tint, style: FillStyle(eoFill: true))
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
