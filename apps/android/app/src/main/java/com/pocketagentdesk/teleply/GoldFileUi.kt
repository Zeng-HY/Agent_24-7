package com.pocketagentdesk.teleply

import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.withContext

/** Read results remain reachable here even after the desk clears their blue dot. */
@Composable
internal fun GoldFileRow(item: DeskItem, rec: DeskRecord?, vm: ReaderViewModel) {
    val reader = vm.state.value
    val scope = reader.scope
    val hidden = reader.hidden
    val feed = remember(item, rec, scope, hidden, vm) {
        vm.desk.state.map { it.homeFiles(item, rec, scope, hidden) }.distinctUntilChanged()
    }
    val files by feed.collectAsState(vm.desk.state.value.homeFiles(item, rec, scope, hidden))
    GoldFileChips(files, vm::openMade) { vm.state.value.catalog.name(it) }
}

private val PaperInk = Color(0xff17181d)
private val PaperDim = Color(0xff61636c)

@Composable
internal fun GoldFileChips(files: List<GoldFileTarget>, open: (GoldFileTarget) -> Unit, source: (String) -> String) {
    val first = files.firstOrNull() ?: return
    var expanded by remember(files) { mutableStateOf(false) }
    val extra = remainingFiles(files)
    val paper = if (LocalTeleply.current.dark) Color(0xffebebed) else Color.White
    val shape = RoundedCornerShape(11.dp)
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
        // The visible chip is 34 dp high. Its surrounding space belongs to the same tap.
        Box(Modifier.weight(1f, fill = false).widthIn(max = 180.dp).heightIn(min = 48.dp)
            .testTag("home.made.0").clickable(role = Role.Button) { open(first) }, contentAlignment = Alignment.CenterStart) {
            Row(Modifier.shadow(1.dp, shape).background(paper).heightIn(min = 34.dp).padding(horizontal = 10.dp),
                verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp)) {
                Icon(if (first.file.more) TeleplyIcons.Folder else TeleplyIcons.File, null, Modifier.size(18.dp), tint = PaperInk)
                Text(first.file.label(), color = PaperInk, fontSize = 13.sp, maxLines = 1, overflow = TextOverflow.MiddleEllipsis)
            }
        }
        if (extra > 0) Box(Modifier.sizeIn(minWidth = 48.dp, minHeight = 48.dp)
            .clickable(role = Role.Button, onClickLabel = "查看全部成果") { expanded = true }, contentAlignment = Alignment.CenterStart) {
            Text("+$extra", color = PaperDim, fontSize = 13.sp, modifier = Modifier.shadow(1.dp, shape)
                .background(paper).padding(horizontal = 10.dp, vertical = 7.dp))
        }
    }
    if (expanded) TeleplySheet("成果", { expanded = false }) {
        val p = LocalTeleply.current
        for (target in files) {
            val item = target.item
            Row(Modifier.fillMaxWidth().clickable(role = Role.Button) { expanded = false; open(target) }
                .padding(vertical = 10.dp), verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                if (target.file.more) Icon(TeleplyIcons.Folder, null, Modifier.size(30.dp), tint = p.text)
                else FileTypeIcon(target.file.name, 30.dp)
                Column(Modifier.weight(1f)) {
                    Text(target.file.label(), fontSize = 16.sp, color = p.text)
                    Text(listOf(source(item.app), item.title.ifBlank { item.matter }).filter { it.isNotBlank() }.joinToString(" · "),
                        fontSize = 13.sp, color = p.muted)
                }
            }
        }
    }
}

private fun DeskMade.label() = if (more) "另外 $count 个在 $name" else name

@Composable
internal fun GoldFileCard(target: GoldFileTarget, vm: ReaderViewModel, loading: Boolean) {
    val file = target.file
    if (file.kind != "picture") {
        val detail = when {
            file.more -> ""
            file.kind == "web" -> "网页"
            file.size > 0 -> fileSize(file.size)
            else -> ""
        }
        AnswerFileRow(file.label(), detail, Modifier.padding(top = 10.dp).testTag("page.made.${file.n}"),
            loading = loading, open = { vm.openMade(target) }) {
            if (file.more) Icon(TeleplyIcons.Folder, null, Modifier.size(28.dp), tint = LocalTeleply.current.muted)
            else FileTypeIcon(file.name, 30.dp)
        }
        return
    }
    val paper = if (LocalTeleply.current.dark) Color(0xffebebed) else Color.White
    val shape = RoundedCornerShape(16.dp)
    Column(Modifier.fillMaxWidth().padding(top = 10.dp).shadow(1.dp, shape).background(paper)
        .testTag("page.made.${file.n}").clickable(role = Role.Button) { vm.openMade(target) }) {
        val bitmap = key(target) {
            val picture by produceState<android.graphics.Bitmap?>(null, target) {
                val bytes = vm.desk.madeThumb(target) ?: return@produceState
                value = withContext(Dispatchers.Default) { decodeThumb(bytes, 320) }
            }
            picture
        }
        if (bitmap != null) Image(bitmap.asImageBitmap(), null, Modifier.fillMaxWidth().heightIn(max = 220.dp),
            contentScale = ContentScale.Fit)
        Row(Modifier.fillMaxWidth().padding(12.dp), verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            if (bitmap == null) Box(Modifier.size(46.dp, 58.dp), contentAlignment = Alignment.Center) {
                FileTypeIcon(file.name, 52.dp)
            }
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                Text(file.label(), color = PaperInk, fontSize = 16.sp, fontWeight = FontWeight.Medium)
                Text(fileSize(file.size), fontSize = 13.sp, color = PaperDim)
            }
        }
    }
}
