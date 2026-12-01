package com.tyranor.next.ui.game

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.provider.DocumentsContract
import android.widget.Toast
import com.tyranor.next.core.game.shortcut.GameShortcutManager
import com.tyranor.next.core.game.storage.GameLibraryFacade

/**
 * 自分用の追加（元の Tyranor には無い）。
 * ゲームランチャーなど他のアプリから、ゲームのフォルダの場所（extra "path"）を渡して直接起動する入口。
 * 呼び方: action = com.chako.tyranor.PLAY、extra "path" = /storage/emulated/0/Download/ゲーム名
 * Tyranor のライブラリに登録済みのゲームを探して、ホーム画面ショートカットと同じ入口で起動する。
 */
class ChakoPlayActivity : Activity() {

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val want = norm(intent.getStringExtra("path") ?: intent.data?.path)
        if (want == null) {
            openMain("ゲームの場所が渡されませんでした")
            return
        }
        Thread {
            val game = try {
                val games = GameLibraryFacade.loadGames(applicationContext)
                    .mapNotNull { g -> uriToPath(g.uri)?.let { g to it } }
                games.firstOrNull { it.second == want }
                    ?: games.firstOrNull { it.second.startsWith("$want/") }
                    ?: games.filter { want.startsWith(it.second + "/") }.maxByOrNull { it.second.length }
            } catch (e: Throwable) {
                null
            }?.first
            runOnUiThread {
                if (game == null) {
                    openMain("Tyranor にこのゲームが登録されていません。先に Tyranor で追加してください")
                } else {
                    startActivity(
                        Intent().setClassName(packageName, "com.tyranor.next.ui.game.GameShortcutActivity")
                            .putExtra("extra_shortcut_id", GameShortcutManager.shortcutId(game.uri))
                    )
                    finish()
                }
            }
        }.start()
    }

    private fun openMain(msg: String) {
        Toast.makeText(this, msg, Toast.LENGTH_LONG).show()
        packageManager.getLaunchIntentForPackage(packageName)?.let { startActivity(it) }
        finish()
    }

    private fun norm(p: String?): String? {
        if (p.isNullOrBlank()) return null
        var s = p.trim().replace("/sdcard/", "/storage/emulated/0/")
        if (s == "/sdcard") s = "/storage/emulated/0"
        return s.trimEnd('/')
    }

    /** ライブラリのゲーム URI（file:// か SAF の content://）を実際のパスにする。 */
    private fun uriToPath(u: String): String? = try {
        val uri = Uri.parse(u)
        when (uri.scheme) {
            "file" -> norm(uri.path)
            "content" -> {
                val id = try {
                    DocumentsContract.getDocumentId(uri)
                } catch (e: Exception) {
                    DocumentsContract.getTreeDocumentId(uri)
                }
                val c = id.indexOf(':')
                if (c < 0) null else {
                    val vol = id.substring(0, c)
                    val rest = id.substring(c + 1)
                    val base = if (vol == "primary") "/storage/emulated/0" else "/storage/$vol"
                    norm(if (rest.isEmpty()) base else "$base/$rest")
                }
            }
            null -> norm(u)
            else -> null
        }
    } catch (e: Exception) {
        null
    }
}
