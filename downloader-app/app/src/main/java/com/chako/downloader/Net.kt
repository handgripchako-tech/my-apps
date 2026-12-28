package com.chako.downloader

import android.app.DownloadManager
import android.content.Context
import android.net.Uri
import android.os.Environment
import android.webkit.URLUtil
import android.widget.Toast
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL
import java.net.URLDecoder

/** 画面をまたいで使う、ダウンロード開始とサーバー通信。 */
object Net {
    /** スマホに保存する（Android標準のダウンロード機能）。始められたら true */
    fun enqueue(c: Context, u: String, name: String, cookie: String?, referer: String?, ua: String?): Boolean =
        try {
            val r = DownloadManager.Request(Uri.parse(u))
                .setTitle(name)
                .setNotificationVisibility(DownloadManager.Request.VISIBILITY_VISIBLE_NOTIFY_COMPLETED)
                .setDestinationInExternalPublicDir(Environment.DIRECTORY_DOWNLOADS, name)
                .setAllowedOverMetered(true)
                .setAllowedOverRoaming(false)
            if (!cookie.isNullOrEmpty()) r.addRequestHeader("Cookie", cookie)
            if (!referer.isNullOrEmpty()) r.addRequestHeader("Referer", referer)
            if (!ua.isNullOrEmpty()) r.addRequestHeader("User-Agent", ua)
            c.getSystemService(DownloadManager::class.java).enqueue(r)
            Toast.makeText(c, "スマホのダウンロードを始めました", Toast.LENGTH_LONG).show()
            true
        } catch (e: Exception) {
            Toast.makeText(c, "始められませんでした: ${e.message}", Toast.LENGTH_LONG).show()
            false
        }

    /** 配布元に聞いてファイル名を決める（聞けなければURLから）。通信するので別スレッドで呼ぶ */
    fun guessName(u: String): String {
        var finalUrl = u
        var disposition: String? = null
        var type: String? = null
        try {
            val c = URL(u).openConnection() as HttpURLConnection
            c.requestMethod = "HEAD"; c.connectTimeout = 8000; c.readTimeout = 8000
            if (c.responseCode in 200..299) {
                finalUrl = c.url.toString()
                disposition = c.getHeaderField("Content-Disposition")
                type = c.contentType?.substringBefore(';')
            }
            c.disconnect()
        } catch (_: Exception) {
        }
        return fileName(finalUrl, disposition, type)
    }

    /**
     * リンク先がファイルならその名前、ふつうのページなら null。
     * 確認できないとき（拒否・通信エラーなど）も null にして、ブラウザで開かせる。通信するので別スレッドで呼ぶ
     */
    fun fileNameIfFile(u: String, cookie: String?): String? {
        var c: HttpURLConnection? = null
        return try {
            c = URL(u).openConnection() as HttpURLConnection
            c.requestMethod = "HEAD"; c.connectTimeout = 8000; c.readTimeout = 8000
            if (!cookie.isNullOrEmpty()) c.setRequestProperty("Cookie", cookie)
            if (c.responseCode !in 200..299) return null
            val disposition = c.getHeaderField("Content-Disposition")
            val type = c.contentType?.substringBefore(';')?.trim()?.lowercase()
            val attachment = disposition?.trim()?.startsWith("attachment", ignoreCase = true) == true
            val page = type == null || type == "text/html" || type == "application/xhtml+xml"
            if (page && !attachment) null else fileName(c.url.toString(), disposition, type)
        } catch (_: Exception) {
            null
        } finally {
            c?.disconnect()
        }
    }

    fun fileName(u: String, disposition: String?, type: String?): String {
        // filename*=UTF-8''… の形（日本語名）は自分で読む
        val star = disposition?.let { Regex("filename\\*=(?i:utf-8)''([^;]+)").find(it)?.groupValues?.get(1) }
        val decoded = star?.let { runCatching { URLDecoder.decode(it.replace("+", "%2B"), "UTF-8") }.getOrNull() }
        return safeName(decoded ?: URLUtil.guessFileName(u, disposition, type))
    }

    fun safeName(n: String) =
        n.replace(Regex("[\\\\/:*?\"<>|\\x00-\\x1f]"), "_").trimStart('.').takeLast(120).ifEmpty { "download.bin" }

    /** サーバーの /dl/api を呼ぶ。body があれば POST。通信するので別スレッドで呼ぶ */
    fun request(u: String, body: JSONObject?): JSONObject {
        val c = URL(u).openConnection() as HttpURLConnection
        c.connectTimeout = 8000; c.readTimeout = 20000
        try {
            if (body != null) {
                c.requestMethod = "POST"; c.doOutput = true
                c.setRequestProperty("Content-Type", "application/json")
                c.setRequestProperty("X-Dl", "1")
                c.outputStream.use { it.write(body.toString().toByteArray()) }
            }
            val code = c.responseCode
            val text = (if (code < 400) c.inputStream else c.errorStream)?.bufferedReader()?.use { it.readText() } ?: ""
            if (code >= 400) {
                val msg = runCatching { JSONObject(text).getString("error") }.getOrDefault("エラー $code")
                throw RuntimeException(msg)
            }
            return JSONObject(text)
        } finally {
            c.disconnect()
        }
    }
}
