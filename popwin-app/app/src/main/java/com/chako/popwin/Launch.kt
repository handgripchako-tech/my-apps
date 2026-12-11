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

    private const val SPLIT_ID = "com.chako.popwin/com.chako.popwin.SplitService"

    /** ペア起動の「画面を分割」サービスを、Shizukuで有効にする（設定アプリを開かずに済む）。 */
    fun enableSplitService(): String {
        if (!Sh.ready()) return "Shizukuが使えません（${Sh.state()}）"
        val cur = Sh.run("settings get secure enabled_accessibility_services").second
        val list = when {
            cur.isBlank() || cur == "null" -> SPLIT_ID
            cur.contains(SPLIT_ID) -> cur
            else -> "$cur:$SPLIT_ID"
        }
        val r = Sh.run("settings put secure enabled_accessibility_services '$list'; settings put secure accessibility_enabled 1")
        return if (r.first == 0) "有効にしました" else "失敗: ${r.second.take(200)}"
    }

    /**
     * 2つのアプリを上下に半々で開く。
     * 1) 上のアプリを開く 2) 「画面を分割」を出す 3) 下のアプリを反対側に開く
     */
    fun pair(c: Context, top: String, bottom: String): String {
        val a = component(c, top) ?: return "起動できません: $top"
        val b = component(c, bottom) ?: return "起動できません: $bottom"
        if (!Sh.ready()) return "Shizukuが使えません（${Sh.state()}）"
        val svc = SplitService.instance
            ?: return "「画面を分割」サービスが動いていません（アプリ画面の ④ を押してください）"
        val log = StringBuilder()
        val r1 = Sh.run("am start -n '$a'")
        log.append("1) 上: ${r1.first} ${r1.second.take(120)}\n")
        Thread.sleep(900)
        val ok = svc.performGlobalAction(android.accessibilityservice.AccessibilityService.GLOBAL_ACTION_TOGGLE_SPLIT_SCREEN)
        log.append("2) 分割: $ok\n")
        Thread.sleep(1200)
        val r3 = Sh.run("am start -f 0x10001000 -n '$b'")
        log.append("3) 下: ${r3.first} ${r3.second.take(120)}")
        return log.toString()
    }
}
