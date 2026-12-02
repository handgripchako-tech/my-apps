import re, sys
root = sys.argv[1] + "/app/src/main/java/com/winlator/xserver/"
def sub(path, old, new):
    s = open(root + path, encoding="utf-8").read()
    assert old in s, (path, old)
    open(root + path, "w", encoding="utf-8").write(s.replace(old, new, 1))

# Drawable.drawImage: 深さと描画した/しなかったを記録
sub("Drawable.java",
    "        if (this.data == null) return;\n\n        if (depth == 1) {",
    "        XDebug.log(\"drawImage drawable=\" + id + \" \" + this.width + \"x\" + this.height + \" put=\" + width + \"x\" + height + \" depth=\" + depth + \" visDepth=\" + (visual == null ? -1 : visual.depth) + (this.data == null ? \" DATA_NULL\" : \"\") + ((depth == 1 || depth == 24 || depth == 32) ? \"\" : \" SKIPPED\"));\n        if (this.data == null) {\n            // DirectDraw のムービー後、CopyArea で窓の描画データが外されたまま戻らず、GDI の描画が全部捨てられる不具合の対策：窓用のデータと絵を作り直す\n            if (visual == null || !copyDetached) return;\n            synchronized (renderLock) {\n                if (this.data == null) {\n                    this.texture = new Texture(this);\n                    this.data = ByteBuffer.allocateDirect(this.width * this.height * 4).order(ByteOrder.LITTLE_ENDIAN);\n                    copyDetached = false;\n                    XDebug.log(\"RESTORED drawable=\" + id);\n                }\n            }\n        }\n\n        if (depth == 1) {")
# CopyArea で窓の描画データを外した印をつける（その窓にだけ作り直しを許す）
sub("Drawable.java", "    private boolean useSharedData;", "    private boolean useSharedData;\n    public volatile boolean copyDetached = false;")
sub("requests/DrawRequests.java", "            dstDrawable.setData(null);\n            dstDrawable.setTexture(srcDrawable.getTexture());", "            dstDrawable.setData(null);\n            dstDrawable.copyDetached = true;\n            dstDrawable.setTexture(srcDrawable.getTexture());")
# 共有メモリ経由で描画先を差し替える経路
sub("extensions/MITSHMExtension.java",
    "        if (drawable.isUseSharedData()) {",
    "        XDebug.log(\"shmPutImage drawable=\" + drawableId + \" \" + drawable.width + \"x\" + drawable.height + \" total=\" + totalWidth + \"x\" + totalHeight + \" put=\" + srcWidth + \"x\" + srcHeight + \" depth=\" + depth + \" shared=\" + drawable.isUseSharedData());\n        if (drawable.isUseSharedData()) {")
# サポート外の命令で落ちる箇所
sub("requests/DrawRequests.java",
    "        switch (format) {\n            case BITMAP:",
    "        XDebug.log(\"putImage drawable=\" + drawableId + \" format=\" + format + \" depth=\" + depth + \" \" + width + \"x\" + height);\n        switch (format) {\n            case BITMAP:")
for f in ("extensions/MITSHMExtension.java", "requests/DrawRequests.java"):
    sub(f, "\nimport ", "\nimport com.winlator.xserver.XDebug;\nimport ")

# ---- 日本語フォント（IPAex ゴシック／明朝）を起動のたびに確認して入れる ----
import os
base = sys.argv[1] + "/app/src/main/java/com/winlator/"
def sub2(path, old, new):
    t = open(base + path, encoding="utf-8").read()
    assert old in t, (path, old)
    open(base + path, "w", encoding="utf-8").write(t.replace(old, new, 1))

snippet = open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "jpfonts.java.txt"), encoding="utf-8").read()
sub2("core/WineUtils.java", "    private static void setupSystemFonts(WineRegistryEditor registryEditor) {",
     snippet + "    private static void setupSystemFonts(WineRegistryEditor registryEditor) {")
sub2("XServerDisplayActivity.java", "    private void setupWineSystemFiles() {",
     "    private void setupWineSystemFiles() {\n        WineUtils.installJapaneseFonts(this);")

# 窓が画面より大きいときも、比率を保って画面に収める（forceFullscreen の対象に含める）
sub2("renderer/GLRenderer.java",
     " && width < xServer.screenInfo.width && height < xServer.screenInfo.height;",
     ";")
print("ok")
