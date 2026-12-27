package com.chako.savevault

import android.app.Activity
import android.app.AlertDialog
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.os.Environment
import android.provider.Settings
import android.widget.*
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import kotlin.concurrent.thread

class MainActivity : Activity() {
    private lateinit var status: TextView
    private lateinit var adapter: ArrayAdapter<String>
    private var entries = listOf<Entry>()
    private var busy = false

    private fun time(ms: Long) = SimpleDateFormat("M/d HH:mm", Locale.JAPAN).format(Date(ms))

    override fun onCreate(b: Bundle?) {
        super.onCreate(b)
        val pad = (12 * resources.displayMetrics.density).toInt()
        val root = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(pad, pad, pad, pad)
            fitsSystemWindows = true
        }
        status = TextView(this).apply { textSize = 15f }
        root.addView(status)
        val bar = LinearLayout(this)
        fun button(t: String, f: () -> Unit) = bar.addView(
            Button(this).apply { text = t; setOnClickListener { f() } },
            LinearLayout.LayoutParams(0, -2, 1f)
        )
        button("今すぐ送る") { refresh() }
        button("設定") { settings() }
        root.addView(bar)
        adapter = ArrayAdapter(this, android.R.layout.simple_list_item_1, ArrayList<String>())
        val list = ListView(this).apply {
            adapter = this@MainActivity.adapter
            setOnItemClickListener { _, _, i, _ -> versions(entries[i]) }
        }
        root.addView(list, LinearLayout.LayoutParams(-1, 0, 1f))
        setContentView(root)
        SyncJob.schedule(this)
        if (!Environment.isExternalStorageManager()) {
            startActivity(Intent(Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION, Uri.parse("package:$packageName")))
        }
    }

    override fun onResume() {
        super.onResume()
        refresh()
    }

    private fun work(label: String, job: () -> String) {
        if (busy) return
        busy = true
        status.text = label
        thread {
            val msg = try { job() } catch (e: Exception) {
                val last = Vault.prefs(this).getLong("last", 0L)
                "できませんでした: ${e.message}\n最後に送れた時刻: ${if (last == 0L) "まだ無し" else time(last)}"
            }
            runOnUiThread { busy = false; status.text = msg; show() }
        }
    }

    private fun refresh() = work("送っています…") {
        val n = Vault.sync(this)
        entries = Vault.list(this)
        "送りました: ${n}件 / サーバーに ${entries.size}件\nタップで書き戻し"
    }

    private fun show() {
        adapter.clear()
        adapter.addAll(entries.map { "【${Vault.labels[it.app] ?: it.app}】${it.path}\n${time(it.versions[0].mtime)}" })
    }

    private fun versions(e: Entry) {
        val names = e.versions.map { "${time(it.mtime)}  ${it.device}  ${it.size / 1024}KB" }.toTypedArray()
        AlertDialog.Builder(this)
            .setTitle(e.path)
            .setItems(names) { _, i -> confirm(e, e.versions[i]) }
            .setNegativeButton("やめる", null)
            .show()
    }

    private fun confirm(e: Entry, v: Version) {
        AlertDialog.Builder(this)
            .setTitle("この時点に戻しますか")
            .setMessage("${e.path}\n${time(v.mtime)}\n\nゲームアプリは閉じてから戻してください。")
            .setPositiveButton("戻す") { _, _ ->
                work("戻しています…") {
                    Vault.restore(this, e, v)
                    "書き戻しました。ゲームを起動すると反映されます"
                }
            }
            .setNegativeButton("やめる", null)
            .show()
    }

    private fun settings() {
        val edit = EditText(this).apply { setText(Vault.url(this@MainActivity)) }
        AlertDialog.Builder(this)
            .setTitle("サーバーのアドレス")
            .setView(edit)
            .setPositiveButton("保存") { _, _ ->
                Vault.prefs(this).edit().putString("url", edit.text.toString().trim()).apply()
                refresh()
            }
            .setNegativeButton("やめる", null)
            .show()
    }
}
