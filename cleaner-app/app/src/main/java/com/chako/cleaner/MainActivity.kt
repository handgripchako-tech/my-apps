package com.chako.cleaner

import android.app.Activity
import android.app.AlertDialog
import android.content.Intent
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.media.MediaScannerConnection
import android.net.Uri
import android.os.Bundle
import android.os.Environment
import android.os.StatFs
import android.provider.Settings
import android.text.TextUtils
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.widget.BaseAdapter
import android.widget.Button
import android.widget.CheckBox
import android.widget.HorizontalScrollView
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.ListView
import android.widget.TextView
import android.widget.Toast
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

class MainActivity : Activity() {
    private val accent = Color.parseColor("#26A69A")
    private val gray = Color.parseColor("#9E9E9E")

    private lateinit var header: TextView
    private lateinit var scanBtn: Button
    private lateinit var status: TextView
    private lateinit var tabRow: LinearLayout
    private lateinit var list: ListView
    private lateinit var selInfo: TextView
    private lateinit var btnAll: Button
    private lateinit var btnNone: Button
    private lateinit var btnDel: Button
    private lateinit var btnPerm: Button

    private var results: Map<Cat, MutableList<Item>>? = null
    private var apps: List<AppEntry>? = null
    private var loadingApps = false
    private var cur = Cat.APK
    private var scanning = false
    private val adapter = Adp()
    private val dateFmt = SimpleDateFormat("yyyy/MM/dd", Locale.JAPAN)

    private fun dp(v: Int): Int = (v * resources.displayMetrics.density).toInt()

    private fun tv(s: String, size: Float = 14f, color: Int = Color.WHITE): TextView {
        val t = TextView(this)
        t.text = s
        t.textSize = size
        t.setTextColor(color)
        return t
    }

    private fun btn(s: String, onClick: () -> Unit): Button {
        val b = Button(this)
        b.text = s
        b.isAllCaps = false
        b.textSize = 14f
        b.setOnClickListener { onClick() }
        return b
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val root = LinearLayout(this)
        root.orientation = LinearLayout.VERTICAL
        root.fitsSystemWindows = true
        root.setPadding(dp(10), dp(8), dp(10), dp(6))

        val top = LinearLayout(this)
        top.orientation = LinearLayout.HORIZONTAL
        top.gravity = Gravity.CENTER_VERTICAL
        header = tv("", 14f)
        top.addView(header, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
        scanBtn = btn("スキャン") { onScan() }
        top.addView(scanBtn)
        root.addView(top)

        status = tv("", 12f, gray)
        root.addView(status)

        val hs = HorizontalScrollView(this)
        hs.isHorizontalScrollBarEnabled = false
        tabRow = LinearLayout(this)
        tabRow.orientation = LinearLayout.HORIZONTAL
        hs.addView(tabRow)
        root.addView(hs)

        list = ListView(this)
        list.adapter = adapter
        list.divider = GradientDrawable().apply { setColor(Color.parseColor("#333333")) }
        list.dividerHeight = 1
        list.setOnItemClickListener { _, _, pos, _ -> onRowClick(pos) }
        list.setOnItemLongClickListener { _, _, pos, _ -> onRowLong(pos); true }
        root.addView(list, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f))

        selInfo = tv("", 13f)
        selInfo.setPadding(0, dp(4), 0, 0)
        root.addView(selInfo)
        val bar = LinearLayout(this)
        bar.orientation = LinearLayout.HORIZONTAL
        btnAll = btn("全選択") { selectAll(true) }
        btnNone = btn("全解除") { selectAll(false) }
        btnDel = btn("削除") { onDelete() }
        btnDel.setTextColor(Color.parseColor("#FF8A80"))
        btnPerm = btn("容量と最後に使った日を出す（許可）") {
            startActivity(Intent(Settings.ACTION_USAGE_ACCESS_SETTINGS))
        }
        val lp = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f)
        bar.addView(btnAll, lp)
        bar.addView(btnNone, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
        bar.addView(btnDel, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
        bar.addView(btnPerm, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 3f))
        root.addView(bar)

        setContentView(root)
    }

    override fun onResume() {
        super.onResume()
        // アンインストールから戻ってきたときなどに一覧を最新にする
        if (cur == Cat.APPS) loadApps()
        refresh()
    }

    private fun hasFileAccess() = Environment.isExternalStorageManager()

    // ---------- 画面の更新 ----------

    private fun refresh() {
        val st = StatFs(Environment.getExternalStorageDirectory().path)
        val total = st.blockCountLong * st.blockSizeLong
        val free = st.availableBytes
        header.text = "空き ${Scanner.fmt(free)} / ${Scanner.fmt(total)}"

        scanBtn.text = when {
            scanning -> "中止"
            !hasFileAccess() -> "許可する"
            results == null -> "スキャン"
            else -> "再スキャン"
        }
        if (!hasFileAccess() && !scanning) {
            status.text = "ファイルを探して消すには「すべてのファイルへのアクセス」の許可が必要です。右上の「許可する」から ON にしてください。"
        } else if (results == null && !scanning && status.text.isEmpty()) {
            status.text = "「スキャン」で古いAPK・ゴミ・重複・大きいファイル・空フォルダを探します。"
        }

        tabRow.removeAllViews()
        for (c in Cat.values()) {
            val b = Button(this)
            b.isAllCaps = false
            b.textSize = 12f
            val sub = if (c == Cat.APPS) {
                apps?.let { "${it.size}個" } ?: ""
            } else {
                val l = results?.get(c)
                if (l == null) "" else "${l.size}件 ${Scanner.fmt(l.sumOf { it.size })}"
            }
            b.text = if (sub.isEmpty()) c.label else "${c.label}\n$sub"
            if (c == cur) {
                b.setTextColor(Color.BLACK)
                b.background = GradientDrawable().apply { setColor(accent); cornerRadius = dp(6).toFloat() }
            }
            b.setOnClickListener {
                cur = c
                if (c == Cat.APPS && apps == null) loadApps()
                refresh()
                list.setSelection(0)
            }
            val lp = LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT)
            lp.rightMargin = dp(4)
            tabRow.addView(b, lp)
        }

        val isApps = cur == Cat.APPS
        btnAll.visibility = if (isApps) View.GONE else View.VISIBLE
        btnNone.visibility = if (isApps) View.GONE else View.VISIBLE
        btnDel.visibility = if (isApps) View.GONE else View.VISIBLE
        btnPerm.visibility = if (isApps && !Apps.hasUsage(this)) View.VISIBLE else View.GONE
        btnAll.text = if (cur == Cat.DUP) "1つ残して選択" else "全選択"

        if (isApps) {
            selInfo.text = when {
                loadingApps -> "アプリを調べています…"
                else -> "タップでアンインストール／アプリ情報（キャッシュ削除）"
            }
        } else {
            val sel = items().filter { it.checked }
            selInfo.text = "選択中 ${sel.size}件・${Scanner.fmt(sel.sumOf { it.size })}" +
                (if (items().isNotEmpty()) "　（長押しで詳細）" else "")
        }
        adapter.notifyDataSetChanged()
    }

    private fun items(): MutableList<Item> = results?.get(cur) ?: ArrayList()

    // ---------- スキャン ----------

    private fun onScan() {
        if (scanning) {
            Scanner.cancel = true
            return
        }
        if (!hasFileAccess()) {
            try {
                startActivity(Intent(Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION, Uri.parse("package:$packageName")))
            } catch (_: Exception) {
                startActivity(Intent(Settings.ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION))
            }
            return
        }
        scanning = true
        status.text = "調べています…"
        refresh()
        Thread {
            val r = try {
                Scanner.scan(this) { msg -> runOnUiThread { if (scanning) status.text = msg } }
            } catch (e: Exception) {
                runOnUiThread { status.text = "エラー: ${e.message}" }
                null
            }
            runOnUiThread {
                val canceled = Scanner.cancel
                scanning = false
                if (r != null) {
                    results = r
                    val total = r.values.sumOf { l -> l.filter { it.checked }.sumOf { it.size } }
                    status.text = (if (canceled) "途中で中止しました。" else "スキャン完了。") +
                        "おすすめ（最初からチェック済み）は合計 ${Scanner.fmt(total)} です。"
                }
                refresh()
            }
        }.start()
    }

    private fun loadApps() {
        if (loadingApps) return
        loadingApps = true
        Thread {
            val a = try { Apps.load(this) } catch (_: Exception) { emptyList() }
            runOnUiThread {
                apps = a
                loadingApps = false
                refresh()
            }
        }.start()
    }

    // ---------- 選択 ----------

    private fun selectAll(on: Boolean) {
        val l = items()
        if (cur == Cat.DUP && on) {
            // グループごとにいちばん古いものを残して、他を選ぶ
            val seen = HashSet<Int>()
            for (it in l) it.checked = !seen.add(it.group)
        } else {
            for (it in l) it.checked = on
        }
        refresh()
    }

    private fun onRowClick(pos: Int) {
        if (cur == Cat.APPS) {
            val a = apps?.getOrNull(pos) ?: return
            AlertDialog.Builder(this)
                .setTitle(a.label)
                .setItems(arrayOf("アンインストール", "アプリ情報を開く（キャッシュ削除など）")) { _, w ->
                    try {
                        if (w == 0) {
                            startActivity(Intent(Intent.ACTION_DELETE, Uri.parse("package:${a.pkg}")))
                        } else {
                            startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:${a.pkg}")))
                        }
                    } catch (e: Exception) {
                        Toast.makeText(this, "開けませんでした: ${e.message}", Toast.LENGTH_SHORT).show()
                    }
                }
                .show()
            return
        }
        val it = items().getOrNull(pos) ?: return
        it.checked = !it.checked
        refresh()
    }

    private fun onRowLong(pos: Int) {
        if (cur == Cat.APPS) { onRowClick(pos); return }
        val it = items().getOrNull(pos) ?: return
        val date = if (it.file.lastModified() > 0) dateFmt.format(Date(it.file.lastModified())) else "-"
        AlertDialog.Builder(this)
            .setTitle(it.title)
            .setMessage("${it.note}\n\n場所: ${it.file.path}\n大きさ: ${Scanner.fmt(it.size)}\n更新日: $date")
            .setPositiveButton("閉じる", null)
            .show()
    }

    // ---------- 削除 ----------

    private fun onDelete() {
        val sel = items().filter { it.checked }
        if (sel.isEmpty()) {
            Toast.makeText(this, "選ばれていません", Toast.LENGTH_SHORT).show()
            return
        }
        val sb = StringBuilder()
        sb.append("${sel.size}件・${Scanner.fmt(sel.sumOf { it.size })} を削除します。\n元に戻せません。\n")
        if (cur == Cat.DUP) {
            // 全部消えてしまうグループがないか
            val all = items().groupBy { it.group }
            val wipe = all.filter { (_, g) -> g.all { it.checked } }.keys
            if (wipe.isNotEmpty()) sb.append("\n⚠ グループ ${wipe.joinToString(",")} は1つも残りません！\n")
        }
        sb.append("\n")
        for (it in sel.take(12)) sb.append("・${it.title}\n")
        if (sel.size > 12) sb.append("…ほか ${sel.size - 12}件\n")

        AlertDialog.Builder(this)
            .setTitle("削除の確認")
            .setMessage(sb.toString())
            .setPositiveButton("削除する") { _, _ -> doDelete(sel) }
            .setNegativeButton("やめる", null)
            .show()
    }

    private fun doDelete(sel: List<Item>) {
        status.text = "削除しています…"
        btnDel.isEnabled = false
        Thread {
            var ok = 0
            var ng = 0
            var freed = 0L
            val paths = ArrayList<String>()
            for (it in sel) {
                val done = try {
                    if (it.isDir) it.file.deleteRecursively() else it.file.delete()
                } catch (_: Exception) { false }
                if (done || !it.file.exists()) {
                    ok++
                    freed += it.size
                    paths.add(it.file.path)
                } else ng++
            }
            try {
                if (paths.isNotEmpty()) MediaScannerConnection.scanFile(this, paths.toTypedArray(), null, null)
            } catch (_: Exception) {}
            runOnUiThread {
                val r = results
                if (r != null) {
                    for (l in r.values) l.removeAll { !it.file.exists() }
                    // 1つしか残っていない重複グループは一覧から外す
                    r[Cat.DUP]?.let { d ->
                        val cnt = d.groupingBy { it.group }.eachCount()
                        d.removeAll { (cnt[it.group] ?: 0) < 2 }
                    }
                }
                btnDel.isEnabled = true
                status.text = "${ok}件・${Scanner.fmt(freed)} を削除しました。" + (if (ng > 0) "（${ng}件は消せませんでした）" else "")
                refresh()
            }
        }.start()
    }

    // ---------- 一覧 ----------

    private class Holder(val cb: CheckBox, val icon: ImageView, val t1: TextView, val t2: TextView)

    inner class Adp : BaseAdapter() {
        override fun getCount(): Int = if (cur == Cat.APPS) apps?.size ?: 0 else items().size
        override fun getItem(position: Int): Any? = null
        override fun getItemId(position: Int): Long = position.toLong()

        override fun getView(position: Int, convertView: View?, parent: ViewGroup?): View {
            val row: LinearLayout
            val h: Holder
            if (convertView == null) {
                row = LinearLayout(this@MainActivity)
                row.orientation = LinearLayout.HORIZONTAL
                row.gravity = Gravity.CENTER_VERTICAL
                row.setPadding(0, dp(6), 0, dp(6))
                val cb = CheckBox(this@MainActivity)
                cb.isClickable = false
                cb.isFocusable = false
                row.addView(cb)
                val iv = ImageView(this@MainActivity)
                val ilp = LinearLayout.LayoutParams(dp(36), dp(36))
                ilp.rightMargin = dp(8)
                row.addView(iv, ilp)
                val col = LinearLayout(this@MainActivity)
                col.orientation = LinearLayout.VERTICAL
                val t1 = tv("", 14f)
                t1.setTypeface(null, Typeface.BOLD)
                t1.maxLines = 2
                t1.ellipsize = TextUtils.TruncateAt.END
                val t2 = tv("", 12f, gray)
                t2.maxLines = 3
                t2.ellipsize = TextUtils.TruncateAt.END
                col.addView(t1)
                col.addView(t2)
                row.addView(col, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
                h = Holder(cb, iv, t1, t2)
                row.tag = h
            } else {
                row = convertView as LinearLayout
                h = row.tag as Holder
            }

            if (cur == Cat.APPS) {
                val a = apps?.getOrNull(position)
                h.cb.visibility = View.GONE
                if (a != null) {
                    h.icon.visibility = View.VISIBLE
                    h.icon.setImageDrawable(a.icon)
                    h.t1.text = if (a.size > 0) "${a.label}　${Scanner.fmt(a.size)}" else a.label
                    val used = if (a.lastUsed > 0) "最後に使った日 ${dateFmt.format(Date(a.lastUsed))}"
                    else if (Apps.hasUsageCached) "1年以上使っていない" else ""
                    h.t2.text = listOf(
                        if (a.version.isNotEmpty()) "v${a.version}" else "",
                        "入れた日 ${dateFmt.format(Date(a.installed))}",
                        used,
                    ).filter { it.isNotEmpty() }.joinToString("・") + "\n" + a.pkg
                }
            } else {
                val it = items().getOrNull(position)
                h.cb.visibility = View.VISIBLE
                if (it != null) {
                    h.cb.isChecked = it.checked
                    if (it.icon != null) {
                        h.icon.visibility = View.VISIBLE
                        h.icon.setImageDrawable(it.icon)
                    } else {
                        h.icon.visibility = View.GONE
                    }
                    h.t1.text = if (it.isDir && it.size == 0L) it.title else "${it.title}　${Scanner.fmt(it.size)}"
                    h.t2.text = it.note
                    h.t1.setTextColor(if (it.checked) Color.WHITE else Color.parseColor("#CFCFCF"))
                }
            }
            return row
        }
    }
}
