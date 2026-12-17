#!/usr/bin/env python3
"""flutter create で作った android/ に、ファイルマネージャに必要な設定を足す。
(GitHub Actions から filer-app/ で実行する)
 - 通信(INTERNET)・全ファイルへのアクセス・APKインストールの許可
 - 自宅サーバー（Tailscale の http://100.x.x.x:5000）へ平文で繋ぐ許可
 - アプリ名を「ファイルマネージャ」に
 - 他のアプリでファイルを開く・共有するための FileProvider
 - MainActivity に root / hasAll / requestAll / storage / open / share のチャンネル
 - 他のアプリの「ファイルを選ぶ」の候補に出る・「共有」で受け取る（intent-filter）
 - 部品(プラグイン)の compileSdk を 36 に揃える Gradle 初期スクリプト
"""
import os
import re
import shutil
import sys

MANIFEST = "android/app/src/main/AndroidManifest.xml"
KOTLIN_DIR = "android/app/src/main/kotlin/com/chako/filer_app"
XML_DIR = "android/app/src/main/res/xml"

PERMS = [
    "android.permission.INTERNET",
    "android.permission.MANAGE_EXTERNAL_STORAGE",
    "android.permission.READ_EXTERNAL_STORAGE",
    "android.permission.WRITE_EXTERNAL_STORAGE",
    "android.permission.REQUEST_INSTALL_PACKAGES",
    "android.permission.FOREGROUND_SERVICE",
    "android.permission.FOREGROUND_SERVICE_SPECIAL_USE",
    "android.permission.POST_NOTIFICATIONS",
    "android.permission.WAKE_LOCK",
    # 掃除: APKがインストール済みか調べる・アンインストール画面・アプリの容量と最後に使った日
    "android.permission.QUERY_ALL_PACKAGES",
    "android.permission.REQUEST_DELETE_PACKAGES",
    "android.permission.PACKAGE_USAGE_STATS",
]

SERVICE = """<service
            android:name=".ShareService"
            android:exported="false"
            android:foregroundServiceType="specialUse">
            <property
                android:name="android.app.PROPERTY_SPECIAL_USE_FGS_SUBTYPE"
                android:value="share storage with my own device over VPN" />
        </service>
        <service
            android:name=".TransferService"
            android:exported="false"
            android:foregroundServiceType="specialUse">
            <property
                android:name="android.app.PROPERTY_SPECIAL_USE_FGS_SUBTYPE"
                android:value="copy and move files between my own devices and server" />
        </service>
        """

PROVIDER = """<provider
            android:name="androidx.core.content.FileProvider"
            android:authorities="${applicationId}.fileprovider"
            android:exported="false"
            android:grantUriPermissions="true">
            <meta-data
                android:name="android.support.FILE_PROVIDER_PATHS"
                android:resource="@xml/file_paths" />
        </provider>
        """


FILTERS = """    <intent-filter>
                <action android:name="android.intent.action.GET_CONTENT"/>
                <category android:name="android.intent.category.DEFAULT"/>
                <category android:name="android.intent.category.OPENABLE"/>
                <data android:mimeType="*/*"/>
            </intent-filter>
            <intent-filter>
                <action android:name="android.intent.action.SEND"/>
                <action android:name="android.intent.action.SEND_MULTIPLE"/>
                <category android:name="android.intent.category.DEFAULT"/>
                <data android:mimeType="*/*"/>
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
    s = re.sub(r'android:label="[^"]*"', 'android:label="ファイルマネージャ"', s, count=1)
    if "usesCleartextTraffic" not in s:
        s = s.replace("<application", '<application android:usesCleartextTraffic="true"', 1)
    if "FileProvider" not in s:
        s = s.replace("</application>", PROVIDER + "</application>", 1)
    if "GET_CONTENT" not in s:
        if s.count("</activity>") != 1:
            sys.exit("manifest: </activity> の位置が想定と違います")
        s = s.replace("</activity>", FILTERS + "</activity>", 1)
    if "ShareService" not in s:
        s = s.replace("</application>", SERVICE + "</application>", 1)
    open(MANIFEST, "w", encoding="utf-8").write(s)
    print("manifest: 設定を追加しました")


FILE_PATHS = """<?xml version="1.0" encoding="utf-8"?>
<paths>
    <cache-path name="cache" path="." />
    <!-- 端末のどこのファイルでも開く・共有できるように root-path で全体を許可 -->
    <root-path name="root" path="." />
</paths>
"""

MAIN_ACTIVITY = """package com.chako.filer_app

import android.Manifest
import android.app.Activity
import android.content.ClipData
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.StatFs
import android.os.storage.StorageManager
import android.provider.OpenableColumns
import android.provider.Settings
import android.webkit.MimeTypeMap
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

class MainActivity : FlutterActivity() {

    private var startedJob = false
    private val thumbPool = java.util.concurrent.Executors.newSingleThreadExecutor()

    override fun onDestroy() {
        // この画面で始めた転送は、画面が閉じると続けられない
        if (startedJob && isFinishing) TransferService.abort(applicationContext)
        super.onDestroy()
    }

    private fun hasAll(): Boolean {
        return if (Build.VERSION.SDK_INT >= 30) {
            Environment.isExternalStorageManager()
        } else {
            checkSelfPermission(Manifest.permission.WRITE_EXTERNAL_STORAGE) == PackageManager.PERMISSION_GRANTED
        }
    }

    private fun launchMode(): String {
        // 最近使ったアプリから開き直したときは、ふつうの起動にする
        if ((intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY) != 0) return "main"
        return when (intent.action) {
            Intent.ACTION_GET_CONTENT -> "pick"
            Intent.ACTION_SEND, Intent.ACTION_SEND_MULTIPLE -> "save"
            else -> "main"
        }
    }

    private fun safeName(raw: String?, mime: String?): String {
        var n = (raw ?: "").replace('/', '_').replace('\\\\', '_').replace('\\u0000', '_').trim()
        if (n.isEmpty() || n == "." || n == "..") n = "file"
        if (!n.contains('.') && mime != null) {
            val e = MimeTypeMap.getSingleton().getExtensionFromMimeType(mime)
            if (e != null) n = n + "." + e
        }
        return if (n.length > 120) n.takeLast(120) else n
    }

    private fun unique(dir: File, name: String): File {
        var f = File(dir, name)
        var i = 1
        while (f.exists()) {
            f = File(dir, "(" + i + ") " + name)
            i++
        }
        return f
    }

    @Suppress("DEPRECATION")
    private fun sharedUris(): List<Uri> {
        val out = ArrayList<Uri>()
        if (intent.action == Intent.ACTION_SEND_MULTIPLE) {
            intent.getParcelableArrayListExtra<Uri>(Intent.EXTRA_STREAM)?.let { out.addAll(it) }
        } else {
            intent.getParcelableExtra<Uri>(Intent.EXTRA_STREAM)?.let { out.add(it) }
        }
        return out
    }

    // 共有で届いたものを、いったんキャッシュに写す
    private fun copyIncoming(): List<String> {
        val base = File(cacheDir, "incoming")
        base.listFiles()?.forEach {
            if (System.currentTimeMillis() - it.lastModified() > 86400000L) it.deleteRecursively()
        }
        val dir = File(base, System.currentTimeMillis().toString())
        dir.mkdirs()
        val out = ArrayList<String>()
        val uris = sharedUris()
        for (u in uris) {
            // このアプリ自身の中身を指すものは受け取らない
            if (u.scheme != "content" || u.authority == packageName + ".fileprovider") continue
            var name: String? = null
            contentResolver.query(u, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { c ->
                if (c.moveToFirst()) name = c.getString(0)
            }
            val f = unique(dir, safeName(name ?: u.lastPathSegment, contentResolver.getType(u)))
            val input = contentResolver.openInputStream(u) ?: continue
            input.use { i -> f.outputStream().use { o -> i.copyTo(o) } }
            out.add(f.absolutePath)
        }
        if (uris.isEmpty()) {
            val text = intent.getCharSequenceExtra(Intent.EXTRA_TEXT)?.toString()
            if (text != null) {
                val stamp = java.text.SimpleDateFormat("yyyyMMdd_HHmmss", java.util.Locale.US).format(java.util.Date())
                val f = File(dir, "共有テキスト_" + stamp + ".txt")
                f.writeText(text)
                out.add(f.absolutePath)
            }
        }
        return out
    }

    private fun pickDone(paths: List<String>) {
        val uris = paths.map { FileProvider.getUriForFile(this, packageName + ".fileprovider", File(it)) }
        val data = Intent()
        data.data = uris[0]
        val clip = ClipData.newUri(contentResolver, "file", uris[0])
        for (u in uris.drop(1)) clip.addItem(ClipData.Item(u))
        data.clipData = clip
        data.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        setResult(Activity.RESULT_OK, data)
        finish()
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "chako/filer").setMethodCallHandler { call, result ->
            when (call.method) {
                "intentInfo" -> result.success(mapOf(
                    "mode" to launchMode(),
                    "multiple" to intent.getBooleanExtra(Intent.EXTRA_ALLOW_MULTIPLE, false),
                    "mime" to (intent.type ?: "*/*")))
                "incoming" -> Thread {
                    try {
                        val l = copyIncoming()
                        runOnUiThread { result.success(l) }
                    } catch (e: Exception) {
                        runOnUiThread { result.error("incoming", e.message, null) }
                    }
                }.start()
                "pickDone" -> {
                    try {
                        pickDone(call.argument<List<String>>("paths") ?: listOf())
                        result.success("ok")
                    } catch (e: Exception) {
                        result.success("error:" + e.message)
                    }
                }
                "close" -> {
                    result.success(true)
                    finish()
                }
                "root" -> result.success(Environment.getExternalStorageDirectory().absolutePath)
                "hasAll" -> result.success(hasAll())
                "requestAll" -> {
                    if (Build.VERSION.SDK_INT >= 30) {
                        try {
                            val i = Intent(Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION, Uri.parse("package:" + packageName))
                            startActivity(i)
                        } catch (e: Exception) {
                            startActivity(Intent(Settings.ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION))
                        }
                    } else {
                        requestPermissions(
                            arrayOf(Manifest.permission.READ_EXTERNAL_STORAGE, Manifest.permission.WRITE_EXTERNAL_STORAGE), 1)
                    }
                    result.success(true)
                }
                "storage" -> {
                    val path = call.argument<String>("path") ?: "/"
                    try {
                        val s = StatFs(path)
                        result.success(mapOf("total" to s.totalBytes, "free" to s.availableBytes))
                    } catch (e: Exception) {
                        result.success(null)
                    }
                }
                "volumes" -> {
                    // 挿してある USBメモリ・SDカード
                    val out = ArrayList<Map<String, Any>>()
                    val sm = getSystemService(StorageManager::class.java)
                    for (v in sm.storageVolumes) {
                        if (v.isPrimary || !v.isRemovable) continue
                        if (v.state != Environment.MEDIA_MOUNTED && v.state != Environment.MEDIA_MOUNTED_READ_ONLY) continue
                        try {
                            val dir = (if (Build.VERSION.SDK_INT >= 30) v.directory else v.uuid?.let { File("/storage/" + it) })
                                ?: continue
                            val s = StatFs(dir.absolutePath)
                            out.add(mapOf("name" to v.getDescription(this), "path" to dir.absolutePath,
                                "total" to s.totalBytes, "free" to s.availableBytes))
                        } catch (e: Exception) {
                        }
                    }
                    result.success(out)
                }
                "open" -> {
                    val path = call.argument<String>("path") ?: ""
                    val mime = call.argument<String>("mime") ?: "*/*"
                    try {
                        if (mime == "application/vnd.android.package-archive" &&
                            Build.VERSION.SDK_INT >= 26 && !packageManager.canRequestPackageInstalls()) {
                            val i = Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:" + packageName))
                            i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            startActivity(i)
                            result.success("need_permission")
                        } else {
                            val uri = FileProvider.getUriForFile(this, packageName + ".fileprovider", File(path))
                            val i = Intent(Intent.ACTION_VIEW)
                            i.setDataAndType(uri, mime)
                            i.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
                            startActivity(i)
                            result.success("ok")
                        }
                    } catch (e: Exception) {
                        result.success("error:" + e.message)
                    }
                }
                "openUrl" -> {
                    // サーバーの動画を、落とさずにそのまま再生アプリへ渡す
                    try {
                        val i = Intent(Intent.ACTION_VIEW)
                        i.setDataAndType(Uri.parse(call.argument<String>("url")), call.argument<String>("mime") ?: "video/*")
                        i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        startActivity(i)
                        result.success("ok")
                    } catch (e: Exception) {
                        result.success("error:" + e.message)
                    }
                }
                "share" -> {
                    val paths = call.argument<List<String>>("paths") ?: listOf()
                    try {
                        val uris = ArrayList<Uri>()
                        for (p in paths) {
                            uris.add(FileProvider.getUriForFile(this, packageName + ".fileprovider", File(p)))
                        }
                        val i = if (uris.size == 1) {
                            val one = Intent(Intent.ACTION_SEND)
                            one.putExtra(Intent.EXTRA_STREAM, uris[0])
                            one
                        } else {
                            val many = Intent(Intent.ACTION_SEND_MULTIPLE)
                            many.putParcelableArrayListExtra(Intent.EXTRA_STREAM, uris)
                            many
                        }
                        i.type = "*/*"
                        i.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                        val c = Intent.createChooser(i, "共有")
                        c.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        startActivity(c)
                        result.success("ok")
                    } catch (e: Exception) {
                        result.success("error:" + e.message)
                    }
                }
                "jobStart" -> {
                    if (Build.VERSION.SDK_INT >= 33 &&
                        checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) {
                        requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 2)
                    }
                    startedJob = true
                    try {
                        TransferService.start(applicationContext, call.argument<String>("title") ?: "")
                        result.success(false)
                    } catch (e: Exception) {
                        result.error("job", e.message, null)
                    }
                }
                "jobUpdate" -> result.success(TransferService.update(applicationContext,
                    call.argument<String>("title") ?: "", call.argument<String>("text") ?: "",
                    call.argument<Int>("percent") ?: -1))
                "jobEnd" -> {
                    TransferService.end(applicationContext,
                        call.argument<String>("title") ?: "", call.argument<String>("text") ?: "",
                        call.argument<Boolean>("show") == true, call.argument<Boolean>("more") == true)
                    result.success(false)
                }
                "background" -> result.success(moveTaskToBack(true))
                "thumb" -> {
                    val path = call.argument<String>("path") ?: ""
                    thumbPool.execute {
                        val b = Thumbs.make(File(path))
                        runOnUiThread { result.success(b) }
                    }
                }
                "shareInfo" -> result.success(ShareService.info(this))
                "shareStart" -> {
                    if (Build.VERSION.SDK_INT >= 33 &&
                        checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) {
                        requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 2)
                    }
                    ShareService.start(this)
                    result.success(true)
                }
                "shareStop" -> {
                    ShareService.stop(this)
                    result.success(true)
                }
                else -> if (!Extractor.handle(call, result) && !Cleaner.handle(this, call, result)) result.notImplemented()
            }
        }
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
    for name in ("Cleaner.kt", "Extractor.kt"):
        shutil.copy(os.path.join("native", name), os.path.join(KOTLIN_DIR, name))
    # 共有サーバー（Java）は native/ にあるものを入れる
    java_dir = "android/app/src/main/java/com/chako/filer_app"
    os.makedirs(java_dir, exist_ok=True)
    for name in ("FmServer.java", "ShareService.java", "TransferService.java", "Thumbs.java"):
        shutil.copy(os.path.join("native", name), os.path.join(java_dir, name))
    print("kotlin / java / xml: 作成しました")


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


# 解凍に使うライブラリ
LIBS = [
    "net.lingala.zip4j:zip4j:2.11.5",
    "org.apache.commons:commons-compress:1.27.1",
    "org.tukaani:xz:1.10",
    "com.github.junrar:junrar:7.5.5",
]

# 使わない追加部品（zstd など）が無いことで、縮小処理が止まらないように
PROGUARD = """-dontwarn org.apache.commons.**
-dontwarn org.brotli.**
-dontwarn com.github.luben.**
-dontwarn org.objectweb.asm.**
-dontwarn org.slf4j.**
-keep class org.apache.commons.compress.** { *; }
-keep class com.github.junrar.** { *; }
-keep class net.lingala.zip4j.** { *; }
"""


def patch_libs():
    kts = "android/app/build.gradle.kts"
    path = kts if os.path.exists(kts) else "android/app/build.gradle"
    with open(path, "a", encoding="utf-8") as f:
        f.write("\ndependencies {\n%s}\n" % "".join('    implementation("%s")\n' % x for x in LIBS))
    with open("android/app/proguard-rules.pro", "a", encoding="utf-8") as f:
        f.write(PROGUARD)
    print("gradle: 解凍用のライブラリを追加しました")


patch_manifest()
patch_libs()
patch_sources()
patch_gradle_init()
