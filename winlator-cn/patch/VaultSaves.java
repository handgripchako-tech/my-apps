package com.winlator.core;

import android.os.Environment;

import java.io.*;
import java.nio.file.Files;
import java.util.*;
import java.util.regex.Pattern;

/**
 * セーブ倉庫アプリ向けの控え。コンテナ内のユーザーフォルダとゲームフォルダのセーブを
 * ChakoSaves/winlator に写し、ChakoSaves/_restore/winlator に置かれた物を起動前に取り込む。
 */
public class VaultSaves {
    private static final String[] USER_DIRS = {"Documents", "Saved Games", "AppData/Roaming", "AppData/Local", "AppData/LocalLow"};
    private static final Pattern SKIP_DIR = Pattern.compile("(?i)microsoft|temp|.*cache.*|crashdumps|crashpad|wine_gecko|mozilla|blob_storage|service worker|session storage|thumbnails|web applications|shared_proto_db|browsermetrics");
    private static final Pattern SKIP_FILE = Pattern.compile("(?i).*\\.(log|tmp|dmp|part)");
    // ブラウザ型のゲーム（NW.js など）のセーブ置き場。中身は LevelDB で、.log もセーブの一部
    private static final Pattern WEB_DIR = Pattern.compile("(?i)local storage|indexeddb|databases");
    private static final Pattern WEB_SKIP = Pattern.compile("LOCK|LOG|LOG\\.old|.*\\.(tmp|part)");
    private static final Pattern SAVE_DIR = Pattern.compile("(?i)save|saves|savedata|save_data|savefile|savefiles|sav|userdata|セーブ.*");
    private static final Pattern SAVE_FILE = Pattern.compile("(?i).*\\.(sav|ksd|kdt)|(savegame_\\d+(_header)?|globaldata|settings)\\.vndata");
    private static final long MAX_SIZE = 32L << 20;

    private static long started;   // ゲームを起動した時刻（調査ログ用）

    private final File base, state, userDir, gameDir;
    private final String container;
    private final Properties done = new Properties();

    public VaultSaves(File sd, File filesDir, int containerId, File userDir, File gameDir) {
        base = new File(sd, "ChakoSaves");
        state = new File(filesDir, "vault.properties");
        container = "c" + containerId;
        this.userDir = userDir;
        // 内部ストレージ直下や Download そのものはゲームフォルダとして扱わない
        if (gameDir == null || !gameDir.isDirectory() || gameDir.equals(sd) || gameDir.equals(new File(sd, "Download"))) this.gameDir = null;
        else this.gameDir = gameDir;
    }

    public static VaultSaves of(File filesDir, int containerId, File userDir, File gameDir) {
        return new VaultSaves(Environment.getExternalStorageDirectory(), filesDir, containerId, userDir, gameDir);
    }

    private String gameKey() {
        File parent = gameDir.getParentFile();
        return (parent == null ? "" : parent.getName() + "_") + gameDir.getName();
    }

    /** 起動前。今の物を控えてから、倉庫から書き戻された物を取り込む */
    public void beforeRun() {
        synchronized (VaultSaves.class) {
            mirror();
            File from = new File(base, "_restore/winlator");
            restore(new File(from, container), userDir, "");
            if (gameDir != null) restore(new File(from, "game/" + gameKey()), gameDir, "");
            started = System.currentTimeMillis();
        }
    }

    /** 変わった物だけ写す */
    public void mirror() {
        synchronized (VaultSaves.class) {
            try {
                if (state.isFile()) try (InputStream in = new FileInputStream(state)) { done.load(in); }
                File out = new File(base, "winlator");
                // 前の版はブラウザのキャッシュまで写していたので、一度だけ写し直す
                if (!"2".equals(done.getProperty("format"))) {
                    delete(out);
                    done.clear();
                    done.setProperty("format", "2");
                }
                for (String d : USER_DIRS) walk(new File(userDir, d), new File(out, container + "/" + d), 0, true, false, false);
                if (gameDir != null) walk(gameDir, new File(out, "game/" + gameKey()), 0, false, false, false);
                try (OutputStream o = new FileOutputStream(state)) { done.store(o, null); }
            }
            catch (Exception e) { log("mirror: " + e); }
            if (started > 0) report();
        }
    }

    /** 起動してから書き換わったファイルをログに残す（セーブの置き場を調べるため） */
    private void report() {
        List<String> found = new ArrayList<>();
        File users = userDir.getParentFile();
        File drive = users == null ? null : users.getParentFile();
        changed(drive == null ? userDir : drive, 0, found);
        if (gameDir != null) changed(gameDir, 0, found);
        log("game=" + gameDir + " changed=" + found.size());
        for (String f : found) log("  " + f);
    }

    private void changed(File dir, int depth, List<String> found) {
        File[] list = dir.listFiles();
        if (list == null || depth > 9) return;
        for (File f : list) {
            if (found.size() >= 60 || Files.isSymbolicLink(f.toPath())) continue;
            if (f.isDirectory()) {
                if (!f.getName().equalsIgnoreCase("windows") && !SKIP_DIR.matcher(f.getName()).matches()) changed(f, depth + 1, found);
            }
            else if (f.lastModified() >= started) found.add(f.getPath());
        }
    }

    /**
     * all が false の間は、セーブらしいファイルとフォルダだけを拾う。
     * browser は「User Data」の中（セーブ置き場だけ拾う）、web はそのセーブ置き場の中
     */
    private void walk(File src, File dst, int depth, boolean all, boolean browser, boolean web) {
        File[] list = src.listFiles();
        if (list == null || depth > 8) return;
        for (File f : list) {
            String name = f.getName();
            if (Files.isSymbolicLink(f.toPath())) continue;
            if (f.isDirectory()) {
                if (SKIP_DIR.matcher(name).matches()) continue;
                boolean save = all || SAVE_DIR.matcher(name).matches();
                if (save || depth < 2) walk(f, new File(dst, name), depth + 1, save,
                        browser || name.equalsIgnoreCase("User Data"), web || WEB_DIR.matcher(name).matches());
                continue;
            }
            boolean take;
            if (web) take = !WEB_SKIP.matcher(name).matches();
            else take = !browser && (all || SAVE_FILE.matcher(name).matches()) && !SKIP_FILE.matcher(name).matches();
            if (take && f.length() <= MAX_SIZE) put(f, new File(dst, name));
        }
    }

    private static void delete(File f) {
        File[] list = f.listFiles();
        if (list != null) for (File c : list) delete(c);
        f.delete();
    }

    private void put(File src, File dst) {
        String mark = src.length() + ":" + src.lastModified();
        if (mark.equals(done.getProperty(src.getPath())) && dst.isFile()) return;
        try {
            copy(src, dst);
            dst.setLastModified(src.lastModified());
            done.setProperty(src.getPath(), mark);
        }
        catch (IOException e) { log(src + ": " + e); }
    }

    private void restore(File from, File to, String rel) {
        File[] list = new File(from, rel).listFiles();
        if (list == null) return;
        if (new File(new File(from, rel), "CURRENT").isFile()) {
            File[] old = new File(to, rel).listFiles();
            if (old != null) for (File f : old) {
                if (!f.isFile()) continue;
                try {
                    copy(f, new File(state.getParentFile(), "vaultbak/" + from.getName() + "/" + rel + "/" + f.getName()));
                    f.delete();
                }
                catch (IOException e) { log(f + ": " + e); }
            }
        }
        for (File f : list) {
            String r = rel.isEmpty() ? f.getName() : rel + "/" + f.getName();
            if (f.isDirectory()) restore(from, to, r);
            else if (!f.getName().endsWith(".part")) {
                try {
                    File dst = new File(to, r);
                    // 戻す前の物を1つ残す
                    if (dst.isFile()) copy(dst, new File(state.getParentFile(), "vaultbak/" + from.getName() + "/" + r));
                    copy(f, dst);
                    f.delete();
                    log("restored " + dst);
                }
                catch (IOException e) { log(f + ": " + e); }
            }
        }
    }

    private static void copy(File src, File dst) throws IOException {
        dst.getParentFile().mkdirs();
        File tmp = new File(dst.getPath() + ".part");
        try (InputStream in = new FileInputStream(src); OutputStream out = new FileOutputStream(tmp)) {
            byte[] b = new byte[1 << 16];
            for (int n; (n = in.read(b)) > 0; ) out.write(b, 0, n);
        }
        if (!tmp.renameTo(dst)) {
            dst.delete();
            if (!tmp.renameTo(dst)) throw new IOException("rename " + dst);
        }
    }

    private void log(String s) {
        base.mkdirs();
        File f = new File(base, "winlator-vault.log");
        try (Writer w = new OutputStreamWriter(new FileOutputStream(f, f.length() < 100000), "UTF-8")) {
            w.write(new Date() + " " + s + "\n");
        }
        catch (IOException ignored) {}
    }
}
