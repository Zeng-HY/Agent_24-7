package com.pocketagentdesk.teleply

import android.content.ClipData
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Matrix
import androidx.core.content.FileProvider
import java.io.File
import java.util.UUID
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

class ShareFileProvider:FileProvider()

fun safeShareName(name:String):String {
    val base=name.substringAfterLast('/').substringAfterLast('\\').filter { !it.isISOControl() }.take(180).ifBlank { "file" }
    val safe=if(base in listOf(".","..")) "file" else base
    return safe
}
fun shareMime(name:String):String=when(name.substringAfterLast('.',"").lowercase()) {
    "xlsx" -> "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
    "pptx" -> "application/vnd.openxmlformats-officedocument.presentationml.presentation"
    "docx" -> "application/vnd.openxmlformats-officedocument.wordprocessingml.document"
    "pdf" -> "application/pdf";"png" -> "image/png";"jpg","jpeg" -> "image/jpeg";"webp" -> "image/webp"
    // HTML goes as a web page, so a browser opens it as one (user's choice, 2026-10-24).
    "html","htm" -> "text/html"
    "txt","md","csv","json","py","kt","js","ts","yaml","yml","xml" -> "text/plain"
    else -> "application/octet-stream"
}
/** The folder of picked pictures' previews (their tiles, and tapped, the large view): in the app's caches. */
const val PhotoFolder="teleply-photos"

/**
 * A picked picture's preview (user 10-27, as on the iPhone): at most 1600 px on its longer side, turned as the camera
 * held it, as a JPEG in the caches' [PhotoFolder]. Its path, or null when the picture cannot be read: its tile then
 * shows the icon and name. The system's ExifInterface is sound from Android 8, the app's minimum (lint asks for androidx's).
 */
@android.annotation.SuppressLint("ExifInterface")
fun photoPreview(context:Context,source:File):String? = runCatching {
    val bounds=BitmapFactory.Options().apply { inJustDecodeBounds=true }
    BitmapFactory.decodeFile(source.path,bounds)
    val longest=maxOf(bounds.outWidth,bounds.outHeight)
    if(longest<=0) return null
    var sample=1
    while(longest/(sample*2)>=1600) sample*=2
    val decoded=BitmapFactory.decodeFile(source.path,BitmapFactory.Options().apply { inSampleSize=sample }) ?: return null
    val scale=minOf(1f,1600f/maxOf(decoded.width,decoded.height))
    val turn=when(android.media.ExifInterface(source.path).getAttributeInt(android.media.ExifInterface.TAG_ORIENTATION,android.media.ExifInterface.ORIENTATION_NORMAL)) {
        android.media.ExifInterface.ORIENTATION_ROTATE_90 -> 90f;android.media.ExifInterface.ORIENTATION_ROTATE_180 -> 180f;android.media.ExifInterface.ORIENTATION_ROTATE_270 -> 270f;else -> 0f
    }
    val sized=Bitmap.createBitmap(decoded,0,0,decoded.width,decoded.height,Matrix().apply { postScale(scale,scale);postRotate(turn) },true)
    // JPEG keeps no transparency: a see-through picture is laid on white, not black.
    val flat=if(!sized.hasAlpha()) sized else androidx.core.graphics.createBitmap(sized.width,sized.height).also { Canvas(it).apply { drawColor(android.graphics.Color.WHITE);drawBitmap(sized,0f,0f,null) } }
    val file=File(File(context.cacheDir,PhotoFolder).apply { mkdirs() },UUID.randomUUID().toString()+".jpg")
    file.outputStream().use { check(flat.compress(Bitmap.CompressFormat.JPEG,80,it)) }
    file.path
}.getOrNull()

/**
 * Shrinks a large JPEG/HEIC/HEIF camera photo before upload so its longer side is 2560 px, upright as the camera held
 * it, saved as JPEG (quality 85) beside [source]. Returns null for PNG/GIF/WebP, photos already <= 2560 px, or any
 * decode/write failure so the original file is uploaded unchanged.
 */
@android.annotation.SuppressLint("ExifInterface")
fun shrinkForUpload(context:Context,source:File,name:String):Pair<File,String>? {
    val ext=name.substringAfterLast('.',"").lowercase()
    if(ext !in setOf("jpg","jpeg","heic","heif")) return null
    var outFile:File?=null
    return runCatching {
        val bounds=BitmapFactory.Options().apply { inJustDecodeBounds=true }
        BitmapFactory.decodeFile(source.path,bounds)
        val longest=maxOf(bounds.outWidth,bounds.outHeight)
        if(longest<=2560) return null
        var sample=1
        while(longest/(sample*2)>=2560) sample*=2
        val decoded=BitmapFactory.decodeFile(source.path,BitmapFactory.Options().apply { inSampleSize=sample }) ?: return null
        val decLongest=maxOf(decoded.width,decoded.height)
        if(decLongest<=0) { decoded.recycle();return null }
        val targetW=if(decoded.width>=decoded.height) 2560 else ((decoded.width.toLong()*2560L+decLongest/2)/decLongest).toInt().coerceAtLeast(1)
        val targetH=if(decoded.height>=decoded.width) 2560 else ((decoded.height.toLong()*2560L+decLongest/2)/decLongest).toInt().coerceAtLeast(1)
        val scaled=if(decoded.width==targetW && decoded.height==targetH) decoded else Bitmap.createScaledBitmap(decoded,targetW,targetH,true)
        if(scaled!==decoded) decoded.recycle()
        val turn=when(android.media.ExifInterface(source.path).getAttributeInt(android.media.ExifInterface.TAG_ORIENTATION,android.media.ExifInterface.ORIENTATION_NORMAL)) {
            android.media.ExifInterface.ORIENTATION_ROTATE_90 -> 90f;android.media.ExifInterface.ORIENTATION_ROTATE_180 -> 180f;android.media.ExifInterface.ORIENTATION_ROTATE_270 -> 270f;else -> 0f
        }
        val upright=if(turn==0f) scaled else Bitmap.createBitmap(scaled,0,0,scaled.width,scaled.height,Matrix().apply { postRotate(turn) },true)
        if(upright!==scaled) scaled.recycle()
        val flat=if(!upright.hasAlpha()) upright else androidx.core.graphics.createBitmap(upright.width,upright.height).also { Canvas(it).apply { drawColor(android.graphics.Color.WHITE);drawBitmap(upright,0f,0f,null) } }
        if(flat!==upright) upright.recycle()
        val stem=safeShareName(name).substringBeforeLast('.').ifBlank { "photo" }
        val newName="$stem-2560.jpg"
        // Review 12-06: a file of its own for each upload (two photos picked at once may share a name); only the
        // name the computer is given is "<stem>-2560.jpg".
        val file=File.createTempFile("shrunk-",".jpg",source.parentFile ?: context.cacheDir)
        outFile=file
        try {
            file.outputStream().use { check(flat.compress(Bitmap.CompressFormat.JPEG,85,it)) }
        } finally {
            flat.recycle()
        }
        file to newName
    }.onFailure { outFile?.delete() }.getOrNull()
}

/** A preview drawn small for its tile, about [px] on its shorter side; null once it is gone (the system may clear caches). */
fun photoThumbnail(path:String,px:Int):Bitmap? = runCatching {
    val bounds=BitmapFactory.Options().apply { inJustDecodeBounds=true }
    BitmapFactory.decodeFile(path,bounds)
    var sample=1
    while(minOf(bounds.outWidth,bounds.outHeight)/(sample*2)>=px) sample*=2
    BitmapFactory.decodeFile(path,BitmapFactory.Options().apply { inSampleSize=sample })
}.getOrNull()

/**
 * A picture to look at over the whole window: sampled down until its longer side is under 4096 px, so a large photo
 * neither runs the phone out of memory nor goes past what the screen can draw. Null once it is gone.
 */
fun photoLarge(path:String):Bitmap? = runCatching {
    val bounds=BitmapFactory.Options().apply { inJustDecodeBounds=true }
    BitmapFactory.decodeFile(path,bounds)
    var sample=1
    while(maxOf(bounds.outWidth,bounds.outHeight)/sample>=4096) sample*=2
    BitmapFactory.decodeFile(path,BitmapFactory.Options().apply { inSampleSize=sample })
}.getOrNull()

/** The folder of pictures sent with messages, fetched from the computer: one folder per picture, by its id. */
const val SentPictureFolder="teleply-sent-pictures"

/** A picture's preview goes with its row, removed or sent: only a file of ours, in the previews' folder. */
fun dropPhotoPreview(path:String) {
    if(path.isBlank()) return
    val file=File(path)
    if(file.parentFile?.name==PhotoFolder && file.name.endsWith(".jpg")) file.delete()
}

object PlatformFiles {
    fun cleanExpired(context:Context,now:Long=System.currentTimeMillis()) {
        val root=File(context.cacheDir,"share").canonicalFile
        root.listFiles()?.filter { it.isDirectory && runCatching { UUID.fromString(it.name) }.isSuccess && it.canonicalFile.parentFile==root && now-it.lastModified()>24*60*60*1000L }?.forEach { it.deleteRecursively() }
    }
    suspend fun prepare(context:Context,api:ReadApi,key:ChatKey,id:String,name:String,valid:()->Boolean,cached:File?=null):File=withContext(Dispatchers.IO) {
        cleanExpired(context)
        val root=File(context.cacheDir,"share").apply { mkdirs() }.canonicalFile
        val folder=File(root,UUID.randomUUID().toString()).apply { check(mkdir()) }
        val file=File(folder,safeShareName(name))
        try {
            // A file already kept on this phone (§7) is copied, not downloaded again.
            if(cached!=null && cached.isFile) {
                cached.inputStream().use { input -> file.outputStream().use { output -> input.copyTo(output) } }
            } else file.outputStream().use { output ->
                val guarded=object:java.io.FilterOutputStream(output) {
                    override fun write(buffer:ByteArray,offset:Int,length:Int) { check(valid()) { "会话已切换，分享已取消" };out.write(buffer,offset,length) }
                }
                api.downloadTo(key.device,key.chat,id,guarded)
            }
            check(valid()) { "会话已切换，分享已取消" }
            file
        } catch(e:Exception) { file.delete();folder.delete();throw e }
    }
    fun intent(context:Context,file:File,open:Boolean):Intent {
        val uri=FileProvider.getUriForFile(context,context.packageName+".files",file)
        val mime=shareMime(file.name)
        return Intent(if(open) Intent.ACTION_VIEW else Intent.ACTION_SEND).apply {
            if(open) setDataAndType(uri,mime) else { type=mime;putExtra(Intent.EXTRA_STREAM,uri) }
            clipData=ClipData.newUri(context.contentResolver,file.name,uri)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
    }
    /** An empty file the camera app writes the photo into (拍照); cleaned after a day like shared copies. */
    fun captureUri(context:Context):android.net.Uri {
        val root=File(context.cacheDir,"share").apply { mkdirs() }.canonicalFile
        val folder=File(root,UUID.randomUUID().toString()).apply { check(mkdir()) }
        return FileProvider.getUriForFile(context,context.packageName+".files",File(folder,"photo-${System.currentTimeMillis()}.jpg"))
    }
    fun launch(context:Context,file:File,open:Boolean) {
        context.startActivity(Intent.createChooser(intent(context,file,open),if(open) "选择打开方式" else "分享文件").addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
    }
}
