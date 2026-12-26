package com.chako.approve

import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.os.Bundle

const val TERMUX_PERMISSION = "com.termux.permission.RUN_COMMAND"
private const val TERMUX_HOME = "/data/data/com.termux/files/home"
private const val BASH = "/data/data/com.termux/files/usr/bin/bash"
private const val KEEP = 6000
private const val LIMIT = 600

// 入力待ちで止まらないようにする: 入力は assets/run.sh が閉じる、時間切れあり、番号は中止用に控える
private val WRAP = """
export GIT_TERMINAL_PROMPT=0 SSH_ASKPASS_REQUIRE=never
echo ${'$'}${'$'} > "${'$'}HOME/.approve-job"
exec timeout -k 5 $LIMIT "${'$'}BASH" -c "${'$'}1" approve "${'$'}2" "${'$'}3"
""".trimIndent()

/** 実行中のコマンドを止める（timeout に送ると中のコマンドにも届く）。 */
fun stopInTermux(c: Context) {
    val run = Intent("com.termux.RUN_COMMAND")
        .setClassName("com.termux", "com.termux.app.RunCommandService")
        .putExtra("com.termux.RUN_COMMAND_PATH", BASH)
        .putExtra("com.termux.RUN_COMMAND_ARGUMENTS", arrayOf("-c", "kill \"${'$'}(cat \"${'$'}HOME/.approve-job\")\""))
        .putExtra("com.termux.RUN_COMMAND_WORKDIR", TERMUX_HOME)
        .putExtra("com.termux.RUN_COMMAND_BACKGROUND", true)
    c.startForegroundService(run)
}

/** 結果はアプリが受け取るので、末尾の「| termux-clipboard-set」は外す。 */
fun cleanCommand(raw: String): String =
    raw.replace(Regex("""[ \t]*\|[ \t]*termux-clipboard-set[ \t]*$""", RegexOption.MULTILINE), "").trim()

/** 消す・止める・戻す操作は長押しにする。 */
fun isDanger(cmd: String): Boolean = Regex(
    """\b(rm|rmdir|mv|dd|shred|truncate|reboot|shutdown|poweroff|kill|pkill|killall)\b|\bmkfs|-delete\b|""" +
        """\bgit\s+(reset|clean|restore|checkout)\b|\bpush\b.*\s(-f|--force)|\bsystemctl\b.*\b(stop|disable|mask)\b"""
).containsMatchIn(cmd)

fun needsSudo(cmd: String): Boolean = Regex("""(?<![\w-])sudo(?![\w-])""").containsMatchIn(cmd)

/** 出力が y/n を聞いて終わっていそうか。 */
fun asksYesNo(out: String): Boolean =
    Regex("""\[[Yy]/[Nn]]|\([Yy]/[Nn]\)|[\[(]yes/no""").containsMatchIn(out)

/**
 * Termux の裏で実行する。結果は FloatService に [action] で返ってくる。
 * [password] は標準入力で渡すだけで、引数や保存先には入れない。
 */
fun runInTermux(c: Context, cmd: String, id: Int, answer: String = "", password: String? = null, action: String = "result") {
    val script = c.assets.open("run.sh").bufferedReader().use { it.readText() } + "\n" + cmd
    val back = Intent(c, FloatService::class.java).setAction(action)
        .putExtra("cmd", cmd).putExtra("job", id)
    // Termux が結果を書き足すので MUTABLE（Android 12 以降）
    val flags = PendingIntent.FLAG_ONE_SHOT or
        (if (android.os.Build.VERSION.SDK_INT >= 31) PendingIntent.FLAG_MUTABLE else 0)
    val run = Intent("com.termux.RUN_COMMAND")
        .setClassName("com.termux", "com.termux.app.RunCommandService")
        .putExtra("com.termux.RUN_COMMAND_PATH", BASH)
        .putExtra("com.termux.RUN_COMMAND_ARGUMENTS", arrayOf("-c", WRAP, "approve", script, answer, if (password != null) "pw" else ""))
        .putExtra("com.termux.RUN_COMMAND_WORKDIR", TERMUX_HOME)
        .putExtra("com.termux.RUN_COMMAND_BACKGROUND", true)
        .putExtra("com.termux.RUN_COMMAND_PENDING_INTENT", PendingIntent.getService(c, id, back, flags))
    if (password != null) run.putExtra("com.termux.RUN_COMMAND_STDIN", password)
    checkNotNull(c.startForegroundService(run)) { "Termux が見つかりません" }
}

class Result(val ok: Boolean, val text: String)

/** Termux からの返事を、Claude に貼る形にする。 */
fun readResult(cmd: String, b: Bundle?): Result {
    if (b == null) return Result(false, "Termux から結果が返りませんでした")
    // err は Termux 側の失敗（-1 が正常）
    val err = b.getInt("err", -1)
    val code = b.getInt("exitCode", -1)
    var out = listOf(b.getString("stdout"), b.getString("stderr"), b.getString("errmsg").takeIf { err != -1 })
        .mapNotNull { it?.trimEnd()?.takeIf(String::isNotEmpty) }.joinToString("\n")
    if (out.length > KEEP) out = "（長いので後ろだけ）\n" + out.takeLast(KEEP)
    val ok = err == -1 && code == 0
    val hint = when {
        code == 77 || Regex("incorrect (password|authentication) attempt|Sorry, try again").containsMatchIn(out) ->
            "（sudo のパスワードが違うか、sudo が使えません）"
        ok -> ""
        code == 124 -> "（${LIMIT / 60}分で時間切れ。長い処理は nohup で切り離してください）"
        Regex("a terminal is required|password is required|Permission denied \\([a-z,-]*password").containsMatchIn(out) ->
            "（パスワード入力は sudo だけ対応です。それ以外は Termux を開いて実行してください）"
        else -> ""
    }
    val head = "$ " + cmd.lineSequence().first().take(200)
    return Result(ok, listOf(head, out.ifEmpty { "（出力なし）" }, if (ok) "" else "（終了コード $code）", hint)
        .filter { it.isNotEmpty() }.joinToString("\n"))
}
