package com.chako.netwatch

import android.content.pm.PackageManager
import rikka.shizuku.Shizuku

/** Shizuku 経由で shell 権限のコマンドを動かす。 */
object Sh {
    enum class State { NOT_RUNNING, TOO_OLD, NO_PERMISSION, READY }

    fun state(): State {
        return try {
            if (!Shizuku.pingBinder()) State.NOT_RUNNING
            else if (Shizuku.isPreV11()) State.TOO_OLD
            else if (Shizuku.checkSelfPermission() != PackageManager.PERMISSION_GRANTED) State.NO_PERMISSION
            else State.READY
        } catch (_: Throwable) {
            State.NOT_RUNNING
        }
    }

    fun ready() = state() == State.READY

    // newProcess は API 13 で非公開になったので、リフレクションで呼ぶ
    private val newProcess by lazy {
        Shizuku::class.java.getDeclaredMethod(
            "newProcess",
            Array<String>::class.java,
            Array<String>::class.java,
            String::class.java
        ).also { it.isAccessible = true }
    }

    /** コマンドを実行して（終了コード, 出力）を返す。標準エラーもまとめる。 */
    fun run(cmd: String): Pair<Int, String> {
        return try {
            val p = newProcess.invoke(null, arrayOf("sh", "-c", "$cmd 2>&1"), null, null) as Process
            val out = p.inputStream.bufferedReader().readText()
            val code = p.waitFor()
            code to out.trim()
        } catch (e: Throwable) {
            val c = e.cause ?: e
            -1 to "${c.javaClass.simpleName}: ${c.message}"
        }
    }
}
