package com.chako.approve

import android.annotation.SuppressLint
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Intent
import android.content.pm.ServiceInfo
import android.graphics.Color
import android.graphics.PixelFormat
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.media.AudioAttributes
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.os.VibrationEffect
import android.os.Vibrator
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.view.WindowManager
import android.widget.Button
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import android.widget.Toast
import org.json.JSONObject
import kotlin.concurrent.thread
import kotlin.math.abs

class FloatService : Service() {
    private val ui = Handler(Looper.getMainLooper())
    private val wm by lazy { getSystemService(WindowManager::class.java) }
    private lateinit var bubble: TextView
    private lateinit var bubbleAt: WindowManager.LayoutParams
    private var panel: View? = null
    private var pending: JSONObject? = null
    private var last: JSONObject? = null
    private var problem: String? = null
    private var polling = false
    private var buzzed: String? = null
    private var added = false
    private var shown = true
    private val foregroundApp by lazy { Foreground(this) }

    // Claude（と確認用にこのアプリ）が前面のときだけボタンを出す
    private val watch = object : Runnable {
        override fun run() {
            follow()
            ui.postDelayed(this, 700)
        }
    }

    private val tick = object : Runnable {
        override fun run() {
            poll()
            ui.postDelayed(this, 5000)
        }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == "stop") {
            stopSelf()
            return START_NOT_STICKY
        }
        foreground()
        if (!added) {
            addBubble()
            ui.post(tick)
            ui.post(watch)
        }
        return START_STICKY
    }

    override fun onDestroy() {
        ui.removeCallbacks(tick)
        ui.removeCallbacks(watch)
        closePanel()
        if (added) wm.removeView(bubble)
        added = false
        super.onDestroy()
    }

    private fun follow() {
        // 画面が消えている間は調べない
        if (!getSystemService(PowerManager::class.java).isInteractive) return
        // 設定がオフか、許可がないときは常に出す
        val show = !prefs(this).getBoolean("onlyClaude", true) || !hasUsageAccess(this) ||
            foregroundApp.app().let { it == CLAUDE_PACKAGE || it == packageName }
        if (show == shown) return
        shown = show
        if (!show) closePanel()
        bubble.visibility = if (show) View.VISIBLE else View.GONE
        if (show) poll()
    }

    private fun foreground() {
        getSystemService(NotificationManager::class.java).createNotificationChannel(
            NotificationChannel("float", "承認ボタン表示中", NotificationManager.IMPORTANCE_MIN))
        val stop = PendingIntent.getService(this, 0,
            Intent(this, FloatService::class.java).setAction("stop"), PendingIntent.FLAG_IMMUTABLE)
        val n = Notification.Builder(this, "float")
            .setSmallIcon(android.R.drawable.ic_menu_manage)
            .setContentTitle("承認ボタン表示中")
            .addAction(Notification.Action.Builder(null, "消す", stop).build())
            .build()
        if (Build.VERSION.SDK_INT >= 34) startForeground(1, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE)
        else startForeground(1, n)
    }

    private fun windowParams(w: Int, h: Int) = WindowManager.LayoutParams(
        w, h, WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY,
        WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE, PixelFormat.TRANSLUCENT)

    private fun dp(v: Int) = (v * resources.displayMetrics.density).toInt()

    @SuppressLint("ClickableViewAccessibility")
    private fun addBubble() {
        bubble = TextView(this).apply {
            gravity = Gravity.CENTER
            textSize = 18f
            setTextColor(Color.WHITE)
        }
        paint("…", Color.GRAY)
        bubbleAt = windowParams(dp(52), dp(52)).apply {
            gravity = Gravity.TOP or Gravity.START
            x = prefs(this@FloatService).getInt("x", 0)
            y = prefs(this@FloatService).getInt("y", dp(200))
        }
        var downX = 0f
        var downY = 0f
        var startX = 0
        var startY = 0
        var moved = false
        bubble.setOnTouchListener { _, e ->
            when (e.action) {
                MotionEvent.ACTION_DOWN -> {
                    downX = e.rawX; downY = e.rawY
                    startX = bubbleAt.x; startY = bubbleAt.y
                    moved = false
                }
                MotionEvent.ACTION_MOVE -> {
                    val mx = e.rawX - downX
                    val my = e.rawY - downY
                    if (moved || abs(mx) > dp(8) || abs(my) > dp(8)) {
                        moved = true
                        bubbleAt.x = startX + mx.toInt()
                        bubbleAt.y = startY + my.toInt()
                        wm.updateViewLayout(bubble, bubbleAt)
                    }
                }
                MotionEvent.ACTION_UP ->
                    if (moved) snap()
                    else if (panel == null) openPanel() else closePanel()
            }
            true
        }
        wm.addView(bubble, bubbleAt)
        added = true
    }

    /** 指を離したら近い方の左右の端へ寄せて、位置を覚える。 */
    private fun snap() {
        val m = resources.displayMetrics
        val right = (m.widthPixels - bubbleAt.width).coerceAtLeast(0)
        bubbleAt.x = if (bubbleAt.x < right / 2) 0 else right
        bubbleAt.y = bubbleAt.y.coerceIn(0, (m.heightPixels - bubbleAt.height).coerceAtLeast(0))
        wm.updateViewLayout(bubble, bubbleAt)
        prefs(this).edit().putInt("x", bubbleAt.x).putInt("y", bubbleAt.y).apply()
    }

    /** 新しい承認待ちが来たら1回だけ震える。危ない操作は2回。 */
    private fun buzz() {
        val p = pending ?: return
        val id = p.optString("id")
        if (id == buzzed) return
        buzzed = id
        val pattern = if (p.optBoolean("danger")) longArrayOf(0, 150, 120, 150) else longArrayOf(0, 150)
        // 通知扱いにすると、他のアプリが前面でも震える
        val usage = AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_NOTIFICATION).build()
        @Suppress("DEPRECATION")
        getSystemService(Vibrator::class.java).vibrate(VibrationEffect.createWaveform(pattern, -1), usage)
    }

    private fun paint(text: String, color: Int) {
        bubble.text = text
        bubble.background = GradientDrawable().apply {
            shape = GradientDrawable.OVAL
            setColor(color)
            alpha = 220
        }
    }

    private fun refresh() {
        val state = last?.optString("state")
        when {
            problem != null -> paint("？", Color.GRAY)
            pending != null -> paint(pending!!.optInt("count", 1).toString(), if (pending!!.optBoolean("danger")) 0xFFD32F2F.toInt() else 0xFFF57C00.toInt())
            state == "running" -> paint("…", 0xFF1976D2.toInt())
            // 結果の印は2分だけ出す
            recent() && state == "done" -> paint("✅", 0xFF2E7D32.toInt())
            recent() && state == "failed" -> paint("❌", 0xFF6D4C41.toInt())
            else -> paint("✓", 0x99455A64.toInt())
        }
    }

    private fun recent() = System.currentTimeMillis() / 1000 - (last?.optLong("time") ?: 0) < 120

    private fun poll() {
        // 画面が消えている間は通信しない
        if (polling || !shown || !getSystemService(PowerManager::class.java).isInteractive) return
        polling = true
        thread {
            val result = runCatching { api(this, "/approve/api/state") }
            ui.post {
                polling = false
                if (!added) return@post
                result.onSuccess {
                    problem = null
                    pending = it.optJSONObject("pending")
                    last = it.optJSONObject("last")
                }.onFailure {
                    problem = it.message ?: "つながりません"
                    pending = null
                }
                refresh()
                buzz()
            }
        }
    }

    /** 開いた時点の中身を固定して見せる。承認はその番号に対してだけ送る。 */
    private fun openPanel() {
        val p = pending
        val box = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(16), dp(16), dp(16), dp(16))
            background = GradientDrawable().apply { setColor(0xF2202124.toInt()); cornerRadius = dp(16).toFloat() }
        }
        fun text(t: String, size: Float, color: Int = Color.WHITE, mono: Boolean = false) =
            TextView(this).apply {
                text = t; textSize = size; setTextColor(color)
                if (mono) typeface = Typeface.MONOSPACE
                setPadding(0, 0, 0, dp(8))
            }
        fun button(t: String, f: () -> Unit) = Button(this).apply { text = t; setOnClickListener { f() } }

        val body = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        when {
            problem != null -> body.addView(text(problem!!, 15f))
            p != null -> {
                if (p.optBoolean("danger")) body.addView(text("⚠ 消す・変える操作を含みます", 15f, 0xFFFF8A80.toInt()))
                body.addView(text(p.optString("cmd"), 14f, mono = true))
                body.addView(text("理由: " + p.optString("reason"), 12f, Color.LTGRAY))
            }
            last != null -> {
                val name = mapOf("done" to "成功", "failed" to "失敗", "rejected" to "却下", "running" to "実行中", "denied" to "拒否")
                body.addView(text("直前: " + (name[last!!.optString("state")] ?: ""), 15f))
                body.addView(text(last!!.optString("cmd"), 13f, mono = true))
                body.addView(text(last!!.optString("tail"), 11f, Color.LTGRAY, true))
            }
            else -> body.addView(text("承認待ちはありません", 15f))
        }
        val scroll = ScrollView(this).apply { addView(body) }
        box.addView(scroll, LinearLayout.LayoutParams(-1, 0, 1f))

        if (p != null && problem == null) {
            val row = LinearLayout(this)
            row.addView(button("却下") { decide(p, "ng") }, LinearLayout.LayoutParams(0, -2, 1f))
            val batch = p.optBoolean("batch")
            // 危ない操作と、まとめて承認は長押し
            val hold = batch || p.optBoolean("danger")
            val label = if (batch) "長押しで${p.optInt("count")}件承認" else if (hold) "長押しで承認" else "承認"
            val ok = button(label) {
                if (hold) Toast.makeText(this, "長押ししてください", Toast.LENGTH_SHORT).show()
                else decide(p, "ok")
            }
            if (hold) ok.setOnLongClickListener { decide(p, "ok"); true }
            row.addView(ok, LinearLayout.LayoutParams(0, -2, 1f))
            box.addView(row)
        }
        val row = LinearLayout(this)
        row.addView(button(if (PasteService.instance != null) "「見て」を入力" else "「見て」をコピー") {
            putLook()
        }, LinearLayout.LayoutParams(0, -2, 1f))
        row.addView(button("閉じる") { closePanel() }, LinearLayout.LayoutParams(0, -2, 1f))
        box.addView(row)

        val m = resources.displayMetrics
        val params = windowParams((m.widthPixels * 0.92).toInt(), (m.heightPixels * 0.55).toInt())
        wm.addView(box, params)
        panel = box
    }

    /** 入力欄へ入れる。できないときはコピーだけ残す。 */
    private fun putLook() {
        getSystemService(ClipboardManager::class.java).setPrimaryClip(ClipData.newPlainText("見て", "見て"))
        closePanel()
        val service = PasteService.instance ?: return
        // パネルが閉じるのを待つ
        ui.postDelayed({
            if (!service.put("見て")) Toast.makeText(this, "入力できないのでコピーしました", Toast.LENGTH_SHORT).show()
        }, 300)
    }

    private fun closePanel() {
        panel?.let { wm.removeView(it) }
        panel = null
    }

    private fun decide(p: JSONObject, action: String) {
        closePanel()
        pending = null
        paint("…", 0xFF1976D2.toInt())
        thread {
            val result = runCatching {
                api(this, "/approve/api/decide", JSONObject().put("id", p.getString("id")).put("action", action))
            }
            ui.post {
                result.onFailure { Toast.makeText(this, "失敗: ${it.message}", Toast.LENGTH_LONG).show() }
                if (added) poll()
            }
        }
    }
}
