package com.chako.netwatch

import android.content.Context
import android.content.pm.PackageManager

/**
 * 遮断するアプリの一覧（保存）と、それを Android に反映する処理。
 *
 * Android 14 以降の「cmd connectivity」の仕組みを使う。
 * - set-chain3-enabled true … 遮断リスト（OEM_DENY_3）を有効にする
 * - set-package-networking-enabled false <pkg> … そのアプリの通信を止める
 * Wi-Fi・モバイル・VPN（Tailscale 経由）どれでも止まる。
 * 再起動すると Android 側の設定は消えるので、Shizuku がつながるたびに掛け直す。
 */
object Rules {
    private const val PREF = "netwatch"
    private val PKG_RE = Regex("^[A-Za-z0-9_.]+$")

    /** 遮断できないようにするアプリ（止めると困るもの） */
    val PROTECTED = setOf(
        "com.tailscale.ipn",
        "moe.shizuku.privileged.api",
        "com.chako.netwatch",
    )

    fun blocked(ctx: Context): Set<String> =
        ctx.getSharedPreferences(PREF, Context.MODE_PRIVATE)
            .getStringSet("blocked", emptySet())!!.toSet()

    private fun save(ctx: Context, set: Set<String>) {
        ctx.getSharedPreferences(PREF, Context.MODE_PRIVATE).edit()
            .putStringSet("blocked", HashSet(set)).apply()
    }

    /** アンインストール済みのアプリを遮断リストから外す */
    private fun prune(ctx: Context) {
        val s = blocked(ctx)
        val gone = s.filter {
            try {
                ctx.packageManager.getPackageInfo(it, 0)
                false
            } catch (e: PackageManager.NameNotFoundException) {
                true
            }
        }
        if (gone.isNotEmpty()) save(ctx, s - gone.toSet())
    }

    /** 1つのアプリを遮断／許可する。戻り値は（成功したか, メッセージ） */
    fun set(ctx: Context, pkg: String, block: Boolean): Pair<Boolean, String> {
        if (!PKG_RE.matches(pkg)) return false to "名前が変です: $pkg"
        if (block && pkg in PROTECTED) return false to "このアプリは止められません"
        val cmd = (if (block) "cmd connectivity set-chain3-enabled true; " else "") +
            "cmd connectivity set-package-networking-enabled ${!block} $pkg"
        val (code, out) = Sh.run(cmd)
        val ok = code == 0 && !looksBad(out)
        if (ok) {
            val s = blocked(ctx).toMutableSet()
            if (block) s.add(pkg) else s.remove(pkg)
            save(ctx, s)
        }
        return ok to out
    }

    /** 保存してある遮断を全部掛け直す（起動時・Shizuku 再接続時） */
    fun applyAll(ctx: Context): Pair<Boolean, String> {
        prune(ctx)
        val list = blocked(ctx).filter { PKG_RE.matches(it) && it !in PROTECTED }
        if (list.isEmpty()) return true to ""
        val sb = StringBuilder("cmd connectivity set-chain3-enabled true")
        for (p in list) sb.append("; cmd connectivity set-package-networking-enabled false ").append(p)
        val (code, out) = Sh.run(sb.toString())
        return (code == 0 && !looksBad(out)) to out
    }

    /** 全部解除 */
    fun clearAll(ctx: Context): Pair<Boolean, String> {
        val list = blocked(ctx).filter { PKG_RE.matches(it) }
        val sb = StringBuilder("true")
        for (p in list) sb.append("; cmd connectivity set-package-networking-enabled true ").append(p)
        val (code, out) = Sh.run(sb.toString())
        val ok = code == 0 && !looksBad(out)
        if (ok) save(ctx, emptySet())
        return ok to out
    }

    /** Android 側で本当に止まっているかの確認結果 */
    class Verify(val ok: List<String>, val bad: List<String>, val unknown: List<String>, val raw: String)

    /**
     * 遮断リストのアプリが Android 側で本当に止まっているか確かめる。
     * 遮断リスト（chain3）自体が無効なら、全部「外れている」扱い。
     */
    fun verify(ctx: Context): Verify {
        prune(ctx)
        val list = blocked(ctx).filter { PKG_RE.matches(it) && it !in PROTECTED }
        if (list.isEmpty()) return Verify(emptyList(), emptyList(), emptyList(), "")
        val sb = StringBuilder("echo \"#chain \$(cmd connectivity get-chain3-enabled)\"")
        for (p in list) sb.append("; echo \"@").append(p)
            .append(" \$(cmd connectivity get-package-networking-enabled ").append(p).append(")\"")
        val (_, out) = Sh.run(sb.toString())
        val chainLine = out.lines().firstOrNull { it.startsWith("#chain") }?.lowercase() ?: ""
        val chainOff = "disabled" in chainLine || "false" in chainLine
        val ok = ArrayList<String>()
        val bad = ArrayList<String>()
        val unknown = ArrayList<String>()
        for (p in list) {
            val line = out.lines().firstOrNull { it.startsWith("@$p ") }
                ?.removePrefix("@$p ")?.lowercase() ?: ""
            val denied = "deny" in line || "false" in line || "disabled" in line
            val allowed = "allow" in line || "true" in line || "enabled" in line
            when {
                chainOff -> bad.add(p)
                denied && !allowed -> ok.add(p)
                allowed && !denied -> bad.add(p)
                else -> unknown.add(p)
            }
        }
        return Verify(ok, bad, unknown, out)
    }

    /** この端末で使えるか調べる。使えなければ理由を返す */
    fun check(): String? {
        val (code, out) = Sh.run("cmd connectivity get-chain3-enabled")
        if (code != 0 || looksBad(out)) {
            return "この端末では遮断コマンドが使えないようです（Android 14 以降が必要）\n$out"
        }
        return null
    }

    private fun looksBad(out: String): Boolean {
        val o = out.lowercase()
        return "unknown command" in o || "exception" in o || "error" in o ||
            "not found" in o || "invalid" in o
    }
}
