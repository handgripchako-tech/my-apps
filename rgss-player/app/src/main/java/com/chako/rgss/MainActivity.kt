package com.chako.rgss

import android.app.Activity
import android.content.Intent
import android.graphics.Color
import android.graphics.Typeface
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.provider.Settings
import android.view.Gravity
import android.view.View
import android.widget.Button
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import java.io.File
import java.net.HttpURLConnection
import java.net.URL
import java.nio.charset.Charset
import java.util.zip.ZipInputStream
import kotlin.concurrent.thread

/** ゲーム一覧。Download などから Game.ini（XP/VX/VXA）か index.html（MV/MZ）のあるフォルダを探して並べる */
class MainActivity : Activity() {

    data class Game(val dir: File, val ini: File, val title: String, val kind: String)

    private lateinit var list: LinearLayout

    override fun onCreate(savedInstanceState: Bundle?) {
        Paths.init(this)
        super.onCreate(savedInstanceState)
        // 他のアプリ（Tyranor など）から パス付きで呼ばれたら、そのまま起動する
        intent?.let { pathFromIntent(it) }?.let { p ->
            val f = File(p)
            val web = listOf(f, File(f, "www")).firstOrNull { it.isDirectory && MvActivity.isMvMz(it) }
            startGame(if (web != null) File(web, "index.html") else f)
            finish()
            return
        }
        val root = ScrollView(this)
        list = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(16), dp(16), dp(16), dp(16))
        }
        root.addView(list)
        setContentView(root)
    }

    override fun onResume() {
        super.onResume()
        refresh()
    }

    private fun pathFromIntent(i: Intent): String? {
        i.getStringExtra("path")?.let { return it }
        val d = i.data ?: return null
        return if (d.scheme == "file") d.path else null
    }

    private fun dp(v: Int) = (v * resources.displayMetrics.density).toInt()

    private fun text(s: String, size: Float = 15f, color: Int = Color.LTGRAY, bold: Boolean = false) =
        TextView(this).apply {
            text = s
            textSize = size
            setTextColor(color)
            if (bold) typeface = Typeface.DEFAULT_BOLD
            setPadding(0, dp(4), 0, dp(4))
        }

    private fun hasAccess(): Boolean =
        Build.VERSION.SDK_INT < Build.VERSION_CODES.R || Environment.isExternalStorageManager()

    private fun refresh() {
        list.removeAllViews()
        list.addView(text("ツクールプレーヤー", 22f, Color.WHITE, true))
        if (!hasAccess()) {
            list.addView(text("ゲームのフォルダを読むために「すべてのファイルへのアクセス」の許可が必要です。"))
            list.addView(Button(this).apply {
                text = "許可の画面を開く"
                setOnClickListener {
                    try {
                        startActivity(Intent(Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION,
                            Uri.parse("package:$packageName")))
                    } catch (e: Exception) {
                        startActivity(Intent(Settings.ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION))
                    }
                }
            })
            return
        }
        Paths.ensure()
        val vx = File(Paths.system, "mkxp-z/RTP/RPGVX")
        val oldVx = File(Paths.oldSystem, "mkxp-z/RTP/RPGVX")
        if (!File(vx, "Graphics").isDirectory && File(oldVx, "Graphics").isDirectory) {
            list.addView(text("RTP をアプリ専用の場所へ移しています…（起動を速くするため・初回だけ）", 14f, Color.YELLOW))
            thread {
                val msg = try {
                    copyTree(File(Paths.oldSystem, "mkxp-z/RTP"), File(Paths.system, "mkxp-z/RTP"))
                    Paths.oldSystem.deleteRecursively()
                    "RTP を移しました"
                } catch (e: Exception) {
                    "RTP を移せませんでした: ${e.message}"
                }
                runOnUiThread {
                    android.widget.Toast.makeText(this, msg, android.widget.Toast.LENGTH_LONG).show()
                    refresh()
                }
            }
        } else {
            // 種類ごとの RTP（表示名, フォルダ名, サーバーのタグ, zip の名前の頭, 大きさの目安）
            for ((label, dir, tag, key, size) in listOf(
                listOf("VX", "RPGVX", "rgss-rtp", "vx", "約36MB"),
                listOf("VX Ace", "RPGVXAce", "rgss-rtp-vxace", "vxace", "約190MB"),
            )) {
                val rd = File(Paths.system, "mkxp-z/RTP/$dir")
                val ok = File(rd, ".complete").isFile ||
                    (dir == "RPGVX" && File(rd, "Graphics").isDirectory && File(rd, "Audio").isDirectory)
                if (ok) {
                    val n = rd.walkTopDown().count { it.isFile && it.name != ".complete" }
                    list.addView(text("RTP（$label）: 入っています（$n ファイル）", 12f))
                } else {
                    list.addView(text("ツクール$label の RTP（共通素材）が入っていません。", 14f, Color.YELLOW))
                    list.addView(Button(this).apply {
                        text = "$label の RTP を入れる（自宅サーバーから・$size）"
                        setOnClickListener { installRtp(this, tag, key, dir) }
                    })
                }
            }
        }
        val games = findGames()
        if (games.isEmpty()) {
            list.addView(text("ゲームが見つかりません。Game.ini（MV/MZ は index.html）のあるフォルダを Download か ${Paths.games.path} に置いてください。"))
        }
        for (g in games) {
            list.addView(LinearLayout(this).apply {
                orientation = LinearLayout.VERTICAL
                setPadding(dp(12), dp(10), dp(12), dp(10))
                setBackgroundColor(0xFF222222.toInt())
                addView(text(g.title, 17f, Color.WHITE, true))
                addView(text("${g.kind} ・ ${g.dir.path}", 12f))
                isClickable = true
                setOnClickListener { startGame(g.ini) }
                layoutParams = LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(8) }
            })
        }
        list.addView(text(
            "\nゲームは初回だけアプリ専用の場所へコピーしてから動かします（読み込みを速くするため）。" +
                "ゲームのファイルを差し替えたときは、次の起動で自動でコピーし直します。\n" +
                "セーブの控え（ゲームを閉じるたびに写します）: ${Paths.saves.path}\n" +
                "動かないときの記録: ${Paths.log.path}",
            12f
        ).apply { gravity = Gravity.START })
    }

    // 自宅サーバーの置き場から RTP の zip を落として、アプリ専用の system/mkxp-z/RTP/ に展開する
    private fun installRtp(b: Button, tag: String, key: String, dir: String) {
        b.isEnabled = false
        b.text = "準備中…"
        thread {
            val msg = try {
                val base = "https://test-server.tail71fb16.ts.net/apk"
                val list = URL("$base/").readText()  // 一覧ページから今の版のファイル名を拾う
                val name = Regex("(rtp-$key-v\\d+\\.zip)").find(list)?.groupValues?.get(1)
                    ?: throw Exception("サーバーに RTP がありません")
                val c = URL("$base/dl/$tag/$name").openConnection() as HttpURLConnection
                c.connectTimeout = 15000
                c.readTimeout = 60000
                val total = c.contentLengthLong
                val dest = File(Paths.system, "mkxp-z/RTP")
                // 途中で止まった前回の分は消してから入れ直す
                File(dest, dir).deleteRecursively()
                var got = 0L
                var files = 0
                var last = 0L
                ZipInputStream(c.inputStream.buffered()).use { z ->
                    val buf = ByteArray(1 shl 16)
                    while (true) {
                        val e = z.nextEntry ?: break
                        val out = File(dest, e.name).canonicalFile
                        if (!out.path.startsWith(dest.canonicalPath + File.separator)) continue
                        if (e.isDirectory) { out.mkdirs(); continue }
                        out.parentFile?.mkdirs()
                        out.outputStream().use { o ->
                            while (true) {
                                val n = z.read(buf)
                                if (n < 0) break
                                o.write(buf, 0, n)
                                got += n
                            }
                        }
                        files++
                        val now = System.currentTimeMillis()
                        if (now - last > 300) {
                            last = now
                            val pct = if (total > 0) " ${(got * 100 / (total * 103 / 100)).coerceAtMost(99)}%" else ""
                            runOnUiThread { b.text = "展開中… $files ファイル$pct" }
                        }
                    }
                }
                // 最後まで展開できた印
                File(dest, "$dir/.complete").writeText("$name $files\n")
                "RTP を入れました（$files ファイル）"
            } catch (e: Exception) {
                "失敗しました: ${e.message}（Tailscale がオンか確認してください）"
            }
            runOnUiThread {
                android.widget.Toast.makeText(this, msg, android.widget.Toast.LENGTH_LONG).show()
                refresh()
            }
        }
    }

    private fun findGames(): List<Game> {
        val roots = listOf(
            File(Environment.getExternalStorageDirectory(), "Download"),
            Paths.games,
        )
        val out = mutableListOf<Game>()
        val seen = HashSet<String>()
        fun walk(d: File, depth: Int) {
            val files = d.listFiles() ?: return
            // ツクールMV/MZ（中身が Web）。index.html と js/ の本体があるフォルダ
            if (MvActivity.isMvMz(d) && seen.add(d.canonicalPath)) {
                val kind = if (File(d, "js/rmmz_core.js").isFile) "MZ" else "MV"
                out += Game(d, File(d, "index.html"), MvActivity.readTitle(d) ?: d.name, kind)
                return
            }
            val ini = files.firstOrNull { it.isFile && it.name.equals("Game.ini", true) }
            if (ini != null && seen.add(d.canonicalPath)) {
                out += Game(d, ini, readTitle(ini) ?: d.name, kindOf(files))
                return
            }
            if (depth <= 0) return
            for (f in files) if (f.isDirectory && !f.name.startsWith(".")) walk(f, depth - 1)
        }
        for (r in roots) walk(r, 3)
        return out.sortedBy { it.title }
    }

    private fun kindOf(files: Array<File>): String {
        val names = files.map { it.name.lowercase() }
        return when {
            names.any { it.endsWith(".rgss3a") || it.startsWith("rgss3") } -> "VX Ace"
            names.any { it.endsWith(".rgss2a") || it.startsWith("rgss2") } -> "VX"
            names.any { it.endsWith(".rgssad") || it.startsWith("rgss1") || it.startsWith("rgss10") } -> "XP"
            else -> "ツクール"
        }
    }

    private fun readTitle(ini: File): String? = try {
        val bytes = ini.readBytes()
        val cs = try { Charset.forName("windows-31j") } catch (e: Exception) { Charset.forName("Shift_JIS") }
        String(bytes, cs).lineSequence()
            .map { it.trim() }
            .firstOrNull { it.startsWith("Title=", true) }
            ?.substringAfter('=')?.trim()?.ifEmpty { null }
    } catch (e: Exception) {
        null
    }

    private fun startGame(ini: File) {
        if (ini.name.equals("index.html", true)) {
            startActivity(Intent(this, MvActivity::class.java).putExtra("dir", ini.parent))
            return
        }
        startActivity(Intent(this, GameActivity::class.java).putExtra("ini", ini.path))
    }
}

object Paths {
    val base = File(Environment.getExternalStorageDirectory(), "RPGPlayer")
    // セーブの控え（見える場所）。ゲームはアプリ専用の場所のセーブを使い、終わるたびにここへ写す
    val saves = File(base, "saves")
    val games = File(base, "games")
    val log = File(base, "log.txt")
    // 以前の置き場（Download 側は読み込みが遅いので、今はアプリ専用の場所を使う）
    val oldSystem = File(base, "system")

    // RTP・互換スクリプトはアプリ専用の場所（速い）
    lateinit var system: File
    // ゲームのコピー先
    lateinit var gameCache: File
    // ゲームが実際に使うセーブの場所（速い）
    lateinit var privSaves: File

    fun init(ctx: android.content.Context) {
        system = File(ctx.filesDir, "system")
        gameCache = File(ctx.filesDir, "games")
        privSaves = File(ctx.filesDir, "saves")
    }

    fun ensure() {
        for (d in listOf(base, system, saves, games, gameCache, privSaves, File(system, "mkxp-z/RTP"))) d.mkdirs()
    }
}

@Suppress("unused")
private fun View.gone() { visibility = View.GONE }

/** フォルダを丸ごとコピーする（同じ大きさ・日時のファイルは飛ばす）。コピーした数を返す */
fun copyTree(src: File, dst: File, progress: ((Int, Int) -> Unit)? = null): Int {
    val files = src.walkTopDown().filter { it.isFile }.toList()
    val keep = HashSet<String>()
    var done = 0
    var copied = 0
    for (f in files) {
        val rel = f.relativeTo(src).path
        keep += rel
        val out = File(dst, rel)
        val len = f.length()
        val mt = f.lastModified()
        if (!(out.isFile && out.length() == len && out.lastModified() == mt)) {
            out.parentFile?.mkdirs()
            val tmp = File(out.path + ".part")
            f.inputStream().use { i -> tmp.outputStream().use { o -> i.copyTo(o, 1 shl 20) } }
            if (!tmp.renameTo(out)) { out.delete(); tmp.renameTo(out) }
            out.setLastModified(mt)
            copied++
        }
        done++
        progress?.invoke(done, files.size)
    }
    // 元に無くなったファイルは消す
    dst.walkBottomUp().forEach {
        if (it == dst) return@forEach
        if (it.isFile && it.relativeTo(dst).path !in keep) it.delete()
        else if (it.isDirectory && (it.list()?.isEmpty() == true)) it.delete()
    }
    return copied
}

/** src の中で、dst に無いか dst より新しいファイルだけ写す（消すことはしない） */
fun syncNewer(src: File, dst: File) {
    if (!src.isDirectory) return
    for (f in src.walkTopDown()) {
        if (!f.isFile) continue
        val out = File(dst, f.relativeTo(src).path)
        if (out.isFile && out.lastModified() >= f.lastModified()) continue
        out.parentFile?.mkdirs()
        val tmp = File(out.path + ".part")
        f.inputStream().use { i -> tmp.outputStream().use { o -> i.copyTo(o) } }
        if (!tmp.renameTo(out)) { out.delete(); tmp.renameTo(out) }
        out.setLastModified(f.lastModified())
    }
}
