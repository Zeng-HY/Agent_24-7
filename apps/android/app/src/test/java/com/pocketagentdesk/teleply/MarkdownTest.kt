package com.pocketagentdesk.teleply
import org.junit.Test
import org.junit.Assert.*
import org.commonmark.node.*
import org.commonmark.ext.gfm.tables.TableBlock
class MarkdownTest {
    @Test fun markdownSplitsBlockAndInlineMathWithoutBreakingLinksOrCallouts() {
        val source = "**粗体 \$x$** [链接](https://example.com) `\$z\$`\n\n$$\\int_0^1 x\\,dx$$\n\n> [!NOTE]\n> \\(a+b\\)\n\n```\n\$y$\n```"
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
        val note = parseCallout(nodes[2] as BlockQuote)!!
        val body = paragraphPieces(note.firstParagraphInlines,ink,null,emptyList(),extracted.slots).single() as ParagraphPiece.Words
        assertEquals("a+b",body.inlineMath.values.single().tex)
        assertEquals("\$y$\n",(nodes[3] as FencedCodeBlock).literal)
        val reader = paragraphPieces(answerDocument(source).firstChild,ink,null,emptyList()).single() as ParagraphPiece.Words
        assertTrue(reader.inlineMath.isEmpty())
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

    private fun quote(source: String) = answerDocument(source).firstChild as BlockQuote
    private fun words(parts: CalloutParts) = parts.firstParagraphInlines.filterIsInstance<Text>().joinToString("") { it.literal }

    @Test fun parsesAllFiveCalloutKindsCaseInsensitively() {
        for ((tag, title) in listOf("NOTE" to "说明", "tip" to "提示", "Important" to "重点", "WARNING" to "注意", "caution" to "风险提示")) {
            val parts = parseCallout(quote("> [!$tag]\n> 正文\n>\n> 第二段"))!!
            assertEquals(title, parts.kind.title)
            assertEquals("正文", words(parts))
            assertEquals("第二段", (parts.restBlocks.single().firstChild as Text).literal)
        }
    }
    @Test fun calloutParsingDoesNotMutateCachedDocument() {
        val node = quote("> [!NOTE] 原文")
        repeat(2) {
            val parts = parseCallout(node)!!
            assertEquals(CalloutKind.NOTE, parts.kind)
            assertEquals("原文", words(parts))
        }
    }
    @Test fun plainBlockQuoteAndUnknownTagStayPlain() {
        for (source in listOf("> 普通引用", "> [!OTHER]\n> x", "> 前缀 [!NOTE]", "> 首行\n> [!NOTE]")) assertNull(parseCallout(quote(source)))
    }
    @Test fun calloutHandlesEmptyBodyAndSameLineText() {
        val empty = parseCallout(quote("> [!TIP]"))!!
        assertTrue(empty.firstParagraphInlines.isEmpty() && empty.restBlocks.isEmpty())
        assertEquals("同行文字", words(parseCallout(quote("> [!NOTE] 同行文字"))!!))
    }

}
