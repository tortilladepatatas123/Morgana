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
    @State private var offset: CGFloat = 0

    private var overflow: CGFloat { max(textWidth - containerWidth, 0) }
    private var scrolls: Bool { overflow > 1 }

    var body: some View {
        if reduceMotion {
            Text(text)
                .font(font)
                .foregroundStyle(color)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: alignment)
        } else {
            marquee
        }
    }

    private var marquee: some View {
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
            .mask { fadeMask }
            .onPreferenceChange(TextWidthKey.self) { textWidth = $0 }
            .onPreferenceChange(ContainerWidthKey.self) { containerWidth = $0 }
            .task(id: MarqueeKey(text: text, textWidth: Int(textWidth), containerWidth: Int(containerWidth))) { @MainActor in
                await runLoop()
            }
    }

    // MARK: - Edge fades

    private var scrollDistance: CGFloat { overflow + 24 }

    /// The left edge only fades once the text has scrolled (something is clipped on the left)...
    private var fadesLeadingEdge: Bool { scrolls && offset < -1 }
    /// ...and the right one only while there's still text to see on the right. At each end the
    /// fade disappears, so neither the start nor the end of the text is lost.
    private var fadesTrailingEdge: Bool { scrolls && offset > -(scrollDistance - 1) }

    @ViewBuilder
    private var fadeMask: some View {
        if scrolls {
            HStack(spacing: 0) {
                edgeFade(trailing: false, visible: fadesLeadingEdge)
                Rectangle().fill(Color.black)
                edgeFade(trailing: true, visible: fadesTrailingEdge)
            }
        } else {
            Color.black
        }
    }

    /// 16 pt edge: fade if `visible`; otherwise opaque black (the whole text shows).
    /// The opacity change is animated along with the scrolling.
    private func edgeFade(trailing: Bool, visible: Bool) -> some View {
        ZStack {
            LinearGradient(
                colors: trailing ? [Color.black, Color.clear] : [Color.clear, Color.black],
                startPoint: .leading,
                endPoint: .trailing
            )
            Color.black.opacity(visible ? 0 : 1)
        }
        .frame(width: 16)
    }

    @MainActor
    private func runLoop() async {
        offset = 0
        guard scrolls else { return }

        let distance = overflow + 24
        let duration = Double(distance) / speed

        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: UInt64(pause * 1_000_000_000))
            if Task.isCancelled { return }
            withAnimation(.linear(duration: duration)) { offset = -distance }

            try? await Task.sleep(nanoseconds: UInt64((duration + pause) * 1_000_000_000))
            if Task.isCancelled { return }
            withAnimation(.easeInOut(duration: 0.5)) { offset = 0 }

            try? await Task.sleep(nanoseconds: 500_000_000)
        }
    }
}
