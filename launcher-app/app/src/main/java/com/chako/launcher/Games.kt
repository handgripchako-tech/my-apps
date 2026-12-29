package com.chako.launcher

// ゲームの見分けと起動（ホームの GAMES 用）

import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.widget.Toast
import java.io.File

/** 起動先のアプリ（再生アプリ） */
enum class Player(val label: String, val pkg: String, val color: Int) {
    TYRANOR("Tyranor", "com.tyranor.next", 0xFF7B4FD6.toInt()),
    RGSS("ツクールプレーヤー", "com.chako.rgss", 0xFFC0392B.toInt()),
    WOLF("ウディタプレーヤー", "com.chako.wolf_player", 0xFF4B3B8F.toInt()),
    NP2("PC-98", "com.chako.np2", 0xFF5B6770.toInt()),
    MSX("MSX", "com.chako.msx_app", 0xFF2A6FDB.toInt()),
    PSP("PSP", "jp.chako.psp", 0xFF1D3F72.toInt()),
    PS2("ARMSX2改", "com.chako.armsx2", 0xFF2B2F8F.toInt()),
    WINLATOR("Winlator", "com.winlator.cn", 0xFF1F8A70.toInt()),
    ARMBAT("Armbat", "dev.armbat", 0xFF8A5A1F.toInt()),
    WOLFRIUM("Wolfrium", "org.wolfnative.library", 0xFF9A3B5B.toInt());
}

/** 見つけたゲームの種類（表示用）と、標準の起動先 */
enum class Kind(val label: String, val player: Player, val tag: String) {
    ARTEMIS("アルテミス", Player.TYRANOR, "ART"),
    KIRIKIRI("吉里吉里", Player.TYRANOR, "KRK"),
    NSCRIPTER("NScripter", Player.TYRANOR, "NSC"),
    RPGMV("ツクールMV/MZ", Player.RGSS, "MV"),
    RGSS("ツクールXP/VX/Ace", Player.RGSS, "RPG"),
    WOLF("ウディタ", Player.WOLF, "WLF"),
    PC98("PC-98", Player.NP2, "98"),
    MSX("MSX", Player.MSX, "MSX"),
    PSP("PSP", Player.PSP, "PSP"),
    PS2("PS2", Player.PS2, "PS2"),
    WINDOWS("Windows", Player.WINLATOR, "WIN"),
    ARMBAT("32bitアプリ", Player.ARMBAT, "32B");
}

data class Game(val path: String, val title: String, val kind: Kind)

object Scanner {
    private val pc98Ext = setOf("hdi", "fdi", "d88", "d98", "88d", "98d", "hdm", "nhd", "thd", "hdd")
    private val msxExt = setOf("dsk", "rom", "mx1", "mx2", "cas")
    private val pspExt = setOf("cso", "pbp", "chd")

    /** .iso が PSP のものか（ルートに PSP_GAME フォルダがあるか）を、ディスクの先頭を少し読んで調べる */
    fun isPspIso(f: File): Boolean = try {
        java.io.RandomAccessFile(f, "r").use { r ->
            if (r.length() < 0x9000) return false
            val pvd = ByteArray(2048)
            r.seek(0x8000); r.readFully(pvd)
            if (String(pvd, 1, 5, Charsets.ISO_8859_1) != "CD001") return false
            // ルートディレクトリの記録（PVD の 156 バイト目から）。先頭位置と大きさは小さい順のバイト並び
            fun le32(o: Int) = (pvd[o].toInt() and 255) or ((pvd[o + 1].toInt() and 255) shl 8) or
                ((pvd[o + 2].toInt() and 255) shl 16) or ((pvd[o + 3].toInt() and 255) shl 24)
            val lba = le32(156 + 2).toLong()
            val len = le32(156 + 10).coerceIn(1, 16384)
            val buf = ByteArray(len)
            r.seek(lba * 2048); r.readFully(buf)
            String(buf, Charsets.ISO_8859_1).contains("PSP_GAME")
        }
    } catch (e: Exception) {
        false
    }
    /** .iso / .bin が PS2 のものか（ルートの SYSTEM.CNF に BOOT2 がある。PS1 は BOOT） */
    fun isPs2Iso(f: File): Boolean = try {
        java.io.RandomAccessFile(f, "r").use { r ->
            fun le32(b: ByteArray, o: Int) = (b[o].toInt() and 255) or ((b[o + 1].toInt() and 255) shl 8) or
                ((b[o + 2].toInt() and 255) shl 16) or ((b[o + 3].toInt() and 255) shl 24)
            // 1セクタの大きさと中身の始まり: ISO は 2048/0、CD の生 bin は 2352/24（MODE2）か 2352/16（MODE1）
            var size = 2048L
            var skip = 0L
            fun read(lba: Long, len: Int): ByteArray {
                val out = ByteArray(len)
                var done = 0
                var n = lba
                while (done < len) {
                    r.seek(n * size + skip)
                    val c = minOf(2048, len - done)
                    r.readFully(out, done, c)
                    done += c
                    n++
                }
                return out
            }
            var pvd: ByteArray? = null
            for ((s, k) in listOf(2048L to 0L, 2352L to 24L, 2352L to 16L)) {
                size = s
                skip = k
                if (r.length() < 17 * s) continue
                val p = read(16, 2048)
                if (String(p, 1, 5, Charsets.ISO_8859_1) == "CD001") {
                    pvd = p
                    break
                }
            }
            val v = pvd ?: return false
            val buf = read(le32(v, 156 + 2).toLong(), le32(v, 156 + 10).coerceIn(1, 16384))
            // ディレクトリの記録は、名前の 31 バイト前に先頭位置、23 バイト前に大きさがある
            val at = String(buf, Charsets.ISO_8859_1).indexOf("SYSTEM.CNF")
            if (at < 33) return false
            val cnf = read(le32(buf, at - 31).toLong(), le32(buf, at - 23).coerceIn(1, 2048))
            String(cnf, Charsets.ISO_8859_1).contains("BOOT2")
        }
    } catch (e: Exception) {
        false
    }

    /** chd / cso は中を見ずに、「ps2」という名前のフォルダの下にあれば PS2 とする */
    private fun inPs2Folder(f: File) = f.parent?.split('/')?.any { it.equals("ps2", true) } == true

    private val skipDirs = setOf("android", "dcim", "pictures", "movies", "music", "notifications",
        "ringtones", "alarms", "podcasts", "audiobooks", "recordings")

    fun scan(roots: List<String>): List<Game> {
        val out = ArrayList<Game>()
        val seen = HashSet<String>()
        for (r in roots) {
            val d = File(r)
            if (d.isDirectory) walk(d, 4, out, seen, true)
        }
        return out
    }

    private fun walk(dir: File, depth: Int, out: MutableList<Game>, seen: MutableSet<String>, isRoot: Boolean = false) {
        val list = dir.listFiles() ?: return
        // 探す場所そのもの（Download など）はゲーム扱いしない。
        // インストーラーの exe などが置いてあると、Download 全体が Windows のゲームに見えてしまうため
        val kind = if (isRoot) null else detectDir(dir, list)
        if (kind != null) {
            if (seen.add(dir.path)) out.add(Game(dir.path, titleFor(dir), kind))
            return  // ゲームのフォルダの中はそれ以上探さない
        }
        // ディスクイメージは1つずつ並べる
        for (f in list) {
            if (!f.isFile) continue
            val ext = f.extension.lowercase()
            val k = when (ext) {
                in pc98Ext -> Kind.PC98
                in msxExt -> Kind.MSX
                in pspExt -> if (ext != "pbp" && inPs2Folder(f)) Kind.PS2 else Kind.PSP
                "iso" -> if (isPspIso(f)) Kind.PSP else if (isPs2Iso(f)) Kind.PS2 else null
                "bin" -> if (isPs2Iso(f)) Kind.PS2 else null
                else -> null
            } ?: continue
            if (seen.add(f.path)) out.add(Game(f.path, f.nameWithoutExtension, k))
        }
        if (depth <= 0) return
        for (f in list.sortedBy { it.name.lowercase() }) {
            if (!f.isDirectory || f.name.startsWith(".")) continue
            if (f.name.lowercase() in skipDirs) continue
            walk(f, depth - 1, out, seen)
        }
    }

    // 「屋上の百合霊さん/Files/xxx.exe」のように、ゲームの中身が汎用の名前のフォルダに入っているときは親の名前を使う
    private val genericNames = setOf("files", "bin", "game", "program", "exe", "system", "data", "x86", "x64", "win32", "win64", "app")

    private fun titleFor(dir: File): String =
        if (dir.name.lowercase() in genericNames) dir.parentFile?.name ?: dir.name else dir.name

    fun detectDir(dir: File, list: Array<File>): Kind? {
        val names = list.associateBy { it.name.lowercase() }
        fun has(n: String) = names.containsKey(n)
        fun sub(n: String): Array<File>? = names[n]?.takeIf { it.isDirectory }?.listFiles()

        // ウディタ: Data.wolf か Data/*.wolf か Data/BasicData
        val data = sub("data")
        if (has("data.wolf")) return Kind.WOLF
        if (data != null && (data.any { it.name.lowercase().endsWith(".wolf") } ||
                data.any { it.isDirectory && it.name.equals("BasicData", true) })) return Kind.WOLF
        // ツクールXP/VX/Ace: Game.ini + 暗号アーカイブ か Data/*.rxdata 等
        if (has("game.ini")) {
            if (list.any { it.name.lowercase().let { n -> n.startsWith("game.rgss") } }) return Kind.RGSS
            if (data != null && data.any {
                    val n = it.name.lowercase()
                    n.endsWith(".rxdata") || n.endsWith(".rvdata") || n.endsWith(".rvdata2")
                }) return Kind.RGSS
        }
        // アルテミス: *.pfs（root.pfs、root.pfs.000 など）
        if (list.any { val n = it.name.lowercase(); n.endsWith(".pfs") || n.contains(".pfs.") }) return Kind.ARTEMIS
        // 吉里吉里: *.xp3
        if (list.any { it.isFile && it.name.lowercase().endsWith(".xp3") }) return Kind.KIRIKIRI
        // NScripter / ONScripter
        if (has("0.txt") || has("00.txt") || has("nscript.dat") || has("nscr_sec.dat") || has("arc.nsa")) return Kind.NSCRIPTER
        // ツクールMV/MZ
        val www = sub("www")
        if (www != null && www.any { it.name.equals("js", true) }) return Kind.RPGMV
        val js = sub("js")
        if (js != null && js.any { val n = it.name.lowercase(); n == "rmmz_core.js" || n == "rpg_core.js" }) return Kind.RPGMV
        // その他の Windows ゲーム
        if (list.any { it.isFile && it.name.lowercase().endsWith(".exe") && !isHelperExe(it.name) }) return Kind.WINDOWS
        return null
    }

    fun isHelperExe(name: String): Boolean {
        val n = name.lowercase()
        return listOf("unins", "setup", "install", "config", "setting", "update", "crash", "dxsetup",
            "vcredist", "directx", "launcher_cfg").any { n.contains(it) }
    }

    /** Windows ゲームで起動する exe を決める（Game.exe 優先、無ければ一番大きい exe） */
    fun pickExe(dir: File): File? {
        val exes = dir.listFiles()?.filter { it.isFile && it.name.lowercase().endsWith(".exe") } ?: return null
        exes.firstOrNull { it.name.equals("Game.exe", true) }?.let { return it }
        return exes.filterNot { isHelperExe(it.name) }.maxByOrNull { it.length() } ?: exes.maxByOrNull { it.length() }
    }
}

object Launch {
    fun installed(c: Context, p: Player): Boolean = try {
        c.packageManager.getPackageInfo(p.pkg, 0); true
    } catch (e: Exception) {
        false
    }

    /** 起動できたら null、できなければ理由 */
    /** wl: Winlator に渡す、ゲームごとの上書き（container_name / screen_size / dxwrapper など。空なら渡さない） */
    fun start(c: Context, g: Game, p: Player, wl: Map<String, String> = emptyMap()): String? {
        if (!installed(c, p)) return "${p.label} が入っていません"
        val f = File(g.path)
        val i: Intent = when (p) {
            Player.TYRANOR -> Intent("com.chako.tyranor.PLAY").setPackage(p.pkg).putExtra("path", g.path)
            Player.RGSS -> if (g.kind == Kind.RPGMV) {
                // MV/MZ はフォルダを渡す（本体が www の中にある形はそちら）
                val web = File(f, "www").takeIf { File(it, "index.html").isFile } ?: f
                Intent("com.chako.rgss.PLAY").setPackage(p.pkg).putExtra("path", web.path)
            } else {
                val ini = File(f, "Game.ini").takeIf { it.exists() }
                    ?: f.listFiles()?.firstOrNull { it.name.equals("Game.ini", true) }
                    ?: return "Game.ini が見つかりません"
                Intent("com.chako.rgss.PLAY").setPackage(p.pkg).putExtra("path", ini.path)
            }
            Player.NP2 -> {
                if (!f.isFile) return "PC-98 はディスクイメージ（.hdi など）を選んでください"
                Intent("com.chako.np2.PLAY").setPackage(p.pkg).putExtra("path", g.path)
            }
            Player.WINLATOR -> {
                val dir = if (f.isDirectory) f else f.parentFile ?: return "場所が不正です"
                // 長押しで選んだ exe があればそれ、無ければ自動で選ぶ
                val chosen = wl["exe"]?.let { File(dir, it) }?.takeIf { it.isFile }
                val exe = chosen ?: (if (f.isFile && f.name.lowercase().endsWith(".exe")) f else Scanner.pickExe(dir))
                    ?: return "exe が見つかりません"
                val cnc = wl["cncddraw"] == "1"
                CncDdraw.apply(c, dir, cnc)?.let { return it }
                Intent().setClassName(p.pkg, "com.winlator.ExternalLaunchActivity")
                    .putExtra("dir_path", dir.path)
                    .putExtra("exe_path", exe.name)
                    .putExtra("lc_all", "ja_JP.UTF-8")
                    .putExtra("tz", "Asia/Tokyo")
                    .putExtra("launch_id", "gamelauncher:" + dir.path)
                    .also { i ->
                        wl.forEach { (k, v) ->
                            if (v.isNotBlank() && k !in setOf("exe", "dxwrapper", "cncddraw", "fit", "args", "box64", "pad")) i.putExtra(k, v)
                        }
                        // コントローラーの割り当て（winlator-cn がこれから専用の操作プロファイルを作る）
                        wl["pad"]?.takeIf { it.isNotBlank() }?.let { i.putExtra("pad_map", it) }
                        val ov = org.json.JSONObject()
                        // wined3d_gl / wined3d_gdi は wined3d ＋ 描き方（renderer）の指定にする（Tyranor と同じやり方）
                        when (val dx = wl["dxwrapper"] ?: "") {
                            "" -> Unit
                            "wined3d_gl", "wined3d_gdi" -> {
                                i.putExtra("dxwrapper", "wined3d")
                                val r = if (dx == "wined3d_gdi") "gdi" else "gl"
                                ov.put("dxwrapperConfig", "renderer=$r")
                            }
                            else -> i.putExtra("dxwrapper", dx)
                        }
                        // cnc-ddraw: ddraw.dll を置くだけ。Wine 内蔵より優先させる設定（WINEDLLOVERRIDES=ddraw=n,b）は
                        // winlator-cn のコンテナの環境変数に自分で足す（ここで envVars を渡すとコンテナの環境変数が丸ごと置き換わるため）
                        // 窓を画面に合わせる（比率は保つ。大きすぎて見切れるゲーム対策）。標準は ON
                        if (wl["fit"] != "0") ov.put("forceFullscreen", "1")
                        if (wl["fit"] == "2") ov.put("zoomFit", "1")
                        // exe に渡す追加の起動オプション（NW.js ゲームの黒画面対策の --disable-gpu など）
                        val isNw = File(dir, "nw.pak").exists() || File(dir, "nw.exe").exists() || File(dir, "icudtl.dat").exists()
                        (if (wl.containsKey("args")) wl["args"] else if (isNw) "--in-process-gpu --use-angle=d3d9" else null)
                            ?.takeIf { it.isNotBlank() }?.let { ov.put("execArgs", it) }
                        wl["box64"]?.takeIf { it.isNotBlank() }?.let { ov.put("box64Version", it) }
                        if (ov.length() > 0) i.putExtra("overrides", ov.toString())
                    }
            }
            Player.MSX -> {
                if (!f.isFile) return "MSX はディスク/ROM（.dsk など）を選んでください"
                Intent("com.chako.msx.PLAY").setPackage(p.pkg).putExtra("path", g.path)
            }
            Player.PSP -> {
                if (!f.isFile) return "PSP は ISO / CSO / PBP のファイルを選んでください"
                // ファイルの場所（file://）を他のアプリへ渡すと Android が拒否するので、その検査を切る
                try { android.os.StrictMode.setVmPolicy(android.os.StrictMode.VmPolicy.Builder().build()) } catch (e: Throwable) {}
                Intent(Intent.ACTION_VIEW)
                    .setClassName(p.pkg, "org.ppsspp.ppsspp.PpssppActivity")
                    .setData(android.net.Uri.fromFile(f))
            }
            // ARMSX2 のホーム画面ショートカットと同じ呼び方（path にファイルの場所）
            Player.PS2 -> {
                if (!f.isFile) return "PS2 は ISO / BIN / CHD / CSO のファイルを選んでください"
                Intent(Intent.ACTION_VIEW)
                    .setClassName(p.pkg, "com.armsx2.Main")
                    .putExtra("path", g.path)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP)
            }
            // Armbat のホーム画面ショートカットと同じ呼び方（launch にパッケージ名）
            Player.ARMBAT -> {
                val name = c.packageManager.getPackageArchiveInfo(g.path, 0)?.packageName
                    ?: return "APK を読めません"
                Intent(Intent.ACTION_MAIN)
                    .setClassName(p.pkg, "dev.armbat.MainActivity")
                    .putExtra("launch", name)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            // Wolfrium（改造版 v10 以降）はゲーム名で開く。前の画面が残っていると名前が届かないので開き直す
            Player.WOLFRIUM -> Intent(Intent.ACTION_MAIN)
                .setClassName(p.pkg, "org.wolfnative.library.SplashActivity")
                .putExtra("play", g.title)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK)
            // ウディタはまだ直接起動の入口が無いので、アプリを開くだけ
            Player.WOLF -> c.packageManager.getLaunchIntentForPackage(p.pkg)
                ?: return "${p.label} を開けません"
        }
        return try {
            c.startActivity(i)
            if (p == Player.WOLF) {
                Toast.makeText(c, "${p.label} を開きました。中でゲームを選んでください", Toast.LENGTH_LONG).show()
            }
            null
        } catch (e: ActivityNotFoundException) {
            "${p.label} が直接起動に対応していません。${p.label} を新しい版に更新してください"
        } catch (e: Exception) {
            "起動できませんでした: ${e.message}"
        }
    }
}

/**
 * cnc-ddraw（古い DirectDraw のゲームの真っ暗対策）をゲームのフォルダに置く／片付ける。
 * 自分で置いた印に ddraw.chako を作り、元からあった ddraw.dll は上書きも削除もしない。
 */
object CncDdraw {
    private const val MARK = "ddraw.chako"

    /** 失敗したら理由、うまくいけば null */
    fun apply(c: Context, dir: File, on: Boolean): String? {
        val dll = File(dir, "ddraw.dll")
        val mark = File(dir, MARK)
        return try {
            if (on) {
                if (dll.exists() && !mark.exists()) return null  // 元からある ddraw.dll はそのまま使う
                c.assets.open("cncddraw/ddraw.dll").use { inp -> dll.outputStream().use { inp.copyTo(it) } }
                mark.writeText("ホーム（GAMES）が置いた cnc-ddraw。設定をOFFにすると消します\n")
                // 描き方は CPU（gdi）にする。標準の auto だと Wine 上の Direct3D/OpenGL を通って止まることがある
                val ini = File(dir, "ddraw.ini")
                if (ini.exists()) {
                    val t = ini.readText()
                    val r = Regex("(?m)^renderer=.*$")
                    ini.writeText(if (r.containsMatchIn(t)) t.replace(r, "renderer=gdi") else t.replaceFirst("[ddraw]", "[ddraw]\nrenderer=gdi"))
                } else {
                    ini.writeText("[ddraw]\nrenderer=gdi\nmaintas=true\n")
                }
            } else if (mark.exists()) {
                dll.delete()
                File(dir, "ddraw.ini").delete()
                mark.delete()
            }
            null
        } catch (e: Exception) {
            "cnc-ddraw を置けませんでした: ${e.message}"
        }
    }
}

/** Armbat に入っている APK（/sdcard/armbat）。探し直さなくても毎回ここを見る */
object ArmbatGames {
    private val titles = HashMap<String, String>()

    fun list(c: Context): List<Game> {
        val dir = File(android.os.Environment.getExternalStorageDirectory(), "armbat")
        val apks = dir.listFiles { f -> f.isFile && f.name.endsWith(".apk", true) } ?: return emptyList()
        return apks.map { f -> Game(f.path, titles.getOrPut(f.path + f.lastModified()) { label(c, f) }, Kind.ARMBAT) }
    }

    private fun label(c: Context, f: File): String = try {
        val ai = c.packageManager.getPackageArchiveInfo(f.path, 0)!!.applicationInfo!!
        ai.sourceDir = f.path
        ai.publicSourceDir = f.path
        c.packageManager.getApplicationLabel(ai).toString()
    } catch (e: Exception) {
        f.nameWithoutExtension
    }

    /** APK のアイコンを 16:9 の黒地の中央に置いた画像（サムネの元）。作れなければ null */
    fun iconImage(c: Context, apk: File, outDir: File): File? = try {
        val out = File(outDir, "apkicon-${apk.name}-${apk.lastModified()}.png")
        if (!out.exists()) {
            val ai = c.packageManager.getPackageArchiveInfo(apk.path, 0)!!.applicationInfo!!
            ai.sourceDir = apk.path
            ai.publicSourceDir = apk.path
            val icon = c.packageManager.getApplicationIcon(ai)
            val b = android.graphics.Bitmap.createBitmap(320, 180, android.graphics.Bitmap.Config.ARGB_8888)
            val cv = android.graphics.Canvas(b)
            cv.drawColor(0xFF000000.toInt())
            icon.setBounds(80, 10, 240, 170)
            icon.draw(cv)
            out.outputStream().use { b.compress(android.graphics.Bitmap.CompressFormat.PNG, 100, it) }
        }
        out
    } catch (e: Exception) {
        null
    }
}

/** ゲームのサムネ用の画像を探す・PC-98 風（4096色＋ディザ）に変換する */
object Thumbs {
    private val ext = setOf("png", "jpg", "jpeg", "bmp", "webp")
    private val keys = listOf("title", "cover", "logo", "key", "visual", "package", "thumb", "banner", "main", "icon")

    private fun isImage(f: File) = f.isFile && f.extension.lowercase() in ext && f.length() in 4096L..16_000_000L

    /** ゲームのフォルダ（ファイルのゲームは同じ名前の画像だけ）から画像の候補を集める */
    fun candidates(path: String, limit: Int = 80): List<File> {
        val p = File(path)
        if (!p.isDirectory) {
            val base = p.nameWithoutExtension
            return ext.map { File(p.parentFile, "$base.$it") }.filter { isImage(it) }
        }
        val out = ArrayList<File>()
        var visited = 0
        fun walk(d: File, depth: Int) {
            if (out.size >= limit || visited > 600) return
            val l = d.listFiles() ?: return
            for (f in l.sortedBy { it.name.lowercase() }) {
                visited++
                if (f.isFile && isImage(f)) out.add(f)
                if (out.size >= limit || visited > 600) return
            }
            if (depth >= 3) return
            for (f in l.sortedBy { it.name.lowercase() }) if (f.isDirectory && !f.name.startsWith(".")) walk(f, depth + 1)
        }
        walk(p, 0)
        return out
    }

    /** いちばん「タイトル絵らしい」画像を選ぶ（名前に title・cover などがあるもの、そのあと大きいもの） */
    fun auto(path: String): File? {
        val c = candidates(path)
        if (c.isEmpty()) return null
        fun score(f: File): Int {
            val n = f.nameWithoutExtension.lowercase()
            val i = keys.indexOfFirst { n.contains(it) }
            return if (i < 0) 100 else i
        }
        return c.minWithOrNull(compareBy<File> { score(it) }.thenByDescending { minOf(it.length(), 3_000_000L) })
    }

    private val bayer = intArrayOf(0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5)

    /** 見た目: 0 = 16色（PC-98 風）, 1 = 4096色, 2 = 8色（ホームのアイコンと同じ原色） */
    val styleNames = listOf("16色（PC-98風）", "4096色", "8色（原色）", "16色（ベタ塗り風）", "8色（ベタ塗り風）")

    private val primary8 = intArrayOf(
        0x000000, 0x0000FF, 0xFF0000, 0xFF00FF, 0x00FF00, 0x00FFFF, 0xFFFF00, 0xFFFFFF
    )

    /** 12bit（4096色）の色から、色の多い所を割っていって n 色の代表色を決める */
    private fun medianCut(colors: IntArray, n: Int): IntArray {
        var boxes = listOf(colors.toList())
        while (boxes.size < n) {
            val idx = boxes.indices.filter { boxes[it].size > 1 }.maxByOrNull { i ->
                val b = boxes[i]
                maxOf(b.maxOf { (it shr 16) and 255 } - b.minOf { (it shr 16) and 255 },
                    b.maxOf { (it shr 8) and 255 } - b.minOf { (it shr 8) and 255 },
                    b.maxOf { it and 255 } - b.minOf { it and 255 }) * 1000 + b.size
            } ?: break
            val b = boxes[idx]
            val rr = b.maxOf { (it shr 16) and 255 } - b.minOf { (it shr 16) and 255 }
            val gg = b.maxOf { (it shr 8) and 255 } - b.minOf { (it shr 8) and 255 }
            val bb = b.maxOf { it and 255 } - b.minOf { it and 255 }
            val sh = if (rr >= gg && rr >= bb) 16 else if (gg >= bb) 8 else 0
            val s = b.sortedBy { (it shr sh) and 255 }
            val h = s.size / 2
            boxes = boxes.filterIndexed { i, _ -> i != idx } + listOf(s.subList(0, h), s.subList(h, s.size))
        }
        return boxes.map { b ->
            val r = b.sumOf { (it shr 16) and 255 } / b.size
            val gr = b.sumOf { (it shr 8) and 255 } / b.size
            val bl = b.sumOf { it and 255 } / b.size
            // 12bit（4096色）に丸める
            ((r / 17 * 17) shl 16) or ((gr / 17 * 17) shl 8) or (bl / 17 * 17)
        }.toIntArray()
    }

    /** 色の境目を残して、なだらかな所を平らにする（アニメ塗りに近づける） */
    private fun flatten(src: IntArray, w: Int, h: Int, passes: Int): IntArray {
        var cur = src
        val r = 2
        val inv = 1f / (2f * 30f * 30f)
        repeat(passes) {
            val out = IntArray(w * h)
            for (y in 0 until h) for (x in 0 until w) {
                val c = cur[y * w + x]
                val cr = (c shr 16) and 255; val cg = (c shr 8) and 255; val cb = c and 255
                var sr = 0f; var sg = 0f; var sb = 0f; var sw = 0f
                for (dy in -r..r) {
                    val yy = y + dy
                    if (yy < 0 || yy >= h) continue
                    for (dx in -r..r) {
                        val xx = x + dx
                        if (xx < 0 || xx >= w) continue
                        val q = cur[yy * w + xx]
                        val qr = (q shr 16) and 255; val qg = (q shr 8) and 255; val qb = q and 255
                        val d = ((qr - cr) * (qr - cr) + (qg - cg) * (qg - cg) + (qb - cb) * (qb - cb)).toFloat()
                        val wt = Math.exp((-d * inv).toDouble()).toFloat()
                        sr += qr * wt; sg += qg * wt; sb += qb * wt; sw += wt
                    }
                }
                out[y * w + x] = (0xFF shl 24) or ((sr / sw).toInt() shl 16) or ((sg / sw).toInt() shl 8) or (sb / sw).toInt()
            }
            cur = out
        }
        return cur
    }

    /** 16:9 に切り出して小さくし、決まった色だけで描き直す（細かい点で階調を出す） */
    fun toPc98(src: File, style: Int): android.graphics.Bitmap? {
        val w = when (style) { 1 -> 256; 2 -> 160; else -> 320 }
        val h = when (style) { 1 -> 144; 2 -> 90; else -> 180 }
        val o = android.graphics.BitmapFactory.Options().apply { inJustDecodeBounds = true }
        android.graphics.BitmapFactory.decodeFile(src.path, o)
        if (o.outWidth <= 0 || o.outHeight <= 0) return null
        var s = 1
        while (o.outWidth / (s * 2) >= w * 2 && o.outHeight / (s * 2) >= h * 2) s *= 2
        val b = android.graphics.BitmapFactory.decodeFile(src.path, android.graphics.BitmapFactory.Options().apply { inSampleSize = s }) ?: return null
        val ar = w.toFloat() / h
        var cw = b.width
        var ch = (cw / ar).toInt()
        if (ch > b.height) { ch = b.height; cw = (ch * ar).toInt() }
        val crop = android.graphics.Bitmap.createBitmap(b, (b.width - cw) / 2, (b.height - ch) / 2, cw, ch)
        val sm = android.graphics.Bitmap.createScaledBitmap(crop, w, h, true)
        var px = IntArray(w * h)
        sm.getPixels(px, 0, w, 0, 0, w, h)
        var edge: BooleanArray? = null
        if (style >= 3) {
            px = flatten(px, w, h, 2)
            // 影は濃く、光は白に寄せる（中間色を減らす）
            for (i in px.indices) {
                val c = px[i]
                fun cv(v: Int): Int { val x = v / 255f; val y = x * x * (3f - 2f * x); return ((x * 0.4f + y * 0.6f) * 255f).toInt().coerceIn(0, 255) }
                px[i] = (0xFF shl 24) or (cv((c shr 16) and 255) shl 16) or (cv((c shr 8) and 255) shl 8) or cv(c and 255)
            }
            // 色の境目の暗い側に、1ピクセルの輪郭を置く
            val lum = IntArray(w * h) { i -> val c = px[i]; (((c shr 16) and 255) * 3 + ((c shr 8) and 255) * 6 + (c and 255)) / 10 }
            val e = BooleanArray(w * h)
            for (y in 0 until h) for (x in 0 until w) {
                val l = lum[y * w + x]
                val nb = intArrayOf(if (x + 1 < w) lum[y * w + x + 1] else l, if (y + 1 < h) lum[(y + 1) * w + x] else l,
                    if (x > 0) lum[y * w + x - 1] else l, if (y > 0) lum[(y - 1) * w + x] else l)
                if (nb.any { it - l > 70 }) e[y * w + x] = true
            }
            edge = e
        }
        if (style == 1) {
            for (y in 0 until h) for (x in 0 until w) {
                val c = px[y * w + x]
                val t = (bayer[(y and 3) * 4 + (x and 3)] + 0.5f) / 16f
                fun q(v: Int): Int = minOf(15, (v * 15 / 255f + t).toInt()) * 17
                px[y * w + x] = (0xFF shl 24) or (q((c shr 16) and 0xFF) shl 16) or (q((c shr 8) and 0xFF) shl 8) or q(c and 0xFF)
            }
        } else {
            val pal = if (style == 2 || style == 4) primary8 else medianCut(IntArray(px.size) { i ->
                val c = px[i]
                ((((c shr 16) and 255) / 17 * 17) shl 16) or ((((c shr 8) and 255) / 17 * 17) shl 8) or ((c and 255) / 17 * 17)
            }, 16)
            val spread = when (style) { 2 -> 110f; 3 -> 40f; 4 -> 70f; else -> 56f }
            for (y in 0 until h) for (x in 0 until w) {
                val c = px[y * w + x]
                val d = (if (style >= 3) (intArrayOf(0, 2, 3, 1)[(y and 1) * 2 + (x and 1)] + 0.5f) / 4f - 0.5f else (bayer[(y and 3) * 4 + (x and 3)] + 0.5f) / 16f - 0.5f) * spread
                val r = (((c shr 16) and 255) + d).coerceIn(0f, 255f)
                val gg = (((c shr 8) and 255) + d).coerceIn(0f, 255f)
                val bl = ((c and 255) + d).coerceIn(0f, 255f)
                var best = 0
                var bd = Float.MAX_VALUE
                for (k in pal.indices) {
                    val pr = (pal[k] shr 16) and 255
                    val pg = (pal[k] shr 8) and 255
                    val pb = pal[k] and 255
                    val dd = (r - pr) * (r - pr) + (gg - pg) * (gg - pg) + (bl - pb) * (bl - pb)
                    if (dd < bd) { bd = dd; best = k }
                }
                px[y * w + x] = (0xFF shl 24) or (if (edge != null && edge[y * w + x]) pal.minByOrNull { ((it shr 16) and 255) * 3 + ((it shr 8) and 255) * 6 + (it and 255) }!! else pal[best])
            }
        }
        val out = android.graphics.Bitmap.createBitmap(w, h, android.graphics.Bitmap.Config.ARGB_8888)
        out.setPixels(px, 0, w, 0, 0, w, h)
        return out
    }
}
