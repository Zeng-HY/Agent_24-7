package com.pocketagentdesk.teleply

import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.*
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Popup
import androidx.compose.ui.window.PopupProperties
import kotlinx.coroutines.delay
import org.json.JSONObject

@Composable
internal fun FirstSources(apps:List<String>, app:String, catalog:AgentCatalogSnapshot, enabled:Boolean, change:(String)->Unit) {
    val p=LocalTeleply.current
    val list=rememberLazyListState()
    LaunchedEffect(app,apps) { if (app in apps) list.scrollToItem(apps.indexOf(app)) }
    BoxWithConstraints(Modifier.fillMaxWidth().background(p.text.copy(alpha=if(p.dark) .085f else .061f),CircleShape)) {
        val cell=((maxWidth-68.dp)/apps.size).coerceAtLeast(48.dp)
        LazyRow(state=list,verticalAlignment=Alignment.CenterVertically) {
            itemsIndexed(apps) { _,id ->
                val active=id==app
                val label=catalog.name(id)
                Row(Modifier.widthIn(min=if(active) cell+68.dp else cell).heightIn(min=48.dp)
                    .clickable(enabled=enabled,role=Role.Tab) { if(!active) change(id) }
                    .padding(3.dp)
                    .then(if(active) Modifier.shadow(2.dp,CircleShape)
                        .background(if(p.dark) Color(0xFF504F4B) else Color.White,CircleShape) else Modifier)
                    .testTag("new-source-"+id).semantics(mergeDescendants=true) { selected=active; contentDescription=label }
                    .padding(horizontal=7.dp),verticalAlignment=Alignment.CenterVertically,horizontalArrangement=Arrangement.Center) {
                    val tint=if(active) p.text else p.muted
                    Icon(homeLogoVector(id,catalog),null,Modifier.size(20.dp),tint=tint)
                    if(active) Text(label,Modifier.padding(start=6.dp),color=p.text,fontWeight=FontWeight.SemiBold)
                }
            }
        }
    }
}

@Composable
internal fun FirstProjects(o:NewChatOptions, folders:List<JSONObject>, projectless:Boolean, enabled:Boolean,
                           c:WorkspaceController, menu:@Composable MenuScope.()->Unit) {
    val p=LocalTeleply.current
    val host=LocalMenuHost.current
    val anchor=remember { MenuAnchor() }
    val folder=o.draft.string("folder")
    val title=if(o.app=="deepseek") newLabel("工作区","Workspace") else newLabel("项目文件夹","Project folder")
    var editing by remember(o.app) { mutableStateOf(false) }
    val items=folders.map { it.string("path") to it.string("name").ifBlank { it.string("path") } }
        .filter { it.first.isNotBlank() }.toMutableList()
    if (projectless) items.add("" to newLabel("无项目","No project"))
    if (folder.isNotBlank() && items.none { it.first==folder }) items.add(0,folder to folder.substringAfterLast('/').substringAfterLast('\\'))
    val list=rememberLazyListState()
    val selectedIndex=items.indexOfFirst { it.first==folder }
    LaunchedEffect(selectedIndex,o.folder) { if (selectedIndex>=0 && o.folder.isEmpty()) list.scrollToItem(selectedIndex) }
    Row(Modifier.fillMaxWidth().heightIn(min=48.dp),verticalAlignment=Alignment.CenterVertically) {
        IconButton({
            host?.show(MenuRequest(anchor.bounds,MenuPlacement.BelowStart,title,width=340.dp,scrolls=false,maxHeight=420.dp,content=menu))
        },Modifier.menuAnchor(anchor).testTag("new-project"),enabled=enabled) {
            Icon(TeleplyIcons.Project,title,tint=p.muted,modifier=Modifier.size(21.dp))
        }
        if (o.folder.isNotBlank()) Text(o.folder,Modifier.widthIn(max=144.dp).clickable(enabled=enabled && o.offers("create_folder")) { editing=true }.padding(end=10.dp),
            color=p.text,maxLines=1,overflow=TextOverflow.Ellipsis,fontWeight=FontWeight.Bold)
        if (items.isEmpty()) Text(newLabel("选择工作区","Choose workspace"),Modifier.weight(1f),color=p.muted)
        else LazyRow(Modifier.weight(1f),state=list) {
            itemsIndexed(items) { i,(path,name) ->
                val current=selectedIndex==i && o.folder.isEmpty()
                Box(Modifier.heightIn(min=48.dp).widthIn(min=48.dp,max=200.dp)
                    .clickable(enabled=enabled) { c.chooseFolder(path,path.isEmpty()) }
                    .semantics { selected=current; if(path.isNotEmpty()) contentDescription=path }
                    .padding(horizontal=9.dp),contentAlignment=Alignment.Center) {
                    Text(name,color=if(current) p.text else p.muted,maxLines=1,overflow=TextOverflow.Ellipsis,
                        fontWeight=if(current) FontWeight.Bold else FontWeight.Normal)
                }
            }
        }
        if(o.offers("create_folder")) IconButton({ editing=true },Modifier.testTag("new-folder"),enabled=enabled) {
            Box(contentAlignment=Alignment.Center) {
                Icon(TeleplyIcons.Project,newLabel("新建文件夹","New folder"),tint=p.muted)
                Icon(TeleplyIcons.Plus,null,Modifier.size(14.dp).padding(top=2.dp),tint=p.text)
            }
        }
    }
    if(editing && o.offers("create_folder")) {
        var name by remember { mutableStateOf(o.folder) }
        val problem=folderIssue(name)
        AlertDialog(onDismissRequest={editing=false},title={ Text(newLabel("新建文件夹","New folder")) },
            text={ Column {
                if (o.parent.isNotBlank()) Text(o.parent,style=MaterialTheme.typography.bodySmall)
                OutlinedTextField(name,{name=it},Modifier.testTag("new-folder-name"),singleLine=true,
                    label={Text(newLabel("文件夹名称","Folder name"))},isError=name.isNotEmpty() && problem!=null,
                    supportingText={Text(if (name.isNotEmpty() && problem!=null) problem else newLabel("发送首句时创建","Created with your first message."))})
            } },
            confirmButton={ IconButton({ c.chooseNewFolder(name); editing=false },enabled=enabled && problem==null) {
                Icon(TeleplyIcons.Check,newLabel("选中此文件夹","Select folder"))
            } },
            dismissButton={ TextButton({editing=false}) { Text(newLabel("取消","Cancel")) } })
    }
}

private fun JSONObject.displayName() = string("label").ifBlank { string("id") }

@Composable
private fun MenuScope.FirstModelTable(o:NewChatOptions,c:WorkspaceController) {
    val p=LocalTeleply.current
    val active=o.draft.string("new_model")
    MenuRow(newLabel("自动","Automatic"),{c.selectNewModel("")},trailing=if(active.isEmpty()) MenuTrailing.Checked else MenuTrailing.None)
    val version=Regex("""\b\d+(?:\.\d+)*\b""")
    val groups=o.models.groupBy { row ->
        version.replaceFirst(row.displayName(),"").removePrefix("GPT-").trim(' ','-')
    }
    groups.forEach { (family,rows) ->
        val versions=rows.map { version.find(it.displayName())?.value }
        if(family.isEmpty() || versions.any { it==null } || versions.distinct().size!=rows.size) {
            rows.forEach { row ->
                MenuRow(row.displayName(),{ c.selectNewModel(row.string("id")) },
                    trailing=if(active==row.string("id")) MenuTrailing.Checked else MenuTrailing.None)
            }
        } else Row(Modifier.fillMaxWidth().padding(horizontal=10.dp),verticalAlignment=Alignment.CenterVertically) {
            Text(family,Modifier.weight(1f),color=p.text,fontWeight=FontWeight.SemiBold)
            Row(Modifier.weight(1.7f).horizontalScroll(rememberScrollState())) {
                rows.forEachIndexed { i,row ->
                    val chosen=row.string("id")==active
                    Box(Modifier.sizeIn(minWidth=52.dp,minHeight=48.dp).clip(CircleShape)
                        .background(if(chosen) p.control else Color.Transparent)
                        .clickable { dismiss(); c.selectNewModel(row.string("id")) }
                        .semantics { selected=chosen; contentDescription=row.displayName() },contentAlignment=Alignment.Center) {
                        Text(versions[i].orEmpty(),color=if(chosen) p.text else p.muted)
                    }
                }
            }
        }
    }
    if(o.options.string("note").isNotBlank()) MenuHint(o.options.string("note"))
}

@Composable
internal fun FirstSettings(o:NewChatOptions,enabled:Boolean,c:WorkspaceController,zh:Boolean) {
    val p=LocalTeleply.current
    val host=LocalMenuHost.current
    val anchor=remember { MenuAnchor() }
    val name=newLabel("模型与推理强度","Model and reasoning")
    val goal=o.mode=="goal"
    val labels=o.efforts.map { row ->
        val id=row.string("id")
        if (zh && effortName(id)!=id) effortName(id) else if (!zh && id.all { it.isLetter() }) id.replaceFirstChar { it.uppercase() } else row.displayName()
    } + if(o.offers("goal")) listOf(newLabel("一直做","Goal")) else emptyList()
    val index=if(goal) labels.lastIndex else o.efforts.indexOfFirst { it.string("id")==o.effort }
    if (o.models.isEmpty() && o.options.string("note").isNotBlank()) Text(o.options.string("note"),color=p.muted,style=MaterialTheme.typography.note)
    if (o.models.isNotEmpty()) Row(Modifier.fillMaxWidth(),verticalAlignment=Alignment.CenterVertically) {
        Row(Modifier.weight(1f).heightIn(min=48.dp).menuAnchor(anchor).testTag("new-model")
            .clickable(enabled=enabled) {
                host?.show(MenuRequest(anchor.bounds,MenuPlacement.BelowStart,name,width=312.dp) { FirstModelTable(o,c) })
            }.semantics(mergeDescendants=true) { contentDescription=name },verticalAlignment=Alignment.CenterVertically) {
            Icon(TeleplyIcons.Spark,null,Modifier.padding(horizontal=13.dp).size(21.dp),tint=p.muted)
            Text(o.model?.displayName() ?: o.options.string("default_model_label").ifBlank { newLabel("自动","Automatic") },
                Modifier.weight(1f,fill=false),maxLines=2,overflow=TextOverflow.Ellipsis,color=p.text)
            labels.getOrNull(index)?.let { Text(it,Modifier.padding(start=8.dp),fontWeight=FontWeight.Bold,color=p.text) }
        }
        if (o.offersFast) NewSwitch("fast","Fast",o.fast,enabled,c::toggleNewFast)
    }
    if (o.efforts.isNotEmpty()) NewRail(labels,index,newLabel("推理强度","Reasoning"),enabled,gold=true,
        ultra=o.effort.equals("ultra",true),fast=o.fast,goal=goal) { i ->
        if(i==o.efforts.size) c.toggleNewMode("goal") else c.selectNewEffort(o.efforts[i].string("id"))
    }
    if(o.permissions.isNotEmpty() && !(o.app=="claude" && o.mode=="plan")) FirstPermission(o,enabled,c)
}

@Composable
internal fun FirstPermission(o:NewChatOptions,enabled:Boolean,c:WorkspaceController) {
    val p=LocalTeleply.current
    val options=listOf(JSONObject().put("name",o.permissionOptions?.string("default_label").orEmpty()
        .ifBlank { newLabel("默认权限","Default permission") }))+o.permissions
    val labels=options.map { it.string("name").ifBlank { it.string("label").ifBlank { it.string("value") } } }
    var pending by remember(o.app,o.permission,labels,enabled) { mutableStateOf<Int?>(null) }
    val current=options.indexOfFirst { it.string("value")==o.permission }.takeUnless { it>0 && dangerousNew(options[it]) && o.draft.opt("permission_confirmed")!=true } ?: 0
    val shown=pending ?: current
    val confirm=newLabel("确认选择此权限","Confirm this permission")
    LaunchedEffect(pending) { if (pending!=null) { delay(4000); pending=null } }
    Row(Modifier.fillMaxWidth().heightIn(min=48.dp),verticalAlignment=Alignment.CenterVertically) {
        Icon(TeleplyIcons.Settings,null,Modifier.padding(horizontal=13.dp).size(21.dp),tint=p.muted)
        Column(Modifier.weight(1f)) {
            Text(labels.getOrNull(shown).orEmpty(),color=if(pending!=null) p.error else p.text)
            if(pending!=null) Text(options[shown].string("description").ifBlank { confirm },color=p.error,style=MaterialTheme.typography.note)
        }
        Box(Modifier.fillMaxWidth(.40f)) {
            NewRail(labels,shown,newLabel("权限","Permission"),enabled,confirmation= {
                pending?.let { target ->
                    Popup(alignment=Alignment.Center,onDismissRequest={pending=null},properties=PopupProperties(focusable=true)) {
                        IconButton({ pending=null; c.setNewPermission(options[target],confirmed=true) },
                            Modifier.size(48.dp).testTag("new-permission-confirm")) {
                            Icon(TeleplyIcons.Check,confirm,Modifier.size(30.dp).background(Color.Black,CircleShape).padding(5.dp),tint=Color.White)
                        }
                    }
                }
            }) { i ->
                if (dangerousNew(options[i])) pending=i else { pending=null; c.setNewPermission(options[i]) }
            }
        }
    }
}
