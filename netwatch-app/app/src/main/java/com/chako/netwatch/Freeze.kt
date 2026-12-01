package com.chako.netwatch

/**
 * アプリそのものを停止（無効化）する。
 * pm disable-user で止めると、起動も通信もしなくなる。pm enable でいつでも戻せる。
 * 通信の遮断と違い、Android 本体と同じ uid のアプリも1つずつ止められる。
 */
object Freeze {
    private val PKG_RE = Regex("^[A-Za-z0-9_.]+$")

    /** 止めるとスマホが困るもの（通話・更新・セキュリティ・設定など） */
    private val NEVER = setOf(
        "android",
        "com.android.settings",
        "com.android.systemui",
        "com.android.phone",
        "com.android.bluetooth",
        "com.android.vending",
        "com.android.dynsystem",
        "com.android.shell",
        "com.google.android.gms",
        "com.google.android.gsf",
        "com.google.android.networkstack",
        "com.google.android.rkpdapp",
        "com.google.android.verifier",
        "com.sec.imsservice",
        "com.sec.sve",
        "com.samsung.euicc",
        "com.samsung.android.ese",
        "com.samsung.aasaservice",
        "com.sec.android.soagent",
        "com.wssyncmldm",
        "com.samsung.android.fmm",
        "com.sec.android.emergencylauncher",
        "com.sec.app.RilErrorNotifier",
        "com.samsung.accessibility",
        "com.samsung.android.mdecservice",
        "com.samsung.oda.service",
        "com.samsung.android.sdm.config",
        "com.osp.app.signin",
        "com.samsung.android.server.wifi.mobilewips",
        "com.sec.android.app.launcher",
    )
    private val NEVER_PREFIX = listOf(
        "com.samsung.android.knox",
        "com.android.providers.",
        "com.google.android.providers.",
        "com.android.networkstack",
        "com.android.inputmethod",
        "com.samsung.android.honeyboard",
    )

    fun canFreeze(pkg: String): Boolean =
        PKG_RE.matches(pkg) && pkg !in NEVER && pkg !in Rules.PROTECTED &&
            NEVER_PREFIX.none { pkg.startsWith(it) }

    fun set(pkg: String, freeze: Boolean): Pair<Boolean, String> {
        if (!PKG_RE.matches(pkg)) return false to "名前が変です: $pkg"
        if (freeze && !canFreeze(pkg)) return false to "このアプリは止めると危ないので止められません"
        val cmd = if (freeze) "pm disable-user --user 0 $pkg" else "pm enable --user 0 $pkg"
        val (code, out) = Sh.run(cmd)
        val o = out.lowercase()
        val ok = code == 0 && (if (freeze) "disabled" in o else "enabled" in o) && "exception" !in o
        return ok to out
    }
}
