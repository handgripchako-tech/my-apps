package com.chako.approve

import android.accessibilityservice.AccessibilityService
import android.os.Bundle
import android.content.Intent
import android.app.PendingIntent
import android.app.Activity
import android.annotation.SuppressLint
import android.content.ClipData
import android.content.ClipboardManager
import android.content.ContentProvider
import android.content.ContentValues
import android.content.Context
import android.database.Cursor
import android.database.MatrixCursor
import android.graphics.Bitmap
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.ParcelFileDescriptor
import android.os.VibrationEffect
import android.os.Vibrator
import android.provider.OpenableColumns
import android.service.quicksettings.TileService
import android.util.Log
import android.view.Display
import android.widget.Toast
import java.io.ByteArrayOutputStream
import kotlin.concurrent.thread

private const val AUTHORITY = "com.chako.approve.shot"
private const val LONG_SIDE = 1568

/** 直近の1枚だけをメモリに持つ。ファイルには保存しない。 */
object Shot {
    @Volatile
    var png: ByteArray? = null

    /** 撮る間、浮きボタンを消すための窓口（true で隠す）。 */
    var hide: ((Boolean) -> Unit)? = null

    private fun done() = Handler(Looper.getMainLooper()).post { hide?.invoke(false) }

    fun take(service: AccessibilityService, wait: Long = 900) {
        if (Build.VERSION.SDK_INT < 31) return toast(service, "この端末では使えません")
        // 通知パネルが閉じ終わるのを待ってから撮る
        hide?.invoke(true)
        Handler(Looper.getMainLooper()).postDelayed({
            runCatching {
                service.takeScreenshot(Display.DEFAULT_DISPLAY, service.mainExecutor,
                    object : AccessibilityService.TakeScreenshotCallback {
                        override fun onSuccess(shot: AccessibilityService.ScreenshotResult) {
                            val buffer = shot.hardwareBuffer
                            val soft = Bitmap.wrapHardwareBuffer(buffer, shot.colorSpace)
                                ?.copy(Bitmap.Config.ARGB_8888, false)
                            buffer.close()
                            done()
                            if (soft == null) return toast(service, "撮れませんでした")
                            thread { keep(service, soft) }
                        }

                        override fun onFailure(code: Int) {
                            done()
                            toast(service, "撮れませんでした（$code）")
                        }
                    })
            }.onFailure {
                done()
                toast(service, "ユーザー補助を一度オフにして、オンに直してください")
            }
        }, wait)
    }

    /** 小さくしてから（Claude の使用量を抑える）クリップボードへ。 */
    private fun keep(c: Context, full: Bitmap) {
        val scale = minOf(1f, LONG_SIDE.toFloat() / maxOf(full.width, full.height))
        val small = Bitmap.createScaledBitmap(full, (full.width * scale).toInt(), (full.height * scale).toInt(), true)
        val bytes = ByteArrayOutputStream().also { small.compress(Bitmap.CompressFormat.PNG, 100, it) }.toByteArray()
        png = bytes
        Handler(Looper.getMainLooper()).post {
            // 撮るたびに別のアドレスにして、前の画像が使い回されないようにする
            val uri = Uri.parse("content://$AUTHORITY/shot-${System.currentTimeMillis()}.png")
            c.getSystemService(ClipboardManager::class.java)
                .setPrimaryClip(ClipData.newUri(c.contentResolver, "スクショ", uri))
            @Suppress("DEPRECATION")
            c.getSystemService(Vibrator::class.java)
                .vibrate(VibrationEffect.createOneShot(80, VibrationEffect.DEFAULT_AMPLITUDE))
            Log.i("Shot", "copied ${small.width}x${small.height} ${bytes.size} bytes")
            toast(c, "スクショをコピーしました")
        }
    }

    private fun toast(c: Context, t: String) = Toast.makeText(c, t, Toast.LENGTH_SHORT).show()
}

/** 通知パネルの「撮る」。 */
class ShotTile : TileService() {
    override fun onClick() {
        val service = PasteService.instance
        if (service == null) Toast.makeText(this, "承認ボタンのユーザー補助をオンにしてください", Toast.LENGTH_LONG).show()
        else {
            close()
            Shot.take(service)
        }
    }

    // 通知パネルは、透明な画面を一瞬開くと確実に閉じる
    @Suppress("DEPRECATION")
    @SuppressLint("StartActivityAndCollapseDeprecated")
    private fun close() {
        val intent = Intent(this, CloseShadeActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        if (Build.VERSION.SDK_INT >= 34)
            startActivityAndCollapse(PendingIntent.getActivity(this, 0, intent, PendingIntent.FLAG_IMMUTABLE))
        else startActivityAndCollapse(intent)
    }
}

/** 開いてすぐ閉じる。 */
class CloseShadeActivity : Activity() {
    override fun onCreate(state: Bundle?) {
        super.onCreate(state)
        finish()
    }
}

/** 貼り付け先に、メモリの画像を渡す。 */
class ShotProvider : ContentProvider() {
    override fun onCreate() = true
    override fun getType(uri: Uri) = "image/png"

    override fun query(uri: Uri, projection: Array<String>?, selection: String?,
                       args: Array<String>?, sort: String?): Cursor {
        val columns = projection ?: arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE)
        return MatrixCursor(columns).apply {
            addRow(columns.map {
                when (it) {
                    OpenableColumns.DISPLAY_NAME -> uri.lastPathSegment
                    OpenableColumns.SIZE -> Shot.png?.size
                    else -> null
                }
            })
        }
    }

    override fun openFile(uri: Uri, mode: String): ParcelFileDescriptor {
        val bytes = Shot.png ?: throw java.io.FileNotFoundException("画像がありません")
        val (read, write) = ParcelFileDescriptor.createPipe()
        thread {
            // 相手が途中で閉じても落ちないようにする
            runCatching { ParcelFileDescriptor.AutoCloseOutputStream(write).use { it.write(bytes) } }
        }
        return read
    }

    override fun insert(uri: Uri, values: ContentValues?): Uri? = null
    override fun delete(uri: Uri, selection: String?, args: Array<String>?) = 0
    override fun update(uri: Uri, values: ContentValues?, selection: String?, args: Array<String>?) = 0
}
