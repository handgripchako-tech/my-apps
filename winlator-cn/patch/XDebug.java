package com.winlator.xserver;

import java.io.FileWriter;
import java.util.Map;
import java.util.TreeMap;

/** 診断用：XServer が受け取った描画命令を数えて Download/winlator-xdebug.txt に書く */
public class XDebug {
    private static final Map<String, Integer> counts = new TreeMap<>();
    private static long last = 0;

    private static final boolean ON = new java.io.File("/storage/emulated/0/Download/winlator-xdebug.on").exists();

    public static synchronized void log(String key) {
        if (!ON) return;
        Integer c = counts.get(key);
        counts.put(key, c == null ? 1 : c + 1);
        long now = System.currentTimeMillis();
        if (now - last < 2000) return;
        last = now;
        try (FileWriter w = new FileWriter("/storage/emulated/0/Download/winlator-xdebug.txt", false)) {
            for (Map.Entry<String, Integer> e : counts.entrySet()) w.write(e.getValue() + "\t" + e.getKey() + "\n");
        } catch (Throwable t) {}
    }
}
