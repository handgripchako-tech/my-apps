package com.chako.approve

import android.annotation.SuppressLint
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.graphics.Color
import android.graphics.PixelFormat
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.media.AudioAttributes
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.os.VibrationEffect
import android.text.Editable
import android.text.InputType
import android.text.TextWatcher
import android.os.Vibrator
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.view.WindowManager
import android.widget.Button
import android.widget.EditText
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import android.widget.Toast
import org.json.JSONObject
import kotlin.concurrent.thread
import kotlin.math.abs

// 自分でクリップボードに入れたものの目印
private const val OWN_LABEL = "Claudeへ"

class FloatService : Service() {
    companion object {
        var alive = false
    }

    private val ui = Handler(Looper.getMainLooper())
    private val wm by lazy { getSystemService(WindowManager::class.java) }
    private lateinit var bubble: TextView
    private lateinit var bubbleAt: WindowManager.LayoutParams
    private var panel: View? = null
    private var pending: JSONObject? = null
    private var last: JSONObject? = null
    private var problem: String? = null
    private var polling = false
    private var buzzed: String? = null
    private var added = false
    private var shown = true
    // Claude 以外の画面では、浮きボタンをカメラにする
    private var camera = false
    private var capturing = false
    private val foregroundApp by lazy { Foreground(this) }
    private var job = 0
    private var running = false
    private var result: Result? = null
    private var unread = false
    // コピーを確認できたら浮きボタンを 📋 にする（コマンド窓に入れるまで）
    private var copied = false
    private var seenAt = 0L
    private var filledAt = 0L
    private var probe: View? = null
    private val check = Runnable { checkCopy() }
    private var field: EditText? = null
    private var note: TextView? = null
    // 質問への答え（"" = 答えない）と、やり直し用の直前のコマンド
    private var answer = ""
    private var lastRaw: String? = null
    // Termux の返事を確認してから送るまでの間だけ持つ
    private class Secret(val cmd: String, val password: String, val answer: String)
    private var secret: Secret? = null
    private val forget = Runnable {
        if (secret != null) {
            secret = null
            running = false
            refresh()
            toast("Termux から返事がないので中止しました")
        }
    }
    private var secretField: EditText? = null
    private var countdown: Runnable? = null

    // Claude（と確認用にこのアプリ）が前面なら承認ボタン、それ以外ならカメラ
    private val watch = object : Runnable {
        override fun run() {
            follow()
            ui.postDelayed(this, 700)
        }
    }

    private val tick = object : Runnable {
        override fun run() {
            poll()
            ui.postDelayed(this, 5000)
        }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == "stop") {
            prefs(this).edit().putBoolean("wanted", false).apply()
            stopSelf()
            return START_NOT_STICKY
        }
        if (intent?.action == "camera")
            prefs(this).edit().putBoolean("camera", !prefs(this).getBoolean("camera", true)).apply()
        foreground()
        alive = true
        if (!added) {
            addBubble()
            Shot.hide = { on -> capturing = on; apply() }
            ui.post(tick)
            ui.post(watch)
        }
        if (intent?.action == "result") finished(intent)
        if (intent?.action == "pre") sendSecret(intent)
        return START_STICKY
    }

    override fun onDestroy() {
        alive = false
        secret = null
        ui.removeCallbacks(forget)
        ui.removeCallbacks(check)
        endProbe()
        Shot.hide = null
        ui.removeCallbacks(tick)
        ui.removeCallbacks(watch)
        closePanel()
        if (added) wm.removeView(bubble)
        added = false
        super.onDestroy()
    }

    private fun follow() {
        // 画面が消えている間は調べない
        if (!getSystemService(PowerManager::class.java).isInteractive) return
        // 設定がオフか、許可がないときは常に承認ボタン
        val other = prefs(this).getBoolean("onlyClaude", true) && hasUsageAccess(this) &&
            foregroundApp.app().let { it != CLAUDE_PACKAGE && it != packageName }
        val show = !other || prefs(this).getBoolean("camera", true)
        if (other == camera && show == shown) return
        camera = other
        shown = show
        if (camera) closePanel()
        apply()
        refresh()
        if (!camera) poll()
    }

    private fun apply() {
        if (added) bubble.visibility = if (shown && !capturing) View.VISIBLE else View.INVISIBLE
    }

    private fun shoot() {
        val service = PasteService.instance ?: return toast("承認ボタンのユーザー補助をオンにしてください")
        Shot.take(service, 250)
    }

    private fun foreground() {
        getSystemService(NotificationManager::class.java).createNotificationChannel(
            NotificationChannel("float", "承認ボタン表示中", NotificationManager.IMPORTANCE_MIN))
        val stop = PendingIntent.getService(this, 0,
            Intent(this, FloatService::class.java).setAction("stop"), PendingIntent.FLAG_IMMUTABLE)
        val cam = PendingIntent.getService(this, 0,
            Intent(this, FloatService::class.java).setAction("camera"), PendingIntent.FLAG_IMMUTABLE)
        val camLabel = if (prefs(this).getBoolean("camera", true)) "カメラを隠す" else "カメラを出す"
        val n = Notification.Builder(this, "float")
            .setSmallIcon(android.R.drawable.ic_menu_manage)
            .setContentTitle("承認ボタン表示中")
            .addAction(Notification.Action.Builder(null, camLabel, cam).build())
            .addAction(Notification.Action.Builder(null, "消す", stop).build())
            .build()
        if (Build.VERSION.SDK_INT >= 34) startForeground(1, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE)
        else startForeground(1, n)
    }

    private fun windowParams(w: Int, h: Int) = WindowManager.LayoutParams(
        w, h, WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY,
        WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE, PixelFormat.TRANSLUCENT)

    private fun dp(v: Int) = (v * resources.displayMetrics.density).toInt()

    @SuppressLint("ClickableViewAccessibility")
    private fun addBubble() {
        bubble = TextView(this).apply {
            gravity = Gravity.CENTER
            textSize = 18f
            setTextColor(Color.WHITE)
        }
        paint("…", Color.GRAY)
        bubbleAt = windowParams(dp(52), dp(52)).apply {
            flags = flags or WindowManager.LayoutParams.FLAG_WATCH_OUTSIDE_TOUCH
            gravity = Gravity.TOP or Gravity.START
            x = prefs(this@FloatService).getInt("x", 0)
            y = prefs(this@FloatService).getInt("y", dp(200))
        }
        var downX = 0f
        var downY = 0f
        var startX = 0
        var startY = 0
        var moved = false
        bubble.setOnTouchListener { _, e ->
            when (e.action) {
                MotionEvent.ACTION_OUTSIDE -> {
                    ui.removeCallbacks(check)
                    ui.postDelayed(check, 700)
                }
                MotionEvent.ACTION_DOWN -> {
                    downX = e.rawX; downY = e.rawY
                    startX = bubbleAt.x; startY = bubbleAt.y
                    moved = false
                }
                MotionEvent.ACTION_MOVE -> {
                    val mx = e.rawX - downX
                    val my = e.rawY - downY
                    if (moved || abs(mx) > dp(8) || abs(my) > dp(8)) {
                        moved = true
                        bubbleAt.x = startX + mx.toInt()
                        bubbleAt.y = startY + my.toInt()
                        wm.updateViewLayout(bubble, bubbleAt)
                    }
                }
                MotionEvent.ACTION_UP ->
                    if (moved) snap()
                    else if (camera) shoot()
                    else if (panel == null) openPanel() else closePanel()
            }
            true
        }
        wm.addView(bubble, bubbleAt)
        added = true
    }

    /** 指を離したら近い方の左右の端へ寄せて、位置を覚える。 */
    private fun snap() {
        val m = resources.displayMetrics
        val right = (m.widthPixels - bubbleAt.width).coerceAtLeast(0)
        bubbleAt.x = if (bubbleAt.x < right / 2) 0 else right
        bubbleAt.y = bubbleAt.y.coerceIn(0, (m.heightPixels - bubbleAt.height).coerceAtLeast(0))
        wm.updateViewLayout(bubble, bubbleAt)
        prefs(this).edit().putInt("x", bubbleAt.x).putInt("y", bubbleAt.y).apply()
    }

    /** 新しい承認待ちが来たら1回だけ震える。危ない操作は2回。 */
    private fun buzz() {
        val p = pending ?: return
        val id = p.optString("id")
        if (id == buzzed) return
        buzzed = id
        val pattern = if (p.optBoolean("danger")) longArrayOf(0, 150, 120, 150) else longArrayOf(0, 150)
        // 通知扱いにすると、他のアプリが前面でも震える
        val usage = AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_NOTIFICATION).build()
        @Suppress("DEPRECATION")
        getSystemService(Vibrator::class.java).vibrate(VibrationEffect.createWaveform(pattern, -1), usage)
    }

    private fun paint(text: String, color: Int) {
        bubble.text = text
        bubble.background = GradientDrawable().apply {
            shape = GradientDrawable.OVAL
            setColor(color)
            alpha = 220
        }
    }

    private fun refresh() {
        if (camera) return paint("📷", 0x99455A64.toInt())
        val state = last?.optString("state")
        when {
            pending == null && copied -> paint("📋", 0xFF00C853.toInt())
            // 自分で実行したコマンドは、サーバーにつながらなくても表示する
            pending == null && running -> paint("…", 0xFF1976D2.toInt())
            pending == null && unread -> paint(if (result!!.ok) "✅" else "❌", if (result!!.ok) 0xFF2E7D32.toInt() else 0xFF6D4C41.toInt())
            problem != null -> paint("？", Color.GRAY)
            pending != null -> paint(pending!!.optInt("count", 1).toString(), if (pending!!.optBoolean("danger")) 0xFFD32F2F.toInt() else 0xFFF57C00.toInt())
            state == "running" -> paint("…", 0xFF1976D2.toInt())
            // 結果の印は2分だけ出す
            recent() && state == "done" -> paint("✅", 0xFF2E7D32.toInt())
            recent() && state == "failed" -> paint("❌", 0xFF6D4C41.toInt())
            else -> paint("✓", 0x99455A64.toInt())
        }
    }

    private fun recent() = System.currentTimeMillis() / 1000 - (last?.optLong("time") ?: 0) < 120

    private fun poll() {
        // 画面が消えている間は通信しない
        if (polling || camera || !getSystemService(PowerManager::class.java).isInteractive) return
        polling = true
        thread {
            val result = runCatching { api(this, "/approve/api/state") }
            ui.post {
                polling = false
                if (!added) return@post
                result.onSuccess {
                    problem = null
                    pending = it.optJSONObject("pending")
                    last = it.optJSONObject("last")
                }.onFailure {
                    problem = it.message ?: "つながりません"
                    pending = null
                }
                refresh()
                buzz()
            }
        }
    }

    /** 開いた時点の中身を固定して見せる。承認はその番号に対してだけ送る。 */
    private fun openPanel(forceCommand: Boolean = false) {
        val p = if (forceCommand) null else pending
        val command = p == null
        val box = object : LinearLayout(this) {
            var onFocus: (() -> Unit)? = null
            override fun onWindowFocusChanged(has: Boolean) {
                super.onWindowFocusChanged(has)
                if (has) onFocus?.invoke()
            }
        }.apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(16), dp(16), dp(16), dp(16))
            background = GradientDrawable().apply { setColor(0xF2202124.toInt()); cornerRadius = dp(16).toFloat() }
        }
        fun text(t: String, size: Float, color: Int = Color.WHITE, mono: Boolean = false) =
            TextView(this).apply {
                text = t; textSize = size; setTextColor(color)
                if (mono) typeface = Typeface.MONOSPACE
                setPadding(0, 0, 0, dp(8))
            }
        fun button(t: String, f: () -> Unit) = Button(this).apply { text = t; isAllCaps = false; setOnClickListener { f() } }
        fun row(vararg views: View) = LinearLayout(this).also { r ->
            views.forEach { r.addView(it, LinearLayout.LayoutParams(0, -2, 1f)) }
            box.addView(r)
        }

        filledAt = 0L
        val body = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        val controls = mutableListOf<View>()
        if (command) {
            val input = EditText(this).apply {
                hint = "コマンド（コピーしてから開くと自動で入ります）"
                textSize = 13f
                typeface = Typeface.MONOSPACE
                setTextColor(Color.WHITE)
                setHintTextColor(Color.GRAY)
                inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_MULTI_LINE or
                    InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS
                maxLines = 5
                setText(prefs(this@FloatService).getString("draft", ""))
            }
            // クリップボードは、この窓が前面になってからでないと読めない
            box.onFocus = { fill(input) }
            field = input
            note = text("📋 コピーを入れました", 13f, 0xFF69F0AE.toInt()).apply { visibility = View.GONE }
            controls.add(note!!)
            val go = button("実行") {}
            go.setOnClickListener {
                // sudo は次の画面で確認するので、ここでは長押しにしない
                val t = input.text.toString()
                if (!needsSudo(t) && (isDanger(t) || answer == "y"))
                    Toast.makeText(this, "消す・変える操作なので長押ししてください", Toast.LENGTH_SHORT).show()
                else execute(t)
            }
            go.setOnLongClickListener { execute(input.text.toString()); true }
            controls.add(input)
            controls.add(LinearLayout(this).apply {
                addView(button("消す") { input.setText("") }, LinearLayout.LayoutParams(0, -2, 1f))
                addView(button("ログ") { pasteLog() }, LinearLayout.LayoutParams(0, -2, 1f))
                addView(answerButton(), LinearLayout.LayoutParams(0, -2, 1f))
                addView(go, LinearLayout.LayoutParams(0, -2, 1f))
            })
            // 打ち直すときは、キーボードに隠れないよう上へ移す
            input.setOnTouchListener { _, e ->
                if (e.action == MotionEvent.ACTION_UP) lift(box)
                false
            }
            val r = result
            when {
                running -> {
                    body.addView(text("実行中…（進まないときは中止。サーバー側の処理は残ることがあります）", 15f))
                    body.addView(button("中止") { cancel() })
                }
                r != null -> body.addView(text(r.text, 11f, Color.LTGRAY, true))
                problem != null -> body.addView(text(problem!!, 13f, Color.LTGRAY))
                last != null -> body.addView(text(last!!.optString("cmd") + "\n" + last!!.optString("tail"), 11f, Color.LTGRAY, true))
            }
            unread = false
            // 質問されて止まった場合は、答えを決めて最初からやり直せる
            val again = lastRaw
            if (!running && again != null && r != null && asksYesNo(r.text)) {
                controls.add(LinearLayout(this).apply {
                    listOf("y", "n").forEach { a ->
                        val b = button("$a で実行し直す") {}
                        val hold = !needsSudo(again) && (a == "y" || isDanger(again))
                        b.setOnClickListener {
                            if (hold) toast("長押ししてください")
                            else { answer = a; execute(again) }
                        }
                        if (hold) b.setOnLongClickListener { answer = a; execute(again); true }
                        addView(b, LinearLayout.LayoutParams(0, -2, 1f))
                    }
                })
            }
        } else {
            if (p!!.optBoolean("danger")) body.addView(text("⚠ 消す・変える操作を含みます", 15f, 0xFFFF8A80.toInt()))
            body.addView(text(p.optString("cmd"), 14f, mono = true))
            body.addView(text("理由: " + p.optString("reason"), 12f, Color.LTGRAY))
        }
        val scroll = ScrollView(this).apply { addView(body) }
        box.addView(scroll, LinearLayout.LayoutParams(-1, 0, 1f))
        controls.forEach { box.addView(it) }

        if (p != null) {
            val batch = p.optBoolean("batch")
            // 危ない操作と、まとめて承認は長押し
            val hold = batch || p.optBoolean("danger")
            val label = if (batch) "長押しで${p.optInt("count")}件承認" else if (hold) "長押しで承認" else "承認"
            val ok = button(label) {
                if (hold) Toast.makeText(this, "長押ししてください", Toast.LENGTH_SHORT).show()
                else decide(p, "ok")
            }
            if (hold) ok.setOnLongClickListener { decide(p, "ok"); true }
            row(button("却下") { decide(p, "ng") }, ok)
        }
        val insert = if (PasteService.instance != null) "を入力" else "をコピー"
        val bottom = mutableListOf<View>()
        if (command && result != null) bottom.add(button("結果$insert") { closePanel(); put(result!!.text) })
        bottom.add(button("「見て」$insert") { closePanel(); put("見て") })
        if (!command) bottom.add(button("コマンド") { closePanel(); openPanel(true) })
        bottom.add(button("閉じる") { closePanel() })
        row(*bottom.toTypedArray())

        val m = resources.displayMetrics
        val params = windowParams((m.widthPixels * 0.94).toInt(), (m.heightPixels * if (command) 0.45 else 0.55).toInt())
        // 持ち替えずに親指が届くよう、下に出す
        params.gravity = Gravity.BOTTOM or Gravity.CENTER_HORIZONTAL
        params.y = dp(24)
        // 文字を打てる窓にする。外側のタッチは下のアプリに通す
        if (command) params.flags = WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL
        wm.addView(box, params)
        panel = box
        refresh()
    }

    private fun lift(box: View) {
        val p = box.layoutParams as? WindowManager.LayoutParams ?: return
        if (panel !== box || p.gravity and Gravity.TOP == Gravity.TOP) return
        p.gravity = Gravity.TOP or Gravity.CENTER_HORIZONTAL
        p.y = dp(48)
        wm.updateViewLayout(box, p)
    }

    private class Copied(val text: String, val at: Long)

    /** まだ実行していないコピー。自分で入れた結果や「見て」は除く。前面の窓がないと読めない。 */
    private fun copiedText(): Copied? {
        val clip = getSystemService(ClipboardManager::class.java).primaryClip ?: return null
        if (clip.itemCount == 0 || clip.description.label == OWN_LABEL) return null
        val text = clip.getItemAt(0).text?.toString()?.trim() ?: return null
        if (text.isEmpty() || text.length > 4000 || text == "見て") return null
        // 同じ文字でもコピーし直せば時刻が変わる
        val at = clip.description.timestamp
        if (at == prefs(this).getLong("usedAt", 0)) return null
        return Copied(text, at)
    }

    /** コピーした文字を入力欄へ。 */
    private fun fill(input: EditText) {
        val c = copiedText() ?: return
        // 同じコピーは入れ直さない（打ち直した内容を消さない）
        if (c.at == filledAt) return
        filledAt = c.at
        seenAt = c.at
        input.setText(c.text)
        note?.visibility = View.VISIBLE
        copied = false
        refresh()
    }

    /** 一瞬だけ前面の窓を出してクリップボードを確かめる（Android は前面でないと読めない）。 */
    private fun checkCopy() {
        // コマンド窓を使っている最中は邪魔しない
        if (!added || camera || probe != null || panel?.hasWindowFocus() == true) return
        val view = object : View(this) {
            override fun onWindowFocusChanged(has: Boolean) {
                super.onWindowFocusChanged(has)
                if (has && probe === this) post { readCopy(); endProbe() }
            }
        }
        val params = windowParams(1, 1)
        // キーボードは閉じさせない
        params.flags = WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL or WindowManager.LayoutParams.FLAG_ALT_FOCUSABLE_IM
        probe = view
        wm.addView(view, params)
        ui.postDelayed({ if (probe === view) endProbe() }, 1000)
    }

    private fun readCopy() {
        val cm = getSystemService(ClipboardManager::class.java)
        if (cm.primaryClipDescription?.timestamp == seenAt) return
        val c = copiedText() ?: return
        seenAt = c.at
        val input = field
        if (input != null) fill(input) else {
            copied = true
            refresh()
        }
    }

    private fun endProbe() {
        probe?.let { wm.removeView(it) }
        probe = null
    }

    private fun execute(raw: String) {
        val cmd = cleanCommand(raw)
        if (cmd.isEmpty()) return
        if (running) return toast("前のコマンドが実行中です")
        if (checkSelfPermission(TERMUX_PERMISSION) != PackageManager.PERMISSION_GRANTED)
            return toast("承認ボタンのアプリを開いて「Termuxの実行を許可」を押してください")
        // 失敗したときは打った内容を残す
        prefs(this).edit().putString("draft", raw).apply()
        if (!needsSudo(cmd)) return start(raw, cmd, answer, null)
        if (!Regex("""\bssh\s""").containsMatchIn(cmd))
            return toast("sudo はサーバーだけ対応です。ssh srv 'sudo …' の形にしてください")
        closePanel()
        openSudo(raw, cmd)
    }

    private fun newJob() = (System.currentTimeMillis() % 1000000000).toInt().also { job = it }

    /** [password] があるときは、先に空のコマンドで Termux が動くことを確かめてから渡す。 */
    private fun start(raw: String, cmd: String, yn: String, password: String?) {
        runCatching {
            if (password == null) runInTermux(this, cmd, newJob(), yn)
            else {
                secret = Secret(cmd, password, yn)
                runInTermux(this, "true", newJob(), action = "pre")
                ui.postDelayed(forget, 15000)
            }
        }.onSuccess {
            // 同じコピーを次に開いたときに入れ直さない
            prefs(this).edit().putLong("usedAt", filledAt).remove("draft").apply()
            lastRaw = raw
            answer = ""
            running = true
            result = null
            unread = false
            closePanel()
            refresh()
        }.onFailure {
            secret = null
            toast("実行できません: ${it.message}")
        }
    }

    /**
     * Termux はエラー画面やログに標準入力を載せることがあるので、
     * 設定不足などで失敗しないと分かってから、パスワードを渡す。
     */
    private fun sendSecret(intent: Intent) {
        val s = secret ?: return
        if (intent.getIntExtra("job", 0) != job) return
        secret = null
        ui.removeCallbacks(forget)
        val pre = readResult("true", intent.getBundleExtra("result"))
        runCatching {
            require(pre.ok) { pre.text }
            runInTermux(this, s.cmd, newJob(), s.answer, s.password)
        }.onFailure {
            running = false
            result = Result(false, "実行できません: ${it.message}")
            unread = true
            refresh()
        }
    }

    private fun answerText() = if (answer.isEmpty()) "y/n:なし" else "y/n:$answer"

    /** 押すたびに なし → y → n。質問されたときに何と答えるか。 */
    private fun answerButton() = Button(this).apply {
        isAllCaps = false
        text = answerText()
        setOnClickListener {
            answer = when (answer) { "" -> "y"; "y" -> "n"; else -> "" }
            text = answerText()
            if (answer == "y") toast("すべての質問に y と答えます（設定ファイルの上書き確認なども）")
        }
    }

    /** sudo の確認画面: 全文と伏せ字の入力欄。60秒さわらなければ閉じる。 */
    private fun openSudo(raw: String, cmd: String) {
        val box = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(16), dp(16), dp(16), dp(16))
            background = GradientDrawable().apply { setColor(0xF2202124.toInt()); cornerRadius = dp(16).toFloat() }
        }
        fun label(t: String, size: Float, color: Int = Color.WHITE) =
            TextView(this).apply { text = t; textSize = size; setTextColor(color); setPadding(0, 0, 0, dp(8)) }
        box.addView(label("sudo を使うコマンドです", 15f, 0xFFFF8A80.toInt()))
        val body = label(cmd, 14f).apply { typeface = Typeface.MONOSPACE }
        box.addView(ScrollView(this).apply { addView(body) }, LinearLayout.LayoutParams(-1, 0, 1f))
        val pass = EditText(this).apply {
            hint = "sudo のパスワード"
            inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_PASSWORD
            setTextColor(Color.WHITE)
            setHintTextColor(Color.GRAY)
            // 端末にも、パスワード管理アプリにも残さない
            isSaveEnabled = false
            importantForAutofill = View.IMPORTANT_FOR_AUTOFILL_NO
        }
        box.addView(pass)
        val left = label("", 12f, Color.LTGRAY)
        box.addView(left)
        val go = Button(this).apply { isAllCaps = false }
        fun hold() = isDanger(cmd) || answer == "y"
        fun goText() { go.text = if (hold()) "長押しで実行" else "実行" }
        fun send() {
            val pw = pass.text.toString()
            if (pw.isEmpty()) return toast("パスワードを入れてください")
            pass.text.clear()
            closePanel()
            start(raw, cmd, answer, pw)
        }
        go.setOnClickListener { if (hold()) toast("長押ししてください") else send() }
        go.setOnLongClickListener { send(); true }
        goText()
        val yn = answerButton()
        yn.addTextChangedListener(changed { goText() })
        box.addView(LinearLayout(this).apply {
            addView(Button(context).apply { text = "中止"; setOnClickListener { closePanel(); refresh() } },
                LinearLayout.LayoutParams(0, -2, 1f))
            addView(yn, LinearLayout.LayoutParams(0, -2, 1f))
            addView(go, LinearLayout.LayoutParams(0, -2, 1f))
        })

        var seconds = 60
        val tock = object : Runnable {
            override fun run() {
                if (seconds <= 0) {
                    closePanel()
                    refresh()
                    return toast("時間切れで閉じました")
                }
                left.text = "あと${seconds--}秒で閉じます"
                ui.postDelayed(this, 1000)
            }
        }
        pass.addTextChangedListener(changed { seconds = 60 })

        val m = resources.displayMetrics
        val params = windowParams((m.widthPixels * 0.94).toInt(), (m.heightPixels * 0.45).toInt())
        // キーボードに隠れないよう上に出す。画面の撮影や録画には写さない
        params.gravity = Gravity.TOP or Gravity.CENTER_HORIZONTAL
        params.y = dp(48)
        params.flags = WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL or WindowManager.LayoutParams.FLAG_SECURE
        wm.addView(box, params)
        panel = box
        secretField = pass
        countdown = tock
        tock.run()
        pass.requestFocus()
    }

    private fun changed(f: () -> Unit) = object : TextWatcher {
        override fun beforeTextChanged(s: CharSequence?, a: Int, b: Int, c: Int) {}
        override fun onTextChanged(s: CharSequence?, a: Int, b: Int, c: Int) {}
        override fun afterTextChanged(s: Editable?) = f()
    }

    /** 止めて、すぐ次を実行できるようにする。後から届く返事は捨てる。 */
    private fun cancel() {
        runCatching { stopInTermux(this) }.onFailure { toast("中止できません: ${it.message}") }
        job = -1
        secret = null
        ui.removeCallbacks(forget)
        running = false
        closePanel()
        refresh()
        toast("中止しました")
    }

    /** 直近のエラーを Claude の入力欄へ（送信は手動）。 */
    private fun pasteLog() {
        when (Sh.state()) {
            Sh.State.NOT_RUNNING -> return toast("Shizukuが動いていません。Shizukuを起動してください")
            Sh.State.TOO_OLD -> return toast("Shizukuが古いです")
            Sh.State.NO_PERMISSION -> return toast("承認ボタンのアプリを開いて「Shizukuの許可」を押してください")
            Sh.State.READY -> {}
        }
        closePanel()
        thread {
            val log = errorLog()
            ui.post {
                if (!added) return@post
                if (log.ok) put(log.text) else toast(log.text)
            }
        }
    }

    private fun finished(intent: Intent) {
        // アプリが作り直された後（job が 0）の結果は受け取る
        if (job != 0 && intent.getIntExtra("job", 0) != job) return
        val r = readResult(intent.getStringExtra("cmd").orEmpty(), intent.getBundleExtra("result"))
        result = r
        running = false
        unread = true
        closePanel()
        refresh()
        @Suppress("DEPRECATION")
        getSystemService(Vibrator::class.java).vibrate(VibrationEffect.createOneShot(80, VibrationEffect.DEFAULT_AMPLITUDE))
        // Claude が前面なら入力欄へ入れる（送信は手動）
        if (!camera) put(r.text)
    }

    private fun toast(t: String) = Toast.makeText(this, t, Toast.LENGTH_LONG).show()

    /** 入力欄へ入れる。できないときはコピーだけ残す。 */
    private fun put(text: String) {
        getSystemService(ClipboardManager::class.java).setPrimaryClip(ClipData.newPlainText(OWN_LABEL, text))
        val service = PasteService.instance ?: return toast("コピーしました")
        // パネルが閉じるのを待つ
        ui.postDelayed({
            if (!service.put(text)) toast("入力できないのでコピーしました")
        }, 300)
    }

    private fun closePanel() {
        countdown?.let { ui.removeCallbacks(it) }
        countdown = null
        secretField?.text?.clear()
        secretField = null
        panel?.let { wm.removeView(it) }
        panel = null
        field = null
        note = null
    }

    private fun decide(p: JSONObject, action: String) {
        closePanel()
        pending = null
        paint("…", 0xFF1976D2.toInt())
        thread {
            val result = runCatching {
                api(this, "/approve/api/decide", JSONObject().put("id", p.getString("id")).put("action", action))
            }
            ui.post {
                result.onFailure { Toast.makeText(this, "失敗: ${it.message}", Toast.LENGTH_LONG).show() }
                if (added) poll()
            }
        }
    }
}
