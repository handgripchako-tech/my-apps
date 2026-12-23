package com.chako.rgss

import android.content.Context
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.view.MotionEvent
import android.view.View
import kotlin.math.hypot

/** 画面に重ねるタッチ用の操作ボタン（左: 十字キー、右: 決定・キャンセル・ダッシュ） */
class PadView(
    ctx: Context,
    /** ボタンの外のタッチを下の画面へ通す（MV/MZ はタップで操作できるため） */
    private val passThrough: Boolean = false,
    private val send: (Int, Boolean) -> Unit = { id, down -> Native.nJoy(id, down) },
) : View(ctx) {

    companion object {
        const val PAGE_UP = 10    // L（Q）
        const val PAGE_DOWN = 11  // R（W）
        const val AUTO = 15       // オート戦闘（ゲームのキーではない）
    }

    private class Btn(val id: Int, val label: String) {
        var x = 0f
        var y = 0f
    }

    private val d = resources.displayMetrics.density
    private val padR = 72 * d
    private val btnR = 34 * d
    private val margin = 28 * d
    private var padX = 0f
    private var padY = 0f
    // MV/MZ（passThrough）だけ、オートと L/R（Q/W）を足す
    private val btns = listOf(Btn(Native.A, "決定"), Btn(Native.B, "キャンセル"), Btn(Native.X, "ダッシュ")) +
        if (passThrough) listOf(Btn(AUTO, "オート"), Btn(PAGE_UP, "L (Q)"), Btn(PAGE_DOWN, "R (W)")) else emptyList()

    private val fill = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.argb(70, 255, 255, 255) }
    private val press = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.argb(140, 255, 255, 255) }
    private val ring = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        strokeWidth = 2 * d
        color = Color.argb(120, 255, 255, 255)
    }
    private val label = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = Color.argb(200, 255, 255, 255)
        textAlign = Paint.Align.CENTER
        textSize = 13 * d
    }

    private var state = 0  // 今押しているボタン（ビット）

    override fun onSizeChanged(w: Int, h: Int, ow: Int, oh: Int) {
        padX = margin + padR
        padY = h - margin - padR
        val bx = w - margin - btnR
        val by = h - margin - btnR
        btns[0].x = bx; btns[0].y = by - btnR * 1.4f                       // 決定（右）
        btns[1].x = bx - btnR * 2.5f; btns[1].y = by                       // キャンセル（左下）
        btns[2].x = bx - btnR * 2.5f; btns[2].y = by - btnR * 2.8f         // ダッシュ（左上）
        if (passThrough) {
            btns[3].x = bx; btns[3].y = by - btnR * 4.2f                   // オート（決定の上）
            val sy = maxOf(btnR * 2.2f, h * 0.2f)                          // L/R は左右の上の方
            btns[4].x = margin + btnR; btns[4].y = sy
            btns[5].x = bx; btns[5].y = sy
            if (h > w) {   // 縦画面: 上はゲームと会話欄なので、L/R は下の操作欄にまとめる
                btns[4].y = h - 250 * d
                btns[5].x = bx - btnR * 2.5f; btns[5].y = h - 250 * d
            }
        }
    }

    override fun onDraw(c: Canvas) {
        // 十字キー
        c.drawCircle(padX, padY, padR, fill)
        c.drawCircle(padX, padY, padR, ring)
        val a = padR * 0.62f
        for ((dx, dy, id) in listOf(Triple(0f, -a, Native.UP), Triple(0f, a, Native.DOWN),
                Triple(-a, 0f, Native.LEFT), Triple(a, 0f, Native.RIGHT))) {
            c.drawCircle(padX + dx, padY + dy, padR * 0.26f, if (state and (1 shl id) != 0) press else fill)
        }
        for (b in btns) {
            c.drawCircle(b.x, b.y, btnR, if (state and (1 shl b.id) != 0) press else fill)
            c.drawCircle(b.x, b.y, btnR, ring)
            c.drawText(b.label, b.x, b.y + label.textSize / 3, label)
        }
    }

    override fun onTouchEvent(e: MotionEvent): Boolean {
        if (passThrough && e.actionMasked == MotionEvent.ACTION_DOWN && hit(e.x, e.y) == 0) return false
        var s = 0
        val up = e.actionMasked == MotionEvent.ACTION_UP || e.actionMasked == MotionEvent.ACTION_CANCEL
        if (!up) {
            for (i in 0 until e.pointerCount) {
                if (e.actionMasked == MotionEvent.ACTION_POINTER_UP && i == e.actionIndex) continue
                s = s or hit(e.getX(i), e.getY(i))
            }
        }
        if (s != state) {
            val changed = s xor state
            for (id in 0 until 16) {
                if (changed and (1 shl id) != 0) send(id, s and (1 shl id) != 0)
            }
            state = s
            invalidate()
        }
        return true
    }

    private fun hit(x: Float, y: Float): Int {
        val dx = x - padX
        val dy = y - padY
        val dist = hypot(dx, dy)
        if (dist < padR * 1.6f) {
            if (dist < padR * 0.2f) return 0
            val nx = dx / dist
            val ny = dy / dist
            var s = 0
            if (nx < -0.38f) s = s or (1 shl Native.LEFT)
            if (nx > 0.38f) s = s or (1 shl Native.RIGHT)
            if (ny < -0.38f) s = s or (1 shl Native.UP)
            if (ny > 0.38f) s = s or (1 shl Native.DOWN)
            return s
        }
        for (b in btns) {
            if (hypot(x - b.x, y - b.y) < btnR * 1.3f) return 1 shl b.id
        }
        return 0
    }
}
