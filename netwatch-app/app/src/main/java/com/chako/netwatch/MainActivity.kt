package com.chako.netwatch

import android.Manifest
import android.app.Activity
import android.app.AlertDialog
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Intent
import android.content.pm.ApplicationInfo
import android.content.pm.PackageManager
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.Drawable
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.text.Editable
import android.text.TextWatcher
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.widget.BaseAdapter
import android.widget.Button
import android.widget.EditText
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.ListView
import android.widget.Switch
import android.widget.TextView
import android.widget.Toast
import rikka.shizuku.Shizuku
import java.util.concurrent.Executors

class MainActivity : Activity() {

    /** 1アプリ（uid が同じアプリはまとめず、パッケージごと） */
    class Item(
        val pkg: String,
        val label: String,
        val uid: Int,
        val system: Boolean,
        val info: ApplicationInfo,
    ) {
        var frozen = !info.enabled // アプリごと停止中
        var mah = 0.0  // 前回の充電からの推定電池消費（uid 単位）
        var wake = 0   // 裏でスマホを起こした回数（uid 単位）
        var day = LongArray(4) // 今日の量（Stats.WRX など）
        var sp = LongArray(4)  // 今の速度（バイト/秒）
    }

    /** 通信のスイッチを触らせない（Tailscale など＋Android 本体と同じ uid のもの） */
    private fun Item.netProtected() = pkg in Rules.PROTECTED || uid < 10000

    private fun Item.rx() = Stats.rx(day, mode)
    private fun Item.tx() = Stats.tx(day, mode)
    private fun Item.rxSp() = Stats.rx(sp, mode)
    private fun Item.txSp() = Stats.tx(sp, mode)

    companion object {
        /** 相談文に載せる、判断の手がかりになる権限 */
        private val NOTABLE_PERMS = setOf(
            "INTERNET", "RECEIVE_BOOT_COMPLETED", "FOREGROUND_SERVICE", "WAKE_LOCK",
            "ACCESS_FINE_LOCATION", "ACCESS_COARSE_LOCATION", "ACCESS_BACKGROUND_LOCATION",
            "CAMERA", "RECORD_AUDIO", "READ_CONTACTS", "READ_SMS", "SEND_SMS", "RECEIVE_SMS",
            "READ_CALL_LOG", "READ_PHONE_STATE", "SYSTEM_ALERT_WINDOW",
            "BIND_ACCESSIBILITY_SERVICE", "BIND_NOTIFICATION_LISTENER_SERVICE",
            "REQUEST_INSTALL_PACKAGES", "MANAGE_EXTERNAL_STORAGE", "READ_EXTERNAL_STORAGE",
            "QUERY_ALL_PACKAGES", "POST_NOTIFICATIONS", "SCHEDULE_EXACT_ALARM",
            "REQUEST_IGNORE_BATTERY_OPTIMIZATIONS", "BIND_VPN_SERVICE",
        )
    }

    private val ui = Handler(Looper.getMainLooper())
    private val bg = Executors.newSingleThreadExecutor()
    private val iconCache = HashMap<String, Drawable>()

    private var all: List<Item> = emptyList()
    private var shown: List<Item> = emptyList()
    private var blocked: Set<String> = emptySet()
    private var lastStats: Map<Int, LongArray>? = null
    private var lastTime = 0L
    private var filter = 0 // 0=通信あり 1=遮断中 2=停止中 3=すべて
    private var mode = 0 // 0=合算 1=Wi-Fi 2=モバイル 3=電池
    private var battery: Battery.Result? = null
    private var batteryTime = 0L
    private var batteryLoading = false
    private var query = ""
    private var running = false
    private var checkedSupport = false
    private var lastVerify: Rules.Verify? = null
    private var verifying = false

    private lateinit var status: TextView
    private lateinit var total: TextView
    private lateinit var actBtn: Button
    private lateinit var tabs: List<Button>
    private lateinit var modeTabs: List<Button>
    private lateinit var adapter: Adapter
    private var dp = 1f

    private val permListener = Shizuku.OnRequestPermissionResultListener { _, _ -> onShizukuChanged() }
    private val binderListener = Shizuku.OnBinderReceivedListener { onShizukuChanged() }
    private val deadListener = Shizuku.OnBinderDeadListener { ui.post { updateStatus() } }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        dp = resources.displayMetrics.density
        blocked = Rules.blocked(this)
        mode = getSharedPreferences("netwatch", MODE_PRIVATE).getInt("mode", 0)
        buildUi()
        Shizuku.addRequestPermissionResultListener(permListener)
        Shizuku.addBinderReceivedListenerSticky(binderListener)
        Shizuku.addBinderDeadListener(deadListener)
        loadApps()
    }

    override fun onDestroy() {
        Shizuku.removeRequestPermissionResultListener(permListener)
        Shizuku.removeBinderReceivedListener(binderListener)
        Shizuku.removeBinderDeadListener(deadListener)
        super.onDestroy()
    }

    override fun onResume() {
        super.onResume()
        running = true
        updateStatus()
        if (Sh.ready()) runVerify()
        tick()
    }

    override fun onPause() {
        running = false
        super.onPause()
    }

    // ---------- 画面 ----------
    private fun px(v: Int) = (v * dp).toInt()

    private fun btn(text: String, onClick: () -> Unit): Button {
        val b = Button(this)
        b.text = text
        b.isAllCaps = false
        b.textSize = 13f
        b.setOnClickListener { onClick() }
        return b
    }

    private fun buildUi() {
        val root = LinearLayout(this)
        root.orientation = LinearLayout.VERTICAL
        root.setBackgroundColor(Color.BLACK)
        root.fitsSystemWindows = true
        root.setPadding(px(10), px(8), px(10), 0)

        val title = TextView(this)
        title.text = "通信監視"
        title.textSize = 20f
        title.setTextColor(Color.WHITE)
        title.typeface = Typeface.DEFAULT_BOLD
        root.addView(title)

        status = TextView(this)
        status.textSize = 13f
        status.setPadding(0, px(4), 0, px(4))
        status.setOnClickListener { showVerify() }
        root.addView(status)

        total = TextView(this)
        total.textSize = 13f
        total.setTextColor(Color.parseColor("#B0BEC5"))
        root.addView(total)

        val row = LinearLayout(this)
        row.orientation = LinearLayout.HORIZONTAL
        actBtn = btn("Shizuku を許可") { onAction() }
        row.addView(actBtn, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
        row.addView(btn("全部解除") { confirmClearAll() },
            LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
        row.addView(btn("一覧をコピー") { copyReport() },
            LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
        root.addView(row)

        val modeRow = LinearLayout(this)
        modeRow.orientation = LinearLayout.HORIZONTAL
        modeTabs = listOf("合算", "Wi-Fi", "モバイル", "電池").mapIndexed { i, s ->
            btn(s) {
                mode = i
                getSharedPreferences("netwatch", MODE_PRIVATE).edit().putInt("mode", i).apply()
                if (i == 3) loadBattery(force = true)
                lastStats?.let { st -> applyStats(st, lastTime, keepSpeed = true) } ?: refreshList()
            }
        }
        for (t in modeTabs) modeRow.addView(t, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
        root.addView(modeRow)

        val tabRow = LinearLayout(this)
        tabRow.orientation = LinearLayout.HORIZONTAL
        tabs = listOf("通信あり", "遮断中", "停止中", "すべて").mapIndexed { i, s ->
            btn(s) { filter = i; refreshList() }
        }
        for (t in tabs) tabRow.addView(t, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
        root.addView(tabRow)

        val search = EditText(this)
        search.hint = "アプリ名で検索"
        search.setSingleLine()
        search.textSize = 14f
        search.setTextColor(Color.WHITE)
        search.setHintTextColor(Color.GRAY)
        search.addTextChangedListener(object : TextWatcher {
            override fun beforeTextChanged(s: CharSequence?, a: Int, b: Int, c: Int) {}
            override fun onTextChanged(s: CharSequence?, a: Int, b: Int, c: Int) {}
            override fun afterTextChanged(s: Editable?) {
                query = s?.toString()?.trim()?.lowercase() ?: ""
                refreshList()
            }
        })
        root.addView(search)

        val list = ListView(this)
        adapter = Adapter()
        list.adapter = adapter
        list.divider = null
        list.setOnItemClickListener { _, _, pos, _ -> showDetail(shown[pos]) }
        list.setOnItemLongClickListener { _, _, pos, _ -> confirmAsk(shown[pos]); true }
        root.addView(list, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f))

        setContentView(root)
    }

    private fun updateStatus() {
        val st = Sh.state()
        val (msg, color) = when (st) {
            Sh.State.NOT_RUNNING -> "● Shizuku が起動していません（Shizuku アプリで開始してください）" to "#FF8A80"
            Sh.State.TOO_OLD -> "● Shizuku が古すぎます。更新してください" to "#FF8A80"
            Sh.State.NO_PERMISSION -> "● Shizuku の許可がまだです" to "#FFE082"
            Sh.State.READY -> "● Shizuku 接続中 — 遮断中 ${blocked.size} 個" to "#A5D6A7"
        }
        var m = msg
        var c = color
        val v = lastVerify
        if (st == Sh.State.READY && blocked.isNotEmpty() && v != null) {
            when {
                v.bad.isNotEmpty() -> { m += "\n⚠ ${v.bad.size} 個が Android 側で止まっていません（タップで詳細）"; c = "#FF8A80" }
                v.unknown.isNotEmpty() -> { m += "\n？ ${v.unknown.size} 個は確認できませんでした（タップで詳細）"; c = "#FFE082" }
                else -> m += "\n✔ Android 側で全部止まっているのを確認済み"
            }
        }
        if (Build.VERSION.SDK_INT < 34) m += "\n※ Android 14 未満のため遮断は使えません"
        if (!Stats.hasUsageAccess(this)) m += "\n※ 通信量を見るには「使用状況へのアクセス」が必要です"
        status.text = m
        status.setTextColor(Color.parseColor(c))
        actBtn.text = when (st) {
            Sh.State.NOT_RUNNING, Sh.State.TOO_OLD -> "Shizuku を開く"
            Sh.State.NO_PERMISSION -> "Shizuku を許可"
            Sh.State.READY -> if (Stats.hasUsageAccess(this)) "遮断を掛け直す" else "通信量の権限を許可"
        }
        for ((i, t) in tabs.withIndex()) t.alpha = if (i == filter) 1f else 0.5f
    }

    private fun onAction() {
        when (Sh.state()) {
            Sh.State.NOT_RUNNING, Sh.State.TOO_OLD -> {
                val i = packageManager.getLaunchIntentForPackage("moe.shizuku.privileged.api")
                if (i != null) startActivity(i)
                else startActivity(Intent(Intent.ACTION_VIEW,
                    Uri.parse("https://play.google.com/store/apps/details?id=moe.shizuku.privileged.api")))
            }
            Sh.State.NO_PERMISSION -> Shizuku.requestPermission(1)
            Sh.State.READY -> {
                if (!Stats.hasUsageAccess(this)) {
                    bg.execute {
                        val ok = Stats.grantUsageAccess(this)
                        ui.post {
                            if (!ok) startActivity(Intent(Settings.ACTION_USAGE_ACCESS_SETTINGS))
                            updateStatus()
                        }
                    }
                } else {
                    bg.execute {
                        val (ok, out) = Rules.applyAll(this)
                        ui.post { toast(if (ok) "掛け直しました" else "失敗: $out"); runVerify() }
                    }
                }
            }
        }
    }

    private fun onShizukuChanged() {
        ui.post { updateStatus() }
        if (!Sh.ready()) return
        bg.execute {
            if (!Stats.hasUsageAccess(this)) Stats.grantUsageAccess(this)
            val problem = if (!checkedSupport) Rules.check() else null
            checkedSupport = true
            ui.post {
                updateStatus()
                runVerify()
                if (problem != null) {
                    AlertDialog.Builder(this).setTitle("遮断が使えません")
                        .setMessage(problem).setPositiveButton("OK", null).show()
                }
            }
        }
    }

    /**
     * 遮断が Android 側で本当に効いているか確かめる。
     * 外れているものがあれば自動で掛け直して、もう一度確かめる。
     */
    private fun runVerify() {
        if (verifying || !Sh.ready()) return
        verifying = true
        bg.execute {
            var v = Rules.verify(this)
            var fixed = false
            if (v.bad.isNotEmpty()) {
                Rules.applyAll(this)
                v = Rules.verify(this)
                fixed = true
            }
            ui.post {
                verifying = false
                blocked = Rules.blocked(this)
                lastVerify = v
                if (fixed && v.bad.isEmpty()) toast("外れていた遮断を掛け直しました")
                updateStatus()
                refreshList()
            }
        }
    }

    private fun showVerify() {
        val v = lastVerify
        if (v == null || blocked.isEmpty()) { runVerify(); return }
        val name = { p: String -> all.firstOrNull { it.pkg == p }?.label ?: p }
        val msg = buildString {
            if (v.ok.isNotEmpty()) append("✔ 止まっている\n").append(v.ok.joinToString("\n") { "・" + name(it) }).append("\n\n")
            if (v.bad.isNotEmpty()) append("⚠ 止まっていない\n").append(v.bad.joinToString("\n") { "・" + name(it) }).append("\n\n")
            if (v.unknown.isNotEmpty()) append("？ 確認できない\n").append(v.unknown.joinToString("\n") { "・" + name(it) }).append("\n\n")
            append("── Android の返事 ──\n").append(v.raw)
        }
        AlertDialog.Builder(this).setTitle("遮断の確認").setMessage(msg)
            .setPositiveButton("閉じる", null)
            .setNeutralButton("もう一度確認") { _, _ -> runVerify() }.show()
    }

    /**
     * 今日通信したアプリと遮断中のアプリを文字にしてコピーする（チャットに貼って相談する用）。
     * 並びは今日の通信量（Wi-Fi＋モバイル）の多い順。
     */
    private fun copyReport() {
        if (all.isEmpty()) { toast("まだ読み込み中です"); return }
        val fmt = java.text.SimpleDateFormat("yyyy-MM-dd HH:mm", java.util.Locale.JAPAN)
        val list = all.filter { it.day.sum() > 0 || it.pkg in blocked }
            .sortedByDescending { it.day.sum() }
        val sb = StringBuilder()
        sb.append("【通信監視の一覧】").append(fmt.format(java.util.Date())).append("\n")
        sb.append("今日通信したアプリ ").append(list.count { it.day.sum() > 0 })
            .append(" 個 / 遮断中 ").append(blocked.size).append(" 個\n")
        sb.append("書式: 名前 | パッケージ | 種別 | Wi-Fi↓↑ | モバイル↓↑ | 状態\n")
        for ((i, it) in list.withIndex()) {
            if (i >= 150) { sb.append("…ほか ").append(list.size - 150).append(" 個\n"); break }
            val d = it.day
            val kind = if (it.system) "システム" else "自分で入れた"
            val state = when {
                it.frozen -> "停止中"
                it.netProtected() -> "保護"
                it.pkg in blocked -> "遮断中"
                else -> "通信可"
            }
            val shared = all.count { o -> o.uid == it.uid } > 1
            sb.append(it.label).append(" | ").append(it.pkg).append(" | ").append(kind)
                .append(if (shared) "(uid共有)" else "")
                .append(" | ").append(Stats.fmt(d[0])).append("/").append(Stats.fmt(d[1]))
                .append(" | ").append(Stats.fmt(d[2])).append("/").append(Stats.fmt(d[3]))
                .append(" | ").append(state).append("\n")
        }
        val b = battery
        if (b != null) {
            sb.append("\n【電池】前回の充電から（電池で ").append(b.onBattery.ifEmpty { "?" })
                .append("）推定合計 ").append(Battery.fmt(b.totalMah)).append("\n")
            sb.append("書式: uid | アプリ | 推定消費 | 割合 | 起こした回数\n")
            val uids = (b.mah.keys + b.wake.keys).distinct()
                .sortedByDescending { b.mah[it] ?: 0.0 }
            for ((i, u) in uids.withIndex()) {
                if (i >= 60) break
                val apps = all.filter { it.uid == u }
                val name = when {
                    apps.isEmpty() -> "（アプリ名なし）"
                    apps.size == 1 -> apps[0].label + " / " + apps[0].pkg
                    else -> apps[0].label + " ほか" + (apps.size - 1) + "個（uid共有）"
                }
                val m = b.mah[u] ?: 0.0
                sb.append(u).append(" | ").append(name).append(" | ").append(Battery.fmt(m))
                    .append(" | ").append(pct(m)).append(" | ").append(b.wake[u] ?: 0).append("\n")
            }
        } else {
            sb.append("\n（電池の情報は「電池」ボタンを一度押すと一緒にコピーされます）\n")
        }
        val cm = getSystemService(ClipboardManager::class.java)
        cm.setPrimaryClip(ClipData.newPlainText("netwatch", sb.toString()))
        toast("${list.size} 個をコピーしました。チャットに貼ってください")
    }

    private fun toast(s: String) = Toast.makeText(this, s, Toast.LENGTH_LONG).show()

    // ---------- データ ----------
    private fun loadApps() {
        bg.execute {
            val pm = packageManager
            val pkgs = if (Build.VERSION.SDK_INT >= 33)
                pm.getInstalledPackages(PackageManager.PackageInfoFlags.of((PackageManager.GET_PERMISSIONS or PackageManager.MATCH_DISABLED_COMPONENTS).toLong()))
            else @Suppress("DEPRECATION") pm.getInstalledPackages(PackageManager.GET_PERMISSIONS or PackageManager.MATCH_DISABLED_COMPONENTS)
            val items = ArrayList<Item>()
            for (p in pkgs) {
                val ai = p.applicationInfo ?: continue
                val perms = p.requestedPermissions ?: continue
                if (Manifest.permission.INTERNET !in perms) continue
                val label = try { ai.loadLabel(pm).toString() } catch (_: Exception) { p.packageName }
                val sys = (ai.flags and ApplicationInfo.FLAG_SYSTEM) != 0
                items.add(Item(p.packageName, label, ai.uid, sys, ai))
            }
            ui.post {
                all = items
                refreshList()
            }
        }
    }

    /** 3秒ごとに通信量を取り直して、差分から速度を出す */
    private fun tick() {
        if (!running) return
        if (Stats.hasUsageAccess(this)) {
            bg.execute {
                val now = System.currentTimeMillis()
                val s = Stats.today(this)
                ui.post { applyStats(s, now) }
            }
        }
        if (mode == 3) loadBattery(force = false)
        ui.postDelayed({ tick() }, 3000)
    }

    /** 電池の記録を読む（重いので1分に1回まで） */
    private fun loadBattery(force: Boolean) {
        if (batteryLoading) return
        val now = System.currentTimeMillis()
        if (!force && now - batteryTime < 60_000) return
        if (!Sh.ready()) { if (force) toast("電池の記録を読むには Shizuku が必要です"); return }
        batteryLoading = true
        bg.execute {
            val r = Battery.read()
            ui.post {
                batteryLoading = false
                batteryTime = System.currentTimeMillis()
                if (r == null) { toast("電池の記録を読めませんでした"); return@post }
                battery = r
                for (it in all) {
                    it.mah = r.mah[it.uid] ?: 0.0
                    it.wake = r.wake[it.uid] ?: 0
                }
                lastStats?.let { st -> applyStats(st, lastTime, keepSpeed = true) } ?: refreshList()
            }
        }
    }

    private fun pct(v: Double): String {
        val tot = battery?.totalMah ?: 0.0
        return if (tot > 0) String.format("%.1f%%", v * 100 / tot) else "-"
    }

    private val modeName get() = when (mode) { 1 -> "Wi-Fi"; 2 -> "モバイル"; else -> "合算" }

    /** keepSpeed=true は表示モードの切り替えだけ（速度は取り直さない） */
    private fun applyStats(s: Map<Int, LongArray>, now: Long, keepSpeed: Boolean = false) {
        val prev = lastStats
        val sec = (now - lastTime) / 1000.0
        val sum = LongArray(4)
        for (a in s.values) for (k in 0..3) sum[k] += a[k]
        if (!keepSpeed) {
            // uid ごとの速度（同じ uid は1回だけ数える）
            val uidSpeed = HashMap<Int, LongArray>()
            if (prev != null && sec > 0.5) {
                for ((uid, a) in s) {
                    val p = prev[uid] ?: LongArray(4)
                    uidSpeed[uid] = LongArray(4) { k -> ((a[k] - p[k]).coerceAtLeast(0) / sec).toLong() }
                }
            }
            val tot = LongArray(4)
            for (v in uidSpeed.values) for (k in 0..3) tot[k] += v[k]
            totalSpeed = tot
            for (it in all) {
                it.day = s[it.uid] ?: LongArray(4)
                it.sp = uidSpeed[it.uid] ?: LongArray(4)
            }
            lastStats = s
            lastTime = now
        }
        val t = totalSpeed
        total.text = when (mode) {
            3 -> battery.let { b ->
                if (b == null) "電池の記録を読み込み中…"
                else "前回の充電から（電池で ${b.onBattery.ifEmpty { "?" }}）推定 合計 ${Battery.fmt(b.totalMah)}\n" +
                    "裏で起こした回数 合計 ${b.wake.values.sum()} 回　※1分ごとに更新"
            }
            0 -> "今日 Wi-Fi ↓${Stats.fmt(sum[0])} ↑${Stats.fmt(sum[1])}　モバイル ↓${Stats.fmt(sum[2])} ↑${Stats.fmt(sum[3])}\n" +
                "今 ↓${Stats.fmt(Stats.rx(t, 0))}/s ↑${Stats.fmt(Stats.tx(t, 0))}/s（目安）"
            else -> "今日（$modeName） ↓${Stats.fmt(Stats.rx(sum, mode))} ↑${Stats.fmt(Stats.tx(sum, mode))}　" +
                "今 ↓${Stats.fmt(Stats.rx(t, mode))}/s ↑${Stats.fmt(Stats.tx(t, mode))}/s（目安）"
        }
        refreshList()
    }

    private var totalSpeed = LongArray(4)

    private fun refreshList() {
        blocked = Rules.blocked(this)
        var l = all.asSequence()
        l = when (filter) {
            0 -> if (mode == 3) l.filter { it.mah > 0.0 || it.wake > 0 || it.pkg in blocked }
                 else l.filter { it.rx() + it.tx() > 0 || it.pkg in blocked }
            1 -> l.filter { it.pkg in blocked }
            2 -> l.filter { it.frozen }
            else -> l
        }
        if (query.isNotEmpty()) l = l.filter { query in it.label.lowercase() || query in it.pkg.lowercase() }
        shown = if (mode == 3) l.sortedWith(
            compareByDescending<Item> { it.mah }.thenByDescending { it.wake }.thenBy { it.label }
        ).toList() else l.sortedWith(
            compareByDescending<Item> { it.rxSp() + it.txSp() }
                .thenByDescending { it.rx() + it.tx() }
                .thenBy { it.label }
        ).toList()
        for ((i, t) in tabs.withIndex()) t.alpha = if (i == filter) 1f else 0.5f
        tabs[0].text = if (mode == 3) "使用あり" else "通信あり"
        for ((i, t) in modeTabs.withIndex()) t.alpha = if (i == mode) 1f else 0.5f
        adapter.notifyDataSetChanged()
    }

    // ---------- 遮断 ----------
    private fun toggle(item: Item, block: Boolean) {
        if (block && item.netProtected()) {
            toast(if (item.uid < 10000) "Android 本体と一緒の扱いなので通信は止められません（詳細から「アプリを停止」はできる場合があります）"
                  else "このアプリは止められません")
            refreshList(); return
        }
        if (!Sh.ready()) { toast("先に Shizuku を起動・許可してください"); refreshList(); return }
        bg.execute {
            val (ok, out) = Rules.set(this, item.pkg, block)
            ui.post {
                if (ok) toast(if (block) "「${item.label}」の通信を止めました" else "「${item.label}」の通信を戻しました")
                else toast("失敗しました\n$out")
                updateStatus()
                refreshList()
                runVerify()
            }
        }
    }

    private fun confirmClearAll() {
        if (blocked.isEmpty()) { toast("遮断中のアプリはありません"); return }
        if (!Sh.ready()) { toast("先に Shizuku を起動・許可してください"); return }
        AlertDialog.Builder(this).setTitle("全部解除")
            .setMessage("遮断中の ${blocked.size} 個をすべて通信できる状態に戻しますか？")
            .setPositiveButton("戻す") { _, _ ->
                bg.execute {
                    val (ok, out) = Rules.clearAll(this)
                    ui.post { toast(if (ok) "全部戻しました" else "失敗: $out"); lastVerify = null; updateStatus(); refreshList() }
                }
            }
            .setNegativeButton("やめる", null).show()
    }

    private fun showDetail(it: Item) {
        val same = all.filter { o -> o.uid == it.uid && o.pkg != it.pkg }.joinToString("\n") { o -> "・${o.label}" }
        val msg = buildString {
            append(it.pkg).append("\nuid ").append(it.uid)
            if (it.system) append("（システムアプリ）")
            if (it.pkg in blocked) {
                val v = lastVerify
                append("\n\n遮断: ").append(when {
                    v != null && it.pkg in v.ok -> "Android 側で止まっているのを確認済み ✔"
                    v != null && it.pkg in v.bad -> "Android 側で止まっていません ⚠"
                    else -> "まだ確認できていません"
                })
            }
            val d = it.day
            val p = it.sp
            append("\n\n今日 Wi-Fi ↓").append(Stats.fmt(d[0])).append(" ↑").append(Stats.fmt(d[1]))
            append("\n今日 モバイル ↓").append(Stats.fmt(d[2])).append(" ↑").append(Stats.fmt(d[3]))
            append("\n今 Wi-Fi ↓").append(Stats.fmt(p[0])).append("/s ↑").append(Stats.fmt(p[1])).append("/s")
            append("\n今 モバイル ↓").append(Stats.fmt(p[2])).append("/s ↑").append(Stats.fmt(p[3])).append("/s")
            if (it.frozen) append("\n\n💤 アプリごと停止中（起動も通信もしません）")
            if (it.uid < 10000) append("\n\nAndroid 本体と同じ uid なので、通信だけを止めることはできません。")
            if (same.isNotEmpty()) append("\n\n同じ uid のアプリ（通信の遮断は一緒にかかります）:\n").append(same)
        }
        val b = AlertDialog.Builder(this).setTitle(it.label).setMessage(msg)
            .setPositiveButton("閉じる", null)
            .setNeutralButton("アプリ情報") { _, _ ->
                startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:${it.pkg}")))
            }
        if (it.frozen) b.setNegativeButton("停止を解除") { _, _ -> doFreeze(it, false) }
        else if (Freeze.canFreeze(it.pkg)) b.setNegativeButton("アプリを停止") { _, _ -> confirmFreeze(it) }
        b.show()
    }

    private fun confirmFreeze(it: Item) {
        AlertDialog.Builder(this).setTitle("「${it.label}」を停止")
            .setMessage("アプリそのものを止めます。起動も通信もしなくなり、アプリ一覧からも消えます。\n" +
                "困ったら「停止中」タブから、いつでも元に戻せます。")
            .setPositiveButton("停止する") { _, _ -> doFreeze(it, true) }
            .setNegativeButton("やめる", null).show()
    }

    private fun doFreeze(it: Item, freeze: Boolean) {
        if (!Sh.ready()) { toast("先に Shizuku を起動・許可してください"); return }
        bg.execute {
            val (ok, out) = Freeze.set(it.pkg, freeze)
            ui.post {
                if (ok) {
                    it.frozen = freeze
                    toast(if (freeze) "「${it.label}」を停止しました" else "「${it.label}」を元に戻しました")
                } else toast("失敗しました\n$out")
                refreshList()
            }
        }
    }

    // ---------- Claude に聞く（長押し） ----------
    private fun confirmAsk(it: Item) {
        AlertDialog.Builder(this).setTitle("「${it.label}」を止めていい？")
            .setMessage("このアプリの情報（通信量・電池・権限など）をまとめて Claude に送ります。\n" +
                "返事を見てから、スイッチ（通信を止める）や「アプリを停止」を自分で操作してください。")
            .setPositiveButton("Claudeに聞く") { _, _ -> askClaude(it) }
            .setNeutralButton("詳細") { _, _ -> showDetail(it) }
            .setNegativeButton("やめる", null).show()
    }

    private fun askClaude(it: Item) {
        val text = buildAsk(it)
        // 共有に失敗しても貼れるよう、先にコピーしておく
        getSystemService(ClipboardManager::class.java)
            .setPrimaryClip(ClipData.newPlainText("netwatch", text))
        try {
            val send = Intent(Intent.ACTION_SEND)
            send.type = "text/plain"
            send.putExtra(Intent.EXTRA_TEXT, text)
            send.setPackage("com.anthropic.claude")
            startActivity(send)
        } catch (_: Exception) {
            toast("コピーしました。Claude のチャットに貼ってください")
        }
    }

    @Suppress("DEPRECATION")
    private fun buildAsk(it: Item): String {
        val pm = packageManager
        val sb = StringBuilder()
        sb.append("【通信監視アプリから相談】このアプリを止めても大丈夫？\n")
        sb.append("名前: ").append(it.label).append("\n")
        sb.append("パッケージ: ").append(it.pkg).append("\n")
        sb.append("種別: ").append(if (it.system) "システムアプリ" else "自分で入れたアプリ")
        val sameUid = all.count { o -> o.uid == it.uid }
        if (sameUid > 1) sb.append("（uid共有 ").append(sameUid).append("個）")
        sb.append("\n")
        sb.append("現在の状態: ").append(when {
            it.frozen -> "アプリごと停止中"
            it.netProtected() -> "保護（通信は止められない）"
            it.pkg in blocked -> "通信を遮断中"
            else -> "通信可"
        }).append("\n")
        val launch = pm.getLaunchIntentForPackage(it.pkg) != null
        sb.append("起動アイコン: ").append(if (launch) "あり（ホーム画面から開くアプリ）" else "なし（裏方・部品）").append("\n")
        val installer = try {
            if (Build.VERSION.SDK_INT >= 30) pm.getInstallSourceInfo(it.pkg).installingPackageName
            else pm.getInstallerPackageName(it.pkg)
        } catch (_: Exception) { null }
        sb.append("入れた元: ").append(installer ?: "不明（直接入れた等）").append("\n")
        val d = it.day
        val p = it.sp
        sb.append("今日の通信: Wi-Fi ↓").append(Stats.fmt(d[0])).append(" ↑").append(Stats.fmt(d[1]))
            .append(" / モバイル ↓").append(Stats.fmt(d[2])).append(" ↑").append(Stats.fmt(d[3])).append("\n")
        if (p.sum() > 0) {
            sb.append("今の速度: Wi-Fi ↓").append(Stats.fmt(p[0])).append("/s ↑").append(Stats.fmt(p[1]))
                .append("/s / モバイル ↓").append(Stats.fmt(p[2])).append("/s ↑").append(Stats.fmt(p[3])).append("/s\n")
        }
        if (it.mah > 0 || it.wake > 0) {
            sb.append("電池(前回の充電から): ").append(Battery.fmt(it.mah)).append("（").append(pct(it.mah))
                .append("）/ 裏で起こした回数 ").append(it.wake)
            if (sameUid > 1) sb.append("（同じuidの合計）")
            sb.append("\n")
        }
        val perms = try {
            pm.getPackageInfo(it.pkg, PackageManager.GET_PERMISSIONS).requestedPermissions
                ?.map { x -> x.substringAfterLast('.') } ?: emptyList()
        } catch (_: Exception) { emptyList() }
        val notable = perms.filter { x -> x in NOTABLE_PERMS }.distinct()
        sb.append("権限: 全 ").append(perms.size).append(" 個")
        if (notable.isNotEmpty()) sb.append("、主なもの ").append(notable.joinToString(", "))
        sb.append("\n\n")
        sb.append("知りたいこと:\n")
        sb.append("1. 止めても問題ない？（スマホや他のアプリに影響は？）\n")
        sb.append("2. 止めるなら「通信だけ遮断」と「アプリごと停止」のどちらがいい？\n")
        sb.append("3. 止めた時に困りそうなことと、元に戻す方法\n")
        sb.append("（スマホで読むので日本語で簡潔にお願いします）")
        return sb.toString()
    }

    // ---------- 一覧 ----------
    private inner class Adapter : BaseAdapter() {
        override fun getCount() = shown.size
        override fun getItem(position: Int) = shown[position]
        override fun getItemId(position: Int) = position.toLong()

        override fun getView(position: Int, convertView: View?, parent: ViewGroup?): View {
            val v = convertView as? LinearLayout ?: makeRow()
            val icon = v.getChildAt(0) as ImageView
            val texts = v.getChildAt(1) as LinearLayout
            val name = texts.getChildAt(0) as TextView
            val sub = texts.getChildAt(1) as TextView
            val sw = v.getChildAt(2) as Switch
            val it = shown[position]
            val isBlocked = it.pkg in blocked
            val prot = it.netProtected()

            icon.setImageDrawable(iconCache.getOrPut(it.pkg) {
                try { it.info.loadIcon(packageManager) } catch (_: Exception) { packageManager.defaultActivityIcon }
            })
            val ver = lastVerify
            val mark = when {
                !isBlocked -> ""
                ver != null && it.pkg in ver.bad -> "⚠ "
                ver != null && it.pkg in ver.ok -> "⛔ "
                else -> "⛔? "
            }
            name.text = (if (it.frozen) "💤 " else "") + mark + it.label + (if (prot) "（保護）" else "")
            name.setTextColor(if (isBlocked) Color.parseColor("#FF8A80") else Color.WHITE)
            val speed = if (it.rxSp() + it.txSp() > 0)
                "　今 ↓${Stats.fmt(it.rxSp())}/s ↑${Stats.fmt(it.txSp())}/s" else ""
            val d = it.day
            val shared = all.count { o -> o.uid == it.uid } > 1
            sub.text = if (mode == 3)
                "電池 ${Battery.fmt(it.mah)}（${pct(it.mah)}）　起こした回数 ${it.wake}" +
                    (if (shared) "\n※ 同じ uid の ${all.count { o -> o.uid == it.uid }} 個の合計" else "")
            else if (mode == 0)
                "Wi-Fi ↓${Stats.fmt(d[0])} ↑${Stats.fmt(d[1])}　モバ ↓${Stats.fmt(d[2])} ↑${Stats.fmt(d[3])}$speed"
            else "今日 ↓${Stats.fmt(it.rx())} ↑${Stats.fmt(it.tx())}$speed"
            sub.setTextColor(
                if (mode == 3) (if (it.mah >= 50 || it.wake >= 100) Color.parseColor("#FFAB91") else Color.GRAY)
                else if (speed.isNotEmpty()) Color.parseColor("#80DEEA") else Color.GRAY)

            sw.setOnCheckedChangeListener(null)
            sw.isChecked = !isBlocked
            sw.isEnabled = !prot
            sw.setOnCheckedChangeListener { _, checked -> toggle(it, !checked) }
            return v
        }

        private fun makeRow(): LinearLayout {
            val row = LinearLayout(this@MainActivity)
            row.orientation = LinearLayout.HORIZONTAL
            row.gravity = Gravity.CENTER_VERTICAL
            row.setPadding(0, px(6), 0, px(6))
            row.descendantFocusability = ViewGroup.FOCUS_BLOCK_DESCENDANTS

            val icon = ImageView(this@MainActivity)
            row.addView(icon, LinearLayout.LayoutParams(px(40), px(40)))

            val texts = LinearLayout(this@MainActivity)
            texts.orientation = LinearLayout.VERTICAL
            texts.setPadding(px(10), 0, px(6), 0)
            val name = TextView(this@MainActivity)
            name.textSize = 15f
            name.setSingleLine()
            val sub = TextView(this@MainActivity)
            sub.textSize = 12f
            texts.addView(name)
            texts.addView(sub)
            row.addView(texts, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))

            val sw = Switch(this@MainActivity)
            sw.isFocusable = false
            row.addView(sw)
            return row
        }
    }
}
