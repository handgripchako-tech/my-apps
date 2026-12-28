package com.chako.himekoi_app

import android.annotation.SuppressLint
import android.app.Activity
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Color
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.provider.Settings
import android.view.View
import android.view.WindowInsets
import android.view.WindowInsetsController
import android.view.WindowManager
import android.webkit.JavascriptInterface
import android.webkit.MimeTypeMap
import android.webkit.WebChromeClient
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.FrameLayout
import android.widget.Toast
import java.io.ByteArrayInputStream
import java.io.File
import java.io.InputStream
import java.io.RandomAccessFile

/**
 * 姫恋（VN Maker / NW.js 製）をスマホ単体で動かす WebView アプリ。
 * ゲームのファイルは /storage/emulated/0/himekoi に置く（index.html がある場所）。
 * 仮の住所 https://himekoi.local/ へのアクセスを、そのフォルダの中身で返す（ネット接続なし）。
 * 動画・音声の途中再生（Range）にも対応。
 */
class MainActivity : Activity() {
    private lateinit var web: WebView
    private lateinit var root: FrameLayout
    private var customView: View? = null
    private var customCb: WebChromeClient.CustomViewCallback? = null
    private var lastBack = 0L
    private var started = false

    private val host = "himekoi.local"
    // himekoi が無ければ、Winlator で遊んでいるフォルダをそのまま使う
    private val gameDir: File by lazy {
        val sd = Environment.getExternalStorageDirectory()
        listOf(File(sd, "himekoi"), File(sd, "Download/姫恋~縛羽の欠片~ 日本語版"))
            .let { l -> l.firstOrNull { File(it, "index.html").isFile } ?: l[0] }
    }

    @SuppressLint("SetJavaScriptEnabled")
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        if (Build.VERSION.SDK_INT >= 28) {
            val lp = window.attributes
            lp.layoutInDisplayCutoutMode =
                WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES
            window.attributes = lp
        }

        root = FrameLayout(this)
        root.setBackgroundColor(Color.BLACK)

        web = WebView(this)
        web.setBackgroundColor(Color.BLACK)
        web.overScrollMode = View.OVER_SCROLL_NEVER
        val s = web.settings
        s.javaScriptEnabled = true
        // スマホと判定されると設定画面などが簡易版になるので、PC の Chrome と名乗る
        s.userAgentString = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) " +
            "AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130.0.0.0 Safari/537.36"
        s.domStorageEnabled = true
        s.allowFileAccess = false
        s.allowContentAccess = false
        s.mediaPlaybackRequiresUserGesture = false
        web.addJavascriptInterface(object {
            @JavascriptInterface
            fun exit() {
                runOnUiThread { finishAndRemoveTask() }
            }

            // セーブはファイルに置く（localStorage は約500万文字で一杯になる）
            @JavascriptInterface
            fun load(name: String): String? {
                if (File(saveDir, "$name.del").exists()) return null
                val f = File(saveDir, "$name.vndata")
                // まだ無ければ、ゲームのフォルダにある Winlator のセーブを読む（書き換えない）
                val src = if (f.isFile) f else File(gameDir, "$name.vndata")
                return try {
                    if (src.isFile) src.readText() else null
                } catch (e: Exception) {
                    errorLog("読込失敗 $name $e")
                    null
                }
            }

            @JavascriptInterface
            fun save(name: String, value: String): Boolean = try {
                saveDir.mkdirs()
                val tmp = File(saveDir, "$name.part")
                tmp.writeText(value)
                File(saveDir, "$name.del").delete()
                val ok = tmp.renameTo(File(saveDir, "$name.vndata"))
                errorLog("保存 $name ${value.length}文字 ${if (ok) "OK" else "失敗"}")
                ok
            } catch (e: Exception) {
                errorLog("保存失敗 $name $e")
                false
            }

            @JavascriptInterface
            fun del(name: String) {
                try {
                    saveDir.mkdirs()
                    File(saveDir, "$name.vndata").delete()
                    File(saveDir, "$name.del").createNewFile()
                } catch (e: Exception) {
                    errorLog("削除失敗 $name $e")
                }
            }
        }, "HimekoiApp")
        web.webViewClient = object : WebViewClient() {
            override fun shouldInterceptRequest(
                view: WebView?,
                request: WebResourceRequest?
            ): WebResourceResponse? {
                val req = request ?: return null
                if (req.url.host != host) return null
                return serve(req)
            }
        }
        web.webChromeClient = object : WebChromeClient() {
            // ゲーム内のエラーを Download/himekoi-log.txt に残す（不具合の調査用）
            override fun onConsoleMessage(m: android.webkit.ConsoleMessage): Boolean {
                if (m.messageLevel() == android.webkit.ConsoleMessage.MessageLevel.ERROR &&
                    !m.message().contains("preventDefault") && !m.message().contains("touchend"))
                    errorLog("${m.sourceId().substringAfterLast('/')}:${m.lineNumber()} ${m.message().take(300)}")
                return false
            }
            override fun onShowCustomView(view: View?, cb: CustomViewCallback?) {
                if (customView != null || view == null) {
                    cb?.onCustomViewHidden()
                    return
                }
                customView = view
                customCb = cb
                web.visibility = View.GONE
                root.addView(
                    view,
                    FrameLayout.LayoutParams(
                        FrameLayout.LayoutParams.MATCH_PARENT,
                        FrameLayout.LayoutParams.MATCH_PARENT
                    )
                )
            }

            override fun onHideCustomView() {
                hideCustom()
            }
        }
        root.addView(
            web,
            FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.MATCH_PARENT,
                FrameLayout.LayoutParams.MATCH_PARENT
            )
        )
        setContentView(root)
    }

    private fun hasAccess(): Boolean {
        if (Build.VERSION.SDK_INT >= 30) return Environment.isExternalStorageManager()
        if (Build.VERSION.SDK_INT >= 23) {
            return checkSelfPermission(android.Manifest.permission.READ_EXTERNAL_STORAGE) ==
                PackageManager.PERMISSION_GRANTED
        }
        return true
    }

    private fun askAccess() {
        Toast.makeText(this, "ゲームのファイルを読むため、「すべてのファイルへのアクセス」を許可してください", Toast.LENGTH_LONG).show()
        if (Build.VERSION.SDK_INT >= 30) {
            try {
                val i = Intent(
                    Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION,
                    Uri.parse("package:$packageName")
                )
                startActivity(i)
            } catch (e: Exception) {
                startActivity(Intent(Settings.ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION))
            }
        } else if (Build.VERSION.SDK_INT >= 23) {
            requestPermissions(arrayOf(android.Manifest.permission.READ_EXTERNAL_STORAGE), 2001)
        }
    }

    private val saveDir: File
        get() = File(Environment.getExternalStorageDirectory(), "ChakoSaves/himekoi")

    private fun errorLog(line: String) {
        try {
            val f = File(Environment.getExternalStorageDirectory(), "Download/himekoi-log.txt")
            if (f.length() < 100_000) f.appendText("${java.util.Date()} $line\n")
        } catch (_: Exception) {
        }
    }

    private fun startGame() {
        if (started) return
        if (!File(gameDir, "index.html").exists()) {
            web.loadDataWithBaseURL(
                null,
                "<html><body style='background:#000;color:#fff;font-size:20px;padding:24px'>" +
                    "ゲームのデータが見つかりません。<br><br>" +
                    "${gameDir.absolutePath} の中に、index.html・data・resources などを置いてください。" +
                    "</body></html>",
                "text/html", "utf-8", null
            )
            return
        }
        started = true
        errorLog("起動")
        web.loadUrl("https://$host/index.html")
    }

    private fun notFound(): WebResourceResponse =
        WebResourceResponse(
            "text/plain", "utf-8", 404, "Not Found",
            mapOf("Access-Control-Allow-Origin" to "*"),
            ByteArrayInputStream(ByteArray(0))
        )

    private fun mimeOf(f: File): String {
        val ext = f.extension.lowercase()
        return when (ext) {
            "html", "htm" -> "text/html"
            "js", "mjs" -> "text/javascript"
            "json" -> "application/json"
            "css" -> "text/css"
            "wasm" -> "application/wasm"
            "webm" -> "video/webm"
            "mp4", "m4v" -> "video/mp4"
            "ogg", "oga" -> "audio/ogg"
            "ogv" -> "video/ogg"
            "m4a" -> "audio/mp4"
            "mp3" -> "audio/mpeg"
            "wav" -> "audio/wav"
            "png" -> "image/png"
            "jpg", "jpeg" -> "image/jpeg"
            "gif" -> "image/gif"
            "webp" -> "image/webp"
            "svg" -> "image/svg+xml"
            "ttf" -> "font/ttf"
            "otf" -> "font/otf"
            "woff" -> "font/woff"
            "woff2" -> "font/woff2"
            "vndata", "txt" -> "text/plain"
            else -> MimeTypeMap.getSingleton().getMimeTypeFromExtension(ext)
                ?: "application/octet-stream"
        }
    }

    private fun serve(req: WebResourceRequest): WebResourceResponse {
        var path = Uri.decode(req.url.path ?: "/")
        if (path == "/" || path.isEmpty()) path = "/index.html"
        val f = File(gameDir, path.trimStart('/'))
        try {
            if (!f.canonicalPath.startsWith(gameDir.canonicalPath + File.separator)) return notFound()
        } catch (e: Exception) {
            return notFound()
        }
        if (!f.isFile) return notFound()

        val total = f.length()
        val mime = mimeOf(f)
        val headers = HashMap<String, String>()
        headers["Access-Control-Allow-Origin"] = "*"
        headers["Accept-Ranges"] = "bytes"

        // 画面の最初にセーブ先の差し替えを仕込む
        if (path == "/index.html") {
            val src = String(f.readBytes(), Charsets.UTF_8)
            val bytes = src.replaceFirst(Regex("(?i)<head[^>]*>"), "$0<script>" + Regex.escapeReplacement(PROBE) + "</script>")
                .toByteArray(Charsets.UTF_8)
            headers["Content-Length"] = bytes.size.toString()
            return WebResourceResponse(mime, "utf-8", 200, "OK", headers, ByteArrayInputStream(bytes))
        }

        // EXIT（ゲームの終了命令）でアプリを閉じるため、エンジンの終了処理に呼び出しを足す
        if (path == "/data/ENGINE.js") {
            val src = String(f.readBytes(), Charsets.ISO_8859_1)
            val patched = src.replace(
                "null!=this.onExit?this.onExit():void 0",
                "null!=this.onExit?this.onExit():(window.HimekoiApp?window.HimekoiApp.exit():void 0)"
            )
            val bytes = patched.toByteArray(Charsets.ISO_8859_1)
            headers["Content-Length"] = bytes.size.toString()
            return WebResourceResponse(mime, null, 200, "OK", headers, ByteArrayInputStream(bytes))
        }

        val range = req.requestHeaders?.entries
            ?.firstOrNull { it.key.equals("Range", ignoreCase = true) }?.value
        var start = 0L
        var end = total - 1
        var partial = false
        if (range != null && range.startsWith("bytes=") && total > 0) {
            val spec = range.removePrefix("bytes=").substringBefore(",").trim()
            val a = spec.substringBefore("-")
            val b = spec.substringAfter("-", "")
            try {
                if (a.isEmpty()) {
                    // 末尾から n バイト
                    val n = b.toLong()
                    start = maxOf(0L, total - n)
                } else {
                    start = a.toLong()
                    if (b.isNotEmpty()) end = minOf(b.toLong(), total - 1)
                }
                if (start in 0..end) partial = true else {
                    start = 0L
                    end = total - 1
                }
            } catch (e: Exception) {
                start = 0L
                end = total - 1
            }
        }
        val len = if (total == 0L) 0L else end - start + 1
        headers["Content-Length"] = len.toString()
        return if (partial) {
            headers["Content-Range"] = "bytes $start-$end/$total"
            WebResourceResponse(mime, null, 206, "Partial Content", headers, RangeStream(f, start, len))
        } else {
            WebResourceResponse(mime, null, 200, "OK", headers, RangeStream(f, 0L, len))
        }
    }

    private class RangeStream(file: File, start: Long, private var remaining: Long) : InputStream() {
        private val raf = RandomAccessFile(file, "r")

        init {
            raf.seek(start)
        }

        override fun read(): Int {
            if (remaining <= 0) return -1
            val b = raf.read()
            if (b >= 0) remaining--
            return b
        }

        override fun read(b: ByteArray, off: Int, len: Int): Int {
            if (remaining <= 0) return -1
            val n = raf.read(b, off, minOf(len.toLong(), remaining).toInt())
            if (n > 0) remaining -= n.toLong()
            return n
        }

        override fun available(): Int = minOf(remaining, Int.MAX_VALUE.toLong()).toInt()

        override fun close() {
            try {
                raf.close()
            } catch (e: Exception) {
            }
        }
    }

    private fun hideCustom() {
        val v = customView ?: return
        root.removeView(v)
        customView = null
        web.visibility = View.VISIBLE
        customCb?.onCustomViewHidden()
        customCb = null
    }

    @Suppress("DEPRECATION")
    private fun immersive() {
        if (Build.VERSION.SDK_INT >= 30) {
            window.setDecorFitsSystemWindows(false)
            window.insetsController?.let {
                it.hide(WindowInsets.Type.systemBars())
                it.systemBarsBehavior =
                    WindowInsetsController.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
            }
        } else {
            window.decorView.systemUiVisibility = (View.SYSTEM_UI_FLAG_LAYOUT_STABLE
                or View.SYSTEM_UI_FLAG_LAYOUT_HIDE_NAVIGATION
                or View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN
                or View.SYSTEM_UI_FLAG_HIDE_NAVIGATION
                or View.SYSTEM_UI_FLAG_FULLSCREEN
                or View.SYSTEM_UI_FLAG_IMMERSIVE_STICKY)
        }
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus) immersive()
    }

    override fun onPause() {
        super.onPause()
        web.onPause()
    }

    override fun onResume() {
        super.onResume()
        web.onResume()
        if (!started) {
            if (hasAccess()) startGame() else askAccess()
        }
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == 2001 && hasAccess()) startGame()
    }

    @Suppress("DEPRECATION")
    override fun onBackPressed() {
        if (customView != null) {
            hideCustom()
            return
        }
        val now = System.currentTimeMillis()
        if (now - lastBack < 2000) {
            super.onBackPressed()
        } else {
            lastBack = now
            Toast.makeText(this, "もう一度押すと終了します", Toast.LENGTH_SHORT).show()
        }
    }

    companion object {
        // ゲームの localStorage のうち、セーブ類（長い ID_名前）だけをファイルに回す
        private const val PROBE = """
(function(){
  var real=window.localStorage, app=window.HimekoiApp;
  if(!real||!app) return;
  var name=function(k){var m=/^[0-9A-F]{30,}_([A-Za-z0-9_]+)/.exec(String(k)); return m&&m[0]===String(k)?m[1]:null};
  var api={
    getItem:function(k){
      var n=name(k); if(!n) return real.getItem(k);
      var v=app.load(n); if(v!==null&&v!==undefined) return v;
      return real.getItem(k);
    },
    setItem:function(k,v){
      var n=name(k); if(!n) return real.setItem(k,v);
      if(!app.save(n,String(v))) throw new Error('save failed '+n);
      real.removeItem(k);
    },
    removeItem:function(k){var n=name(k); if(n) app.del(n); real.removeItem(k)},
    clear:function(){real.clear()},
    key:function(i){return real.key(i)}
  };
  var proxy=new Proxy(api,{
    get:function(t,p){
      if(p==='length') return real.length;
      if(p in t) return t[p];
      if(typeof p!=='string') return undefined;
      var v=t.getItem(p); return v===null?undefined:v;
    },
    set:function(t,p,v){t.setItem(p,v); return true},
    has:function(t,p){return p in t||t.getItem(p)!==null},
    deleteProperty:function(t,p){t.removeItem(p); return true},
    ownKeys:function(){return Object.keys(real)},
    getOwnPropertyDescriptor:function(t,p){
      var v=t.getItem(p);
      return v===null?undefined:{value:v,writable:true,enumerable:true,configurable:true};
    }
  });
  Object.defineProperty(window,'localStorage',{configurable:true,get:function(){return proxy}});
})();
"""
    }
}
