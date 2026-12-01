package com.chako.netwatch

/**
 * 電池の使い方（前回の充電から）を Android の記録（dumpsys batterystats）から読む。
 * Shizuku が必要。出力がとても長いので、端末側の grep で必要な行だけにしてから受け取る。
 *
 * - 推定消費量: 「UID u0a123: 12.3 …」の行（mAh）
 * - 起床回数: アプリの欄の「Wakeup alarm … : 3 times」を足したもの（裏で何回スマホを起こしたか）
 */
object Battery {
    class Result(
        val mah: Map<Int, Double>,
        val wake: Map<Int, Int>,
        val totalMah: Double,
        val onBattery: String,
        val raw: String,
    )

    private val headRe = Regex("""^  (u(\d+)a(\d+)|(\d+)):\s*$""")
    private val powerRe = Regex("""UID (u(\d+)a(\d+)|(\d+)): ([0-9.]+)""")
    private val timesRe = Regex("""(\d+) times""")
    private val drainRe = Regex("""Computed drain: ([0-9.]+)""")

    private fun uidOf(m: MatchResult): Int? {
        val g = m.groupValues
        return if (g[2].isNotEmpty()) g[2].toInt() * 100000 + 10000 + g[3].toInt()
        else g[4].toIntOrNull()
    }

    fun read(): Result? {
        if (!Sh.ready()) return null
        val pattern = "^  (u[0-9]+a[0-9]+|[0-9]+):\$|Wakeup alarm|UID [^ ]+: [0-9]|Time on battery:|Computed drain"
        val (code, out) = Sh.run("dumpsys batterystats | grep -E '$pattern'")
        if (code != 0 && out.isBlank()) return null
        val mah = HashMap<Int, Double>()
        val wake = HashMap<Int, Int>()
        var cur: Int? = null
        var onBattery = ""
        var total = 0.0
        for (line in out.lineSequence()) {
            val h = headRe.find(line)
            if (h != null) { cur = uidOf(h); continue }
            if (onBattery.isEmpty() && "Time on battery:" in line) {
                onBattery = line.substringAfter("Time on battery:").substringBefore("(").trim()
                continue
            }
            drainRe.find(line)?.let { if (total == 0.0) total = it.groupValues[1].toDoubleOrNull() ?: 0.0 }
            val p = powerRe.find(line)
            if (p != null) {
                val uid = uidOf(p)
                val v = p.groupValues[5].toDoubleOrNull()
                if (uid != null && v != null) mah[uid] = (mah[uid] ?: 0.0) + v
                continue
            }
            if ("Wakeup alarm" in line && cur != null) {
                val t = timesRe.findAll(line).lastOrNull()?.groupValues?.get(1)?.toIntOrNull() ?: 0
                wake[cur!!] = (wake[cur!!] ?: 0) + t
            }
        }
        if (total <= 0.0) total = mah.values.sum()
        return Result(mah, wake, total, onBattery, out.take(4000))
    }

    fun fmt(v: Double): String = when {
        v >= 100 -> String.format("%.0fmAh", v)
        v >= 1 -> String.format("%.1fmAh", v)
        else -> String.format("%.2fmAh", v)
    }
}
