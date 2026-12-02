package com.pocketagentdesk.teleply

import java.io.InputStream

internal object NativeTombstone {
    // A real record on the emulator was 334 KB; a phone with web views open has more threads and mappings.
    internal const val inputLimit = 8 * 1024 * 1024
    private const val outputLimit = 16 * 1024
    private const val unreadable = "原生崩溃记录读不出来"

    fun report(open: () -> InputStream?): String = runCatching {
        val bytes = ByteArray(inputLimit)
        var size = 0
        open()?.use { stream ->
            while (size < bytes.size) {
                val count = stream.read(bytes, size, bytes.size - size)
                if (count < 0) break
                require(count > 0)
                size += count
            }
        }
        require(size > 0)
        // A record past the limit is cut. The signal, abort message and threads come before the big mappings and
        // log buffers, so the field the cut falls in only ends the reading; what came before it is kept.
        render(Cursor(bytes, 0, size), cut = size == bytes.size)
    }.getOrDefault(unreadable)

    // Slices share the input. Skipping a length-delimited field never decodes its payload.
    private class Cursor(val bytes: ByteArray, var pos: Int, val end: Int) {
        fun number(): Long {
            var value = 0L
            for (shift in 0..63 step 7) {
                require(pos < end)
                val b = bytes[pos++].toInt() and 255
                require(shift < 63 || b <= 1)
                value = value or ((b and 127).toLong() shl shift)
                if (b < 128) return value
            }
            error("varint")
        }

        private fun advance(n: Long): Int {
            require(n in 0..(end - pos).toLong())
            val start = pos
            pos += n.toInt()
            return start
        }

        fun slice(): Cursor {
            val start = advance(number())
            return Cursor(bytes, start, pos)
        }

        fun string(): String = slice().run {
            String(bytes, pos, minOf(end - pos, outputLimit + 4), Charsets.UTF_8)
        }

        // [cut]: this message was cut off at the read limit, so a field running past its end stops the reading
        // instead of failing it. Messages inside are always whole slices, so they are read strictly.
        fun fields(cut: Boolean = false, read: Cursor.(Long) -> Boolean) {
            val cursor = Cursor(bytes, pos, end)
            with(cursor) {
                while (pos < end) {
                    try {
                        val tag = number()
                        require(tag in 8..0xffff_ffffL)
                        if (!read(tag)) when ((tag and 7).toInt()) {
                            0 -> number()
                            1 -> advance(8)
                            2 -> advance(number())
                            5 -> advance(4)
                            else -> error("wire type")
                        }
                    } catch (failure: Exception) {
                        if (!cut) throw failure
                        break
                    }
                }
            }
        }
    }

    private fun render(root: Cursor, cut: Boolean): String {
        val out = StringBuilder()
        fun line(value: String) {
            if (out.length < outputLimit) out.appendLine(value.take(outputLimit - out.length))
        }
        var tid: Long? = null
        var firstCommand = true
        root.fields(cut) { tag ->
            when (tag) {
                48L -> tid = number()
                74L -> {
                    if (!firstCommand) return@fields false
                    line("进程命令：" + string())
                    firstCommand = false
                }
                82L -> line(signal(slice()))
                114L -> line("abort message：" + string())
                122L -> slice().fields cause@{ field ->
                    if (field != 10L) return@cause false
                    line("cause：" + string())
                    true
                }
                else -> return@fields false
            }
            true
        }
        root.fields(cut) { tag ->
            if (tag != 130L) return@fields false
            var key = 0L
            var thread: Cursor? = null
            slice().fields entry@{ field ->
                when (field) {
                    8L -> key = number()
                    18L -> thread = slice()
                    else -> return@entry false
                }
                true
            }
            if (key == tid) thread?.let { renderThread(it, key, ::line) }
            true
        }
        require(out.isNotEmpty())
        return CrashRules.clipped(out.toString().trimEnd(), outputLimit)
    }

    private fun signal(message: Cursor): String {
        var number = 0
        var name = ""
        var code = 0
        var codeName = ""
        var hasAddress = false
        var address = 0L
        message.fields { tag ->
            when (tag) {
                8L -> number = number().toInt()
                18L -> name = string()
                24L -> code = number().toInt()
                34L -> codeName = string()
                64L -> hasAddress = number() != 0L
                72L -> address = number()
                else -> return@fields false
            }
            true
        }
        return "信号：$number $name ($code $codeName)" +
            if (hasAddress) " 故障地址：0x${address.toULong().toString(16)}" else ""
    }

    private fun renderThread(thread: Cursor, tid: Long, line: (String) -> Unit) {
        var id = tid
        var name = ""
        thread.fields { tag ->
            when (tag) {
                8L -> id = number()
                18L -> name = string()
                else -> return@fields false
            }
            true
        }
        if (id != tid) return
        line("崩溃线程：$id $name")
        var index = 0
        thread.fields { tag ->
            if (tag != 34L || index >= 40) return@fields false
            line(frame(slice(), index++))
            true
        }
    }

    private fun frame(message: Cursor, index: Int): String {
        var pc = 0L
        var function = ""
        var offset = 0L
        var file = ""
        var buildId = ""
        message.fields { tag ->
            when (tag) {
                8L -> pc = number()
                34L -> function = string()
                40L -> offset = number()
                50L -> file = string()
                66L -> buildId = string()
                else -> return@fields false
            }
            true
        }
        return buildString {
            append("#${index.toString().padStart(2, '0')} pc ${pc.toULong().toString(16).padStart(16, '0')}  $file")
            if (function.isNotEmpty()) append(" ($function+${offset.toULong()})")
            if (buildId.isNotEmpty()) append(" BuildId: $buildId")
        }
    }
}
