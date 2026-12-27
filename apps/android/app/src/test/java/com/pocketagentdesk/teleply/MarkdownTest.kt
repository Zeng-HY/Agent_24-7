package com.pocketagentdesk.teleply
import org.junit.Test
import org.junit.Assert.*
import org.commonmark.node.*
import org.commonmark.ext.gfm.tables.TableBlock
class MarkdownTest {
    @Test fun markdownSplitsBlockAndInlineMathWithoutBreakingLinksOrQuotes() {
        val source = "**粗体 \$x$** [链接](https://example.com) `\$z\$`\n\n$$\\int_0^1 x\\,dx$$\n\n> \\(a+b\\)\n\n```\n\$y$\n```"
        val extracted = extractMath(source)
        val nodes = children(answerDocument(extracted.text))
        val color = androidx.compose.ui.graphics.Color.Black
        val ink = MdInk(color,color,color)
        fun parts(node: Node) = paragraphPieces(node,ink,null,emptyList(),extracted.slots)
        val words = parts(nodes.first()).single() as ParagraphPiece.Words
        assertEquals("粗体 \$x$ 链接 \$z$",words.text.text)
        assertEquals("x",words.inlineMath.values.single().tex)
        assertTrue(words.text.spanStyles.any { it.item.fontWeight == androidx.compose.ui.text.font.FontWeight.Bold && it.end >= 6 })
        assertEquals(1, words.text.getLinkAnnotations(0,words.text.length).size)
        assertEquals("\\int_0^1 x\\,dx",(parts(nodes[1]).single() as ParagraphPiece.BlockMath).slot.tex)
        val body = parts((nodes[2] as BlockQuote).firstChild).single() as ParagraphPiece.Words
        assertEquals("a+b",body.inlineMath.values.single().tex)
        assertEquals("\$y$\n",(nodes[3] as FencedCodeBlock).literal)
        val reader = paragraphPieces(answerDocument(source).firstChild,ink,null,emptyList()).single() as ParagraphPiece.Words
        assertTrue(reader.inlineMath.isEmpty())
    }

    @Test fun mathInTablesAndListsKeepsItsContainer() {
        val extracted = extractMath("| A | B |\n|---|---|\n| \$|x|$ | $\$x^2$$ |\n\n- \\[y=2\\]")
        val (table, list) = children(answerDocument(extracted.text))
        val color = androidx.compose.ui.graphics.Color.Black
        val ink = MdInk(color,color,color)
        fun piece(node: Node) = paragraphPieces(node, ink, null, emptyList(), extracted.slots, expandImages = false).single()
        val cells = children(table.lastChild.firstChild)
        assertEquals(2, cells.size)
        assertEquals("|x|", (piece(cells[0]) as ParagraphPiece.Words).inlineMath.values.single().tex)
        assertEquals("x^2", (piece(cells[1]) as ParagraphPiece.BlockMath).slot.tex)
        assertEquals("y=2", (piece(list.firstChild.firstChild) as ParagraphPiece.BlockMath).slot.tex)
    }

    @Test fun mathOnEitherSideOfAPictureKeepsOriginalLinksAndRawText() {
        val source = "TPMATHSLOT0END \$a$ ![图](plots/x.png) [链接](https://example.org/TPMATHSLOT0END) \$b$"
        val extracted = extractMath(source)
        val color = androidx.compose.ui.graphics.Color.Black
        val parts = paragraphPieces(answerDocument(extracted.text).firstChild, MdInk(color,color,color), null, emptyList(), extracted.slots)
        val left = parts[0] as ParagraphPiece.Words
        val right = parts[2] as ParagraphPiece.Words
        assertEquals("TPMATHSLOT0END \$a$ ", left.text.text)
        assertEquals("a", left.inlineMath.values.single().tex)
        assertEquals("plots/x.png", (parts[1] as ParagraphPiece.Resource).source)
        assertEquals("b", right.inlineMath.values.single().tex)
        val link = right.text.getLinkAnnotations(0, right.text.length).single().item as androidx.compose.ui.text.LinkAnnotation.Url
        assertEquals("https://example.org/TPMATHSLOT0END", link.url)
    }

    @Test fun parsesNativeBlocksWithoutChangingSource() {
        val source="# 标题\n\n段落 **加粗** [链接](https://example.com)\n\n- 项目\n\n> 引用\n\n```kotlin\na  b\n```\n\n| A | B |\n|---|---|\n|中|文|"
        val nodes=children(markdownDocument(source))
        assertTrue(nodes.any { it is Heading });assertTrue(nodes.any { it is BulletList });assertTrue(nodes.any { it is BlockQuote });assertTrue(nodes.any { it is TableBlock })
        assertEquals("a  b\n",(nodes.first { it is FencedCodeBlock } as FencedCodeBlock).literal)
    }
    @Test fun linksCannotInvokeLocalOrExecutableSchemes() {
        listOf("javascript:alert(1)","file:///etc/passwd","intent://test","https://name:secret@example.com","data:text/html,a").forEach { assertFalse(safeWebLink(it)) }
        assertTrue(safeWebLink("https://developer.android.com/"))
    }
    @Test fun duplicateTextNeverRemovesDifferentIds() {
        val old=listOf(Message("a","user","same"),Message("b","user","same"))
        assertEquals(2,mergeMessages(old,listOf(Message("b","user","updated")),false).size)
    }
}
