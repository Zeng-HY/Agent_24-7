import SwiftUI

/// The dust that rises from the gold bar of the main page and is gone before it reaches the words of the model row. As wide as the
/// page and 240 high; the bar's top edge is 221 below its own, so its bottom edge lies 95 above that of the input box.
struct GoldHaze: View {
    let pull: GoldPull
    /// The width of the page.
    let width: CGFloat
    /// The words of the model row, in the space of this view.
    let words: [CGRect]
    /// Where the rows above end, in the space of this view: on a low screen the dust rises less.
    let low: CGFloat

    var body: some View {
        Color.clear.allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// The faint warm light under the bar. As wide as the page and 300 high, its bottom edge level with that of the input box; the light
/// reaches a little beyond its frame.
struct GoldGlow: View {
    let pull: GoldPull
    /// The width of the page.
    let width: CGFloat

    var body: some View {
        Color.clear.allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// 模型: two stars. Not a system symbol.
struct StarsIcon: View {
    var size: CGFloat = 21

    var body: some View {
        Image(systemName: "sparkles").frame(width: size, height: size).accessibilityHidden(true)
    }
}

/// A project that is unfolded. The system has no open folder.
struct OpenedFolderIcon: View {
    var size: CGFloat = 22

    var body: some View {
        Image(systemName: "folder").frame(width: size, height: size).accessibilityHidden(true)
    }
}
