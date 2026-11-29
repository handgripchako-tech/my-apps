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
import java.nio.charset.Charset

/** ゲーム一覧。Download などから Game.ini のあるフォルダを探して並べる */
class MainActivity : Activity() {

    data class Game(val dir: File, val ini: File, val title: String, val kind: String)

    private lateinit var list: LinearLayout

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // 他のアプリ（Tyranor など）から パス付きで呼ばれたら、そのまま起動する
        intent?.let { pathFromIntent(it) }?.let { p ->
            startGame(File(p))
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
        val games = findGames()
        if (games.isEmpty()) {
            list.addView(text("ゲームが見つかりません。Game.ini のあるフォルダを Download か ${Paths.games.path} に置いてください。"))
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
            "\nRTP が必要なゲームは、RTP のフォルダを次の場所に置きます:\n" +
                "  ${Paths.system.path}/mkxp-z/RTP/RPGVX（VX）\n" +
                "  ${Paths.system.path}/mkxp-z/RTP/RPGVXAce（VX Ace）\n" +
                "  ${Paths.system.path}/mkxp-z/RTP/Standard（XP）\n" +
                "動かないときの記録: ${Paths.log.path}",
            12f
        ).apply { gravity = Gravity.START })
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
        startActivity(Intent(this, GameActivity::class.java).putExtra("ini", ini.path))
    }
}

object Paths {
    val base = File(Environment.getExternalStorageDirectory(), "RPGPlayer")
    val system = File(base, "system")
    val saves = File(base, "saves")
    val games = File(base, "games")
    val log = File(base, "log.txt")

    fun ensure() {
        for (d in listOf(base, system, saves, games, File(system, "mkxp-z/RTP"))) d.mkdirs()
    }
}

@Suppress("unused")
private fun View.gone() { visibility = View.GONE }
