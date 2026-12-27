package com.chako.savevault

import android.content.Context
import android.os.Build
import android.os.Environment
import org.json.JSONObject
import java.io.File
import java.net.HttpURLConnection
import java.net.URL
import java.net.URLEncoder

data class Version(val id: String, val mtime: Long, val size: Long, val device: String)
data class Entry(val app: String, val path: String, val versions: List<Version>)

object Vault {
    const val DEFAULT_URL = "http://100.102.7.80:5000"
    private val sd: File get() = Environment.getExternalStorageDirectory()

    val labels = mapOf("rgss" to "ツクール", "np2" to "98", "psp" to "PSP", "winlator" to "Winlator")

    // 各ゲームアプリが控えを書く場所
    private fun sources() = mapOf(
        "rgss" to File(sd, "RPGPlayer/saves"),
        "np2" to File(sd, "ChakoSaves/np2"),
        "psp" to pspRoot(),
        "winlator" to File(sd, "ChakoSaves/winlator"),
    )

    // PSP は控えを作らず、本体が使っているメモリースティックを直接読み書きする
    private fun pspRoot() = File(sd, "Download/psp/PSP")

    private fun files(app: String, dir: File): Sequence<File> {
        // PSP はゲーム本体なども同じ場所にあるので、セーブとステートだけ見る
        val all = if (app != "psp") dir.walkTopDown() else
            File(dir, "SAVEDATA").walkTopDown() + File(dir, "PPSSPP_STATE").walkTopDown().filter { it.name.endsWith(".ppst") }
        return all.filter { it.isFile && !it.name.endsWith(".part") }
    }

    fun prefs(c: Context) = c.getSharedPreferences("vault", Context.MODE_PRIVATE)
    fun url(c: Context) = prefs(c).getString("url", DEFAULT_URL)!!.trimEnd('/')
    private fun enc(s: String) = URLEncoder.encode(s, "UTF-8")

    private fun open(u: String) = (URL(u).openConnection() as HttpURLConnection).apply {
        connectTimeout = 8000
        readTimeout = 120000
    }

    private fun check(h: HttpURLConnection) {
        val code = h.responseCode
        if (code != 200) throw Exception("サーバーのエラー $code")
    }

    /** 前に送ってから変わったファイルを送る。送った数を返す */
    @Synchronized
    fun sync(c: Context): Int {
        if (!Environment.isExternalStorageManager()) throw Exception("「すべてのファイルへのアクセス」を許可してください")
        val base = url(c)
        val pf = prefs(c)
        var sent = 0
        for ((app, dir) in sources()) {
            for (f in files(app, dir)) {
                val rel = f.relativeTo(dir).path
                val len = f.length()
                val mt = f.lastModified()
                val key = "sent:$base:$app/$rel"
                val mark = "$len:$mt"
                if (pf.getString(key, null) == mark) continue
                val h = open("$base/vault/api/put?app=$app&path=${enc(rel)}&mtime=$mt&size=$len&device=${enc(Build.MODEL)}")
                try {
                    h.requestMethod = "PUT"
                    h.doOutput = true
                    h.setFixedLengthStreamingMode(len)
                    h.outputStream.use { o -> f.inputStream().use { it.copyTo(o, 1 shl 16) } }
                    check(h)
                } finally {
                    h.disconnect()
                }
                pf.edit().putString(key, mark).apply()
                sent++
            }
        }
        pf.edit().putLong("last", System.currentTimeMillis()).apply()
        return sent
    }

    fun list(c: Context): List<Entry> {
        val h = open("${url(c)}/vault/api/list")
        check(h)
        val files = JSONObject(h.inputStream.bufferedReader().use { it.readText() }).getJSONArray("files")
        return (0 until files.length()).map { i ->
            val o = files.getJSONObject(i)
            val vs = o.getJSONArray("versions")
            Entry(o.getString("app"), o.getString("path"), (0 until vs.length()).map { n ->
                val v = vs.getJSONObject(n)
                Version(v.getString("id"), v.getLong("mtime"), v.getLong("size"), v.getString("device"))
            })
        }
    }

    /** PSP と Winlator のセーブは1フォルダで1組のことが多いので、同じフォルダのファイルも選んだ時点にそろえる */
    private fun group(c: Context, e: Entry, v: Version): List<Pair<Entry, Version>> {
        val grouped = e.app == "winlator" || (e.app == "psp" && e.path.startsWith("SAVEDATA/"))
        if (!grouped) return listOf(e to v)
        val folder = e.path.substringBeforeLast('/') + "/"
        val all = list(c).filter { it.app == e.app && it.path.startsWith(folder) && !it.path.removePrefix(folder).contains('/') }
        // LevelDB（ブラウザ型ゲームのセーブ）は、選んだ時点より後にできたファイルを混ぜない
        val leveldb = all.any { it.path == folder + "CURRENT" }
        return all.filter { x -> !leveldb || x.path == e.path || x.versions.any { it.mtime <= v.mtime + 60_000 } }.map { x ->
            // 選んだ時刻（同時に書かれる分の余裕1分）以前で一番新しい物。無ければ一番古い物
            val pick = if (x.path == e.path) v else
                x.versions.filter { it.mtime <= v.mtime + 60_000 }.maxByOrNull { it.mtime }
                    ?: x.versions.minByOrNull { it.mtime }!!
            x to pick
        }
    }

    /** 選んだ世代を書き戻す。先に今の控えを送るので、今のセーブもサーバーに残る */
    fun restore(c: Context, e: Entry, v: Version) {
        sync(c)
        val root = when (e.app) {
            "rgss" -> File(sd, "RPGPlayer/saves")          // 次の起動で新しい方として取り込まれる
            "np2" -> File(sd, "ChakoSaves/_restore/np2")   // 次の起動で 98 側が取り込む
            "psp" -> pspRoot()
            "winlator" -> File(sd, "ChakoSaves/_restore/winlator")   // 次の起動で Winlator 側が取り込む
            else -> throw Exception("このアプリは書き戻せません")
        }
        // 全部落とせてから置き換える（途中で切れて新旧が混ざらないように）
        val ready = mutableListOf<Pair<File, File>>()
        try {
            for ((x, w) in group(c, e, v)) {
                val out = File(root, x.path)
                if (!out.canonicalPath.startsWith(root.canonicalPath + "/")) throw Exception("おかしな名前です")
                out.parentFile?.mkdirs()
                val tmp = File(out.path + ".part")
                ready.add(tmp to out)
                val h = open("${url(c)}/vault/api/get?app=${x.app}&path=${enc(x.path)}&id=${enc(w.id)}")
                check(h)
                h.inputStream.use { i -> tmp.outputStream().use { o -> i.copyTo(o, 1 shl 16) } }
                if (tmp.length() != w.size) throw Exception("途中で切れました")
            }
            for ((tmp, out) in ready) {
                if (!tmp.renameTo(out)) { out.delete(); if (!tmp.renameTo(out)) throw Exception("書き込めませんでした") }
                out.setLastModified(System.currentTimeMillis())
            }
        } finally {
            ready.forEach { it.first.delete() }
        }
    }
}
