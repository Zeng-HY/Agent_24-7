package com.pocketagentdesk.teleply

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.unit.dp

/** Searching within a thread is local. Do not replace the main search or the conversation draft. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun HomeChildren(thing: HomeThing, d: DeskList, s: ReaderState, vm: ReaderViewModel, modifier: Modifier) {
    val p = LocalTeleply.current
    val keyboard = LocalSoftwareKeyboardController.current
    var words by rememberSaveable(thing.row.id) { mutableStateOf("") }
    val terms = remember(words) { words.trim().split(Regex("\\s+")).filter(String::isNotBlank) }
    val children = remember(thing, terms) {
        thing.members.filter { member ->
            member != thing.top && terms.all { term ->
                (listOf(member.title, member.item.line, member.models, member.line("")) + member.item.oldNames)
                    .any { it.contains(term, true) }
            }
        }.sortedByDescending { it.item.at }
    }
    val list = rememberLazyListState()
    LaunchedEffect(words) { if (words.isNotEmpty()) list.scrollToItem(0) }
    fun close() { keyboard?.hide(); d.toggle(thing.row) }
    BackHandler(s.screen == Screen.Chats && !WindowInsets.isImeVisible) { close() }
    Column(modifier.background(p.page).windowInsetsPadding(WindowInsets.safeDrawing)
        .homeSwipeRight { close() }.padding(horizontal = 16.dp), horizontalAlignment = Alignment.CenterHorizontally) {
        Row(Modifier.fillMaxWidth().padding(vertical = 6.dp), verticalAlignment = Alignment.CenterVertically) {
            HomeButton(TeleplyIcons.Back, homeText("返回", "Back"), Modifier.homeGlass()) { close() }
            Spacer(Modifier.weight(1f))
            Text(homeText("↳ ${thing.childCount} 个子任务", "↳ ${thing.childCount} subtasks"), color = p.text)
            Spacer(Modifier.weight(1f))
            Spacer(Modifier.width(48.dp))
        }
        LazyColumn(Modifier.fillMaxWidth().weight(1f).testTag("home-children"), state = list) {
            items(children, key = { it.item.key }) { child ->
                HomeInner(child, d, s, vm, Modifier, thread = true)
            }
            if (thing.members.size < thing.count) item {
                TextButton({ d.reload(thing.row) }) { Text(homeText("加载更多子任务", "Load more subtasks")) }
            } else if (children.isEmpty()) item {
                Text(homeText("没有匹配的子任务", "No matching subtasks"), color = p.muted)
            }
        }
        SearchLine(words, { words = it }, hint = homeText("搜索子任务", "Search subtasks")) { keyboard?.hide() }
    }
}
