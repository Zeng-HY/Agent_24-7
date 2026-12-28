import SwiftUI

/// The dust that rises from the gold bar of the main page and is gone before it reaches the words of the model row.
struct GoldHaze: View {
    let pull: GoldPull
    /// The width of the page.
    let width: CGFloat
    /// The words of the model row, in the space of this view.
    let words: [CGRect]

    var body: some View {
        Color.clear.allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// The faint warm light under the bar.
struct GoldGlow: View {
    let pull: GoldPull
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
