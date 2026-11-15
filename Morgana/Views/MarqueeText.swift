import SwiftUI

private struct TextWidthKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

private struct ContainerWidthKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

private struct MarqueeKey: Equatable {
    let text: String
    let textWidth: Int
    let containerWidth: Int
}

/// Single-line text that, if it doesn't fit, scrolls like a continuous ticker: always to
/// the left, with a second copy of the text coming in from the right as the first one leaves
/// on the left (no back and forth). If it fits, it stays still with the requested alignment.
/// With "Reduce Motion" on, it's truncated with an ellipsis.
///
/// The position and the edge fades are computed on every frame from the time
/// (with `TimelineView`), so the fade depends on how far the text has actually moved.
struct MarqueeText: View {
    let text: String
    var font: Font = .body
    var color: Color = .primary
    var alignment: Alignment = .leading
    /// Speed in points per second.
    var speed: Double = 40
    /// Pause, in seconds, every time the text returns to its starting position (0 = no pause).
    var pause: Double = 1.5
    /// Animation frames per second. 30 is enough in lists and saves battery.
    var fps: Double = 30

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var textWidth: CGFloat = 0
    @State private var containerWidth: CGFloat = 0
    @State private var startDate = Date()

    /// Gap between the end of the text and the start of its copy.
    private let gap: CGFloat = 40
    /// Width of the faded area at each edge.
    private let fadeWidth: CGFloat = 16
    /// Points the text must scroll for an edge fade to reach 100%.
    private let fadeRamp: Double = 10

    private var scrolls: Bool { textWidth - containerWidth > 1 }
    /// Distance to travel for the copy to take the first one's place.
    private var loopDistance: Double { Double(textWidth + gap) }

    var body: some View {
        if reduceMotion {
            Text(text)
                .font(font)
                .foregroundStyle(color)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: alignment)
        } else {
            TimelineView(.animation(minimumInterval: 1 / max(fps, 1), paused: !scrolls)) { timeline in
                let frame = scrollFrame(at: timeline.date)
                content(offset: frame.offset, leading: frame.leading)
            }
            .task(id: MarqueeKey(text: text, textWidth: Int(textWidth), containerWidth: Int(containerWidth))) { @MainActor in
                startDate = Date()
            }
        }
    }

    // MARK: - Content

    private func label(color: Color) -> some View {
        Text(text)
            .font(font)
            .foregroundStyle(color)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
    }

    private func content(offset: CGFloat, leading: Double) -> some View {
        // The invisible text sets the height and adapts to the available width (never overflows it).
        // The visible texts go in an overlay: they can be wider without altering the layout.
        Text(text)
            .font(font)
            .lineLimit(1)
            .opacity(0)
            .accessibilityHidden(true)
            .frame(maxWidth: .infinity, alignment: alignment)
            .background(
                GeometryReader { proxy in
                    Color.clear.preference(key: ContainerWidthKey.self, value: proxy.size.width)
                }
            )
            .overlay(alignment: scrolls ? .leading : alignment) {
                HStack(spacing: gap) {
                    label(color: color)
                        .background(
                            GeometryReader { proxy in
                                Color.clear.preference(key: TextWidthKey.self, value: proxy.size.width)
                            }
                        )
                    if scrolls {
                        label(color: color)
                            .accessibilityHidden(true)
                    }
                }
                .offset(x: scrolls ? offset : 0)
            }
            .clipped()
            .mask { fadeMask(leading: leading) }
            .onPreferenceChange(TextWidthKey.self) { textWidth = $0 }
            .onPreferenceChange(ContainerWidthKey.self) { containerWidth = $0 }
    }

    // MARK: - Motion

    /// Offset and strength (0...1) of the left fade at a given instant.
    /// Cycle: pause with the text in place → continuous travel until the copy takes its place.
    private func scrollFrame(at date: Date) -> (offset: CGFloat, leading: Double) {
        guard scrolls else { return (0, 0) }

        let travel = loopDistance / speed
        let cycle = pause + travel
        let t = max(date.timeIntervalSince(startDate), 0).truncatingRemainder(dividingBy: cycle)

        let moved = t < pause ? 0 : (t - pause) * speed
        // Clipped on the left while moving; the fade rises at the start and falls on arrival.
        let leading = min(min(moved, loopDistance - moved) / fadeRamp, 1)
        return (CGFloat(-moved), max(leading, 0))
    }

    // MARK: - Edge fades

    @ViewBuilder
    private func fadeMask(leading: Double) -> some View {
        if scrolls {
            HStack(spacing: 0) {
                edgeFade(isTrailing: false, strength: leading)
                Rectangle().fill(Color.black)
                // On the right the text is always clipped, so its fade is fixed.
                edgeFade(isTrailing: true, strength: 1)
            }
        } else {
            Color.black
        }
    }

    /// Faded edge: with `strength` 0 it's opaque black (the whole text shows); with 1, full fade.
    private func edgeFade(isTrailing: Bool, strength: Double) -> some View {
        ZStack {
            LinearGradient(
                colors: isTrailing ? [Color.black, Color.clear] : [Color.clear, Color.black],
                startPoint: .leading,
                endPoint: .trailing
            )
            Color.black.opacity(1 - strength)
        }
        .frame(width: fadeWidth)
    }
}
