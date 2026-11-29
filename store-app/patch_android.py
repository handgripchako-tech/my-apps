#!/usr/bin/env python3
"""flutter create で作った android/ に、ストアに必要な設定を足す。
(GitHub Actions から store-app/ で実行する)
 - 通信 / APKインストール / 他アプリの一覧取得の許可
 - アプリ名を「ストア」に
 - APK インストール用 FileProvider
 - MainActivity に info / install / launch / uninstall のチャンネル
 - ダウンロード中は通知付きのフォアグラウンドサービス（DownloadService）で裏に回っても止めない
 - 部品(プラグイン)の compileSdk を 36 に揃える Gradle 初期スクリプト
 - ntfy の通知から chakostore://app/<タグ> で開けるようにする（ブラウザのタブが溜まらない）
"""
import os
import re
import sys

MANIFEST = "android/app/src/main/AndroidManifest.xml"
KOTLIN_DIR = "android/app/src/main/kotlin/com/chako/store_app"
XML_DIR = "android/app/src/main/res/xml"

PERMS = [
    "android.permission.INTERNET",
    "android.permission.REQUEST_INSTALL_PACKAGES",
    "android.permission.QUERY_ALL_PACKAGES",
    "android.permission.FOREGROUND_SERVICE",
    "android.permission.FOREGROUND_SERVICE_DATA_SYNC",
    "android.permission.POST_NOTIFICATIONS",
    "android.permission.WAKE_LOCK",
    "android.permission.ACCESS_WIFI_STATE",
]

PROVIDER = """<provider
            android:name="androidx.core.content.FileProvider"
            android:authorities="${applicationId}.fileprovider"
            android:exported="false"
            android:grantUriPermissions="true">
            <meta-data
                android:name="android.support.FILE_PROVIDER_PATHS"
                android:resource="@xml/file_paths" />
        </provider>
        <service
            android:name=".DownloadService"
            android:exported="false"
            android:foregroundServiceType="dataSync" />
        """


LINK_FILTER = """<intent-filter>
                <action android:name="android.intent.action.VIEW" />
                <category android:name="android.intent.category.DEFAULT" />
                <category android:name="android.intent.category.BROWSABLE" />
                <data android:scheme="chakostore" />
            </intent-filter>
            """


def patch_manifest():
    s = open(MANIFEST, encoding="utf-8").read()
    if s.count("<application") != 1 or s.count("</application>") != 1:
        sys.exit("manifest: <application> の位置が想定と違います")
    add = ""
    for p in PERMS:
        if p not in s:
            add += '<uses-permission android:name="%s"/>\n    ' % p
    if add:
        s = s.replace("<application", add + "<application", 1)
    s = re.sub(r'android:label="[^"]*"', 'android:label="ストア"', s, count=1)
    # 自宅サーバー（Tailscale の http://100.x.x.x:5000）から APK を取るため平文通信を許可
    if "usesCleartextTraffic" not in s:
        s = s.replace("<application", '<application android:usesCleartextTraffic="true"', 1)
    # 通知のリンク（chakostore://app/<タグ>）で MainActivity を開く
    if "chakostore" not in s:
        m = re.search(r'<activity[^>]*android:name="\.MainActivity"[^>]*>', s)
        if not m:
            sys.exit("manifest: MainActivity が見つかりません")
        s = s[:m.end()] + "\n            " + LINK_FILTER + s[m.end():]
    if "FileProvider" not in s:
        s = s.replace("</application>", PROVIDER + "</application>", 1)
    open(MANIFEST, "w", encoding="utf-8").write(s)
    print("manifest: 設定を追加しました")


FILE_PATHS = """<?xml version="1.0" encoding="utf-8"?>
<paths>
    <cache-path name="cache" path="." />
    <!-- Flutter の systemTemp は code_cache になるので root-path で全体を許可 -->
    <root-path name="root" path="." />
</paths>
"""

MAIN_ACTIVITY = """package com.chako.store_app

import android.Manifest
import android.app.NotificationManager
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

class MainActivity : FlutterActivity() {
    private var ch: MethodChannel? = null

    /** chakostore://app/<タグ> からタグを取り出す */
    private fun tagOf(i: Intent?): String? {
        val u = i?.data ?: return null
        if (u.scheme != "chakostore") return null
        return u.lastPathSegment ?: u.host
    }

    // ストアを開いている最中に通知を押したとき
    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        val t = tagOf(intent) ?: return
        ch?.invokeMethod("link", t)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val c = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "chako/store")
        ch = c
        c.setMethodCallHandler { call, result ->
                when (call.method) {
                    // 通知から起動したときのタグ（一度渡したら消す）
                    "initial_link" -> {
                        val t = tagOf(intent)
                        if (t != null) intent = Intent(intent).setData(null)
                        result.success(t)
                    }
                    "info" -> {
                        val pkg = call.argument<String>("package") ?: ""
                        try {
                            val pi = packageManager.getPackageInfo(pkg, 0)
                            val code = if (Build.VERSION.SDK_INT >= 28) pi.longVersionCode else pi.versionCode.toLong()
                            result.success(
                                mapOf(
                                    "versionName" to (pi.versionName ?: ""),
                                    "versionCode" to code,
                                    "updated" to pi.lastUpdateTime
                                )
                            )
                        } catch (e: PackageManager.NameNotFoundException) {
                            result.success(null)
                        }
                    }
                    "install" -> {
                        val path = call.argument<String>("path") ?: ""
                        if (Build.VERSION.SDK_INT >= 26 && !packageManager.canRequestPackageInstalls()) {
                            val i = Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:" + packageName))
                            i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            startActivity(i)
                            result.success("need_permission")
                        } else {
                            val uri = FileProvider.getUriForFile(this, packageName + ".fileprovider", File(path))
                            val i = Intent(Intent.ACTION_VIEW)
                            i.setDataAndType(uri, "application/vnd.android.package-archive")
                            i.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
                            startActivity(i)
                            result.success("ok")
                        }
                    }
                    "launch" -> {
                        val pkg = call.argument<String>("package") ?: ""
                        val i = packageManager.getLaunchIntentForPackage(pkg)
                        if (i != null) {
                            i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            startActivity(i)
                            result.success(true)
                        } else {
                            result.success(false)
                        }
                    }
                    "uninstall" -> {
                        val pkg = call.argument<String>("package") ?: ""
                        val i = Intent(Intent.ACTION_DELETE, Uri.parse("package:" + pkg))
                        i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        startActivity(i)
                        result.success(true)
                    }
                    "dl_start" -> {
                        // 通知の許可（Android 13〜）。断られてもダウンロードは続く
                        if (Build.VERSION.SDK_INT >= 33 &&
                            checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) {
                            requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 7)
                        }
                        cancelDone()
                        val i = Intent(this, DownloadService::class.java)
                        i.putExtra("title", call.argument<String>("title") ?: "ダウンロード中")
                        i.putExtra("text", call.argument<String>("text") ?: "")
                        try {
                            ContextCompat.startForegroundService(this, i)
                            result.success(true)
                        } catch (e: Exception) {
                            result.success(false)
                        }
                    }
                    "dl_update" -> {
                        if (canNotify()) {
                            val n = DownloadService.build(this,
                                call.argument<String>("title") ?: "ダウンロード中",
                                call.argument<String>("text") ?: "",
                                call.argument<Int>("percent") ?: -1)
                            getSystemService(NotificationManager::class.java).notify(DownloadService.ID, n)
                        }
                        result.success(true)
                    }
                    "dl_stop" -> {
                        stopService(Intent(this, DownloadService::class.java))
                        result.success(true)
                    }
                    "dl_done" -> {
                        if (canNotify()) {
                            val n = DownloadService.buildDone(this,
                                call.argument<String>("title") ?: "ダウンロード完了",
                                call.argument<String>("text") ?: "")
                            getSystemService(NotificationManager::class.java).notify(DownloadService.DONE_ID, n)
                        }
                        result.success(true)
                    }
                    "dl_clear" -> {
                        cancelDone()
                        result.success(true)
                    }
                    else -> result.notImplemented()
                }
            }
    }

    private fun canNotify(): Boolean =
        Build.VERSION.SDK_INT < 33 ||
            checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED

    private fun cancelDone() {
        getSystemService(NotificationManager::class.java).cancel(DownloadService.DONE_ID)
    }
}
"""

DOWNLOAD_SERVICE = """package com.chako.store_app

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.wifi.WifiManager
import android.os.Build
import android.os.IBinder
import android.os.PowerManager
import androidx.core.app.NotificationCompat

/** ダウンロードの間だけ動く。通知を出してアプリを「使用中」扱いにし、裏に回っても通信を止めさせない */
class DownloadService : Service() {
    companion object {
        const val CH = "store_dl"
        const val ID = 4201
        const val DONE_ID = 4202

        private fun channel(c: Context) {
            if (Build.VERSION.SDK_INT >= 26) {
                val nm = c.getSystemService(NotificationManager::class.java)
                if (nm.getNotificationChannel(CH) == null) {
                    nm.createNotificationChannel(
                        NotificationChannel(CH, "ダウンロード", NotificationManager.IMPORTANCE_LOW))
                }
            }
        }

        private fun openApp(c: Context): PendingIntent {
            val i = c.packageManager.getLaunchIntentForPackage(c.packageName) ?: Intent()
            i.addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP)
            return PendingIntent.getActivity(c, 0, i,
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        }

        fun build(c: Context, title: String, text: String, percent: Int): Notification {
            channel(c)
            val b = NotificationCompat.Builder(c, CH)
                .setSmallIcon(android.R.drawable.stat_sys_download)
                .setContentTitle(title)
                .setContentText(text)
                .setOngoing(true)
                .setOnlyAlertOnce(true)
                .setSilent(true)
                .setCategory(NotificationCompat.CATEGORY_PROGRESS)
                .setContentIntent(openApp(c))
            if (percent < 0) b.setProgress(0, 0, true) else b.setProgress(100, percent, false)
            return b.build()
        }

        fun buildDone(c: Context, title: String, text: String): Notification {
            channel(c)
            return NotificationCompat.Builder(c, CH)
                .setSmallIcon(android.R.drawable.stat_sys_download_done)
                .setContentTitle(title)
                .setContentText(text)
                .setAutoCancel(true)
                .setContentIntent(openApp(c))
                .build()
        }
    }

    private var wake: PowerManager.WakeLock? = null
    private var wifi: WifiManager.WifiLock? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val n = build(this,
            intent?.getStringExtra("title") ?: "ダウンロード中",
            intent?.getStringExtra("text") ?: "", -1)
        if (Build.VERSION.SDK_INT >= 29) {
            startForeground(ID, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
        } else {
            startForeground(ID, n)
        }
        if (wake == null) {
            wake = (getSystemService(Context.POWER_SERVICE) as PowerManager)
                .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "store:dl").apply {
                    setReferenceCounted(false)
                    acquire(2 * 60 * 60 * 1000L)
                }
        }
        if (wifi == null) {
            try {
                @Suppress("DEPRECATION")
                wifi = (applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager)
                    .createWifiLock(WifiManager.WIFI_MODE_FULL_HIGH_PERF, "store:dl").apply {
                        setReferenceCounted(false)
                        acquire()
                    }
            } catch (e: Exception) {
            }
        }
        return START_NOT_STICKY
    }

    // アプリを履歴から消したらダウンロードも終わるので、通知も片付ける
    override fun onTaskRemoved(rootIntent: Intent?) {
        stopSelf()
    }

    // Android 15 の時間制限に達したとき
    override fun onTimeout(startId: Int) {
        stopSelf()
    }

    override fun onDestroy() {
        try { wake?.release() } catch (e: Exception) {}
        try { wifi?.release() } catch (e: Exception) {}
        wake = null
        wifi = null
        super.onDestroy()
    }
}
"""


def patch_sources():
    os.makedirs(XML_DIR, exist_ok=True)
    with open(os.path.join(XML_DIR, "file_paths.xml"), "w", encoding="utf-8") as f:
        f.write(FILE_PATHS)
    # flutter create の MainActivity は同じ場所に出来るので上書きする
    os.makedirs(KOTLIN_DIR, exist_ok=True)
    for name in os.listdir(KOTLIN_DIR):
        if name.endswith(".kt"):
            os.remove(os.path.join(KOTLIN_DIR, name))
    with open(os.path.join(KOTLIN_DIR, "MainActivity.kt"), "w", encoding="utf-8") as f:
        f.write(MAIN_ACTIVITY)
    with open(os.path.join(KOTLIN_DIR, "DownloadService.kt"), "w", encoding="utf-8") as f:
        f.write(DOWNLOAD_SERVICE)
    print("kotlin / xml: 作成しました")


INIT = """allprojects {
    afterEvaluate { p ->
        if (p.hasProperty('android')) {
            try {
                p.android { compileSdkVersion 36 }
            } catch (Throwable t) {
                println("compileSdk 変更を skip: " + p.name)
            }
        }
    }
}
"""


def patch_gradle_init():
    d = os.path.expanduser("~/.gradle/init.d")
    os.makedirs(d, exist_ok=True)
    with open(os.path.join(d, "compilesdk.gradle"), "w", encoding="utf-8") as f:
        f.write(INIT)
    print("gradle init: compileSdk を揃える設定を作成しました")


patch_manifest()
patch_sources()
patch_gradle_init()
