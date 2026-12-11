package com.chako.popwin

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.graphics.Color
import android.graphics.PixelFormat
import android.graphics.drawable.GradientDrawable
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import android.view.WindowManager
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import android.widget.Toast
import kotlin.concurrent.thread

/** 他のアプリの上に浮くボタンと、そこから開くアプリ一覧を出す常駐サービス。 */
class FloatService : Service() {
    private lateinit var wm: WindowManager
    private var btn: View? = null
    private var panel: View? = null
    private val ui = Handler(Looper.getMainLooper())

    override fun onBind(i: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        wm = getSystemService(Context.WINDOW_SERVICE) as WindowManager
        startFg()
        showButton()
    }

    override fun onStartCommand(i: Intent?, f: Int, id: Int): Int = START_STICKY

    override fun onDestroy() {
        closePanel()
        btn?.let { try { wm.removeView(it) } catch (_: Throwable) {} }
        btn = null
        running = false
        super.onDestroy()
    }

    private fun dp(v: Int) = (v * resources.displayMetrics.density).toInt()

    private fun startFg() {
        val nm = getSystemService(NotificationManager::class.java)
        nm.createNotificationChannel(
            NotificationChannel("float", "ポップ窓", NotificationManager.IMPORTANCE_MIN)
        )
        val pi = PendingIntent.getActivity(
            this, 0, Intent(this, MainActivity::class.java),
            PendingIntent.FLAG_IMMUTABLE
        )
        val n = Notification.Builder(this, "float")
            .setSmallIcon(android.R.drawable.ic_menu_agenda)
            .setContentTitle("ポップ窓：動作中")
            .setContentText("浮きボタンから小窓でアプリを開けます")
            .setContentIntent(pi)
            .setOngoing(true)
            .build()
        if (Build.VERSION.SDK_INT >= 34) {
            startForeground(1, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE)
        } else {
            startForeground(1, n)
        }
        running = true
    }

    private fun overlayParams(w: Int, h: Int, focus: Boolean = false): WindowManager.LayoutParams {
        var flags = WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS
        if (!focus) flags = flags or WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE
        return WindowManager.LayoutParams(
            w, h,
            WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY,
            flags,
            PixelFormat.TRANSLUCENT
        )
    }

    // ---------- 浮きボタン ----------
    private fun showButton() {
        val size = dp(48)
        val tv = TextView(this).apply {
            text = "窓"
            textSize = 18f
            setTextColor(Color.BLACK)
            gravity = Gravity.CENTER
            background = GradientDrawable().apply {
                shape = GradientDrawable.OVAL
                setColor(Color.parseColor("#E6FFCA28"))
                setStroke(dp(2), Color.WHITE)
            }
        }
        val lp = overlayParams(size, size).apply {
            gravity = Gravity.TOP or Gravity.START
            x = Prefs.btnX(this@FloatService)
            y = Prefs.btnY(this@FloatService)
        }
        var downX = 0f; var downY = 0f; var startX = 0; var startY = 0; var moved = false
        tv.setOnTouchListener { _, e ->
            when (e.action) {
                MotionEvent.ACTION_DOWN -> {
                    downX = e.rawX; downY = e.rawY; startX = lp.x; startY = lp.y; moved = false
                }
                MotionEvent.ACTION_MOVE -> {
                    val dx = (e.rawX - downX).toInt(); val dy = (e.rawY - downY).toInt()
                    if (Math.abs(dx) > dp(8) || Math.abs(dy) > dp(8)) moved = true
                    if (moved) {
                        lp.x = startX + dx; lp.y = startY + dy
                        try { wm.updateViewLayout(tv, lp) } catch (_: Throwable) {}
                    }
                }
                MotionEvent.ACTION_UP -> {
                    if (moved) Prefs.setBtn(this, lp.x, lp.y) else showPanel()
                }
            }
            true
        }
        btn = tv
        wm.addView(tv, lp)
    }

    // ---------- アプリ一覧（全画面の薄暗い幕の上にカード） ----------
    private fun closePanel() {
        panel?.let { try { wm.removeView(it) } catch (_: Throwable) {} }
        panel = null
    }

    private fun showPanel() {
        if (panel != null) { closePanel(); return }
        val root = FrameLayout(this).apply {
            setBackgroundColor(Color.parseColor("#99000000"))
            setOnClickListener { closePanel() }
        }
        val card = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(12), dp(12), dp(12), dp(12))
            background = GradientDrawable().apply {
                setColor(Color.parseColor("#F2212121"))
                cornerRadius = dp(16).toFloat()
            }
            setOnClickListener { }
        }
        val dm = resources.displayMetrics
        root.addView(card, FrameLayout.LayoutParams(
            (dm.widthPixels * 0.88).toInt(), ViewGroup.LayoutParams.WRAP_CONTENT, Gravity.CENTER))

        // 起動方式の切り替え（小窓 / 反対側 / 全画面）
        val modeRow = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
        val chips = ArrayList<TextView>()
        fun paint() {
            val cur = Prefs.mode(this@FloatService)
            chips.forEachIndexed { i, t ->
                t.setBackgroundColor(Color.parseColor(if (i == cur) "#FFCA28" else "#424242"))
                t.setTextColor(if (i == cur) Color.BLACK else Color.WHITE)
            }
        }
        Launch.modeNames.forEachIndexed { i, name ->
            val t = TextView(this).apply {
                text = name
                textSize = 15f
                gravity = Gravity.CENTER
                setPadding(0, dp(10), 0, dp(10))
                setOnClickListener { Prefs.setMode(this@FloatService, i); paint() }
            }
            chips.add(t)
            modeRow.addView(t, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply {
                setMargins(dp(2), 0, dp(2), 0)
            })
        }
        paint()
        card.addView(modeRow)

        val list = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        val sv = ScrollView(this).apply { addView(list) }
        card.addView(sv, LinearLayout.LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT, (dm.heightPixels * 0.55).toInt()).apply {
            topMargin = dp(8)
        })

        val pm = packageManager
        val items = Prefs.favs(this).mapNotNull { pkg ->
            try {
                val ai = pm.getApplicationInfo(pkg, 0)
                Triple(pkg, pm.getApplicationLabel(ai).toString(), pm.getApplicationIcon(ai))
            } catch (_: Throwable) { null }
        }.sortedBy { it.second }

        // ペア（半々で開く）
        val pairItems = Prefs.pairs(this).mapNotNull { (a, b) ->
            try {
                val ia = pm.getApplicationInfo(a, 0); val ib = pm.getApplicationInfo(b, 0)
                listOf(a, b, pm.getApplicationLabel(ia).toString() + " ＋ " + pm.getApplicationLabel(ib).toString(),
                    pm.getApplicationIcon(ia), pm.getApplicationIcon(ib))
            } catch (_: Throwable) { null }
        }
        for (p in pairItems) {
            val row = LinearLayout(this).apply {
                orientation = LinearLayout.HORIZONTAL
                gravity = Gravity.CENTER_VERTICAL
                setPadding(dp(8), dp(8), dp(8), dp(8))
                setBackgroundColor(Color.parseColor("#1E3A5F"))
                setOnClickListener { launchPair(p[0] as String, p[1] as String) }
            }
            row.addView(ImageView(this).apply { setImageDrawable(p[3] as android.graphics.drawable.Drawable) }, LinearLayout.LayoutParams(dp(32), dp(32)))
            row.addView(ImageView(this).apply { setImageDrawable(p[4] as android.graphics.drawable.Drawable) }, LinearLayout.LayoutParams(dp(32), dp(32)))
            row.addView(TextView(this).apply {
                text = p[2] as String
                setTextColor(Color.WHITE)
                textSize = 15f
                setPadding(dp(10), 0, 0, 0)
            })
            list.addView(row, LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { bottomMargin = dp(4) })
        }

        if (items.isEmpty() && pairItems.isEmpty()) {
            list.addView(TextView(this).apply {
                text = "アプリが登録されていません。\nポップ窓アプリを開いて、使うアプリにチェックを入れてください。"
                setTextColor(Color.WHITE)
                textSize = 14f
                setPadding(dp(8), dp(16), dp(8), dp(16))
            })
        }
        for ((pkg, label, icon) in items) {
            val row = LinearLayout(this).apply {
                orientation = LinearLayout.HORIZONTAL
                gravity = Gravity.CENTER_VERTICAL
                setPadding(dp(8), dp(8), dp(8), dp(8))
                setOnClickListener { launch(pkg) }
            }
            row.addView(ImageView(this).apply { setImageDrawable(icon) }, LinearLayout.LayoutParams(dp(40), dp(40)))
            row.addView(TextView(this).apply {
                text = label
                setTextColor(Color.WHITE)
                textSize = 17f
                setPadding(dp(12), 0, 0, 0)
            })
            list.addView(row)
        }

        panel = root
        wm.addView(root, overlayParams(
            ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
    }

    private fun launch(pkg: String) {
        closePanel()
        val mode = Prefs.mode(this)
        thread {
            val r = Launch.run(this, pkg, mode)
            Prefs.setLast(this, r)
            if (!r.contains("終了コード 0") || r.contains("Error", true)) {
                ui.post { Toast.makeText(this, r.take(160), Toast.LENGTH_LONG).show() }
            }
        }
    }

    private fun launchPair(a: String, b: String) {
        closePanel()
        thread {
            val r = Launch.pair(this, a, b)
            Prefs.setLast(this, r)
            ui.post { Toast.makeText(this, r.take(160), Toast.LENGTH_SHORT).show() }
        }
    }

    companion object {
        @Volatile var running = false
    }
}
