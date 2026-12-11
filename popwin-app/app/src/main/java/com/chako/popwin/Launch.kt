package com.chako.popwin

import android.content.Context

/** Shizuku（shell権限）の am start で、アプリを小窓などで開く。 */
object Launch {
    const val POPUP = 0     // 小窓（フリーフォーム）
    const val ADJACENT = 1  // 分割の反対側
    const val FULL = 2      // 普通に全画面

    val modeNames = listOf("小窓", "反対側", "全画面")

    fun component(c: Context, pkg: String): String? =
        c.packageManager.getLaunchIntentForPackage(pkg)?.component?.flattenToShortString()

    /** 起動して、結果の文章を返す（直近の結果として保存・表示する）。 */
    fun run(c: Context, pkg: String, mode: Int): String {
        val comp = component(c, pkg) ?: return "起動できません: $pkg"
        if (!Sh.ready()) return "Shizukuが使えません（${Sh.state()}）"
        val cmd = when (mode) {
            POPUP -> "am start --windowingMode 5 -n '$comp'"
            ADJACENT -> "am start -f 0x10001000 -n '$comp'"
            else -> "am start -n '$comp'"
        }
        val (code, out) = Sh.run(cmd)
        return "$cmd\n→ 終了コード $code\n${out.take(400)}"
    }
}
