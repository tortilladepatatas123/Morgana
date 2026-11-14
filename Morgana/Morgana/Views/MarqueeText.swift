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

/// Single-line text that, if it doesn't fit, scrolls side to side instead of
/// being truncated with an ellipsis. If it fits, it stays still with the requested alignment.
/// With "Reduce Motion" on, it goes back to truncating with an ellipsis.
///
/// The position and the edge fades are computed on every frame from the time
/// (with `TimelineView`), not with SwiftUI animations. That way each edge's fade depends
/// on how far the text has actually moved: it appears as soon as scrolling starts and
/// disappears when it reaches the end, without losing any letter.
struct MarqueeText: View {
    let text: String
    var font: Font = .body
    var color: Color = .primary
    var alignment: Alignment = .leading
    /// Speed in points per second.
    var speed: Double = 35
    /// Pause at each end, in seconds.
    var pause: Double = 1.6

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var textWidth: CGFloat = 0
    @State private var containerWidth: CGFloat = 0
    @State private var startDate = Date()

    private let returnDuration = 0.5
    /// Width of the faded area at each edge.
    private let fadeWidth: CGFloat = 16
    /// Points the text must scroll for an edge fade to reach 100%.
    private let fadeRamp: Double = 10

    private var overflow: CGFloat { max(textWidth - containerWidth, 0) }
    private var scrolls: Bool { overflow > 1 }
    /// Total travel: the overflow plus a margin so the end doesn't stick to the edge.
    private var scrollDistance: Double { Double(overflow) + 24 }

    var body: some View {
        if reduceMotion {
            Text(text)
                .font(font)
                .foregroundStyle(color)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: alignment)
        } else {
            TimelineView(.animation(paused: !scrolls)) { timeline in
                let frame = scrollFrame(at: timeline.date)
                content(offset: frame.offset, leading: frame.leading, trailing: frame.trailing)
            }
            .task(id: MarqueeKey(text: text, textWidth: Int(textWidth), containerWidth: Int(containerWidth))) { @MainActor in
                startDate = Date()
            }
        }
    }

    // MARK: - Content

    private func content(offset: CGFloat, leading: Double, trailing: Double) -> some View {
        // The invisible text sets the height and adapts to the available width (never overflows it).
        // The visible text goes in an overlay: it can be wider without altering the layout.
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
                Text(text)
                    .font(font)
                    .foregroundStyle(color)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .background(
                        GeometryReader { proxy in
                            Color.clear.preference(key: TextWidthKey.self, value: proxy.size.width)
                        }
                    )
                    .offset(x: scrolls ? offset : 0)
            }
            .clipped()
            .mask { fadeMask(leading: leading, trailing: trailing) }
            .onPreferenceChange(TextWidthKey.self) { textWidth = $0 }
            .onPreferenceChange(ContainerWidthKey.self) { containerWidth = $0 }
    }

    // MARK: - Motion

    /// Offset and strength (0...1) of each edge's fade at a given instant.
    /// Cycle: pause → linear travel → pause → smooth return to the start.
    private func scrollFrame(at date: Date) -> (offset: CGFloat, leading: Double, trailing: Double) {
        guard scrolls else { return (0, 0, 0) }

        let travel = scrollDistance / speed
        let cycle = pause + travel + pause + returnDuration
        let t = max(date.timeIntervalSince(startDate), 0).truncatingRemainder(dividingBy: cycle)

        let progress: Double
        if t < pause {
            progress = 0
        } else if t < pause + travel {
            progress = (t - pause) / travel
        } else if t < 2 * pause + travel {
            progress = 1
        } else {
            let r = (t - 2 * pause - travel) / returnDuration
            progress = 1 - r * r * (3 - 2 * r)
        }

        let moved = progress * scrollDistance
        let remaining = scrollDistance - moved
        return (
            CGFloat(-moved),
            min(moved / fadeRamp, 1),       // something is clipped on the left: rises as soon as it moves
            min(remaining / fadeRamp, 1)    // something is clipped on the right: falls on reaching the end
        )
    }

    // MARK: - Edge fades

    @ViewBuilder
    private func fadeMask(leading: Double, trailing: Double) -> some View {
        if scrolls {
            HStack(spacing: 0) {
                edgeFade(isTrailing: false, strength: leading)
                Rectangle().fill(Color.black)
                edgeFade(isTrailing: true, strength: trailing)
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
