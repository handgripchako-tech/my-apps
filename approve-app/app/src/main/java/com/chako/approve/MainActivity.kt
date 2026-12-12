package com.chako.approve

import android.Manifest
import android.app.Activity
import android.app.StatusBarManager
import android.content.ComponentName
import android.graphics.drawable.Icon
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.Settings
import android.text.InputType
import android.widget.Button
import android.widget.CheckBox
import android.widget.EditText
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import android.widget.Toast
import kotlin.concurrent.thread
import rikka.shizuku.Shizuku

class MainActivity : Activity() {
    override fun onCreate(state: Bundle?) {
        super.onCreate(state)
        val box = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(48, 96, 48, 48)
        }
        fun label(t: String) = box.addView(TextView(this).apply { text = t; setPadding(0, 24, 0, 0) })
        fun button(t: String, f: () -> Unit) =
            box.addView(Button(this).apply { text = t; setOnClickListener { f() } })

        label("サーバーのURL")
        val url = EditText(this).apply {
            setText(prefs(context).getString("url", DEFAULT_URL))
            inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_URI
        }
        box.addView(url)
        label("合言葉")
        val key = EditText(this).apply {
            setText(prefs(context).getString("key", ""))
            inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_PASSWORD
        }
        box.addView(key)

        fun save() = prefs(this).edit()
            .putString("url", url.text.toString().trim())
            .putString("key", key.text.toString().trim()).apply()

        button("保存して接続テスト") {
            save()
            thread {
                val msg = runCatching { api(this, "/approve/api/state"); "接続できました" }
                    .getOrElse { "失敗: ${it.message}" }
                runOnUiThread { Toast.makeText(this, msg, Toast.LENGTH_LONG).show() }
            }
        }
        button("「他のアプリの上に表示」を許可") {
            startActivity(Intent(Settings.ACTION_MANAGE_OVERLAY_PERMISSION, Uri.parse("package:$packageName")))
        }
        box.addView(CheckBox(this).apply {
            text = "Claude以外ではカメラボタンにする（通知から隠せます）"
            isChecked = prefs(context).getBoolean("onlyClaude", true)
            setOnCheckedChangeListener { _, on -> prefs(context).edit().putBoolean("onlyClaude", on).apply() }
        })
        button("「使用状況へのアクセス」を許可") {
            startActivity(Intent(Settings.ACTION_USAGE_ACCESS_SETTINGS))
        }
        label("結果を入力欄に直接入れる／Claudeを開いたらボタンを自動で出す（おすすめ）。グレーで押せないときは、アプリ情報の「⋮」→「制限付き設定を許可」")
        button("ユーザー補助の設定を開く") {
            startActivity(Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS))
        }
        label("スクショ: 通知パネルの「撮る」を押すと、保存せずにコピーします。Claudeの入力欄に貼り付けてください（ユーザー補助が必要）")
        if (Build.VERSION.SDK_INT >= 33) button("通知パネルに「撮る」を追加") {
            getSystemService(StatusBarManager::class.java).requestAddTileService(
                ComponentName(this, ShotTile::class.java), "撮る",
                Icon.createWithResource("android", android.R.drawable.ic_menu_camera), mainExecutor) {}
        }
        label("コマンド実行（Termux）: ①下のコマンドをコピーして Termux で1回だけ実行 ②許可する")
        button("①設定コマンドをコピー") {
            getSystemService(ClipboardManager::class.java).setPrimaryClip(ClipData.newPlainText("setup",
                "mkdir -p ~/.termux && echo 'allow-external-apps=true' >> ~/.termux/termux.properties && termux-reload-settings"))
            Toast.makeText(this, "コピーしました", Toast.LENGTH_SHORT).show()
        }
        button("②Termuxの実行を許可") { requestPermissions(arrayOf(TERMUX_PERMISSION), 2) }
        label("「ログ」ボタン（自作アプリのエラーを貼る）: Shizukuを起動してから許可する")
        button("Shizukuの許可") {
            when (Sh.state()) {
                Sh.State.NO_PERMISSION -> runCatching { Shizuku.requestPermission(1) }
                Sh.State.READY -> Toast.makeText(this, "許可されています", Toast.LENGTH_SHORT).show()
                else -> Toast.makeText(this, "先にShizukuを起動してください", Toast.LENGTH_LONG).show()
            }
        }
        button("ボタンを出す") {
            save()
            prefs(this).edit().putBoolean("wanted", true).apply()
            if (Settings.canDrawOverlays(this)) startForegroundService(Intent(this, FloatService::class.java))
            else Toast.makeText(this, "先に上の許可をしてください", Toast.LENGTH_LONG).show()
        }
        button("ボタンを消す") {
            prefs(this).edit().putBoolean("wanted", false).apply()
            stopService(Intent(this, FloatService::class.java))
        }
        val version = packageManager.getPackageInfo(packageName, 0).versionName.orEmpty()
        label("v" + version.substringAfterLast('.'))
        setContentView(ScrollView(this).apply { addView(box) })

        if (Build.VERSION.SDK_INT >= 33) requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 1)
    }
}
