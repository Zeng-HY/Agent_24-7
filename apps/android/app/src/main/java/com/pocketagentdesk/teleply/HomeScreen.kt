package com.pocketagentdesk.teleply

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp

@Composable
internal fun HomeScreen(d: DeskList, s: ReaderState, vm: ReaderViewModel, modifier: Modifier, menu: () -> Unit, all: () -> Unit) {
    val p = LocalTeleply.current
    val board = d.board
    val papers = rememberLazyListState()
    val progress = rememberLazyListState()
    var selected by remember(d.state.device) { mutableStateOf<String?>(null) }
    val question = board.waiting.firstOrNull { it.row.id == selected } ?: board.waiting.firstOrNull()
    var folded by remember(question?.top?.item?.key, question?.top?.rec?.cards?.firstOrNull()?.id) { mutableStateOf(false) }
    val away by remember { derivedStateOf { papers.firstVisibleItemIndex > 0 } }
    LaunchedEffect(away, papers.isScrollInProgress) {
        if (papers.isScrollInProgress) { d.swipe.open = null; if (away) folded = true }
        else if (!away) folded = false
    }
    LaunchedEffect(progress.isScrollInProgress) { if (progress.isScrollInProgress) d.swipe.open = null }
    val desk = if (p.dark) p.panel else Color(0xFFF4F4F8)
    Box(modifier.background(desk).windowInsetsPadding(WindowInsets.safeDrawing).padding(horizontal = 14.dp, vertical = 6.dp),
        contentAlignment = Alignment.TopCenter) {
        Column(Modifier.widthIn(max = 560.dp).fillMaxSize().testTag("chat-list")) {
            ProgressLine(s.busy)
            if (d.state.down) NoteBar("和电脑断开了，正在重新连", NoteTone.Connection) else FailureNote(s, vm)
            BoxWithConstraints(Modifier.weight(1f)) {
                val height = maxHeight
                val paired = maxWidth >= 340.dp && androidx.compose.ui.platform.LocalDensity.current.fontScale <= 1.25f
                Column(Modifier.fillMaxSize()) {
                    CompositionLocalProvider(LocalTeleply provides p.copy(page = desk)) {
                        LazyColumn(Modifier.heightIn(max = height * .32f), state = progress) {
                            item(key = "jobs") { NewJobDock(s, vm) }
                            for (pair in board.running.chunked(2)) {
                                // Multi-conversation matters need room for counts, files and their expanded tree.
                                if (paired && pair.size == 2 && pair.all { it.count == 1 && (d.old[it.top.item.key]?.childCount ?: 0) == 0 }) {
                                    item(key = "pair:${pair.first().row.place}") {
                                        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                                            for (thing in pair) key(thing.top.item.key) {
                                                HomeRowView(thing, d, s, vm, Modifier.weight(1f), compact = true)
                                            }
                                        }
                                    }
                                } else for (thing in pair) homeRow(thing, d, s, vm)
                            }
                        }
                        LazyColumn(Modifier.weight(1f).fillMaxWidth(), state = papers, reverseLayout = true) {
                            for (thing in board.results) homeRow(thing, d, s, vm, reverse = true)
                            if (d.state.book.more) item(key = "older") {
                                TextButton(onClick = all) { Text("更早的对话 ›") }
                            }
                            if (board.things.isEmpty()) item(key = "empty") { EmptyList(s, vm, false) {} }
                        }
                    }
                    if (question != null && !folded) {
                        val dark = TeleplyDarkPalette.copy(page = HomeInk, panel = HomeInk, askGo = HomeOrange)
                        CompositionLocalProvider(LocalTeleply provides dark) {
                            key(question.row.id, question.top.item.key, question.top.rec?.cards?.firstOrNull()?.id) {
                                LazyColumn(Modifier.fillMaxWidth().heightIn(max = height * .56f).testTag("home-question")
                                    .clip(RoundedCornerShape(topStart = 28.dp, topEnd = 28.dp)).background(HomeInk)
                                    .padding(horizontal = 4.dp)) {
                                    homeRow(question, d, s, vm)
                                }
                            }
                        }
                    }
                }
            }
            val joined = question != null && !folded
            val shape = if (joined) RoundedCornerShape(bottomStart = 28.dp, bottomEnd = 28.dp) else RoundedCornerShape(28.dp)
            Row(Modifier.fillMaxWidth().clip(shape).background(HomeInk).heightIn(min = 56.dp).padding(horizontal = 4.dp),
                verticalAlignment = Alignment.CenterVertically) {
                Box(Modifier.size(46.dp).clickable(role = Role.Button, onClick = menu), contentAlignment = Alignment.Center) {
                    Icon(TeleplyBrand.Mark, "打开导航", Modifier.size(31.dp).background(Color(0xFFE7BF43), RoundedCornerShape(9.dp))
                        .padding(4.dp), Color.Black)
                }
                val canNew = s.device != null && s.newableApps()?.isEmpty() != true
                Row(Modifier.weight(1f).heightIn(min = 48.dp).clickable(enabled = canNew, role = Role.Button) {
                    vm.startNew(s.app)
                }, verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.Center) {
                    Icon(TeleplyIcons.Plus, null, Modifier.size(20.dp), if (canNew) Color.White else Color.Gray)
                    Text("新建对话", color = if (canNew) Color.White else Color.Gray, maxLines = 1, overflow = TextOverflow.Ellipsis)
                }
                if (question != null) {
                    if (board.waiting.size > 1) Box(Modifier.size(46.dp).clickable(role = Role.Button, onClickLabel = "下一件待答") {
                        selected = board.waiting[(board.waiting.indexOf(question) + 1) % board.waiting.size].row.id
                        folded = false
                    }, contentAlignment = Alignment.Center) {
                        Text("${board.waiting.indexOf(question) + 1}/${board.waiting.size}", color = HomeOrange)
                    }
                    Box(Modifier.size(46.dp).clickable(role = Role.Button, onClickLabel = if (folded) "展开待答" else "收起待答") { folded = !folded }, contentAlignment = Alignment.Center) {
                        if (folded) HomeDisc(question.top)
                        else Icon(TeleplyIcons.ChevronDown, "收起待答", Modifier.size(20.dp), HomeOrange)
                    }
                }
                Box(Modifier.size(48.dp).clickable(role = Role.Button, onClick = all), contentAlignment = Alignment.Center) {
                    Icon(TeleplyIcons.Search, "全部与搜索", Modifier.size(23.dp), Color.White)
                }
            }
        }
        Column(Modifier.align(Alignment.BottomCenter).padding(bottom = 60.dp), horizontalAlignment = Alignment.CenterHorizontally) {
            NoticeToast(s.notice, { vm.notice(null) })
            UndoBar(s.undo, vm::undoArchive, vm::dropUndo)
        }
    }
}
