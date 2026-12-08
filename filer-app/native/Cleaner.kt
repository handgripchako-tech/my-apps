package com.chako.filer_app

import android.app.Activity
import android.app.AppOpsManager
import android.app.usage.StorageStatsManager
import android.app.usage.UsageStatsManager
import android.content.Context
import android.content.Intent
import android.content.pm.ApplicationInfo
import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.drawable.Drawable
import android.media.MediaScannerConnection
import android.media.ThumbnailUtils
import android.net.Uri
import android.os.Build
import android.os.Process
import android.os.storage.StorageManager
import android.provider.MediaStore
import android.provider.Settings
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.util.concurrent.Executors

/** 掃除画面で使う、Android 側でしか分からないこと（APKの中身・入っているアプリ） */
object Cleaner {
    fun handle(a: Activity, call: MethodCall, result: MethodChannel.Result): Boolean {
        when (call.method) {
            "apkInfo" -> {
                val paths = call.argument<List<String>>("paths") ?: listOf()
                bg(a, result) { paths.map { apkInfo(a, it) } }
            }
            "apps" -> bg(a, result) { mapOf("usage" to hasUsage(a), "list" to apps(a)) }
            "videoThumb" -> videoThumb(a, call.argument<String>("path") ?: "", result)
            "usageSettings" -> open(a, result, Intent(Settings.ACTION_USAGE_ACCESS_SETTINGS))
            "uninstall" -> open(a, result, Intent(Intent.ACTION_DELETE, Uri.parse("package:" + call.argument<String>("pkg"))))
            "appInfo" -> open(a, result, Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                Uri.parse("package:" + call.argument<String>("pkg"))))
            "mediaScan" -> {
                val paths = call.argument<List<String>>("paths") ?: listOf()
                if (paths.isNotEmpty()) MediaScannerConnection.scanFile(a.applicationContext, paths.toTypedArray(), null, null)
                result.success(true)
            }
            else -> return false
        }
        return true
    }

    private fun bg(a: Activity, result: MethodChannel.Result, work: () -> Any) {
        Thread {
            try {
                val r = work()
                a.runOnUiThread { result.success(r) }
            } catch (e: Throwable) {
                a.runOnUiThread { result.error("cleaner", e.message, null) }
            }
        }.start()
    }

    /** 動画の小さい絵。一覧で一度に呼ばれるので2本ずつ作る */
    private val thumbPool = Executors.newFixedThreadPool(2)

    @Suppress("DEPRECATION")
    private fun videoThumb(a: Activity, path: String, result: MethodChannel.Result) {
        thumbPool.execute {
            val data: ByteArray? = try {
                ThumbnailUtils.createVideoThumbnail(path, MediaStore.Images.Thumbnails.MICRO_KIND)?.let { b ->
                    val out = ByteArrayOutputStream()
                    b.compress(Bitmap.CompressFormat.JPEG, 80, out)
                    b.recycle()
                    out.toByteArray()
                }
            } catch (e: Throwable) {
                null
            }
            a.runOnUiThread { result.success(data) }
        }
    }

    private fun open(a: Activity, result: MethodChannel.Result, i: Intent) {
        try {
            a.startActivity(i)
            result.success("ok")
        } catch (e: Exception) {
            result.success("error:" + e.message)
        }
    }

    @Suppress("DEPRECATION")
    private fun code(p: PackageInfo): Long = if (Build.VERSION.SDK_INT >= 28) p.longVersionCode else p.versionCode.toLong()

    private fun png(d: Drawable?): ByteArray? {
        if (d == null) return null
        return try {
            val b = Bitmap.createBitmap(72, 72, Bitmap.Config.ARGB_8888)
            d.setBounds(0, 0, 72, 72)
            d.draw(Canvas(b))
            val out = ByteArrayOutputStream()
            b.compress(Bitmap.CompressFormat.PNG, 100, out)
            b.recycle()
            out.toByteArray()
        } catch (e: Throwable) {
            null
        }
    }

    @Suppress("DEPRECATION")
    private fun apkInfo(c: Context, path: String): Map<String, Any?> {
        val pm = c.packageManager
        val pi = try { pm.getPackageArchiveInfo(path, 0) } catch (e: Exception) { null }
            ?: return mapOf("path" to path)
        val ai = pi.applicationInfo
        var label: String? = null
        var icon: ByteArray? = null
        if (ai != null) {
            ai.sourceDir = path
            ai.publicSourceDir = path
            label = try { ai.loadLabel(pm).toString() } catch (e: Exception) { null }
            icon = try { png(ai.loadIcon(pm)) } catch (e: Exception) { null }
        }
        val inst = try { pm.getPackageInfo(pi.packageName, 0) } catch (e: Exception) { null }
        return mapOf(
            "path" to path, "pkg" to pi.packageName, "label" to label, "icon" to icon,
            "vName" to pi.versionName, "vCode" to code(pi),
            "instName" to inst?.versionName, "instCode" to (if (inst == null) null else code(inst)))
    }

    @Suppress("DEPRECATION")
    private fun hasUsage(c: Context): Boolean {
        val ops = c.getSystemService(Context.APP_OPS_SERVICE) as AppOpsManager
        val mode = if (Build.VERSION.SDK_INT >= 29)
            ops.unsafeCheckOpNoThrow(AppOpsManager.OPSTR_GET_USAGE_STATS, Process.myUid(), c.packageName)
        else ops.checkOpNoThrow(AppOpsManager.OPSTR_GET_USAGE_STATS, Process.myUid(), c.packageName)
        return mode == AppOpsManager.MODE_ALLOWED
    }

    /** 自分で入れたアプリ（システムアプリ以外） */
    @Suppress("DEPRECATION")
    private fun apps(c: Context): List<Map<String, Any?>> {
        val pm: PackageManager = c.packageManager
        val usage = hasUsage(c)
        val lastUsed = HashMap<String, Long>()
        if (usage) {
            try {
                val usm = c.getSystemService(Context.USAGE_STATS_SERVICE) as UsageStatsManager
                val now = System.currentTimeMillis()
                for ((k, v) in usm.queryAndAggregateUsageStats(now - 365L * 24 * 3600 * 1000, now)) lastUsed[k] = v.lastTimeUsed
            } catch (e: Exception) {
            }
        }
        val out = ArrayList<Map<String, Any?>>()
        for (p in pm.getInstalledPackages(0)) {
            val ai = p.applicationInfo ?: continue
            if (ai.flags and ApplicationInfo.FLAG_SYSTEM != 0 && ai.flags and ApplicationInfo.FLAG_UPDATED_SYSTEM_APP == 0) continue
            if (p.packageName == c.packageName) continue
            var size = 0L
            if (usage && Build.VERSION.SDK_INT >= 26) {
                try {
                    val ssm = c.getSystemService(Context.STORAGE_STATS_SERVICE) as StorageStatsManager
                    val st = ssm.queryStatsForPackage(StorageManager.UUID_DEFAULT, p.packageName, Process.myUserHandle())
                    size = st.appBytes + st.dataBytes + st.cacheBytes
                } catch (e: Exception) {
                }
            }
            val label = try { ai.loadLabel(pm).toString() } catch (e: Exception) { p.packageName }
            val icon = try { png(ai.loadIcon(pm)) } catch (e: Exception) { null }
            out.add(mapOf("pkg" to p.packageName, "label" to label, "version" to p.versionName, "size" to size,
                "lastUsed" to (lastUsed[p.packageName] ?: 0L), "installed" to p.firstInstallTime, "icon" to icon))
        }
        return out
    }
}
