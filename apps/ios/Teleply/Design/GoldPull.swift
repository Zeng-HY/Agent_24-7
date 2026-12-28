import Observation
import CoreGraphics

/// Where the knob of a gold bar stands. The bar writes it many times a second while it is pulled, so only the views that are drawn
/// from it (GoldHaze, GoldGlow) may read it in their bodies, never a page.
@Observable
final class GoldPull {
    /// 0 … 1: under the finger while it is held, else where the chosen level stands.
    var value: CGFloat = 0
    var held = false
    /// How many stops the bar has; from the last but some on it is at its top.
    var stops = 0
    /// A finger lies on the bar, from its first touch on.
    @ObservationIgnored var touched = false
}
