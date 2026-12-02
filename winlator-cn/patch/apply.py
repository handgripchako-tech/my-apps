import re, sys
root = sys.argv[1] + "/app/src/main/java/com/winlator/xserver/"
def sub(path, old, new):
    s = open(root + path, encoding="utf-8").read()
    assert old in s, (path, old)
    open(root + path, "w", encoding="utf-8").write(s.replace(old, new, 1))

# Drawable.drawImage: 深さと描画した/しなかったを記録
sub("Drawable.java",
    "        if (this.data == null) return;\n\n        if (depth == 1) {",
    "        XDebug.log(\"drawImage drawable=\" + id + \" \" + this.width + \"x\" + this.height + \" put=\" + width + \"x\" + height + \" depth=\" + depth + \" visDepth=\" + (visual == null ? -1 : visual.depth) + (this.data == null ? \" DATA_NULL\" : \"\") + ((depth == 1 || depth == 24 || depth == 32) ? \"\" : \" SKIPPED\"));\n        if (this.data == null) return;\n\n        if (depth == 1) {")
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
print("ok")
