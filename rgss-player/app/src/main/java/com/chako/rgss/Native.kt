package com.chako.rgss

import android.view.Surface

/** mkxp-z コアを動かす C++ 側の「枠」への窓口 */
object Native {
    init {
        System.loadLibrary("rgssfront")
    }

    /** 0=準備中 1=動作中 2=起動失敗 3=終了 */
    @JvmStatic external fun nStart(core: String, game: String, sys: String, save: String, log: String)
    @JvmStatic external fun nState(): Int
    @JvmStatic external fun nTakeMessage(): String?
    @JvmStatic external fun nSetSpeed(n: Int)
    @JvmStatic external fun nPause(p: Boolean)
    @JvmStatic external fun nStop()
    @JvmStatic external fun nSetSurface(s: Surface?)
    @JvmStatic external fun nWaitSurface()
    @JvmStatic external fun nJoy(id: Int, down: Boolean)

    // libretro のボタン番号（RETRO_DEVICE_ID_JOYPAD_*）
    const val B = 0       // キャンセル（ツクールの B）
    const val UP = 4
    const val DOWN = 5
    const val LEFT = 6
    const val RIGHT = 7
    const val A = 8       // 決定（ツクールの C）
    const val X = 9       // ダッシュ（ツクールの A ＝ Shift）
    const val Y = 1       // ツクールの X
    const val L = 10      // ツクールの L（前のページ）
    const val R = 11      // ツクールの R（次のページ）
    const val SELECT = 2  // チートメニュー（ゲームには届かない）
}
