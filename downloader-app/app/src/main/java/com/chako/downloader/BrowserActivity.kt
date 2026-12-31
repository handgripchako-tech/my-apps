package com.chako.downloader

import android.app.Activity
import android.app.AlertDialog
import android.graphics.Bitmap
import android.net.Uri
import android.os.Bundle
import android.view.KeyEvent
import android.view.ViewGroup.LayoutParams.MATCH_PARENT
import android.view.ViewGroup.LayoutParams.WRAP_CONTENT
import android.view.inputmethod.EditorInfo
import android.webkit.CookieManager
import android.webkit.WebResourceRequest
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.Button
import android.widget.EditText
import android.widget.LinearLayout
import android.widget.Toast
import org.json.JSONObject
import kotlin.concurrent.thread

/** ページのボタンを普通に押して、始まったダウンロードを捕まえるためのブラウザ。 */
class BrowserActivity : Activity() {
    private lateinit var web: WebView
    private lateinit var address: EditText

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        address = EditText(this).apply {
            hint = "URL か 検索する言葉"
            setSingleLine()
            imeOptions = EditorInfo.IME_ACTION_GO
            setSelectAllOnFocus(true)
            setOnEditorActionListener { _, _, _ -> go(text.toString()); true }
        }
        web = WebView(this)
        web.settings.apply {
            javaScriptEnabled = true
            domStorageEnabled = true
            allowFileAccess = false
            allowContentAccess = false
            builtInZoomControls = true
            displayZoomControls = false
            useWideViewPort = true
            loadWithOverviewMode = true
            // 新しいタブで開くリンクも、この画面でそのまま開く（複数ウィンドウは使わない）
            javaScriptCanOpenWindowsAutomatically = true
        }
        web.webViewClient = object : WebViewClient() {
            override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean {
                val scheme = request.url.scheme
                if (scheme == "magnet") {
                    magnet(request.url.toString())
                    return true
                }
                // 他のアプリを呼び出すリンクは開かない
                return !(scheme == "http" || scheme == "https" || scheme == "blob" || scheme == "data")
            }

            override fun onPageStarted(view: WebView, url: String, favicon: Bitmap?) {
                if (!address.hasFocus()) address.setText(url)
            }
        }
        web.setDownloadListener { url, ua, disposition, type, length -> found(url, ua, disposition, type, length) }

        fun button(s: String, onClick: () -> Unit) =
            Button(this).apply { text = s; isAllCaps = false; setOnClickListener { onClick() } }
        val bar = LinearLayout(this).apply {
            for (b in listOf(
                button("◀") { if (web.canGoBack()) web.goBack() },
                button("▶") { if (web.canGoForward()) web.goForward() },
                button("更新") { web.reload() },
                button("ログアウト") { forget() },
                button("閉じる") { finish() },
            )) addView(b, LinearLayout.LayoutParams(0, WRAP_CONTENT, 1f))
        }
        setContentView(LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            fitsSystemWindows = true
            addView(address, LinearLayout.LayoutParams(MATCH_PARENT, WRAP_CONTENT))
            addView(bar)
            addView(web, LinearLayout.LayoutParams(MATCH_PARENT, 0, 1f))
        })
        val first = intent.getStringExtra("url").orEmpty()
        if (first.isNotEmpty()) go(first) else address.requestFocus()
    }

    override fun onKeyDown(keyCode: Int, event: KeyEvent): Boolean {
        if (keyCode == KeyEvent.KEYCODE_BACK && web.canGoBack()) {
            web.goBack()
            return true
        }
        return super.onKeyDown(keyCode, event)
    }

    override fun onDestroy() {
        web.destroy()
        super.onDestroy()
    }

    private fun go(text: String) {
        val t = text.trim()
        if (t.isEmpty()) return
        val url = when {
            t.startsWith("http://") || t.startsWith("https://") -> t
            t.contains('.') && t.none { it.isWhitespace() } -> "https://$t"
            else -> "https://www.google.com/search?q=" + Uri.encode(t)
        }
        address.clearFocus()
        web.loadUrl(url)
    }

    private fun forget() {
        AlertDialog.Builder(this).setMessage("このブラウザのログイン情報(Cookie)を消しますか？")
            .setPositiveButton("消す") { _, _ ->
                CookieManager.getInstance().removeAllCookies(null)
                web.clearCache(true)
                Toast.makeText(this, "消しました", Toast.LENGTH_SHORT).show()
            }
            .setNegativeButton("やめる", null).show()
    }

    private fun magnet(url: String) {
        AlertDialog.Builder(this).setTitle("torrent")
            .setMessage("マグネットリンクをサーバー(NAS)で落としますか？\n（自宅のIPアドレスは相手に見えます）")
            .setPositiveButton("落とす") { _, _ -> toServer(url, null, null, null) }
            .setNegativeButton("やめる", null)
            .show()
    }

    private fun found(url: String, ua: String?, disposition: String?, type: String?, length: Long) {
        if (!url.startsWith("http://") && !url.startsWith("https://")) {
            Toast.makeText(this, "この形式（${url.substringBefore(':')}:）にはまだ対応していません", Toast.LENGTH_LONG).show()
            return
        }
        val name = Net.fileName(url, disposition, type)
        val size = if (length > 0) "\n%.1f MB".format(length / 1048576.0) else ""
        val cookie = CookieManager.getInstance().getCookie(url)
        val referer = web.url?.takeIf { it.startsWith("http") }
        AlertDialog.Builder(this).setTitle("ダウンロード").setMessage("$name$size\nどこに保存しますか？")
            .setPositiveButton("サーバー(NAS)") { _, _ -> toServer(url, cookie, referer, ua) }
            .setNegativeButton("スマホ") { _, _ -> Net.enqueue(this, url, name, cookie, referer, ua) }
            .setNeutralButton("やめる", null)
            .show()
    }

    private fun toServer(url: String, cookie: String?, referer: String?, ua: String?) {
        val base = getSharedPreferences("dl", MODE_PRIVATE).getString("base", DEFAULT_BASE)!!
        val body = JSONObject().put("url", url)
        if (!cookie.isNullOrEmpty()) body.put("cookie", cookie)
        if (!referer.isNullOrEmpty()) body.put("referer", referer)
        if (!ua.isNullOrEmpty()) body.put("ua", ua)
        val app = applicationContext
        thread {
            val result = runCatching { Net.request("$base/dl/api/add", body) }
            runOnUiThread {
                val message = result.fold({ "サーバーに追加しました" }, { it.message ?: "失敗しました" })
                Toast.makeText(app, message, Toast.LENGTH_LONG).show()
            }
        }
    }
}
