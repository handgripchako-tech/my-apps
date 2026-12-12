package com.chako.launcher

import android.Manifest
import android.app.Activity
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Bundle
import android.webkit.GeolocationPermissions
import android.webkit.WebChromeClient
import android.webkit.WebResourceRequest
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.Toast

/** 「共有」で追加したページを、タブもアドレス欄もない専用の画面で開く */
class WebPageActivity : Activity() {
    private lateinit var web: WebView
    private var home = ""
    private var geoOrigin: String? = null
    private var geoCallback: GeolocationPermissions.Callback? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        web = WebView(this)
        web.settings.javaScriptEnabled = true
        web.settings.domStorageEnabled = true
        web.webViewClient = object : WebViewClient() {
            // 別のサイトや地図アプリへのリンクは外で開く
            override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean {
                val u = request.url
                if ((u.scheme == "http" || u.scheme == "https") && u.host == Uri.parse(home).host) return false
                try {
                    startActivity(Intent(Intent.ACTION_VIEW, u).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                } catch (e: Exception) {
                    Toast.makeText(this@WebPageActivity, "開けませんでした", Toast.LENGTH_SHORT).show()
                }
                return true
            }
        }
        web.webChromeClient = object : WebChromeClient() {
            // 現在地は、開いたページと同じサイトにだけ渡す
            override fun onGeolocationPermissionsShowPrompt(origin: String, callback: GeolocationPermissions.Callback) {
                if (Uri.parse(origin).host != Uri.parse(home).host) {
                    callback.invoke(origin, false, false)
                } else if (checkSelfPermission(Manifest.permission.ACCESS_FINE_LOCATION) == PackageManager.PERMISSION_GRANTED) {
                    callback.invoke(origin, true, false)
                } else {
                    geoOrigin = origin
                    geoCallback = callback
                    requestPermissions(
                        arrayOf(Manifest.permission.ACCESS_FINE_LOCATION, Manifest.permission.ACCESS_COARSE_LOCATION), 1
                    )
                }
            }
        }
        setContentView(web)
        show(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        show(intent)
    }

    /** 同じページならそのまま（読み直さない） */
    private fun show(i: Intent) {
        val url = i.dataString ?: return finish()
        if (url != home) {
            home = url
            web.loadUrl(url)
        }
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        val ok = grantResults.any { it == PackageManager.PERMISSION_GRANTED }
        geoOrigin?.let { geoCallback?.invoke(it, ok, false) }
        geoOrigin = null
        geoCallback = null
    }

    // 一番最初の画面で戻るを押しても閉じずに裏へ回す（次に開いた時に読み直さないため）
    @Deprecated("Deprecated in Java")
    override fun onBackPressed() {
        if (web.canGoBack()) web.goBack() else moveTaskToBack(true)
    }

    override fun onDestroy() {
        web.destroy()
        super.onDestroy()
    }
}
