package com.chako.launcher

import android.content.Context
import android.content.Intent
import android.content.SharedPreferences
import android.graphics.Color
import android.graphics.Typeface
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.text.SpannableStringBuilder
import android.text.Spanned
import android.text.TextUtils
import android.text.style.ForegroundColorSpan
import android.util.TypedValue
import android.widget.TextView
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL

/**
 * ターミナル風ホームの「今日の状況」欄。
 * 開いたとき（ホームに戻ったとき）だけサーバーの /api/status を取りに行く。
 * 前回の結果は保存しておき、まずそれを出してからあとで差し替える（裏では何も動かさない）。
 */
class TermStatus(private val c: Context, private val prefs: SharedPreferences) {
    companion object {
        const val BASE = "https://test-server.tail71fb16.ts.net"
        private const val KEY = "status_json"
        private const val MIN_GAP_MS = 20_000L
        private const val GREEN = 0xFF1FBF1F.toInt()
        private const val YELLOW = 0xFFFFFF00.toInt()
        private const val RED = 0xFFFF3030.toInt()
        private const val CYAN = 0xFF00FFFF.toInt()
    }

    private val ui = Handler(Looper.getMainLooper())
    private var last = 0L
    private var busy = false

    val view = TextView(c).apply {
        typeface = Typeface.MONOSPACE
        setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f * 0.9f)
        setTextColor(GREEN)
        maxLines = 8
        ellipsize = TextUtils.TruncateAt.END
        setPadding(0, (c.resources.displayMetrics.density * 2).toInt(), 0, (c.resources.displayMetrics.density * 6).toInt())
        // 押すと献立ページを開く
        setOnClickListener {
            try {
                c.startActivity(
                    Intent(c, WebPageActivity::class.java).setData(Uri.parse("$BASE/menu"))
                        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                )
            } catch (e: Exception) {
            }
        }
    }

    /** 保存してある前回の結果を出し、間隔があいていればサーバーに取りに行く */
    fun refresh(force: Boolean = false) {
        render(prefs.getString(KEY, null), stale = false, failed = false)
        val now = System.currentTimeMillis()
        if (busy || (!force && now - last < MIN_GAP_MS)) return
        busy = true
        last = now
        Thread {
            var body: String? = null
            try {
                val cn = URL("$BASE/api/status").openConnection() as HttpURLConnection
                cn.connectTimeout = 3000
                cn.readTimeout = 4000
                if (cn.responseCode == 200) body = cn.inputStream.bufferedReader().use { it.readText() }
                cn.disconnect()
            } catch (e: Exception) {
            }
            val got: String? = body
            ui.post {
                busy = false
                if (got != null && try { JSONObject(got); true } catch (e: Exception) { false }) {
                    prefs.edit().putString(KEY, got).apply()
                    render(got, stale = false, failed = false)
                } else {
                    render(prefs.getString(KEY, null), stale = true, failed = true)
                }
            }
        }.start()
    }

    private fun hhmm(iso: String): String = try {
        val t = java.time.OffsetDateTime.parse(iso).atZoneSameInstant(java.time.ZoneId.of("Asia/Tokyo"))
        String.format("%02d/%02d %02d:%02d", t.monthValue, t.dayOfMonth, t.hour, t.minute)
    } catch (e: Exception) {
        iso.take(16).replace('T', ' ')
    }

    private fun render(body: String?, stale: Boolean, failed: Boolean) {
        val sb = SpannableStringBuilder()
        fun line(t: String, color: Int = GREEN, label: String = "") {
            if (sb.isNotEmpty()) sb.append("\n")
            if (label.isNotEmpty()) {
                val s = sb.length
                sb.append(label)
                sb.setSpan(ForegroundColorSpan(CYAN), s, sb.length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
            }
            val s2 = sb.length
            sb.append(t)
            sb.setSpan(ForegroundColorSpan(color), s2, sb.length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
        }
        if (body == null) {
            line(if (failed) "サーバーに届きません（Tailscale?）" else "読み込み中…", if (failed) YELLOW else GREEN)
            view.text = sb
            return
        }
        try {
            val j = JSONObject(body)
            val m = j.optJSONObject("meals")
            if (m != null) {
                val labels = m.optJSONArray("labels")
                val items = m.optJSONArray("items")
                if (items != null) for (i in 0 until items.length()) {
                    line(items.optString(i), GREEN, (labels?.optString(i) ?: "") + " ")
                }
                val prep = m.optString("prep")
                if (prep.isNotEmpty()) line(prep, YELLOW, "仕込 ")
            }
            val s = j.optJSONObject("srv")
            if (s != null) {
                val ok = s.optBoolean("ok", true)
                val pr = s.optJSONArray("problems")
                val parts = ArrayList<String>()
                if (!s.isNull("temp")) parts.add(String.format("%.0f℃", s.optDouble("temp")))
                s.optJSONObject("free")?.let { f ->
                    f.keys().forEach { k -> parts.add("$k ${f.optDouble(k).toInt()}%") }
                }
                val head = if (ok) "OK " else "NG "
                val prs = ArrayList<String>()
                if (pr != null) for (i in 0 until pr.length()) prs.add(pr.optString(i))
                line(head + (if (ok) parts.joinToString(" ") else prs.joinToString(" / ")),
                    if (ok) GREEN else RED, "srv ")
            }
            val a = j.optJSONObject("approve")
            val pend = a?.optInt("pending", 0) ?: 0
            val b = j.optJSONObject("build")
            val tail = StringBuilder()
            tail.append(if (pend > 0) "承認待ち $pend" else "承認待ち 0")
            if (b != null) tail.append("  ${b.optString("name")} ${b.optString("ver")} ${hhmm(b.optString("time"))}")
            line(tail.toString(), if (pend > 0) YELLOW else GREEN, "etc ")
            if (stale) line("(古い情報 ${hhmm(j.optString("t"))})", YELLOW)
        } catch (e: Exception) {
            line("状況を読めません", YELLOW)
        }
        view.text = sb
    }
}
