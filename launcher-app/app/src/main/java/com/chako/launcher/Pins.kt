package com.chako.launcher

import android.app.Activity
import android.content.Context
import android.content.pm.LauncherApps
import android.graphics.drawable.Drawable
import android.os.Bundle
import android.os.Process
import android.widget.Toast
import org.json.JSONArray
import org.json.JSONObject

/** ブラウザの「ホーム画面に追加」などで置かれたショートカット */
object Pins {
    class Pin(val pkg: String, val id: String, val label: String) {
        /** 一覧・フォルダ・Fキーで使う識別子 */
        val key get() = "sc:$pkg/$id"
    }

    private fun prefs(c: Context) = c.getSharedPreferences("launcher", Context.MODE_PRIVATE)

    fun list(c: Context): List<Pin> = try {
        val a = JSONArray(prefs(c).getString("pins", "[]") ?: "[]")
        (0 until a.length()).map {
            val o = a.getJSONObject(it)
            Pin(o.getString("pkg"), o.getString("id"), o.getString("label"))
        }
    } catch (e: Exception) {
        emptyList<Pin>()
    }

    private fun save(c: Context, l: List<Pin>) {
        val a = JSONArray()
        l.forEach { a.put(JSONObject().put("pkg", it.pkg).put("id", it.id).put("label", it.label)) }
        prefs(c).edit().putString("pins", a.toString()).apply()
    }

    fun add(c: Context, p: Pin) = save(c, list(c).filter { it.key != p.key } + p)

    fun remove(c: Context, p: Pin) {
        save(c, list(c).filter { it.key != p.key })
        try {
            val rest = list(c).filter { it.pkg == p.pkg }.map { it.id }
            apps(c).pinShortcuts(p.pkg, rest, Process.myUserHandle())
        } catch (e: Exception) {
        }
    }

    private fun apps(c: Context) = c.getSystemService(Context.LAUNCHER_APPS_SERVICE) as LauncherApps

    /** アイコン（標準のホームに設定している時だけ取れる。だめならブラウザのアイコン） */
    fun icon(c: Context, p: Pin): Drawable {
        try {
            val q = LauncherApps.ShortcutQuery()
                .setPackage(p.pkg)
                .setShortcutIds(listOf(p.id))
                .setQueryFlags(LauncherApps.ShortcutQuery.FLAG_MATCH_PINNED)
            val info = apps(c).getShortcuts(q, Process.myUserHandle())?.firstOrNull()
            val d = info?.let { apps(c).getShortcutIconDrawable(it, c.resources.displayMetrics.densityDpi) }
            if (d != null) return d
        } catch (e: Exception) {
        }
        return c.packageManager.getApplicationIcon(p.pkg)
    }

    fun start(c: Context, p: Pin) {
        try {
            apps(c).startShortcut(p.pkg, p.id, null, null, Process.myUserHandle())
        } catch (e: Exception) {
            Toast.makeText(c, "開けませんでした", Toast.LENGTH_SHORT).show()
        }
    }
}

/** 「ホーム画面に追加」を受け取る（画面は出さない） */
class PinShortcutActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        try {
            val la = getSystemService(Context.LAUNCHER_APPS_SERVICE) as LauncherApps
            val req = la.getPinItemRequest(intent)
            if (req != null && req.isValid && req.requestType == LauncherApps.PinItemRequest.REQUEST_TYPE_SHORTCUT) {
                val info = req.shortcutInfo
                if (info != null && req.accept()) {
                    val label = (info.shortLabel ?: info.longLabel ?: info.id).toString()
                    Pins.add(this, Pins.Pin(info.`package`, info.id, label))
                    Toast.makeText(this, "「$label」を追加しました", Toast.LENGTH_SHORT).show()
                }
            }
        } catch (e: Exception) {
            Toast.makeText(this, "追加できませんでした", Toast.LENGTH_SHORT).show()
        }
        finish()
    }
}
