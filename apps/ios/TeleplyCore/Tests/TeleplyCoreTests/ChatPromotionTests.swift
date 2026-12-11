import Testing
import TeleplyModel

struct ChatPromotionTests {
    private func row(_ id: String, _ updated: Int64) -> Chat {
        var row = Chat(id: id, title: id)
        row.app = "codex"
        row.updated = updated
        return row
    }

    private var rows: [Chat] { [row("a", 2000), row("b", 1000), row("c", 500)] }
    private var moved: ChatPromotion {
        ChatPromotion(app: "codex", id: "c", stamp: 3000, before: 500, created: nil, expires: 4000)
    }

    @Test func promotedRowsMovesOnlyThatRowUnderUpdatedSort() {
        let result = promotedRows(rows, moved, sort: "updated", insert: false)
        #expect(result == [row("c", 3000), row("a", 2000), row("b", 1000)])
    }

    @Test func promotedRowsKeepsPlaceUnderCreatedSort() {
        let result = promotedRows(rows, moved, sort: "created", insert: false)
        #expect(result == [row("a", 2000), row("b", 1000), row("c", 3000)])
    }

    @Test func promotedRowsInsertsNewRowOnlyWhenAllowed() {
        let made = ChatPromotion(app: "codex", id: "n", stamp: 3000, before: nil, created: row("n", 0), expires: 4000)
        for sort in ["updated", "created"] {
            #expect(promotedRows(rows, made, sort: sort, insert: true) == [row("n", 3000)] + rows)
            #expect(promotedRows(rows, made, sort: sort, insert: false) == rows)
        }
    }

    @Test func promotionCaughtUpNeedsANewerRowOrTheNewRow() {
        var promotion = moved
        promotion.before = nil
        #expect(!promotionCaughtUp(promotion, page: [row("a", 2000)]))
        #expect(promotionCaughtUp(promotion, page: rows))
        promotion.before = 1000
        #expect(!promotionCaughtUp(promotion, page: [row("c", 1000)]))
        #expect(promotionCaughtUp(promotion, page: [row("c", 1001)]))
    }
}
