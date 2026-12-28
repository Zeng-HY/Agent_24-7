package com.pocketagentdesk.teleply

import android.content.Context
import android.net.Uri
import android.provider.OpenableColumns
import android.webkit.MimeTypeMap
import java.io.InputStream
import java.io.OutputStream
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive

internal enum class PhoneKind { Image, Video, Audio, File }

internal fun PhoneKind.label(): String = when (this) {
    PhoneKind.Image -> newLabel("图片", "Image")
    PhoneKind.Video -> newLabel("视频", "Video")
    PhoneKind.Audio -> newLabel("音频", "Audio")
    PhoneKind.File -> newLabel("文件", "File")
}

internal data class PhoneFile(val uri: Uri, val name: String, val kind: PhoneKind, val size: Long?) {
    val image get() = kind == PhoneKind.Image
    fun checkSize(imageLimit: Long) {
        size?.takeIf { it >= 0 }?.let { checkUploadSize(it, image, imageLimit) }
    }
}

private val videoExtensions = setOf("mp4", "mov", "m4v", "mkv", "webm", "avi", "mpeg", "mpg", "3gp", "3g2", "wmv", "mts")
private val audioExtensions = setOf("m4a", "mp3", "wav", "aac", "caf", "amr", "ogg", "oga", "opus", "flac", "aif", "aiff", "wma", "m4b")
private val photoTypes = setOf("image/jpeg", "image/png", "image/webp", "image/heic", "image/heif",
    "image/gif", "image/bmp", "image/avif")
private val photoExtensions = setOf("jpg", "jpeg", "png", "webp", "gif", "heif", "heic", "avif", "bmp")

// Selecting a picture in Documents still means "send as a file". Audio/video win
// over an image hint, even with a provider that reports a generic type or wrong suffix.
internal fun phoneKind(mime: String, name: String, photos: Boolean): PhoneKind {
    val type = mime.substringBefore(';').trim().lowercase()
    val ext = fileExtension(name)
    return when {
        type.startsWith("video/") -> PhoneKind.Video
        type.startsWith("audio/") -> PhoneKind.Audio
        ext in videoExtensions -> PhoneKind.Video
        ext in audioExtensions -> PhoneKind.Audio
        photos && (type in photoTypes || ext in photoExtensions &&
            type in setOf("", "*/*", "application/octet-stream", "image/*")) -> PhoneKind.Image
        else -> PhoneKind.File
    }
}

/** Run only after the caller validated the URI and its individual read grant. */
internal fun Context.describePhoneFile(uri: Uri, photos: Boolean, hint: String = ""): PhoneFile {
    val reported = runCatching { contentResolver.getType(uri) }.getOrNull().orEmpty().substringBefore(';').trim().lowercase()
    var name = ""
    var size: Long? = null
    runCatching {
        contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE), null, null, null)?.use { cursor ->
            if (cursor.moveToFirst()) {
                val n = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                if (n >= 0) name = cursor.getString(n).orEmpty()
                val bytes = cursor.getColumnIndex(OpenableColumns.SIZE)
                if (bytes >= 0 && !cursor.isNull(bytes)) size = cursor.getLong(bytes)
            }
        }
    }
    name = name.substringAfterLast('/').substringAfterLast('\\')
        .filterNot { it.isISOControl() || it in '\u202a'..'\u202e' || it in '\u2066'..'\u2069' }.trim()
    if (name.isBlank()) name = uri.lastPathSegment.orEmpty().substringAfterLast('/').substringAfterLast('\\')
        .takeIf { it.matches(Regex("""[\p{L}\p{N} _.-]{1,160}\.[A-Za-z0-9]{1,10}""")) }.orEmpty()
    val mime = if ((reported.isEmpty() || reported == "application/octet-stream") && fileExtension(name).isEmpty())
        hint.substringBefore(';').trim().lowercase().ifEmpty { reported } else reported
    val kind = phoneKind(mime, name, photos)
    if (name.isEmpty() || name == "." || name == "..") name = kind.label()
    val suffix = when (mime) {
        "audio/mp4", "audio/x-m4a" -> "m4a"
        "audio/aac" -> "aac"
        "audio/mpeg" -> "mp3"
        "audio/wav", "audio/x-wav" -> "wav"
        "video/mp4" -> "mp4"
        "video/quicktime" -> "mov"
        else -> MimeTypeMap.getSingleton().getExtensionFromMimeType(mime)
    }
    if (!suffix.isNullOrEmpty() && (fileExtension(name).isEmpty() ||
            kind in setOf(PhoneKind.Audio, PhoneKind.Video) && fileExtension(name) in photoExtensions)) {
        name += ".$suffix"
    }
    return PhoneFile(uri, name, kind, size)
}

// Do not invoke any image decoder for a disguised media container. HEIF/AVIF
// also use ISO BMFF, so only reject recognised movie/audio brands.
internal fun mediaSignature(bytes: ByteArray, length: Int): Boolean {
    val header = String(bytes, 0, minOf(length, 16), Charsets.ISO_8859_1)
    return header.startsWith("ID3") || header.startsWith("OggS") || header.startsWith("fLaC") ||
        header.startsWith("caff") || header.startsWith("#!AMR") ||
        header.startsWith("\u001aE\u00df\u00a3") ||
        (header.startsWith("RIFF") && header.drop(8).take(4) in setOf("WAVE", "AVI ")) ||
        (header.drop(4).startsWith("ftyp") && header.drop(8).take(4).trim() in
            setOf("isom", "iso2", "mp41", "mp42", "qt", "M4A", "M4V", "3gp4", "avc1"))
}

/** Unknown and understated lengths are limited during the local copy, before any network request. */
internal suspend fun copyPhoneFile(input: InputStream, out: OutputStream, image: Boolean, imageLimit: Long) {
    val buffer = ByteArray(65536)
    var count = 0L
    while (true) {
        currentCoroutineContext().ensureActive()
        val n = input.read(buffer)
        if (n < 0) break
        count += n
        checkUploadSize(count, image, imageLimit)
        out.write(buffer, 0, n)
    }
    checkUploadSize(count, image, imageLimit)
}
