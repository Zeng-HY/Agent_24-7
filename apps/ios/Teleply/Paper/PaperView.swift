import SwiftUI
import TeleplyModel

/// The sheet of paper in front of a thing (docs/ios-desk/design.md §2.4): what came out of it, so that it is known without
/// reading, and the mark of the assistant that did it on its corner. It draws only what it is given.
struct PaperView: View {
    enum Size {
        /// In a row of the first page: a box of 48 × 56.
        case row
        /// In 全部: 64 × 68.
        case tile
        /// Beside a title: 34 × 40.
        case title
    }

    let face: PaperFace
    /// The thing's name: the colour of a sheet with nothing but a character on it comes from it.
    let name: String
    let app: String
    var size = Size.row
    /// Finished and not looked at yet: a blue dot.
    var fresh = false
    /// Several conversations belong to it: a second sheet looks out behind.
    var stacked = false
    /// The small picture of a picture (AppModel.desk.picture): a conversation's key and the file's number.
    var picture: (String, Int) async -> Data? = { _, _ in nil }

    var body: some View { EmptyView() }
}
