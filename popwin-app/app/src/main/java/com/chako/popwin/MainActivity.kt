package com.chako.popwin

import android.Manifest
import android.app.Activity
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Color
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.Settings
import android.view.Gravity
import android.view.ViewGroup
import android.widget.Button
import android.widget.ArrayAdapter
import android.widget.CheckBox
import android.widget.Spinner
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import rikka.shizuku.Shizuku
import kotlin.concurrent.thread

/** 設定画面：許可の状態、開始/停止、浮きボタンから開くアプリの登録。 */
class MainActivity : Activity() {
    private lateinit var status: TextView
    private lateinit var last: TextView
    private lateinit var toggle: Button
    private lateinit var appList: LinearLayout
    private lateinit var pairList: LinearLayout
    private lateinit var spA: Spinner
    private lateinit var spB: Spinner
    private var apps: List<Pair<String, String>> = emptyList()

    private fun dp(v: Int) = (v * resources.displayMetrics.density).toInt()

    override fun onCreate(b: Bundle?) {
        super.onCreate(b)
        val root = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(16), dp(24), dp(16), dp(16))
        }
        root.addView(text("ポップ窓", 22f))
        root.addView(text("分割画面のままでも、浮きボタンから3つ目のアプリを小窓で開きます。", 13f, "#BDBDBD"))

        status = text("", 15f)
        status.setPadding(0, dp(12), 0, dp(4))
        root.addView(status)

        root.addView(button("① オーバーレイを許可する") {
            startActivity(Intent(Settings.ACTION_MANAGE_OVERLAY_PERMISSION, Uri.parse("package:$packageName")))
        })
        root.addView(button("② Shizukuの許可を出す") {
            try { Shizuku.requestPermission(1) } catch (_: Throwable) {}
        })
        toggle = button("③ 浮きボタンを開始") {
            if (FloatService.running) {
                stopService(Intent(this, FloatService::class.java))
            } else if (!Settings.canDrawOverlays(this)) {
                status.text = "先に ① のオーバーレイ許可が必要です"
            } else {
                startForegroundService(Intent(this, FloatService::class.java))
            }
            toggle.postDelayed({ refresh() }, 400)
        }
        root.addView(toggle)

        root.addView(button("④ ペア起動を使えるようにする") {
            thread {
                val r = Launch.enableSplitService()
                runOnUiThread { status.text = "ペア起動の準備：$r" }
            }
        })

        root.addView(text("ペア（2つを上下に半々で開く）", 16f).apply { setPadding(0, dp(16), 0, dp(4)) })
        spA = Spinner(this)
        spB = Spinner(this)
        root.addView(text("上のアプリ", 12f, "#BDBDBD"))
        root.addView(spA)
        root.addView(text("下のアプリ", 12f, "#BDBDBD"))
        root.addView(spB)
        root.addView(button("ペアを追加") {
            val a = apps.getOrNull(spA.selectedItemPosition)
            val b = apps.getOrNull(spB.selectedItemPosition)
            if (a != null && b != null && a.first != b.first) {
                Prefs.addPair(this, a.first, b.first)
                refreshPairs()
            }
        })
        pairList = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        root.addView(pairList)

        root.addView(text("直近の起動結果（うまく開かないとき、ここを教えてください）", 12f, "#BDBDBD").apply {
            setPadding(0, dp(12), 0, 0)
        })
        last = text("", 12f, "#80DEEA")
        root.addView(last)

        root.addView(text("浮きボタンに出すアプリ", 16f).apply { setPadding(0, dp(16), 0, dp(4)) })
        appList = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        root.addView(appList)

        setContentView(ScrollView(this).apply { addView(root) })

        if (Build.VERSION.SDK_INT >= 33 &&
            checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) {
            requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 2)
        }
        loadApps()
    }

    override fun onResume() {
        super.onResume()
        refresh()
    }

    private fun refresh() {
        val ov = if (Settings.canDrawOverlays(this)) "許可済み" else "未許可"
        val sh = when (Sh.state()) {
            Sh.State.READY -> "使えます"
            Sh.State.NO_PERMISSION -> "未許可（② を押す）"
            Sh.State.NOT_RUNNING -> "動いていません（Shizukuを起動）"
            Sh.State.TOO_OLD -> "Shizukuが古いです"
        }
        status.text = "オーバーレイ：$ov\nShizuku：$sh\n浮きボタン：${if (FloatService.running) "動作中" else "停止中"}"
        toggle.text = if (FloatService.running) "③ 浮きボタンを停止" else "③ 浮きボタンを開始"
        last.text = Prefs.last(this)
        refreshPairs()
    }

    private fun refreshPairs() {
        if (!::pairList.isInitialized) return
        pairList.removeAllViews()
        val pm = packageManager
        fun name(pkg: String) = try {
            pm.getApplicationLabel(pm.getApplicationInfo(pkg, 0)).toString()
        } catch (_: Throwable) { pkg }
        for ((a, b) in Prefs.pairs(this)) {
            val row = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL }
            row.addView(text("${name(a)} ＋ ${name(b)}", 15f), LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
            row.addView(Button(this).apply {
                text = "削除"
                setOnClickListener { Prefs.removePair(this@MainActivity, a, b); refreshPairs() }
            })
            pairList.addView(row)
        }
    }

    private fun loadApps() {
        thread {
            val pm = packageManager
            val i = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)
            val apps0 = pm.queryIntentActivities(i, 0)
                .map { it.activityInfo.packageName to it.loadLabel(pm).toString() }
                .distinctBy { it.first }
                .filter { it.first != packageName }
                .sortedBy { it.second.lowercase() }
            runOnUiThread {
                apps = apps0
                val labels = apps0.map { it.second }
                spA.adapter = ArrayAdapter(this, android.R.layout.simple_spinner_dropdown_item, labels)
                spB.adapter = ArrayAdapter(this, android.R.layout.simple_spinner_dropdown_item, labels)
                val favs = Prefs.favs(this)
                for ((pkg, label) in apps0) {
                    appList.addView(CheckBox(this).apply {
                        text = label
                        textSize = 16f
                        setTextColor(Color.WHITE)
                        isChecked = pkg in favs
                        setPadding(0, dp(6), 0, dp(6))
                        setOnCheckedChangeListener { _, on -> Prefs.setFav(this@MainActivity, pkg, on) }
                    })
                }
            }
        }
    }

    private fun text(s: String, size: Float, color: String = "#FFFFFF") = TextView(this).apply {
        text = s
        textSize = size
        setTextColor(Color.parseColor(color))
    }

    private fun button(s: String, onClick: () -> Unit) = Button(this).apply {
        text = s
        isAllCaps = false
        gravity = Gravity.CENTER
        layoutParams = LinearLayout.LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT)
        setOnClickListener { onClick() }
    }
}
