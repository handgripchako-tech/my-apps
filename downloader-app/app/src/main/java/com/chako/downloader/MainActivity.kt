package com.chako.downloader

import android.app.Activity
import android.app.AlertDialog
import android.app.DownloadManager
import android.content.ClipboardManager
import android.content.Intent
import android.graphics.Color
import android.net.Uri
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.util.Base64
import android.util.Patterns
import android.view.ViewGroup.LayoutParams.MATCH_PARENT
import android.view.ViewGroup.LayoutParams.WRAP_CONTENT
import android.webkit.CookieManager
import android.widget.Button
import android.widget.EditText
import android.widget.LinearLayout
import android.widget.ProgressBar
import android.widget.ScrollView
import android.widget.TextView
import android.widget.Toast
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.util.concurrent.Executors

private const val PICK_TORRENT = 1
internal const val DEFAULT_BASE = "https://test-server.tail71fb16.ts.net"

/** 大きいファイルを「サーバー(NAS)」か「スマホ」に落とす。どちらもこの画面を閉じても続く。 */
class MainActivity : Activity() {
    private val ui = Handler(Looper.getMainLooper())
    private val net = Executors.newFixedThreadPool(3)
    private val dm by lazy { getSystemService(DownloadManager::class.java) }
    private val prefs by lazy { getSharedPreferences("dl", MODE_PRIVATE) }
    private val base get() = prefs.getString("base", DEFAULT_BASE)!!

    private lateinit var input: EditText
    private lateinit var phoneList: LinearLayout
    private lateinit var serverList: LinearLayout
    private var loading = false
    private var lastServer = ""
    private var lastPhone = ""
    private var shareCount = 0
    private var allPhone = false
    private var showFiles = false
    private var asking: AlertDialog? = null

    private val tick = object : Runnable {
        override fun run() {
            showPhone()
            loadServer()
            ui.postDelayed(this, 2000)
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val root = column().apply { setPadding(dp(12), dp(12), dp(12), dp(24)) }
        input = EditText(this).apply { hint = "https://… か magnet:… のリンク"; maxLines = 3 }
        root.addView(input)
        root.addView(row(
            button("貼り付け") { paste() },
            button("消す") { input.setText("") },
            button("設定") { settings() },
        ))
        root.addView(row(
            button("サーバー(NAS)に保存") { toServer() },
            button("スマホに保存") { toPhone() },
        ))
        root.addView(row(button("アプリ内ブラウザで開く（リンクが取れないとき）") {
            openBrowser(input.text.toString().trim())
        }))
        root.addView(row(button("torrentファイルを選んで追加") { pickTorrent() }))
        root.addView(title("スマホ"))
        phoneList = column(); root.addView(phoneList)
        root.addView(title("サーバー"))
        serverList = column(); root.addView(serverList)
        setContentView(ScrollView(this).apply { fitsSystemWindows = true; addView(root) })
        if (savedInstanceState == null) receive(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        receive(intent)
    }

    override fun onResume() { super.onResume(); ui.post(tick) }
    override fun onPause() { super.onPause(); ui.removeCallbacks(tick) }
    override fun onDestroy() { super.onDestroy(); net.shutdown() }

    private fun receive(i: Intent?) {
        if (i?.action == Intent.ACTION_VIEW) {
            val data = i.data ?: return
            if (data.scheme == "magnet") {
                input.setText(data.toString())
                askTorrent("マグネットリンク") { toServer() }
            } else askTorrent("torrentファイル") { sendTorrent(data) }
            return
        }
        if (i?.action != Intent.ACTION_SEND) return
        @Suppress("DEPRECATION")
        val stream = i.getParcelableExtra<Uri>(Intent.EXTRA_STREAM)
        if (stream != null) return askTorrent("torrentファイル") { sendTorrent(stream) }
        val text = i.getStringExtra(Intent.EXTRA_TEXT) ?: return
        val u = findUrl(text)
        input.setText(u ?: text)
        asking?.dismiss()
        val n = ++shareCount
        if (u == null) return
        if (u.startsWith("magnet:")) return askTorrent("マグネットリンク") { toServer() }
        toast("リンクを確認しています…")
        net.execute {
            val cookie = CookieManager.getInstance().getCookie(u)
            val name = Net.fileNameIfFile(u, cookie)
            // 確認中に別の共有が来たり、URLを書き換えたりしていたら何もしない
            ui.post {
                if (n != shareCount || isFinishing || isDestroyed || input.text.toString() != u) return@post
                if (name == null) openBrowser(u) else askWhere(u, name)
            }
        }
    }

    private fun askWhere(u: String, name: String) {
        asking = AlertDialog.Builder(this).setTitle("ダウンロード").setMessage("$name\nどこに保存しますか？")
            .setPositiveButton("サーバー(NAS)") { _, _ -> toServer() }
            .setNegativeButton("スマホ") { _, _ -> toPhone() }
            .setNeutralButton("やめる", null)
            .show()
    }

    private fun askTorrent(what: String, ok: () -> Unit) {
        asking?.dismiss()
        asking = AlertDialog.Builder(this).setTitle("torrent")
            .setMessage("$what をサーバー(NAS)で落としますか？\n（自宅のIPアドレスは相手に見えます）")
            .setPositiveButton("落とす") { _, _ -> ok() }
            .setNegativeButton("やめる", null)
            .show()
    }

    private fun pickTorrent() {
        try {
            startActivityForResult(Intent(Intent.ACTION_OPEN_DOCUMENT)
                .addCategory(Intent.CATEGORY_OPENABLE).setType("*/*"), PICK_TORRENT)
        } catch (e: Exception) {
            toast("ファイルを選べるアプリがありません")
        }
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == PICK_TORRENT && resultCode == RESULT_OK) data?.data?.let { sendTorrent(it) }
    }

    private fun sendTorrent(file: Uri) {
        val from = base
        net.execute {
            val result = runCatching {
                val bytes = contentResolver.openInputStream(file)!!.use { s ->
                    val out = ByteArrayOutputStream()
                    val buf = ByteArray(65536)
                    while (true) {
                        val n = s.read(buf)
                        if (n < 0) break
                        out.write(buf, 0, n)
                        if (out.size() > 8 shl 20) error("torrentファイルではないようです（大きすぎます）")
                    }
                    out.toByteArray()
                }
                Net.request("$from/dl/api/torrent",
                    JSONObject().put("data", Base64.encodeToString(bytes, Base64.NO_WRAP)))
            }
            ui.post {
                result.fold({ toast("サーバーに追加しました"); lastServer = ""; loadServer() },
                    { toast(it.message ?: "失敗しました") })
            }
        }
    }

    private fun openBrowser(u: String) =
        startActivity(Intent(this, BrowserActivity::class.java).putExtra("url", u))

    private fun findUrl(text: String): String? {
        Regex("magnet:\\?\\S+").find(text)?.let { return it.value }
        val m = Patterns.WEB_URL.matcher(text)
        while (m.find()) if (m.group().startsWith("http")) return m.group()
        return null
    }

    private fun paste() {
        val clip = getSystemService(ClipboardManager::class.java).primaryClip ?: return
        if (clip.itemCount == 0) return
        val text = clip.getItemAt(0).coerceToText(this).toString()
        input.setText(findUrl(text) ?: text)
    }

    private fun url(): String? {
        val u = input.text.toString().trim()
        val ok = u.startsWith("http://") || u.startsWith("https://") || u.startsWith("magnet:?")
        if (!ok || u.any { it.isWhitespace() }) {
            toast("http・https・magnet のリンクを入れてください")
            return null
        }
        return u
    }

    private fun toServer() {
        val u = url() ?: return
        post("add", JSONObject().put("url", u)) {
            input.setText("")
            toast("サーバーに追加しました")
        }
    }

    private fun toPhone() {
        val u = url() ?: return
        if (u.startsWith("magnet:")) return toast("マグネットリンクはサーバー(NAS)に保存してください")
        input.setText("")
        toast("ファイル名を確認しています…")
        net.execute {
            val name = Net.guessName(u)
            ui.post { enqueue(u, name, CookieManager.getInstance().getCookie(u)) }
        }
    }

    private fun enqueue(u: String, name: String, cookie: String?) {
        if (Net.enqueue(this, u, name, cookie, null, null)) showPhone()
    }

    private fun showPhone() {
        data class Item(val id: Long, val name: String, val status: Int, val done: Long, val total: Long, val reason: Int)
        val items = mutableListOf<Item>()
        dm.query(DownloadManager.Query())?.use { c ->
            fun long(k: String) = c.getLong(c.getColumnIndexOrThrow(k))
            while (c.moveToNext()) items.add(Item(
                long(DownloadManager.COLUMN_ID),
                c.getString(c.getColumnIndexOrThrow(DownloadManager.COLUMN_TITLE)) ?: "",
                long(DownloadManager.COLUMN_STATUS).toInt(),
                long(DownloadManager.COLUMN_BYTES_DOWNLOADED_SO_FAR),
                long(DownloadManager.COLUMN_TOTAL_SIZE_BYTES),
                long(DownloadManager.COLUMN_REASON).toInt(),
            ))
        }
        val key = items.toString()
        if (key == lastPhone && phoneList.childCount > 0) return
        lastPhone = key
        phoneList.removeAllViews()
        if (items.isEmpty()) phoneList.addView(label("なし"))
        val recent = items.sortedByDescending { i -> i.id }.take(30)
        // 完了した分は最新5件だけ出す。ダウンロード中や失敗はいつも出す
        val done = recent.filter { i -> i.status == DownloadManager.STATUS_SUCCESSFUL }
        val hidden = if (allPhone) emptySet() else done.drop(5).map { i -> i.id }.toSet()
        for (it in recent.filter { i -> i.id !in hidden }) {
            val state = when (it.status) {
                DownloadManager.STATUS_SUCCESSFUL -> "完了（Downloadフォルダ）"
                DownloadManager.STATUS_FAILED -> "失敗（コード ${it.reason}）"
                DownloadManager.STATUS_PAUSED -> "待機中（通信が戻ると再開）"
                DownloadManager.STATUS_PENDING -> "開始待ち"
                else -> "ダウンロード中"
            }
            phoneList.addView(label("${it.name}\n$state  ${progress(it.done, it.total)}"))
            if (it.status == DownloadManager.STATUS_SUCCESSFUL) {
                phoneList.addView(row(button("開く") { open(it.id) }))
            } else {
                if (it.status != DownloadManager.STATUS_FAILED) phoneList.addView(bar(it.done, it.total))
                val word = if (it.status == DownloadManager.STATUS_FAILED) "一覧から消す" else "中止"
                phoneList.addView(row(button(word) { dm.remove(it.id); showPhone() }))
            }
        }
        if (done.size > 5) {
            val word = if (allPhone) "閉じる（最新5件だけにする）" else "もっと見る（ほかに${done.size - 5}件）"
            phoneList.addView(row(button(word) { allPhone = !allPhone; lastPhone = ""; showPhone() }))
        }
    }

    private fun open(id: Long) {
        try {
            val uri = dm.getUriForDownloadedFile(id) ?: return toast("ファイルが見つかりません")
            startActivity(Intent(Intent.ACTION_VIEW)
                .setDataAndType(uri, dm.getMimeTypeForDownloadedFile(id) ?: "*/*")
                .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION))
        } catch (e: Exception) {
            toast("開けるアプリがありません。ファイルアプリのDownloadを見てください")
        }
    }

    private fun loadServer() {
        if (loading) return
        loading = true
        val from = base
        net.execute {
            val result = runCatching { Net.request("$from/dl/api/list", null) }
            ui.post {
                loading = false
                result.fold({ showServer(it) }, { e ->
                    lastServer = ""
                    serverList.removeAllViews()
                    serverList.addView(label("つながりません（Tailscaleを確認）\n${e.message}"))
                })
            }
        }
    }

    private fun showServer(json: JSONObject) {
        if (json.toString() == lastServer) return
        lastServer = json.toString()
        serverList.removeAllViews()
        val error = json.optString("error")
        if (error.isNotEmpty()) serverList.addView(label("⚠ $error"))
        val jobs = json.getJSONArray("jobs")
        for (n in 0 until jobs.length()) {
            val j = jobs.getJSONObject(n)
            val gid = j.getString("gid")
            val status = j.getString("status")
            val done = j.getLong("done")
            val total = j.getLong("total")
            val state = when (status) {
                "active" -> if (total == 0L) "相手を探しています" else "ダウンロード中 ${size(j.getLong("speed"))}/秒"
                "waiting" -> "順番待ち"
                "paused" -> "一時停止"
                "error" -> "失敗: ${j.optString("error")}"
                else -> status
            }
            serverList.addView(label("${j.getString("name")}\n$state  ${progress(done, total)}"))
            serverList.addView(bar(done, total))
            val cancel = button(if (status == "error") "一覧から消す" else "中止") {
                confirm("中止しますか？途中のファイルは消えます") { post("cancel", JSONObject().put("gid", gid)) {} }
            }
            serverList.addView(when (status) {
                "paused" -> row(button("再開") { post("resume", JSONObject().put("gid", gid)) {} }, cancel)
                "active", "waiting" -> row(button("一時停止") { post("pause", JSONObject().put("gid", gid)) {} }, cancel)
                else -> row(cancel)
            })
        }
        val files = json.getJSONArray("files")
        if (files.length() > 0) {
            val word = if (showFiles) "NASの完了ファイルを閉じる" else "NASの完了ファイルを表示（${files.length()}件）"
            serverList.addView(row(button(word) {
                showFiles = !showFiles
                lastServer = ""
                showServer(json)
            }))
        }
        for (n in 0 until if (showFiles) files.length() else 0) {
            val f = files.getJSONObject(n)
            val name = f.getString("name")
            serverList.addView(label("$name\n${size(f.getLong("size"))}"))
            serverList.addView(row(button("スマホに取り込む") {
                val u = "$base/dl/api/file?name=" + Uri.encode(name)
                enqueue(u, Net.safeName(name.substringAfterLast('/')), null)
            }))
        }
        if (jobs.length() == 0 && files.length() == 0 && error.isEmpty()) serverList.addView(label("なし"))
        serverList.addView(label("NASの空き ${size(json.optLong("free"))}"))
    }

    private fun post(op: String, body: JSONObject, ok: () -> Unit) {
        val from = base
        net.execute {
            val result = runCatching { Net.request("$from/dl/api/$op", body) }
            ui.post {
                result.fold({ ok(); lastServer = ""; loadServer() }, { toast(it.message ?: "失敗しました") })
            }
        }
    }

    private fun settings() {
        val e = EditText(this).apply { setText(base) }
        AlertDialog.Builder(this).setTitle("サーバーのアドレス").setView(e)
            .setPositiveButton("保存") { _, _ ->
                val v = e.text.toString().trim().trimEnd('/')
                prefs.edit().putString("base", v.ifEmpty { DEFAULT_BASE }).apply()
                lastServer = ""
            }
            .setNegativeButton("やめる", null).show()
    }

    private fun confirm(message: String, ok: () -> Unit) {
        AlertDialog.Builder(this).setMessage(message)
            .setPositiveButton("はい") { _, _ -> ok() }
            .setNegativeButton("いいえ", null).show()
    }

    private fun size(b: Long): String = when {
        b >= 1L shl 30 -> "%.2f GB".format(b / (1L shl 30).toDouble())
        b >= 1L shl 20 -> "%.1f MB".format(b / (1L shl 20).toDouble())
        else -> "%d KB".format(b / 1024)
    }

    private fun progress(done: Long, total: Long) =
        if (total > 0) "${done * 100 / total}%（${size(done)} / ${size(total)}）" else size(done.coerceAtLeast(0))

    private fun dp(v: Int) = (v * resources.displayMetrics.density).toInt()
    private fun toast(s: String) = Toast.makeText(this, s, Toast.LENGTH_LONG).show()
    private fun column() = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
    private fun label(s: String) = TextView(this).apply { text = s; textSize = 14f; setPadding(0, dp(10), 0, dp(2)) }
    private fun title(s: String) = label(s).apply { textSize = 18f; setTextColor(Color.rgb(57, 229, 140)) }

    private fun bar(done: Long, total: Long) =
        ProgressBar(this, null, android.R.attr.progressBarStyleHorizontal).apply {
            max = 1000
            progress = if (total > 0) (done * 1000 / total).toInt() else 0
        }

    private fun button(s: String, onClick: () -> Unit) =
        Button(this).apply { text = s; isAllCaps = false; setOnClickListener { onClick() } }

    private fun row(vararg buttons: Button) = LinearLayout(this).apply {
        for (b in buttons) addView(b, LinearLayout.LayoutParams(0, WRAP_CONTENT, 1f))
        layoutParams = LinearLayout.LayoutParams(MATCH_PARENT, WRAP_CONTENT)
    }
}
