package com.chako.cleaner

import android.content.Context
import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import android.graphics.drawable.Drawable
import android.os.Build
import android.os.Environment
import java.io.File
import java.io.RandomAccessFile
import java.nio.file.Files
import java.security.MessageDigest

/** 掃除の種類 */
enum class Cat(val label: String) {
    APK("APK"),
    JUNK("ゴミ"),
    DUP("重複"),
    BIG("大きい"),
    EMPTY("空フォルダ"),
    APPS("アプリ"),
}

/** 一覧の1行（ファイルかフォルダ） */
class Item(
    val file: File,
    val size: Long,
    val title: String,
    val note: String,
    var checked: Boolean,
    val isDir: Boolean = false,
    val group: Int = -1,
    val icon: Drawable? = null,
    val modified: Long = 0L,
)

object Scanner {
    const val BIG_SIZE = 100L * 1024 * 1024
    private const val DUP_MIN = 1L * 1024 * 1024
    private const val FULL_HASH_MAX = 64L * 1024 * 1024

    /** 消してはいけない最上位フォルダ（空でも残す） */
    private val PROTECTED = setOf(
        "Alarms", "Audiobooks", "DCIM", "Documents", "Download", "Movies", "Music",
        "Notifications", "Pictures", "Podcasts", "Recordings", "Ringtones", "Android",
    )

    @Volatile var cancel = false

    fun scan(ctx: Context, progress: (String) -> Unit): Map<Cat, MutableList<Item>> {
        cancel = false
        val root = Environment.getExternalStorageDirectory()
        val apks = ArrayList<File>()
        val big = ArrayList<Item>()
        val junk = ArrayList<Item>()
        val empties = ArrayList<Item>()
        val bySize = HashMap<Long, MutableList<File>>()
        var count = 0
        val dayAgo = System.currentTimeMillis() - 24L * 3600 * 1000

        fun dirSize(d: File): Long = d.walkTopDown().filter { it.isFile }.sumOf { it.length() }

        // 戻り値: このフォルダが（空フォルダしか含まず）空かどうか
        fun walk(dir: File, depth: Int): Boolean {
            if (cancel) return false
            val kids = dir.listFiles() ?: return false
            var empty = true
            val emptyKids = ArrayList<File>()
            for (c in kids) {
                if (cancel) return false
                try {
                    if (Files.isSymbolicLink(c.toPath())) { empty = false; continue }
                } catch (_: Exception) {}
                if (c.isDirectory) {
                    if (depth == 0 && c.name == "Android") { empty = false; continue }
                    if (c.name == ".thumbnails" || c.name == "LOST.DIR") {
                        empty = false
                        val s = dirSize(c)
                        if (s > 0) junk.add(Item(c, s, c.name, "サムネイル等の作り直せるキャッシュ\n${rel(c)}", true, isDir = true))
                        continue
                    }
                    if (walk(c, depth + 1)) {
                        val prot = depth == 0 && c.name in PROTECTED
                        if (prot) empty = false else emptyKids.add(c)
                    } else {
                        empty = false
                    }
                } else {
                    empty = false
                    count++
                    if (count % 300 == 0) progress("調べています… ${count}件\n${rel(dir)}")
                    val size = c.length()
                    val n = c.name.lowercase()
                    if (n.endsWith(".apk")) apks.add(c)
                    if (size >= BIG_SIZE) big.add(Item(c, size, c.name, rel(c.parentFile), false, modified = c.lastModified()))
                    junkNote(n, c, dayAgo)?.let { (note, chk) ->
                        junk.add(Item(c, size, c.name, "$note\n${rel(c.parentFile)}", chk, modified = c.lastModified()))
                    }
                    if (size >= DUP_MIN) bySize.getOrPut(size) { ArrayList() }.add(c)
                }
            }
            // このフォルダ自体が空なら親に任せる（いちばん上の空フォルダだけ並べる）
            if (empty && depth > 0) return true
            for (e in emptyKids) empties.add(Item(e, 0, e.name + "/", rel(e.parentFile), true, isDir = true))
            return false
        }

        progress("調べています…")
        walk(root, 0)

        progress("APKを調べています… ${apks.size}件")
        val apkItems = analyzeApks(ctx, apks)

        val dupItems = ArrayList<Item>()
        val cands = bySize.values.filter { it.size >= 2 }
        var done = 0
        var groupNo = 0
        for (files in cands) {
            if (cancel) break
            done++
            if (done % 20 == 0) progress("重複を調べています… $done/${cands.size}")
            val byHash = HashMap<String, MutableList<File>>()
            for (f in files) {
                val h = try { hash(f) } catch (_: Exception) { null } ?: continue
                byHash.getOrPut(h) { ArrayList() }.add(f)
            }
            for (g in byHash.values) {
                if (g.size < 2) continue
                groupNo++
                // 古い順（いちばん古いのが元のファイルのことが多い）
                g.sortBy { it.lastModified() }
                for ((i, f) in g.withIndex()) {
                    val note = (if (i == 0) "グループ$groupNo（いちばん古い）" else "グループ$groupNo") + "\n${rel(f.parentFile)}"
                    dupItems.add(Item(f, f.length(), f.name, note, false, group = groupNo, modified = f.lastModified()))
                }
            }
        }

        big.sortByDescending { it.size }
        junk.sortByDescending { it.size }
        empties.sortBy { it.file.path }
        progress("")
        return mapOf(
            Cat.APK to apkItems,
            Cat.JUNK to junk,
            Cat.DUP to dupItems,
            Cat.BIG to big,
            Cat.EMPTY to empties,
        )
    }

    /** ゴミっぽいファイルなら（説明, 最初からチェックするか） */
    private fun junkNote(n: String, f: File, dayAgo: Long): Pair<String, Boolean>? {
        val old = f.lastModified() < dayAgo
        return when {
            n.startsWith(".trashed-") -> "ゴミ箱の中身（そのうち自動で消える）" to true
            n.endsWith(".tmp") || n.endsWith(".temp") -> "一時ファイル" to old
            n.endsWith(".crdownload") || n.endsWith(".part") || n.endsWith(".partial") ->
                (if (old) "途中で止まったダウンロード" else "ダウンロード中かも") to old
            n.endsWith(".log") -> "ログファイル" to old
            n == ".ds_store" || n == "thumbs.db" || n == "desktop.ini" -> "PCが作る不要ファイル" to true
            else -> null
        }
    }

    @Suppress("DEPRECATION")
    private fun archiveInfo(pm: PackageManager, path: String): PackageInfo? = try {
        if (Build.VERSION.SDK_INT >= 33)
            pm.getPackageArchiveInfo(path, PackageManager.PackageInfoFlags.of(0))
        else pm.getPackageArchiveInfo(path, 0)
    } catch (_: Exception) { null }

    @Suppress("DEPRECATION")
    private fun installed(pm: PackageManager, pkg: String): PackageInfo? = try {
        if (Build.VERSION.SDK_INT >= 33)
            pm.getPackageInfo(pkg, PackageManager.PackageInfoFlags.of(0))
        else pm.getPackageInfo(pkg, 0)
    } catch (_: Exception) { null }

    private fun analyzeApks(ctx: Context, apks: List<File>): MutableList<Item> {
        val pm = ctx.packageManager
        class A(val f: File, val pkg: String?, val label: String, val vName: String, val vCode: Long, val icon: Drawable?)
        val list = apks.map { f ->
            val pi = archiveInfo(pm, f.path)
            if (pi == null) A(f, null, f.name, "", -1, null) else {
                val ai = pi.applicationInfo
                var label = f.name
                var icon: Drawable? = null
                if (ai != null) {
                    ai.sourceDir = f.path
                    ai.publicSourceDir = f.path
                    label = try { ai.loadLabel(pm).toString() } catch (_: Exception) { f.name }
                    icon = try { ai.loadIcon(pm) } catch (_: Exception) { null }
                }
                A(f, pi.packageName, label, pi.versionName ?: "", pi.longVersionCode, icon)
            }
        }
        // 同じアプリの中でいちばん新しい版
        val newest = HashMap<String, A>()
        for (a in list) {
            val p = a.pkg ?: continue
            val cur = newest[p]
            if (cur == null || a.vCode > cur.vCode || (a.vCode == cur.vCode && a.f.lastModified() > cur.f.lastModified())) newest[p] = a
        }
        val out = ArrayList<Item>()
        for (a in list) {
            val (status, chk) = if (a.pkg == null) {
                "読めないAPK（壊れている・途中まで）" to false
            } else {
                val inst = installed(pm, a.pkg)
                val top = newest[a.pkg]
                when {
                    inst != null && inst.longVersionCode >= a.vCode -> "インストール済み（入っている版と同じか古い）" to true
                    top != null && top !== a -> "もっと新しいAPKがある" to true
                    inst != null -> "入っている版より新しい（未更新）" to false
                    else -> "インストールしていない" to false
                }
            }
            val ver = if (a.vName.isNotEmpty()) " v${a.vName}" else ""
            out.add(Item(a.f, a.f.length(), a.label + ver, "$status\n${a.f.name}・${rel(a.f.parentFile)}", chk, icon = a.icon, modified = a.f.lastModified()))
        }
        out.sortWith(compareByDescending<Item> { it.checked }.thenByDescending { it.size })
        return out
    }

    private fun hash(f: File): String {
        val md = MessageDigest.getInstance("MD5")
        val buf = ByteArray(64 * 1024)
        val len = f.length()
        RandomAccessFile(f, "r").use { r ->
            if (len <= FULL_HASH_MAX) {
                while (true) {
                    if (cancel) throw InterruptedException()
                    val n = r.read(buf)
                    if (n <= 0) break
                    md.update(buf, 0, n)
                }
            } else {
                // 大きいファイルは 先頭・真ん中・末尾 の 1MB ずつで比べる
                val chunk = 1024 * 1024
                for (pos in longArrayOf(0, len / 2, len - chunk)) {
                    r.seek(pos)
                    var left = chunk
                    while (left > 0) {
                        val n = r.read(buf, 0, minOf(buf.size, left))
                        if (n <= 0) break
                        md.update(buf, 0, n)
                        left -= n
                    }
                }
            }
        }
        return md.digest().joinToString("") { "%02x".format(it) }
    }

    fun rel(f: File?): String {
        if (f == null) return ""
        val root = Environment.getExternalStorageDirectory().path
        val p = f.path
        return if (p == root) "（内部ストレージ）" else if (p.startsWith("$root/")) p.substring(root.length + 1) else p
    }

    fun fmt(b: Long): String = when {
        b >= 1L shl 30 -> "%.2fGB".format(b / 1073741824.0)
        b >= 1L shl 20 -> "%.1fMB".format(b / 1048576.0)
        b >= 1L shl 10 -> "%.0fKB".format(b / 1024.0)
        else -> "${b}B"
    }
}
