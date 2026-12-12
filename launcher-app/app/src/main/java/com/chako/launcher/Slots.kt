package com.chako.launcher

// Armbat のゲームのセーブ枠（設定保存の xml を番号つきの枠に写して、戻して起動する）
// 置き場: /sdcard/armbat/slots/<パッケージ名>/<番号>/ 。Armbat 側の改造版（設定保存が
// /sdcard/armbat/android/data/<パッケージ名>/shared_prefs に出る版）が前提。

import android.content.Context
import java.io.File
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

object Slots {
    private fun root() = File(android.os.Environment.getExternalStorageDirectory(), "armbat")

    fun pkg(c: Context, apk: String): String? =
        try { c.packageManager.getPackageArchiveInfo(apk, 0)?.packageName } catch (e: Exception) { null }

    private fun prefsDir(pkg: String) = File(root(), "android/data/$pkg/shared_prefs")
    private fun slotsDir(pkg: String) = File(root(), "slots/$pkg")
    private fun xmls(dir: File): List<File> =
        dir.listFiles { f -> f.isFile && f.name.endsWith(".xml") }?.toList() ?: emptyList()

    /** 今のゲームの保存（xml）があるか */
    fun hasCurrent(pkg: String): Boolean = xmls(prefsDir(pkg)).isNotEmpty()

    /** 枠の番号と保存した時刻（番号の順） */
    fun list(pkg: String): List<Pair<Int, Long>> =
        (slotsDir(pkg).listFiles { f -> f.isDirectory && f.name.toIntOrNull() != null } ?: emptyArray())
            .map { it.name.toInt() to it.lastModified() }
            .sortedBy { it.first }

    fun nextNumber(pkg: String): Int = (list(pkg).maxOfOrNull { it.first } ?: 0) + 1

    fun stamp(t: Long): String = SimpleDateFormat("M/d HH:mm", Locale.JAPAN).format(Date(t))

    /** 今の状態を枠 n に保存（あれば上書き） */
    fun save(pkg: String, n: Int): String? {
        val src = xmls(prefsDir(pkg))
        if (src.isEmpty()) return "保存するものがありません（先にゲームを一度起動してください）"
        return try {
            val dst = File(slotsDir(pkg), n.toString())
            dst.deleteRecursively()
            dst.mkdirs()
            src.forEach { it.copyTo(File(dst, it.name), overwrite = true) }
            dst.setLastModified(System.currentTimeMillis())
            null
        } catch (e: Exception) {
            "保存できませんでした: ${e.message}"
        }
    }

    /** 枠 n の内容を今の状態に戻す（枠に無い xml は消して、保存した時と同じにする） */
    fun load(pkg: String, n: Int): String? {
        val dir = File(slotsDir(pkg), n.toString())
        val src = xmls(dir)
        if (src.isEmpty()) return "枠 $n が空です"
        return try {
            val dst = prefsDir(pkg)
            dst.mkdirs()
            val keep = src.map { it.name }.toSet()
            xmls(dst).filter { it.name !in keep }.forEach { it.delete() }
            src.forEach { it.copyTo(File(dst, it.name), overwrite = true) }
            null
        } catch (e: Exception) {
            "戻せませんでした: ${e.message}"
        }
    }

    fun delete(pkg: String, n: Int) {
        File(slotsDir(pkg), n.toString()).deleteRecursively()
    }
}
