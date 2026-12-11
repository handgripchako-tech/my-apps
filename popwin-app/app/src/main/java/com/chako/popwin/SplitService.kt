package com.chako.popwin

import android.accessibilityservice.AccessibilityService
import android.content.Intent
import android.view.accessibility.AccessibilityEvent

/** 「画面を分割」の操作（全体操作）を出すためだけのサービス。画面の内容は読まない。 */
class SplitService : AccessibilityService() {
    override fun onServiceConnected() { instance = this }
    override fun onAccessibilityEvent(e: AccessibilityEvent?) {}
    override fun onInterrupt() {}
    override fun onUnbind(i: Intent?): Boolean { instance = null; return super.onUnbind(i) }

    companion object {
        @Volatile var instance: SplitService? = null
    }
}
