package com.pocketagentdesk.teleply

import java.io.ByteArrayOutputStream
import org.junit.Assert.*
import org.junit.Test

class NativeTombstoneTest {
    private class Proto : ByteArrayOutputStream() {
        fun varint(value: Int) {
            var n = value
            while (n >= 128) {
                write((n and 127) or 128)
                n = n ushr 7
            }
            write(n)
        }
        fun number(field: Int, n: Int) {
            varint(field shl 3)
            varint(n)
        }
        fun bytes(field: Int, payload: ByteArray) {
            varint((field shl 3) or 2)
            varint(payload.size)
            write(payload)
        }
        fun string(field: Int, text: String) = bytes(field, text.encodeToByteArray())
        fun message(field: Int, body: Proto.() -> Unit) = bytes(field, Proto().apply(body).toByteArray())
        fun thread(id: Int, name: String) = message(16) {
            message(2) {
                number(1, id)
                string(2, name)
                message(3) { string(1, "private register") }
                message(5) { string(4, "private memory") }
                repeat(42) {
                    message(4) {
                        number(1, 0xa1b2c3)
                        string(4, "bar")
                        number(5, 120)
                        string(6, "libfoo.so")
                        string(8, "abcdef")
                    }
                }
            }
            number(1, id)
        }
    }
    private fun report(bytes: ByteArray) = NativeTombstone.report { bytes.inputStream() }

    @Test fun onlySelectedFieldsAndCrashingThreadReachReport() {
        val bytes = Proto().apply {
            thread(2, "private other thread")
            thread(7, "worker")
            number(6, 7)
            string(9, "app")
            string(9, "private argument")
            message(10) {
                number(1, 11)
                string(2, "SIGSEGV")
                number(3, 1)
                string(4, "SEGV_MAPERR")
                number(8, 1)
                number(9, 0xabcd)
            }
            string(14, "abort")
            for (cause in listOf("first", "second")) message(15) { string(1, cause) }
            for (field in 17..19) message(field) { string(1, "private") }
            number(100, 300)
            varint((101 shl 3) or 1)
            write(ByteArray(8) { -1 })
            varint((102 shl 3) or 5)
            write(ByteArray(4) { -1 })
        }.toByteArray()
        val lines = report(bytes).lines()
        assertEquals(listOf("进程命令：app", "信号：11 SIGSEGV (1 SEGV_MAPERR) 故障地址：0xabcd",
            "abort message：abort", "cause：first", "cause：second", "崩溃线程：7 worker"), lines.take(6))
        val frames = (0..39).map {
            "#${it.toString().padStart(2, '0')} pc 0000000000a1b2c3  libfoo.so (bar+120) BuildId: abcdef"
        }
        assertEquals(frames, lines.drop(6))
    }

    @Test fun inputAndOutputStayWithinByteLimits() {
        val long = "测😀".repeat(9000)
        val result = report(Proto().apply { string(14, long) }.toByteArray())
        assertTrue(result.encodeToByteArray().size in 16381..16384)
        assertTrue(("abort message：" + long).startsWith(result))
        val limit = NativeTombstone.inputLimit
        val input = Proto().apply { bytes(18, ByteArray(limit)) }.toByteArray().inputStream()
        val size = input.available()
        assertEquals("原生崩溃记录读不出来", NativeTombstone.report { input })
        assertEquals(limit, size - input.available())
    }

    @Test fun aRecordCutAtTheLimitKeepsWhatComesBeforeTheCut() {
        val bytes = Proto().apply {
            number(6, 7)
            message(10) { number(1, 6); string(2, "SIGABRT") }
            string(14, "abort")
            thread(7, "main")
            bytes(18, ByteArray(NativeTombstone.inputLimit))
        }.toByteArray()
        val lines = report(bytes).lines()
        assertEquals(listOf("信号：6 SIGABRT (0 )", "abort message：abort", "崩溃线程：7 main"), lines.take(3))
        assertEquals(43, lines.size)
    }

    @Test fun malformedWireDataFallsBack() {
        for (bad in listOf(byteArrayOf(48, -128), byteArrayOf(114, 9, 65),
                byteArrayOf(82, 2, 18, 3), ByteArray(10) { -1 })) {
            assertEquals("原生崩溃记录读不出来", report(bad))
        }
    }

    @Test fun onlyOurValidSummaryAppearsInReport() {
        val own = CrashRules.stateSummary("打开页面")
        assertEquals("teleply:打开页面", own.decodeToString())
        assertTrue(CrashRules.systemActionLine(own).endsWith("：\n打开页面"))
        for (bytes in listOf("157.0.8103.50".encodeToByteArray(), "157.0.8103.50".encodeToByteArray() + byteArrayOf(0, -1), own + byteArrayOf(-1))) {
            assertNull(CrashRules.readStateSummary(bytes))
            assertEquals("", CrashRules.systemActionLine(bytes))
        }
    }

    @Test fun stateSummaryKeepsWholeUtf8Characters() {
        for (character in listOf("A", "测", "😀")) {
            val width = character.encodeToByteArray().size
            for (room in 0..width) {
                val prefix = "x".repeat(128 - CrashRules.stateSummary("").size - room)
                val summary = CrashRules.stateSummary(prefix + character + "后续")
                assertTrue(summary.size <= 128)
                assertEquals(prefix + if (room == width) character else "", CrashRules.readStateSummary(summary))
            }
        }
        assertEquals("操作", CrashRules.readStateSummary(CrashRules.stateSummary("操作\n后续")))
    }
}
