package com.pocketagentdesk.teleply

import android.app.ActivityManager
import android.app.ApplicationExitInfo
import android.content.Context
import android.os.Build
import android.webkit.WebView
import java.io.File
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.concurrent.Executors
import kotlinx.coroutines.flow.MutableStateFlow

internal data class ExitReport(val time: Long, val reason: String, val body: String) {
    val summary get() = "${CrashRules.date(time)}  $reason"
}

internal object CrashRules {
    const val limit = 48 * 1024
    private const val threeDays = 3L * 24 * 60 * 60 * 1000
    private val format = DateTimeFormatter.ofPattern("yyyy-MM-dd HH:mm:ss")
    fun date(time: Long): String = format.format(Instant.ofEpochMilli(time).atZone(ZoneId.systemDefault()))
    fun recent(time: Long, seen: Long?, now: Long) =
        if (seen == null) time in (now - threeDays)..now else time > seen
    fun paired(javaTime: Long, exitTime: Long) = kotlin.math.abs(javaTime - exitTime) < 15_000
    private val conditionalReasons = mapOf(
        ApplicationExitInfo.REASON_LOW_MEMORY to "内存不足",
        ApplicationExitInfo.REASON_SIGNALED to "收到信号",
        ApplicationExitInfo.REASON_EXCESSIVE_RESOURCE_USAGE to "资源占用过高",
        ApplicationExitInfo.REASON_DEPENDENCY_DIED to "依赖进程退出",
        ApplicationExitInfo.REASON_OTHER to "其他原因",
        ApplicationExitInfo.REASON_UNKNOWN to "原因未知",
    )

    private fun isForeground(importance: Int) =
        importance <= ActivityManager.RunningAppProcessInfo.IMPORTANCE_FOREGROUND

    // Older versions cached the process importance only in the formatted report.
    fun keepCached(report: ExitReport): Boolean {
        if (report.reason !in conditionalReasons.values) return true
        val importance = report.body.lineSequence().firstOrNull { it.startsWith("importance：") }
            ?.removePrefix("importance：")?.toIntOrNull() ?: return false
        return isForeground(importance)
    }

    fun reason(code: Int, importance: Int): String? = when (code) {
        ApplicationExitInfo.REASON_CRASH -> "Java 崩溃"
        ApplicationExitInfo.REASON_CRASH_NATIVE -> "原生崩溃"
        ApplicationExitInfo.REASON_ANR -> "应用无响应"
        ApplicationExitInfo.REASON_INITIALIZATION_FAILURE -> "初始化失败"
        else -> conditionalReasons[code]?.takeIf { isForeground(importance) }
    }

    fun append(notes: List<String>, time: Long, event: String) =
        (notes + "${date(time)} ${event.lineSequence().first()}".take(100)).takeLast(20)

    fun clipped(value: String, limit: Int = CrashRules.limit): String {
        var length = minOf(value.length, limit)
        if (length > 0 && value[length - 1].isHighSurrogate()) length--
        val prefix = value.substring(0, length)
        val bytes = prefix.toByteArray()
        if (bytes.size <= limit) return prefix
        var end = limit
        while ((bytes[end].toInt() and 0xc0) == 0x80) end--
        return String(bytes, 0, end, Charsets.UTF_8)
    }

    private const val summaryPrefix = "teleply:"
    fun stateSummary(event: String) = clipped(summaryPrefix + event.lineSequence().first(), 128).encodeToByteArray()

    fun readStateSummary(bytes: ByteArray?): String? {
        val text = try {
            bytes?.decodeToString(throwOnInvalidSequence = true)
        } catch (_: java.nio.charset.CharacterCodingException) {
            null
        }
        return text?.takeIf { it.startsWith(summaryPrefix) }?.removePrefix(summaryPrefix)?.takeIf { it.isNotEmpty() }
    }

    fun systemActionLine(bytes: ByteArray?) =
        readStateSummary(bytes)?.let { "\n退出前最后的操作（系统记下的）：\n$it" }.orEmpty()

    fun stack(error: Throwable): String {
        // printStackTrace includes suppressed exceptions and causes. Bound the buffer even on OOM.
        val buffer = StringBuilder()
        val writer = object : java.io.Writer() {
            override fun write(chars: CharArray, offset: Int, length: Int) {
                buffer.append(chars, offset, minOf(length, limit - buffer.length))
            }
            override fun flush() {}
            override fun close() {}
        }
        error.printStackTrace(java.io.PrintWriter(writer))
        return clipped(buffer.toString())
    }

    fun processDetails(process: String, importance: Int, pss: Long, rss: Long, status: Int, description: String?) =
        """进程：$process
importance：$importance
pss：$pss KB
rss：$rss KB
status：$status
说明：${description.orEmpty()}"""

    fun systemReport(time: Long, reason: String, details: String, notes: List<String>,
                     java: ExitReport?, trace: String?): ExitReport {
        if (reason == "Java 崩溃" && java != null && paired(java.time, time)) {
            // The Java snapshot already contains the operations at the instant of the crash.
            val snapshot = java.body.substringAfter('\n').substringAfter('\n')
                .lineSequence().dropWhile { !it.startsWith("线程：") }.joinToString("\n")
            return ExitReport(time, reason, "时间：${date(time)}\n原因：$reason\n$details\n$snapshot")
        }
        val diagnostic = if (reason == "应用无响应" && trace != null) "ANR trace：\n" + clipped(trace) else ""
        return report(time, reason, details, notes, diagnostic)
    }

    fun report(time: Long, reason: String, details: String, notes: List<String>, diagnostic: String = "") =
        ExitReport(time, reason, buildString {
            appendLine("时间：${date(time)}")
            appendLine("原因：$reason")
            appendLine(details)
            if (diagnostic.isNotEmpty()) appendLine(diagnostic)
            appendLine("最近的操作：")
            append(notes.joinToString("\n").ifEmpty { "没有记录" })
        })
}

internal object CrashRecord {
    private lateinit var context: Context
    private val worker = Executors.newSingleThreadExecutor()
    private val prefs get() = context.getSharedPreferences("crash_record", Context.MODE_PRIVATE)
    private val javaFile get() = File(context.filesDir, "crash/last-java.txt")
    private fun notes() = prefs.getString("notes", "").orEmpty().lines().filter { it.isNotEmpty() }
    val latest = MutableStateFlow<ExitReport?>(null)
    private var previousNotes = emptyList<String>()

    private fun phoneDetails(): String {
        val web = runCatching { WebView.getCurrentWebViewPackage() }.getOrNull()
        return """这台手机：
现在的应用版本：${BuildConfig.VERSION_NAME} (${BuildConfig.VERSION_CODE})
安卓：${Build.VERSION.RELEASE} (API ${Build.VERSION.SDK_INT})
设备：${Build.MANUFACTURER} ${Build.MODEL}
网页视图：${web?.packageName ?: "未知"} ${web?.versionName ?: "未知"}"""
    }

    fun install(app: Context) {
        context = app.applicationContext
        val original = Thread.getDefaultUncaughtExceptionHandler()
        Thread.setDefaultUncaughtExceptionHandler { thread, error ->
            try {
                val time = System.currentTimeMillis()
                val details = phoneDetails() + "\n线程：${thread.name}"
                val stack = CrashRules.stack(error)
                val report = CrashRules.report(time, "Java 崩溃", details, notes(), "堆栈：\n$stack")
                val target = javaFile
                target.parentFile!!.mkdirs()
                val temp = File.createTempFile("java-", ".tmp", target.parentFile)
                temp.writeText("$time\n${report.body}")
                android.system.Os.rename(temp.path, target.path)
            } catch (_: Throwable) {
                // Even a failure to record an out-of-memory error must reach Android's handler.
            } finally {
                original?.uncaughtException(thread, error)
            }
        }
        enqueue {
            previousNotes = notes()
            latest.value = prefs.getString("body", null)?.let {
                ExitReport(prefs.getLong("time", 0), prefs.getString("reason", "").orEmpty(), it).takeIf(CrashRules::keepCached)
            }
        }
    }

    private fun enqueue(action: () -> Unit) {
        // A storage failure in diagnostics must not bring down the application.
        worker.execute { runCatching(action) }
    }

    fun note(event: String) {
        if (!::context.isInitialized) return
        val time = System.currentTimeMillis()
        enqueue {
            if (Build.VERSION.SDK_INT >= 30) runCatching {
                context.getSystemService(ActivityManager::class.java)
                    .setProcessStateSummary(CrashRules.stateSummary(event))
            }
            val updated = CrashRules.append(notes(), time, event)
            prefs.edit().putString("notes", updated.joinToString("\n")).commit()
        }
    }

    private fun javaReport(): ExitReport? {
        if (!javaFile.isFile) return null
        return javaFile.bufferedReader().use {
            val time = it.readLine()?.toLongOrNull() ?: return null
            ExitReport(time, "Java 崩溃", it.readText())
        }
    }

    // Called on an IO dispatcher. Queue behind the startup snapshot and any acknowledgement.
    fun pending(): ExitReport? = worker.submit<ExitReport?> {
        val seen = prefs.getLong("seen", 0).takeIf { it > 0 }
        val now = System.currentTimeMillis()
        val report = if (Build.VERSION.SDK_INT >= 30) systemReport(seen, now)
            else javaReport()?.takeIf { seen == null || it.time > seen }
        if (report != null) {
            prefs.edit().putLong("time", report.time).putString("reason", report.reason)
                .putString("body", report.body).commit()
            latest.value = report
        }
        report
    }.get()

    @androidx.annotation.RequiresApi(30)
    private fun systemReport(seen: Long?, now: Long): ExitReport? {
        val manager = context.getSystemService(ActivityManager::class.java)
        val exit = manager.getHistoricalProcessExitReasons(context.packageName, 0, 16)
            .filter { CrashRules.recent(it.timestamp, seen, now) && CrashRules.reason(it.reason, it.importance) != null }
            .maxByOrNull { it.timestamp } ?: return null
        val process = CrashRules.processDetails(exit.processName, exit.importance, exit.pss,
            exit.rss, exit.status, exit.description)
        val java = if (exit.reason == ApplicationExitInfo.REASON_CRASH) javaReport() else null
        val trace = if (exit.reason == ApplicationExitInfo.REASON_ANR) runCatching {
            exit.traceInputStream?.bufferedReader()?.use { reader ->
                val chars = CharArray(CrashRules.limit)
                var count = 0
                while (count < chars.size) {
                    val n = reader.read(chars, count, chars.size - count)
                    if (n <= 0) break
                    count += n
                }
                String(chars, 0, count)
            }
        }.getOrNull() else null
        val details = buildString {
            appendLine(phoneDetails())
            append(process)
            append(CrashRules.systemActionLine(exit.processStateSummary))
            if (Build.VERSION.SDK_INT >= 31 && exit.reason == ApplicationExitInfo.REASON_CRASH_NATIVE) {
                appendLine()
                append(NativeTombstone.report { exit.traceInputStream })
            }
        }
        val eventTime = CrashRules.date(exit.timestamp)
        return CrashRules.systemReport(exit.timestamp, CrashRules.reason(exit.reason, exit.importance)!!,
            details, previousNotes.filter { it.take(19) <= eventTime }, java, trace)
    }

    fun markSeen(report: ExitReport) {
        enqueue {
            if (prefs.edit().putLong("seen", report.time).commit()) javaFile.delete()
        }
    }
}
