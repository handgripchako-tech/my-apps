package com.chako.np2

import android.content.Context
import android.os.Environment
import java.io.File

/** セーブ倉庫アプリ向けの控え。ステートと、遊んで中身が変わったディスクを ChakoSaves/np2 に写す */
object SaveVault {
    private fun base() = File(Environment.getExternalStorageDirectory(), "ChakoSaves")
    private fun prefs(c: Context) = c.getSharedPreferences("vault", Context.MODE_PRIVATE)
    private fun allowed() = android.os.Build.VERSION.SDK_INT >= 30 && Environment.isExternalStorageManager()

    private fun copy(src: File, dst: File) {
        dst.parentFile?.mkdirs()
        val tmp = File(dst.path + ".part")
        src.inputStream().use { i -> tmp.outputStream().use { o -> i.copyTo(o, 1 shl 20) } }
        if (!tmp.renameTo(dst)) { dst.delete(); if (!tmp.renameTo(dst)) throw java.io.IOException("rename") }
    }

    /** 起動前に呼ぶ。倉庫から書き戻された物を取り込み、ディスクの元の日時を覚える */
    @Synchronized
    fun beforeLoad(c: Context, disks: List<String>) {
        try {
            if (allowed()) restore(c, disks)
            val pf = prefs(c)
            for (p in disks) {
                val f = File(p)
                if (f.isFile && !pf.contains("base:$p")) pf.edit().putLong("base:$p", f.lastModified()).commit()
            }
        } catch (_: Exception) {
        }
    }

    private fun restore(c: Context, disks: List<String>) {
        val from = File(base(), "_restore/np2")
        val bak = File(c.filesDir, "vaultbak")
        fun apply(src: File, dst: File) {
            if (dst.isFile) copy(dst, File(bak, dst.name))   // 戻す前の物を1つ残す
            copy(src, dst)
            src.delete()
        }
        for (s in File(from, "states").listFiles() ?: emptyArray()) {
            if (s.isFile && !s.name.endsWith(".part")) apply(s, File(c.filesDir, "states/${s.name}"))
        }
        for (s in File(from, "disks").listFiles() ?: emptyArray()) {
            if (!s.isFile || s.name.endsWith(".part")) continue
            val inner = File(c.filesDir, "disks/${s.name}")
            val dst = if (inner.isFile) inner else disks.map { File(it) }.firstOrNull { it.name == s.name && it.isFile }
            if (dst != null) apply(s, dst)
        }
    }

    /** 変わった物だけ写す。途中でアプリが終わっても、次の呼び出しでやり直す */
    @Synchronized
    fun mirror(c: Context) {
        if (!allowed()) return
        val pf = prefs(c)
        val out = File(base(), "np2")
        fun put(f: File, kind: String) {
            try {
                val mt = f.lastModified()
                val dst = File(out, "$kind/${f.name}")
                if (pf.getLong("done:${f.path}", -1L) == mt && dst.isFile) return
                copy(f, dst)
                dst.setLastModified(mt)
                pf.edit().putLong("done:${f.path}", mt).commit()
            } catch (_: Exception) {
            }
        }
        for (f in File(c.filesDir, "states").listFiles() ?: emptyArray()) {
            if (f.isFile && !f.name.startsWith("boot_")) put(f, "states")
        }
        for ((k, v) in pf.all) {
            if (!k.startsWith("base:")) continue
            val f = File(k.removePrefix("base:"))
            if (f.isFile && f.lastModified() != v as Long) put(f, "disks")
        }
    }

    /** 控えを書くには「すべてのファイル」の許可が要る。一度だけ設定画面を開く */
    fun askOnce(a: android.app.Activity) {
        if (android.os.Build.VERSION.SDK_INT < 30 || allowed() || prefs(a).getBoolean("asked", false)) return
        prefs(a).edit().putBoolean("asked", true).apply()
        try {
            android.widget.Toast.makeText(a, "セーブの控えを作るために許可してください", android.widget.Toast.LENGTH_LONG).show()
            a.startActivity(android.content.Intent(android.provider.Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION,
                android.net.Uri.parse("package:${a.packageName}")))
        } catch (_: Exception) {
        }
    }

    fun mirrorLater(c: Context) {
        val app = c.applicationContext
        Thread { mirror(app) }.start()
    }
}
