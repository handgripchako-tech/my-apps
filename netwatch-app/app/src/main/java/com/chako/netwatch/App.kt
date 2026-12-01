package com.chako.netwatch

import android.app.Application
import android.content.Intent
import android.os.Build
import android.util.Log
import rikka.shizuku.Shizuku
import kotlin.system.exitProcess

class App : Application() {
    override fun onCreate() {
        super.onCreate()
        val prev = Thread.getDefaultUncaughtExceptionHandler()
        val inCrashProc = Build.VERSION.SDK_INT >= 28 && (getProcessName() ?: "").endsWith(":crash")
        Thread.setDefaultUncaughtExceptionHandler { t, e ->
            if (inCrashProc) {
                prev?.uncaughtException(t, e)
            } else {
                val trace = Log.getStackTraceString(e)
                try {
                    val i = Intent(this, CrashActivity::class.java)
                    i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK)
                    i.putExtra("trace", "[${t.name}]\n" + trace.take(6000))
                    startActivity(i)
                    Thread.sleep(400)
                } catch (_: Exception) {
                }
                android.os.Process.killProcess(android.os.Process.myPid())
                exitProcess(10)
            }
        }
        if (inCrashProc) return

        // Shizuku がつながったら（再起動後に Shizuku を起動したときも）遮断を掛け直す
        Shizuku.addBinderReceivedListenerSticky {
            if (Sh.ready()) Thread { Rules.applyAll(this) }.start()
        }
    }
}
