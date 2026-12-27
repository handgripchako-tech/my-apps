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
    private static final Pattern SKIP_DIR = Pattern.compile("(?i)microsoft|temp|cache|caches|crashdumps|wine_gecko|mozilla");
    private static final Pattern SKIP_FILE = Pattern.compile("(?i).*\\.(log|tmp|dmp|part)");
    private static final Pattern SAVE_DIR = Pattern.compile("(?i)save|saves|savedata|save_data|savefile|savefiles|sav|userdata|セーブ.*");
    private static final Pattern SAVE_FILE = Pattern.compile("(?i).*\\.(sav|ksd|kdt)");
    private static final long MAX_SIZE = 32L << 20;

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
    public synchronized void beforeRun() {
        mirror();
        File from = new File(base, "_restore/winlator");
        restore(new File(from, container), userDir, "");
        if (gameDir != null) restore(new File(from, "game/" + gameKey()), gameDir, "");
    }

    /** 変わった物だけ写す */
    public synchronized void mirror() {
        try {
            if (state.isFile()) try (InputStream in = new FileInputStream(state)) { done.load(in); }
            File out = new File(base, "winlator");
            for (String d : USER_DIRS) walk(new File(userDir, d), new File(out, container + "/" + d), 0, true);
            if (gameDir != null) walk(gameDir, new File(out, "game/" + gameKey()), 0, false);
            try (OutputStream o = new FileOutputStream(state)) { done.store(o, null); }
        }
        catch (Exception e) { log("mirror: " + e); }
    }

    /** all が false の間は、セーブらしいファイルとフォルダだけを拾う */
    private void walk(File src, File dst, int depth, boolean all) {
        File[] list = src.listFiles();
        if (list == null || depth > 8) return;
        for (File f : list) {
            String name = f.getName();
            if (Files.isSymbolicLink(f.toPath())) continue;
            if (f.isDirectory()) {
                if (SKIP_DIR.matcher(name).matches()) continue;
                boolean save = all || SAVE_DIR.matcher(name).matches();
                if (save || depth < 2) walk(f, new File(dst, name), depth + 1, save);
            }
            else if ((all || SAVE_FILE.matcher(name).matches()) && !SKIP_FILE.matcher(name).matches() && f.length() <= MAX_SIZE) {
                put(f, new File(dst, name));
            }
        }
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
