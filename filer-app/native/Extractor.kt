package com.chako.filer_app

import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.BufferedInputStream
import java.io.File
import java.io.FilterOutputStream
import java.io.InputStream
import java.io.OutputStream
import java.nio.charset.Charset
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import com.github.junrar.Archive
import com.github.junrar.exception.UnsupportedRarV5Exception
import net.lingala.zip4j.ZipFile
import org.apache.commons.compress.PasswordRequiredException
import org.apache.commons.compress.archivers.sevenz.SevenZFile
import org.apache.commons.compress.archivers.tar.TarArchiveInputStream
import org.apache.commons.compress.compressors.bzip2.BZip2CompressorInputStream
import org.apache.commons.compress.compressors.gzip.GzipCompressorInputStream
import org.apache.commons.compress.compressors.xz.XZCompressorInputStream

/** 端末内の圧縮ファイルの解凍。裏のスレッドで動かし、Flutter から状況を聞きに来る */
object Extractor {
    private const val MARGIN = 300L * 1024 * 1024 // 解凍しても、これだけは空きを残す
    private val SUFFIXES = listOf(".tar.gz", ".tar.bz2", ".tar.xz", ".tar", ".tgz", ".zip", ".cbz", ".rar", ".cbr", ".7z", ".cb7")

    private class Fail(msg: String, val code: String = "") : Exception(msg)
    private class Cancel : RuntimeException()

    private class Job {
        @Volatile var bytes = 0L
        @Volatile var total = 0L
        @Volatile var done = false
        @Volatile var cancel = false
        @Volatile var cancelled = false
        @Volatile var error = ""
        @Volatile var code = ""
        @Volatile var dst = ""
    }

    private val jobs = ConcurrentHashMap<String, Job>()

    fun handle(call: MethodCall, result: MethodChannel.Result): Boolean {
        when (call.method) {
            "extractStart" -> {
                val src = File(call.argument<String>("src") ?: "")
                val password = call.argument<String>("password") ?: ""
                val id = UUID.randomUUID().toString()
                val job = Job()
                jobs[id] = job
                Thread { work(job, src, password) }.start()
                result.success(id)
            }
            "zipStart" -> {
                val srcs = (call.argument<List<String>>("srcs") ?: listOf()).map { File(it) }
                val dst = File(call.argument<String>("dst") ?: "")
                val id = UUID.randomUUID().toString()
                val job = Job()
                jobs[id] = job
                Thread { zip(job, srcs, dst) }.start()
                result.success(id)
            }
            "extractStatus" -> {
                val j = jobs[call.argument<String>("id") ?: ""]
                result.success(if (j == null) null else mapOf("bytes" to j.bytes, "total" to j.total, "done" to j.done,
                    "cancelled" to j.cancelled, "error" to j.error, "code" to j.code, "dst" to j.dst))
                if (j != null && j.done) jobs.remove(call.argument<String>("id"))
            }
            "extractCancel" -> {
                jobs[call.argument<String>("id") ?: ""]?.cancel = true
                result.success(true)
            }
            else -> return false
        }
        return true
    }

    private fun work(job: Job, src: File, password: String) {
        val name = src.name
        val ext = SUFFIXES.firstOrNull { name.lowercase().endsWith(it) }
        val parent = src.parentFile
        var tmp: File? = null
        try {
            if (ext == null || parent == null || !src.isFile) throw Fail("解凍できる圧縮ファイルではありません")
            var stem = name.dropLast(ext.length).trim()
            if (stem.isEmpty() || stem == "." || stem == "..") stem = "解凍"
            // 書き終わるまでは隠しフォルダ
            val t = File(parent, ".fmpart_" + UUID.randomUUID().toString().take(12))
            if (!t.mkdir()) throw Fail("ここには書き込めません")
            tmp = t
            when (ext) {
                ".zip", ".cbz" -> unzip(job, src, t, password)
                ".7z", ".cb7" -> un7z(job, src, t, password)
                ".rar", ".cbr" -> unrar(job, src, t, password)
                else -> untar(job, src, t, ext)
            }
            val inside = t.list() ?: emptyArray()
            if (inside.isEmpty()) throw Fail("中身がありませんでした")
            // 中が同じ名前のフォルダ1つだけなら、二重にしない
            val only = File(t, stem)
            val take = if (inside.size == 1 && inside[0] == stem && only.isDirectory) only else t
            var dst = File(parent, stem)
            var i = 2
            while (dst.exists()) dst = File(parent, "$stem (${i++})")
            if (!take.renameTo(dst)) throw Fail("解凍先の名前を付けられませんでした")
            job.dst = dst.absolutePath
        } catch (e: Cancel) {
            job.cancelled = true
        } catch (e: Fail) {
            job.code = e.code
            job.error = e.message ?: "失敗しました"
        } catch (e: OutOfMemoryError) {
            job.error = "この圧縮ファイルは大きすぎて、端末では解凍できません。サーバーに送って解凍してください"
        } catch (e: Throwable) {
            job.error = "解凍できませんでした: " + (e.message ?: e.javaClass.simpleName)
        } finally {
            tmp?.deleteRecursively()
            job.done = true
        }
    }

    // 縮まない形式は、そのまま入れる（速い）
    private val STORED = setOf("jpg", "jpeg", "png", "gif", "webp", "heic", "mp4", "mkv", "mov", "webm",
        "mp3", "m4a", "aac", "flac", "ogg", "opus", "zip", "7z", "rar", "gz", "xz", "apk")

    private fun isLink(f: File): Boolean = java.nio.file.Files.isSymbolicLink(f.toPath())

    /** 複数のファイル・フォルダを1つの zip にする */
    private fun zip(job: Job, srcs: List<File>, dst: File) {
        val parent = dst.parentFile
        var tmp: File? = null
        try {
            if (parent == null || srcs.isEmpty()) throw Fail("圧縮するものがありません")
            val t = File(parent, ".fmpart_" + UUID.randomUUID().toString().take(12))
            tmp = t
            val items = ArrayList<Pair<File, String>>()
            for (s in srcs) {
                val base = s.parentFile ?: continue
                for (f in s.walkTopDown().onEnter { !isLink(it) }) {
                    if (job.cancel) throw Cancel()
                    if (isLink(f) || f == t) continue
                    val name = f.toRelativeString(base)
                    if (f.isDirectory) items.add(f to "$name/") else if (f.isFile) items.add(f to name)
                }
            }
            job.total = items.sumOf { if (it.first.isFile) it.first.length() else 0L }
            checkSpace(job, parent, job.total)
            java.util.zip.ZipOutputStream(t.outputStream().buffered(256 * 1024)).use { z ->
                val buf = ByteArray(256 * 1024)
                for ((f, name) in items) {
                    if (job.cancel) throw Cancel()
                    val e = java.util.zip.ZipEntry(name)
                    e.time = f.lastModified()
                    z.setLevel(if (f.extension.lowercase() in STORED) 0 else 6)
                    z.putNextEntry(e)
                    if (f.isFile) f.inputStream().use { i ->
                        while (true) {
                            if (job.cancel) throw Cancel()
                            val n = i.read(buf)
                            if (n < 0) break
                            z.write(buf, 0, n)
                            job.bytes += n
                        }
                    }
                    z.closeEntry()
                }
            }
            var out = dst
            var i = 2
            while (out.exists()) out = File(parent, "${dst.nameWithoutExtension} (${i++}).zip")
            if (!t.renameTo(out)) throw Fail("zip の名前を付けられませんでした")
            job.dst = out.absolutePath
        } catch (e: Cancel) {
            job.cancelled = true
        } catch (e: Fail) {
            job.error = e.message ?: "失敗しました"
        } catch (e: Throwable) {
            job.error = "圧縮できませんでした: " + (e.message ?: e.javaClass.simpleName)
        } finally {
            tmp?.delete()
            job.done = true
        }
    }

    /** 書庫の中の名前を base の下のファイルにする。外へ出るものは null */
    private fun safe(base: File, name: String): File? {
        val parts = name.replace('\\', '/').split('/').filter { it.isNotEmpty() && it != "." }
        if (parts.isEmpty() || parts.any { it == ".." || it.contains('\u0000') }) return null
        return File(base, parts.joinToString("/"))
    }

    private fun checkSpace(job: Job, dir: File, need: Long) {
        if (job.cancel) throw Cancel()
        if (need > dir.usableSpace - MARGIN) throw Fail("空き容量が足りません")
    }

    private class Counting(out: OutputStream, val job: Job, val dir: File) : FilterOutputStream(out) {
        private var since = 0L
        override fun write(b: ByteArray, off: Int, len: Int) {
            if (job.cancel) throw Cancel()
            out.write(b, off, len)
            job.bytes += len
            since += len
            if (since > 16 * 1024 * 1024) {
                since = 0
                if (dir.usableSpace < MARGIN) throw Fail("空き容量が足りません")
            }
        }
        override fun write(b: Int) = write(byteArrayOf(b.toByte()), 0, 1)
    }

    private fun save(job: Job, dir: File, input: InputStream, out: File) {
        out.parentFile?.mkdirs()
        Counting(out.outputStream(), job, dir).use { o -> input.copyTo(o, 256 * 1024) }
    }

    // zip4j は ISO_8859_1 を指定しているので、UTF-8 の印がある名前もバイトのまま来る
    private fun utf8(bytes: ByteArray): String? = try {
        Charsets.UTF_8.newDecoder().decode(java.nio.ByteBuffer.wrap(bytes)).toString()
    } catch (e: Exception) {
        null
    }

    private fun strict(bytes: ByteArray, cs: Charset): String? = try {
        cs.newDecoder().decode(java.nio.ByteBuffer.wrap(bytes)).toString()
    } catch (e: Exception) {
        null
    }

    /** UTF-8 でない名前の文字コードを、書庫まるごとで決める（Shift-JIS か 中国語の GBK） */
    private fun legacyCharset(names: List<String>): Charset {
        val sjis = Charset.forName("windows-31j")
        val raws = names.filter { n -> n.all { it.code <= 0xFF } }
            .map { it.toByteArray(Charsets.ISO_8859_1) }
            .filter { utf8(it) == null }
        if (raws.isEmpty()) return sjis
        var bad = 0
        var half = 0
        var wide = 0
        for (r in raws) {
            val t = strict(r, sjis)
            if (t == null) {
                bad++
                continue
            }
            for (c in t) {
                if (c in '\uff61'..'\uff9f') half++ // 半角カナだらけなら、読み違い
                else if (c.code > 127) wide++
            }
        }
        if (bad * 10 <= raws.size && half <= wide) return sjis
        val gbk = Charset.forName("GBK")
        return if (raws.all { strict(it, gbk) != null }) gbk else sjis
    }

    private fun decodeName(raw: String, legacy: Charset): String {
        if (raw.any { it.code > 0xFF }) return raw // すでに読めている
        val bytes = raw.toByteArray(Charsets.ISO_8859_1)
        return utf8(bytes) ?: String(bytes, legacy)
    }

    private fun unzip(job: Job, src: File, dir: File, password: String) {
        val zip = ZipFile(src)
        zip.setCharset(Charsets.ISO_8859_1) // いったん1バイトずつそのまま読む
        try {
            if (zip.isEncrypted) {
                if (password.isEmpty()) throw Fail("パスワードが必要です", "password")
                zip.setPassword(password.toCharArray())
            }
            val headers = zip.fileHeaders
            job.total = headers.sumOf { it.uncompressedSize.coerceAtLeast(0) }
            checkSpace(job, dir, job.total)
            val legacy = legacyCharset(headers.map { it.fileName })
            for (h in headers) {
                if (job.cancel) throw Cancel()
                val n = decodeName(h.fileName, legacy)
                val out = safe(dir, n) ?: continue
                if (h.isDirectory) {
                    out.mkdirs()
                    continue
                }
                try {
                    zip.getInputStream(h).use { save(job, dir, it, out) }
                } catch (e: Cancel) {
                    throw e
                } catch (e: Fail) {
                    throw e
                } catch (e: Exception) {
                    if (h.isEncrypted) throw Fail("パスワードが違うか、壊れています", "password")
                    throw Fail("端末では解凍できない形式か、壊れています。サーバーに送って解凍してみてください")
                }
            }
        } finally {
            zip.close()
        }
    }

    private fun un7z(job: Job, src: File, dir: File, password: String) {
        try {
            val b = SevenZFile.builder().setFile(src)
            if (password.isNotEmpty()) b.setPassword(password.toCharArray())
            b.get().use { z ->
                job.total = z.entries.sumOf { it.size.coerceAtLeast(0) }
                checkSpace(job, dir, job.total)
                val buf = ByteArray(256 * 1024)
                while (true) {
                    val e = z.nextEntry ?: break
                    if (job.cancel) throw Cancel()
                    val out = safe(dir, e.name ?: continue) ?: continue
                    if (e.isDirectory) {
                        out.mkdirs()
                        continue
                    }
                    out.parentFile?.mkdirs()
                    Counting(out.outputStream(), job, dir).use { o ->
                        if (e.hasStream()) {
                            while (true) {
                                val n = z.read(buf)
                                if (n < 0) break
                                o.write(buf, 0, n)
                            }
                        }
                    }
                }
            }
        } catch (e: PasswordRequiredException) {
            throw Fail("パスワードが必要です", "password")
        } catch (e: Cancel) {
            throw e
        } catch (e: Fail) {
            throw e
        } catch (e: Exception) {
            if (password.isNotEmpty()) throw Fail("パスワードが違うか、壊れています", "password")
            throw e
        }
    }

    private fun unrar(job: Job, src: File, dir: File, password: String) {
        try {
            val a = if (password.isEmpty()) Archive(src) else Archive(src, password)
            a.use { rar ->
                val headers = rar.fileHeaders
                if (password.isEmpty() && (rar.isEncrypted || headers.any { it.isEncrypted })) {
                    throw Fail("パスワードが必要です", "password")
                }
                job.total = headers.sumOf { it.fullUnpackSize.coerceAtLeast(0) }
                checkSpace(job, dir, job.total)
                for (h in headers) {
                    if (job.cancel) throw Cancel()
                    val out = safe(dir, h.fileName) ?: continue
                    if (h.isDirectory) {
                        out.mkdirs()
                        continue
                    }
                    out.parentFile?.mkdirs()
                    Counting(out.outputStream(), job, dir).use { rar.extractFile(h, it) }
                }
            }
        } catch (e: UnsupportedRarV5Exception) {
            throw Fail("この rar（RAR5形式）は端末では解凍できません。サーバーに送って解凍してください")
        } catch (e: Cancel) {
            throw e
        } catch (e: Fail) {
            throw e
        } catch (e: Exception) {
            // junrar は中止の例外を包み直すことがある
            if (job.cancel) throw Cancel()
            if (password.isNotEmpty()) throw Fail("パスワードが違うか、壊れています", "password")
            throw e
        }
    }

    private fun untar(job: Job, src: File, dir: File, ext: String) {
        val raw = BufferedInputStream(src.inputStream())
        val input: InputStream = when (ext) {
            ".tar.gz", ".tgz" -> GzipCompressorInputStream(raw)
            ".tar.bz2" -> BZip2CompressorInputStream(raw)
            ".tar.xz" -> XZCompressorInputStream(raw)
            else -> raw
        }
        TarArchiveInputStream(input).use { tar ->
            while (true) {
                val e = tar.nextEntry ?: break
                if (job.cancel) throw Cancel()
                val out = safe(dir, e.name) ?: continue
                if (e.isDirectory) out.mkdirs()
                else if (e.isFile && !e.isSymbolicLink && !e.isLink) save(job, dir, tar, out) // リンクは作らない
            }
        }
    }
}
