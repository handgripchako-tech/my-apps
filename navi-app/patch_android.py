#!/usr/bin/env python3
"""flutter create で作った android/ に、ナビに必要な設定を足す。
(GitHub Actions から shop-map-app/ で実行する)
 - 通信(INTERNET)と位置情報の許可
 - http のサーバー（Tailscale の IP）に繋ぐための cleartext 許可
 - アプリ名を「ナビ」に
"""
import os
import re
import sys

MANIFEST = "android/app/src/main/AndroidManifest.xml"
PERMS = [
    "android.permission.INTERNET",
    "android.permission.ACCESS_FINE_LOCATION",
    "android.permission.ACCESS_COARSE_LOCATION",
]


def patch_manifest():
    s = open(MANIFEST, encoding="utf-8").read()
    if s.count("<application") != 1:
        sys.exit("manifest: <application> の位置が想定と違います")
    if "usesCleartextTraffic" not in s:
        perms = "\n    ".join(
            '<uses-permission android:name="%s"/>' % p for p in PERMS if p not in s
        )
        s = s.replace(
            "<application",
            perms + '\n    <application android:usesCleartextTraffic="true"',
            1,
        )
    s = re.sub(r'android:label="[^"]*"', 'android:label="ナビ"', s, count=1)
    # 他アプリから navi://go?lat=..&lng=..&name=.. で開けるようにする
    if 'android:scheme="navi"' not in s:
        s = s.replace(
            "</activity>",
            '    <intent-filter>\n'
            '        <action android:name="android.intent.action.VIEW"/>\n'
            '        <category android:name="android.intent.category.DEFAULT"/>\n'
            '        <category android:name="android.intent.category.BROWSABLE"/>\n'
            '        <data android:scheme="navi" android:host="go"/>\n'
            '    </intent-filter>\n'
            '    <meta-data android:name="flutter_deeplinking_enabled" android:value="false"/>\n'
            '</activity>',
            1,
        )
    open(MANIFEST, "w", encoding="utf-8").write(s)
    print("manifest: 設定を追加しました")


INIT = """allprojects {
    afterEvaluate { p ->
        if (p.hasProperty('android')) {
            try {
                p.android { compileSdkVersion 36 }
            } catch (Throwable t) {
                println("compileSdk 変更を skip: " + p.name)
            }
        }
    }
}
"""


def patch_gradle_init():
    d = os.path.expanduser("~/.gradle/init.d")
    os.makedirs(d, exist_ok=True)
    with open(os.path.join(d, "compilesdk.gradle"), "w", encoding="utf-8") as f:
        f.write(INIT)
    print("gradle init: compileSdk を揃える設定を作成しました")


patch_manifest()
patch_gradle_init()
