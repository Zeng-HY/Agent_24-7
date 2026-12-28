package com.pocketagentdesk.teleply

import org.json.JSONArray
import org.json.JSONObject
import java.util.Locale

internal fun newLabel(zh: String, en: String) = if (Locale.getDefault().language == "zh") zh else en

internal fun folderIssue(name: String): String? {
    if (name.isBlank() || name != name.trim() || name.length > 255 || name.endsWith('.') ||
        name.any { it.isISOControl() || it in "\\/:*?\"<>|" })
        return newLabel("只填一个文件夹名，不能含路径、首尾空格或结尾的点", "Enter one folder name without a path, surrounding spaces or a final period.")
    if (Regex("CON|PRN|AUX|NUL|CONIN\\$|CONOUT\\$|CLOCK\\$|(?:COM|LPT)[0-9¹²³]", RegexOption.IGNORE_CASE)
            .matches(name.substringBefore('.').trimEnd()))
        return newLabel("这是 Windows 保留名，请换一个", "Windows reserves this name.")
    return null
}

internal fun dangerousNew(row: JSONObject) = row.optBoolean("confirm") || row.optBoolean("danger")

internal fun newProjects(options: JSONObject): JSONObject {
    val items = JSONArray()
    options.rows("projects") { it }.forEach { project ->
        val paths = project.optJSONArray("folders") ?: return@forEach
        for (i in 0 until paths.length()) {
            val path = paths.opt(i) as? String ?: continue
            if (path.isNotBlank()) items.put(JSONObject().put("path", path).put("name",
                project.string("name").ifBlank { path.substringAfterLast('/').substringAfterLast('\\') }))
        }
    }
    return JSONObject().put("items", items)
}

internal val newChoiceFields = listOf("new_model", "new_model_label", "new_effort", "new_speed", "new_mode",
    "new_permission", "new_permission_name", "permission_confirmed", "new_folder")

/** Only the current options response authorizes a choice. A cached list can supply project names. */
internal class NewChatOptions(
    val app: String, data: JSONObject, val draft: JSONObject,
    catalog: AgentCatalogSnapshot, current: Set<String>
) {
    private val caps = catalog.info(app).caps
    private val fresh = "models" in current
    val options = if (fresh) data.optJSONObject("models") ?: JSONObject() else JSONObject()
    private val flags = options.optJSONObject("teleply_new")
    fun offers(key: String) = flags?.opt(key) == true
    val parent = flags?.string("parent_label").orEmpty()
    val models = options.rows("models") { it }.filter { "model" in caps.settings && it.string("id").isNotBlank() }
    private val explicit = draft.string("new_model")
    private val selected = explicit.ifBlank { options.string("default_model_id") }
    val model = if (selected.isEmpty()) models.singleOrNull() else models.find { it.string("id") == selected }
    val efforts = model?.rows("efforts") { it }.orEmpty().filter {
        it.string("id").isNotBlank() && !it.string("id").equals("persistent", true)
    }
    private val level = draft.string("new_effort")
    val effort = level.ifBlank {
        options.string("default_effort_id").takeIf { id -> explicit.isEmpty() && efforts.any { it.string("id") == id } }
            ?: model?.string("default_effort").orEmpty()
    }
    val mode = draft.string("new_mode")
    private val speed = draft.string("new_speed")
    val fast = speed == "fast"
    val offersFast: Boolean get() {
        val row = model ?: return false
        if (!offers("fast")) return false
        val excluded = Regex("opus[\\s._-]*5[._-]6(?!\\d)", RegexOption.IGNORE_CASE)
        if (listOf("id", "label", "model_id", "name").any { excluded.containsMatchIn(row.string(it)) }) return false
        if (row.has("supports_fast")) return row.opt("supports_fast") == true
        val tiers = row.optJSONArray("service_tiers") ?: return false
        return (0 until tiers.length()).any {
            (tiers.optJSONObject(it)?.string("id") ?: tiers.optString(it)).lowercase() in listOf("fast", "priority")
        }
    }
    val permission = draft.string("new_permission")
    val permissionOptions = if (!catalog.allowsNewPermission(app)) null else if (app == "deepseek")
        data.optJSONObject("permissions").takeIf { "permissions" in current } else options.optJSONObject("permissions")
    val permissions = permissionOptions?.rows("options") { it }.orEmpty().filter {
        it.string("value").isNotBlank() && it.string("value") != "plan"
    }
    val folder = draft.string("new_folder")
    val issue: String? get() {
        if (folder.isNotEmpty()) {
            if (!offers("create_folder")) return newLabel("电脑未确认可以新建文件夹，请重选项目", "Choose a project again. Folder creation is unavailable.")
            folderIssue(folder)?.let { return it }
        }
        if (explicit.isNotEmpty() && model == null) return newLabel("请重新选择模型", "Choose an available model.")
        if (level.isNotEmpty() && efforts.none { it.string("id") == level }) return newLabel("请重新选择推理强度", "Choose an available reasoning level.")
        if (mode.isNotEmpty() && (mode !in listOf("plan","managed","goal") || !offers(mode)))
            return newLabel("电脑未确认所选模式，请重新选择", "Choose an available mode.")
        if (speed.isNotEmpty() && (!offersFast || speed !in listOf("fast","standard")))
            return newLabel("此模型未开放所选速度", "Selected speed unavailable.")
        if (permission.isNotEmpty()) {
            val row = permissions.find { it.string("value") == permission }
            if (row == null || dangerousNew(row) && draft.opt("permission_confirmed") != true || app == "claude" && mode == "plan")
                return newLabel("请重新选择并确认权限", "Choose and confirm permissions again.")
        }
        return null
    }

    fun applyTo(body: JSONObject) {
        issue?.let { error(it) }
        if (folder.isNotEmpty()) {
            body.remove("projectless")
            body.put("folder","").put("new_folder",folder)
        }
        val settings = JSONObject()
        if (explicit.isNotEmpty() || level.isNotEmpty() || speed.isNotEmpty()) {
            settings.put("model", requireNotNull(model).getString("id")).put("effort", if (level.isEmpty()) JSONObject.NULL else level)
        }
        when (mode) {
            "plan" -> settings.put("mode", "plan")
            "managed" -> settings.put("managed", true)
            "goal" -> {
                require(body.string("text").isNotBlank()) { newLabel("请输入目标", "Enter a goal.") }
                settings.put("goal", true)
            }
        }
        if (speed.isNotEmpty()) settings.put("speed", speed)
        if (settings.length() > 0) body.put("settings", settings)
        if (permission.isNotEmpty()) body.put("permission", permission).put("permission_confirmed", draft.optBoolean("permission_confirmed"))
    }
}

internal fun WorkspaceState.firstOptions(catalog: AgentCatalogSnapshot) =
    NewChatOptions(key?.app.orEmpty(), JSONObject(newData), JSONObject(saved), catalog, newCurrent)

internal fun JSONObject.hasNewExtras() = listOf("uploads", "references").any { (optJSONArray(it)?.length() ?: 0) > 0 }
