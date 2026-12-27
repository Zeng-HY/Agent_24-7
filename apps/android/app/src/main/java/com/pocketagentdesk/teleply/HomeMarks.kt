package com.pocketagentdesk.teleply

import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.BlendMode
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.CompositingStrategy
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp

internal val HomeInk = Color(0xFF0B0B0E)
internal val HomeOrange = Color(0xFFFF9038)

@Composable
internal fun HomePin(tint: Color) {
    Canvas(Modifier.size(13.dp).rotate(35f).semantics { contentDescription = "已置顶" }) {
        val w = size.width
        drawRect(tint, Offset(.24f * w, .06f * w), Size(.52f * w, .12f * w))
        drawRect(tint, Offset(.32f * w, .18f * w), Size(.36f * w, .34f * w))
        drawRect(tint, Offset(.14f * w, .5f * w), Size(.72f * w, .14f * w))
        drawLine(tint, Offset(.5f * w, .64f * w), Offset(.5f * w, w), .1f * w)
    }
}

@Composable
internal fun HomeDot(modifier: Modifier = Modifier) {
    Box(modifier.size(9.dp).background(Color(0xFF3984FF), CircleShape)
        .semantics { contentDescription = "未读" })
}

@Composable
private fun Assistant(app: String, black: Boolean) {
    val catalog = LocalAgentCatalog.current
    val agent = catalog.info(app)
    val tint = when {
        agent.icon.key == "codex" -> if (black) Color.White else HomeInk
        black -> parseHexColor(agent.colorDark) ?: Color.White
        else -> parseHexColor(agent.color) ?: HomeInk
    }
    Icon(sourceMarkVector(agent), sourceName(app, catalog), Modifier.size(if (black) 19.dp else 17.dp), tint)
}

/** Neutral paper for a text result. Its marks do not imply a file format or a fabricated preview. */
@Composable
internal fun HomePaper(member: HomeMember, stacked: Boolean) {
    val shape = RoundedCornerShape(4.dp)
    val paper = Modifier.size(42.dp, 53.dp).shadow(3.dp, shape).background(Color.White, shape)
        .border(0.5.dp, Color(0x28141820), shape)
    Box(Modifier.size(48.dp, 56.dp).testTag("home-paper"), contentAlignment = Alignment.Center) {
        if (stacked) Box(Modifier.offset(3.dp, (-3).dp).rotate(5f).then(paper))
        Canvas(paper.padding(6.dp)) {
            for ((index, width) in listOf(.68f, 1f, .83f, .94f, .67f, .84f).withIndex()) {
                drawRect(if (index == 0) HomeInk else Color(0xFFBAC0CE),
                    Offset(0f, size.height * index / 6f), Size(size.width * width, 2.5.dp.toPx()))
            }
        }
        Box(Modifier.align(Alignment.BottomEnd).offset(5.dp, 3.dp).size(25.dp)
            .shadow(3.dp, CircleShape).background(Color.White, CircleShape), contentAlignment = Alignment.Center) {
            Assistant(member.item.app, false)
        }
        if (member.kind == DeskWords.New) HomeDot(Modifier.align(Alignment.TopStart).offset((-4).dp, (-3).dp)
            .background(LocalTeleply.current.page, CircleShape).padding(2.dp).size(12.dp))
    }
}

@Composable
internal fun HomeDisc(member: HomeMember) {
    val waiting = member.kind == DeskWords.Waiting
    Box(Modifier.size(36.dp).background(Color(0xFF232327), CircleShape), contentAlignment = Alignment.Center) {
        Assistant(member.item.app, true)
        if (waiting) Box(Modifier.matchParentSize().border(2.dp, HomeOrange, CircleShape))
        else if (member.part == null) CircularProgressIndicator(Modifier.size(33.dp),
            color = Color.White, trackColor = Color.Transparent, strokeWidth = 2.dp)
    }
}

/** Invert only the unfilled portion. Text crosses the edge without a second text or accessibility node. */
@Composable
internal fun Modifier.homeProgress(member: HomeMember): Modifier {
    val part = member.part
    val fill by animateFloatAsState(part ?: 1f, tween(1000, easing = LinearEasing), label = "完成进度")
    return clip(RoundedCornerShape(24.dp)).border(1.dp, Color(0x223A3A45), RoundedCornerShape(24.dp))
        .graphicsLayer { compositingStrategy = CompositingStrategy.Offscreen }
        .drawWithContent {
            drawRect(HomeInk)
            drawContent()
            if (part != null) {
                val edge = (size.width * fill).coerceIn(48.dp.toPx().coerceAtMost(size.width), size.width)
                val tail = Size(size.width - edge, size.height)
                drawRect(Color.White, Offset(edge, 0f), tail, blendMode = BlendMode.Difference)
                drawRect(Color(0xFFE6E6EB), Offset(edge, 0f), tail, blendMode = BlendMode.Darken)
            }
        }
}
