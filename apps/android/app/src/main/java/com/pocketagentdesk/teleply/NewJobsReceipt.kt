package com.pocketagentdesk.teleply

import org.json.JSONObject

private val extendedKeys = listOf("mode","managed","goal","speed")
private val settingKeys = extendedKeys + listOf("model","effort")

internal val NewJob.retryable: Boolean get() {
    val p=pendingJson()
    return !p.optBoolean("received") && !p.optBoolean("needs_settings_check") &&
        (state=="unconfirmed" && createdId.isEmpty() && p.optBoolean("can_submit") ||
            state=="failed" && p.optBoolean("not_submitted") && p.optBoolean("can_retry",true))
}

/** Turned away before the computer took it in: its number is still free, and the pictures under it still count. */
internal val NewJob.refused: Boolean get() = state=="failed" && pendingJson().string("request_id").isEmpty()

/** What stands between a first message and the computer: the words of its row and its page, and the answers to choose from. */
internal data class NewTrouble(val title:String, val answers:List<NewAnswer>, val failed:Boolean=false)
internal enum class NewAnswer { Make, Default, Folder, Rename, Again, Edit, Check, Open }

private val folderGone=Regex("文件夹已移除|项目目录已改变|文件夹不存在|已移除或被替换")
private val folderTaken=Regex("同名文件")
private val folderWords=Regex("文件夹|项目目录|工作区|folder|directory",RegexOption.IGNORE_CASE)

/** Null while nothing is wrong. [default]: its assistant can begin in no folder. */
internal fun NewJob.trouble(default:Boolean=true):NewTrouble? {
    if (!problem) return null
    val said=note.ifBlank { pendingJson().string("message") }.trim().removeSuffix("。")
    if (state=="unconfirmed") return NewTrouble(said.ifEmpty { newJobState(this) }, listOfNotNull(
        NewAnswer.Open.takeIf { createdId.isNotBlank() }, NewAnswer.Check, NewAnswer.Again.takeIf { retryable }))
    val place=folder.leaf().ifEmpty { label }
    val own=ownFolders(app)
    return when {
        folderTaken.containsMatchIn(said) && label.isNotEmpty() ->
            NewTrouble(newLabel("电脑上已经有「$label」这个名字了","“$label” already exists on this computer"),listOf(NewAnswer.Rename,NewAnswer.Folder))
        folder.isNotEmpty() && folderGone.containsMatchIn(said) -> NewTrouble(
            if (own) newLabel("${sourceName(app)} 里没有「$place」","“$place” is not in ${sourceName(app)}")
            else newLabel("电脑上没有「$place」文件夹","No “$place” folder on this computer"),
            listOfNotNull(if (!refused) null else if (makes && !own) NewAnswer.Make else NewAnswer.Default.takeIf { default },NewAnswer.Folder))
        !projectless && folderWords.containsMatchIn(said) -> NewTrouble(said,listOf(NewAnswer.Folder,NewAnswer.Again).filter { it==NewAnswer.Folder || refused || retryable })
        else -> NewTrouble(said.ifEmpty { newJobState(this) },
            if (refused) listOf(NewAnswer.Edit,NewAnswer.Again) else listOfNotNull(NewAnswer.Again.takeIf { retryable },NewAnswer.Edit),true)
    }
}

private fun String.leaf() = trimEnd('/','\\').substringAfterLast('/').substringAfterLast('\\')

/** The POST can acknowledge a job before the first turn starts. Only the state endpoint
 * can settle an extended request. A sparse state never supplies evidence by omission. */
internal fun NewJob.receive(reply: JSONObject, fromState: Boolean): NewJob {
    val old=pendingJson()
    val fields=JSONObject(reply.toString())
    val status=reply.string("state")
    val id=reply.string("id").ifEmpty { createdId }
    fun uncertain(message:String, kept:JSONObject=fields):NewJob {
        kept.put("state","unconfirmed").put("can_submit",false).put("message",message)
        return copy(pending=kept.toString(),note="")
    }
    if (reply.string("request_id") !in listOf("",request) || reply.string("app") !in listOf("",app) ||
        createdId.isNotEmpty() && id!=createdId)
        return uncertain(newLabel("回执身份不匹配，请核对结果","Receipt identity mismatch. Check the result."),old.apply { remove("needs_settings_check") })
    if (id.isNotEmpty()) fields.put("id",id)
    fields.remove("needs_settings_check")
    fields.remove("can_submit")
    if (status=="draft" && fromState && id.isEmpty() && !old.optBoolean("received")) {
        fields.put("state","unconfirmed").put("can_submit",true)
            .put("message",newLabel("还没有发送记录，可继续原请求。","No submission found. Continue the original request."))
        return copy(pending=fields.toString(),note="")
    }
    if (status!="accepted" && old.optBoolean("received") && status in listOf("failed","draft","")) return uncertain(
        newLabel("电脑已接收首句，请打开对话核对","Already received. Check the conversation."),old)
    if (status.isEmpty() || status=="draft" || status=="accepted" && id.isEmpty())
        return uncertain(newLabel("回执不完整，请核对结果","Incomplete receipt. Check the result."))
    if (status=="failed") return copy(pending=fields.toString(),note="")

    val sent=JSONObject(body)
    val wanted=sent.optJSONObject("settings") ?: JSONObject()
    val folderName=sent.string("new_folder")
    val actual=old.optJSONObject("settings") ?: JSONObject()
    val extended=extendedKeys.any { wanted.has(it) } || folderName.isNotEmpty()
    if (fields.string("folder").isEmpty()) fields.put("folder",old.string("folder"))
    if (fields.string("project_path").isEmpty()) fields.put("project_path",old.string("project_path"))
    if (old.optBoolean("received")) fields.put("received",true)
    if (status=="accepted") {
        fields.put("received",true)
        val reported=reply.optJSONObject("settings")
        settingKeys.forEach { key ->
            if (reported?.has(key)==true) actual.put(key,reported.get(key))
            else if (key in extendedKeys && reply.has(key)) actual.put(key,reply.get(key))
        }
    }
    fields.put("settings",actual)
    if (status=="accepted") {
        val message=fields.string("message")
        val warning=listOf("设置不符","没有生效","还没发给").any { message.contains(it) }
        val badChoice=settingKeys.any { !wanted.isNull(it) && actual.has(it) && wanted.get(it)!=actual.get(it) }
        val missing=extendedKeys.any { wanted.has(it) && !actual.has(it) }
        val folders=listOf(fields.string("folder"),fields.string("project_path")).filter { it.isNotEmpty() }
        val badFolder=folderName.isNotEmpty() && (folders.isEmpty() || folders.any { !it.leaf().equals(folderName,true) })
        val badPermission=sent.has("permission") && reply.has("permission") && reply.string("permission")!=sent.string("permission")
        val badText=listOf("first_message","text").any { key ->
            reply.has(key) && text.isNotBlank() && reply.string(key).trim()!=text.trim()
        }
        if (warning || badPermission || badText) {
            fields.put("receipt_warning",true)
            if (warning) fields.put("warning_message",message)
        } else if (old.optBoolean("receipt_warning")) {
            fields.put("receipt_warning",true).put("warning_message",old.string("warning_message"))
        }
        val mismatch=badChoice || missing || badFolder || fields.optBoolean("receipt_warning")
        if (!fromState && (extended || mismatch)) fields.put("state","dispatching")
        else if (mismatch) {
            fields.put("needs_settings_check",true)
            return uncertain(fields.string("warning_message").ifBlank {
                newLabel("电脑已接收，但首句、设置或文件夹未核实。请打开对话核对，勿重复发送。",
                    "Received, but the message, settings or folder could not be verified. Check the conversation before sending again.")
            })
        }
    }
    return copy(pending=fields.toString(),note="")
}

internal val NewJob.needsLiveSettings: Boolean get() {
    val p=pendingJson()
    val wanted=JSONObject(body).optJSONObject("settings") ?: return false
    return createdId.isNotEmpty() && p.optBoolean("needs_settings_check") && !p.optBoolean("receipt_warning") &&
        extendedKeys.any { wanted.has(it) && p.optJSONObject("settings")?.has(it)!=true }
}

/** Live state fills missing fields only. Never replace contradictory receipt evidence. */
internal fun NewJob.verifyLiveSettings(control:Control):NewJob {
    if (!needsLiveSettings || !control.available) return this
    val raw=JSONObject(control.raw)
    val settings=raw.optJSONObject("settings") ?: JSONObject()
    val p=pendingJson()
    val actual=p.getJSONObject("settings")
    val wanted=JSONObject(body).getJSONObject("settings")
    for (key in extendedKeys.filter { wanted.has(it) && !actual.has(it) }) {
        when (key) {
            "mode" -> {
                val label=raw.string("mode_label")
                val plan=if (app=="claude" && label.isNotEmpty()) label.startsWith("plan",true) || label.startsWith("计划")
                    else settings.string("mode")=="plan"
                if (plan) actual.put(key,"plan")
            }
            "managed" -> if (raw.opt("managed")==true) actual.put(key,true)
            "goal" -> {
                val actions=raw.optJSONObject("mobile_actions")
                val goal=actions?.optJSONObject("goal")?.string("objective").orEmpty().trim()
                if (actions?.opt("goal_known")==true && goal.isNotEmpty() && goal==text.trim()) actual.put(key,true)
            }
            "speed" -> {
                val speed=if (settings.has("speed")) settings.string("speed")
                    else if (settings.has("service_tier")) when(settings.opt("service_tier")) {
                        "priority","fast" -> "fast"
                        "default","standard",JSONObject.NULL -> "standard"
                        else -> ""
                    } else ""
                if (speed==wanted.string(key)) actual.put(key,speed)
            }
        }
    }
    p.remove("message")
    return receive(p.put("state","accepted"),true)
}
