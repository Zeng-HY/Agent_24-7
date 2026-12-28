package com.pocketagentdesk.teleply

import androidx.compose.animation.core.FastOutSlowInEasing
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.Icon
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.unit.dp
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import org.json.JSONObject

private val browserReceipt = Regex("""::browser-complete\{title="[^"\r\n]+"\}""")

/** Match a standalone control message only. Never rewrite Markdown, code examples or the stored transcript. */
internal fun processReceipt(m: Message): Boolean {
    if (!m.text.startsWith("::browser-complete{") || m.role != "assistant" ||
        m.phase !in setOf("", "commentary") || m.kind !in setOf("", "message") || m.truncated ||
        m.status.isNotEmpty() || !m.files.isNullOrEmpty() || m.images.isNotEmpty() || m.fileNotes.isNotEmpty()) return false
    return browserReceipt.matches(m.text.trimEnd())
}

/** index belongs to the same immutable messages snapshot as timelineRows. */
internal data class PublicProgress(val index: Int? = null, val replacesStep: Boolean = false) {
    fun visible(rows: List<TimelineRow>, folds: StepFolds): Int? {
        val i = index ?: return null
        val group = rows.getOrNull(i)?.groupKey?.takeIf { it.isNotEmpty() } ?: return null
        return i.takeUnless { folds.open(group, working = false) }
    }
}

internal fun publicProgress(messages: List<Message>, rec: DeskRecord?, running: Boolean): PublicProgress {
    if (!running || rec != null && (rec.state != "running" || rec.stopping || rec.unverified || rec.stopUnconfirmed))
        return PublicProgress()
    var answered = false
    for (i in messages.indices.reversed()) {
        val m = messages[i]
        if (m.role == "user") break
        if (m.role != "assistant" || processReceipt(m) || m.phase == "thinking" || m.text.isBlank() ||
            m.kind.contains("question") || m.kind.contains("approval")) continue
        val data = runCatching { JSONObject(m.details) }.getOrNull() ?: continue
        if (data.optBoolean("thinking") || data.string("source_id").endsWith(":question")) continue
        if (m.phase != "commentary") { answered = true; continue }
        val owner = data.string("activity_turn")
        val stamp = writtenAt(m)
        if (rec != null && rec.started > 0 && stamp != null && stamp * 1000 + 1000 < rec.started) break
        if (rec != null && owner.isNotEmpty() && rec.turn.isNotEmpty() && owner != rec.turn &&
            !(stamp != null && rec.started > 0 && (owner.startsWith("user:") || rec.turn.startsWith("sent:")))) break
        return PublicProgress(if (answered) null else i, true)
    }
    return PublicProgress(replacesStep = rec != null && browserReceipt.matches(rec.step))
}

internal fun processTime(ms: Long): String? {
    if (ms !in 1_000_000_000_000L..4_102_444_800_000L) return null
    return Instant.ofEpochMilli(ms).atZone(ZoneId.systemDefault()).format(DateTimeFormatter.ofPattern("HH:mm"))
}

/** Only the latest tool of this run may describe the file being worked on.
 * Never pull path-like words out of shell commands, commentary or old diffs. */
internal fun currentToolFile(messages: List<Message>, rec: DeskRecord): String? {
    if (rec.state != "running" || rec.stopping || rec.unverified || rec.stopUnconfirmed) return null
    val tool = messages.lastOrNull { !processReceipt(it) && !isNote(it) } ?: return null
    if (tool.role != "tool" || tool.status != "running") return null
    val data = runCatching { JSONObject(tool.details) }.getOrNull() ?: return null
    val turn = data.string("activity_turn")
    val stamp = writtenAt(tool)?.let { (it * 1000).toLong() }
    if (turn.isNotBlank() && rec.turn.isNotBlank() && turn != rec.turn &&
        !(stamp != null && rec.started > 0 && (turn.startsWith("user:") || rec.turn.startsWith("sent:")))) return null
    if (stamp != null && rec.started > 0 && stamp + 1000 < rec.started) return null
    if (turn.isBlank() && stamp == null && messages.none { it.role == "user" }) return null
    val label = data.string("title").ifBlank { tool.text }
    val verb = label.substringBefore('：')
    val recorded = if (verb in setOf("Read", "Edit", "Write", "看文件", "改文件", "写文件"))
        label.substringAfter('：', "").takeIf { it.isNotBlank() && !it.endsWith("…") } else null
    val field = data.rows("changes") { it.string("path") }.singleOrNull()
        ?: tool.files?.singleOrNull { "tool" in it.via }?.name
        ?: recorded
        ?: label.substringAfterLast(" · ", "").takeIf {
            it.matches(Regex("""[\p{L}\p{N}_.-]{1,100}\.[a-zA-Z0-9]{1,12}"""))
        }
    return field?.substringAfterLast('/')?.substringAfterLast('\\')?.takeIf { it.isNotBlank() && it !in rec.step }
}

@Composable
internal fun CurrentStepMark() {
    val p = LocalTeleply.current
    val alpha = if (android.animation.ValueAnimator.areAnimatorsEnabled()) {
        val transition = rememberInfiniteTransition(label = "active step")
        val value by transition.animateFloat(0.65f, 1f,
            infiniteRepeatable(tween(1200, easing = FastOutSlowInEasing), RepeatMode.Reverse), label = "gold")
        value
    } else 1f
    Row(verticalAlignment = Alignment.CenterVertically) {
        Icon(TeleplyIcons.ChevronRight, null, Modifier.size(14.dp), tint = p.text)
        Box(Modifier.size(9.dp, 4.dp).graphicsLayer { this.alpha = alpha; rotationZ = -12f }.background(ReadingGold, CircleShape))
    }
}
