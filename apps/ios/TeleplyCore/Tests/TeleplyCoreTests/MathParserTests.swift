import Foundation
import Testing
@testable import TeleplyModel

struct MathParserTests {
    @Test func sharedMathCasesMatchWebRules() {
        func check(_ source: String, _ slots: [MathSlot], _ blocks: [MarkdownBlock]) {
            let extracted = extractMath(source)
            #expect(extracted.slots == slots)
            var expected = source
            for (index, slot) in slots.enumerated() {
                let token = "TPMATHSLOT\(index)END"
                expected = expected.replacingOccurrences(of: slot.raw, with: slot.block ? "\n\n\(token)\n\n" : token)
            }
            #expect(extracted.text == expected)
            #expect(MarkdownReader.blocks(source) == blocks)
        }
        func inline(_ tex: String, _ raw: String) -> MathSlot {
            MathSlot(tex: tex, display: false, block: false, raw: raw)
        }
        func display(_ source: String, _ tex: String) {
            check(source, [MathSlot(tex: tex, display: true, block: true, raw: source)], [.math(tex: tex, raw: source)])
        }
        func plain(_ source: String, rendered: String? = nil) {
            check(source, [], [.paragraph([InlineRun(rendered ?? source)])])
        }

        check("质能方程 $E=mc^2$ 很有名", [inline("E=mc^2", "$E=mc^2$")], [
            .paragraph([InlineRun("质能方程 "), InlineRun("$E=mc^2$", math: "E=mc^2"), InlineRun(" 很有名")])
        ])
        display(#"$$\int_0^1 x\,dx$$"#, #"\int_0^1 x\,dx"#)
        display(#"\[a^2+b^2=c^2\]"#, "a^2+b^2=c^2")
        check(#"其中 \(x>0\) 成立"#, [inline("x>0", #"\(x>0\)"#)], [
            .paragraph([InlineRun("其中 "), InlineRun(#"\(x>0\)"#, math: "x>0"), InlineRun(" 成立")])
        ])
        plain("一共 $5 和 $10")
        plain("价格 $1,000.50")
        check("行内代码 `$x$` 不认", [], [.paragraph([InlineRun("行内代码 "), InlineRun("$x$", code: true), InlineRun(" 不认")])])
        check("```\n$$y$$\n```", [], [.code(language: "", text: "$$y$$\n")])
        plain("只有一个 $ 符号")
        display("$$\na=b\n$$", "a=b")
        check("前 $a$ 中 $b$ 后", [inline("a", "$a$"), inline("b", "$b$")], [
            .paragraph([InlineRun("前 "), InlineRun("$a$", math: "a"), InlineRun(" 中 "), InlineRun("$b$", math: "b"), InlineRun(" 后")])
        ])
        plain(#"\$5 转义"#, rendered: "$5 转义")
        plain("$$ $$")
        check("**粗体 $x$**", [inline("x", "$x$")], [.paragraph([InlineRun("粗体 ", bold: true), InlineRun("$x$", bold: true, math: "x")])])
        check("**价格 $5**", [], [.paragraph([InlineRun("价格 $5", bold: true)])])
        check("> $$x+1=2$$", [MathSlot(tex: "x+1=2", display: true, block: false, raw: "$$x+1=2$$")],
              [.quote([.math(tex: "x+1=2", raw: "$$x+1=2$$")])])
        plain(#"\[a+b 未闭合"#)
        plain(#"\(a+b 未闭合"#)
    }

    @Test func mathDisabledLeavesRawText() {
        let source = "质能方程 $E=mc^2$"
        #expect(MarkdownReader.answerBlocks(source, files: nil, math: false) == [.paragraph([InlineRun(source)])])
    }

    @Test func mathPreservesRawTextForPlainAndSkipsFileTextLinking() throws {
        let source = "公式 $x+1$"
        let blocks = MarkdownReader.blocks(source)
        guard case .paragraph(let runs) = try #require(blocks.first) else {
            Issue.record("Expected a paragraph")
            return
        }
        #expect(runs.plain == source)
        #expect(linkingFileTexts(runs, files: [FileRef(id: "sample", texts: ["x+1"])]) == runs)
        #expect(MarkdownReader.blocks("> [!NOTE]\n> " + source) == [.callout(.note, blocks)])
        #expect(MarkdownReader.blocks("[$x$](https://example.org)") == [
            .paragraph([InlineRun("$x$", link: "https://example.org")])
        ])
    }
}
