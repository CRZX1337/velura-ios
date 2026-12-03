import SwiftUI

enum VeluraMotion {
    static let selection = Animation.spring(response: 0.34, dampingFraction: 0.84)
    static let morph = Animation.spring(response: 0.42, dampingFraction: 0.86)
    static let content = Animation.spring(response: 0.44, dampingFraction: 0.9)
    static let stateChange = Animation.smooth(duration: 0.26)
    static let tabChange = Animation.smooth(duration: 0.28)
    static let gauge = Animation.smooth(duration: 0.36)
    static let gaugeEntrance = Animation.smooth(duration: 0.8)
    static let ambient = Animation.smooth(duration: 0.65)
    static let press = Animation.spring(response: 0.22, dampingFraction: 0.82)

    /// Calm Reduce Motion substitute: a short crossfade, never a scale, slide
    /// or parallax. Used by both helpers below so every existing call site
    /// inherits it without per-view branching.
    static let reduced = Animation.smooth(duration: 0.18)

    static func animation(_ animation: Animation, reduceMotion: Bool) -> Animation? {
        reduceMotion ? reduced : animation
    }

    static func transition(_ transition: AnyTransition, reduceMotion: Bool) -> AnyTransition {
        reduceMotion ? .opacity : transition
    }

    /// Stagger delays stay under ~200 ms total; long lists reuse the last step
    /// instead of accumulating a delay per row.
    static func stagger(_ index: Int, step: Double = 0.03, cap: Double = 0.16) -> Double {
        min(Double(max(index, 0)) * step, cap)
    }
}

/// One-shot settle-in for rows and detail content. `fades` is false on glass
/// controls: a partially transparent glass ancestor collapses the material's
/// refraction, so chrome reveals with movement only.
struct VeluraRevealModifier: ViewModifier {
    let index: Int
    let appeared: Bool
    let reduceMotion: Bool
    var fades: Bool = true

    func body(content: Content) -> some View {
        content
            .opacity(fades ? (appeared ? 1 : 0) : 1)
            .offset(y: (appeared || reduceMotion) ? 0 : 6)
            .animation(
                VeluraMotion.animation(
                    VeluraMotion.content.delay(VeluraMotion.stagger(index)),
                    reduceMotion: reduceMotion
                ),
                value: appeared
            )
    }
}

extension View {
    func veluraReveal(
        index: Int,
        appeared: Bool,
        reduceMotion: Bool,
        fades: Bool = true
    ) -> some View {
        modifier(
            VeluraRevealModifier(
                index: index,
                appeared: appeared,
                reduceMotion: reduceMotion,
                fades: fades
            )
        )
    }
}
