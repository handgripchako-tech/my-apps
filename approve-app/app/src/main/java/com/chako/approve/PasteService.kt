package com.chako.approve

import android.accessibilityservice.AccessibilityService
import android.os.Bundle
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo

/**
 * 「見て」やコマンドの結果を Claude の入力欄に入れる／「撮る」で画面を撮るためのユーザー補助。
 * 入力はボタンを押したときや実行結果が返ったときだけで、Claude 以外の画面には何もしない。
 * Claude の画面が出たときに、浮きボタンが止まっていれば出し直す。送信はしない。画面は「撮る」を押したときだけ撮り、
 * 直近の1枚をメモリに持つだけ（保存も送信もしない）。
 */
class PasteService : AccessibilityService() {
    companion object {
        var instance: PasteService? = null
    }

    override fun onServiceConnected() {
        instance = this
        revive(this)
    }

    override fun onDestroy() {
        instance = null
        super.onDestroy()
    }

    // 届くのは Claude の画面の出来事だけ。ボタンが止まっていたら出し直す
    override fun onAccessibilityEvent(event: AccessibilityEvent?) = revive(this)
    override fun onInterrupt() {}

    /** クリップボードに入れた text を入力欄へ。できたら true。 */
    fun put(text: String): Boolean {
        val root = rootInActiveWindow ?: return false
        if (root.packageName?.toString() != CLAUDE_PACKAGE) return false
        val box = root.findFocus(AccessibilityNodeInfo.FOCUS_INPUT)?.takeIf { it.isEditable }
            ?: find(root) ?: return false
        box.performAction(AccessibilityNodeInfo.ACTION_FOCUS)
        // 貼り付けなら書きかけを消さない
        if (box.performAction(AccessibilityNodeInfo.ACTION_PASTE)) return true
        val now = if (box.isShowingHintText) "" else box.text?.toString().orEmpty()
        val args = Bundle().apply {
            putCharSequence(AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE, now + text)
        }
        return box.performAction(AccessibilityNodeInfo.ACTION_SET_TEXT, args)
    }

    private fun find(node: AccessibilityNodeInfo): AccessibilityNodeInfo? {
        if (node.isEditable && node.isVisibleToUser) return node
        for (i in 0 until node.childCount) {
            val hit = node.getChild(i)?.let { find(it) }
            if (hit != null) return hit
        }
        return null
    }
}
