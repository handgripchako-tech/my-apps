package com.chako.gamelauncher

import android.app.Activity
import android.app.AlertDialog
import android.content.Intent
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.net.Uri
import android.os.Bundle
import android.os.Environment
import android.provider.DocumentsContract
import android.provider.Settings
import android.text.TextUtils
import android.view.Gravity
import android.view.View
import android.widget.Button
import android.widget.EditText
import android.widget.HorizontalScrollView
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import android.widget.Toast
import java.io.File

/**
 * ゲームランチャー: フォルダを探してゲームの種類を見分け、合う再生アプリで直接起動する。
 * 再生は各アプリ（Tyranor・ツクールプレーヤー・np2・MSX・ウディタ・Winlator）に任せる。
 */
class MainActivity : Activity() {

    private val prefs by lazy { getSharedPreferences("launcher", MODE_PRIVATE) }
    private val cacheFile by lazy { File(filesDir, "games.tsv") }

    private lateinit var body: LinearLayout
    private lateinit var filterRow: LinearLayout
    private lateinit var status: TextView
    private var games: List<Game> = emptyList()
    private var filter: Kind? = null
    private var showHidden = false
    private var scanning = false

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val root = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setBackgroundColor(Color.rgb(18, 18, 24))
            setPadding(dp(12), dp(28), dp(12), 0)
        }
        // 上の行: タイトル + ボタン
        val top = LinearLayout(this).apply { gravity = Gravity.CENTER_VERTICAL }
        top.addView(text("ゲームランチャー", 21f, Color.WHITE, true),
            LinearLayout.LayoutParams(0, -2, 1f))
        top.addView(smallButton("再スキャン") { rescan() })
        top.addView(smallButton("フォルダ") { folderDialog() })
        root.addView(top)

        filterRow = LinearLayout(this)
        root.addView(HorizontalScrollView(this).apply {
            isHorizontalScrollBarEnabled = false
            addView(filterRow)
        })
        status = text("", 12f, Color.GRAY)
        root.addView(status)

        body = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        root.addView(ScrollView(this).apply { addView(body) }, LinearLayout.LayoutParams(-1, 0, 1f))
        setContentView(root)

        games = loadCache()
    }

    override fun onResume() {
        super.onResume()
        if (!hasAccess()) {
            showPermission()
            return
        }
        if (!cacheFile.exists() && !scanning) rescan() else render()
    }

    // ---------- 許可 ----------
    private fun hasAccess() = Environment.isExternalStorageManager()

    private fun showPermission() {
        filterRow.removeAllViews()
        body.removeAllViews()
        status.text = ""
        body.addView(text("ゲームのフォルダを読むために「すべてのファイルへのアクセス」の許可が必要です。", 15f, Color.LTGRAY))
        body.addView(Button(this).apply {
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
    }

    // ---------- 探す ----------
    private fun roots(): List<String> {
        val s = prefs.getString("roots", null)
            ?: return listOf(File(Environment.getExternalStorageDirectory(), "Download").path)
        return s.split('\n').filter { it.isNotBlank() }
    }

    private fun setRoots(l: List<String>) = prefs.edit().putString("roots", l.distinct().joinToString("\n")).apply()

    private fun rescan() {
        if (scanning || !hasAccess()) return
        scanning = true
        status.text = "探しています…"
        val r = roots()
        Thread {
            val found = try { Scanner.scan(r) } catch (e: Throwable) { emptyList() }
            saveCache(found)
            runOnUiThread {
                scanning = false
                games = found
                render()
                Toast.makeText(this, "${found.size} 本見つかりました", Toast.LENGTH_SHORT).show()
            }
        }.start()
    }

    private fun saveCache(l: List<Game>) {
        cacheFile.writeText(l.joinToString("\n") { "${it.kind.name}\t${it.title}\t${it.path}" })
    }

    private fun loadCache(): List<Game> = try {
        if (!cacheFile.exists()) emptyList() else cacheFile.readLines().mapNotNull {
            val p = it.split('\t')
            if (p.size < 3) null else {
                val k = try { Kind.valueOf(p[0]) } catch (e: Exception) { null }
                k?.let { kk -> Game(p[2], p[1], kk) }
            }
        }
    } catch (e: Exception) {
        emptyList()
    }

    // ---------- 一人ひとつの設定（ゲームごと） ----------
    private fun hidden(): MutableSet<String> = prefs.getStringSet("hidden", emptySet())!!.toMutableSet()
    private fun lastPlayed(g: Game) = prefs.getLong("last:" + g.path, 0L)
    private fun titleOf(g: Game) = prefs.getString("name:" + g.path, null) ?: g.title
    private fun playerOf(g: Game): Player =
        prefs.getString("player:" + g.path, null)?.let { n -> Player.values().firstOrNull { it.name == n } }
            ?: g.kind.player

    // ---------- 表示 ----------
    private fun render() {
        val hid = hidden()
        val visible = games.filter { showHidden || it.path !in hid }
        // 種類で絞るボタン
        filterRow.removeAllViews()
        val kinds = visible.map { it.kind }.distinct().sortedBy { it.ordinal }
        if (filter != null && filter !in kinds) filter = null
        filterRow.addView(chip("すべて ${visible.size}", filter == null) { filter = null; render() })
        for (k in kinds) {
            val n = visible.count { it.kind == k }
            filterRow.addView(chip("${k.label} $n", filter == k) { filter = k; render() })
        }

        val list = visible.filter { filter == null || it.kind == filter }
            .sortedWith(compareByDescending<Game> { lastPlayed(it) }.thenBy { titleOf(it).lowercase() })
        status.text = if (scanning) "探しています…" else
            "探す場所: " + roots().joinToString("、") { it.removePrefix("/storage/emulated/0/") } +
                (if (showHidden) "（隠したものも表示中）" else "")

        body.removeAllViews()
        if (list.isEmpty()) {
            body.addView(text(if (games.isEmpty()) "ゲームが見つかりません。「フォルダ」で探す場所を足して「再スキャン」してください。"
                else "このしぼり込みにはゲームがありません。", 14f, Color.LTGRAY))
        }
        for (g in list) body.addView(row(g, g.path in hid))
        body.addView(View(this), LinearLayout.LayoutParams(-1, dp(40)))
    }

    private fun row(g: Game, isHidden: Boolean): View {
        val p = playerOf(g)
        val v = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(10), dp(10), dp(10), dp(10))
            background = GradientDrawable().apply {
                cornerRadius = dp(10).toFloat()
                setColor(if (isHidden) Color.rgb(40, 32, 32) else Color.rgb(32, 32, 42))
            }
            alpha = if (Launch.installed(context, p)) 1f else 0.55f
        }
        // 色のついた札（種類）
        v.addView(TextView(this).apply {
            text = g.kind.label
            textSize = 11f
            setTextColor(Color.WHITE)
            gravity = Gravity.CENTER
            setPadding(dp(6), dp(4), dp(6), dp(4))
            background = GradientDrawable().apply { cornerRadius = dp(6).toFloat(); setColor(p.color) }
        }, LinearLayout.LayoutParams(dp(84), -2))
        val col = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(10), 0, 0, 0)
        }
        col.addView(text(titleOf(g), 16f, Color.WHITE, true).apply {
            maxLines = 2; ellipsize = TextUtils.TruncateAt.END
        })
        val sub = "▶ ${p.label}" + (if (p != g.kind.player) "（変更）　" else "　") +
            g.path.removePrefix("/storage/emulated/0/")
        col.addView(text(sub, 11f, Color.GRAY).apply { maxLines = 1; ellipsize = TextUtils.TruncateAt.MIDDLE })
        v.addView(col, LinearLayout.LayoutParams(0, -2, 1f))

        v.setOnClickListener { play(g) }
        v.setOnLongClickListener { gameMenu(g, isHidden); true }
        val lp = LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(6) }
        v.layoutParams = lp
        return v
    }

    private fun play(g: Game) {
        val err = Launch.start(this, g, playerOf(g))
        if (err != null) Toast.makeText(this, err, Toast.LENGTH_LONG).show()
        else {
            prefs.edit().putLong("last:" + g.path, System.currentTimeMillis()).apply()
        }
    }

    // ---------- 長押しメニュー ----------
    private fun gameMenu(g: Game, isHidden: Boolean) {
        val items = arrayOf("起動するアプリを変える", "名前を変える", if (isHidden) "一覧に戻す" else "一覧から隠す")
        AlertDialog.Builder(this).setTitle(titleOf(g)).setItems(items) { _, w ->
            when (w) {
                0 -> choosePlayer(g)
                1 -> rename(g)
                2 -> {
                    val h = hidden()
                    if (isHidden) h.remove(g.path) else h.add(g.path)
                    prefs.edit().putStringSet("hidden", h).apply()
                    render()
                }
            }
        }.show()
    }

    private fun choosePlayer(g: Game) {
        val ps = Player.values()
        val names = ps.map { it.label + (if (it == g.kind.player) "（標準）" else "") +
            (if (Launch.installed(this, it)) "" else "（未インストール）") }.toTypedArray()
        AlertDialog.Builder(this).setTitle("起動するアプリ").setItems(names) { _, w ->
            val e = prefs.edit()
            if (ps[w] == g.kind.player) e.remove("player:" + g.path) else e.putString("player:" + g.path, ps[w].name)
            e.apply()
            render()
        }.show()
    }

    private fun rename(g: Game) {
        val ed = EditText(this).apply { setText(titleOf(g)) }
        AlertDialog.Builder(this).setTitle("名前を変える").setView(ed)
            .setPositiveButton("決定") { _, _ ->
                val s = ed.text.toString().trim()
                val e = prefs.edit()
                if (s.isEmpty() || s == g.title) e.remove("name:" + g.path) else e.putString("name:" + g.path, s)
                e.apply()
                render()
            }
            .setNegativeButton("やめる", null).show()
    }

    // ---------- 探す場所 ----------
    private fun folderDialog() {
        val r = roots()
        val items = (r.map { "✕ " + it.removePrefix("/storage/emulated/0/") } +
            listOf("＋ フォルダを足す", if (showHidden) "隠したものを表示しない" else "隠したものも表示する")).toTypedArray()
        AlertDialog.Builder(this).setTitle("探す場所（タップで外す）").setItems(items) { _, w ->
            when {
                w < r.size -> {
                    setRoots(r.filterIndexed { i, _ -> i != w })
                    Toast.makeText(this, "外しました。「再スキャン」で反映します", Toast.LENGTH_SHORT).show()
                }
                w == r.size -> {
                    try {
                        startActivityForResult(Intent(Intent.ACTION_OPEN_DOCUMENT_TREE), REQ_TREE)
                    } catch (e: Exception) {
                        addByText()
                    }
                }
                else -> { showHidden = !showHidden; render() }
            }
        }.show()
    }

    private fun addByText() {
        val ed = EditText(this).apply { setText("/storage/emulated/0/") }
        AlertDialog.Builder(this).setTitle("フォルダの場所").setView(ed)
            .setPositiveButton("足す") { _, _ -> addRoot(ed.text.toString().trim().trimEnd('/')) }
            .setNegativeButton("やめる", null).show()
    }

    private fun addRoot(p: String) {
        if (p.isEmpty() || !File(p).isDirectory) {
            Toast.makeText(this, "フォルダが見つかりません: $p", Toast.LENGTH_LONG).show()
            return
        }
        setRoots(roots() + p)
        rescan()
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != REQ_TREE || resultCode != RESULT_OK) return
        val uri = data?.data ?: return
        val path = try {
            val id = DocumentsContract.getTreeDocumentId(uri)
            val c = id.indexOf(':')
            val vol = id.substring(0, c)
            val rest = id.substring(c + 1)
            val base = if (vol == "primary") "/storage/emulated/0" else "/storage/$vol"
            if (rest.isEmpty()) base else "$base/$rest"
        } catch (e: Exception) {
            null
        }
        if (path == null) addByText() else addRoot(path)
    }

    // ---------- 部品 ----------
    private fun dp(v: Int) = (v * resources.displayMetrics.density).toInt()

    private fun text(s: String, size: Float, color: Int, bold: Boolean = false) = TextView(this).apply {
        text = s
        textSize = size
        setTextColor(color)
        if (bold) typeface = Typeface.DEFAULT_BOLD
        setPadding(0, dp(3), 0, dp(3))
    }

    private fun smallButton(s: String, on: () -> Unit) = TextView(this).apply {
        text = s
        textSize = 13f
        setTextColor(Color.WHITE)
        setPadding(dp(12), dp(7), dp(12), dp(7))
        background = GradientDrawable().apply { cornerRadius = dp(16).toFloat(); setColor(Color.rgb(60, 60, 80)) }
        layoutParams = LinearLayout.LayoutParams(-2, -2).apply { leftMargin = dp(6) }
        setOnClickListener { on() }
    }

    private fun chip(s: String, on: Boolean, click: () -> Unit) = TextView(this).apply {
        text = s
        textSize = 12f
        setTextColor(if (on) Color.BLACK else Color.LTGRAY)
        setPadding(dp(10), dp(5), dp(10), dp(5))
        background = GradientDrawable().apply {
            cornerRadius = dp(14).toFloat()
            setColor(if (on) Color.rgb(255, 170, 90) else Color.rgb(45, 45, 58))
        }
        layoutParams = LinearLayout.LayoutParams(-2, -2).apply { rightMargin = dp(6); topMargin = dp(8); bottomMargin = dp(4) }
        setOnClickListener { click() }
    }

    companion object {
        private const val REQ_TREE = 7
    }
}
