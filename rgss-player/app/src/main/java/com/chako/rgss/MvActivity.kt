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
                  if(!tested&&n*1000/(t-start)<20&&sc&&sc.constructor.name==='Scene_Map'){tested=true;try{test(sc);}catch(e){console.log('[probe] 試験失敗 '+e);}}
                  n=0;worst=0;start=t; if(++count>=60)return;
                }
                requestAnimationFrame(f);
              }
              requestAnimationFrame(f);
              // 重いとき: そのまま→効果(フィルタ)無し→さらにマップの絵も無し、を6秒ずつ比べる
              // 軽量化: 映り込み（キャラ1体ごとに効果が掛かり、WebView ではとても重い）は描かない
              var lt=setInterval(function(){
                var R=window.Sprite_ReflectionCharacter;if(!R)return;clearInterval(lt);
                var u=R.prototype.update;
                R.prototype.update=function(){u.apply(this,arguments);this.renderable=false;};
                console.log('[probe] 映り込みを切った');
              },200);
              var tested=false;
              function test(sc){
                fx(sc);
                var rd=Graphics._app.renderer,gl=rd.gl,up=0,calls=0,frames=0;
                function px(a){var s=a[a.length-1];if(s&&s.width)return s.width*s.height;return typeof a[3]==='number'&&typeof a[4]==='number'&&a.length>7?a[3]*a[4]:0;}
                var t2=gl.texImage2D,ts=gl.texSubImage2D;
                gl.texImage2D=function(){up+=px(arguments);calls++;return t2.apply(this,arguments);};
                gl.texSubImage2D=function(){up+=px(arguments);calls++;return ts.apply(this,arguments);};
                var push=rd.filter.push,pop=rd.filter.pop;
                function step(name,next){
                  up=0;calls=0;frames=0;var t0=performance.now(),on=true;
                  (function f(){if(on){frames++;requestAnimationFrame(f);}})();
                  setTimeout(function(){on=false;var sec=(performance.now()-t0)/1000,n=Math.max(1,frames);
                    console.log('[probe] 試験 '+name+': fps='+(frames/sec).toFixed(1)+' 画像転送 '+(calls/n).toFixed(1)+'回 '+(up*4/1048576/n).toFixed(1)+'MB/コマ');next();},6000);
                }
                step('そのまま',function(){
                  rd.filter.push=function(){};rd.filter.pop=function(){};
                  step('効果無し',function(){
                    var sp=SceneManager._scene._spriteset;if(sp)sp.renderable=false;
                    step('効果と絵無し',function(){
                      if(sp)sp.renderable=true;rd.filter.push=push;rd.filter.pop=pop;gl.texImage2D=t2;gl.texSubImage2D=ts;
                      console.log('[probe] 試験おわり');
                    });
                  });
                });
              }
              function fx(sc){
                var c={},total=0;
                (function walk(o,path){
                  if(!o||!o.visible)return; total++;
                  (o.filters||[]).forEach(function(q){if(q&&q.enabled!==false){var k=q.constructor.name+'@'+o.constructor.name;c[k]=(c[k]||0)+1;}});
                  (o.children||[]).forEach(walk);
                })(sc);
                console.log('[probe] 部品 '+total+' 効果: '+Object.keys(c).map(function(k){return k+'x'+c[k];}).join(', '));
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
