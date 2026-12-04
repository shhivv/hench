import SwiftUI

/// How things move in Hench's window: quick and quiet, as in Apple's own apps. What moves springs into place in about a
/// quarter of a second without overshooting; what only changes in place crossfades. With Reduce Motion nothing moves:
/// changes fade instead.
enum Motion {
    /// Movement: rows making room, cards coming and going.
    static let spring = Animation.spring(response: 0.3, dampingFraction: 0.9)
    /// Changes in place, and every change with Reduce Motion.
    static let fade = Animation.easeOut(duration: 0.2)
    /// Hover, and letting go of a button: barely there.
    static let quick = Animation.easeOut(duration: 0.12)
    /// A newer picture of a window taking the place of the last.
    static let picture = Animation.easeInOut(duration: 0.25)
}

extension View {
    /// Animates what changes here when `value` does.
    func moves(with value: some Equatable) -> some View {
        modifier(Moves(value: value, within: 0))
    }

    /// Animates what changes here when `value` does, within one piece of work: switching to another piece of work
    /// shows it as it is.
    func moves(with value: some Equatable, within id: some Equatable) -> some View {
        modifier(Moves(value: value, within: id))
    }

    /// Comes in with a fade and a small move into place from `edge`, and goes with a fade.
    func arrives(from edge: VerticalEdge = .top) -> some View {
        modifier(Arrives(edge: edge))
    }

    /// Takes the place of what was there, as a checkmark does a spinner's: it pops in as the last one shrinks away.
    func swaps() -> some View {
        modifier(Swaps())
    }

    /// A symbol that changes in place, replaced the way the system replaces symbols.
    func replacesSymbol() -> some View {
        modifier(ReplacesSymbol())
    }
}

extension WorkRecord {
    /// What changes the words shown about it: a new step, Hench starting to speak, or how it ended. Not each word
    /// streaming in: crossfading those would only blur them.
    var wordsChange: String { "\(state) \(current?.id ?? "") \(note == nil)" }
}

private struct Moves<Value: Equatable, ID: Equatable>: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let value: Value
    let within: ID

    func body(content: Content) -> some View {
        content
            .transaction(value: within) { $0.animation = nil }
            .animation(reduceMotion ? Motion.fade : Motion.spring, value: value)
    }
}

private struct Arrives: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let edge: VerticalEdge

    func body(content: Content) -> some View {
        content.transition(reduceMotion ? .opacity : .asymmetric(
            insertion: .opacity.combined(with: .offset(y: edge == .top ? -6 : 6)),
            removal: .opacity
        ))
    }
}

private struct Swaps: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.transition(reduceMotion ? .opacity : .scale(scale: 0.5).combined(with: .opacity))
    }
}

private struct ReplacesSymbol: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        if reduceMotion {
            content.contentTransition(.opacity)
        } else {
            content.contentTransition(.symbolEffect(.replace))
        }
    }
}
