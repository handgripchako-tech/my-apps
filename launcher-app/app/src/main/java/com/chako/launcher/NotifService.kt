package com.chako.launcher

import android.app.Notification
import android.app.PendingIntent
import android.service.notification.NotificationListenerService
import android.service.notification.StatusBarNotification

/** 通知を読んでターミナル風ホームに見せるだけ。端末の外へは送らない・保存もしない（メモリ上のみ）。 */
class NotifService : NotificationListenerService() {

    class Item(val key: String, val pkg: String, val time: Long, val text: String, val open: PendingIntent?)

    companion object {
        val items = ArrayList<Item>()
        var onChange: (() -> Unit)? = null
        var service: NotifService? = null

        fun dismiss(key: String) {
            try { service?.cancelNotification(key) } catch (e: Exception) {}
        }
    }

    private fun conv(sb: StatusBarNotification): Item? {
        val n = sb.notification ?: return null
        if (sb.packageName == packageName) return null
        if (n.flags and Notification.FLAG_GROUP_SUMMARY != 0) return null
        if (n.flags and Notification.FLAG_ONGOING_EVENT != 0) return null // 再生中・充電中などの常駐
        val ex = n.extras
        val title = ex.getCharSequence(Notification.EXTRA_TITLE)?.toString() ?: ""
        val body = (ex.getCharSequence(Notification.EXTRA_BIG_TEXT) ?: ex.getCharSequence(Notification.EXTRA_TEXT))?.toString() ?: ""
        val t = (title + if (body.isNotEmpty()) ": $body" else "").replace('\n', ' ').trim()
        if (t.isEmpty()) return null
        return Item(sb.key, sb.packageName, sb.postTime, t, n.contentIntent)
    }

    private fun reload() {
        val list = ArrayList<Item>()
        try { activeNotifications?.forEach { s -> conv(s)?.let { list.add(it) } } } catch (e: Exception) {}
        list.sortByDescending { it.time }
        synchronized(items) { items.clear(); items.addAll(list.take(20)) }
        onChange?.invoke()
    }

    override fun onListenerConnected() { service = this; reload() }
    override fun onListenerDisconnected() { if (service === this) service = null }
    override fun onNotificationPosted(sbn: StatusBarNotification?) { reload() }
    override fun onNotificationRemoved(sbn: StatusBarNotification?) { reload() }
}
