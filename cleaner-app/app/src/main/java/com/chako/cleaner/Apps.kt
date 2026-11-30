package com.chako.cleaner

import android.app.AppOpsManager
import android.app.usage.StorageStatsManager
import android.app.usage.UsageStatsManager
import android.content.Context
import android.content.pm.ApplicationInfo
import android.content.pm.PackageManager
import android.graphics.drawable.Drawable
import android.os.Build
import android.os.Process
import android.os.storage.StorageManager

class AppEntry(
    val pkg: String,
    val label: String,
    val version: String,
    val size: Long,
    val lastUsed: Long,
    val installed: Long,
    val icon: Drawable?,
)

object Apps {
    @Volatile var hasUsageCached = false

    fun hasUsage(ctx: Context): Boolean {
        val ops = ctx.getSystemService(AppOpsManager::class.java)
        val mode = ops.unsafeCheckOpNoThrow(AppOpsManager.OPSTR_GET_USAGE_STATS, Process.myUid(), ctx.packageName)
        return mode == AppOpsManager.MODE_ALLOWED
    }

    /** 自分で入れたアプリ（システムアプリ以外）。容量の大きい順 */
    @Suppress("DEPRECATION")
    fun load(ctx: Context): List<AppEntry> {
        val pm = ctx.packageManager
        val usage = hasUsage(ctx)
        hasUsageCached = usage
        val ssm = ctx.getSystemService(StorageStatsManager::class.java)
        val lastUsed = HashMap<String, Long>()
        if (usage) {
            try {
                val usm = ctx.getSystemService(UsageStatsManager::class.java)
                val now = System.currentTimeMillis()
                val m = usm.queryAndAggregateUsageStats(now - 365L * 24 * 3600 * 1000, now)
                for ((k, v) in m) lastUsed[k] = v.lastTimeUsed
            } catch (_: Exception) {}
        }
        val pkgs = if (Build.VERSION.SDK_INT >= 33)
            pm.getInstalledPackages(PackageManager.PackageInfoFlags.of(0))
        else pm.getInstalledPackages(0)
        val out = ArrayList<AppEntry>()
        for (p in pkgs) {
            val ai = p.applicationInfo ?: continue
            if (ai.flags and ApplicationInfo.FLAG_SYSTEM != 0 && ai.flags and ApplicationInfo.FLAG_UPDATED_SYSTEM_APP == 0) continue
            if (p.packageName == ctx.packageName) continue
            var size = 0L
            if (usage) {
                try {
                    val st = ssm.queryStatsForPackage(StorageManager.UUID_DEFAULT, p.packageName, Process.myUserHandle())
                    size = st.appBytes + st.dataBytes + st.cacheBytes
                } catch (_: Exception) {}
            }
            val label = try { ai.loadLabel(pm).toString() } catch (_: Exception) { p.packageName }
            val icon = try { ai.loadIcon(pm) } catch (_: Exception) { null }
            out.add(AppEntry(p.packageName, label, p.versionName ?: "", size, lastUsed[p.packageName] ?: 0L, p.firstInstallTime, icon))
        }
        if (usage) out.sortByDescending { it.size } else out.sortBy { it.label.lowercase() }
        return out
    }
}
