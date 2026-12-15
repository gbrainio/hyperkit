import SwiftUI

/// What a screen shows while its page is on its way and nothing of it can
/// be seen: nothing at first, so a quick answer shows only the page; after
/// a beat, the platform's own indicator, so a slow one never reads as a
/// blank screen; and after a while, a line saying the page is still
/// coming. It shows only while something really is on its way (`waiting`)
/// and goes the moment it is not.
struct SlowLoad: View {
    /// A page is on its way and none of it is in view.
    let waiting: Bool

    /// How long a blank goes unremarked: past this a person reads it as
    /// stuck rather than quick.
    static let beat: Duration = .milliseconds(700)
    /// How long before the indicator says, in words, that it is still coming.
    static let long: Duration = .seconds(6)

    enum Stage: Equatable { case quiet, indicator, words }

    /// What is shown, `elapsed` into a wait.
    static func stage(after elapsed: Duration) -> Stage {
        elapsed >= long ? .words : elapsed >= beat ? .indicator : .quiet
    }

    @State private var stage: Stage = .quiet

    var body: some View {
        ZStack {
            if waiting, stage != .quiet {
                VStack(spacing: 12) {
                    ProgressView()
                    if stage == .words {
                        Text("Still loading. The connection may be slow.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .transition(.opacity)
                    }
                }
                .padding(24)
                .transition(.opacity)
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Loading")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(false)
        .animation(.easeOut(duration: 0.2), value: stage)
        .animation(.easeOut(duration: 0.2), value: waiting)
        .task(id: waiting) {
            stage = .quiet
            guard waiting else { return }
            try? await Task.sleep(for: Self.beat)
            guard !Task.isCancelled else { return }
            stage = .indicator
            try? await Task.sleep(for: Self.long - Self.beat)
            guard !Task.isCancelled else { return }
            stage = .words
        }
    }
}
