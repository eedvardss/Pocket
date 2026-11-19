import SwiftUI

/// A speedometer: a ring of fine ticks that light up with a gradient as the speed climbs,
/// a needle, an inner arc for upload, and a big counting readout. Values animate smoothly
/// because the view is Animatable (SwiftUI interpolates the speeds frame by frame).
struct SpeedGauge: View, Animatable {
    /// Download in Mbps; the needle and outer ring follow this.
    var primary: Double
    /// Upload in Mbps, shown on the inner arc.
    var secondary: Double
    var hasValue: Bool
    var active: Bool

    var animatableData: AnimatablePair<Double, Double> {
        get { AnimatablePair(primary, secondary) }
        set { primary = newValue.first; secondary = newValue.second }
    }

    /// Labels around the dial; spaced evenly, so the scale is roughly logarithmic.
    static let marks: [Double] = [0, 5, 10, 25, 50, 100, 250, 500, 1000]
    static let startAngle: Double = 150     // degrees, clockwise from east (bottom-left)
    /// Height ÷ width: the dial's open bottom plus room for the readout.
    static let heightRatio: CGFloat = 0.9
    static let sweep: Double = 240

    /// Position of a speed along the dial, 0…1.
    static func fraction(_ mbps: Double) -> Double {
        guard mbps > 0 else { return 0 }
        let segments = Double(marks.count - 1)
        for i in 0..<(marks.count - 1) where mbps < marks[i + 1] {
            let local = (mbps - marks[i]) / (marks[i + 1] - marks[i])
            return (Double(i) + local) / segments
        }
        return 1
    }

    static func angle(_ fraction: Double) -> Angle {
        .degrees(startAngle + sweep * fraction)
    }

    @Environment(\.colorScheme) private var scheme

    private let primaryColors = [Color(hue: 0.52, saturation: 0.85, brightness: 0.95), Color(hue: 0.62, saturation: 0.85, brightness: 1),
                                 Color(hue: 0.72, saturation: 0.7, brightness: 1)]
    private let secondaryColors = [Color(hue: 0.92, saturation: 0.7, brightness: 1), Color(hue: 0.78, saturation: 0.75, brightness: 0.95)]

    var body: some View {
        GeometryReader { geometry in
            let side = min(geometry.size.width, geometry.size.height / Self.heightRatio)
            let radius = side / 2 - 6
            let center = CGPoint(x: geometry.size.width / 2, y: radius + 8)
            ZStack {
                glow(center: center, radius: radius)
                Canvas { context, _ in
                    drawTicks(&context, center: center, radius: radius)
                    drawSecondaryArc(&context, center: center, radius: radius)
                    drawLabels(&context, center: center, radius: radius)
                    drawNeedle(&context, center: center, radius: radius)
                }
                readout
                    .position(x: center.x, y: center.y + radius * 0.52)
            }
        }
        .aspectRatio(1 / Self.heightRatio, contentMode: .fit)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Download speed")
        .accessibilityValue(hasValue ? "\(SpeedFormat.speed(primary).value) \(SpeedFormat.speed(primary).unit)" : "Not measured")
    }

    // MARK: Pieces

    private func glow(center: CGPoint, radius: CGFloat) -> some View {
        let tint = primaryColors[primaryColors.count / 2]
        return Circle()
            .fill(RadialGradient(colors: [tint.opacity(active ? 0.22 : 0.08), tint.opacity(0)], center: .center, startRadius: 0, endRadius: radius))
            .frame(width: radius * 2, height: radius * 2)
            .position(center)
            .blur(radius: 20)
    }

    private var readout: some View {
        let formatted = SpeedFormat.speed(hasValue ? primary : nil)
        return VStack(spacing: -2) {
            Text(hasValue ? formatted.value : "0")
                .font(.system(size: 52, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(hasValue ? .primary : .tertiary)
            HStack(spacing: 4) {
                Image(systemName: "arrow.down")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(LinearGradient(colors: primaryColors, startPoint: .leading, endPoint: .trailing))
                Text(formatted.unit)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func point(_ center: CGPoint, _ radius: CGFloat, _ angle: Angle) -> CGPoint {
        CGPoint(x: center.x + radius * cos(angle.radians), y: center.y + radius * sin(angle.radians))
    }

    /// Interpolates the gradient stops at `t` (0…1).
    private func gradientColor(_ t: Double, _ colors: [Color]) -> Color {
        let resolved = colors.map { NSColor($0).usingColorSpace(.sRGB) ?? .systemBlue }
        let scaled = min(max(t, 0), 1) * Double(resolved.count - 1)
        let i = min(Int(scaled), resolved.count - 2)
        let local = scaled - Double(i)
        return Color(nsColor: resolved[i].blended(withFraction: local, of: resolved[i + 1]) ?? resolved[i])
    }

    private func drawTicks(_ context: inout GraphicsContext, center: CGPoint, radius: CGFloat) {
        let count = 120
        let lit = Self.fraction(primary)
        let unlit = scheme == .dark ? Color.white.opacity(0.10) : Color.black.opacity(0.09)
        for i in 0...count {
            let t = Double(i) / Double(count)
            let major = i % 15 == 0
            let inner = radius * (major ? 0.85 : 0.89)
            let angle = Self.angle(t)
            var path = Path()
            path.move(to: point(center, inner, angle))
            path.addLine(to: point(center, radius, angle))
            let on = hasValue && t <= lit + 0.0001
            context.stroke(path, with: .color(on ? gradientColor(t / max(lit, 0.01), primaryColors) : unlit),
                           style: StrokeStyle(lineWidth: major ? 2 : 1.4, lineCap: .round))
        }
    }

    private func drawSecondaryArc(_ context: inout GraphicsContext, center: CGPoint, radius: CGFloat) {
        let arcRadius = radius * 0.76
        var track = Path()
        track.addArc(center: center, radius: arcRadius, startAngle: Self.angle(0), endAngle: Self.angle(1), clockwise: false)
        context.stroke(track, with: .color((scheme == .dark ? Color.white : .black).opacity(0.06)), style: StrokeStyle(lineWidth: 4, lineCap: .round))
        let fraction = Self.fraction(secondary)
        guard hasValue, fraction > 0.002 else { return }
        var arc = Path()
        arc.addArc(center: center, radius: arcRadius, startAngle: Self.angle(0), endAngle: Self.angle(fraction), clockwise: false)
        let start = point(center, arcRadius, Self.angle(0)), end = point(center, arcRadius, Self.angle(fraction))
        context.stroke(arc, with: .linearGradient(Gradient(colors: secondaryColors), startPoint: start, endPoint: end),
                       style: StrokeStyle(lineWidth: 4, lineCap: .round))
    }

    private func drawLabels(_ context: inout GraphicsContext, center: CGPoint, radius: CGFloat) {
        for (index, mark) in Self.marks.enumerated() {
            let t = Double(index) / Double(Self.marks.count - 1)
            let label = mark >= 1000 ? "1G" : String(Int(mark))
            let text = Text(label).font(.system(size: 10.5, weight: .medium, design: .rounded)).foregroundStyle(.tertiary)
            context.draw(text, at: point(center, radius * 0.64, Self.angle(t)))
        }
    }

    private func drawNeedle(_ context: inout GraphicsContext, center: CGPoint, radius: CGFloat) {
        let angle = Self.angle(hasValue ? Self.fraction(primary) : 0)
        // Short enough to stay inside the scale labels, so it never covers them.
        let tip = point(center, radius * 0.52, angle)
        let normal = Angle(radians: angle.radians + .pi / 2)
        let baseLeft = point(center, 5, normal)
        let baseRight = point(center, -5, normal)
        var needle = Path()
        needle.move(to: baseLeft)
        needle.addLine(to: tip)
        needle.addLine(to: baseRight)
        needle.closeSubpath()
        let needleColor: Color = scheme == .dark ? .white : Color(white: 0.15)
        var glowing = context
        glowing.addFilter(.shadow(color: primaryColors.last!.opacity(active ? 0.7 : 0.25), radius: 8))
        glowing.fill(needle, with: .linearGradient(Gradient(colors: [needleColor.opacity(0.35), needleColor]), startPoint: center, endPoint: tip))
        let hub = Path(ellipseIn: CGRect(x: center.x - 8, y: center.y - 8, width: 16, height: 16))
        context.fill(hub, with: .color(scheme == .dark ? Color(white: 0.16) : .white))
        context.stroke(hub, with: .color(needleColor.opacity(0.6)), lineWidth: 1.5)
        context.fill(Path(ellipseIn: CGRect(x: center.x - 3, y: center.y - 3, width: 6, height: 6)), with: .color(needleColor))
    }
}
