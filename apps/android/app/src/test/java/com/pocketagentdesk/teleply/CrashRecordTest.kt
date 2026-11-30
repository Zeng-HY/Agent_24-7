package com.pocketagentdesk.teleply

import android.app.ApplicationExitInfo.*
import org.junit.Assert.*
import org.junit.Test

class CrashRecordTest {
    @Test fun exitReasonsRespectVisibility() {
        val always = setOf(REASON_CRASH, REASON_CRASH_NATIVE, REASON_ANR, REASON_INITIALIZATION_FAILURE)
        val conditional = setOf(REASON_LOW_MEMORY, REASON_SIGNALED, REASON_EXCESSIVE_RESOURCE_USAGE,
            REASON_DEPENDENCY_DIED, REASON_OTHER, REASON_UNKNOWN)
        for (importance in listOf(100, 101, 125, 200, 201, 230, 300, 400)) {
            for (reason in 0..32) {
                assertEquals("reason=$reason importance=$importance",
                    reason in always || (reason in conditional && importance <= 100),
                    CrashRules.reason(reason, importance) != null)
            }
        }
    }

    @Test fun cachedRecordsUseForegroundRule() {
        fun record(reason: String, importance: Int) = CrashRules.report(0, reason,
            CrashRules.processDetails("test", importance, 0, 0, 0, null), emptyList())
        assertFalse(CrashRules.keepCached(record("其他原因", 125)))
        assertTrue(CrashRules.keepCached(record("其他原因", 100)))
        assertTrue(CrashRules.keepCached(record("原生崩溃", 125)))
    }

    @Test fun firstLaunchAndSeenBoundaries() {
        val window = 3L * 24 * 60 * 60 * 1000
        val now = window * 4
        assertTrue(CrashRules.recent(now - window, null, now))
        assertFalse(CrashRules.recent(now - window - 1, null, now))
        assertFalse(CrashRules.recent(10, 10, now))
        assertTrue(CrashRules.recent(11, 10, now))
    }

    @Test fun operationsAreSingleLinesWithTimeAndBoundedLength() {
        var notes = emptyList<String>()
        for (i in 1..22) notes = CrashRules.append(notes, 0, "操作$i " + "长".repeat(150) + "\n附加")
        assertEquals(20, notes.size)
        assertTrue(notes.first().startsWith(CrashRules.date(0) + " 操作3 "))
        assertTrue(notes.last().contains("操作22 "))
        assertTrue(notes.all { it.length == 100 && '\n' !in it })
    }

    @Test fun matchesOnlyJavaWithinStrictWindowInEitherDirection() {
        val crash = CrashRules.report(100000, "Java 崩溃", "线程：main", listOf("打开对话"), "堆栈：\n异常")
        for (delta in listOf(-15000, -14999, 0, 14999, 15000)) {
            val time = crash.time + delta
            val report = CrashRules.systemReport(time, crash.reason, "进程：测试", emptyList(), crash, "无关")
            assertEquals(kotlin.math.abs(delta) < 15000, "堆栈：" in report.body)
            assertFalse("无关" in report.body)
            assertEquals(1, report.body.lines().count { it == "最近的操作：" })
        }
        val native = CrashRules.systemReport(crash.time, "原生崩溃", "status：1", listOf("回到前台"), crash, "无关")
        assertEquals("时间：${CrashRules.date(crash.time)}\n原因：原生崩溃\nstatus：1\n最近的操作：\n回到前台", native.body)
    }

    @Test fun systemFields() {
        assertEquals("进程：测试\nimportance：100\npss：32 KB\nrss：64 KB\nstatus：1\n说明：异常",
            CrashRules.processDetails("测试", 100, 32, 64, 1, "异常"))
    }

    @Test fun stackAndAnrTraceRespectUtf8ByteLimit() {
        val long = "a" + "长".repeat(50000)
        val stack = CrashRules.stack(IllegalStateException(long))
        assertTrue(stack.startsWith("java.lang.IllegalStateException: a"))
        assertTrue(stack.toByteArray().size in CrashRules.limit - 3..CrashRules.limit)
        val clipped = CrashRules.clipped(long)
        assertTrue(clipped.toByteArray().size in CrashRules.limit - 3..CrashRules.limit)
        assertTrue(long.startsWith(clipped))
        val report = CrashRules.systemReport(0, "应用无响应", "进程：测试", listOf("进入后台"), null, long)
        assertEquals("时间：${CrashRules.date(0)}\n原因：应用无响应\n进程：测试\nANR trace：\n$clipped\n最近的操作：\n进入后台", report.body)
    }
}
