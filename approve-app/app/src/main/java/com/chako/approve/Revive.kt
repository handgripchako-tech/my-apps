package com.chako.approve

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.provider.Settings

/** 「ボタンを消す」で消した場合を除いて、浮きボタンを出し直す。 */
fun revive(c: Context) {
    if (FloatService.alive || !prefs(c).getBoolean("wanted", true) || !Settings.canDrawOverlays(c)) return
    runCatching { c.startForegroundService(Intent(c, FloatService::class.java)) }
}

/** 端末の再起動と、アプリの更新のあとに出し直す。 */
class ReviveReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action == Intent.ACTION_BOOT_COMPLETED || intent.action == Intent.ACTION_MY_PACKAGE_REPLACED) revive(context)
    }
}
