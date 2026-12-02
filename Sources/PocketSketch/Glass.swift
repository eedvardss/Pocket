import SwiftUI

/// Pocket's glass for toolbars floating over a window's own content (the Sketch canvas, a Blackout page):
/// a blur of what's under it, a near-opaque tint, a hairline rim lit from the top, and a soft shadow drawn
/// only outside the shape so nothing bleeds through. The same tint and rim as Pocket's Spotlight panels.
public struct PocketGlass<S: SwiftUI.Shape>: ViewModifier {
    var shape: S
    @Environment(\.colorScheme) private var scheme

    public func body(content: Content) -> some View {
        let dark = scheme == .dark
        return content
            .background {
                shape.fill(.ultraThinMaterial)
                    .overlay(shape.fill(LinearGradient(colors: dark ? [.black.opacity(0.62), .black.opacity(0.42)]
                                                                     : [.white.opacity(0.72), .white.opacity(0.58)],
                                                       startPoint: .top, endPoint: .bottom)))
            }
            .background {
                ZStack {
                    shape.fill(.black).shadow(color: .black.opacity(dark ? 0.40 : 0.14), radius: 10, y: 4)
                    shape.fill(.black).shadow(color: .black.opacity(dark ? 0.35 : 0.10), radius: 3, y: 1)
                }
                .mask {
                    Rectangle()
                        .padding(-60)
                        .overlay(shape.fill(.black).blendMode(.destinationOut))
                        .compositingGroup()
                }
                .allowsHitTesting(false)
            }
            .overlay {
                shape.stroke(LinearGradient(
                    colors: dark ? [.white.opacity(0.32), .white.opacity(0.09), .white.opacity(0.18)]
                                 : [.white.opacity(0.95), .black.opacity(0.07), .black.opacity(0.12)],
                    startPoint: .top, endPoint: .bottom), lineWidth: 1)
                    .allowsHitTesting(false)
            }
    }
}

public extension View {
    func pocketGlass<S: SwiftUI.Shape>(in shape: S) -> some View {
        modifier(PocketGlass(shape: shape))
    }
}
