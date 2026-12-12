package com.chako.launcher

// Armbat のゲームのセーブ枠。設定保存（shared_prefs）とデータベース（databases）を、番号つきの枠に写して戻す。
// 置き場: /sdcard/armbat/slots/<パッケージ名>/<番号>/ 。番号 0 は「自動」（ランチャーに戻った時に自動で保存）。
// Armbat 側の改造版（設定保存が /sdcard/armbat/android/data/<パッケージ名>/shared_prefs に出る版）が前提。

import android.content.Context
import java.io.File
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

object Slots {
    private val DIRS = listOf("shared_prefs", "databases", "files")

    /** files は小さいゲームだけ対象（数MBまで）。ゲームの素材が大量に入るものは外す */
    private const val FILES_LIMIT = 5L * 1024 * 1024

    private fun small(dir: File): Boolean {
        var total = 0L
        val stack = ArrayDeque<File>()
        stack.add(dir)
        while (stack.isNotEmpty()) {
            val d = stack.removeLast()
            for (f in d.listFiles() ?: continue) {
                if (f.isDirectory) stack.add(f) else total += f.length()
                if (total > FILES_LIMIT) return false
            }
        }
        return true
    }

    private fun target(pkg: String, d: String): List<File> {
        val dir = File(dataDir(pkg), d)
        if (d == "files" && !small(dir)) return emptyList()
        return files(dir)
    }

    private fun root() = File(android.os.Environment.getExternalStorageDirectory(), "armbat")

    fun pkg(c: Context, apk: String): String? =
        try { c.packageManager.getPackageArchiveInfo(apk, 0)?.packageName } catch (e: Exception) { null }

    private fun dataDir(pkg: String) = File(root(), "android/data/$pkg")
    private fun slotsDir(pkg: String) = File(root(), "slots/$pkg")
    private fun files(dir: File): List<File> = dir.listFiles { f -> f.isFile }?.toList() ?: emptyList()

    /** 今のゲームの保存があるか */
    fun hasCurrent(pkg: String): Boolean =
        DIRS.any { target(pkg, it).isNotEmpty() }

    /** 枠の番号と保存した時刻（番号の順。0 は自動） */
    fun list(pkg: String): List<Pair<Int, Long>> =
        (slotsDir(pkg).listFiles { f -> f.isDirectory && f.name.toIntOrNull() != null } ?: emptyArray())
            .map { it.name.toInt() to it.lastModified() }
            .sortedBy { it.first }

    fun nextNumber(pkg: String): Int = (list(pkg).maxOfOrNull { it.first } ?: 0) + 1

    fun stamp(t: Long): String = SimpleDateFormat("M/d HH:mm", Locale.JAPAN).format(Date(t))

    private fun nameFile(pkg: String, n: Int) = File(File(slotsDir(pkg), n.toString()), "name.txt")

    fun name(pkg: String, n: Int): String =
        try { nameFile(pkg, n).readText().trim() } catch (e: Exception) { "" }

    fun setName(pkg: String, n: Int, name: String) {
        try {
            if (name.isBlank()) nameFile(pkg, n).delete() else nameFile(pkg, n).writeText(name.trim())
        } catch (e: Exception) {
        }
    }

    /** 一覧に出す名前（例: 「ART中」 / 「自動」 / 「枠3」）＋保存した時刻 */
    fun label(pkg: String, n: Int, t: Long): String {
        val nm = name(pkg, n)
        val head = if (n == 0) "自動" else if (nm.isNotEmpty()) "枠$n $nm" else "枠$n"
        return head + "（" + stamp(t) + "）"
    }

    /** 今の状態を枠 n に保存（あれば上書き。名前は残す） */
    fun save(pkg: String, n: Int): String? {
        if (!hasCurrent(pkg)) return "保存するものがありません（先にゲームを一度起動してください）"
        return try {
            val dst = File(slotsDir(pkg), n.toString())
            val keepName = name(pkg, n)
            dst.deleteRecursively()
            dst.mkdirs()
            for (d in DIRS) {
                val src = target(pkg, d)
                if (src.isEmpty()) continue
                val to = File(dst, d)
                to.mkdirs()
                src.forEach { it.copyTo(File(to, it.name), overwrite = true) }
            }
            if (keepName.isNotEmpty()) setName(pkg, n, keepName)
            dst.setLastModified(System.currentTimeMillis())
            null
        } catch (e: Exception) {
            "保存できませんでした: ${e.message}"
        }
    }

    /** 枠 n の内容を今の状態に戻す（枠に無いファイルは消して、保存した時と同じにする） */
    fun load(pkg: String, n: Int): String? {
        val dir = File(slotsDir(pkg), n.toString())
        if (!dir.isDirectory) return "枠 $n がありません"
        return try {
            var any = false
            for (d in DIRS) {
                // 古い形（xml が枠の直下にある）も戻せるようにしておく
                val from = File(dir, d).takeIf { it.isDirectory } ?: if (d == "shared_prefs") dir else continue
                val src = files(from).filter { it.name != "name.txt" }
                val to = File(dataDir(pkg), d)
                to.mkdirs()
                val keep = src.map { it.name }.toSet()
                files(to).filter { it.name !in keep }.forEach { it.delete() }
                src.forEach { it.copyTo(File(to, it.name), overwrite = true) }
                if (src.isNotEmpty()) any = true
            }
            if (any) null else "枠 $n が空です"
        } catch (e: Exception) {
            "戻せませんでした: ${e.message}"
        }
    }

    fun delete(pkg: String, n: Int) {
        File(slotsDir(pkg), n.toString()).deleteRecursively()
    }
}
