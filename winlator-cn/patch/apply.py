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

# ---- 窓の大きさに合わせて表示を拡大する（zoomFit）: X の画面より小さい窓を、スマホの画面いっぱい（比率は保つ）に出す ----
def subj(path, old, new):
    t = open(base + path, encoding="utf-8").read()
    assert old in t, (path, old)
    open(base + path, "w", encoding="utf-8").write(t.replace(old, new, 1))

subj("renderer/ViewTransformation.java", "    public void update(int outerWidth, int outerHeight, int innerWidth, int innerHeight) {\n        aspect = Math.min((float)outerWidth / innerWidth, (float)outerHeight / innerHeight);",
     "    public static volatile boolean focusOn = false;\n    public static volatile int focusX, focusY, focusW, focusH;\n\n"
     "    public void update(int outerWidth, int outerHeight, int innerWidth, int innerHeight) {\n"
     "        if (focusOn && focusW > 0 && focusH > 0) {\n"
     "            aspect = Math.min((float)outerWidth / focusW, (float)outerHeight / focusH);\n"
     "            viewWidth = (int)Math.ceil(innerWidth * aspect);\n"
     "            viewHeight = (int)Math.ceil(innerHeight * aspect);\n"
     "            viewOffsetX = (int)((outerWidth - focusW * aspect) * 0.5f - focusX * aspect);\n"
     "            viewOffsetY = (int)((outerHeight - focusH * aspect) * 0.5f - focusY * aspect);\n"
     "            sceneScaleX = 1.0f; sceneScaleY = 1.0f; sceneOffsetX = 0; sceneOffsetY = 0;\n"
     "            return;\n        }\n"
     "        aspect = Math.min((float)outerWidth / innerWidth, (float)outerHeight / innerHeight);")

subj("renderer/GLRenderer.java", "    private boolean forceWindowsFullscreen;",
     "    private boolean forceWindowsFullscreen;\n    private boolean zoomFit = false;\n    public static volatile Runnable onFocusChanged;\n    private int candX, candY, candW, candH;\n"
     "    public void setZoomFit(boolean v) { zoomFit = v; }\n")
subj("renderer/GLRenderer.java", "            renderableWindows.clear();\n",
     "            renderableWindows.clear();\n            candW = 0; candH = 0;\n")
subj("renderer/GLRenderer.java", "            collectRenderableWindows(xServer.windowManager.rootWindow, xServer.windowManager.rootWindow.getX(), xServer.windowManager.rootWindow.getY());\n",
     "            collectRenderableWindows(xServer.windowManager.rootWindow, xServer.windowManager.rootWindow.getX(), xServer.windowManager.rootWindow.getY());\n            if (zoomFit) updateZoomFocus();\n")
subj("renderer/GLRenderer.java", "    private void collectRenderableWindows(Window window, int x, int y) {",
     "    private void updateZoomFocus() {\n"
     "        boolean on = candW > 0 && candH > 0;\n"
     "        if (on == ViewTransformation.focusOn && (!on || (ViewTransformation.focusX == candX && ViewTransformation.focusY == candY && ViewTransformation.focusW == candW && ViewTransformation.focusH == candH))) return;\n"
     "        ViewTransformation.focusX = candX; ViewTransformation.focusY = candY; ViewTransformation.focusW = candW; ViewTransformation.focusH = candH;\n"
     "        ViewTransformation.focusOn = on;\n"
     "        viewTransformation.update(surfaceWidth, surfaceHeight, xServer.screenInfo.width, xServer.screenInfo.height);\n"
     "        viewportNeedsUpdate = true;\n"
     "        Runnable r = onFocusChanged; if (r != null) r.run();\n"
     "    }\n\n"
     "    private void collectRenderableWindows(Window window, int x, int y) {")
subj("renderer/GLRenderer.java", "                    fullscreenTransformation.update(xServer.screenInfo, window.getWidth(), window.getHeight());\n",
     "                    fullscreenTransformation.update(xServer.screenInfo, window.getWidth(), window.getHeight());\n"
     "                    if ((int)fullscreenTransformation.width * fullscreenTransformation.height > candW * candH) { candX = fullscreenTransformation.x; candY = fullscreenTransformation.y; candW = fullscreenTransformation.width; candH = fullscreenTransformation.height; }\n")
subj("renderer/GLRenderer.java", "            else GLES20.glViewport(viewTransformation.viewOffsetX, viewTransformation.viewOffsetY, viewTransformation.viewWidth, viewTransformation.viewHeight);",
     "            else GLES20.glViewport(viewTransformation.viewOffsetX, ViewTransformation.focusOn ? surfaceHeight - (viewTransformation.viewOffsetY + viewTransformation.viewHeight) : viewTransformation.viewOffsetY, viewTransformation.viewWidth, viewTransformation.viewHeight);")

subj("container/LaunchArgs.java", '        "execArgs", "forceFullscreen", "toggleFullscreen"\n    ));\n\n    private static final',
     '        "execArgs", "forceFullscreen", "toggleFullscreen", "zoomFit"\n    ));\n\n    private static final')
subj("container/LaunchArgs.java", '        "forceFullscreen", "toggleFullscreen"\n    ));', '        "forceFullscreen", "toggleFullscreen", "zoomFit"\n    ));')
subj("container/LaunchArgs.java", '            case "forceFullscreen":\n            case "toggleFullscreen":', '            case "forceFullscreen":\n            case "toggleFullscreen":\n            case "zoomFit":')
subj("XServerDisplayActivity.java", '        final boolean startFullscreen =',
     '        renderer.setZoomFit(launchArgs != null && launchArgs.getExtra("zoomFit", "0").equals("1"));\n'
     '        GLRenderer.onFocusChanged = () -> runOnUiThread(() -> { if (touchpadView != null) touchpadView.toggleFullscreen(); });\n'
     '        final boolean startFullscreen =')

# 拡大の判定をログに出す（診断用）
subj("renderer/GLRenderer.java", "    public void setZoomFit(boolean v) { zoomFit = v; }",
     "    public void setZoomFit(boolean v) { zoomFit = v; com.winlator.xserver.XDebug.log(\"zoomFit=\" + v); }")
subj("renderer/GLRenderer.java", "        boolean on = candW > 0 && candH > 0;\n",
     "        boolean on = candW > 0 && candH > 0;\n        if (on && candW * 9 < candH * 16) { int h16 = candW * 9 / 16; candY += (candH - h16) / 2; candH = h16; }\n        String zs = \"on=\" + on + \" rect=\" + candX + \",\" + candY + \" \" + candW + \"x\" + candH;\n        if (!zs.equals(zoomLast)) { zoomLast = zs; com.winlator.xserver.XDebug.log(\"zoom#\" + String.format(\"%03d\", zoomSeq++) + \" \" + zs); }\n")
subj("renderer/GLRenderer.java", "    private int candX, candY, candW, candH;\n", "    private int candX, candY, candW, candH;\n    private String zoomLast = \"\";\n    private int zoomSeq = 0;\n")
subj("renderer/GLRenderer.java", "            viewportNeedsUpdate = false;\n        }\n\n        GLES20.glClear",
     "            com.winlator.xserver.XDebug.log(\"viewport off=\" + viewTransformation.viewOffsetX + \",\" + viewTransformation.viewOffsetY + \" size=\" + viewTransformation.viewWidth + \"x\" + viewTransformation.viewHeight + \" focusOn=\" + ViewTransformation.focusOn + \" fullscreen=\" + fullscreen);\n            viewportNeedsUpdate = false;\n        }\n\n        GLES20.glClear")

# ---- セーブ倉庫: 起動前に書き戻し、終了・画面を離れた時に控えを作る ----
import shutil
shutil.copy(os.path.join(os.path.dirname(os.path.abspath(__file__)), "VaultSaves.java"), base + "core/")
X = "XServerDisplayActivity.java"
sub2(X, "    private void setupWineSystemFiles() {",
     "    private com.winlator.core.VaultSaves vaultSaves() {\n"
     "        if (container == null || isGenerateWineprefix()) return null;\n"
     "        String path = null;\n"
     "        if (shortcut != null) {\n"
     "            if (!shortcut.isLinkPath() && shortcut.path != null) path = WineUtils.dosToUnixPath(shortcut.path, container);\n"
     "        }\n"
     "        else path = getIntent().getStringExtra(\"exec_path\");\n"
     "        java.io.File game = null;\n"
     "        if (path != null && !path.isEmpty()) {\n"
     "            game = new java.io.File(path);\n"
     "            if (!game.isDirectory()) game = game.getParentFile();\n"
     "        }\n"
     "        return com.winlator.core.VaultSaves.of(getFilesDir(), container.id, container.getUserDir(), game);\n"
     "    }\n\n"
     "    private void setupWineSystemFiles() {")
# 起動前（日本語フォントの確認の前）
sub2(X, "        WineUtils.installJapaneseFonts(this);",
     "        WineUtils.installJapaneseFonts(this);\n        com.winlator.core.VaultSaves vault = vaultSaves();\n        if (vault != null) vault.beforeRun();")
# 終了時（アプリを再起動する前に書き終える）
sub2(X, "    private void exit() {\n        winHandler.stop();\n        if (environment != null) environment.stopEnvironmentComponents();",
     "    private void exit() {\n        winHandler.stop();\n        if (environment != null) environment.stopEnvironmentComponents();\n        com.winlator.core.VaultSaves vault = vaultSaves();\n        if (vault != null) vault.mirror();")
# 画面を離れた時（終了せずにアプリを消された場合に備える）
sub2(X, "        ForegroundService.onPauseSession(this);",
     "        ForegroundService.onPauseSession(this);\n        com.winlator.core.VaultSaves vault = vaultSaves();\n        if (vault != null) new Thread(vault::mirror).start();")
print("vault ok")

# ---- ホームから渡されたコントローラー割り当て（pad_map）を専用の操作プロファイルにする ----
import shutil
shutil.copy(os.path.join(os.path.dirname(os.path.abspath(__file__)), "PadProfile.java"), base + "inputcontrols/PadProfile.java")
E = "ExternalLaunchActivity.java"
sub2(E, "        if (request.save) persistOverrides(container, overrides);\n",
     "        if (request.save) persistOverrides(container, overrides);\n"
     "        // save の後で足す（コンテナの設定には残さない）\n"
     "        String padProfile = com.winlator.inputcontrols.PadProfile.write(this, getIntent().getStringExtra(\"pad_map\"));\n"
     "        if (padProfile != null) {\n"
     "            try { overrides.put(\"controlsProfile\", padProfile); }\n"
     "            catch (JSONException e) {}\n"
     "        }\n")

# ---- スティックと十字に同じキーを割り当てても打ち消し合わないようにする ----
J = "widget/InputControlsView.java"
sub2(J, "        for (byte i = 0; i < axes.length; i++) {\n            boolean beyondDeadZone",
     "        // いまどれかの軸が押している割り当て（別の軸の「離した」で消さないため）\n"
     "        java.util.HashSet<Binding> held = new java.util.HashSet<>();\n"
     "        for (int i = 0; i < axes.length; i++) {\n"
     "            if (Math.abs(values[i]) <= ControlElement.STICK_DEAD_ZONE) continue;\n"
     "            ExternalControllerBinding b = controller.getControllerBinding(ExternalControllerBinding.getKeyCodeForAxis(axes[i], Mathf.sign(values[i])));\n"
     "            if (b != null) held.add(b.getBinding());\n"
     "        }\n\n"
     "        for (byte i = 0; i < axes.length; i++) {\n            boolean beyondDeadZone")
sub2(J, "                byte sign = Mathf.sign(values[i]);\n",
     "                byte sign = Mathf.sign(values[i]);\n"
     "                // 中央を通らずに反対へ倒した時は、反対側を離す\n"
     "                if (axisState[i] == -sign) {\n"
     "                    ExternalControllerBinding opposite = controller.getControllerBinding(ExternalControllerBinding.getKeyCodeForAxis(axes[i], (byte)-sign));\n"
     "                    if (opposite != null && !keptByOtherAxis(held, opposite.getBinding())) handleInputEvent(opposite.getBinding(), false, 0, i);\n"
     "                    axisState[i] = 0;\n"
     "                }\n")
sub2(J, "                if (controllerBinding != null) {\n                    handleInputEvent(controllerBinding.getBinding(), false, values[i], i);\n                    consumed = true;\n                }\n                controllerBinding",
     "                if (controllerBinding != null) {\n                    if (!keptByOtherAxis(held, controllerBinding.getBinding())) handleInputEvent(controllerBinding.getBinding(), false, values[i], i);\n                    consumed = true;\n                }\n                controllerBinding")
sub2(J, "(byte)-1));\n                if (controllerBinding != null) {\n                    handleInputEvent(controllerBinding.getBinding(), false, values[i], i);",
     "(byte)-1));\n                if (controllerBinding != null) {\n                    if (!keptByOtherAxis(held, controllerBinding.getBinding())) handleInputEvent(controllerBinding.getBinding(), false, values[i], i);")
sub2(J, "    @Override\n    public boolean onGenericMotionEvent(MotionEvent event) {",
     "    // 仮想パッドとマウス移動は軸ごとに別々に数えているので、キーとクリックだけが対象\n"
     "    private static boolean keptByOtherAxis(java.util.HashSet<Binding> held, Binding b) {\n"
     "        return held.contains(b) && !b.isGamepad() && !b.name().startsWith(\"MOUSE_MOVE_\");\n"
     "    }\n\n"
     "    @Override\n    public boolean onGenericMotionEvent(MotionEvent event) {")
print("pad axis ok")
