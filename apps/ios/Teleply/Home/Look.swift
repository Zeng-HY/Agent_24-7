import SwiftUI
import UIKit

/// The new look's colours and measures (docs/ios-desk/design.md §2). Black is what works, white paper is what is done, orange is
/// only for what waits for the person, blue only for what is finished and not looked at yet.
enum Look {
    // MARK: Colours

    /// Behind the first page and 全部.
    static let desk = pair(0xF0F0F3, 0x1A1A1D)
    static let ink = pair(0x1D1D1F, 0xF0F0F2)
    /// The sentence of a thing nobody looked at yet.
    static let ink2 = pair(0x505358, 0xBCBEC4)
    /// The second line of a row, times, headings. (Palette.muted is too faint on [desk].)
    static let dim = pair(0x64676D, 0x9DA0A7)
    /// The part of a capsule that is still to be done.
    static let track = pair(0xDFE0E6, 0x35353A)
    /// What is touched on [desk].
    static let press = pair(0xE4E5EA, 0x29292C)
    static let line = pair(0xDCDDE2, 0x3A3A3F)
    /// What lies on [desk] and is not black: a chip, the 状态 · 谁 · 项目 switch, a menu.
    static let float = pair(0xFFFFFF, 0x2C2C30)
    /// Behind the person's own words in a conversation, whose page is white, or black in the dark look and while it works.
    static let mine = pair(0xF1F2F4, 0x27272C)

    /// The black things: capsules, the bar, the card with the words.
    static let black = Color(red: 0, green: 0, blue: 0)
    static let onBlack = solid(0xF5F5F6)
    static let onBlackDim = solid(0xB3B5BB)
    /// A button on black, and the one that is touched or chosen.
    static let button = solid(0x2E2E33)
    static let buttonHeld = solid(0x3C3C42)
    /// Black on a dark page needs an edge to be seen; on a light one it has none.
    static let blackEdge = dynamic(.clear, UIColor(white: 1, alpha: 0.2))

    /// The ring of what waits for the person. As the colour of words on a light ground it is too faint: [askInk].
    static let ask = solid(0xFF8F35)
    static let askInk = pair(0xAD4F08, 0xFF8F35)
    static let fresh = pair(0x2C6BD3, 0x82B2FF)
    /// A dangerous answer on black.
    static let danger = solid(0xFF8A80)
    /// Over everything while something is held.
    static let shade = Color(.sRGB, red: 18 / 255, green: 20 / 255, blue: 26 / 255, opacity: 0.46)

    /// An assistant's own colour on black.
    static func markOnBlack(_ app: String) -> Color {
        switch app {
        case "claude": return solid(0xEC8D6C)
        case "deepseek": return solid(0x8EA0FF)
        case "codex": return .white
        case "antigravity": return solid(0x7FB0FF)
        default: return Palette.tint(app)
        }
    }

    /// On a paper's corner and on a light disc, which stay white in the dark look too.
    static func markOnWhite(_ app: String) -> Color {
        switch app {
        case "claude": return solid(0xD97757)
        case "deepseek": return solid(0x4D6BFE)
        case "codex": return solid(0x111111)
        case "antigravity": return solid(0x3F7EE8)
        default: return Palette.tint(app)
        }
    }

    // MARK: Measures

    /// Left and right of capsules, bar and cards.
    static let side: CGFloat = 14
    static let capsule: CGFloat = 48
    static let capsuleGap: CGFloat = 8
    static let barRow: CGFloat = 56
    static let barRadius: CGFloat = 28
    static let rowRadius: CGFloat = 22
    /// How long a finger rests before it is a hold, and how far it may wander meanwhile.
    static let holdTime: TimeInterval = 0.33
    /// The same on words one reads, where a thumb often rests while the eyes are still at it.
    static let readTime: TimeInterval = 0.5
    static let holdSlack: CGFloat = 10

    // MARK: Motion

    /// What changes its place on the page.
    static let move = Animation.spring(response: 0.38, dampingFraction: 0.86)
    /// What grows out of the bar or goes back into it.
    static let grow = Animation.spring(response: 0.32, dampingFraction: 0.88)

    nonisolated static func pair(_ light: UInt32, _ dark: UInt32) -> Color { dynamic(UIColor(rgb: light), UIColor(rgb: dark)) }

    nonisolated static func solid(_ rgb: UInt32) -> Color { Color(uiColor: UIColor(rgb: rgb)) }

    /// Asked by the system from whatever thread draws, so nothing here belongs to the main one.
    nonisolated private static func dynamic(_ light: UIColor, _ dark: UIColor) -> Color {
        Color(uiColor: UIColor(dynamicProvider: { @Sendable traits in traits.userInterfaceStyle == .dark ? dark : light }))
    }
}

private extension UIColor {
    nonisolated convenience init(rgb: UInt32) {
        self.init(red: CGFloat((rgb >> 16) & 0xFF) / 255, green: CGFloat((rgb >> 8) & 0xFF) / 255, blue: CGFloat(rgb & 0xFF) / 255, alpha: 1)
    }
}

extension EnvironmentValues {
    /// The window shows the new look (RootView decides; design.md §1).
    @Entry var newLook = false
    /// The first page stands beside the open conversation (iPad). Then its bar speaks for everything but that conversation, and
    /// the bar of the conversation only for this one.
    @Entry var homeBeside = false
    /// The phone's own light or dark, on a page that is black while it works (design.md §7.3); nil: the page looks like the rest.
    /// What opens over such a page keeps it ([View.phoneLook]).
    @Entry var phoneScheme: ColorScheme? = nil
}

extension View {
    /// Around the content of a sheet or a popover that opens over a black page. [scheme]: `phoneScheme`, read where it opens.
    func phoneLook(_ scheme: ColorScheme?) -> some View {
        transformEnvironment(\.colorScheme) { current in if let scheme { current = scheme } }
    }
}
