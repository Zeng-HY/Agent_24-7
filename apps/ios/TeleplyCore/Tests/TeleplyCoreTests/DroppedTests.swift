import Testing
import TeleplyModel

struct DroppedTests {
    @Test func fileSelection() {
        #expect(isDroppedFile(suggestedName: "报告", isFolder: false, hasNonTextData: false))
        #expect(isDroppedFile(suggestedName: nil, isFolder: false, hasNonTextData: true))
        #expect(!isDroppedFile(suggestedName: nil, isFolder: false, hasNonTextData: false))
        #expect(!isDroppedFile(suggestedName: "项目", isFolder: true, hasNonTextData: true))
    }

    @Test func fileNamesAndLimit() {
        #expect(droppedName("报告", fileName: "abc.pdf") == "报告.pdf")
        #expect(droppedName("报告.pdf", fileName: "x.PDF") == "报告.pdf")
        #expect(droppedName(nil, fileName: "IMG_1.HEIC") == "IMG_1.HEIC")
        #expect(droppedName("a/b:c", fileName: "x.txt") == "a_b_c.txt")
        #expect(dropMost == 10)
    }
}
