package com.chako.launcher

import android.view.KeyEvent
import android.view.InputDevice
import android.app.Activity
import android.app.Dialog
import android.content.BroadcastReceiver
import android.content.ClipData
import android.content.ClipboardManager
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.app.ActivityManager
import android.content.res.ColorStateList
import android.os.BatteryManager
import android.os.Environment
import android.os.StatFs
import android.os.SystemClock
import android.graphics.Bitmap
import android.graphics.Canvas
import android.content.IntentFilter
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Shader
import android.graphics.Typeface
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioTrack
import android.media.SoundPool
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder
import android.graphics.drawable.AdaptiveIconDrawable
import android.graphics.drawable.BitmapDrawable
import android.graphics.drawable.ColorDrawable
import android.graphics.drawable.Drawable
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.LayerDrawable
import android.graphics.drawable.StateListDrawable
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.provider.AlarmClock
import android.provider.Settings
import android.text.Editable
import android.text.Spanned
import android.text.SpannableString
import android.text.TextUtils
import android.text.TextWatcher
import android.text.style.BackgroundColorSpan
import android.text.style.ForegroundColorSpan
import android.util.LruCache
import android.util.TypedValue
import android.view.DragEvent
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import android.view.Window
import android.view.WindowManager
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputMethodManager
import android.widget.BaseAdapter
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.ScrollView
import android.graphics.PixelFormat
import android.graphics.ColorFilter
import android.widget.LinearLayout
import android.widget.GridView
import android.widget.ImageView
import android.widget.ListView
import android.widget.TextClock
import android.widget.TextView
import android.widget.Toast
import org.json.JSONArray
import org.json.JSONObject

/**
 * PC98風の軽量ホームアプリ。
 * ・依存ライブラリなし（標準の View だけ）
 * ・文字だけの一覧なので軽い。アイコン読み込みなし
 * ・常駐処理・定期更新なし（時計は TextClock が表示中だけ更新）
 */
class MainActivity : Activity() {

    private class App(val label: String, val pkg: String, val cn: ComponentName, val pin: Pins.Pin? = null)

    // kind: 0=アプリ 1=ディレクトリ 2=.. 3=新規作成 4=隠しアプリ
    //       5=[GAMES] 6=ゲーム 7=再スキャン 8=探す場所 9=ファイル許可
    private class Row(val kind: Int, val text: String, val app: App? = null, val dir: String? = null,
                      val game: Game? = null)

    private companion object {
        const val HIDDEN = "@hidden"
        const val GAMES = "@games"
        const val GAMEP = "@games:"
        const val REQ_GAME_TREE = 71
        const val DIAL = "@dial"
        const val FKEYS = 10
        const val C_WHITE = Color.WHITE
        const val C_CYAN = 0xFF00FFFF.toInt()
        const val C_YELLOW = 0xFFFFFF00.toInt()
        const val C_GREEN = 0xFF00FF00.toInt()
        const val C_BLUE = 0xFF0000FF.toInt()
        const val C_RED = 0xFFFF3030.toInt()
        const val VER = "1.86"
    }

    private var all: List<App> = emptyList()
    private var rows: List<Row> = emptyList()
    private var cur: String? = null // null=ルート

    private lateinit var list: GridView
    private lateinit var search: EditText
    private lateinit var prompt: TextView
    private lateinit var fbar: LinearLayout

    // ドット風フォント（music-app と同じ DotGothic16）。見つからなければ等幅で代用
    private val pc98: Typeface by lazy {
        try {
            Typeface.createFromAsset(assets, "fonts/DotGothic16-Regular.ttf")
        } catch (e: Exception) {
            Typeface.MONOSPACE
        }
    }

    /** DotGothic16 は 16px 格子のフォント。16の整数倍の大きさにするとドットがくっきりする */
    private fun fpx(sp: Float): Float {
        val px = TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_SP, sp, resources.displayMetrics)
        return 16f * maxOf(1, Math.round(px / 16f))
    }

    /** ドット風の文字にする（フォント・整数倍サイズ・ギザギザのまま＝アンチエイリアスなし） */
    private fun TextView.dot(sp: Float) {
        if (term) { // ターミナル風は等幅フォント
            typeface = Typeface.MONOSPACE
            setTextSize(TypedValue.COMPLEX_UNIT_SP, sp * 0.9f)
            return
        }
        typeface = pc98
        setTextSize(TypedValue.COMPLEX_UNIT_PX, fpx(sp))
        paintFlags = paintFlags and Paint.ANTI_ALIAS_FLAG.inv() and Paint.SUBPIXEL_TEXT_FLAG.inv()
    }

    // 押している間は白地に黒文字（反転表示）にするための文字色
    private fun revColors(normal: Int) = ColorStateList(
        arrayOf(intArrayOf(android.R.attr.state_pressed), intArrayOf()),
        intArrayOf(Color.BLACK, normal)
    )

    private val prefs by lazy { getSharedPreferences("launcher", MODE_PRIVATE) }

    // ---------- テーマ（"98"=PC98風 / "win"=Windows クラシック風。長押しメニューで切り替え） ----------

    private var theme = "98"
    private var win = false   // Windows系（95風・3.1風）の見た目
    private var t31 = false   // Windows 3.1風
    private var term = false  // ターミナル風
    private var mac = false   // 昔のMac風
    private val T_GREEN = 0xFF33FF33.toInt()
    private val W_TEAL = 0xFF008080.toInt()
    private val W_GRAY = 0xFFC0C0C0.toInt()
    private val W_NAVY = 0xFF000080.toInt()

    private fun switchTheme(name: String) {
        prefs.edit().putString("theme", name).apply()
        recreate()
    }

    /** Windows 風の「出っ張り／へこみ」の縁取り */
    private class Bevel(val fill: Int, val raised: Boolean, val px: Int) : Drawable() {
        private val p = Paint()
        override fun draw(c: Canvas) {
            val b = bounds
            p.style = Paint.Style.FILL
            p.color = fill
            c.drawRect(b, p)
            val tl1 = if (raised) 0xFFFFFFFF.toInt() else 0xFF808080.toInt()
            val br1 = if (raised) 0xFF000000.toInt() else 0xFFFFFFFF.toInt()
            val tl2 = if (raised) 0xFFDFDFDF.toInt() else 0xFF000000.toInt()
            val br2 = if (raised) 0xFF808080.toInt() else 0xFFDFDFDF.toInt()
            fun frame(i: Int, tl: Int, br: Int) {
                val l = (b.left + i).toFloat()
                val t = (b.top + i).toFloat()
                val r = (b.right - i).toFloat()
                val bo = (b.bottom - i).toFloat()
                p.color = tl
                c.drawRect(l, t, r, t + px, p)
                c.drawRect(l, t, l + px, bo, p)
                p.color = br
                c.drawRect(l, bo - px, r, bo, p)
                c.drawRect(r - px, t, r, bo, p)
            }
            frame(0, tl1, br1)
            frame(px, tl2, br2)
        }
        override fun setAlpha(a: Int) {}
        override fun setColorFilter(f: ColorFilter?) {}
        @Deprecated("Deprecated in Java")
        override fun getOpacity() = PixelFormat.OPAQUE
    }

    private fun btnBg(fill: Int = W_GRAY) = StateListDrawable().apply {
        addState(intArrayOf(android.R.attr.state_pressed), Bevel(fill, false, dp(1)))
        addState(intArrayOf(), Bevel(fill, true, dp(1)))
    }

    private fun selBg() = StateListDrawable().apply {
        addState(intArrayOf(android.R.attr.state_pressed), ColorDrawable(if (mac) Color.BLACK else W_NAVY))
        addState(intArrayOf(), ColorDrawable(Color.TRANSPARENT))
    }

    private fun selFg() = ColorStateList(
        arrayOf(intArrayOf(android.R.attr.state_pressed), intArrayOf()),
        intArrayOf(Color.WHITE, Color.BLACK)
    )

    /** 98風ならドット文字、Windows風なら普通の文字 */
    private fun TextView.uiFont(sp: Float) {
        if (win) setTextSize(TypedValue.COMPLEX_UNIT_SP, sp) else dot(sp)
    }
    private val ui = Handler(Looper.getMainLooper())
    private val reload = Runnable { loadApps() }

    // ---------- ピッ音（PC98の2kHzくらいの矩形波） ----------

    private var pool: SoundPool? = null
    private var beepId = 0
    private var beepReady = false

    private fun beepOn() = prefs.getBoolean("beep", true)

    private var pipoId = 0

    /** 矩形波の短い音（周波数Hz, 長さms の並び）を WAV にして SoundPool に読み込む */
    private fun wavFile(name: String, segs: List<Pair<Int, Int>>): File {
        val rate = 22050
        val out = java.io.ByteArrayOutputStream()
        for ((hz, ms) in segs) {
            val n = rate * ms / 1000
            val period = rate / hz
            for (i in 0 until n) {
                val v = if (i % period < period / 2) 9000 else -9000
                out.write(v and 0xFF)
                out.write((v shr 8) and 0xFF)
            }
        }
        val pcm = out.toByteArray()
        val h = ByteBuffer.allocate(44).order(ByteOrder.LITTLE_ENDIAN)
        h.put("RIFF".toByteArray()).putInt(36 + pcm.size).put("WAVE".toByteArray())
        h.put("fmt ".toByteArray()).putInt(16).putShort(1).putShort(1)
        h.putInt(rate).putInt(rate * 2).putShort(2).putShort(16)
        h.put("data".toByteArray()).putInt(pcm.size)
        val f = File(cacheDir, name)
        f.outputStream().use {
            it.write(h.array())
            it.write(pcm)
        }
        return f
    }

    private fun initBeep() {
        try {
            val sp = SoundPool.Builder()
                .setMaxStreams(3)
                .setAudioAttributes(
                    AudioAttributes.Builder()
                        .setUsage(AudioAttributes.USAGE_MEDIA)
                        .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                        .build()
                )
                .build()
            sp.setOnLoadCompleteListener { _, _, status -> if (status == 0) beepReady = true }
            beepId = sp.load(wavFile("beep.wav", listOf(2000 to 45)).path, 1)
            // 起動時の「ピポッ」（高い音のあとに低い音）
            pipoId = sp.load(wavFile("pipo.wav", listOf(2000 to 70, 1000 to 110)).path, 1)
            pool = sp
        } catch (e: Exception) {
        }
    }

    private fun pipo() {
        if (!beepOn() || !beepReady) return
        try {
            pool?.play(pipoId, 1f, 1f, 1, 0, 1f)
        } catch (e: Exception) {
        }
    }

    private fun beep() {
        if (!beepOn() || !beepReady) return
        try {
            pool?.play(beepId, 1f, 1f, 1, 0, 1f)
        } catch (e: Exception) {
        }
    }

    /** 本体の「タッチ操作音」が重なって鳴らないよう、この画面の部品は標準のクリック音を消す */
    private fun quiet(v: View) {
        v.isSoundEffectsEnabled = false
        if (v is ViewGroup) for (i in 0 until v.childCount) quiet(v.getChildAt(i))
    }

    // ---------- 起動画面（コールドスタート時だけ、タップで飛ばせる） ----------

    private var bootView: View? = null
    private var bootStep = 0
    private var bootHead = ""
    private val bootRun = object : Runnable {
        override fun run() {
            val ov = bootView as? LinearLayout ?: return
            val tv = ov.getChildAt(0) as TextView
            val s = bootStep++
            var wait = 40L
            when {
                s == 0 -> {
                    bootHead = "CHAKO-98 BIOS  Ver$VER\n"
                    wait = 150
                }
                s == 1 -> {
                    bootHead += "(C) 2026 CHAKO\n\n"
                    wait = 150
                }
                s in 2..11 -> bootHead.let { tv.text = it + "MEMORY CHECK  ${(s - 1) * 64}KB" }
                s == 12 -> {
                    bootHead += "MEMORY CHECK  640KB OK\n\n"
                    tv.text = bootHead
                    pipo()
                    wait = 150
                }
                s == 13 -> {
                    bootHead += "FD  A: ... OK\n"
                    tv.text = bootHead
                    wait = 150
                }
                s == 14 -> {
                    tv.text = bootHead + "Loading HOME.EXE█"
                    wait = 250
                }
                else -> {
                    endBoot()
                    return
                }
            }
            ui.postDelayed(this, wait)
        }
    }

    private fun showBoot() {
        val host = findViewById<ViewGroup>(android.R.id.content)
        val ov = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setBackgroundColor(Color.BLACK)
            setPadding(dp(14), dp(40), dp(14), dp(14))
            isClickable = true
            setOnClickListener { endBoot() }
        }
        ov.addView(TextView(this).apply {
            dot(15f)
            setTextColor(C_WHITE)
            text = ""
        }, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        host.addView(ov, ViewGroup.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
        bootView = ov
        bootStep = 0
        ui.post(bootRun)
    }

    private fun endBoot() {
        ui.removeCallbacks(bootRun)
        val v = bootView ?: return
        bootView = null
        (v.parent as? ViewGroup)?.removeView(v)
    }

    // ---------- 行の高さ（一覧の空きに合わせて、詰めた高さの1.8倍まで伸ばす） ----------

    private fun iconPx() = 16 * maxOf(1, dp(20) / 16)

    private fun rowH(): Int {
        val base = iconPx() + dp(8)
        val n = (rows.size + 1) / 2
        val avail = if (::list.isInitialized) list.height else 0
        if (n <= 0 || avail <= 0) return base
        return (avail / n).coerceIn(base, (base * 1.8f).toInt())
    }

    // ---------- SYSTEM 窓（電池・メモリ・空き容量・稼働時間） ----------

    private lateinit var sysInfo: TextView
    private val sysRun = object : Runnable {
        override fun run() {
            if (win || mac) return
            updateSys()
            updateHoliday()
            ui.postDelayed(this, 30000)
        }
    }

    private fun bar(frac: Float): String {
        val n = Math.round(frac.coerceIn(0f, 1f) * 10)
        return "[" + "#".repeat(n) + "-".repeat(10 - n) + "]"
    }

    private fun gb(b: Long) = String.format("%.1f", b / 1073741824.0)

    private fun updateSys() {
        try {
            val sb = android.text.SpannableStringBuilder()
            fun line(label: String, rest: String, color: Int) {
                val st = sb.length
                sb.append(label)
                sb.setSpan(ForegroundColorSpan(C_CYAN), st, sb.length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
                val st2 = sb.length
                sb.append(rest).append("\n")
                sb.setSpan(ForegroundColorSpan(color), st2, sb.length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
            }
            // 電池
            val bi = registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
            val lv = bi?.getIntExtra(BatteryManager.EXTRA_LEVEL, -1) ?: -1
            val sc = bi?.getIntExtra(BatteryManager.EXTRA_SCALE, 100) ?: 100
            val stt = bi?.getIntExtra(BatteryManager.EXTRA_STATUS, -1) ?: -1
            val chg = stt == BatteryManager.BATTERY_STATUS_CHARGING || stt == BatteryManager.BATTERY_STATUS_FULL
            if (lv >= 0) {
                val pct = lv * 100 / maxOf(1, sc)
                line("BATT ", "${bar(pct / 100f)} $pct%" + if (chg) " CHG" else "", if (pct <= 20 && !chg) C_YELLOW else C_WHITE)
            }
            // メモリ
            val mi = ActivityManager.MemoryInfo()
            (getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager).getMemoryInfo(mi)
            line("MEM  ", "${bar(1f - mi.availMem.toFloat() / mi.totalMem)} ${gb(mi.availMem)}G free", C_WHITE)
            // 保存領域
            val sf = StatFs(Environment.getDataDirectory().path)
            line("DISK ", "${bar(1f - sf.availableBytes.toFloat() / sf.totalBytes)} ${gb(sf.availableBytes)}G free", C_WHITE)
            // 起動してからの時間
            val up = SystemClock.elapsedRealtime() / 60000
            line("UP   ", String.format("%dd %02d:%02d", up / 1440, (up / 60) % 24, up % 60), C_WHITE)
            if (sb.isNotEmpty()) sb.delete(sb.length - 1, sb.length)
            sysInfo.text = sb
        } catch (e: Exception) {
        }
    }

    override fun onResume() {
        super.onResume()
        prefs.getString("armbat_pending", null)?.let { p ->
            prefs.edit().remove("armbat_pending").apply()
            Thread { try { Slots.save(p, 0) } catch (e: Exception) { } }.start()
        }
        ui.removeCallbacks(sysRun)
        ui.post(sysRun)
        // 追加されたショートカットがあれば一覧を読み直す
        if (all.isNotEmpty() && Pins.list(this).any { p -> all.none { it.pkg == p.key && it.label == p.label } }) loadApps()
        if (term) {
            NotifService.onChange = { ui.post { refreshNotif() } }
            refreshNotif()
            npStart()
            termStatus?.refresh()
            refreshRecent()
        }
        if (cur == GAMES) buildRows() // ファイルの許可から戻ったときなど
    }

    override fun onPause() {
        NotifService.onChange = null
        npStop()
        ui.removeCallbacks(sysRun)
        super.onPause()
    }

    // ---------- タイトル ----------

    private lateinit var titleBar: TextView

    private fun setTitleText() {
        titleBar.text = if (term) "chako@home ~ Ver$VER  snd:" + (if (beepOn()) "on" else "off")
        else " CHAKO-98 HOME  Ver$VER  SND:" + if (beepOn()) "ON" else "OFF"
    }

    private val adapter = object : BaseAdapter() {
        override fun getCount() = rows.size
        override fun getItem(position: Int) = rows[position]
        override fun getItemId(position: Int) = position.toLong()
        override fun getViewTypeCount() = 2
        override fun getItemViewType(position: Int) = if (rows[position].kind == 6) 1 else 0
        override fun getView(position: Int, convertView: View?, parent: ViewGroup): View {
            if (rows[position].kind == 6) return thumbCell(rows[position], position, convertView)
            if (mac) return macCell(rows[position], position, convertView)
            if (win) return winCell(rows[position], position, convertView)
            val cell = (convertView as? LinearLayout) ?: makeRowCell()
            cell.minimumHeight = rowH()
            val icon = cell.getChildAt(0) as ImageView
            val tv = cell.getChildAt(1) as TextView
            val r = rows[position]
            // ドラッグ中、指の下にある行（落とせる相手）を青地で光らせる（8色のうちの青）
            if (position == dragOver) cell.setBackgroundColor(C_BLUE) else cell.background = if (term) tPress() else pressBg()
            tv.text = if (term) when (r.kind) {
                0 -> r.text + "*"
                1, 4, 5 -> r.text.replace("[", "").replace("]", "") + "/"
                2 -> "../"
                else -> r.text
            } else r.text
            val bmp = if (term) null else when (r.kind) {
                0 -> r.app?.let { pixelIcon(it) }
                1, 2, 5 -> folderIcon
                else -> null
            }
            if (bmp != null) {
                icon.setImageDrawable(pixelDrawable(bmp))
                icon.visibility = View.VISIBLE
            } else {
                icon.visibility = if (term) View.GONE else View.INVISIBLE // 文字の位置をそろえる
            }
            val base = when (r.kind) {
                1, 2, 5 -> C_YELLOW
                3, 7 -> C_GREEN
                4, 8 -> C_CYAN
                9 -> C_RED
                6 -> if (r.game != null && !Launch.installed(this@MainActivity, gamePlayer(r.game))) C_CYAN else C_WHITE
                else -> C_WHITE
            }
            val tb = if (term) when (base) {
                C_WHITE -> T_GREEN
                C_YELLOW -> 0xFF55AAFF.toInt()
                else -> base
            } else base
            tv.setTextColor(revColors(tb))
            return cell
        }
    }

    // ---------- ゲームのサムネ（16:9・4096色＋ディザ。PC-98 風） ----------

    private val thumbMem = java.util.concurrent.ConcurrentHashMap<String, Bitmap>()
    private val thumbBusy = java.util.concurrent.ConcurrentHashMap.newKeySet<String>()
    private val thumbPool = java.util.concurrent.Executors.newFixedThreadPool(2)
    private var thumbRefresh = false
    private val thumbDir by lazy { File(filesDir, "thumbs").apply { mkdirs() } }
    private val placeholders = HashMap<String, Bitmap>()

    private fun thumbStyle() = prefs.getInt("thumbstyle", 0).coerceIn(0, Thumbs.styleNames.size - 1)

    private fun thumbOf(g: Game): Bitmap? {
        thumbMem[g.path]?.let { return it }
        if (thumbBusy.add(g.path)) {
            thumbPool.execute {
                try {
                    val over = prefs.getString("gthumb:" + g.path, null)?.let { File(it) }?.takeIf { it.isFile }
                    val src = over ?: if (g.kind == Kind.ARMBAT) ArmbatGames.iconImage(this, File(g.path), thumbDir) else Thumbs.auto(g.path)
                    if (src != null) {
                        val key = java.security.MessageDigest.getInstance("MD5")
                            .digest((src.path + src.lastModified() + "s4" + thumbStyle()).toByteArray()).joinToString("") { "%02x".format(it) }
                        val cf = File(thumbDir, "$key.png")
                        val bmp = if (cf.exists()) android.graphics.BitmapFactory.decodeFile(cf.path) else
                            Thumbs.toPc98(src, thumbStyle())?.also { b -> try { cf.outputStream().use { b.compress(Bitmap.CompressFormat.PNG, 100, it) } } catch (e: Exception) { } }
                        if (bmp != null) thumbMem[g.path] = bmp
                    }
                } catch (e: Throwable) {
                } finally {
                    thumbBusy.remove(g.path)
                    if (!thumbRefresh) {
                        thumbRefresh = true
                        ui.postDelayed({ thumbRefresh = false; adapter.notifyDataSetChanged(); if (term) refreshRecent() }, 300)
                    }
                }
            }
        }
        return null
    }

    /** 画像が無いゲームの代わり（黒地に種類の札） */
    private fun placeholder(tag: String): Bitmap = placeholders.getOrPut(tag) {
        val b = Bitmap.createBitmap(128, 72, Bitmap.Config.ARGB_8888)
        val c = android.graphics.Canvas(b)
        c.drawColor(Color.BLACK)
        val p = android.graphics.Paint().apply { color = C_CYAN; isAntiAlias = false; textSize = 28f; textAlign = android.graphics.Paint.Align.CENTER; typeface = android.graphics.Typeface.MONOSPACE }
        c.drawText(tag, 64f, 46f, p)
        p.style = android.graphics.Paint.Style.STROKE; p.strokeWidth = 2f
        c.drawRect(2f, 2f, 126f, 70f, p)
        b
    }

    private fun thumbCell(r: Row, position: Int, convertView: View?): View {
        val cell = (convertView as? LinearLayout) ?: LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(6), dp(6), dp(6), dp(6))
            isSoundEffectsEnabled = false
            addView(ImageView(this@MainActivity).apply { scaleType = ImageView.ScaleType.FIT_XY },
                LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(80)))
            addView(TextView(this@MainActivity).apply {
                dot(15f)
                includeFontPadding = false
                maxLines = 2
                ellipsize = TextUtils.TruncateAt.END
            }, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { topMargin = dp(3) })
        }
        val g = r.game!!
        if (position == dragOver) cell.setBackgroundColor(if (win || mac) 0xFFA0B8FF.toInt() else C_BLUE)
        else cell.background = if (win || mac) StateListDrawable().apply {
            addState(intArrayOf(android.R.attr.state_pressed), ColorDrawable(0x440000A0))
            addState(intArrayOf(), ColorDrawable(Color.TRANSPARENT))
        } else pressBg()
        val img = cell.getChildAt(0) as ImageView
        val tv = cell.getChildAt(1) as TextView
        val colW = if (::list.isInitialized && list.width > 0) list.width / list.numColumns else dp(170)
        img.layoutParams.height = ((colW - dp(12)) * 9 / 16).coerceAtLeast(dp(40))
        img.setImageDrawable(pixelDrawable(thumbOf(g) ?: placeholder(gameTag(g))))
        tv.text = gameTitle(g)
        val base = if (!Launch.installed(this, gamePlayer(g))) C_CYAN else C_WHITE
        tv.setTextColor(if (win || mac) ColorStateList.valueOf(if (base == C_CYAN) 0xFF808080.toInt() else Color.BLACK) else revColors(base))
        return cell
    }

    // ---------- Windows 風デスクトップのアイコン ----------

    private val winCache = LruCache<String, Bitmap>(150)
    private val winMisc = HashMap<String, Bitmap>()

    private fun winIcon(app: App): Bitmap? {
        winCache.get(app.pkg)?.let { return it }
        return try {
            val d = appIcon(app)
            val s = dp(44)
            val b = Bitmap.createBitmap(s, s, Bitmap.Config.ARGB_8888)
            d.setBounds(0, 0, s, s)
            d.draw(Canvas(b))
            winCache.put(app.pkg, b)
            b
        } catch (e: Exception) {
            null
        }
    }

    private fun winFolder(): Bitmap = winMisc.getOrPut("folder") {
        val s = dp(44)
        val b = Bitmap.createBitmap(s, s, Bitmap.Config.ARGB_8888)
        val c = Canvas(b)
        val p = Paint().apply { isAntiAlias = true }
        val u = s / 16f
        p.color = 0xFF808000.toInt()
        c.drawRect(1 * u, 3 * u, 7 * u, 5 * u, p)
        c.drawRect(1 * u, 4 * u, 15 * u, 14 * u, p)
        p.color = 0xFFFFE860.toInt()
        c.drawRect(1.6f * u, 3.6f * u, 6.4f * u, 5 * u, p)
        c.drawRect(1.6f * u, 5 * u, 14.4f * u, 13.4f * u, p)
        p.color = 0xFFFFF8B0.toInt()
        c.drawRect(1.6f * u, 5 * u, 14.4f * u, 6 * u, p)
        b
    }

    private fun winGeneric(kind: Int): Bitmap = winMisc.getOrPut("g$kind") {
        val s = dp(44)
        val b = Bitmap.createBitmap(s, s, Bitmap.Config.ARGB_8888)
        val c = Canvas(b)
        val m = s / 8
        Bevel(W_GRAY, true, maxOf(1, s / 22)).apply { setBounds(m, m, s - m, s - m) }.draw(c)
        val p = Paint().apply {
            isAntiAlias = true
            color = Color.BLACK
            textSize = s * 0.5f
            textAlign = Paint.Align.CENTER
            typeface = Typeface.DEFAULT_BOLD
        }
        val ch = when (kind) { 3 -> "+"; 4 -> "…"; 7 -> "↻"; 8 -> "⌕"; 9 -> "!"; 10 -> "TEL"; 11 -> ""; else -> "?" }
        if (ch.length > 1) p.textSize = s * 0.28f
        c.drawText(ch, s / 2f, s / 2f + p.textSize * 0.35f, p)
        b
    }

    private fun winCell(r: Row, position: Int, convertView: View?): View {
        val sz = dp(44)
        val cell = (convertView as? LinearLayout) ?: LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER_HORIZONTAL
            setPadding(dp(2), dp(8), dp(2), dp(6))
            isSoundEffectsEnabled = false
            addView(ImageView(this@MainActivity).apply { scaleType = ImageView.ScaleType.FIT_CENTER },
                LinearLayout.LayoutParams(sz, sz))
            addView(TextView(this@MainActivity).apply {
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 12f)
                gravity = Gravity.CENTER
                maxLines = 2
                ellipsize = TextUtils.TruncateAt.END
                setTextColor(Color.BLACK)
                setPadding(dp(2), dp(1), dp(2), dp(1))
            }, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { topMargin = dp(3) })
        }
        cell.minimumHeight = dp(96)
        val icon = cell.getChildAt(0) as ImageView
        val tv = cell.getChildAt(1) as TextView
        if (position == dragOver) cell.setBackgroundColor(0xFFA0B8FF.toInt()) else cell.background = StateListDrawable().apply {
            addState(intArrayOf(android.R.attr.state_pressed), ColorDrawable(0x440000A0))
            addState(intArrayOf(), ColorDrawable(Color.TRANSPARENT))
        }
        tv.text = r.text.replace("[", "").replace("]", "")
        icon.setImageBitmap(
            when (r.kind) {
                0 -> r.app?.let { winIcon(it) }
                1, 2, 5 -> winFolder()
                else -> winGeneric(r.kind)
            }
        )
        return cell
    }

    // ---------- ドット絵アイコン（16x16・原色8色） ----------

    private val pal = intArrayOf(
        0xFF000000.toInt(), 0xFF0000FF.toInt(), 0xFFFF0000.toInt(), 0xFFFF00FF.toInt(),
        0xFF00FF00.toInt(), 0xFF00FFFF.toInt(), 0xFFFFFF00.toInt(), 0xFFFFFFFF.toInt()
    )
    private val pixCache = LruCache<String, Bitmap>(200)

    private val folderIcon: Bitmap by lazy {
        val b = Bitmap.createBitmap(16, 16, Bitmap.Config.ARGB_8888)
        b.eraseColor(Color.BLACK)
        for (x in 1..6) for (y in 3..4) b.setPixel(x, y, C_YELLOW)
        for (x in 1..14) for (y in 5..13) b.setPixel(x, y, C_YELLOW)
        for (x in 2..13) b.setPixel(x, 7, Color.BLACK) // 蓋の線
        b
    }

    private fun nearest(r: Int, g: Int, b: Int): Int {
        var best = pal[0]
        var bd = Int.MAX_VALUE
        for (c in pal) {
            val dr = r - Color.red(c)
            val dg = g - Color.green(c)
            val db = b - Color.blue(c)
            val d = dr * dr + dg * dg + db * db
            if (d < bd) {
                bd = d
                best = c
            }
        }
        return best
    }

    /** 48x48 に描く。fgOnly=true なら、背景の層を捨てて前景（絵の部分）だけを黒地に描く */
    private fun renderIcon(d: Drawable, fgOnly: Boolean): Bitmap {
        val big = Bitmap.createBitmap(48, 48, Bitmap.Config.ARGB_8888)
        val cv = Canvas(big)
        cv.drawColor(Color.BLACK)
        val fg = if (fgOnly && d is AdaptiveIconDrawable) d.foreground else null
        if (fg != null) {
            // 前景レイヤーは 108dp 中央の 72dp が見える範囲 → 48px に合わせて拡大
            fg.setBounds(-12, -12, 60, 60)
            fg.draw(cv)
        } else {
            d.setBounds(0, 0, 48, 48)
            d.draw(cv)
        }
        return big
    }

    /** 3x3 の平均で 16x16 に縮小（r,g,b を並べた配列） */
    private fun shrink(big: Bitmap): IntArray {
        val avg = IntArray(16 * 16 * 3)
        for (y in 0 until 16) for (x in 0 until 16) {
            var r = 0
            var g = 0
            var b = 0
            for (dy in 0 until 3) for (dx in 0 until 3) {
                val px = big.getPixel(x * 3 + dx, y * 3 + dy)
                r += Color.red(px)
                g += Color.green(px)
                b += Color.blue(px)
            }
            val i = (y * 16 + x) * 3
            avg[i] = r / 9
            avg[i + 1] = g / 9
            avg[i + 2] = b / 9
        }
        big.recycle()
        return avg
    }

    /** アプリのアイコンを 16x16 に縮小して8色に減らす（結果は小さいのでキャッシュ） */
    private fun pixelIcon(app: App): Bitmap? {
        pixCache.get(app.pkg)?.let { return it }
        return try {
            val d = appIcon(app)
            // まず背景なし（前景だけ）で作る。暗すぎて何も見えなければ元の絵を使う
            var avg = shrink(renderIcon(d, true))
            if (avg.max() < 90) avg = shrink(renderIcon(d, false))
            val maxV = avg.max()
            // 明るさ補正（弱め）
            val scale = if (maxV in 1..254) 255f / maxV else 1f
            fun lift(v: Int): Int {
                val n = minOf(255f, v * scale) / 255f
                return (255.0 * Math.pow(n.toDouble(), 0.75)).toInt()
            }
            val out = Bitmap.createBitmap(16, 16, Bitmap.Config.ARGB_8888)
            for (y in 0 until 16) for (x in 0 until 16) {
                val i = (y * 16 + x) * 3
                out.setPixel(x, y, nearest(lift(avg[i]), lift(avg[i + 1]), lift(avg[i + 2])))
            }
            pixCache.put(app.pkg, out)
            out
        } catch (e: Exception) {
            null
        }
    }

    /** ぼかさずに拡大（ドットをくっきり見せる） */
    private fun pixelDrawable(b: Bitmap) = BitmapDrawable(resources, b).apply {
        paint.isFilterBitmap = false
        paint.isAntiAlias = false
    }

    private fun tPress() = StateListDrawable().apply {
        addState(intArrayOf(android.R.attr.state_pressed), ColorDrawable(T_GREEN))
        addState(intArrayOf(), ColorDrawable(Color.TRANSPARENT))
    }

    // 押している間は白地に黒文字（反転表示）
    private fun pressBg() = StateListDrawable().apply {
        addState(intArrayOf(android.R.attr.state_pressed), ColorDrawable(Color.WHITE))
        addState(intArrayOf(), ColorDrawable(Color.TRANSPARENT))
    }

    private fun makeRowCell(): LinearLayout {
        val cell = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(6), dp(4), dp(6), dp(4))
            background = pressBg()
            isSoundEffectsEnabled = false
        }
        val px = iconPx() // 整数倍で拡大
        cell.addView(
            ImageView(this).apply { scaleType = ImageView.ScaleType.FIT_XY },
            LinearLayout.LayoutParams(px, px).apply { marginEnd = dp(8) }
        )
        cell.addView(
            TextView(this).apply {
                dot(17f)
                includeFontPadding = false
                maxLines = 1
                ellipsize = TextUtils.TruncateAt.END
            },
            LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f)
        )
        return cell
    }

    private val pkgReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            ui.removeCallbacks(reload)
            ui.postDelayed(reload, 600)
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        theme = prefs.getString("theme", "98") ?: "98"
        win = theme == "win" || theme == "w31"
        t31 = theme == "w31"
        term = theme == "term"
        mac = theme == "mac"
        // ステータスバーの色をテーマに合わせる
        try {
            window.statusBarColor = if (mac) Color.WHITE else if (term) Color.BLACK else window.statusBarColor
            if (mac && Build.VERSION.SDK_INT >= 23)
                window.decorView.systemUiVisibility = window.decorView.systemUiVisibility or View.SYSTEM_UI_FLAG_LIGHT_STATUS_BAR
        } catch (e: Exception) {
        }
        if (!prefs.getBoolean("f5_games_done", false))
            prefs.edit().putString("f4", GAMES).putBoolean("f5_games_done", true).apply()
        initBeep()
        buildUi()
        if (savedInstanceState == null && !win && !term && !mac) showBoot()
        val f = IntentFilter().apply {
            addAction(Intent.ACTION_PACKAGE_ADDED)
            addAction(Intent.ACTION_PACKAGE_REMOVED)
            addAction(Intent.ACTION_PACKAGE_REPLACED)
            addDataScheme("package")
        }
        if (Build.VERSION.SDK_INT >= 33) {
            registerReceiver(pkgReceiver, f, Context.RECEIVER_EXPORTED)
        } else {
            registerReceiver(pkgReceiver, f)
        }
        loadApps()
    }

    override fun onDestroy() {
        ui.removeCallbacks(reload)
        ui.removeCallbacks(bootRun)
        ui.removeCallbacks(sysRun)
        unregisterReceiver(pkgReceiver)
        pool?.release()
        pool = null
        super.onDestroy()
    }

    // ホームボタンを押されたとき: ルートに戻って検索を消す
    override fun onNewIntent(intent: Intent?) {
        super.onNewIntent(intent)
        resetView()
    }

    @Deprecated("Deprecated in Java")
    override fun onBackPressed() {
        if (sideOpen) {
            closeSide()
            return
        }
        when {
            search.text.isNotEmpty() -> search.setText("")
            cur != null && cur!!.startsWith(GAMEP) -> enter(GAMES)
            cur != null -> enter(null)
            else -> resetView()
        }
    }

    private fun resetView() {
        closeSide()
        search.requestFocus()
        hideKeyboard()
        if (search.text.isNotEmpty()) search.setText("")
        enter(null)
    }

    private fun hideKeyboard() {
        val imm = getSystemService(Context.INPUT_METHOD_SERVICE) as InputMethodManager
        imm.hideSoftInputFromWindow(search.windowToken, 0)
    }

    private fun dp(v: Int) = TypedValue.applyDimension(
        TypedValue.COMPLEX_UNIT_DIP, v.toFloat(), resources.displayMetrics
    ).toInt()

    // ---------- 画面 ----------

    private fun buildUi() {
        if (mac) {
            buildMacUi()
            return
        }
        if (term) {
            buildTermUi()
            return
        }
        if (t31) {
            buildW31Ui()
            return
        }
        if (win) {
            buildWinUi()
            return
        }
        val root = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setBackgroundColor(Color.BLACK)
            setPadding(dp(8), dp(4), dp(8), dp(4))
        }
        val wrap = ViewGroup.LayoutParams.WRAP_CONTENT
        val match = ViewGroup.LayoutParams.MATCH_PARENT

        // 画面枠（二重線）。タイトル・時計・一覧はこの中に入る
        val frame = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            val outer = GradientDrawable().apply {
                setColor(Color.BLACK)
                setStroke(dp(1), C_WHITE)
            }
            val inner = GradientDrawable().apply {
                setColor(Color.TRANSPARENT)
                setStroke(dp(1), C_WHITE)
            }
            background = LayerDrawable(arrayOf(outer, inner)).apply {
                setLayerInset(1, dp(4), dp(4), dp(4), dp(4))
            }
            setPadding(dp(9), dp(9), dp(9), dp(6))
        }

        // タイトルバー（白地に黒文字）
        titleBar = TextView(this).apply {
            dot(14f)
            setTextColor(Color.BLACK)
            setBackgroundColor(Color.WHITE)
            setPadding(dp(6), dp(2), dp(6), dp(2))
            // 長押しでピッ音の入/切
            setOnLongClickListener {
                themeMenu()
                true
            }
        }
        setTitleText()
        frame.addView(titleBar, LinearLayout.LayoutParams(match, wrap).apply { bottomMargin = dp(4) })

        // 時計（左に時刻、右に日付と曜日。横並びで背を低くする。TextClock は表示中だけ自動更新される）
        val clockBox = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER
            setPadding(dp(8), dp(2), dp(8), dp(6))
        }
        clockBox.addView(TextClock(this).apply {
            format24Hour = "HH:mm"
            format12Hour = "HH:mm"
            dot(38f)
            setTextColor(C_CYAN)
        }, LinearLayout.LayoutParams(wrap, wrap))
        val dateCol = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        dateCol.addView(TextClock(this).apply {
            format24Hour = "yyyy/MM/dd"
            format12Hour = "yyyy/MM/dd"
            dot(14f)
            setTextColor(C_WHITE)
        }, LinearLayout.LayoutParams(wrap, wrap))
        val wdRow = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
        wdRow.addView(TextClock(this).apply {
            format24Hour = "EEEE"
            format12Hour = "EEEE"
            dot(14f)
            setTextColor(C_YELLOW)
        }, LinearLayout.LayoutParams(wrap, wrap))
        val hv = TextView(this).apply {
            dot(14f)
            setTextColor(C_RED)
            maxLines = 1
        }
        holidayView = hv
        wdRow.addView(hv, LinearLayout.LayoutParams(wrap, wrap).apply { marginStart = dp(6) })
        dateCol.addView(wdRow, LinearLayout.LayoutParams(wrap, wrap))
        // 日付をタップ → カレンダー（祝日つき）
        dateCol.setOnClickListener {
            beep()
            showCalendar()
        }
        clockBox.addView(dateCol, LinearLayout.LayoutParams(wrap, wrap).apply { marginStart = dp(14) })
        // 時計をタップ → 時計アプリのアラーム画面
        clockBox.setOnClickListener {
            beep()
            openClock()
        }
        clockBox.setOnLongClickListener { pickClockApp(); true } // 開くアプリを自分で指定
        frame.addView(clockBox, LinearLayout.LayoutParams(match, wrap))
        frame.addView(View(this).apply { setBackgroundColor(C_WHITE) }, LinearLayout.LayoutParams(match, dp(1)).apply { bottomMargin = dp(2) })

        // 一覧（2列）
        list = GridView(this).apply {
            numColumns = 2
            stretchMode = GridView.STRETCH_COLUMN_WIDTH
            selector = ColorDrawable(Color.TRANSPARENT)
            isVerticalScrollBarEnabled = false
            overScrollMode = View.OVER_SCROLL_NEVER
            adapter = this@MainActivity.adapter
            setOnItemClickListener { _, _, pos, _ -> onRowClick(rows[pos]) }
            setOnItemLongClickListener { _, v, pos, _ -> startRowDrag(v, pos); true }
            setOnDragListener { _, e -> onGridDrag(e) }
        }
        frame.addView(list, LinearLayout.LayoutParams(match, 0, 1f))
        // 一覧が伸びたときに高さを取り直す
        list.addOnLayoutChangeListener { _, _, t, _, b, _, ot, _, ob ->
            if (b - t != ob - ot) adapter.notifyDataSetChanged()
        }
        frame.addView(View(this).apply { setBackgroundColor(C_WHITE) }, LinearLayout.LayoutParams(match, dp(1)).apply { topMargin = dp(2) })
        frame.addView(TextView(this).apply {
            text = " SYSTEM"
            dot(12f)
            setTextColor(Color.BLACK)
            setBackgroundColor(C_WHITE)
            setPadding(dp(4), 0, dp(4), 0)
        }, LinearLayout.LayoutParams(match, wrap).apply { topMargin = dp(6); bottomMargin = dp(4) })
        sysInfo = TextView(this).apply {
            dot(14f)
            setTextColor(C_WHITE)
            setPadding(dp(6), dp(2), dp(6), dp(4))
        }
        frame.addView(sysInfo, LinearLayout.LayoutParams(match, wrap))
        root.addView(frame, LinearLayout.LayoutParams(match, 0, 1f).apply { bottomMargin = dp(4) })

        // コマンド行（入力すると絞り込み）
        val cmd = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(8), dp(2), dp(8), dp(2))
        }
        prompt = TextView(this).apply {
            dot(17f)
            setTextColor(C_GREEN)
        }
        cmd.addView(prompt, LinearLayout.LayoutParams(wrap, wrap))
        val fw = fpx(17f).toInt()
        search = EditText(this).apply {
            dot(17f)
            setTextColor(C_WHITE)
            background = null
            // 入力中のカーソルも、細い線ではなくブロックにする
            if (Build.VERSION.SDK_INT >= 29) {
                setTextCursorDrawable(GradientDrawable().apply {
                    setColor(C_WHITE)
                    setSize(fw / 2, -1)
                })
            }
            isSingleLine = true
            imeOptions = EditorInfo.IME_ACTION_GO
            setPadding(dp(4), dp(6), dp(4), dp(6))
            addTextChangedListener(object : TextWatcher {
                override fun beforeTextChanged(s: CharSequence?, a: Int, b: Int, c: Int) {}
                override fun onTextChanged(s: CharSequence?, a: Int, b: Int, c: Int) {}
                override fun afterTextChanged(s: Editable?) = buildRows()
            })
            hint = " ? で質問" // 先頭の空白ぶんだけ、ブロックカーソルの右から始める
            setHintTextColor(C_CYAN)
            setOnEditorActionListener { _, _, _ ->
                onEnter()
                true
            }
        }
        cmd.addView(search, LinearLayout.LayoutParams(0, wrap, 1f))
        root.addView(cmd, LinearLayout.LayoutParams(match, wrap))

        // Fキー（2段×5）
        fbar = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        root.addView(fbar, LinearLayout.LayoutParams(match, wrap))

        quiet(root)
        setContentView(root)
    }

    // ---------- Windows クラシック風の画面（デスクトップ＋タスクバー） ----------

    private var taskbarH = 0
    private var termLs: TextView? = null
    private var termStatus: TermStatus? = null
    private var notifBox: LinearLayout? = null
    private var npBox: LinearLayout? = null
    private var recentBox: LinearLayout? = null
    private val npCtrls = ArrayList<android.media.session.MediaController>()
    private val npCb = object : android.media.session.MediaController.Callback() {
        override fun onPlaybackStateChanged(state: android.media.session.PlaybackState?) { refreshNow() }
        override fun onMetadataChanged(metadata: android.media.MediaMetadata?) { refreshNow() }
    }
    private val npListener = android.media.session.MediaSessionManager.OnActiveSessionsChangedListener { watchSessions(it) }

    private fun npCn() = ComponentName(this, NotifService::class.java)

    private fun watchSessions(list: List<android.media.session.MediaController>?) {
        npCtrls.forEach { try { it.unregisterCallback(npCb) } catch (e: Exception) {} }
        npCtrls.clear()
        list?.forEach { try { it.registerCallback(npCb, ui); npCtrls.add(it) } catch (e: Exception) {} }
        refreshNow()
    }

    private fun npStart() {
        if (!term || !notifAllowed()) return
        try {
            val m = getSystemService(Context.MEDIA_SESSION_SERVICE) as android.media.session.MediaSessionManager
            m.addOnActiveSessionsChangedListener(npListener, npCn(), ui)
            watchSessions(m.getActiveSessions(npCn()))
        } catch (e: Exception) {
        }
    }

    private fun npStop() {
        try {
            val m = getSystemService(Context.MEDIA_SESSION_SERVICE) as android.media.session.MediaSessionManager
            m.removeOnActiveSessionsChangedListener(npListener)
        } catch (e: Exception) {
        }
        npCtrls.forEach { try { it.unregisterCallback(npCb) } catch (e: Exception) {} }
        npCtrls.clear()
    }

    /** 音楽が再生中（または一時停止中）のときだけ、曲名と操作の文字ボタンを出す */
    private fun refreshNow() {
        val box = npBox ?: return
        box.removeAllViews()
        val c = npCtrls.firstOrNull { it.playbackState?.state == android.media.session.PlaybackState.STATE_PLAYING }
            ?: npCtrls.firstOrNull { it.playbackState?.state == android.media.session.PlaybackState.STATE_PAUSED }
        val md = c?.metadata
        val title = md?.getString(android.media.MediaMetadata.METADATA_KEY_TITLE)
        if (c == null || title.isNullOrEmpty()) {
            box.visibility = View.GONE
            return
        }
        val artist = md.getString(android.media.MediaMetadata.METADATA_KEY_ARTIST)
        val playing = c.playbackState?.state == android.media.session.PlaybackState.STATE_PLAYING
        box.visibility = View.VISIBLE
        box.addView(termLabel("now playing"), LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        box.addView(TextView(this).apply {
            dot(13f)
            setTextColor(T_GREEN)
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
            text = "♪ $title" + if (artist.isNullOrEmpty()) "" else " - $artist"
            setPadding(0, dp(2), 0, dp(1))
        })
        val row = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
        fun b(label: String, f: () -> Unit) = TextView(this).apply {
            dot(17f)
            setTextColor(T_GREEN)
            text = label
            setPadding(0, dp(5), dp(22), dp(5))
            setOnClickListener { beep(); try { f() } catch (e: Exception) {} }
        }
        row.addView(b("[<<]") { c.transportControls.skipToPrevious() })
        row.addView(b(if (playing) "[||]" else "[>]") { if (playing) c.transportControls.pause() else c.transportControls.play() })
        row.addView(b("[>>]") { c.transportControls.skipToNext() })
        box.addView(row)
    }

    private fun notifAllowed() =
        android.provider.Settings.Secure.getString(contentResolver, "enabled_notification_listeners")
            ?.contains(packageName) == true

    /** カラー絵文字はログから浮くので、文字にするか消す（✅→[OK]、❌→[NG]） */
    private fun plainText(t: String): String {
        val sb = StringBuilder()
        var i = 0
        while (i < t.length) {
            val cp = t.codePointAt(i)
            i += Character.charCount(cp)
            when {
                cp == 0x2705 || cp == 0x2714 -> sb.append("[OK]")
                cp == 0x274C || cp == 0x2716 -> sb.append("[NG]")
                cp == 0x26A0 -> sb.append("[!]")
                cp == 0xFE0F || cp == 0x200D || cp in 0x1F000..0x1FAFF || cp in 0x2600..0x27BF || cp in 0x2B00..0x2BFF -> {}
                else -> sb.appendCodePoint(cp)
            }
        }
        return sb.toString().replace(Regex("\\s+"), " ").trim()
    }

    /** 通知の「開く」動作を送る。だめならそのアプリを普通に起動する */
    private fun openNotif(n: NotifService.Item) {
        try {
            val pi = n.open
            if (pi != null) {
                var opt: Bundle? = null
                if (Build.VERSION.SDK_INT >= 34) {
                    opt = android.app.ActivityOptions.makeBasic()
                        .setPendingIntentBackgroundActivityStartMode(android.app.ActivityOptions.MODE_BACKGROUND_ACTIVITY_START_ALLOWED)
                        .toBundle()
                }
                pi.send(this, 0, null, null, null, null, opt)
                return
            }
        } catch (e: Exception) {
        }
        try {
            packageManager.getLaunchIntentForPackage(n.pkg)?.let { startActivity(it) }
        } catch (e: Exception) {
            Toast.makeText(this, "開けませんでした", Toast.LENGTH_SHORT).show()
        }
    }

    /** 通知を最新4件まで、ログの行として並べる。押すとそのアプリの通知を開き、長押しで消す */
    private fun refreshNotif() {
        val box = notifBox ?: return
        box.removeAllViews()
        fun line(t: String, color: Int = 0xFF1FBF1F.toInt()) = TextView(this).apply {
            dot(13f)
            setTextColor(color)
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
            text = t
            setPadding(0, dp(3), 0, dp(3))
        }
        if (!notifAllowed()) {
            box.addView(line("tail: 通知を読む許可がありません（タップで設定）", T_GREEN).apply {
                setOnClickListener {
                    beep()
                    try { startActivity(Intent("android.settings.ACTION_NOTIFICATION_LISTENER_SETTINGS")) } catch (e: Exception) {}
                }
            })
            return
        }
        val now = synchronized(NotifService.items) { NotifService.items.take(3) }
        if (now.isEmpty()) {
            box.addView(line("(新しい通知はありません)"))
            return
        }
        val fmt = java.text.SimpleDateFormat("HH:mm", java.util.Locale.JAPAN)
        for (n0 in now) {
            val name = try {
                packageManager.getApplicationLabel(packageManager.getApplicationInfo(n0.pkg, 0)).toString()
            } catch (e: Exception) { n0.pkg }
            box.addView(line("${fmt.format(java.util.Date(n0.time))} [$name] ${plainText(n0.text)}").apply {
                setOnClickListener {
                    beep()
                    (tag as? NotifService.Item)?.let { n -> openNotif(n) }
                }
                setOnLongClickListener {
                    beep()
                    (tag as? NotifService.Item)?.let { n -> NotifService.dismiss(n.key) }
                    true
                }
                tag = n0
            })
        }
    }
    private var termHist: TextView? = null
    private val hist = ArrayList<String>()

    private fun termLabel(cmd: String) = TextView(this).apply {
        dot(13f)
        setTextColor(0xFF1FBF1F.toInt())
        text = "chako@home:~\$ " + cmd
    }

    /** 押したり打ったりしたものを、コマンドとして履歴に流す（最新3つ） */
    private fun termEcho(cmd: String) {
        if (cmd.isEmpty()) return
        hist.add(cmd)
        while (hist.size > 3) hist.removeAt(0)
        refreshHist()
    }

    private fun refreshHist() {
        termHist?.text = hist.joinToString("\n") { "chako@home:~\$ " + it }
    }
    private var treeBox: LinearLayout? = null

    /** 左のツリー（アプリ／フォルダ／隠しアプリ／GAMES とその中の種類）。今いる場所を紺で反転 */
    private fun buildTree() {
        val box = treeBox ?: return
        box.removeAllViews()
        val c = cur
        fun node(label: String, depth: Int, dir: String?, sel: Boolean) {
            box.addView(TextView(this).apply {
                text = label
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 12f)
                maxLines = 1
                ellipsize = TextUtils.TruncateAt.END
                setTextColor(if (sel) Color.WHITE else Color.BLACK)
                if (sel) setBackgroundColor(W_NAVY)
                val ic = BitmapDrawable(resources, winFolder()).apply { setBounds(0, 0, dp(16), dp(16)) }
                setCompoundDrawables(ic, null, null, null)
                compoundDrawablePadding = dp(4)
                setPadding(dp(4 + 10 * depth), dp(8), dp(2), dp(8))
                setOnClickListener { beep(); enter(dir) }
            }, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        }
        node("アプリ", 0, null, c == null)
        loadFolders().keys.sorted().forEach { node(it, 1, it, c == it) }
        node("隠しアプリ", 1, HIDDEN, c == HIDDEN)
        node("GAMES", 0, GAMES, c == GAMES)
        if (c == GAMES || (c != null && c.startsWith(GAMEP))) {
            try {
                val gh = gameHidden()
                val vis = gameList().filter { gameShowHidden || it.path !in gh }
                vis.groupBy { gameTag(it) }.toSortedMap().forEach { (t, l) ->
                    node("$t (${l.size})", 1, GAMEP + t, c == GAMEP + t)
                }
                if (vis.isNotEmpty()) node("全部 (${vis.size})", 1, GAMEP + "*", c == GAMEP + "*")
            } catch (e: Exception) {
            }
        }
    }
    private var winTitle: TextView? = null
    private var sideBar: View? = null
    private var sideScrim: View? = null
    private var sideHandle: View? = null
    private var sideOpen = false

    private fun openSide() {
        val sb = sideBar ?: return
        sideOpen = true
        sideScrim?.visibility = View.VISIBLE
        sideHandle?.visibility = View.GONE
        sb.animate().translationX(0f).setDuration(140).start()
    }

    private fun closeSide() {
        val sb = sideBar ?: return
        if (!sideOpen) return
        sideOpen = false
        sideScrim?.visibility = View.GONE
        sideHandle?.visibility = View.VISIBLE
        sb.animate().translationX(dp(66).toFloat()).setDuration(120).start()
    }

    private fun buildWinUi() {
        val wrap = ViewGroup.LayoutParams.WRAP_CONTENT
        val match = ViewGroup.LayoutParams.MATCH_PARENT
        val root = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setBackgroundColor(W_TEAL)
        }
        // 他の処理が使う部品（画面には出さない）
        titleBar = TextView(this)
        setTitleText()
        sysInfo = TextView(this)
        fbar = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }

        list = GridView(this).apply {
            numColumns = 4
            stretchMode = GridView.STRETCH_COLUMN_WIDTH
            selector = ColorDrawable(Color.TRANSPARENT)
            isVerticalScrollBarEnabled = false
            overScrollMode = View.OVER_SCROLL_NEVER
            verticalSpacing = dp(2)
            setPadding(dp(2), dp(4), dp(2), dp(4))
            clipToPadding = false
            adapter = this@MainActivity.adapter
            setOnItemClickListener { _, _, pos, _ -> onRowClick(rows[pos]) }
            setOnItemLongClickListener { _, v, pos, _ -> startRowDrag(v, pos); true }
            setOnDragListener { _, e -> onGridDrag(e) }
        }

        // アプリ一覧のウィンドウ（タイトルバー＋×＋へこんだ白い中身）
        val frame = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            background = Bevel(W_GRAY, true, dp(1))
            setPadding(dp(3), dp(3), dp(3), dp(3))
        }
        val titleRow = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setBackgroundColor(W_NAVY)
            setPadding(dp(6), dp(3), dp(3), dp(3))
        }
        winTitle = TextView(this).apply {
            text = "アプリ"
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 14f)
            typeface = Typeface.DEFAULT_BOLD
            setTextColor(Color.WHITE)
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
        }
        titleRow.addView(winTitle, LinearLayout.LayoutParams(0, wrap, 1f))
        titleRow.addView(TextView(this).apply {
            text = "×"
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 15f)
            typeface = Typeface.DEFAULT_BOLD
            setTextColor(Color.BLACK)
            gravity = Gravity.CENTER
            background = btnBg()
            setPadding(dp(12), 0, dp(12), 0)
            setOnClickListener { beep(); onBackPressed() } // フォルダの中なら一つ戻る
        }, LinearLayout.LayoutParams(wrap, dp(26)))
        frame.addView(titleRow, LinearLayout.LayoutParams(match, wrap))
        val body = FrameLayout(this).apply {
            background = Bevel(Color.WHITE, false, dp(1))
            setPadding(dp(2), dp(2), dp(2), dp(2))
        }
        // 左にフォルダのツリー、右にアイコン一覧（エクスプローラー風）
        val tree = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        treeBox = tree
        val treeScroll = ScrollView(this).apply {
            isVerticalScrollBarEnabled = false
            overScrollMode = View.OVER_SCROLL_NEVER
            setBackgroundColor(Color.WHITE)
            addView(tree, FrameLayout.LayoutParams(match, wrap))
        }
        val split = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
        split.addView(treeScroll, LinearLayout.LayoutParams(dp(104), match))
        split.addView(View(this).apply { setBackgroundColor(0xFF808080.toInt()) }, LinearLayout.LayoutParams(dp(1), match))
        split.addView(list, LinearLayout.LayoutParams(0, match, 1f))
        body.addView(split, FrameLayout.LayoutParams(match, match))
        frame.addView(body, LinearLayout.LayoutParams(match, 0, 1f).apply { topMargin = dp(3) })

        // 右のバー（上=時刻・日付、下=Fキーに割り当てたアプリ）。普段は隠れていて、右端のつまみで出る
        val side = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            background = Bevel(W_GRAY, true, dp(1))
            setPadding(dp(4), dp(6), dp(4), dp(4))
        }
        side.addView(TextClock(this).apply {
            format24Hour = "HH:mm"
            format12Hour = "HH:mm"
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 16f)
            typeface = Typeface.DEFAULT_BOLD
            setTextColor(Color.BLACK)
            gravity = Gravity.CENTER
            background = btnBg()
            setOnClickListener { beep(); closeSide(); openClock() }
            setOnLongClickListener { pickClockApp(); true }
        }, LinearLayout.LayoutParams(match, dp(46)))
        side.addView(TextClock(this).apply {
            format24Hour = "M/d'\n'(E)"
            format12Hour = "M/d'\n'(E)"
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 14f)
            typeface = Typeface.DEFAULT_BOLD
            setTextColor(Color.BLACK)
            gravity = Gravity.CENTER
            background = btnBg()
            setOnClickListener { beep(); closeSide(); showCalendar() }
        }, LinearLayout.LayoutParams(match, dp(54)).apply { topMargin = dp(10) })
        side.addView(View(this).apply { background = Bevel(W_GRAY, false, 1) },
            LinearLayout.LayoutParams(match, dp(4)).apply { setMargins(0, dp(10), 0, dp(6)) })
        side.addView(fbar, LinearLayout.LayoutParams(match, 0, 1f))
        side.translationX = dp(66).toFloat()
        sideBar = side

        // つまみ（触ると右のバーが出る）と、バーが出ている間の「閉じる」用の透明な幕
        val handle = TextView(this).apply {
            text = "◀"
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 11f)
            setTextColor(Color.BLACK)
            gravity = Gravity.CENTER
            background = Bevel(W_GRAY, true, dp(1))
            setOnTouchListener { _, e ->
                if (e.action == MotionEvent.ACTION_DOWN) {
                    beep()
                    openSide()
                }
                true
            }
        }
        sideHandle = handle
        val scrim = View(this).apply {
            visibility = View.GONE
            setOnClickListener { closeSide() }
        }
        sideScrim = scrim

        val content = FrameLayout(this)
        content.addView(frame, FrameLayout.LayoutParams(match, match).apply { setMargins(dp(6), dp(6), dp(26), dp(6)) })
        content.addView(handle, FrameLayout.LayoutParams(dp(20), dp(120), Gravity.END or Gravity.CENTER_VERTICAL).apply { marginEnd = dp(3) })
        content.addView(scrim, FrameLayout.LayoutParams(match, match))
        content.addView(side, FrameLayout.LayoutParams(dp(66), match, Gravity.END))
        root.addView(content, LinearLayout.LayoutParams(match, 0, 1f))

        // タスクバー
        val bar = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            background = Bevel(W_GRAY, true, dp(1))
            setPadding(dp(4), dp(4), dp(4), dp(4))
            setOnLongClickListener { themeMenu(); true }
        }
        // スタートボタン
        val start = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER
            background = btnBg()
            setPadding(dp(8), dp(6), dp(10), dp(6))
            setOnClickListener { startMenu() }
            setOnLongClickListener { themeMenu(); true }
        }
        val flag = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        for (rowColors in listOf(intArrayOf(0xFFFF0000.toInt(), 0xFF00A000.toInt()), intArrayOf(0xFF0000FF.toInt(), 0xFFFFD000.toInt()))) {
            val fr = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
            for (cc in rowColors) fr.addView(View(this).apply { setBackgroundColor(cc) }, LinearLayout.LayoutParams(dp(7), dp(7)).apply { setMargins(dp(1) / 2, dp(1) / 2, dp(1) / 2, dp(1) / 2) })
            flag.addView(fr)
        }
        start.addView(flag, LinearLayout.LayoutParams(wrap, wrap).apply { marginEnd = dp(5) })
        start.addView(TextView(this).apply {
            text = "スタート"
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 14f)
            typeface = Typeface.DEFAULT_BOLD
            setTextColor(Color.BLACK)
        }, LinearLayout.LayoutParams(wrap, wrap))
        bar.addView(start, LinearLayout.LayoutParams(wrap, wrap))

        // 今いる場所（押すと一つ戻る）
        prompt = TextView(this).apply {
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 12f)
            setTextColor(Color.BLACK)
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.START
            maxWidth = dp(76)
            gravity = Gravity.CENTER
            background = Bevel(W_GRAY, false, dp(1))
            setPadding(dp(6), dp(8), dp(6), dp(8))
            setOnClickListener {
                beep()
                onBackPressed()
            }
        }
        bar.addView(prompt, LinearLayout.LayoutParams(wrap, wrap).apply { marginStart = dp(4) })

        // コマンド行（入力すると絞り込み。? で質問）
        search = EditText(this).apply {
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 14f)
            setTextColor(Color.BLACK)
            setHintTextColor(0xFF707070.toInt())
            background = Bevel(Color.WHITE, false, dp(1))
            isSingleLine = true
            imeOptions = EditorInfo.IME_ACTION_GO
            setPadding(dp(6), dp(6), dp(6), dp(6))
            hint = "検索 / ? で質問"
            addTextChangedListener(object : TextWatcher {
                override fun beforeTextChanged(s: CharSequence?, a: Int, b: Int, c: Int) {}
                override fun onTextChanged(s: CharSequence?, a: Int, b: Int, c: Int) {}
                override fun afterTextChanged(s: Editable?) = buildRows()
            })
            setOnEditorActionListener { _, _, _ ->
                onEnter()
                true
            }
        }
        bar.addView(search, LinearLayout.LayoutParams(0, wrap, 1f).apply { marginStart = dp(4) })

        // 通知領域の時計（表示だけ。押しても何も起きない）
        bar.addView(TextClock(this).apply {
            format24Hour = "HH:mm"
            format12Hour = "HH:mm"
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f)
            setTextColor(Color.BLACK)
            gravity = Gravity.CENTER
            background = Bevel(W_GRAY, false, dp(1))
            setPadding(dp(8), dp(8), dp(8), dp(8))
        }, LinearLayout.LayoutParams(wrap, wrap).apply { marginStart = dp(4) })

        root.addView(bar, LinearLayout.LayoutParams(match, wrap))
        bar.post { taskbarH = bar.height }
        quiet(root)
        setContentView(root)
    }

    private fun startItems(): ArrayList<Pair<String, (() -> Unit)?>> {
        val items = ArrayList<Pair<String, (() -> Unit)?>>()
        items.add("プログラム" to {
            val hid = hiddenSet()
            val l = all.filter { it.pkg !in hid }
            pcMenu("プログラム", l.map { it.label }) { launch(l[it]) }
        })
        items.add("設定" to {
            try { startActivity(Intent(Settings.ACTION_SETTINGS)) } catch (e: Exception) { }
        })
        items.add("ファイル名を指定して実行..." to {
            search.requestFocus()
            (getSystemService(Context.INPUT_METHOD_SERVICE) as InputMethodManager).showSoftInput(search, 0)
        })
        items.add("" to null)
        items.add("カレンダー" to { showCalendar() })
        items.add("時計・アラーム" to { openClock() })
        items.add("隠しアプリ" to { enter(HIDDEN) })
        items.add("システム情報" to { sysDialog() })
        items.add("" to null)
        items.add("表示の切り替え..." to { themeMenu() })
        return items
    }

    /** スタートメニュー（プログラム、設定、実行、カレンダー、時計、隠しアプリ、システム情報、表示の切り替え） */
    private fun startMenu() {
        beep()
        val wrap = ViewGroup.LayoutParams.WRAP_CONTENT
        val match = ViewGroup.LayoutParams.MATCH_PARENT
        val d = Dialog(this)
        d.requestWindowFeature(Window.FEATURE_NO_TITLE)
        val items = startItems()
        val col = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        col.addView(TextView(this).apply {
            text = "CHAKO HOME  Ver$VER"
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f)
            typeface = Typeface.DEFAULT_BOLD
            setTextColor(Color.WHITE)
            setBackgroundColor(W_NAVY)
            setPadding(dp(10), dp(8), dp(10), dp(8))
        }, LinearLayout.LayoutParams(match, wrap).apply { bottomMargin = dp(2) })
        for ((label, f) in items) {
            if (f == null) {
                col.addView(View(this).apply { background = Bevel(W_GRAY, false, dp(1) / 2 + 1) },
                    LinearLayout.LayoutParams(match, dp(4)).apply { setMargins(dp(2), dp(3), dp(2), dp(3)) })
                continue
            }
            col.addView(TextView(this).apply {
                text = label
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 15f)
                setTextColor(selFg())
                background = selBg()
                maxLines = 1
                ellipsize = TextUtils.TruncateAt.END
                setPadding(dp(14), dp(11), dp(14), dp(11))
                setOnClickListener {
                    beep()
                    d.dismiss()
                    f()
                }
            }, LinearLayout.LayoutParams(match, wrap))
        }
        val sv = ScrollView(this).apply {
            background = Bevel(W_GRAY, true, dp(1))
            setPadding(dp(3), dp(3), dp(3), dp(3))
            isVerticalScrollBarEnabled = false
            addView(col)
        }
        d.setContentView(sv)
        d.window?.apply {
            setBackgroundDrawable(ColorDrawable(Color.TRANSPARENT))
            setLayout(dp(240), wrap)
            clearFlags(WindowManager.LayoutParams.FLAG_DIM_BEHIND)
            val lp = attributes
            lp.gravity = Gravity.BOTTOM or Gravity.START
            lp.x = 0
            lp.y = taskbarH
            attributes = lp
        }
        d.window?.decorView?.let { quiet(it) }
        d.show()
    }

    private fun sysDialog() {
        updateSys()
        val tv = TextView(this).apply {
            dot(14f)
            setTextColor(C_WHITE)
            text = sysInfo.text
            setPadding(dp(8), dp(6), dp(8), dp(8))
        }
        val d = pcFrame("SYSTEM", tv)
        tv.setOnClickListener { d.dismiss() }
        d.show()
    }

    /** タイトル／タスクバー／スタートの長押しで出る、表示の切り替えメニュー */
    private fun themeMenu() {
        val names = listOf("98" to "PC98風", "win" to "Windows風", "w31" to "Windows 3.1風", "term" to "ターミナル風", "mac" to "昔のMac風")
        val items = ArrayList<String>()
        items.add("ピッ音: " + if (beepOn()) "ON → OFFにする" else "OFF → ONにする")
        names.forEach { (k, n) -> items.add((if (theme == k) "● " else "○ ") + n) }
        pcMenu("表示の切り替え", items) { w ->
            if (w == 0) {
                prefs.edit().putBoolean("beep", !beepOn()).apply()
                setTitleText()
                beep()
            } else if (names[w - 1].first != theme) {
                switchTheme(names[w - 1].first)
            }
        }
    }

    // ---------- Windows 3.1風（プログラムマネージャ） ----------

    private fun flat(fill: Int) = GradientDrawable().apply {
        setColor(fill)
        setStroke(dp(1), Color.BLACK)
    }

    private fun fileMenu(title: String = "ファイル") {
        val fl = startItems().filter { it.second != null }
        pcMenu(title, fl.map { it.first }) { w -> fl[w].second?.invoke() }
    }

    private fun windowMenu() {
        val names = ArrayList<String>()
        val dirs = ArrayList<String?>()
        names.add("アプリ"); dirs.add(null)
        loadFolders().keys.sorted().forEach { names.add(it); dirs.add(it) }
        names.add("隠しアプリ"); dirs.add(HIDDEN)
        names.add("GAMES"); dirs.add(GAMES)
        pcMenu("ウィンドウ", names) { enter(dirs[it]) }
    }

    private fun buildW31Ui() {
        val wrap = ViewGroup.LayoutParams.WRAP_CONTENT
        val match = ViewGroup.LayoutParams.MATCH_PARENT
        val root = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setBackgroundColor(0xFFA0A0A0.toInt())
        }
        titleBar = TextView(this)
        setTitleText()
        sysInfo = TextView(this)
        prompt = TextView(this)
        fbar = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }

        list = GridView(this).apply {
            numColumns = 4
            stretchMode = GridView.STRETCH_COLUMN_WIDTH
            selector = ColorDrawable(Color.TRANSPARENT)
            isVerticalScrollBarEnabled = false
            overScrollMode = View.OVER_SCROLL_NEVER
            verticalSpacing = dp(2)
            setPadding(dp(2), dp(4), dp(2), dp(4))
            clipToPadding = false
            adapter = this@MainActivity.adapter
            setOnItemClickListener { _, _, pos, _ -> onRowClick(rows[pos]) }
            setOnItemLongClickListener { _, v, pos, _ -> startRowDrag(v, pos); true }
            setOnDragListener { _, e -> onGridDrag(e) }
        }

        // プログラムマネージャの窓
        val pm = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            background = flat(W_GRAY)
            setPadding(dp(3), dp(3), dp(3), dp(3))
        }
        val tr = FrameLayout(this).apply { setBackgroundColor(W_NAVY) }
        tr.addView(TextView(this).apply {
            text = "プログラム マネージャ"
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 14f)
            typeface = Typeface.DEFAULT_BOLD
            setTextColor(Color.WHITE)
            gravity = Gravity.CENTER
        }, FrameLayout.LayoutParams(match, dp(30)))
        tr.addView(TextView(this).apply { // 左のコントロールボックス（押すと表示の切り替え）
            text = "─"
            setTextColor(Color.BLACK)
            gravity = Gravity.CENTER
            background = flat(W_GRAY)
            setOnClickListener { beep(); themeMenu() }
        }, FrameLayout.LayoutParams(dp(30), dp(30), Gravity.START))
        tr.addView(TextView(this).apply { // 右の▲（一つ戻る）
            text = "▲"
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 11f)
            setTextColor(Color.BLACK)
            gravity = Gravity.CENTER
            background = flat(W_GRAY)
            setOnClickListener { beep(); onBackPressed() }
        }, FrameLayout.LayoutParams(dp(30), dp(30), Gravity.END))
        pm.addView(tr, LinearLayout.LayoutParams(match, wrap))

        // メニューバー
        val mb = LinearLayout(this).apply { setBackgroundColor(Color.WHITE) }
        fun mi(label: String, f: () -> Unit) = TextView(this).apply {
            text = label
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f)
            setTextColor(selFg())
            background = selBg()
            setPadding(dp(9), dp(9), dp(9), dp(9))
            setOnClickListener { beep(); f() }
        }
        mb.addView(mi("ファイル(F)") { fileMenu() })
        mb.addView(mi("オプション(O)") { themeMenu() })
        mb.addView(mi("ウィンドウ(W)") { windowMenu() })
        mb.addView(mi("ヘルプ(H)") { Toast.makeText(this, "CHAKO HOME  Ver$VER", Toast.LENGTH_SHORT).show() })
        pm.addView(mb, LinearLayout.LayoutParams(match, wrap))
        pm.addView(View(this).apply { setBackgroundColor(Color.BLACK) }, LinearLayout.LayoutParams(match, dp(1)))

        // 作業領域の中に、グループの窓
        val ws = FrameLayout(this).apply { setBackgroundColor(Color.WHITE) }
        val cw = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            background = flat(W_GRAY)
            setPadding(dp(2), dp(2), dp(2), dp(2))
        }
        winTitle = TextView(this).apply {
            text = "アプリ"
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f)
            typeface = Typeface.DEFAULT_BOLD
            setTextColor(Color.WHITE)
            setBackgroundColor(W_NAVY)
            gravity = Gravity.CENTER
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
            setPadding(dp(4), dp(5), dp(4), dp(5))
        }
        cw.addView(winTitle, LinearLayout.LayoutParams(match, wrap))
        val gb = FrameLayout(this).apply { background = flat(Color.WHITE) }
        gb.addView(list, FrameLayout.LayoutParams(match, match))
        cw.addView(gb, LinearLayout.LayoutParams(match, 0, 1f))
        ws.addView(cw, FrameLayout.LayoutParams(match, match).apply { setMargins(dp(6), dp(6), dp(6), dp(6)) })
        pm.addView(ws, LinearLayout.LayoutParams(match, 0, 1f))
        root.addView(pm, LinearLayout.LayoutParams(match, 0, 1f).apply { setMargins(dp(6), dp(6), dp(6), dp(2)) })

        // 机の上に並ぶ「最小化アイコン」＝Fキーのアプリ
        root.addView(fbar, LinearLayout.LayoutParams(match, wrap).apply { setMargins(dp(6), 0, dp(6), 0) })

        // コマンド行
        val cmd = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(8), dp(4), dp(8), dp(6))
        }
        cmd.addView(TextView(this).apply {
            text = "実行:"
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f)
            typeface = Typeface.DEFAULT_BOLD
            setTextColor(Color.BLACK)
        }, LinearLayout.LayoutParams(wrap, wrap).apply { marginEnd = dp(6) })
        search = mkSearch(Color.BLACK, 0xFF707070.toInt(), flat(Color.WHITE), 14f, "検索 / ? で質問")
        cmd.addView(search, LinearLayout.LayoutParams(0, wrap, 1f))
        root.addView(cmd, LinearLayout.LayoutParams(match, wrap))
        quiet(root)
        setContentView(root)
    }

    private fun mkSearch(fg: Int, hintFg: Int, bg: Drawable, sp: Float, hintText: String) = EditText(this).apply {
        setTextSize(TypedValue.COMPLEX_UNIT_SP, sp)
        setTextColor(fg)
        setHintTextColor(hintFg)
        background = bg
        isSingleLine = true
        imeOptions = EditorInfo.IME_ACTION_GO
        setPadding(dp(8), dp(8), dp(8), dp(8))
        hint = hintText
        addTextChangedListener(object : TextWatcher {
            override fun beforeTextChanged(s: CharSequence?, a: Int, b: Int, c: Int) {}
            override fun onTextChanged(s: CharSequence?, a: Int, b: Int, c: Int) {}
            override fun afterTextChanged(s: Editable?) = buildRows()
        })
        setOnEditorActionListener { _, _, _ ->
            onEnter()
            true
        }
    }

    private fun buildW31Fkeys() {
        fbar.removeAllViews()
        val icon = dp(32)
        for (line in 0..1) {
            val row = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
            for (c in 0..4) {
                val i = line * 5 + c
                val v = fkey(i)
                val cell = LinearLayout(this).apply {
                    orientation = LinearLayout.VERTICAL
                    gravity = Gravity.CENTER_HORIZONTAL
                    setPadding(dp(2), dp(4), dp(2), dp(3))
                    background = StateListDrawable().apply {
                        addState(intArrayOf(android.R.attr.state_pressed), ColorDrawable(0x55000080))
                        addState(intArrayOf(), ColorDrawable(Color.TRANSPARENT))
                    }
                    setOnClickListener { beep(); runF(i) }
                    setOnLongClickListener { pickForF(i); true }
                }
                val bmp = when {
                    v.isEmpty() -> null
                    v == DIAL -> winGeneric(10)
                    v == GAMES -> winGeneric(5)
                    else -> all.firstOrNull { it.pkg == v }?.let { winIcon(it) } ?: winGeneric(0)
                }
                cell.addView(ImageView(this).apply {
                    scaleType = ImageView.ScaleType.FIT_CENTER
                    if (bmp != null) setImageBitmap(bmp) else setImageBitmap(winGeneric(11))
                }, LinearLayout.LayoutParams(icon, icon))
                cell.addView(TextView(this).apply {
                    text = if (v.isEmpty()) "F${i + 1}" else fLabel(v)
                    setTextSize(TypedValue.COMPLEX_UNIT_SP, 10f)
                    setTextColor(if (v.isEmpty()) 0xFF505050.toInt() else Color.BLACK)
                    gravity = Gravity.CENTER
                    maxLines = 1
                    ellipsize = TextUtils.TruncateAt.END
                }, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
                quiet(cell)
                row.addView(cell, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
            }
            fbar.addView(row, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        }
    }

    // ---------- 昔のMac風（System 7 / 漢字Talk。白黒・ドット絵） ----------

    private var macInfo: TextView? = null
    private val macCache = LruCache<String, Bitmap>(150)
    private val macMisc = HashMap<String, Bitmap>()

    private fun macBtn() = StateListDrawable().apply {
        addState(intArrayOf(android.R.attr.state_pressed), GradientDrawable().apply { setColor(Color.BLACK); setStroke(dp(1), Color.BLACK) })
        addState(intArrayOf(), flat(Color.WHITE))
    }

    /** 机の模様（白黒の市松＝50%の灰色） */
    private fun macDesk(): Drawable {
        val b = Bitmap.createBitmap(2, 2, Bitmap.Config.ARGB_8888)
        b.setPixel(0, 0, Color.BLACK); b.setPixel(1, 1, Color.BLACK)
        b.setPixel(1, 0, Color.WHITE); b.setPixel(0, 1, Color.WHITE)
        return BitmapDrawable(resources, b).apply {
            setTileModeXY(Shader.TileMode.REPEAT, Shader.TileMode.REPEAT)
            paint.isFilterBitmap = false
        }
    }

    /** タイトルバーの横縞 */
    private fun macStripes(): Drawable {
        val b = Bitmap.createBitmap(1, 4, Bitmap.Config.ARGB_8888)
        b.setPixel(0, 0, Color.BLACK); b.setPixel(0, 1, Color.BLACK)
        b.setPixel(0, 2, Color.WHITE); b.setPixel(0, 3, Color.WHITE)
        return BitmapDrawable(resources, b).apply {
            setTileModeXY(Shader.TileMode.REPEAT, Shader.TileMode.REPEAT)
            paint.isFilterBitmap = false
        }
    }

    /** アプリの絵を 32x32 の白黒（ディザ＋黒い縁取り）にする */
    private fun macIcon(app: App): Bitmap? {
        macCache.get(app.pkg)?.let { return it }
        return try {
            val d = appIcon(app)
            val big = Bitmap.createBitmap(32, 32, Bitmap.Config.ARGB_8888)
            d.setBounds(0, 0, 32, 32)
            d.draw(Canvas(big))
            val out = Bitmap.createBitmap(32, 32, Bitmap.Config.ARGB_8888)
            val bayer = intArrayOf(0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5)
            fun solid(x: Int, y: Int) = x in 0..31 && y in 0..31 && Color.alpha(big.getPixel(x, y)) > 100
            for (y in 0 until 32) for (x in 0 until 32) {
                if (solid(x, y)) {
                    val px = big.getPixel(x, y)
                    val lum = (0.3f * Color.red(px) + 0.59f * Color.green(px) + 0.11f * Color.blue(px)) / 255f * 16f
                    out.setPixel(x, y, if (lum > bayer[(y and 3) * 4 + (x and 3)]) Color.WHITE else Color.BLACK)
                } else if (solid(x - 1, y) || solid(x + 1, y) || solid(x, y - 1) || solid(x, y + 1)) {
                    out.setPixel(x, y, Color.BLACK)
                }
            }
            big.recycle()
            macCache.put(app.pkg, out)
            out
        } catch (e: Exception) {
            null
        }
    }

    private fun macFolder(): Bitmap = macMisc.getOrPut("folder") {
        val b = Bitmap.createBitmap(32, 32, Bitmap.Config.ARGB_8888)
        for (x in 2..29) for (y in 8..27) {
            val edge = x == 2 || x == 29 || y == 8 || y == 27
            b.setPixel(x, y, if (edge) Color.BLACK else Color.WHITE)
        }
        for (x in 2..12) b.setPixel(x, 5, Color.BLACK)
        for (y in 5..8) { b.setPixel(2, y, Color.BLACK); b.setPixel(12, y, Color.BLACK) }
        for (x in 3..28) for (y in 20..26) if ((x + y) % 2 == 0) b.setPixel(x, y, Color.BLACK)
        b
    }

    private fun macDoc(kind: Int): Bitmap = macMisc.getOrPut("doc$kind") {
        val b = Bitmap.createBitmap(32, 32, Bitmap.Config.ARGB_8888)
        for (x in 7..24) for (y in 3..28) {
            val edge = x == 7 || x == 24 || y == 3 || y == 28
            b.setPixel(x, y, if (edge) Color.BLACK else Color.WHITE)
        }
        val ch = when (kind) { 3 -> "+"; 4 -> "…"; 7 -> "↻"; 8 -> "⌕"; 9 -> "!"; 10 -> "TEL"; 11, 0 -> ""; else -> "?" }
        if (ch.isNotEmpty()) {
            val p = Paint().apply {
                isAntiAlias = false
                color = Color.BLACK
                textSize = if (ch.length > 1) 9f else 16f
                textAlign = Paint.Align.CENTER
                typeface = Typeface.DEFAULT_BOLD
            }
            Canvas(b).drawText(ch, 16f, 20f, p)
        }
        b
    }

    private fun macCell(r: Row, position: Int, convertView: View?): View {
        val sz = 32 * maxOf(1, dp(46) / 32)
        val cell = (convertView as? LinearLayout) ?: LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER_HORIZONTAL
            setPadding(dp(2), dp(8), dp(2), dp(4))
            isSoundEffectsEnabled = false
            addView(ImageView(this@MainActivity).apply { scaleType = ImageView.ScaleType.FIT_XY },
                LinearLayout.LayoutParams(sz, sz))
            addView(TextView(this@MainActivity).apply {
                dot(13f)
                gravity = Gravity.CENTER
                maxLines = 2
                ellipsize = TextUtils.TruncateAt.END
                setTextColor(selFg())
                background = selBg()
                isDuplicateParentStateEnabled = true // 押している間は名前が白黒反転
                setPadding(dp(4), dp(1), dp(4), dp(1))
            }, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { topMargin = dp(3) })
        }
        cell.minimumHeight = dp(96)
        val icon = cell.getChildAt(0) as ImageView
        val tv = cell.getChildAt(1) as TextView
        if (position == dragOver) cell.setBackgroundColor(0xFFC0C0C0.toInt()) else cell.background = null
        tv.text = r.text.replace("[", "").replace("]", "")
        val bmp = when (r.kind) {
            0 -> r.app?.let { macIcon(it) } ?: macDoc(0)
            1, 2, 5 -> macFolder()
            else -> macDoc(r.kind)
        }
        icon.setImageDrawable(pixelDrawable(bmp))
        return cell
    }

    private fun macFileMenu() {
        val items = listOf<Pair<String, () -> Unit>>(
            "新規フォルダ" to { promptNewDir() },
            "ひとつ上へ" to { onBackPressed() },
            "場所を移動..." to { windowMenu() },
            "検索..." to {
                search.requestFocus()
                (getSystemService(Context.INPUT_METHOD_SERVICE) as InputMethodManager).showSoftInput(search, 0)
            }
        )
        pcMenu("ファイル", items.map { it.first }) { items[it].second() }
    }

    private fun macSpecialMenu() {
        val items = listOf<Pair<String, () -> Unit>>(
            "隠しアプリ" to { enter(HIDDEN) },
            "システム情報" to { sysDialog() },
            "バージョン情報..." to { Toast.makeText(this, "CHAKO HOME  Ver$VER", Toast.LENGTH_SHORT).show() }
        )
        pcMenu("特別", items.map { it.first }) { items[it].second() }
    }

    private fun buildMacUi() {
        val wrap = ViewGroup.LayoutParams.WRAP_CONTENT
        val match = ViewGroup.LayoutParams.MATCH_PARENT
        val root = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            background = macDesk()
        }
        titleBar = TextView(this)
        setTitleText()
        sysInfo = TextView(this)
        prompt = TextView(this)
        fbar = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }

        // メニューバー（◆ ファイル 表示 特別 ……… 時刻）
        val mb = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setBackgroundColor(Color.WHITE)
        }
        fun mi(label: String, f: () -> Unit) = TextView(this).apply {
            text = label
            dot(15f)
            setTextColor(selFg())
            background = selBg()
            setPadding(dp(12), dp(10), dp(12), dp(10))
            setOnClickListener { beep(); f() }
        }
        mb.addView(mi("◆") { fileMenu("◆") })
        mb.addView(mi("ファイル") { macFileMenu() })
        mb.addView(mi("表示") { themeMenu() })
        mb.addView(mi("特別") { macSpecialMenu() })
        mb.addView(View(this), LinearLayout.LayoutParams(0, 1, 1f))
        mb.addView(TextClock(this).apply {
            format24Hour = "H:mm"
            format12Hour = "H:mm"
            dot(15f)
            setTextColor(selFg())
            background = selBg()
            setPadding(dp(12), dp(10), dp(12), dp(10))
            setOnClickListener { beep(); openClock() }
            setOnLongClickListener { pickClockApp(); true }
        }, LinearLayout.LayoutParams(wrap, wrap))
        root.addView(mb, LinearLayout.LayoutParams(match, wrap))
        root.addView(View(this).apply { setBackgroundColor(Color.BLACK) }, LinearLayout.LayoutParams(match, dp(2)))

        list = GridView(this).apply {
            numColumns = 3
            stretchMode = GridView.STRETCH_COLUMN_WIDTH
            selector = ColorDrawable(Color.TRANSPARENT)
            isVerticalScrollBarEnabled = false
            overScrollMode = View.OVER_SCROLL_NEVER
            verticalSpacing = dp(2)
            setPadding(dp(2), dp(4), dp(2), dp(4))
            clipToPadding = false
            adapter = this@MainActivity.adapter
            setOnItemClickListener { _, _, pos, _ -> onRowClick(rows[pos]) }
            setOnItemLongClickListener { _, v, pos, _ -> startRowDrag(v, pos); true }
            setOnDragListener { _, e -> onGridDrag(e) }
        }

        // 窓（影つき。タイトルは横縞、左に閉じるボックス＝一つ戻る、右にズームボックス＝最初に戻る）
        val shell = FrameLayout(this)
        shell.addView(View(this).apply { setBackgroundColor(Color.BLACK) },
            FrameLayout.LayoutParams(match, match).apply { setMargins(dp(4), dp(4), 0, 0) })
        val mw = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            background = flat(Color.WHITE)
        }
        shell.addView(mw, FrameLayout.LayoutParams(match, match).apply { setMargins(0, 0, dp(4), dp(4)) })
        val tr = FrameLayout(this).apply { background = macStripes() }
        winTitle = TextView(this).apply {
            text = "アプリ"
            dot(14f)
            setTextColor(Color.BLACK)
            setBackgroundColor(Color.WHITE)
            gravity = Gravity.CENTER
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
            setPadding(dp(12), dp(2), dp(12), dp(2))
        }
        tr.addView(winTitle, FrameLayout.LayoutParams(wrap, match, Gravity.CENTER))
        tr.addView(View(this).apply {
            background = flat(Color.WHITE)
            setOnClickListener { beep(); onBackPressed() }
        }, FrameLayout.LayoutParams(dp(18), dp(18), Gravity.START or Gravity.CENTER_VERTICAL).apply { marginStart = dp(8) })
        tr.addView(View(this).apply {
            background = flat(Color.WHITE)
            setOnClickListener { beep(); enter(null) }
        }, FrameLayout.LayoutParams(dp(18), dp(18), Gravity.END or Gravity.CENTER_VERTICAL).apply { marginEnd = dp(8) })
        mw.addView(tr, LinearLayout.LayoutParams(match, dp(28)))
        mw.addView(View(this).apply { setBackgroundColor(Color.BLACK) }, LinearLayout.LayoutParams(match, dp(1)))
        macInfo = TextView(this).apply {
            dot(12f)
            setTextColor(Color.BLACK)
            gravity = Gravity.CENTER
            setPadding(dp(4), dp(3), dp(4), dp(3))
        }
        mw.addView(macInfo, LinearLayout.LayoutParams(match, wrap))
        mw.addView(View(this).apply { setBackgroundColor(Color.BLACK) }, LinearLayout.LayoutParams(match, dp(1)))
        mw.addView(list, LinearLayout.LayoutParams(match, 0, 1f))
        root.addView(shell, LinearLayout.LayoutParams(match, 0, 1f).apply { setMargins(dp(8), dp(10), dp(8), dp(4)) })

        // 机の上のアイコン＝Fキーのアプリ
        root.addView(fbar, LinearLayout.LayoutParams(match, wrap).apply { setMargins(dp(8), 0, dp(8), 0) })

        // コマンド行
        val cmd = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(8), dp(4), dp(8), dp(8))
        }
        search = mkSearch(Color.BLACK, 0xFF707070.toInt(), flat(Color.WHITE), 14f, "検索 / ? で質問")
        cmd.addView(search, LinearLayout.LayoutParams(0, wrap, 1f))
        root.addView(cmd, LinearLayout.LayoutParams(match, wrap))
        quiet(root)
        setContentView(root)
    }

    private fun buildMacFkeys() {
        fbar.removeAllViews()
        val icon = 32 * maxOf(1, dp(30) / 32)
        for (line in 0..1) {
            val row = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
            for (c in 0..4) {
                val i = line * 5 + c
                val v = fkey(i)
                val cell = LinearLayout(this).apply {
                    orientation = LinearLayout.VERTICAL
                    gravity = Gravity.CENTER_HORIZONTAL
                    setPadding(dp(2), dp(4), dp(2), dp(2))
                    setOnClickListener { beep(); runF(i) }
                    setOnLongClickListener { pickForF(i); true }
                }
                val bmp = when {
                    v.isEmpty() -> macDoc(11)
                    v == DIAL -> macDoc(10)
                    v == GAMES -> macDoc(5)
                    else -> all.firstOrNull { it.pkg == v }?.let { macIcon(it) } ?: macDoc(0)
                }
                cell.addView(ImageView(this).apply {
                    scaleType = ImageView.ScaleType.FIT_XY
                    setImageDrawable(pixelDrawable(bmp))
                }, LinearLayout.LayoutParams(icon, icon))
                cell.addView(TextView(this).apply {
                    text = if (v.isEmpty()) "F${i + 1}" else fLabel(v)
                    dot(11f)
                    setTextColor(Color.BLACK)
                    setBackgroundColor(Color.WHITE)
                    gravity = Gravity.CENTER
                    maxLines = 1
                    ellipsize = TextUtils.TruncateAt.END
                    setPadding(dp(3), 0, dp(3), 0)
                }, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { topMargin = dp(2) })
                quiet(cell)
                row.addView(cell, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
            }
            fbar.addView(row, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        }
    }

    // ---------- ターミナル風（黒地に緑の文字） ----------

    private fun buildTermUi() {
        val wrap = ViewGroup.LayoutParams.WRAP_CONTENT
        val match = ViewGroup.LayoutParams.MATCH_PARENT
        val root = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setBackgroundColor(Color.BLACK)
            setPadding(dp(10), dp(8), dp(10), dp(4))
        }
        titleBar = TextView(this).apply {
            dot(14f)
            setTextColor(T_GREEN)
            setOnLongClickListener { themeMenu(); true } // 長押しで表示の切り替え
        }
        setTitleText()
        root.addView(titleBar, LinearLayout.LayoutParams(match, wrap).apply { bottomMargin = dp(6) })
        root.addView(termLabel("neofetch"), LinearLayout.LayoutParams(match, wrap))
        sysInfo = TextView(this).apply {
            dot(13f)
            setTextColor(T_GREEN)
            setPadding(0, dp(2), 0, dp(6))
        }
        root.addView(sysInfo, LinearLayout.LayoutParams(match, wrap))

        // 時刻（押すと時計アプリ）と日付（押すとカレンダー）。離して置く
        root.addView(termLabel("date"), LinearLayout.LayoutParams(match, wrap))
        val clockRow = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        clockRow.addView(TextClock(this).apply {
            format24Hour = "yyyy-MM-dd EEE"
            format12Hour = "yyyy-MM-dd EEE"
            dot(17f)
            setTextColor(T_GREEN)
            setPadding(dp(2), dp(10), dp(14), dp(10))
            setOnClickListener { beep(); showCalendar() }
        }, LinearLayout.LayoutParams(wrap, wrap))
        clockRow.addView(TextClock(this).apply {
            format24Hour = "HH:mm"
            format12Hour = "HH:mm"
            dot(17f)
            setTextColor(T_GREEN)
            setPadding(dp(14), dp(10), dp(6), dp(10))
            setOnClickListener { beep(); openClock() }
            setOnLongClickListener { pickClockApp(); true }
        }, LinearLayout.LayoutParams(wrap, wrap).apply { marginStart = dp(8) })
        clockRow.addView(TextView(this).apply {
            text = "JST"
            dot(17f)
            setTextColor(T_GREEN)
        }, LinearLayout.LayoutParams(wrap, wrap))
        root.addView(clockRow, LinearLayout.LayoutParams(match, wrap))
        root.addView(termLabel("status"), LinearLayout.LayoutParams(match, wrap))
        val ts = TermStatus(this, prefs)
        termStatus = ts
        root.addView(ts.view, LinearLayout.LayoutParams(match, wrap))
        ts.refresh()
        root.addView(termLabel("tail notify"), LinearLayout.LayoutParams(match, wrap))
        val nb = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        notifBox = nb
        root.addView(nb, LinearLayout.LayoutParams(match, wrap).apply { bottomMargin = dp(2) })
        refreshNotif()
        val np = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL; visibility = View.GONE }
        npBox = np
        root.addView(np, LinearLayout.LayoutParams(match, wrap).apply { bottomMargin = dp(2) })
        refreshNow()
        val rb = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
        recentBox = rb
        root.addView(rb, LinearLayout.LayoutParams(match, wrap).apply { bottomMargin = dp(2) })
        refreshRecent()
        val lsl = termLabel("ls -F")
        termLs = lsl
        root.addView(lsl, LinearLayout.LayoutParams(match, wrap).apply { topMargin = dp(2) })

        list = GridView(this).apply {
            numColumns = 2
            stretchMode = GridView.STRETCH_COLUMN_WIDTH
            selector = ColorDrawable(Color.TRANSPARENT)
            isVerticalScrollBarEnabled = false
            overScrollMode = View.OVER_SCROLL_NEVER
            adapter = this@MainActivity.adapter
            setOnItemClickListener { _, _, pos, _ -> onRowClick(rows[pos]) }
            setOnItemLongClickListener { _, v, pos, _ -> startRowDrag(v, pos); true }
            setOnDragListener { _, e -> onGridDrag(e) }
        }
        root.addView(list, LinearLayout.LayoutParams(match, 0, 1f))
        list.addOnLayoutChangeListener { _, _, t, _, b, _, ot, _, ob ->
            if (b - t != ob - ot) adapter.notifyDataSetChanged()
        }
        val th = TextView(this).apply {
            dot(13f)
            setTextColor(0xFF1FBF1F.toInt())
            maxLines = 3
            setPadding(0, dp(4), 0, dp(2))
        }
        termHist = th
        refreshHist()
        root.addView(th, LinearLayout.LayoutParams(match, wrap))

        // コマンド行
        val cmd = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(0, dp(2), 0, dp(2))
        }
        prompt = TextView(this).apply {
            dot(15f)
            setTextColor(T_GREEN)
        }
        cmd.addView(prompt, LinearLayout.LayoutParams(wrap, wrap))
        val fw = fpx(17f).toInt()
        search = EditText(this).apply {
            dot(17f)
            setTextColor(T_GREEN)
            background = null
            if (Build.VERSION.SDK_INT >= 29) {
                setTextCursorDrawable(GradientDrawable().apply {
                    setColor(T_GREEN)
                    setSize(fw * 3 / 4, -1)
                })
            }
            isSingleLine = true
            imeOptions = EditorInfo.IME_ACTION_GO
            setPadding(dp(6), dp(6), dp(4), dp(6))
            addTextChangedListener(object : TextWatcher {
                override fun beforeTextChanged(s: CharSequence?, a: Int, b: Int, c: Int) {}
                override fun onTextChanged(s: CharSequence?, a: Int, b: Int, c: Int) {}
                override fun afterTextChanged(s: Editable?) = buildRows()
            })
            hint = " ? で質問"
            setHintTextColor(0xFF1F9F1F.toInt())
            setOnEditorActionListener { _, _, _ ->
                onEnter()
                true
            }
        }
        cmd.addView(search, LinearLayout.LayoutParams(0, wrap, 1f))
        root.addView(cmd, LinearLayout.LayoutParams(match, wrap))

        // Fキー（98風と同じ2段×5）
        fbar = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        root.addView(fbar, LinearLayout.LayoutParams(match, wrap))
        quiet(root)
        setContentView(root)
    }

    /** 右のバーに、Fキーに割り当てたアプリを縦に並べる（空きは押すと割り当て画面） */
    private fun buildWinFkeys() {
        fbar.removeAllViews()
        val icon = dp(30)
        for (i in 0 until FKEYS) {
            val v = fkey(i)
            val cell = LinearLayout(this).apply {
                orientation = LinearLayout.VERTICAL
                gravity = Gravity.CENTER
                background = btnBg()
                setOnClickListener { beep(); closeSide(); runF(i) }
                setOnLongClickListener { pickForF(i); true }
            }
            val bmp = when {
                v.isEmpty() -> null
                v == DIAL -> winGeneric(10)
                v == GAMES -> winGeneric(5)
                else -> all.firstOrNull { it.pkg == v }?.let { winIcon(it) } ?: winGeneric(0)
            }
            cell.addView(ImageView(this).apply {
                scaleType = ImageView.ScaleType.FIT_CENTER
                if (bmp != null) setImageBitmap(bmp)
            }, LinearLayout.LayoutParams(icon, icon))
            cell.addView(TextView(this).apply {
                text = "F${i + 1}"
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 10f)
                typeface = Typeface.DEFAULT_BOLD
                setTextColor(if (v.isEmpty()) 0xFF707070.toInt() else Color.BLACK)
                gravity = Gravity.CENTER
            }, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT))
            quiet(cell)
            fbar.addView(cell, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f).apply { bottomMargin = dp(3) })
        }
    }

    /** ターミナル風のFキー: 枠なしの文字だけ。押すと緑地に黒文字へ反転 */
    /** アイコン付きの1マス（上にドット絵、下に文字）。app が無ければ文字だけ */
    private fun iconCell(app: App?, caption: String, sp: Float, sizeDp: Int, direct: Bitmap? = null): LinearLayout =
        LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER_HORIZONTAL
            background = tPress()
            isSoundEffectsEnabled = false
            setPadding(dp(2), dp(3), dp(2), dp(3))
            val bmp = direct ?: app?.let { pixelIcon(it) }
            val sz = 16 * maxOf(1, dp(sizeDp) / 16)
            addView(ImageView(context).apply {
                if (bmp != null) setImageDrawable(pixelDrawable(bmp))
                scaleType = ImageView.ScaleType.FIT_CENTER
            }, LinearLayout.LayoutParams(sz, sz))
            addView(TextView(context).apply {
                text = caption
                dot(sp)
                maxLines = 1
                gravity = Gravity.CENTER
                ellipsize = TextUtils.TruncateAt.END
                setTextColor(ColorStateList(
                    arrayOf(intArrayOf(android.R.attr.state_pressed), intArrayOf()),
                    intArrayOf(Color.BLACK, T_GREEN)))
            }, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        }

    /** GAMES のドット絵（16x16のゲームパッド） */
    private fun padIcon(): Bitmap {
        val art = arrayOf(
            "................", "................", "................", "................",
            "...####..####...", "..############..", ".###.########.#.", ".##...########..",
            ".###.########.#.", ".##############.", ".#####....#####.", ".####......####.",
            "..##........##..", "................", "................", "................")
        val b = Bitmap.createBitmap(16, 16, Bitmap.Config.ARGB_8888)
        for (y in 0 until 16) for (x in 0 until 16) if (art[y][x] == '#') b.setPixel(x, y, T_GREEN)
        return b
    }

    /** ドック: F1〜F5はドット絵アイコン付き、F6〜F10は従来の文字だけ */
    private fun buildTermFkeys() {
        fbar.removeAllViews()
        for (line in 0..1) {
            val row = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
            for (c in 0..4) {
                val i = line * 5 + c
                val v = fkey(i)
                val name = if (v.isEmpty()) "-" else fLabel(v)
                if (line == 0) {
                    val app = if (v.isEmpty() || v == DIAL) null else all.firstOrNull { it.pkg == v }
                    row.addView(iconCell(app, "F${i + 1} $name", 11f, 20, if (v == GAMES) padIcon() else null).apply {
                        setOnClickListener { beep(); runF(i) }
                        setOnLongClickListener { pickForF(i); true }
                    }, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
                } else {
                    row.addView(TextView(this).apply {
                        text = "F${i + 1} $name"
                        dot(12f)
                        maxLines = 1
                        ellipsize = TextUtils.TruncateAt.END
                        setTextColor(ColorStateList(
                            arrayOf(intArrayOf(android.R.attr.state_pressed), intArrayOf()),
                            intArrayOf(Color.BLACK, T_GREEN)))
                        background = tPress()
                        setPadding(dp(3), dp(8), dp(3), dp(8))
                        setOnClickListener { beep(); runF(i) }
                        setOnLongClickListener { pickForF(i); true }
                        isSoundEffectsEnabled = false
                    }, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
                }
            }
            fbar.addView(row, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        }
    }

    /** 最近使ったアプリ（新しい順に最大5つ） */
    private fun recordRecent(pkg: String) {
        val l = (prefs.getString("recent", "") ?: "").split(",").filter { it.isNotEmpty() && it != pkg }
        prefs.edit().putString("recent", (listOf(pkg) + l).take(5).joinToString(",")).apply()
    }

    private val recentThumbTried = HashSet<String>()

    private fun refreshRecent() {
        val box = recentBox ?: return
        box.removeAllViews()
        val pk = (prefs.getString("recent", "") ?: "").split(",").filter { it.isNotEmpty() }
        var games: List<Game>? = null
        for (k in 0 until 5) {
            val key = pk.getOrNull(k)
            var cell: LinearLayout
            if (key != null && key.startsWith("g:")) {
                val path = key.substring(2)
                val g = (games ?: gameList().also { games = it }).firstOrNull { it.path == path }
                if (g != null) {
                    val bmp = thumbMem[path] ?: run {
                        if (recentThumbTried.add(path)) thumbOf(g)
                        null
                    }
                    cell = iconCell(null, g.title, 11f, 20, bmp)
                    cell.setOnClickListener { beep(); playGame(g) }
                } else cell = iconCell(null, "", 11f, 20)
            } else {
                val a = key?.let { p -> all.firstOrNull { it.pkg == p } }
                cell = iconCell(a, a?.label ?: "", 11f, 20)
                if (a != null) cell.setOnClickListener { beep(); launch(a) }
            }
            box.addView(cell, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
        }
    }

    private fun buildFkeys() {
        if (mac) {
            buildMacFkeys()
            return
        }
        if (win) {
            if (t31) buildW31Fkeys() else buildWinFkeys()
            return
        }
        if (term) {
            buildTermFkeys()
            return
        }
        fbar.removeAllViews()
        for (line in 0..1) {
            val row = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
            for (c in 0..4) {
                val i = line * 5 + c
                val label = fLabel(fkey(i))
                // 番号は白地に黒文字（反転）、押すと全体が反転する
                val cell = LinearLayout(this).apply {
                    orientation = LinearLayout.VERTICAL
                    gravity = Gravity.CENTER_HORIZONTAL
                    minimumHeight = dp(54)
                    setPadding(dp(2), dp(4), dp(2), dp(3))
                    background = StateListDrawable().apply {
                        addState(
                            intArrayOf(android.R.attr.state_pressed),
                            GradientDrawable().apply {
                                setColor(C_WHITE)
                                setStroke(dp(1), C_WHITE)
                            }
                        )
                        addState(
                            intArrayOf(),
                            GradientDrawable().apply {
                                setColor(Color.BLACK)
                                setStroke(dp(1), C_WHITE)
                            }
                        )
                    }
                    setOnClickListener {
                        beep()
                        runF(i)
                    }
                    setOnLongClickListener { pickForF(i); true }
                }
                val num = TextView(this).apply {
                    text = "F${i + 1}"
                    dot(12f)
                    gravity = Gravity.CENTER
                    setTextColor(
                        ColorStateList(
                            arrayOf(intArrayOf(android.R.attr.state_pressed), intArrayOf()),
                            intArrayOf(C_WHITE, Color.BLACK)
                        )
                    )
                    background = StateListDrawable().apply {
                        addState(intArrayOf(android.R.attr.state_pressed), ColorDrawable(Color.BLACK))
                        addState(intArrayOf(), ColorDrawable(Color.WHITE))
                    }
                    setPadding(dp(4), 0, dp(4), 0)
                }
                val lab = TextView(this).apply {
                    text = label
                    dot(12f)
                    gravity = Gravity.CENTER
                    maxLines = 1
                    ellipsize = TextUtils.TruncateAt.END
                    setTextColor(revColors(C_WHITE))
                }
                cell.addView(num, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT))
                cell.addView(lab, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
                quiet(cell)
                row.addView(cell, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
            }
            fbar.addView(row, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        }
    }

    // ---------- データ ----------

    private fun loadFolders(): LinkedHashMap<String, MutableList<String>> {
        val m = LinkedHashMap<String, MutableList<String>>()
        try {
            val o = JSONObject(prefs.getString("folders", "{}") ?: "{}")
            for (k in o.keys()) {
                val a = o.getJSONArray(k)
                val l = mutableListOf<String>()
                for (i in 0 until a.length()) l.add(a.getString(i))
                m[k] = l
            }
        } catch (e: Exception) {
        }
        return m
    }

    private fun saveFolders(m: Map<String, List<String>>) {
        val o = JSONObject()
        for ((k, v) in m) o.put(k, JSONArray(v))
        prefs.edit().putString("folders", o.toString()).apply()
    }

    private fun hiddenSet(): MutableSet<String> =
        HashSet(prefs.getStringSet("hidden", emptySet()) ?: emptySet())

    private fun saveHidden(s: Set<String>) {
        prefs.edit().putStringSet("hidden", HashSet(s)).apply()
    }

    private fun fkey(i: Int): String = prefs.getString("f$i", "") ?: ""

    private fun setFkey(i: Int, v: String) {
        prefs.edit().putString("f$i", v).apply()
        buildFkeys()
    }

    private fun fLabel(v: String): String = when {
        v.isEmpty() -> ""
        v == DIAL -> "電話"
        v == GAMES -> "GAMES"
        else -> all.firstOrNull { it.pkg == v }?.label ?: "----"
    }

    // ---------- アプリ一覧 ----------

    private fun loadApps() {
        Thread {
            val pm = packageManager
            val q = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)
            val l = pm.queryIntentActivities(q, 0)
                .filter { it.activityInfo.packageName != packageName }
                .map {
                    App(
                        it.loadLabel(pm).toString(),
                        it.activityInfo.packageName,
                        ComponentName(it.activityInfo.packageName, it.activityInfo.name)
                    )
                }
                .distinctBy { it.pkg }
                .plus(Pins.list(this).map { App(it.label, it.key, ComponentName(it.pkg, it.pkg), it) })
                .sortedBy { it.label.lowercase() }
            runOnUiThread {
                all = l
                pixCache.evictAll()
                winCache.evictAll()
                macCache.evictAll()
                buildRows()
                buildFkeys()
                if (term) refreshRecent()
            }
        }.start()
    }

    private fun buildRows() {
        val k = search.text.toString().trim()
        val hidden = hiddenSet()
        val folders = loadFolders()
        if (cur != null && cur != HIDDEN && cur != GAMES && !cur!!.startsWith(GAMEP) && !folders.containsKey(cur!!)) cur = null
        val c = cur
        val inFolder = folders.values.flatten().toSet()
        val out = ArrayList<Row>()

        fun appRow(a: App) = Row(0, a.label, a)

        if (k.isNotEmpty()) {
            all.filter { it.pkg !in hidden && it.label.contains(k, ignoreCase = true) }
                .forEach { out.add(appRow(it)) }
            // ゲームも名前で探せる
            val gh = gameHidden()
            gameList().filter { it.path !in gh && gameTitle(it).contains(k, ignoreCase = true) }
                .forEach { out.add(gameRow(it)) }
        } else when (c) {
            null -> {
                out.add(Row(5, "[GAMES]", dir = GAMES))
                folders.keys.sorted().forEach { out.add(Row(1, "[$it]", dir = it)) }
                all.filter { it.pkg !in hidden && it.pkg !in inFolder }.forEach { out.add(appRow(it)) }
                out.add(Row(3, "[+] 新規作成"))
                val n = all.count { it.pkg in hidden }
                out.add(Row(4, "[隠] 隠し($n)", dir = HIDDEN))
            }
            HIDDEN -> {
                out.add(Row(2, "[..]"))
                all.filter { it.pkg in hidden }.forEach { out.add(appRow(it)) }
            }
            GAMES -> {
                out.add(Row(2, "[..]"))
                if (!Environment.isExternalStorageManager()) {
                    out.add(Row(9, "[!] ファイルの許可が必要"))
                } else {
                    // 初めて開いたときは自動で探す
                    if (!gameCache.exists() && !gameScanning) ui.post { rescanGames() }
                    val gh = gameHidden()
                    val vis = gameList().filter { gameShowHidden || it.path !in gh }
                    // 種類ごとのフォルダ（札の名前ごと）。中に入るとその種類のゲームだけが並ぶ
                    vis.groupBy { gameTag(it) }.toSortedMap().forEach { (t, l) ->
                        out.add(Row(5, "[$t] ${l.size}本", dir = GAMEP + t))
                    }
                    if (vis.isNotEmpty()) out.add(Row(5, "[全部] ${vis.size}本", dir = GAMEP + "*"))
                    out.add(Row(7, if (gameScanning) "[*] 探しています..." else "[*] 再スキャン"))
                    out.add(Row(8, "[*] 探す場所" + if (gameShowHidden) "（隠しも表示中）" else ""))
                }
            }
            else -> if (c.startsWith(GAMEP)) {
                out.add(Row(5, "[..]", dir = GAMES))
                val want = c.removePrefix(GAMEP)
                val gh = gameHidden()
                gameList().filter { (gameShowHidden || it.path !in gh) && (want == "*" || gameTag(it) == want) }
                    .sortedWith(compareByDescending<Game> { prefs.getLong("glast:" + it.path, 0L) }
                        .thenBy { gameTitle(it).lowercase() })
                    .forEach { out.add(gameRow(it)) }
            } else {
                out.add(Row(2, "[..]"))
                val pk = folders[c] ?: emptyList<String>()
                all.filter { it.pkg in pk && it.pkg !in hidden }.forEach { out.add(appRow(it)) }
            }
        }
        rows = out
        if (::list.isInitialized) list.numColumns = if (out.any { it.kind == 6 }) (if (t31) 3 else if (win || mac) 2 else 3) else if (t31) 4 else if (win || mac) 3 else 2
        adapter.notifyDataSetChanged()
        val name = when (cur) {
            null -> ""
            HIDDEN -> "HIDDEN"
            GAMES -> "GAMES"
            else -> if (cur!!.startsWith(GAMEP)) "GAMES\\" + cur!!.removePrefix(GAMEP).let { if (it == "*") "ALL" else it } else cur!!.uppercase()
        }
        prompt.text = "A:\\$name>"
        winTitle?.text = if (name.isEmpty()) "アプリ" else name
        if (term) {
            val sub = if (name.isEmpty()) "" else "/" + name.lowercase()
            prompt.text = "chako@home:~$sub\$"
            termLs?.text = "chako@home:~$sub\$ ls -F"
        }
        macInfo?.text = "${out.size} 個の項目"
        if (win) buildTree()
    }

    private fun enter(dir: String?) {
        cur = dir
        if (search.text.isNotEmpty()) search.setText("") else buildRows()
        list.setSelection(0)
    }

    // ---------- 操作 ----------

    private fun onRowClick(r: Row) {
        beep()
        if (term) termEcho(when (r.kind) {
            0 -> "./" + r.text
            1, 4, 5 -> "cd " + r.text.replace("[", "").replace("]", "")
            2 -> "cd .."
            else -> r.text
        })
        when (r.kind) {
            0 -> r.app?.let { launch(it) }
            1, 4, 5 -> enter(r.dir)
            2 -> enter(null)
            3 -> promptNewDir()
            6 -> r.game?.let { playGame(it) }
            7 -> rescanGames()
            8 -> gameRootsMenu()
            9 -> openFilePermission()
        }
    }

    private fun onRowLong(r: Row) {
        when (r.kind) {
            0 -> r.app?.let { showAppMenu(it) }
            1 -> showDirMenu(r.dir ?: return)
            6 -> r.game?.let { gameMenu(it) }
        }
    }

    // ---------- ドラッグでまとめる ----------

    private var dragPos = -1   // 持ち上げた行
    private var dragOver = -1  // 指の下の行（光らせる）
    private var dragFromX = -1f // ドラッグの始点（-1 はまだ不明）
    private var dragFromY = -1f
    private var dragMoved = false // 指の遊びを超えて動かしたか
    private var scrollDir = 0  // 画面の端で自動スクロール（-1:上 1:下）
    private val scroller = object : Runnable {
        override fun run() {
            if (scrollDir == 0) return
            list.smoothScrollBy(scrollDir * dp(48), 80)
            ui.postDelayed(this, 80)
        }
    }

    /** 長押し。アプリ/ディレクトリはドラッグ開始、動かさずに離せば今までのメニュー */
    private fun startRowDrag(v: View, pos: Int) {
        val r = rows[pos]
        val canDrag = (r.kind == 0 || r.kind == 1) && search.text.isEmpty() && cur != HIDDEN
        if (!canDrag) {
            onRowLong(r)
            return
        }
        dragPos = pos
        dragOver = -1
        dragFromX = -1f
        dragMoved = false
        v.startDragAndDrop(ClipData.newPlainText("row", r.text), View.DragShadowBuilder(v), null, 0)
    }

    private fun setOver(p: Int) {
        if (p != dragOver) {
            dragOver = p
            adapter.notifyDataSetChanged()
        }
    }

    private fun onGridDrag(e: DragEvent): Boolean {
        when (e.action) {
            DragEvent.ACTION_DRAG_STARTED -> return dragPos >= 0 // 自分が始めたドラッグだけ受ける
            DragEvent.ACTION_DRAG_LOCATION -> {
                // 長押し直後の指のわずかなずれは移動とみなさない
                if (dragFromX < 0) {
                    dragFromX = e.x
                    dragFromY = e.y
                }
                if (!dragMoved && Math.hypot((e.x - dragFromX).toDouble(), (e.y - dragFromY).toDouble()) <= dp(24)) return true
                dragMoved = true
                val pos = list.pointToPosition(e.x.toInt(), e.y.toInt())
                setOver(if (pos != dragPos && pos >= 0 && canDropOn(rows[dragPos], rows[pos])) pos else -1)
                val edge = dp(72)
                val dir = when {
                    e.y < edge -> -1
                    e.y > list.height - edge -> 1
                    else -> 0
                }
                if (dir != scrollDir) {
                    scrollDir = dir
                    ui.removeCallbacks(scroller)
                    if (dir != 0) ui.post(scroller)
                }
            }
            DragEvent.ACTION_DROP -> {
                val pos = list.pointToPosition(e.x.toInt(), e.y.toInt())
                val from = dragPos
                val moved = dragMoved
                endDrag()
                if (from in rows.indices) {
                    if (!moved || pos == from) onRowLong(rows[from]) // ほぼ動かさず離した → メニュー
                    else if (pos >= 0) dropOn(rows[from], rows[pos])
                }
            }
            DragEvent.ACTION_DRAG_EXITED -> setOver(-1)
            DragEvent.ACTION_DRAG_ENDED -> endDrag()
        }
        return true
    }

    private fun endDrag() {
        scrollDir = 0
        ui.removeCallbacks(scroller)
        dragPos = -1
        setOver(-1)
    }

    /** アプリ→アプリ（フォルダ作成） / アプリ→ディレクトリ（入れる） / アプリ→[..]（外へ出す） */
    private fun canDropOn(from: Row, to: Row): Boolean = from.kind == 0 && (
        (to.kind == 0 && cur == null) || to.kind == 1 || (to.kind == 2 && cur != null)
        )

    private fun dropOn(from: Row, to: Row) {
        if (!canDropOn(from, to)) return
        val fa = from.app ?: return
        when (to.kind) {
            0 -> promptFolderFor(fa, to.app ?: return)
            1 -> moveApp(fa, to.dir)
            2 -> moveApp(fa, null)
        }
    }

    /** アプリを、名前で指定したディレクトリへ（null ならルートへ） */
    private fun moveApp(app: App, dir: String?) {
        val m = loadFolders()
        m.values.forEach { it.remove(app.pkg) }
        if (dir != null) m[dir]?.add(app.pkg)
        saveFolders(m)
        buildRows()
    }

    /** 2つのアプリを重ねた → 新しいディレクトリを作って両方入れる */
    private fun promptFolderFor(a: App, b: App) {
        pcInput("ディレクトリ名（${a.label} + ${b.label}）", "新規", "", "作る") { base ->
            val m = loadFolders()
            if (base.isNotEmpty() && base != ".." && !base.startsWith("@")) {
                var name = base
                var n = 2
                while (m.containsKey(name)) name = base + n++ // 同名があれば番号を付ける
                m.values.forEach { it.remove(a.pkg); it.remove(b.pkg) }
                m[name] = mutableListOf(a.pkg, b.pkg)
                saveFolders(m)
                buildRows()
            }
        }
    }

    /** Enter: 「?」で始まる or 合うアプリがない → Claude に質問 / 合うアプリあり → 先頭を起動 */
    private fun onEnter() {
        val t = search.text.toString().trim()
        if (t.isEmpty()) return
        if (term) termEcho(t)
        if (t.startsWith("?") || t.startsWith("？")) {
            ask(t.substring(1).trim())
            return
        }
        if (t.equals("games", ignoreCase = true) || t.equals("cd games", ignoreCase = true)) {
            enter(GAMES)
            return
        }
        val a = rows.firstOrNull { it.kind == 0 }?.app
        if (a != null) launch(a) else ask(t)
    }

    /** Claude アプリ（なければブラウザ）を、質問を入れた状態で新規チャットとして開く */
    private fun ask(q: String) {
        if (q.isEmpty()) return
        // 入力欄に入らなかった場合に備えて、質問をコピーしておく
        val cm = getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
        cm.setPrimaryClip(ClipData.newPlainText("question", q))
        val base = Intent(Intent.ACTION_VIEW, Uri.parse("https://claude.ai/new?q=" + Uri.encode(q)))
        try {
            startActivity(Intent(base).setPackage("com.anthropic.claude"))
        } catch (e: Exception) {
            try {
                startActivity(base)
            } catch (e2: Exception) {
            }
        }
        hideKeyboard()
        search.setText("")
    }

    private fun appIcon(app: App): Drawable =
        app.pin?.let { Pins.icon(this, it) } ?: packageManager.getActivityIcon(app.cn)

    private fun launch(app: App) {
        recordRecent(app.pkg)
        app.pin?.let {
            Pins.start(this, it)
            return
        }
        try {
            startActivity(
                Intent(Intent.ACTION_MAIN)
                    .addCategory(Intent.CATEGORY_LAUNCHER)
                    .setComponent(app.cn)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_RESET_TASK_IF_NEEDED)
            )
        } catch (e: Exception) {
        }
    }

    /** 時計タップ: 指定アプリ → 標準のアラーム画面 → 「時計」っぽいアプリ → 選択画面 */
    private fun openClock() {
        val saved = prefs.getString("clockapp", "") ?: ""
        if (saved.isNotEmpty()) {
            val a = all.firstOrNull { it.pkg == saved }
            if (a != null) {
                launch(a)
                return
            }
        }
        try {
            startActivity(Intent(AlarmClock.ACTION_SHOW_ALARMS).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
            return
        } catch (e: Exception) {
        }
        val guess = all.firstOrNull {
            it.label.contains("時計") || it.label.contains("clock", ignoreCase = true) ||
                it.pkg.contains("clock", ignoreCase = true)
        }
        if (guess != null) launch(guess) else {
            Toast.makeText(this, "時計アプリを選んでください", Toast.LENGTH_SHORT).show()
            pickClockApp()
        }
    }

    private fun pickClockApp() {
        val names = ArrayList<String>()
        names.add("(標準に戻す)")
        all.forEach { names.add(it.label) }
        pcMenu("時計で開くアプリ", names) { which ->
            prefs.edit().putString("clockapp", if (which == 0) "" else all[which - 1].pkg).apply()
        }
    }

    // ---------- カレンダー（日本の祝日つき） ----------

    private var holidayView: TextView? = null

    /** 今日が祝日なら、曜日の横に名前を出す */
    private fun updateHoliday() {
        val t = java.time.LocalDate.now()
        val n = Holidays.name(t.year, t.monthValue, t.dayOfMonth)
        holidayView?.text = if (n != null) "($n)" else ""
    }

    private fun showCalendar() {
        val wrap = ViewGroup.LayoutParams.WRAP_CONTENT
        val match = ViewGroup.LayoutParams.MATCH_PARENT
        val today = java.time.LocalDate.now()
        var y = today.year
        var m = today.monthValue
        val body = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        val head = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        fun navBtn(t: String) = TextView(this).apply {
            text = t
            dot(20f)
            gravity = Gravity.CENTER
            setTextColor(revColors(C_WHITE))
            background = pressBg()
            isSoundEffectsEnabled = false
        }
        val prevY = navBtn("<<")
        val prev = navBtn("<")
        val next = navBtn(">")
        val nextY = navBtn(">>")
        val title = TextView(this).apply {
            dot(17f)
            gravity = Gravity.CENTER
            setTextColor(C_CYAN)
        }
        val navW = LinearLayout.LayoutParams(0, dp(44), 1f)
        head.addView(prevY, navW)
        head.addView(prev, LinearLayout.LayoutParams(0, dp(44), 1f))
        head.addView(title, LinearLayout.LayoutParams(0, dp(44), 3.2f))
        head.addView(next, LinearLayout.LayoutParams(0, dp(44), 1f))
        head.addView(nextY, LinearLayout.LayoutParams(0, dp(44), 1f))
        body.addView(head, LinearLayout.LayoutParams(match, wrap))
        val grid = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        body.addView(grid, LinearLayout.LayoutParams(match, wrap).apply { topMargin = dp(4) })
        val hl = TextView(this).apply {
            dot(14f)
            setTextColor(C_RED)
            setPadding(dp(6), dp(6), dp(6), dp(2))
        }
        body.addView(hl, LinearLayout.LayoutParams(match, wrap))
        val evView = TextView(this).apply {
            dot(14f)
            setTextColor(C_YELLOW)
            setPadding(dp(6), dp(2), dp(6), dp(2))
        }
        body.addView(evView, LinearLayout.LayoutParams(match, wrap))
        val d = pcFrame("CALENDAR", body)

        fun render() {
            title.text = "${y}/" + String.format("%02d", m)
            grid.removeAllViews()
            val wd = arrayOf("日", "月", "火", "水", "木", "金", "土")
            fun cell(t: String, color: Int, inv: Boolean) = TextView(this).apply {
                text = t
                dot(17f)
                gravity = Gravity.CENTER
                setPadding(0, dp(7), 0, dp(7))
                if (inv) {
                    setTextColor(Color.BLACK)
                    setBackgroundColor(C_WHITE)
                } else {
                    setTextColor(color)
                }
            }
            val hr = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
            for (i in 0..6) {
                hr.addView(cell(wd[i], if (i == 0) C_RED else if (i == 6) C_CYAN else C_YELLOW, false),
                    LinearLayout.LayoutParams(0, wrap, 1f))
            }
            grid.addView(hr, LinearLayout.LayoutParams(match, wrap))
            grid.addView(View(this).apply { setBackgroundColor(C_WHITE) }, LinearLayout.LayoutParams(match, dp(1)))
            val first = java.time.LocalDate.of(y, m, 1)
            val lead = first.dayOfWeek.value % 7 // 日曜=0
            val len = first.lengthOfMonth()
            val names = ArrayList<String>()
            val monthEvs = Events.load(this).filter { it.date.year == y && it.date.monthValue == m }
            var day = 1 - lead
            while (day <= len) {
                val row = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
                for (i in 0..6) {
                    if (day < 1 || day > len) {
                        row.addView(cell("", C_WHITE, false), LinearLayout.LayoutParams(0, wrap, 1f))
                    } else {
                        val h = Holidays.name(y, m, day)
                        if (h != null) names.add("$m/$day $h")
                        val color = when {
                            h != null || i == 0 -> C_RED
                            i == 6 -> C_CYAN
                            else -> C_WHITE
                        }
                        val isToday = y == today.year && m == today.monthValue && day == today.dayOfMonth
                        val c = cell(day.toString(), color, isToday)
                        val dd = day
                        if (monthEvs.any { it.date.dayOfMonth == dd }) { // 予定のある日は下線
                            c.text = android.text.SpannableString(dd.toString()).apply {
                                setSpan(android.text.style.UnderlineSpan(), 0, length, 0)
                            }
                        }
                        c.isSoundEffectsEnabled = false
                        c.setOnClickListener {
                            beep()
                            dayMenu(java.time.LocalDate.of(y, m, dd)) { render() }
                        }
                        row.addView(c, LinearLayout.LayoutParams(0, wrap, 1f))
                    }
                    day++
                }
                grid.addView(row, LinearLayout.LayoutParams(match, wrap))
            }
            hl.text = if (names.isEmpty()) "祝日なし" else names.joinToString("\n")
            evView.text = if (monthEvs.isEmpty()) "予定なし（日付をタップで追加）"
            else monthEvs.joinToString("\n") { "${it.date.monthValue}/${it.date.dayOfMonth} ${it.time} ${it.title}" }
        }
        fun move(dm: Int) {
            val t = java.time.LocalDate.of(y, m, 1).plusMonths(dm.toLong())
            if (t.year < 1980 || t.year > 2099) return
            y = t.year
            m = t.monthValue
            beep()
            render()
        }
        prev.setOnClickListener { move(-1) }
        next.setOnClickListener { move(1) }
        prevY.setOnClickListener { move(-12) }
        nextY.setOnClickListener { move(12) }
        title.setOnClickListener { // タイトルをタップ → 今月に戻る
            y = today.year
            m = today.monthValue
            beep()
            render()
        }
        render()
        d.window?.decorView?.let { quiet(it) }
        d.show()
    }

    /** 日付をタップ → その日の予定一覧と追加 */
    private fun dayMenu(date: java.time.LocalDate, onChanged: () -> Unit) {
        val list = Events.load(this).filter { it.date == date }
        val h = Holidays.name(date.year, date.monthValue, date.dayOfMonth)
        val items = list.map { "${it.time} ${it.title}" } + "＋ 予定を追加"
        pcMenu("${date.monthValue}/${date.dayOfMonth}" + (if (h != null) " $h" else ""), items) { pos ->
            if (pos < list.size) {
                val e = list[pos]
                pcMenu("${e.time} ${e.title}", listOf("削除する", "戻る")) {
                    if (it == 0) {
                        Events.remove(this, e)
                        onChanged()
                    }
                }
            } else {
                addEvent(date, onChanged)
            }
        }
    }

    private fun parseTime(s: String): java.time.LocalTime? {
        val m = Regex("^(\\d{1,2})[:：]?(\\d{2})?$").find(s.trim()) ?: return null
        val hh = m.groupValues[1].toInt()
        val mm = m.groupValues[2].ifEmpty { "0" }.toInt()
        return if (hh in 0..23 && mm in 0..59) java.time.LocalTime.of(hh, mm) else null
    }

    private fun addEvent(date: java.time.LocalDate, onChanged: () -> Unit) {
        if (Build.VERSION.SDK_INT >= 33 &&
            checkSelfPermission(android.Manifest.permission.POST_NOTIFICATIONS) != android.content.pm.PackageManager.PERMISSION_GRANTED
        ) {
            requestPermissions(arrayOf(android.Manifest.permission.POST_NOTIFICATIONS), 7)
        }
        pcInput("予定 ${date.monthValue}/${date.dayOfMonth}", "", "予定の内容", "次へ") { t ->
            if (t.isEmpty()) return@pcInput
            pcInput("時刻（24時間 例 09:30）", "09:00", "HH:MM", "追加") { s ->
                val tm = parseTime(s)
                if (tm == null) {
                    android.widget.Toast.makeText(this, "時刻が読めません", android.widget.Toast.LENGTH_SHORT).show()
                    return@pcInput
                }
                val ev = Events.Ev(date, tm, t.replace(Regex("[\\t\\n]"), " "))
                Events.add(this, ev)
                onChanged()
                android.widget.Toast.makeText(
                    this,
                    if (ev.at > System.currentTimeMillis()) "${tm} に通知します" else "過去の時刻なので通知されません",
                    android.widget.Toast.LENGTH_SHORT,
                ).show()
            }
        }
    }

    private fun runF(i: Int) {
        val v = fkey(i)
        try {
            when {
                v.isEmpty() -> pickForF(i) // 空のFキーをタップ → 割り当て画面
                v == DIAL -> startActivity(Intent(Intent.ACTION_DIAL))
                v == GAMES -> enter(GAMES)
                else -> all.firstOrNull { it.pkg == v }?.let { launch(it) }
            }
        } catch (e: Exception) {
        }
    }

    /** Fキーに割り当てるものを選ぶ（解除・電話・全アプリ） */
    private fun pickForF(i: Int) {
        val names = ArrayList<String>()
        names.add("(解除)")
        names.add("電話")
        names.add("GAMES")
        all.forEach { names.add(it.label) }
        pcMenu("F${i + 1} に割り当て", names) { which ->
            when (which) {
                0 -> setFkey(i, "")
                1 -> setFkey(i, DIAL)
                2 -> setFkey(i, GAMES)
                else -> setFkey(i, all[which - 3].pkg)
            }
        }
    }

    private fun showAppMenu(app: App) {
        val isHidden = hiddenSet().contains(app.pkg)
        val items = arrayOf(
            "ディレクトリに移動",
            if (isHidden) "隠すのをやめる" else "隠す",
            "Fキーに割り当て",
            "アプリ情報",
            "アンインストール"
        )
        if (app.pin != null) {
            // ショートカットは「アプリ情報」の代わりに削除だけ
            items[3] = "ホームから削除"
        }
        pcMenu(app.label, if (app.pin != null) items.take(4) else items.toList()) { which ->
            when (which) {
                0 -> moveTo(app)
                1 -> {
                    val h = hiddenSet()
                    if (isHidden) h.remove(app.pkg) else h.add(app.pkg)
                    saveHidden(h)
                    buildRows()
                }
                2 -> pickFkeyFor(app)
                3 -> if (app.pin != null) {
                    Pins.remove(this, app.pin)
                    loadApps()
                } else startActivity(
                    Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:${app.pkg}"))
                )
                4 -> startActivity(Intent(Intent.ACTION_DELETE, Uri.parse("package:${app.pkg}")))
            }
        }
    }

    private fun pickFkeyFor(app: App) {
        val names = Array(FKEYS) { i ->
            val l = fLabel(fkey(i))
            if (l.isEmpty()) "F${i + 1}" else "F${i + 1}  ($l)"
        }
        pcMenu("${app.label} を割り当てるFキー", names.toList()) { i -> setFkey(i, app.pkg) }
    }

    private fun moveTo(app: App) {
        val names = ArrayList<String>()
        names.add("(ルートに戻す)")
        names.addAll(loadFolders().keys.sorted())
        pcMenu("移動先", names) { i ->
            val m = loadFolders()
            m.values.forEach { it.remove(app.pkg) }
            if (i > 0) m[names[i]]?.add(app.pkg)
            saveFolders(m)
            buildRows()
        }
    }

    private fun promptNewDir() {
        pcInput("ディレクトリを作る", "", "ディレクトリ名", "作る") { name ->
            val m = loadFolders()
            if (name.isNotEmpty() && name != ".." && !name.startsWith("@") && !m.containsKey(name)) {
                m[name] = mutableListOf()
                saveFolders(m)
                buildRows()
            }
        }
    }

    private fun showDirMenu(name: String) {
        pcMenu(name, listOf("ディレクトリを削除（中のアプリはルートへ）")) {
            val m = loadFolders()
            m.remove(name)
            saveFolders(m)
            buildRows()
        }
    }

    // ---------- GAMES（ゲームを探して、合う再生アプリで起動する） ----------

    private val gameCache by lazy { File(filesDir, "games.tsv") }
    private var games: List<Game>? = null
    private var gameScanning = false
    private var gameShowHidden = false

    private fun gameList(): List<Game> = scannedGames() + ArmbatGames.list(this)

    private fun scannedGames(): List<Game> {
        games?.let { return it }
        val l = try {
            if (!gameCache.exists()) emptyList() else gameCache.readLines().mapNotNull {
                val p = it.split('\t')
                val k = if (p.size < 3) null else try { Kind.valueOf(p[0]) } catch (e: Exception) { null }
                k?.let { kk -> Game(p[2], p[1], kk) }
            }
        } catch (e: Exception) {
            emptyList()
        }
        games = l
        return l
    }

    private fun gameHidden(): MutableSet<String> = prefs.getStringSet("ghidden", emptySet())!!.toMutableSet()
    private fun gameTitle(g: Game) = prefs.getString("gname:" + g.path, null) ?: g.title
    private fun gamePlayer(g: Game): Player =
        prefs.getString("gplayer:" + g.path, null)?.let { n -> Player.values().firstOrNull { it.name == n } }
            ?: g.kind.player

    private fun gameTag(g: Game): String {
        // 起動するアプリを変えたゲームは、変えた先の札を出す（例: ウディタ → Winlator なら [WIN]）
        val p = gamePlayer(g)
        return if (p == g.kind.player) g.kind.tag else when (p) {
            Player.TYRANOR -> "TYR"
            Player.RGSS -> "RPG"
            Player.WOLF -> "WLF"
            Player.NP2 -> "98"
            Player.MSX -> "MSX"
            Player.PSP -> "PSP"
            Player.PS2 -> "PS2"
            Player.WINLATOR -> "WIN"
            Player.ARMBAT -> "32B"
            Player.WOLFRIUM -> "WFR"
        }
    }

    private fun gameRow(g: Game): Row {
        val t = gameTag(g)
        val tag = ("[" + t + "]").padEnd(6)
        return Row(6, tag + gameTitle(g), game = g)
    }

    private fun gameRoots(): List<String> {
        val s = prefs.getString("groots", null)
            ?: return listOf(File(Environment.getExternalStorageDirectory(), "Download").path)
        return s.split('\n').filter { it.isNotBlank() }
    }

    private fun setGameRoots(l: List<String>) =
        prefs.edit().putString("groots", l.distinct().joinToString("\n")).apply()

    private fun rescanGames() {
        if (gameScanning) return
        gameScanning = true
        buildRows()
        val r = gameRoots()
        Thread {
            val found = try { Scanner.scan(r) } catch (e: Throwable) { emptyList() }
            try {
                gameCache.writeText(found.joinToString("\n") { "${it.kind.name}\t${it.title}\t${it.path}" })
            } catch (e: Exception) {
            }
            ui.post {
                gameScanning = false
                games = found
                buildRows()
                android.widget.Toast.makeText(this, "${found.size} 本見つかりました", android.widget.Toast.LENGTH_SHORT).show()
            }
        }.start()
    }

    private fun playGame(g: Game) {
        // Armbat のゲームは、セーブ枠があれば、どの枠から始めるかを選べる
        if (gamePlayer(g) == Player.ARMBAT) {
            val pkg = Slots.pkg(this, g.path)
            if (pkg != null && (Slots.hasCurrent(pkg) || Slots.list(pkg).isNotEmpty())) {
                slotMenu(g, pkg)
                return
            }
        }
        startGame(g)
    }

    private fun toast(m: String) = android.widget.Toast.makeText(this, m, android.widget.Toast.LENGTH_LONG).show()

    private fun slotMenu(g: Game, pkg: String) {
        val slots = Slots.list(pkg)
        val items = listOf("今の状態で起動") +
            slots.map { Slots.label(pkg, it.first, it.second) + " から起動" } +
            listOf("枠の操作（保存・名前・消す）…")
        pcMenu(gameTitle(g) + "（起動中なら一度閉じてから）", items) { w ->
            when {
                w == 0 -> startGame(g)
                w <= slots.size -> {
                    val err = Slots.load(pkg, slots[w - 1].first)
                    if (err != null) toast(err) else startGame(g)
                }
                else -> slotEdit(g, pkg)
            }
        }
    }

    private fun slotEdit(g: Game, pkg: String) {
        val slots = Slots.list(pkg).filter { it.first > 0 }
        val items = listOf("今の状態を新しい枠に保存") +
            slots.map { Slots.label(pkg, it.first, it.second) + " …" }
        pcMenu(gameTitle(g) + "：枠の操作", items) { w ->
            if (w == 0) {
                val n = Slots.nextNumber(pkg)
                pcInput("枠$n の名前（空でもOK）", "", "例: ART中、天井前", "保存") { t ->
                    val err = Slots.save(pkg, n)
                    if (err == null) Slots.setName(pkg, n, t)
                    toast(err ?: "枠$n に保存しました")
                }
            } else {
                val n = slots[w - 1].first
                pcMenu(Slots.label(pkg, n, slots[w - 1].second), listOf("今の状態で上書き保存", "名前を変える", "この枠を消す")) { k ->
                    when (k) {
                        0 -> toast(Slots.save(pkg, n) ?: "枠$n に上書きしました")
                        1 -> pcInput("枠$n の名前", Slots.name(pkg, n), "例: ART中、天井前", "決定") { t ->
                            Slots.setName(pkg, n, t)
                            toast("名前を変えました")
                        }
                        else -> {
                            Slots.delete(pkg, n)
                            toast("枠$n を消しました")
                        }
                    }
                }
            }
        }
    }

    private fun startGame(g: Game) {
        val err = Launch.start(this, g, gamePlayer(g), winlatorOpts(g))
        if (err != null) {
            android.widget.Toast.makeText(this, err, android.widget.Toast.LENGTH_LONG).show()
        } else {
            prefs.edit().putLong("glast:" + g.path, System.currentTimeMillis()).apply()
            recordRecent("g:" + g.path)
            // Armbat のゲームは、ランチャーに戻った時に自動枠（枠0）へ今の状態を保存する
            if (gamePlayer(g) == Player.ARMBAT) {
                Slots.pkg(this, g.path)?.let { prefs.edit().putString("armbat_pending", it).apply() }
            }
        }
    }

    private fun gameMenu(g: Game) {
        val gh = gameHidden()
        val isHidden = g.path in gh
        val items = listOf(
            "起動するアプリ: " + gamePlayer(g).label,
            "名前を変える",
            if (isHidden) "一覧に戻す" else "一覧から隠す",
            "場所: " + g.path.removePrefix("/storage/emulated/0/"),
            "サムネ画像を選ぶ",
        ) + (if (gamePlayer(g) == Player.WINLATOR) listOf("Winlator の設定（このゲームだけ）") else emptyList())
        pcMenu(gameTitle(g), items) { w ->
            when (w) {
                5 -> winlatorMenu(g)
                4 -> {
                    val c = Thumbs.candidates(g.path)
                    val base = File(g.path).let { if (it.isDirectory) it else it.parentFile!! }.path
                    pcMenu("サムネ画像（自動: " + (Thumbs.auto(g.path)?.name ?: "なし") + "）",
                        listOf("自動に戻す") + c.map { it.path.removePrefix(base).trimStart('/') }) { i ->
                        val e = prefs.edit()
                        if (i == 0) e.remove("gthumb:" + g.path) else e.putString("gthumb:" + g.path, c[i - 1].path)
                        e.apply()
                        thumbMem.remove(g.path)
                        buildRows()
                    }
                }
                0 -> {
                    // 32bitアプリ（APK）は Armbat 専用。ほかのゲームの候補には出さない
                    val ps = Player.values().filter { (it == Player.ARMBAT) == (g.kind == Kind.ARMBAT) }
                    pcMenu("起動するアプリ", ps.map {
                        it.label + (if (it == g.kind.player) "（標準）" else "") +
                            (if (Launch.installed(this, it)) "" else "（未インストール）")
                    }) { i ->
                        val e = prefs.edit()
                        if (ps[i] == g.kind.player) e.remove("gplayer:" + g.path) else e.putString("gplayer:" + g.path, ps[i].name)
                        e.apply()
                        buildRows()
                    }
                }
                1 -> pcInput("名前を変える", gameTitle(g), g.title, "決定") { t ->
                    val e = prefs.edit()
                    if (t.isBlank() || t.trim() == g.title) e.remove("gname:" + g.path) else e.putString("gname:" + g.path, t.trim())
                    e.apply()
                    buildRows()
                }
                2 -> {
                    if (isHidden) gh.remove(g.path) else gh.add(g.path)
                    prefs.edit().putStringSet("ghidden", gh).apply()
                    buildRows()
                }
            }
        }
    }

    // ---------- 実物コントローラーの割り当て（ゲームごと。winlator-cn に起動時に渡す） ----------

    // 表示名と Android の keyCode（スティックは winlator の軸番号 -1〜-8）
    private val padButtons = listOf(
        "A" to 96, "B" to 97, "X" to 99, "Y" to 100,
        "L1" to 102, "R1" to 103, "L2" to 104, "R2" to 105,
        "START" to 108, "SELECT" to 109, "L3（左押込）" to 106, "R3（右押込）" to 107,
        "十字 上" to 19, "十字 下" to 20, "十字 左" to 21, "十字 右" to 22,
        "左スティック 上" to -4, "左スティック 下" to -3, "左スティック 左" to -1, "左スティック 右" to -2,
        "右スティック 上" to -8, "右スティック 下" to -7, "右スティック 左" to -5, "右スティック 右" to -6,
    )

    private val padChoices: List<Pair<String, String>> = listOf(
        "そのまま（ゲームパッド）" to "",
        "Enter" to "KEY_ENTER", "Esc" to "KEY_ESC", "Space" to "KEY_SPACE",
        "Shift" to "KEY_SHIFT_L", "Ctrl" to "KEY_CTRL_L", "Alt" to "KEY_ALT_L", "Tab" to "KEY_TAB",
        "BackSpace" to "KEY_BKSP", "Delete" to "KEY_DEL",
        "矢印 上" to "KEY_UP", "矢印 下" to "KEY_DOWN", "矢印 左" to "KEY_LEFT", "矢印 右" to "KEY_RIGHT",
        "PageUp" to "KEY_PG_UP", "PageDown" to "KEY_PG_DOWN", "Home" to "KEY_HOME", "End" to "KEY_END",
        "左クリック" to "MOUSE_LEFT_BUTTON", "右クリック" to "MOUSE_RIGHT_BUTTON", "中クリック" to "MOUSE_MIDDLE_BUTTON",
        "ホイール 上" to "MOUSE_SCROLL_UP", "ホイール 下" to "MOUSE_SCROLL_DOWN",
        "マウス移動 上" to "MOUSE_MOVE_UP", "マウス移動 下" to "MOUSE_MOVE_DOWN",
        "マウス移動 左" to "MOUSE_MOVE_LEFT", "マウス移動 右" to "MOUSE_MOVE_RIGHT",
    ) + ('A'..'Z').map { it.toString() to "KEY_$it" } +
        ('0'..'9').map { it.toString() to "KEY_$it" } +
        (1..12).map { "F$it" to "KEY_F$it" }

    private fun padMap(json: String?): MutableMap<Int, String> {
        val m = linkedMapOf<Int, String>()
        if (json.isNullOrBlank()) return m
        try {
            val o = org.json.JSONObject(json)
            o.keys().forEach { k -> m[k.toInt()] = o.getString(k) }
        } catch (e: Exception) {
        }
        return m
    }

    private fun savePad(g: Game, m: Map<Int, String>) {
        val o = org.json.JSONObject()
        m.forEach { (k, v) -> o.put(k.toString(), v) }
        setWl(g, "pad", if (m.isEmpty()) "" else o.toString())
    }

    private fun padSummary(json: String?): String {
        val n = padMap(json).size
        return if (n == 0) "標準" else "${n}個 割り当て"
    }

    private fun padPreset(kind: Int): Map<Int, String> {
        val arrows = mapOf(19 to "KEY_UP", 20 to "KEY_DOWN", 21 to "KEY_LEFT", 22 to "KEY_RIGHT")
        val mouse = mapOf(-4 to "MOUSE_MOVE_UP", -3 to "MOUSE_MOVE_DOWN", -1 to "MOUSE_MOVE_LEFT", -2 to "MOUSE_MOVE_RIGHT")
        return when (kind) {
            // ノベル: 決定・戻る・スキップ・マウス
            0 -> arrows + mouse + mapOf(96 to "KEY_ENTER", 97 to "MOUSE_RIGHT_BUTTON", 99 to "MOUSE_LEFT_BUTTON",
                100 to "KEY_SPACE", 103 to "KEY_CTRL_L", 102 to "MOUSE_SCROLL_UP", 108 to "KEY_ESC")
            // RPG（ツクール系など）: Z 決定 / X 取消 / Shift ダッシュ
            1 -> arrows + mapOf(-4 to "KEY_UP", -3 to "KEY_DOWN", -1 to "KEY_LEFT", -2 to "KEY_RIGHT",
                96 to "KEY_Z", 97 to "KEY_X", 99 to "KEY_SHIFT_L", 100 to "KEY_ESC",
                102 to "KEY_PG_UP", 103 to "KEY_PG_DOWN", 108 to "KEY_ESC")
            // マウス中心
            else -> arrows + mouse + mapOf(96 to "MOUSE_LEFT_BUTTON", 97 to "MOUSE_RIGHT_BUTTON",
                102 to "MOUSE_SCROLL_UP", 103 to "MOUSE_SCROLL_DOWN", 108 to "KEY_ESC", 109 to "KEY_ENTER")
        }
    }

    // 全ボタンと割り当て先を1画面に並べる
    private fun padMenu(g: Game) {
        val m = padMap(winlatorOpts(g)["pad"])
        val match = ViewGroup.LayoutParams.MATCH_PARENT
        val wrap = ViewGroup.LayoutParams.WRAP_CONTENT
        val col = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        val d = pcFrame("コントローラー（${gameTitle(g)}）", col, win || mac)
        fun cell(text: String, f: () -> Unit) = TextView(this).apply {
            uiFont(if (win) 13f else 15f)
            this.text = text
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
            setPadding(dp(4), dp(7), dp(4), dp(7))
            setTextColor(if (win || mac) selFg() else revColors(C_WHITE))
            background = if (win || mac) selBg() else pressBg()
            isSoundEffectsEnabled = false
            setOnClickListener {
                beep()
                d.dismiss()
                f()
            }
        }
        fun row(a: View, b: View) = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            addView(a, LinearLayout.LayoutParams(0, wrap, 1f))
            addView(b, LinearLayout.LayoutParams(0, wrap, 1f))
        }
        val grid = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        // スティックは短い名前にして2列に収める
        fun short(n: String) = n.replace("スティック ", "s").replace("（左押込）", "").replace("（右押込）", "")
        padButtons.chunked(2).forEach { pair ->
            val cells = pair.map { (n, k) ->
                val to = m[k]?.let { v -> padChoices.firstOrNull { it.second == v }?.first ?: v } ?: "-"
                cell(short(n) + " : " + to) { padAssign(g, k) }
            }
            grid.addView(row(cells[0], cells.getOrElse(1) { View(this) }), LinearLayout.LayoutParams(match, wrap))
        }
        // 縦に入りきらない時だけスクロールする
        val cap = (resources.displayMetrics.heightPixels * 0.48f).toInt()
        val sc = object : ScrollView(this) {
            override fun onMeasure(w: Int, h: Int) =
                super.onMeasure(w, View.MeasureSpec.makeMeasureSpec(cap, View.MeasureSpec.AT_MOST))
        }
        sc.addView(grid)
        col.addView(sc, LinearLayout.LayoutParams(match, wrap))
        col.addView(row(
            cell("[呼び出す]") { padLoad(g) },
            cell("[名前を付けて保存]") { padSave(g) }), LinearLayout.LayoutParams(match, wrap).apply { topMargin = dp(8) })
        col.addView(row(
            cell("[キー→ボタン]") {
                pcMenu("割り当てるキーを選ぶ", padChoices.map { it.first }) { i -> padTest(g, padChoices[i]) }
            },
            cell("[ボタン確認]") { padTest(g) }), LinearLayout.LayoutParams(match, wrap))
        col.addView(row(
            cell("[その他]") { padOther(g) },
            cell("[戻る]") { winlatorMenu(g) }), LinearLayout.LayoutParams(match, wrap))
        d.window?.decorView?.let { quiet(it) }
        d.show()
    }

    // 名前を付けた設定は、どのゲームからも呼び出せる
    private fun padSets() = prefs.all.keys.filter { it.startsWith("padset:") }.map { it.removePrefix("padset:") }.sorted()

    private fun padSave(g: Game) {
        val json = winlatorOpts(g)["pad"]
        if (json == null) {
            android.widget.Toast.makeText(this, "先にボタンを割り当ててください", android.widget.Toast.LENGTH_SHORT).show()
            padMenu(g)
            return
        }
        pcInput("設定の名前（同じ名前は上書き）", "", "例: ZXCV", "保存") { t ->
            if (t.isNotBlank()) {
                prefs.edit().putString("padset:$t", json).apply()
                android.widget.Toast.makeText(this, "「$t」を保存しました", android.widget.Toast.LENGTH_SHORT).show()
            }
            padMenu(g)
        }
    }

    private fun padLoad(g: Game) {
        val names = padSets()
        if (names.isEmpty()) {
            android.widget.Toast.makeText(this, "保存した設定がまだありません", android.widget.Toast.LENGTH_SHORT).show()
            padMenu(g)
            return
        }
        pcMenu("呼び出す設定（今の割り当ては置き換え）", listOf("← 戻る") + names + "（保存した設定を消す）") { i ->
            when {
                i == 0 -> padMenu(g)
                i <= names.size -> {
                    setWl(g, "pad", prefs.getString("padset:" + names[i - 1], "") ?: "")
                    padMenu(g)
                }
                else -> pcMenu("どれを消す？", listOf("← やめる") + names) { k ->
                    if (k > 0) prefs.edit().remove("padset:" + names[k - 1]).apply()
                    padMenu(g)
                }
            }
        }
    }

    private fun padOther(g: Game) {
        pcMenu("その他", listOf("← 戻る", "型から選ぶ", "他のゲームから写す", "全部 消す（標準）")) { w ->
            when (w) {
                0 -> padMenu(g)
                1 -> pcMenu("型から選ぶ（今の割り当ては置き換え）", listOf("ノベル用", "RPG用（Z/X/Shift）", "マウス中心")) { i ->
                    savePad(g, padPreset(i))
                    padMenu(g)
                }
                2 -> {
                    val others = prefs.all.keys.filter { it.startsWith("gwl:pad:") && it != "gwl:pad:" + g.path }.sorted()
                    if (others.isEmpty()) {
                        android.widget.Toast.makeText(this, "割り当て済みのゲームがありません", android.widget.Toast.LENGTH_SHORT).show()
                        padMenu(g)
                    } else {
                        pcMenu("どのゲームから写す？", others.map { File(it.removePrefix("gwl:pad:")).name }) { i ->
                            setWl(g, "pad", prefs.getString(others[i], "") ?: "")
                            padMenu(g)
                        }
                    }
                }
                else -> {
                    savePad(g, emptyMap())
                    padMenu(g)
                }
            }
        }
    }

    private fun padAssign(g: Game, code: Int) {
        val m = padMap(winlatorOpts(g)["pad"])
        val name = padButtons.first { it.second == code }.first
        pcMenu("$name に割り当て", padChoices.map { it.first }) { i ->
            if (padChoices[i].second.isEmpty()) m.remove(code) else m[code] = padChoices[i].second
            savePad(g, m)
            padMenu(g)
        }
    }

    // 押したボタンの名前を出す。そのまま割り当てにも進める
    private fun padTest(g: Game, pick: Pair<String, String>? = null) {
        var last: Int? = null
        val m = padMap(winlatorOpts(g)["pad"])
        val col = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        fun line(text: String, size: Float) = TextView(this).apply {
            uiFont(size)
            gravity = Gravity.CENTER
            setPadding(dp(8), dp(12), dp(8), dp(12))
            setTextColor(if (win || mac) Color.BLACK else C_WHITE)
            this.text = text
        }
        val shown = line(if (pick == null) "コントローラーのボタンを押してください" else "「${pick.first}」にするボタンを\n押してください", 19f).apply { minLines = 3 }
        col.addView(shown)
        val d = pcFrame(if (pick == null) "ボタンの確認" else "ボタンに割り当て", col, win || mac)
        val assign = line("[このボタンに割り当てる]", 17f).apply { visibility = View.INVISIBLE }
        assign.setOnClickListener {
            val c = last ?: return@setOnClickListener
            beep()
            d.dismiss()
            padAssign(g, c)
        }
        col.addView(assign)
        col.addView(line("[戻る]（画面をタップ）", 17f).apply {
            setOnClickListener {
                beep()
                d.dismiss()
                padMenu(g)
            }
        })
        fun hit(code: Int) {
            val name = padButtons.firstOrNull { it.second == code }?.first ?: return
            if (pick != null) {
                if (!d.isShowing) return
                if (pick.second.isEmpty()) m.remove(code) else m[code] = pick.second
                savePad(g, m)
                beep()
                d.dismiss()
                android.widget.Toast.makeText(this, "$name → ${pick.first}", android.widget.Toast.LENGTH_SHORT).show()
                padMenu(g)
                return
            }
            last = code
            val now = m[code]?.let { v -> padChoices.firstOrNull { it.second == v }?.first ?: v } ?: "そのまま"
            shown.text = "押した: $name\n今の割り当て: $now"
            assign.visibility = View.VISIBLE
        }
        col.isFocusable = true
        col.isFocusableInTouchMode = true
        col.setOnKeyListener { _, keyCode, e ->
            val fromPad = e.isFromSource(InputDevice.SOURCE_GAMEPAD) || e.isFromSource(InputDevice.SOURCE_JOYSTICK) ||
                KeyEvent.isGamepadButton(keyCode)
            if (!fromPad) return@setOnKeyListener false
            if (e.action == KeyEvent.ACTION_DOWN && e.repeatCount == 0) {
                if (padButtons.any { it.second == keyCode }) hit(keyCode)
                else shown.text = "一覧に無いボタンです\n" + KeyEvent.keyCodeToString(keyCode)
            }
            true
        }
        var held = emptySet<Int>()
        col.setOnGenericMotionListener { _, e ->
            if (!e.isFromSource(InputDevice.SOURCE_JOYSTICK)) return@setOnGenericMotionListener false
            val now = mutableSetOf<Int>()
            fun axis(a: Int, neg: Int, pos: Int) {
                val v = e.getAxisValue(a)
                if (v <= -0.5f) now.add(neg) else if (v >= 0.5f) now.add(pos)
            }
            axis(MotionEvent.AXIS_X, -1, -2)
            axis(MotionEvent.AXIS_Y, -4, -3)
            axis(MotionEvent.AXIS_Z, -5, -6)
            axis(MotionEvent.AXIS_RZ, -8, -7)
            axis(MotionEvent.AXIS_HAT_X, 21, 22)
            axis(MotionEvent.AXIS_HAT_Y, 19, 20)
            if (maxOf(e.getAxisValue(MotionEvent.AXIS_LTRIGGER), e.getAxisValue(MotionEvent.AXIS_BRAKE)) > 0.5f) now.add(104)
            if (maxOf(e.getAxisValue(MotionEvent.AXIS_RTRIGGER), e.getAxisValue(MotionEvent.AXIS_GAS)) > 0.5f) now.add(105)
            (now - held).forEach { hit(it) }
            held = now
            true
        }
        d.window?.decorView?.let { quiet(it) }
        d.show()
        col.requestFocus()
    }

    // ---------- Winlator のゲームごとの設定（空 = Winlator の標準のまま） ----------

    private val wlKeys = listOf("exe", "container_name", "screen_size", "dxwrapper", "graphics_driver", "cncddraw", "fit", "args", "box64", "pad")

    private fun winlatorOpts(g: Game): Map<String, String> =
        wlKeys.associateWith { prefs.getString("gwl:$it:" + g.path, "") ?: "" }.filterValues { it.isNotBlank() }

    private fun setWl(g: Game, key: String, v: String) {
        val e = prefs.edit()
        if (v.isBlank()) e.remove("gwl:$key:" + g.path) else e.putString("gwl:$key:" + g.path, v.trim())
        e.apply()
    }

    private fun winlatorMenu(g: Game) {
        val o = winlatorOpts(g)
        fun show(k: String) = o[k] ?: "標準"
        val items = listOf(
            "exe: " + (o["exe"] ?: "自動（" + (Scanner.pickExe(File(g.path))?.name ?: "なし") + "）"),
            "コンテナ: " + show("container_name"),
            "解像度: " + show("screen_size"),
            "グラフィック: " + show("dxwrapper"),
            "ドライバー: " + show("graphics_driver"),
            // 一覧は1行で切れるので、ON/OFF を先に出す
            "cnc-ddraw: " + (if (o["cncddraw"] == "1") "ON" else "OFF") + "（真っ暗対策）",
            "画面に合わせる: " + (when (o["fit"]) { "0" -> "OFF"; "2" -> "拡大"; else -> "ON" }) + "（見切れ対策）",
            "起動オプション: " + (o["args"] ?: "なし"),
            "Box64 の版: " + show("box64") + "（軽さが変わる）",
            "全部 標準に戻す",
            "コントローラー: " + padSummary(o["pad"]),
        )
        pcMenu("Winlator（${gameTitle(g)}）", items) { w ->
            when (w) {
                0 -> {
                    val exes = (File(g.path).listFiles() ?: emptyArray())
                        .filter { it.isFile && it.name.lowercase().endsWith(".exe") }
                        .sortedByDescending { it.length() }
                    val c = listOf("自動で選ぶ") + exes.map { it.name + "  (" + it.length() / 1024 + " KB)" }
                    pcMenu("起動する exe", c) { i -> setWl(g, "exe", if (i == 0) "" else exes[i - 1].name); winlatorMenu(g) }
                }
                1 -> pcInput("コンテナの名前（空で標準）", o["container_name"] ?: "", "Winlator のコンテナ名", "決定") {
                    setWl(g, "container_name", it); winlatorMenu(g)
                }
                2 -> {
                    val c = listOf("標準", "640x480", "800x600", "1024x768", "1280x720", "1280x960", "1600x900", "1920x1080")
                    pcMenu("解像度", c) { i -> setWl(g, "screen_size", if (i == 0) "" else c[i]); winlatorMenu(g) }
                }
                3 -> {
                    val c = listOf("標準", "dxvk", "wined3d", "wined3d_gl", "wined3d_gdi")
                    pcMenu("グラフィック（3Dは dxvk、古い2Dは wined3d、真っ暗なら wined3d_gdi）", c) { i ->
                        setWl(g, "dxwrapper", if (i == 0) "" else c[i]); winlatorMenu(g)
                    }
                }
                4 -> {
                    val c = listOf("標準", "turnip", "turnip,zink", "virgl")
                    pcMenu("ドライバー", c) { i -> setWl(g, "graphics_driver", if (i == 0) "" else c[i]); winlatorMenu(g) }
                }
                5 -> {
                    setWl(g, "cncddraw", if (o["cncddraw"] == "1") "" else "1")
                    // OFF にしたら、置いた ddraw.dll をすぐ片付ける
                    if (o["cncddraw"] == "1") CncDdraw.apply(this, File(g.path).let { if (it.isDirectory) it else it.parentFile!! }, false)
                    winlatorMenu(g)
                }
                6 -> {
                    setWl(g, "fit", when (o["fit"]) { null, "" -> "2"; "2" -> "0"; else -> "" })
                    winlatorMenu(g)
                }
                7 -> {
                    val c = listOf("なし", "--in-process-gpu", "--in-process-gpu --disable-gpu-compositing",
                        "--in-process-gpu --use-angle=swiftshader", "--in-process-gpu --use-angle=gl",
                        "--in-process-gpu --use-angle=d3d9", "--in-process-gpu --use-angle=d3d9 --force-device-scale-factor=1", "--in-process-gpu --disable-gpu-rasterization --disable-zero-copy",
                        "--in-process-gpu --disable-gpu-compositing --disable-d3d11", "自分で入力")
                    pcMenu("起動オプション（NW.js＝姫恋などの黒画面は WebGL 関係）", c) { i ->
                        when (i) {
                            0 -> { setWl(g, "args", ""); winlatorMenu(g) }
                            c.size - 1 -> pcInput("起動オプション", o["args"] ?: "", "例: --disable-gpu", "決定") {
                                setWl(g, "args", it); winlatorMenu(g)
                            }
                            else -> { setWl(g, "args", c[i]); winlatorMenu(g) }
                        }
                    }
                }
                8 -> {
                    val c = listOf("標準", "0.3.6.0", "0.3.8", "0.4.2", "0.4.5", "自分で入力")
                    pcMenu("Box64 の版（コンテナの設定を書き換えます）", c) { i ->
                        when (i) {
                            0 -> { setWl(g, "box64", ""); winlatorMenu(g) }
                            c.size - 1 -> pcInput("Box64 の版", o["box64"] ?: "", "例: 0.4.2", "決定") { setWl(g, "box64", it); winlatorMenu(g) }
                            else -> { setWl(g, "box64", c[i]); winlatorMenu(g) }
                        }
                    }
                }
                10 -> padMenu(g)
                9 -> {
                    CncDdraw.apply(this, File(g.path).let { if (it.isDirectory) it else it.parentFile!! }, false)
                    wlKeys.forEach { setWl(g, it, "") }
                    android.widget.Toast.makeText(this, "標準に戻しました", android.widget.Toast.LENGTH_SHORT).show()
                }
            }
        }
    }

    private fun gameRootsMenu() {
        val r = gameRoots()
        val items = r.map { "[削除] " + it.removePrefix("/storage/emulated/0/") } +
            listOf("[追加] 場所を足す", if (gameShowHidden) "隠したゲームを表示しない" else "隠したゲームも表示する",
                "サムネの見た目: " + Thumbs.styleNames[thumbStyle()])
        pcMenu("探す場所", items) { w ->
            when {
                w == r.size + 2 -> pcMenu("サムネの見た目", Thumbs.styleNames) { i ->
                    prefs.edit().putInt("thumbstyle", i).apply()
                    thumbMem.clear()
                    buildRows()
                }
                w < r.size -> {
                    setGameRoots(r.filterIndexed { i, _ -> i != w })
                    rescanGames()
                }
                // Android のフォルダ選択画面で選ぶ（文字で打たなくていい）
                w == r.size -> try {
                    @Suppress("DEPRECATION")
                    startActivityForResult(Intent(Intent.ACTION_OPEN_DOCUMENT_TREE), REQ_GAME_TREE)
                } catch (e: Exception) {
                    addGameRootByText()
                }
                else -> {
                    gameShowHidden = !gameShowHidden
                    buildRows()
                }
            }
        }
    }

    private fun addGameRootByText() {
        pcInput("探す場所", "/storage/emulated/0/", "/storage/emulated/0/Games", "追加") { t -> addGameRoot(t) }
    }

    private fun addGameRoot(t: String) {
        val path = t.trim().trimEnd('/')
        if (path.isEmpty() || !File(path).isDirectory) {
            android.widget.Toast.makeText(this, "フォルダが見つかりません: $path", android.widget.Toast.LENGTH_LONG).show()
            return
        }
        setGameRoots(gameRoots() + path)
        rescanGames()
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != REQ_GAME_TREE || resultCode != RESULT_OK) return
        val uri = data?.data ?: return
        // 選んだフォルダ（content://…/tree/primary:Download/Games）を実際の場所にする
        val path = try {
            val id = android.provider.DocumentsContract.getTreeDocumentId(uri)
            val c = id.indexOf(':')
            val vol = id.substring(0, c)
            val rest = id.substring(c + 1)
            val base = if (vol == "primary") "/storage/emulated/0" else "/storage/$vol"
            if (rest.isEmpty()) base else "$base/$rest"
        } catch (e: Exception) {
            null
        }
        if (path == null) addGameRootByText() else addGameRoot(path)
    }

    private fun openFilePermission() {
        try {
            startActivity(Intent(Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION, Uri.parse("package:$packageName")))
        } catch (e: Exception) {
            try {
                startActivity(Intent(Settings.ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION))
            } catch (e2: Exception) {
            }
        }
    }

    // ---------- PC98風ダイアログ（二重線の枠・白帯のタイトル・反転選択） ----------

    /** 高さに上限をつけた一覧（長い一覧は中でスクロール） */
    private class CapList(c: Context, val maxH: Int) : ListView(c) {
        override fun onMeasure(widthSpec: Int, heightSpec: Int) {
            super.onMeasure(widthSpec, View.MeasureSpec.makeMeasureSpec(maxH, View.MeasureSpec.AT_MOST))
        }
    }

    private fun pcFrame(title: String, body: View, light: Boolean = false): Dialog {
        val d = Dialog(this)
        d.requestWindowFeature(Window.FEATURE_NO_TITLE)
        val wrap = ViewGroup.LayoutParams.WRAP_CONTENT
        val match = ViewGroup.LayoutParams.MATCH_PARENT
        val box = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            val outer = GradientDrawable().apply {
                setColor(Color.BLACK)
                setStroke(dp(1), C_WHITE)
            }
            val inner = GradientDrawable().apply {
                setColor(Color.TRANSPARENT)
                setStroke(dp(1), C_WHITE)
            }
            if (mac) {
                background = flat(Color.WHITE)
                setPadding(dp(3), dp(3), dp(3), dp(3))
            } else if (win) {
                background = Bevel(W_GRAY, true, dp(1))
                setPadding(dp(4), dp(4), dp(4), dp(4))
            } else {
                background = LayerDrawable(arrayOf(outer, inner)).apply {
                    setLayerInset(1, dp(3), dp(3), dp(3), dp(3))
                }
                setPadding(dp(8), dp(8), dp(8), dp(8))
            }
        }
        box.addView(TextView(this).apply {
            text = if (win) "  $title" else " $title"
            if (win) {
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 14f)
                typeface = Typeface.DEFAULT_BOLD
                setTextColor(Color.WHITE)
                setBackgroundColor(W_NAVY)
                setPadding(dp(4), dp(5), dp(4), dp(5))
            } else {
                dot(14f)
                setTextColor(Color.BLACK)
                setBackgroundColor(C_WHITE)
                setPadding(dp(4), dp(2), dp(4), dp(2))
                if (mac) gravity = Gravity.CENTER
            }
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
        }, LinearLayout.LayoutParams(match, wrap).apply { bottomMargin = dp(4) })
        if (win || mac) {
            val holder = FrameLayout(this).apply { setBackgroundColor(if (light) (if (mac) Color.WHITE else W_GRAY) else Color.BLACK) }
            holder.addView(body, FrameLayout.LayoutParams(match, wrap))
            box.addView(holder, LinearLayout.LayoutParams(match, wrap))
        } else {
            box.addView(body, LinearLayout.LayoutParams(match, wrap))
        }
        d.setContentView(box)
        d.window?.apply {
            setBackgroundDrawable(ColorDrawable(Color.TRANSPARENT))
            setLayout((resources.displayMetrics.widthPixels * 0.92f).toInt(), wrap)
        }
        return d
    }

    private fun pcMenu(title: String, items: List<String>, onPick: (Int) -> Unit) {
        val lv = CapList(this, (resources.displayMetrics.heightPixels * 0.62f).toInt()).apply {
            divider = null
            selector = ColorDrawable(Color.TRANSPARENT)
            isVerticalScrollBarEnabled = false
            overScrollMode = View.OVER_SCROLL_NEVER
        }
        val d = pcFrame(title, lv, win || mac)
        lv.adapter = object : BaseAdapter() {
            override fun getCount() = items.size
            override fun getItem(position: Int) = items[position]
            override fun getItemId(position: Int) = position.toLong()
            override fun getView(position: Int, convertView: View?, parent: ViewGroup): View {
                val t = (convertView as? TextView) ?: TextView(this@MainActivity).apply {
                    uiFont(if (win) 15f else 17f)
                    setPadding(dp(8), dp(10), dp(8), dp(10))
                    maxLines = 1
                    ellipsize = TextUtils.TruncateAt.END
                    setTextColor(if (win || mac) selFg() else revColors(C_WHITE))
                    background = if (win || mac) selBg() else pressBg()
                    isSoundEffectsEnabled = false
                }
                t.text = items[position]
                return t
            }
        }
        lv.setOnItemClickListener { _, _, pos, _ ->
            beep()
            d.dismiss()
            onPick(pos)
        }
        d.window?.decorView?.let { quiet(it) }
        d.show()
    }

    private fun pcInput(title: String, initial: String, hintText: String, ok: String, onOk: (String) -> Unit) {
        val wrap = ViewGroup.LayoutParams.WRAP_CONTENT
        val match = ViewGroup.LayoutParams.MATCH_PARENT
        val col = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        val et = EditText(this).apply {
            uiFont(if (win) 15f else 17f)
            setTextColor(if (win || mac) Color.BLACK else C_WHITE)
            setHintTextColor(if (win || mac) 0xFF707070.toInt() else C_CYAN)
            background = if (mac) flat(Color.WHITE) else if (win) Bevel(Color.WHITE, false, dp(1)) else GradientDrawable().apply {
                setColor(Color.BLACK)
                setStroke(dp(1), C_WHITE)
            }
            isSingleLine = true
            setText(initial)
            hint = hintText
            setSelectAllOnFocus(true)
            setPadding(dp(8), dp(8), dp(8), dp(8))
        }
        col.addView(et, LinearLayout.LayoutParams(match, wrap))
        val d = pcFrame(title, col, win || mac)
        fun btn(label: String, f: () -> Unit) = TextView(this).apply {
            this.text = if (win || mac) label else "[$label]"
            uiFont(if (win) 15f else 17f)
            gravity = Gravity.CENTER
            setPadding(dp(8), dp(12), dp(8), dp(12))
            setTextColor(if (win) ColorStateList.valueOf(Color.BLACK) else if (mac) selFg() else revColors(C_YELLOW))
            background = if (win) btnBg() else if (mac) macBtn() else pressBg()
            setOnClickListener {
                beep()
                f()
            }
        }
        val row = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
        row.addView(btn("やめる") { d.dismiss() }, LinearLayout.LayoutParams(0, wrap, 1f))
        row.addView(btn(ok) {
            val t = et.text.toString().trim()
            d.dismiss()
            onOk(t)
        }, LinearLayout.LayoutParams(0, wrap, 1f))
        col.addView(row, LinearLayout.LayoutParams(match, wrap).apply { topMargin = dp(6) })
        d.window?.setSoftInputMode(WindowManager.LayoutParams.SOFT_INPUT_STATE_VISIBLE)
        d.window?.decorView?.let { quiet(it) }
        d.show()
    }
}
