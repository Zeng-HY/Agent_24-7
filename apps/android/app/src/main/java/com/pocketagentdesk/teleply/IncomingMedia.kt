package com.pocketagentdesk.teleply

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.widget.Toast
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.ViewModel
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.viewModelScope
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONObject

internal fun Intent.isAttachmentIntent() =
    action == Intent.ACTION_SEND || action == Intent.ACTION_SEND_MULTIPLE || action == Intent.ACTION_VIEW

/** Never accept a path, text, a nested intent or a destination supplied by another app. */
@Suppress("DEPRECATION")
internal fun Intent.sharedStreams(ownPackage: String, granted: (Uri) -> Boolean): List<Uri> = runCatching {
    require(isAttachmentIntent() && flags and Intent.FLAG_GRANT_READ_URI_PERMISSION != 0)
    val extra = if (action == Intent.ACTION_VIEW) requireNotNull(data) else extras?.get(Intent.EXTRA_STREAM)
    val streams = when {
        extra == null -> emptyList()
        action != Intent.ACTION_SEND_MULTIPLE -> listOf(extra as Uri)
        else -> (extra as ArrayList<*>).also { require(it.size <= PHONE_FILES) }.map { it as Uri }
    }
    val clip = clipData
    val clipped = if (clip == null) emptyList() else {
        require(clip.itemCount <= PHONE_FILES)
        List(clip.itemCount) { requireNotNull(clip.getItemAt(it).uri) }
    }
    if (clipped.isNotEmpty() && streams.isNotEmpty()) require(streams == clipped)
    val all = streams.ifEmpty { clipped }
    require(all.size in 1..PHONE_FILES && (action == Intent.ACTION_SEND_MULTIPLE || all.size == 1))
    val valid = droppedUris(all.map(Uri::toString), ownPackage).map { Uri.parse(it).normalizeScheme() }
    require(valid.size == all.size && valid.all { !it.encodedPath.isNullOrBlank() && granted(it) })
    valid
}.getOrDefault(emptyList())

internal fun Context.canReadShared(uri: Uri) = readableAttachments(listOf(uri.toString())).isNotEmpty()

/** In-memory only. The incoming grant belongs to this task, never to a saved conversation. */
internal class IncomingMedia : ViewModel() {
    var files by mutableStateOf<List<PhoneFile>>(emptyList())
        private set
    var reading by mutableStateOf(false)
        private set
    private var read: Job? = null

    fun cancel() {
        read?.cancel()
        reading = false
        files = emptyList()
    }

    fun review(context: Context, intent: Intent) {
        val app = context.applicationContext
        fun message(text: String) = Toast.makeText(app, text, Toast.LENGTH_LONG).show()
        if (reading || files.isNotEmpty()) {
            message(newLabel("请先处理上一次分享", "Finish the previous share first."))
            return
        }
        val uris = intent.sharedStreams(app.packageName, app::canReadShared)
        if (uris.isEmpty()) {
            message(newLabel("分享无效或没有读取权限，每次最多 20 个附件", "Invalid share or missing read access. Share up to 20 items."))
            return
        }
        val typeHint = intent.type.orEmpty().takeIf { uris.size == 1 }.orEmpty()
        reading = true
        read = viewModelScope.launch {
            try {
                val found = withContext(Dispatchers.IO) {
                    uris.map { app.describePhoneFile(it, photos = true, hint = typeHint) }
                }
                files = found
                if (found.any { !it.image && (it.size ?: 0L) > FileUploadLimit }) {
                    message(newLabel("单个文件最多 64 MiB，请重新选择", "Maximum 64 MiB per file. Select again."))
                }
            } catch (e: CancellationException) {
                throw e
            } catch (_: Exception) {
                message(newLabel("无法读取分享的附件，请从手机文件选择", "Cannot read these files. Choose it from Files."))
            } finally { reading = false }
        }
    }
}

internal fun shareDestination(s: ReaderState, ws: WorkspaceState, chat: ComposerState): ChatKey? {
    val k = ws.key ?: return null
    if (s.fixture || s.expired || s.busy || s.pendingNew != null || s.account == null ||
        s.device?.connectable != true || s.account.devices.none { it.id == k.device && it.connectable } || s.device.id != k.device || s.scope != k.scope || s.app != k.app ||
        !canAttachPhoneFiles(k, ws, chat, s.catalog, s.chat?.kind == "side_chat")) return null
    if (k.chat == "@new") return k.takeIf { s.screen == Screen.Chats && s.chat == null }
    return k.takeIf { s.screen == Screen.Reading && s.chat?.id == k.chat && ws.pane == null &&
        "${k.app}:${k.chat}" !in s.hidden && !chat.submitting }
}

/** Let the user navigate normally. Only the named, reviewed draft receives any bytes. */
@Composable
internal fun IncomingMediaBar(inbox: IncomingMedia, s: ReaderState, vm: ReaderViewModel) {
    val files = inbox.files
    if (files.isEmpty() && !inbox.reading) return
    val context = LocalContext.current
    val ws by vm.workspace.state.collectAsStateWithLifecycle()
    val chat by vm.composer.state.collectAsStateWithLifecycle()
    val destination = shareDestination(s, ws, chat)
    val title = s.chat?.title?.ifBlank { s.chat.id } ?: newLabel("新建对话", "New conversation")
    val draft = remember(ws.saved) { JSONObject(ws.saved) }
    val label = listOfNotNull(s.device?.label, s.catalog.name(s.app), title).joinToString(" · ")
    var reviewing by remember(files, destination, s.visit, label, draft.string("new_id"), draft.string("folder")) { mutableStateOf(false) }
    val p = LocalTeleply.current
    Row(Modifier.fillMaxWidth().background(p.panel).statusBarsPadding().padding(horizontal = 8.dp)
        .testTag("shared-media"), verticalAlignment = Alignment.CenterVertically) {
        Text(when {
            inbox.reading -> newLabel("读取附件…", "Reading attachments…")
            destination == null -> newLabel("请选择支持附件的对话或新建对话", "Open a chat with attachments or start a new one")
            else -> files.first().name + if (files.size > 1) " +${files.size - 1}" else ""
        }, Modifier.weight(1f), color = p.text, maxLines = 2, overflow = TextOverflow.Ellipsis)
        if (destination != null && files.isNotEmpty()) {
            TextButton({ reviewing = true }, Modifier.testTag("review-share")) {
                Text(newLabel("添加到此对话", "Add to this chat"), color = p.text)
            }
        }
        TeleplyIconButton(TeleplyIcons.Close, newLabel("取消分享", "Cancel share"), inbox::cancel)
    }
    if (!reviewing || destination == null) return
    val params = s.catalog.params(destination.app)
    val problem = when {
        draft.attachmentCount() + files.size > PHONE_FILES -> attachmentLimitNote()
        draft.rows("uploads") { it }.count { it.optBoolean("image") } + files.count { it.image } > params.maxImages ->
            newLabel("最多 ${params.maxImages} 张图片", "Up to ${params.maxImages} images")
        else -> files.firstNotNullOfOrNull { runCatching { it.checkSize(params.maxImageBytes.toLong()) }.exceptionOrNull()?.message }
    }
    AlertDialog(onDismissRequest = { reviewing = false },
        title = { Text(label) },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                for (file in files) Text("${file.kind.label()} · ${file.name}")
                if (problem != null) Text(problem, color = p.error)
            }
        },
        dismissButton = { TextButton({ reviewing = false }) { Text(newLabel("返回", "Back")) } },
        confirmButton = {
            TextButton(onClick = {
                val now = vm.state.value
                if (inbox.files === files && s.visit == now.visit && s.chat?.title == now.chat?.title &&
                    shareDestination(now, vm.workspace.state.value, vm.composer.state.value) == destination) {
                    if (files.all { context.canReadShared(it.uri) }) {
                        vm.readingPicks.attach(vm, context, destination, files)
                    } else {
                        Toast.makeText(context, newLabel("读取权限已过期，请重新分享", "Access expired. Share again."), Toast.LENGTH_LONG).show()
                    }
                    inbox.cancel()
                }
                reviewing = false
            }, enabled = problem == null, modifier = Modifier.testTag("confirm-share")) {
                Text(newLabel("添加到草稿", "Add to draft"))
            }
        })
}
