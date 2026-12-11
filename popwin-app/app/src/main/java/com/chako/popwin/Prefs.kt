package com.chako.popwin

import android.content.Context

/** 設定の保存。登録アプリ・起動方式・ボタンの位置・直近の結果。 */
object Prefs {
    private fun sp(c: Context) = c.getSharedPreferences("popwin", Context.MODE_PRIVATE)

    fun favs(c: Context): Set<String> = sp(c).getStringSet("fav", emptySet()) ?: emptySet()

    fun setFav(c: Context, pkg: String, on: Boolean) {
        val s = favs(c).toMutableSet()
        if (on) s.add(pkg) else s.remove(pkg)
        sp(c).edit().putStringSet("fav", s).apply()
    }

    /** ペア（上のアプリ, 下のアプリ）。保存形式は "上|下" */
    fun pairs(c: Context): List<Pair<String, String>> =
        (sp(c).getStringSet("pairs", emptySet()) ?: emptySet()).mapNotNull {
            val t = it.split("|"); if (t.size == 2) t[0] to t[1] else null
        }

    fun addPair(c: Context, a: String, b: String) {
        val s = (sp(c).getStringSet("pairs", emptySet()) ?: emptySet()).toMutableSet()
        s.add("$a|$b")
        sp(c).edit().putStringSet("pairs", s).apply()
    }

    fun removePair(c: Context, a: String, b: String) {
        val s = (sp(c).getStringSet("pairs", emptySet()) ?: emptySet()).toMutableSet()
        s.remove("$a|$b")
        sp(c).edit().putStringSet("pairs", s).apply()
    }

    fun mode(c: Context): Int = sp(c).getInt("mode", Launch.POPUP)
    fun setMode(c: Context, m: Int) = sp(c).edit().putInt("mode", m).apply()

    fun btnX(c: Context): Int = sp(c).getInt("bx", 0)
    fun btnY(c: Context): Int = sp(c).getInt("by", 600)
    fun setBtn(c: Context, x: Int, y: Int) = sp(c).edit().putInt("bx", x).putInt("by", y).apply()

    fun last(c: Context): String = sp(c).getString("last", "（まだありません）") ?: ""
    fun setLast(c: Context, s: String) = sp(c).edit().putString("last", s).apply()
}
