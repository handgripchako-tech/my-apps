package com.chako.rgss

import android.annotation.SuppressLint
import android.app.Activity
import android.app.AlertDialog
import android.graphics.Color
import android.os.Bundle
import android.util.Base64
import android.view.Gravity
import android.view.WindowInsets
import android.view.WindowInsetsController
import android.view.WindowManager
import android.webkit.ConsoleMessage
import android.webkit.WebChromeClient
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.TextView
import java.io.ByteArrayInputStream
import java.io.File
import java.io.SequenceInputStream
import java.security.MessageDigest
import org.json.JSONObject

/** ツクールMV/MZ。ゲームのフォルダを https://game.local/ として WebView に見せる */
class MvActivity : Activity() {

    private lateinit var web: WebView
    private var logged = 0

    companion object {
        private const val HOST = "game.local"

        // 重いときの原因調べ用。描画の方式と、5秒ごとの速さを2分間だけ記録する
        private val PROBE = """
            (function(){
              var g=document.createElement('canvas').getContext('webgl'),r='webgl無し';
              if(g){var x=g.getExtension('WEBGL_debug_renderer_info');r=x?g.getParameter(x.UNMASKED_RENDERER_WEBGL):g.getParameter(g.RENDERER);}
              console.log('[probe] 描画: '+r+' 画面 '+innerWidth+'x'+innerHeight+' 倍率 '+devicePixelRatio);
              var n=0,worst=0,last=performance.now(),start=last,count=0;
              function f(t){
                n++; if(t-last>worst)worst=t-last; last=t;
                if(t-start>=5000){
                  var sc=window.SceneManager&&SceneManager._scene;
                  console.log('[probe] fps='+(n*1000/(t-start)).toFixed(1)+' 最長='+worst.toFixed(0)+'ms 場面='+(sc?sc.constructor.name:'?'));
                  n=0;worst=0;start=t; if(++count>=60)return;
                }
                requestAnimationFrame(f);
              }
              requestAnimationFrame(f);
              // 軽量化: 1枚に5種類以上重ねた効果（色ずれ・ぼかし・にじみ等）は、WebView では極端に重いので掛けない
              var lt=setInterval(function(){
                var app=window.Graphics&&Graphics._app;if(!app||!app.renderer||!app.renderer.filter)return;clearInterval(lt);
                var fsys=app.renderer.filter,push=fsys.push,pop=fsys.pop,stack=[],told=false;
                fsys.push=function(t,fl){
                  if(fl.length>=5){stack.push(false);if(!told){told=true;console.log('[probe] 重ね掛けの効果を切った '+fl.length+'種');}return;}
                  stack.push(true);return push.call(this,t,fl);
                };
                fsys.pop=function(){if(stack.pop()!==false)return pop.call(this);};
              },200);
              // 画面が真っ暗のまま進まない対策: MV/MZ はページにフォーカスが無いと場面の更新を飛ばすので、
              // 常に「操作中」とみなす（裏に回ったときは WebView.onPause で止まる）
              var ft=setInterval(function(){
                var sm=window.SceneManager;if(!sm||!sm.isGameActive)return;clearInterval(ft);
                var orig=sm.isGameActive,told=false;
                sm.isGameActive=function(){
                  if(!told&&!orig.call(this)){told=true;console.log('[probe] フォーカス無しを検出。更新は止めずに続ける');}
                  return true;
                };
              },100);
              // 念のため: 描画の繰り返しが止まっていたら動かし直す（エラー画面のときは触らない）
              var errorShown=function(){var G=window.Graphics;return !!(G&&(G._errorShowed||(G._errorPrinter&&G._errorPrinter.innerHTML)));};
              var restarted=0;
              setInterval(function(){
                var app=window.Graphics&&Graphics._app;
                if(!app||!app.ticker||app.ticker.started||errorShown()||restarted>=3)return;
                restarted++;app.start();console.log('[probe] 止まっていた更新を再開 '+restarted+'回目');
              },3000);
              // MV: ゲーム画面がはみ出さないように、縦横の小さい方の倍率に合わせる（下が見切れるゲーム対策）
              var told2=false;
              setInterval(function(){
                var G=window.Graphics;
                if(!G||!G._canvas||!G._updateAllElements||!window.Utils||Utils.RPGMAKER_NAME!=='MV')return;
                var r=G._canvas.getBoundingClientRect();
                var over=r.bottom>innerHeight+2||r.right>innerWidth+2||r.top<-2||r.left<-2;
                if(G.__chakoFit&&!over)return;
                if(!told2){told2=true;console.log('[probe] 画面合わせ 前 '+G._width+'x'+G._height+' 表示 '+Math.round(r.width)+'x'+Math.round(r.height)+' 窓 '+innerWidth+'x'+innerHeight);}
                G.__chakoFit=true;
                G._updateRealScale=function(){this._realScale=Math.min(innerWidth/this._width,innerHeight/this._height);};
                G._centerElement=function(e){
                  var st=e.style;st.position='absolute';st.margin='auto';st.top=st.left=st.right=st.bottom='0';
                  st.width=(e.width*this._realScale)+'px';st.height=(e.height*this._realScale)+'px';
                };
                G._updateAllElements();
              },500);
            })();
        """

        /** ゲーム側のスマホ用ボタンの画像。こちらのボタンと二重になるので、透明な画像に差し替える */
        private val GAME_BUTTONS = setOf("img/system/dirpad.png", "img/system/actionbutton.png", "img/system/cancelbutton.png")
        private const val CLEAR_PNG = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII="

        fun isMvMz(d: File) = File(d, "index.html").isFile &&
            (File(d, "js/rmmz_core.js").isFile || File(d, "js/rpg_core.js").isFile)

        fun readTitle(d: File): String? = try {
            JSONObject(File(d, "data/System.json").readText().removePrefix("\uFEFF"))
                .optString("gameTitle").ifEmpty { null }
        } catch (e: Exception) {
            null
        }
    }

    private var host = HOST

    @SuppressLint("SetJavaScriptEnabled")
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        Paths.init(this)
        Paths.ensure()
        val dir = intent.getStringExtra("dir")?.let { File(it) }
        if (dir == null || !isMvMz(dir)) {
            finish()
            return
        }
        // MV はセーブの名前がどのゲームも同じ（"RPG File1" など）なので、ゲームごとに置き場（ホスト名）を分ける。
        // MZ はゲームごとの番号が名前に入るので、今までの置き場のまま（今あるセーブを残す）
        host = if (File(dir, "js/rpg_core.js").isFile) mvHost(dir) else HOST
        log("=== MV/MZ 起動: ${dir.path}", reset = true)
        log("[probe] アプリ版 " + packageManager.getPackageInfo(packageName, 0).versionName)

        web = WebView(this)
        web.setBackgroundColor(0xFF000000.toInt())
        web.settings.apply {
            javaScriptEnabled = true
            domStorageEnabled = true   // セーブ
            databaseEnabled = true
            mediaPlaybackRequiresUserGesture = false
        }
        web.webViewClient = object : WebViewClient() {
            override fun shouldInterceptRequest(view: WebView, request: WebResourceRequest): WebResourceResponse? {
                val u = request.url
                if (u.host != host) return null
                return serve(dir, u.path ?: "/")
            }

            override fun onPageFinished(view: WebView, url: String) {
                view.requestFocus()
                view.evaluateJavascript(PROBE, null)
                for (js in listOf("chako_cheat_mz.js", "chako_nav_mz.js")) {
                    view.evaluateJavascript(assets.open(js).bufferedReader().use { it.readText() }, null)
                }
            }
        }
        web.webChromeClient = object : WebChromeClient() {
            override fun onConsoleMessage(m: ConsoleMessage): Boolean {
                if (m.message().startsWith("[probe]")) log(m.message())
                else if (m.messageLevel() == ConsoleMessage.MessageLevel.ERROR)
                    log("${m.message()} (${m.sourceId().substringAfterLast('/')}:${m.lineNumber()})")
                return true
            }
        }

        val root = FrameLayout(this)
        root.addView(web, FrameLayout.LayoutParams(-1, -1))
        root.addView(PadView(this, passThrough = true) { id, down -> press(id, down) },
            FrameLayout.LayoutParams(-1, -1))
        val dp = resources.displayMetrics.density
        fun topButton(label: String, js: String) = TextView(this).apply {
            text = label
            textSize = 13f
            setTextColor(Color.argb(220, 255, 255, 255))
            setBackgroundColor(Color.argb(90, 0, 0, 0))
            setPadding((12 * dp).toInt(), (6 * dp).toInt(), (12 * dp).toInt(), (6 * dp).toInt())
            setOnClickListener { web.evaluateJavascript(js, null) }
        }
        val top = LinearLayout(this)
        for ((label, js) in listOf(
            "移動" to "window.ChakoCheat&&ChakoCheat.close();window.ChakoNav&&ChakoNav.toggle()",
            "チート" to "window.ChakoNav&&ChakoNav.close();window.ChakoCheat&&ChakoCheat.toggle()",
        )) {
            top.addView(topButton(label, js), LinearLayout.LayoutParams(-2, -2).apply { marginStart = (6 * dp).toInt() })
        }
        root.addView(top, FrameLayout.LayoutParams(-2, -2, Gravity.TOP or Gravity.END).apply {
            setMargins(0, (8 * dp).toInt(), (8 * dp).toInt(), 0)
        })
        setContentView(root)
        web.isFocusableInTouchMode = true
        web.requestFocus()
        hideBars()
        web.loadUrl("https://$host/index.html")
    }

    /** ゲーム名（無ければフォルダ名）から決めるので、フォルダを移してもセーブは残る */
    private fun mvHost(dir: File): String {
        val folder = if (dir.name.equals("www", true)) dir.parentFile?.name ?: dir.name else dir.name
        val key = readTitle(dir) ?: folder
        val h = MessageDigest.getInstance("SHA-1").digest(key.toByteArray())
        return "mv-" + h.take(8).joinToString("") { "%02x".format(it) } + "." + HOST
    }

    private fun press(id: Int, down: Boolean) {
        if (id == PadView.AUTO) {
            if (down) web.evaluateJavascript("window.ChakoCheat&&ChakoCheat.auto()", null)
            return
        }
        val name = when (id) {
            Native.UP -> "up"
            Native.DOWN -> "down"
            Native.LEFT -> "left"
            Native.RIGHT -> "right"
            Native.A -> "ok"
            Native.B -> "escape"
            PadView.PAGE_UP -> "pageup"
            PadView.PAGE_DOWN -> "pagedown"
            else -> "shift"
        }
        web.evaluateJavascript("window.Input&&(Input._currentState['$name']=$down)", null)
    }


    private fun serve(dir: File, path: String): WebResourceResponse {
        val f = File(dir, path.trimStart('/')).canonicalFile
        if (path.trimStart('/').lowercase() in GAME_BUTTONS) {
            val b = Base64.decode(CLEAR_PNG, Base64.DEFAULT)
            return WebResourceResponse("image/png", null, 200, "OK",
                mapOf("Content-Length" to b.size.toString()), ByteArrayInputStream(b))
        }
        val inside = f.path.startsWith(dir.canonicalPath + File.separator)
        if (inside && !f.isFile && f.extension.equals("png", true)) decryptedPng(f)?.let { return it }
        if (!inside || !f.isFile) {
            log("無いファイル: $path")
            return WebResourceResponse("text/plain", "utf-8", 404, "Not Found", emptyMap(), ByteArrayInputStream(ByteArray(0)))
        }
        val mime = when (f.extension.lowercase()) {
            "html" -> "text/html"
            "js" -> "application/javascript"
            "json" -> "application/json"
            "css" -> "text/css"
            "csv", "tsv", "txt" -> "text/plain"
            "wasm" -> "application/wasm"
            "png", "png_" -> "image/png"
            "jpg", "jpeg" -> "image/jpeg"
            "ogg", "ogg_" -> "audio/ogg"
            "m4a" -> "audio/mp4"
            "webm" -> "video/webm"
            "mp4" -> "video/mp4"
            "ttf" -> "font/ttf"
            "otf" -> "font/otf"
            "woff" -> "font/woff"
            else -> "application/octet-stream"
        }
        val text = mime.startsWith("text/") || mime.endsWith("json") || mime.endsWith("javascript")
        val headers = mutableMapOf("Content-Length" to f.length().toString())
        // どの処理が重いかを調べる（JS Self-Profiling）ための許可
        if (mime == "text/html") headers["Document-Policy"] = "js-profiling"
        return WebResourceResponse(mime, if (text) "utf-8" else null, 200, "OK", headers, f.inputStream())
    }

    /**
     * 暗号化された画像（MV は .rpgmvp、MZ は .png_）を、普通の png として返す。
     * プラグインが .png を直接読みに来るゲーム向け。暗号化されているのは png の先頭16バイトだけで、
     * そこはどの png でも同じ中身なので、鍵が無くても戻せる。
     */
    private fun decryptedPng(png: File): WebResourceResponse? {
        val enc = listOf(File(png.parentFile, png.nameWithoutExtension + ".rpgmvp"), File(png.path + "_"))
            .firstOrNull { it.isFile && it.length() > 32 } ?: return null
        val rest = enc.inputStream().also { s ->
            var n = 32L  // 目印16バイト + 暗号化された16バイト
            while (n > 0) { val k = s.skip(n); if (k <= 0) break; n -= k }
        }
        val head = intArrayOf(0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 0x0D, 0x49, 0x48, 0x44, 0x52)
            .map { it.toByte() }.toByteArray()
        val headers = mapOf("Content-Length" to (enc.length() - 16).toString())
        return WebResourceResponse("image/png", null, 200, "OK", headers,
            SequenceInputStream(ByteArrayInputStream(head), rest))
    }

    @Synchronized
    private fun log(s: String, reset: Boolean = false) {
        try {
            if (reset) Paths.log.writeText(s + "\n")
            else if (logged++ < 200) Paths.log.appendText(s + "\n")
        } catch (_: Exception) {}
    }

    private fun hideBars() {
        window.insetsController?.let {
            it.hide(WindowInsets.Type.systemBars())
            it.systemBarsBehavior = WindowInsetsController.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
        }
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus) {
            hideBars()
            if (::web.isInitialized) web.requestFocus()
        }
    }

    override fun onPause() {
        super.onPause()
        if (::web.isInitialized) web.onPause()
    }

    override fun onResume() {
        super.onResume()
        if (::web.isInitialized) web.onResume()
    }

    @Deprecated("Deprecated in Java")
    override fun onBackPressed() {
        AlertDialog.Builder(this)
            .setMessage("ゲームを終了しますか？（セーブしていない分は消えます）")
            .setPositiveButton("終了") { _, _ -> finishAndRemoveTask() }
            .setNegativeButton("続ける", null)
            .show()
    }
}
