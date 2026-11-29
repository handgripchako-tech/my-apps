package com.chako.rgss

import android.app.Activity
import android.app.AlertDialog
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.view.InputDevice
import android.view.KeyEvent
import android.view.SurfaceHolder
import android.view.SurfaceView
import android.view.View
import android.view.WindowInsets
import android.view.WindowInsetsController
import android.view.WindowManager
import android.widget.FrameLayout
import android.widget.Toast
import java.io.File

/** ゲーム画面。別プロセス（:game）で動かし、終わったらプロセスごと閉じる */
class GameActivity : Activity(), SurfaceHolder.Callback {

    private val ui = Handler(Looper.getMainLooper())
    private lateinit var pad: PadView
    private var finished = false

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        val ini = intent.getStringExtra("ini")
        if (ini == null || !File(ini).exists()) {
            Toast.makeText(this, "ゲームが見つかりません", Toast.LENGTH_LONG).show()
            finish()
            return
        }

        val root = FrameLayout(this)
        val sv = SurfaceView(this)
        sv.holder.addCallback(this)
        root.addView(sv, FrameLayout.LayoutParams(-1, -1))
        pad = PadView(this)
        root.addView(pad, FrameLayout.LayoutParams(-1, -1))
        setContentView(root)
        hideBars()

        Paths.ensure()
        installCompat()
        val core = File(applicationInfo.nativeLibraryDir, "libmkxpz.so").path
        Native.nStart(core, ini, Paths.system.path, Paths.saves.path, Paths.log.path)
        ui.post(watch)
    }

    // コアの状態を見張って、失敗・終了ならこの画面を閉じる
    private val watch = object : Runnable {
        override fun run() {
            when (Native.nState()) {
                2 -> {
                    Toast.makeText(this@GameActivity,
                        "起動に失敗しました（記録: ${Paths.log.path}）", Toast.LENGTH_LONG).show()
                    quit()
                }
                3 -> quit()
                else -> {
                    Native.nTakeMessage()?.let { showMessage(it) }
                    ui.postDelayed(this, 300)
                }
            }
        }
    }

    // ゲームのエラーなど、コアからのメッセージを画面に出す
    private fun showMessage(m: String) {
        if (isFinishing) return
        AlertDialog.Builder(this)
            .setTitle("ゲームからのメッセージ")
            .setMessage(m + "\n\n（詳しくは ${Paths.log.path}）")
            .setPositiveButton("閉じる", null)
            .setNegativeButton("ゲームを終了") { _, _ -> quit() }
            .show()
    }

    // 古い Ruby 用の互換スクリプトを、コアが読む場所に毎回置く
    private fun installCompat() {
        try {
            val dir = File(Paths.system, "mkxp-z/Scripts/Preload")
            dir.mkdirs()
            assets.open("chako_compat.rb").use { i ->
                File(dir, "chako_compat.rb").outputStream().use { o -> i.copyTo(o) }
            }
        } catch (e: Exception) {
            Toast.makeText(this, "互換スクリプトを置けませんでした: ${e.message}", Toast.LENGTH_LONG).show()
        }
    }

    private fun hideBars() {
        window.setDecorFitsSystemWindows(false)
        window.insetsController?.let {
            it.hide(WindowInsets.Type.systemBars())
            it.systemBarsBehavior = WindowInsetsController.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
        }
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus) hideBars()
    }

    override fun onResume() {
        super.onResume()
        Native.nPause(false)
    }

    override fun onPause() {
        super.onPause()
        Native.nPause(true)
    }

    override fun surfaceCreated(holder: SurfaceHolder) {}

    override fun surfaceChanged(holder: SurfaceHolder, format: Int, width: Int, height: Int) {
        Native.nSetSurface(holder.surface)
    }

    override fun surfaceDestroyed(holder: SurfaceHolder) {
        Native.nSetSurface(null)
        Native.nWaitSurface()
    }

    @Deprecated("Deprecated in Java")
    override fun onBackPressed() {
        AlertDialog.Builder(this)
            .setMessage("ゲームを終了しますか？\n（セーブしていない進行は失われます）")
            .setPositiveButton("終了") { _, _ -> quit() }
            .setNegativeButton("続ける", null)
            .show()
    }

    private fun quit() {
        if (finished) return
        finished = true
        ui.removeCallbacks(watch)
        finish()
    }

    override fun onDestroy() {
        super.onDestroy()
        if (isFinishing) {
            Native.nStop()
            // コアは同じプロセスで2回目の起動ができないので、プロセスごと終える
            ui.postDelayed({ android.os.Process.killProcess(android.os.Process.myPid()) }, 200)
        }
    }

    // ---- ゲームパッド・キーボード ----
    private fun keyToJoy(code: Int): Int = when (code) {
        KeyEvent.KEYCODE_DPAD_UP, KeyEvent.KEYCODE_W -> Native.UP
        KeyEvent.KEYCODE_DPAD_DOWN, KeyEvent.KEYCODE_S -> Native.DOWN
        KeyEvent.KEYCODE_DPAD_LEFT, KeyEvent.KEYCODE_A -> Native.LEFT
        KeyEvent.KEYCODE_DPAD_RIGHT, KeyEvent.KEYCODE_D -> Native.RIGHT
        KeyEvent.KEYCODE_BUTTON_A, KeyEvent.KEYCODE_ENTER, KeyEvent.KEYCODE_SPACE, KeyEvent.KEYCODE_Z,
        KeyEvent.KEYCODE_DPAD_CENTER -> Native.A
        KeyEvent.KEYCODE_BUTTON_B, KeyEvent.KEYCODE_X, KeyEvent.KEYCODE_ESCAPE -> Native.B
        KeyEvent.KEYCODE_BUTTON_X, KeyEvent.KEYCODE_SHIFT_LEFT, KeyEvent.KEYCODE_SHIFT_RIGHT -> Native.X
        KeyEvent.KEYCODE_BUTTON_Y -> Native.Y
        KeyEvent.KEYCODE_BUTTON_L1, KeyEvent.KEYCODE_Q -> Native.L
        KeyEvent.KEYCODE_BUTTON_R1 -> Native.R
        else -> -1
    }

    override fun dispatchKeyEvent(event: KeyEvent): Boolean {
        val id = keyToJoy(event.keyCode)
        if (id >= 0) {
            when (event.action) {
                KeyEvent.ACTION_DOWN -> Native.nJoy(id, true)
                KeyEvent.ACTION_UP -> Native.nJoy(id, false)
            }
            // パッドを使い始めたら画面のボタンは隠す
            if (event.source and InputDevice.SOURCE_GAMEPAD == InputDevice.SOURCE_GAMEPAD) {
                pad.visibility = View.GONE
            }
            return true
        }
        return super.dispatchKeyEvent(event)
    }
}
