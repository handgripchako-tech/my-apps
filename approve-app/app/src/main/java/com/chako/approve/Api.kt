package com.chako.approve

import android.content.Context
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL

const val DEFAULT_URL = "https://test-server.tail71fb16.ts.net"

fun prefs(c: Context) = c.getSharedPreferences("approve", Context.MODE_PRIVATE)

/** サーバーとの通信（呼び出しは別スレッドで）。失敗は例外にする。 */
fun api(c: Context, path: String, body: JSONObject? = null): JSONObject {
    val base = prefs(c).getString("url", DEFAULT_URL)!!.trimEnd('/')
    // 合言葉を平文で送らない
    require(base.startsWith("https://")) { "URLは https:// で始めてください" }
    val con = URL(base + path).openConnection() as HttpURLConnection
    try {
        con.connectTimeout = 8000
        con.readTimeout = 20000
        con.instanceFollowRedirects = false
        con.setRequestProperty("Authorization", "Bearer " + prefs(c).getString("key", ""))
        if (body != null) {
            con.requestMethod = "POST"
            con.doOutput = true
            con.setRequestProperty("Content-Type", "application/json")
            con.outputStream.use { it.write(body.toString().toByteArray()) }
        }
        val code = con.responseCode
        val text = (if (code < 400) con.inputStream else con.errorStream)
            ?.bufferedReader()?.use { it.readText() } ?: ""
        if (code == 403) error("合言葉が違うか、Tailscaleがオフです")
        if (code != 200) error(runCatching { JSONObject(text).getString("error") }.getOrDefault("エラー $code"))
        return JSONObject(text)
    } finally {
        con.disconnect()
    }
}
