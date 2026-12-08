import SwiftUI

// The hero instrument. One geometry, three readings:
//   .arc     — 270° arc with ticks and labels (the default cockpit dial)
//   .ring    — full circle, minimal, no labels (quiet mode)
//   .digital — no dial at all: large number over a thin progress bar
//
// The gauge never owns glass. It sits on the content layer; the floating
// controls underneath are the only glass on the screen.

enum VeluraGaugeStyle: String, CaseIterable, Identifiable {
    case arc
    case ring
    case digital

    var id: String { rawValue }

    var title: String {
        switch self {
        case .arc: "Arc"
        case .ring: "Ring"
        case .digital: "Digital"
        }
    }
}

struct VeluraGauge: View {
    let speed: Double
    let maximum: Double
    let unit: String
    let style: VeluraGaugeStyle
    let isOverspeed: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The readout is the one element that must grow with the system size.
    @ScaledMetric(relativeTo: .largeTitle) private var numberScale: CGFloat = 1
    @State private var appeared = false

    private var progress: Double {
        guard maximum > 0 else { return 0 }
        return min(max(speed / maximum, 0), 1)
    }

    private var tint: Color {
        isOverspeed ? SpeedometerStyle.warning : SpeedometerStyle.accent
    }

    private var shade: Color {
        isOverspeed ? SpeedometerStyle.warning : SpeedometerStyle.mint
    }

    private var gaugeAnimation: Animation? {
        reduceMotion ? VeluraMotion.reduced : .smooth(duration: 0.3)
    }

    private var entranceAnimation: Animation {
        reduceMotion ? VeluraMotion.reduced : VeluraMotion.gaugeEntrance
    }

    private var readoutAnimation: Animation? {
        reduceMotion ? VeluraMotion.reduced : .smooth(duration: 0.28)
    }

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            ZStack {
                switch style {
                case .arc:
                    arcGauge(size: size)
                case .ring:
                    ringGauge(size: size)
                case .digital:
                    digitalGauge(size: size)
                }
            }
            .frame(width: size.width, height: size.height)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Current speed")
        .accessibilityValue("\(Int(speed.rounded())) \(unit)")
        .onAppear {
            withAnimation(entranceAnimation) {
                appeared = true
            }
        }
    }

    // MARK: - Arc

    private func arcGauge(size: CGSize) -> some View {
        let lineWidth = max(10, min(size.width, size.height) * 0.042)
        let center = CGPoint(x: size.width / 2, y: size.height * 0.52)
        let radius = min(size.width * 0.43, size.height * 0.44)

        return ZStack {
            ForEach(0...10, id: \.self) { index in
                tick(index: index, center: center, radius: radius, lineWidth: lineWidth)
            }

            arcPath(center: center, radius: radius, fraction: 1)
                .stroke(
                    SpeedometerStyle.foreground.opacity(0.30),
                    style: StrokeStyle(lineWidth: lineWidth, lineCap: .round)
                )

            arcPath(center: center, radius: radius, fraction: appeared ? progress : 0)
                .stroke(
                    AngularGradient(
                        colors: [tint.opacity(0.55), tint, shade],
                        center: .center,
                        startAngle: .degrees(135),
                        endAngle: .degrees(405)
                    ),
                    style: StrokeStyle(lineWidth: lineWidth, lineCap: .round)
                )
                .shadow(color: tint.opacity(0.32), radius: lineWidth * 0.8)
                .animation(gaugeAnimation, value: progress)

            Circle()
                .fill(tint)
                .frame(width: lineWidth * 1.05, height: lineWidth * 1.05)
                .position(point(
                    center: center,
                    radius: radius,
                    angle: .degrees(135 + 270 * (appeared ? progress : 0))
                ))
                .shadow(color: tint.opacity(0.5), radius: lineWidth * 0.9)
                .opacity(progress > 0 ? 1 : 0)
                .animation(gaugeAnimation, value: progress)

            ForEach(labelValues, id: \.self) { value in
                label(value: value, center: center, radius: radius, lineWidth: lineWidth)
            }

            readout(size: size, numberSize: min(size.width * 0.32, 126 * numberScale))
                .position(x: center.x, y: center.y + radius * 0.02)
        }
    }

    private func tick(index: Int, center: CGPoint, radius: CGFloat, lineWidth: CGFloat) -> some View {
        let angle = Angle.degrees(135 + 27 * Double(index))
        let isMajor = index % 5 == 0
        let outer = point(center: center, radius: radius + lineWidth * 0.95, angle: angle)
        let inner = point(
            center: center,
            radius: radius + lineWidth * 0.95 - (isMajor ? lineWidth * 0.9 : lineWidth * 0.5),
            angle: angle
        )

        return Path { path in
            path.move(to: outer)
            path.addLine(to: inner)
        }
        .stroke(
            SpeedometerStyle.foreground.opacity(isMajor ? 0.7 : 0.40),
            style: StrokeStyle(lineWidth: 1, lineCap: .round)
        )
    }

    private func label(value: Double, center: CGPoint, radius: CGFloat, lineWidth: CGFloat) -> some View {
        let fraction = maximum > 0 ? value / maximum : 0
        let angle = Angle.degrees(135 + 270 * fraction)
        let inset = value >= maximum ? lineWidth * 2.0 : lineWidth * 1.35
        let position = point(center: center, radius: radius - inset, angle: angle)

        return Text("\(Int(value.rounded()))")
            .font(.system(size: 12, weight: .medium))
            .monospacedDigit()
            .foregroundStyle(SpeedometerStyle.foreground.opacity(0.72))
            .opacity(appeared ? 1 : 0)
            .scaleEffect((appeared || reduceMotion) ? 1 : 0.92)
            .position(position)
    }

    /// Labels land on values a driver reads at a glance: 0/10/20/30/40/50 rather than
    /// 0/13/25/38/50. The step is the smallest round increment that divides the range
    /// into five or six stops.
    private var labelValues: [Double] {
        guard maximum > 0 else { return [0] }
        let candidates: [Double] = [5, 10, 20, 25, 40, 50, 60, 80, 100]
        let step = candidates.first {
            $0 >= maximum / 5 && maximum.truncatingRemainder(dividingBy: $0) == 0
        } ?? maximum / 5

        var values: [Double] = []
        var value = 0.0
        while value <= maximum + 0.001 {
            if value > 0 { values.append(value) }
            value += step
        }
        return values
    }

    // MARK: - Ring

    private func ringGauge(size: CGSize) -> some View {
        let lineWidth = max(7, min(size.width, size.height) * 0.026)
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let radius = min(size.width, size.height) * 0.4

        return ZStack {
            Circle()
                .stroke(SpeedometerStyle.foreground.opacity(0.30), lineWidth: lineWidth)
                .frame(width: radius * 2, height: radius * 2)
                .position(center)

            Circle()
                .trim(from: 0, to: appeared ? progress : 0)
                .stroke(
                    AngularGradient(
                        colors: [tint.opacity(0.55), tint, shade],
                        center: .center,
                        startAngle: .degrees(-90),
                        endAngle: .degrees(270)
                    ),
                    style: StrokeStyle(lineWidth: lineWidth, lineCap: .round)
                )
                .rotationEffect(.degrees(-90))
                .frame(width: radius * 2, height: radius * 2)
                .position(center)
                .shadow(color: tint.opacity(0.3), radius: lineWidth)
                .animation(gaugeAnimation, value: progress)

            Circle()
                .fill(tint)
                .frame(width: lineWidth * 1.05, height: lineWidth * 1.05)
                .position(point(
                    center: center,
                    radius: radius,
                    angle: .degrees(-90 + 360 * (appeared ? progress : 0))
                ))
                .shadow(color: tint.opacity(0.5), radius: lineWidth * 0.9)
                .opacity(progress > 0 ? 1 : 0)
                .animation(gaugeAnimation, value: progress)

            readout(size: size, numberSize: min(size.width * 0.3, 120 * numberScale))
                .position(center)
        }
    }

    // MARK: - Digital

    private func digitalGauge(size: CGSize) -> some View {
        VStack(spacing: 10) {
            readout(size: size, numberSize: min(size.width * 0.4, 148 * numberScale))

            GeometryReader { bar in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(SpeedometerStyle.foreground.opacity(0.08))
                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: [tint.opacity(0.6), tint, shade],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .frame(width: max(bar.size.width * (appeared ? progress : 0), (appeared && progress > 0) ? 10 : 0))
                        .shadow(color: tint.opacity(0.3), radius: 8)
                        .animation(gaugeAnimation, value: progress)
                }
            }
            .frame(height: 8)
            .frame(maxWidth: min(size.width * 0.72, 320))
        }
        .frame(width: size.width, height: size.height)
    }

    // MARK: - Shared

    private func readout(size: CGSize, numberSize: CGFloat) -> some View {
        VStack(spacing: -2) {
            Text("\(Int(speed.rounded()))")
                .font(.system(size: numberSize, weight: .semibold, design: .default).monospacedDigit())
                .tracking(-numberSize * 0.035)
                .foregroundStyle(isOverspeed ? tint : SpeedometerStyle.foreground)
                .contentTransition(reduceMotion ? .opacity : .numericText(value: speed))
                .animation(readoutAnimation, value: speed)
                .lineLimit(1)
                .minimumScaleFactor(0.55)

            Text(unit)
                .font(.system(size: max(12, numberSize * 0.15), weight: .medium, design: .default))
                .foregroundStyle(SpeedometerStyle.secondary)
        }
        .opacity(appeared ? 1 : 0)
        .scaleEffect((appeared || reduceMotion) ? 1 : 0.94)
    }

    private func arcPath(center: CGPoint, radius: CGFloat, fraction: Double) -> Path {
        Path { path in
            path.addArc(
                center: center,
                radius: radius,
                startAngle: .degrees(135),
                endAngle: .degrees(135 + 270 * fraction),
                clockwise: false
            )
        }
    }

    private func point(center: CGPoint, radius: CGFloat, angle: Angle) -> CGPoint {
        CGPoint(
            x: center.x + radius * cos(angle.radians),
            y: center.y + radius * sin(angle.radians)
        )
    }
}
