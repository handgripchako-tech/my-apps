package com.chako.approve

import android.app.AppOpsManager
import android.app.usage.UsageEvents
import android.app.usage.UsageStatsManager
import android.content.Context
import android.os.Process

const val CLAUDE_PACKAGE = "com.anthropic.claude"

/** 「使用状況へのアクセス」が許可されているか */
@Suppress("DEPRECATION")
fun hasUsageAccess(c: Context): Boolean =
    c.getSystemService(AppOpsManager::class.java).checkOpNoThrow(
        AppOpsManager.OPSTR_GET_USAGE_STATS, Process.myUid(), c.packageName) == AppOpsManager.MODE_ALLOWED

/** いま前面にあるアプリを追いかける。見るのはアプリ名だけで、どこにも送らない。 */
class Foreground(private val c: Context) {
    private var since = 0L
    private var current: String? = null

    fun app(): String? {
        val now = System.currentTimeMillis()
        // 初回は半日分、以降は前回の少し手前から
        val from = if (since == 0L) now - 12 * 60 * 60 * 1000L else since - 2000
        val events = c.getSystemService(UsageStatsManager::class.java).queryEvents(from, now)
        val e = UsageEvents.Event()
        while (events.hasNextEvent()) {
            events.getNextEvent(e)
            // ACTIVITY_RESUMED（古い名前は MOVE_TO_FOREGROUND）
            if (e.eventType == 1) current = e.packageName
        }
        since = now
        return current
    }
}
