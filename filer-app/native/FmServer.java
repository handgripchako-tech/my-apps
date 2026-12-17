package com.chako.filer_app;

import java.io.*;
import java.net.*;
import java.nio.channels.Channels;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.util.*;
import java.util.concurrent.*;

/**
 * 「このスマホを共有する」の中身。サーバー側 fm_api.py と同じ形の /fm/... を返す。
 * - Tailscale(100.64.0.0/10) から Tailscale の宛先に来た通信だけ受ける
 * - 合言葉（x-fm-key）が必要。間違いが続くとしばらく止める
 * - root の中だけ。削除は完全に消す
 * Android に依存しないので、パソコンの Java でも試せる
 */
public class FmServer {
    private static final int MAX_BODY = 1024 * 1024;
    private final File root;
    private final String rootPath;
    private final byte[] key;
    private final boolean allowLoopback;
    private ServerSocket ss;
    private ThreadPoolExecutor pool;
    private int fails = 0;
    private long blockedUntil = 0;
    private int active = 0;
    private Power power;

    /** 通信している間だけ端末を起こしておくための合図 */
    public interface Power {
        void busy();

        void idle();
    }

    /** 画像・動画の小さな絵（JPEG）。作れないものは null */
    public interface Thumbs {
        byte[] make(File f);
    }

    private Thumbs thumbs;

    public void setThumbs(Thumbs t) {
        thumbs = t;
    }

    public void setPower(Power p) {
        power = p;
    }

    private synchronized void count(int d) {
        active += d;
        if (power == null) return;
        if (d > 0) power.busy();
        else if (active == 0) power.idle();
    }

    public FmServer(File root, String key, boolean allowLoopback) throws IOException {
        this.root = root.getCanonicalFile();
        this.rootPath = this.root.getPath();
        this.key = key.getBytes(StandardCharsets.UTF_8);
        this.allowLoopback = allowLoopback;
    }

    public void start(int port) throws IOException {
        ss = new ServerSocket();
        ss.setReuseAddress(true);
        ss.bind(new InetSocketAddress(port));
        pool = new ThreadPoolExecutor(8, 8, 30, TimeUnit.SECONDS, new ArrayBlockingQueue<Runnable>(32));
        pool.allowCoreThreadTimeOut(true);
        final ServerSocket s = ss;
        Thread t = new Thread(() -> {
            while (!s.isClosed()) {
                try {
                    final Socket c = s.accept();
                    try {
                        pool.execute(() -> handle(c));
                    } catch (RejectedExecutionException e) {
                        c.close();
                    }
                } catch (IOException e) {
                    if (s.isClosed()) break;
                }
            }
        }, "fm-accept");
        t.setDaemon(true);
        t.start();
    }

    public int port() {
        return ss.getLocalPort();
    }

    public void stop() {
        try {
            if (ss != null) ss.close();
        } catch (IOException ignored) {
        }
        if (pool != null) pool.shutdownNow();
    }

    public static boolean isTailscale(InetAddress a) {
        byte[] b = a.getAddress();
        return b.length == 4 && (b[0] & 0xff) == 100 && (b[1] & 0xc0) == 64;
    }

    private static class Fail extends Exception {
        final int code;

        Fail(int code, String msg) {
            super(msg);
            this.code = code;
        }
    }

    private void handle(Socket c) {
        boolean counted = false;
        try {
            c.setSoTimeout(30000);
            InputStream in = new BufferedInputStream(c.getInputStream());
            OutputStream out = new BufferedOutputStream(c.getOutputStream());
            InetAddress from = c.getInetAddress();
            boolean ok = (isTailscale(from) && isTailscale(c.getLocalAddress())) || (allowLoopback && from.isLoopbackAddress());
            if (!ok) return;
            count(1);
            counted = true;
            try {
                serve(in, out);
            } catch (Fail f) {
                json(out, f.code, "{\"error\":" + q(f.getMessage()) + "}");
            } catch (IOException e) {
                json(out, 500, "{\"error\":" + q("読み書きに失敗しました: " + e.getMessage()) + "}");
            } catch (RuntimeException e) {
                json(out, 400, "{\"error\":" + q("リクエストが正しくありません") + "}");
            }
            out.flush();
            // 本文を読み残したまま閉じると相手に返事が届かないことがあるので、少し読み捨てる
            c.shutdownOutput();
            c.setSoTimeout(2000);
            byte[] skip = new byte[65536];
            long total = 0;
            int n;
            while (total < 8L * 1024 * 1024 && (n = in.read(skip)) > 0) total += n;
        } catch (IOException ignored) {
        } finally {
            try {
                c.close();
            } catch (IOException ignored) {
            }
            if (counted) count(-1);
        }
    }

    private static String line(InputStream in) throws IOException, Fail {
        ByteArrayOutputStream b = new ByteArrayOutputStream();
        int ch;
        while ((ch = in.read()) >= 0 && ch != '\n') {
            if (ch != '\r') b.write(ch);
            if (b.size() > 16384) throw new Fail(400, "長すぎます");
        }
        return b.toString("UTF-8");
    }

    private synchronized void checkKey(String given) throws Fail {
        if (System.currentTimeMillis() < blockedUntil) throw new Fail(429, "合言葉の間違いが多いので、1分待ってください");
        byte[] g = given == null ? new byte[0] : given.getBytes(StandardCharsets.UTF_8);
        if (!MessageDigest.isEqual(g, key)) {
            if (++fails >= 20) {
                fails = 0;
                blockedUntil = System.currentTimeMillis() + 60000;
            }
            throw new Fail(403, "合言葉が違います");
        }
        fails = 0;
    }

    private void serve(InputStream in, OutputStream out) throws IOException, Fail {
        String[] first = line(in).split(" ");
        if (first.length < 2) throw new Fail(400, "リクエストが正しくありません");
        String method = first[0], target = first[1];
        Map<String, String> head = new HashMap<>();
        for (int i = 0; i < 100; i++) {
            String h = line(in);
            if (h.isEmpty()) break;
            int p = h.indexOf(':');
            if (p > 0) head.put(h.substring(0, p).trim().toLowerCase(Locale.ROOT), h.substring(p + 1).trim());
        }
        checkKey(head.get("x-fm-key"));
        int qm = target.indexOf('?');
        String route = qm < 0 ? target : target.substring(0, qm);
        String path = "", tag = "";
        long offset = 0;
        if (qm >= 0) {
            for (String kv : target.substring(qm + 1).split("&")) {
                if (kv.startsWith("path=")) path = URLDecoder.decode(kv.substring(5), "UTF-8");
                else if (kv.startsWith("tag=")) tag = kv.substring(4);
                else if (kv.startsWith("offset=")) offset = Long.parseLong(kv.substring(7));
            }
        }
        if (!tag.isEmpty() && !tag.matches("[0-9a-f]{8,40}")) throw new Fail(400, "リクエストが正しくありません");
        long len = head.containsKey("content-length") ? Long.parseLong(head.get("content-length")) : -1;

        if (method.equals("GET") && route.equals("/fm/roots")) {
            json(out, 200, "{\"roots\":[{\"name\":" + q("内部ストレージ") + ",\"path\":" + q(rootPath)
                    + ",\"total\":" + root.getTotalSpace() + ",\"free\":" + root.getUsableSpace() + "}]}");
        } else if (method.equals("GET") && route.equals("/fm/list")) {
            File d = check(path, true);
            File[] l = d.listFiles();
            if (l == null) throw new Fail(403, "中を見る権限がありません");
            StringBuilder b = new StringBuilder("{\"entries\":[");
            for (int i = 0; i < l.length; i++) {
                File f = l[i];
                boolean dir = f.isDirectory();
                if (i > 0) b.append(',');
                b.append("{\"n\":").append(q(f.getName())).append(",\"d\":").append(dir)
                        .append(",\"s\":").append(dir ? 0 : f.length()).append(",\"m\":").append(f.lastModified()).append('}');
            }
            json(out, 200, b.append("]}").toString());
        } else if (method.equals("GET") && route.equals("/fm/download")) {
            File f = check(path, true);
            if (!f.isFile()) throw new Fail(404, "ファイルではありません");
            long size = f.length();
            long from = 0;
            String range = head.get("range");
            if (range != null && range.matches("bytes=\\d{1,18}-")) {
                from = Long.parseLong(range.substring(6, range.length() - 1));
                if (from >= size) throw new Fail(416, "続きがありません");
            }
            try (RandomAccessFile src = new RandomAccessFile(f, "r")) {
                src.seek(from);
                head(out, from > 0 ? 206 : 200, "application/octet-stream", size - from);
                copy(Channels.newInputStream(src.getChannel()), out, size - from);
            }
        } else if (method.equals("GET") && route.equals("/fm/thumb")) {
            File f = check(path, true);
            byte[] pic = thumbs != null && f.isFile() ? thumbs.make(f) : null;
            if (pic == null) throw new Fail(404, "サムネイルはありません");
            head(out, 200, "image/jpeg", pic.length);
            out.write(pic);
        } else if (method.equals("GET") && route.equals("/fm/part")) {
            File f = check(path, false);
            if (tag.isEmpty()) throw new Fail(400, "リクエストが正しくありません");
            File part = new File(f.getParentFile(), ".fm_" + tag + ".fmpart");
            json(out, 200, "{\"size\":" + part.length() + "}");
        } else if (method.equals("PUT") && route.equals("/fm/upload")) {
            File f = check(path, false);
            if (f.exists()) throw new Fail(409, "同じ名前がすでにあります");
            if (!f.getParentFile().isDirectory()) throw new Fail(404, "置き先のフォルダがありません");
            if (len < 0) throw new Fail(411, "大きさが分かりません");
            if (!tag.isEmpty()) {
                // 切れても残しておき、次は続き（offset）から受け取る
                File part = new File(f.getParentFile(), ".fm_" + tag + ".fmpart");
                if (offset < 0 || (offset > 0 && offset != part.length())) throw new Fail(409, "途中から続けられませんでした。もう一度試してください");
                try (OutputStream w = new FileOutputStream(part, offset > 0)) {
                    copy(in, w, len);
                }
                if (f.exists()) throw new Fail(409, "同じ名前がすでにあります");
                if (!part.renameTo(f)) throw new IOException("保存できません");
            } else {
                File tmp = File.createTempFile(".fm", ".fmpart", f.getParentFile());
                try {
                    try (OutputStream w = new FileOutputStream(tmp)) {
                        copy(in, w, len);
                    }
                    if (!tmp.renameTo(f)) throw new IOException("保存できません");
                } finally {
                    if (tmp.exists()) tmp.delete();
                }
            }
            ok(out);
        } else if (method.equals("POST")) {
            if (len < 0 || len > MAX_BODY) throw new Fail(400, "本文が正しくありません");
            ByteArrayOutputStream body = new ByteArrayOutputStream();
            copy(in, body, len);
            Map<?, ?> j = (Map<?, ?>) new Json(body.toString("UTF-8")).value();
            post(route, j, out);
        } else {
            throw new Fail(404, "ありません");
        }
    }

    private static String str(Map<?, ?> j, String k) {
        Object o = j.get(k);
        return o instanceof String ? (String) o : "";
    }

    private void post(String route, Map<?, ?> j, OutputStream out) throws IOException, Fail {
        switch (route) {
            case "/fm/mkdir": {
                File d = check(str(j, "path"), false);
                if (d.exists()) throw new Fail(409, "同じ名前がすでにあります");
                if (!d.mkdir()) throw new IOException("フォルダを作れません");
                break;
            }
            case "/fm/rename": {
                File f = notRoot(check(str(j, "path"), true));
                String name = str(j, "name");
                if (name.isEmpty() || name.equals(".") || name.equals("..") || name.indexOf('/') >= 0 || name.indexOf('\0') >= 0)
                    throw new Fail(400, "名前が正しくありません");
                File to = check(new File(f.getParentFile(), name).getPath(), false);
                if (to.exists()) throw new Fail(409, "同じ名前がすでにあります");
                if (!f.renameTo(to)) throw new IOException("名前を変えられません");
                json(out, 200, "{\"ok\":true,\"path\":" + q(to.getPath()) + "}");
                return;
            }
            case "/fm/copy":
            case "/fm/move": {
                File src = notRoot(check(str(j, "src"), true));
                File dst = check(str(j, "dst"), false);
                if (dst.exists()) throw new Fail(409, "同じ名前がすでにあります");
                if (!dst.getParentFile().isDirectory()) throw new Fail(404, "置き先のフォルダがありません");
                if ((dst.getCanonicalPath() + "/").startsWith(src.getCanonicalPath() + "/"))
                    throw new Fail(400, "フォルダを自分の中には置けません");
                if (route.equals("/fm/copy")) copyTree(src, dst);
                else if (!src.renameTo(dst)) throw new IOException("移動できません");
                break;
            }
            case "/fm/delete": {
                Object o = j.get("paths");
                if (!(o instanceof List)) throw new Fail(400, "パスがありません");
                List<File> files = new ArrayList<>();
                for (Object p : (List<?>) o) files.add(notRoot(check(String.valueOf(p), true))); // 先に全部検査する
                for (File f : files) deleteTree(f);
                break;
            }
            case "/fm/part_drop": {
                File f = check(str(j, "path"), false);
                String tag = str(j, "tag");
                if (tag.matches("[0-9a-f]{8,40}")) new File(f.getParentFile(), ".fm_" + tag + ".fmpart").delete();
                break;
            }
            default:
                throw new Fail(404, "ありません");
        }
        ok(out);
    }

    /** root の中かを調べる */
    private File check(String path, boolean mustExist) throws IOException, Fail {
        if (path.isEmpty() || !path.startsWith("/") || path.indexOf('\0') >= 0) throw new Fail(400, "パスが正しくありません");
        File f = new File(path);
        String real = f.getCanonicalPath();
        if (!real.equals(rootPath) && !real.startsWith(rootPath + "/")) throw new Fail(403, "この場所は使えません");
        if (mustExist && !f.exists()) throw new Fail(404, "見つかりません");
        return f;
    }

    private File notRoot(File f) throws IOException, Fail {
        if (f.getCanonicalPath().equals(rootPath)) throw new Fail(403, "この場所は変えられません");
        return f;
    }

    private static boolean isLink(File f) throws IOException {
        File parent = f.getAbsoluteFile().getParentFile();
        File g = parent == null ? f : new File(parent.getCanonicalFile(), f.getName());
        return !g.getCanonicalFile().equals(g.getAbsoluteFile());
    }

    private static void deleteTree(File f) throws IOException {
        if (f.isDirectory() && !isLink(f)) {
            File[] l = f.listFiles();
            if (l == null) throw new IOException("中を見られないので消せません: " + f.getName());
            for (File c : l) deleteTree(c);
        }
        if (!f.delete()) throw new IOException("消せません: " + f.getName());
    }

    private static void copyTree(File src, File dst) throws IOException {
        if (isLink(src)) return;
        if (src.isDirectory()) {
            File[] l = src.listFiles();
            if (l == null || !dst.mkdir()) throw new IOException("コピーできません: " + src.getName());
            for (File c : l) copyTree(c, new File(dst, c.getName()));
        } else {
            try (InputStream in = new FileInputStream(src); OutputStream out = new FileOutputStream(dst)) {
                copy(in, out, src.length());
            }
        }
    }

    private static void copy(InputStream in, OutputStream out, long len) throws IOException {
        byte[] buf = new byte[256 * 1024];
        while (len > 0) {
            int n = in.read(buf, 0, (int) Math.min(buf.length, len));
            if (n < 0) throw new IOException("途中で切れました");
            out.write(buf, 0, n);
            len -= n;
        }
    }

    private static void head(OutputStream out, int code, String type, long len) throws IOException {
        out.write(("HTTP/1.1 " + code + " X\r\nContent-Type: " + type + "\r\nContent-Length: " + len
                + "\r\nConnection: close\r\n\r\n").getBytes(StandardCharsets.US_ASCII));
    }

    private static void json(OutputStream out, int code, String body) throws IOException {
        byte[] b = body.getBytes(StandardCharsets.UTF_8);
        head(out, code, "application/json; charset=utf-8", b.length);
        out.write(b);
    }

    private static void ok(OutputStream out) throws IOException {
        json(out, 200, "{\"ok\":true}");
    }

    private static String q(String s) {
        StringBuilder b = new StringBuilder("\"");
        for (int i = 0; i < s.length(); i++) {
            char c = s.charAt(i);
            if (c == '"' || c == '\\') b.append('\\').append(c);
            else if (c < 0x20) b.append(String.format("\\u%04x", (int) c));
            else b.append(c);
        }
        return b.append('"').toString();
    }

    /** アプリが送ってくる程度の JSON（オブジェクト・配列・文字列）を読む */
    private static class Json {
        private final String s;
        private int i = 0;
        private int depth = 0;

        Json(String s) {
            this.s = s;
        }

        private char next() {
            while (Character.isWhitespace(s.charAt(i))) i++;
            return s.charAt(i++);
        }

        Object value() {
            char c = next();
            if (c == '"') return string();
            if (++depth > 5) throw new IllegalArgumentException();
            if (c == '{') {
                Map<String, Object> m = new HashMap<>();
                c = next();
                while (c != '}') {
                    if (c != '"') throw new IllegalArgumentException();
                    String k = string();
                    if (next() != ':') throw new IllegalArgumentException();
                    m.put(k, value());
                    c = next();
                    if (c == ',') c = next();
                    else if (c != '}') throw new IllegalArgumentException();
                }
                depth--;
                return m;
            }
            if (c == '[') {
                List<Object> l = new ArrayList<>();
                c = next();
                while (c != ']') {
                    i--;
                    l.add(value());
                    c = next();
                    if (c == ',') c = next();
                    else if (c != ']') throw new IllegalArgumentException();
                }
                depth--;
                return l;
            }
            throw new IllegalArgumentException();
        }

        private String string() {
            StringBuilder b = new StringBuilder();
            while (true) {
                char c = s.charAt(i++);
                if (c == '"') return b.toString();
                if (c == '\\') {
                    c = s.charAt(i++);
                    if (c == 'n') c = '\n';
                    else if (c == 't') c = '\t';
                    else if (c == 'r') c = '\r';
                    else if (c == 'b') c = '\b';
                    else if (c == 'f') c = '\f';
                    else if (c == 'u') {
                        c = (char) Integer.parseInt(s.substring(i, i + 4), 16);
                        i += 4;
                    }
                }
                b.append(c);
            }
        }
    }
}
