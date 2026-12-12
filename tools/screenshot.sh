#!/usr/bin/env bash
# 仮想端末に APK を入れて画面を撮る。使い方: screenshot.sh APK パッケージ名 出力先 [アプリごとの手順]
set -u
apk=$1 pkg=$2 out=$3 steps=${4:-}
mkdir -p "$out"

shot() { sleep 3; adb exec-out screencap -p > "$out/$1.png"; }

# 画面の文字を探して押す。見つからなければ下へ送って探し直す
tap() {
  for _ in 1 2 3 4 5 6; do
    adb shell uiautomator dump /sdcard/ui.xml >/dev/null 2>&1
    at=$(adb shell cat /sdcard/ui.xml | python3 -c '
import re, sys
for node in re.findall(r"<node [^>]*>", sys.stdin.read()):
    if "text=\"%s\"" % sys.argv[1] in node:
        a, b, c, d = map(int, re.search(r"bounds=\"\[(\d+),(\d+)\]\[(\d+),(\d+)\]", node).groups())
        print((a + c) // 2, (b + d) // 2)
        break
' "$1")
    if [ -n "$at" ]; then adb shell input tap $at; return 0; fi
    adb shell input swipe 500 1600 500 800 300
    sleep 1
  done
  echo "見つからない: $1" | tee -a "$out/notes.txt"
  return 1
}

adb install -g "$apk" || exit 1
adb logcat -c
adb shell am start -W -n "$pkg/.MainActivity"
shot 01-main
[ -n "$steps" ] && . "$steps"
adb logcat -d -b crash | tail -n 40 > "$out/crash.txt"
exit 0
