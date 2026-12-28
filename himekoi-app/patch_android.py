#!/usr/bin/env python3
"""flutter create で作った android/ に、姫恋用 WebView の MainActivity・権限・アイコンを入れる。"""
import re
from pathlib import Path

root = Path(__file__).resolve().parent
main = root / "android" / "app" / "src" / "main"

# 1) 既存の MainActivity（FlutterActivity 版）を消して差し替え
for p in list(main.rglob("MainActivity.*")):
    p.unlink()
kt = main / "kotlin" / "com" / "chako" / "himekoi_app" / "MainActivity.kt"
kt.parent.mkdir(parents=True, exist_ok=True)
kt.write_text((root / "MainActivity.kt").read_text(encoding="utf-8"), encoding="utf-8")

# 2) マニフェスト: 名前・横向き・ファイル読み取り権限
mf = main / "AndroidManifest.xml"
s = mf.read_text(encoding="utf-8")
s = re.sub(r'android:label="[^"]*"', 'android:label="姫恋"', s, count=1)
if "screenOrientation" not in s:
    s = s.replace("<activity", '<activity android:screenOrientation="sensorLandscape"', 1)
perms = (
    '    <uses-permission android:name="android.permission.READ_EXTERNAL_STORAGE" android:maxSdkVersion="32"/>\n'
    '    <uses-permission android:name="android.permission.MANAGE_EXTERNAL_STORAGE"/>\n'
)
if "MANAGE_EXTERNAL_STORAGE" not in s:
    s = s.replace("<application", perms + "    <application", 1)
mf.write_text(s, encoding="utf-8")

print("patched:", kt)
