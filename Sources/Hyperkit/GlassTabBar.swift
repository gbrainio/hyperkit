import SwiftUI

/// The floating glass tab bar — a native *rendering* of the server's
/// `data-shell-tabs` nav (design doc §2), in the platform's own Liquid
/// Glass: the bar is glass, the lit tab wears a glass lens, and a thumb
/// can drag the lens along the bar and let go on a tab. Selection comes from the web's own aria
/// state; taps and drops activate the underlying anchors.
public struct GlassTabBar: View {
    public var tabs: [ShellTab]
    /// Folded to a pill showing only the lit tab, while a person reads;
    /// a tap on it unfolds (the container decides, from the page's scroll).
    public var minimized: Bool
    /// The width the bar may take, when the container knows it: the tabs
    /// share it once they would not fit at their own size. nil is a bar
    /// composed by hand, at its natural width.
    public var available: CGFloat?
    public var onActivate: (String) -> Void
    /// The shell's one face (ShellConfiguration.fontFamily), from the
    /// environment the stack sets at its root.
    @Environment(\.shellConfiguration) private var type
    /// Where the thumb has dragged the lens, as a tab index with a
    /// fraction, or nil when nobody is dragging.
    @GestureState private var dragging: CGFloat? = nil

    public init(
        tabs: [ShellTab], minimized: Bool = false, available: CGFloat? = nil,
        onActivate: @escaping (String) -> Void
    ) {
        self.tabs = tabs
        self.minimized = minimized
        self.available = available
        self.onActivate = onActivate
    }

    private var shown: [ShellTab] { minimized ? tabs.filter(\.active) : tabs }
    // Roomier than a system tab bar's 49pt: the platform's floating glass
    // bars run taller, with air around the words.
    // A Mac window is wide and its pointer is small: the bar runs larger
    // there, and it is lifted and shadowed by the container.
    #if os(macOS)
    private static let naturalSlot: CGFloat = 108
    private let height: CGFloat = 64
    private let glyph: CGFloat = 24
    private let word: CGFloat = 12
    #else
    // Air between the picture, the word and the lens's edge: the lens
    // hugged the label.
    private static let naturalSlot: CGFloat = 100
    private let height: CGFloat = 66
    private let glyph: CGFloat = 22
    private let word: CGFloat = 11
    #endif
    private static let inset: CGFloat = 5
    private var inset: CGFloat { Self.inset }
    /// Every declared tab's width, folded or not, so the lit tab keeps its
    /// size as the bar folds around it.
    private var slot: CGFloat { Self.slot(tabs: tabs.count, available: available) }

    /// A tab's width: its own, or an equal share of the room there is when
    /// that many would not fit. A document may declare any number of tabs,
    /// and a bar wider than the screen pushes the whole screen off its edge.
    static func slot(tabs count: Int, available: CGFloat?) -> CGFloat {
        guard let available, count > 0 else { return naturalSlot }
        return min(naturalSlot, ((available - 2 * inset) / CGFloat(count)).rounded(.down))
    }


    public var body: some View {
        GlassEffectContainer(spacing: 6) {
            ZStack(alignment: .leading) {
                // The lens: the lit tab's glass, which the thumb can slide.
                if let i = lensIndex {
                    Capsule()
                        .fill(.clear)
                        .frame(width: slot, height: height - 2 * inset)
                        .glassEffect(.regular.interactive(), in: Capsule())
                        .offset(x: inset + i * slot)
                        .animation(dragging == nil ? .snappy(duration: 0.25) : nil, value: i)
                }
                HStack(spacing: 0) {
                    ForEach(shown) { tab in
                        Button {
                            onActivate(tab.id)
                        } label: {
                            VStack(spacing: 5) {
                                Image(systemName: ShellIconMap.symbol(for: tab.icon))
                                    .font(.system(size: glyph, weight: .medium))
                                Text(tab.label)
                                    .font(type.font(size: word, weight: .medium, relativeTo: .caption2))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.8)
                            }
                            .foregroundStyle(tab.active ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                            .frame(width: slot, height: height)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(tab.label)
                        .accessibilityAddTraits(tab.active ? [.isSelected] : [])
                    }
                }
                .padding(.horizontal, inset)
            }
            .glassEffect(.regular, in: Capsule())
            // On a Mac the glass sits on a flat light ground and all but
            // vanished: a hairline and a soft shadow give it an edge.
            #if os(macOS)
            .overlay(Capsule().strokeBorder(.primary.opacity(0.08)))
            .shadow(color: .black.opacity(0.14), radius: 14, y: 6)
            #endif
            // Over the buttons' own taps, or a thumb moving along the bar
            // is a cancelled tap and the lens never slides; a tap that
            // moves under 8pt fails this gesture and reaches the button.
            .highPriorityGesture(drag)
        }
    }

    /// The lens sits on the lit tab, or under the thumb while it drags.
    private var lensIndex: CGFloat? {
        if let dragging { return dragging }
        guard let i = shown.firstIndex(where: \.active) else { return nil }
        return CGFloat(i)
    }

    /// Slide the lens with the thumb; let go on a tab to pick it.
    private var drag: some Gesture {
        DragGesture(minimumDistance: 8)
            .updating($dragging) { value, state, _ in
                guard shown.count > 1 else { return }
                let x = value.location.x - inset - slot / 2
                state = min(max(x / slot, 0), CGFloat(shown.count - 1))
            }
            .onEnded { value in
                guard shown.count > 1 else { return }
                let x = value.location.x - inset - slot / 2
                let i = Int((x / slot).rounded())
                let picked = shown[min(max(i, 0), shown.count - 1)]
                if !picked.active { onActivate(picked.id) }
            }
    }
}
