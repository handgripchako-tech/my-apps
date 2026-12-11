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
import android.widget.CheckBox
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
    }

    private fun loadApps() {
        thread {
            val pm = packageManager
            val i = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)
            val apps = pm.queryIntentActivities(i, 0)
                .map { it.activityInfo.packageName to it.loadLabel(pm).toString() }
                .distinctBy { it.first }
                .filter { it.first != packageName }
                .sortedBy { it.second.lowercase() }
            runOnUiThread {
                val favs = Prefs.favs(this)
                for ((pkg, label) in apps) {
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
