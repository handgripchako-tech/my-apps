package com.chako.netwatch

import android.app.AppOpsManager
import android.app.usage.NetworkStats
import android.app.usage.NetworkStatsManager
import android.content.Context
import android.net.ConnectivityManager
import android.os.Process
import java.util.Calendar

/** アプリごとの通信量（今日の合計）。uid → [受信, 送信] バイト */
object Stats {
    fun hasUsageAccess(ctx: Context): Boolean {
        val ops = ctx.getSystemService(AppOpsManager::class.java)
        val mode = ops.unsafeCheckOpNoThrow(
            AppOpsManager.OPSTR_GET_USAGE_STATS, Process.myUid(), ctx.packageName
        )
        return mode == AppOpsManager.MODE_ALLOWED
    }

    /** Shizuku で「使用状況へのアクセス」を自分に許可する */
    fun grantUsageAccess(ctx: Context): Boolean {
        Sh.run("appops set ${ctx.packageName} GET_USAGE_STATS allow")
        return hasUsageAccess(ctx)
    }

    fun startOfToday(): Long {
        val c = Calendar.getInstance()
        c.set(Calendar.HOUR_OF_DAY, 0)
        c.set(Calendar.MINUTE, 0)
        c.set(Calendar.SECOND, 0)
        c.set(Calendar.MILLISECOND, 0)
        return c.timeInMillis
    }

    // today() の配列の並び
    const val WRX = 0 // Wi-Fi 受信
    const val WTX = 1 // Wi-Fi 送信
    const val MRX = 2 // モバイル 受信
    const val MTX = 3 // モバイル 送信

    /** 表示モード（0=合算 1=Wi-Fi 2=モバイル）での受信・送信 */
    fun rx(a: LongArray, mode: Int) = when (mode) { 1 -> a[WRX]; 2 -> a[MRX]; else -> a[WRX] + a[MRX] }
    fun tx(a: LongArray, mode: Int) = when (mode) { 1 -> a[WTX]; 2 -> a[MTX]; else -> a[WTX] + a[MTX] }

    /** uid → [Wi-Fi受信, Wi-Fi送信, モバイル受信, モバイル送信] */
    fun today(ctx: Context): Map<Int, LongArray> {
        val nsm = ctx.getSystemService(NetworkStatsManager::class.java)
        val acc = HashMap<Int, LongArray>()
        val start = startOfToday()
        val end = System.currentTimeMillis() + 60_000L
        @Suppress("DEPRECATION")
        for (type in intArrayOf(ConnectivityManager.TYPE_WIFI, ConnectivityManager.TYPE_MOBILE)) {
            val off = if (type == ConnectivityManager.TYPE_WIFI) WRX else MRX
            try {
                val st = nsm.querySummary(type, null, start, end)
                val b = NetworkStats.Bucket()
                while (st.hasNextBucket()) {
                    st.getNextBucket(b)
                    val a = acc.getOrPut(b.uid) { LongArray(4) }
                    a[off] += b.rxBytes
                    a[off + 1] += b.txBytes
                }
                st.close()
            } catch (_: Exception) {
            }
        }
        return acc
    }

    fun fmt(bytes: Long): String {
        val b = bytes.toDouble()
        return when {
            b >= 1024.0 * 1024 * 1024 -> String.format("%.2fGB", b / 1024 / 1024 / 1024)
            b >= 1024.0 * 1024 -> String.format("%.1fMB", b / 1024 / 1024)
            b >= 1024.0 -> String.format("%.0fKB", b / 1024)
            else -> "${bytes}B"
        }
    }
}
