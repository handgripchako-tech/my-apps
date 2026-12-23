package com.chako.rgss

import android.annotation.SuppressLint
import android.app.Activity
import android.app.AlertDialog
import android.os.Bundle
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
import java.io.ByteArrayInputStream
import java.io.File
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
                  if(!tested&&n*1000/(t-start)<20&&sc&&sc.constructor.name==='Scene_Map'){tested=true;try{test();}catch(e){console.log('[probe] 試験失敗 '+e);}}
                  n=0;worst=0;start=t; if(++count>=60)return;
                }
                requestAnimationFrame(f);
              }
              requestAnimationFrame(f);
              // 重いとき: そのまま→効果(フィルタ)無し→さらにマップの絵も無し、を6秒ずつ比べる
              // 重いとき: 効果を1種類ずつ切って速さを比べる（4秒ずつ）
              var tested=false;
              function test(){
                var fsys=Graphics._app.renderer.filter,push=fsys.push,pop=fsys.pop,stack=[],off=null,seen={},frames=0;
                function key(t,fl){return t.constructor.name+':'+fl.map(function(f){var u=Object.keys(f.uniforms||{}).slice(0,3).join('/');return f.constructor.name.length>2?f.constructor.name:'['+u+']';}).join('+');}
                fsys.push=function(t,fl){
                  var k=key(t,fl);seen[k]=(seen[k]||0)+1;
                  if(off==='*'||off===k){stack.push(false);return;}
                  stack.push(true);return push.call(this,t,fl);
                };
                fsys.pop=function(){if(stack.pop()!==false)return pop.call(this);};
                function measure(ms,done){
                  seen={};frames=0;var t0=performance.now(),on=true;
                  (function f(){if(on){frames++;requestAnimationFrame(f);}})();
                  setTimeout(function(){on=false;done(frames*1000/(performance.now()-t0));},ms);
                }
                measure(4000,function(base){
                  var n=Math.max(1,frames),cnt={};
                  Object.keys(seen).forEach(function(k){cnt[k]=seen[k]/n;});
                  var keys=Object.keys(cnt).sort(function(a,b){return cnt[b]-cnt[a];}).slice(0,12),i=0;
                  console.log('[probe] 試験 そのまま fps='+base.toFixed(1)+' 効果'+keys.length+'種');
                  (function next(){
                    if(i>=keys.length){off=null;fsys.push=push;fsys.pop=pop;console.log('[probe] 試験おわり');return;}
                    var k=keys[i++];off=k;
                    measure(4000,function(v){console.log('[probe] 切 '+k+' '+cnt[k].toFixed(0)+'回 fps='+v.toFixed(1));next();});
                  })();
                });
              }
            })();
        """

        fun isMvMz(d: File) = File(d, "index.html").isFile &&
            (File(d, "js/rmmz_core.js").isFile || File(d, "js/rpg_core.js").isFile)

        fun readTitle(d: File): String? = try {
            JSONObject(File(d, "data/System.json").readText().removePrefix("\uFEFF"))
                .optString("gameTitle").ifEmpty { null }
        } catch (e: Exception) {
            null
        }
    }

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
                if (u.host != HOST) return null
                return serve(dir, u.path ?: "/")
            }

            override fun onPageFinished(view: WebView, url: String) {
                view.evaluateJavascript(PROBE, null)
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
        setContentView(root)
        hideBars()
        web.loadUrl("https://$HOST/index.html")
    }

    private fun press(id: Int, down: Boolean) {
        val name = when (id) {
            Native.UP -> "up"
            Native.DOWN -> "down"
            Native.LEFT -> "left"
            Native.RIGHT -> "right"
            Native.A -> "ok"
            Native.B -> "escape"
            else -> "shift"
        }
        web.evaluateJavascript("window.Input&&(Input._currentState['$name']=$down)", null)
    }


    private fun serve(dir: File, path: String): WebResourceResponse {
        val f = File(dir, path.trimStart('/')).canonicalFile
        if (!f.path.startsWith(dir.canonicalPath + File.separator) || !f.isFile) {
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
        if (hasFocus) hideBars()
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
