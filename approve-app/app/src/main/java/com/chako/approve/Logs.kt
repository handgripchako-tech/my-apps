package com.chako.approve

import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/** 自作アプリ（パッケージ名で判定）の直近のエラーだけを抜き出す。 */
private const val APPS = "com\\.(chako|example)\\."
private const val LINES = 40
private const val MINUTES = 30

/** 端末がいつも出す、原因調べに要らない行。 */
private const val NOISE = "Adreno-AppProfiles|libpenguin|FlutterGeolocator"

private val SCRIPT = """
exec 2>&1
uids=$(pm list packages -U | grep -E '^package:$APPS' | sed -n 's/.* uid://p' | tr '\\n' ',' | sed 's/,$//')
[ -z "${'$'}uids" ] && exit 3
logcat -d -b main,system,crash -v time --uid="${'$'}uids" '*:E' | grep -v -E '^---------|$NOISE' | tail -n 200
logcat -d -b system -v time -s ActivityManager:E | grep -A3 -E 'ANR in $APPS' | tail -n 8
""".trimIndent()

/** Claude に貼る形にする。取れなかったときは ok = false。 */
fun errorLog(): Result {
    val (code, out) = Sh.run(SCRIPT)
    if (code == 3) return Result(false, "自作アプリが見つかりません")
    if (code == -1) return Result(false, "ログを読めません: $out")
    // 古いエラーは混ぜない。同じ内容の繰り返しは1回だけ
    val since = SimpleDateFormat("MM-dd HH:mm:ss.SSS", Locale.US)
        .format(Date(System.currentTimeMillis() - MINUTES * 60_000L))
    val all = out.lines().filter { it.isNotBlank() && it >= since }.distinctBy { it.substringAfter("): ") }
    if (all.isEmpty()) return Result(false, "この${MINUTES}分のエラーはありません")
    // クラッシュがあれば最後の1件の先頭から。なければ末尾だけ
    val crash = all.indexOfLast { "FATAL EXCEPTION" in it }
    val picked = if (crash >= 0) all.drop(crash).take(LINES) else all.takeLast(LINES)
    return Result(true, "自作アプリのエラー（この${MINUTES}分）:\n" + picked.joinToString("\n") { it.take(300) })
}
