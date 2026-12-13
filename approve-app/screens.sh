# tools/screenshot.sh から読み込む。浮きボタンを出して、開いた窓を撮る
adb shell appops set "$pkg" SYSTEM_ALERT_WINDOW allow
if tap "ボタンを出す"; then
  shot 02-bubble
  # コピーすると浮きボタンが 📋 になるか
  if tap "①設定コマンドをコピー"; then
    sleep 3
    shot 02b-copied
  fi
  # 浮きボタンの初期位置（左端、上から 200dp）
  adb shell input tap 68 700
  shot 03-panel
fi

# 「撮る」タイル: ユーザー補助をオンにして実際に押し、コピーできたかを記録する
adb shell input keyevent BACK
adb shell settings put secure enabled_accessibility_services "$pkg/$pkg.PasteService"
adb shell cmd statusbar add-tile "$pkg/$pkg.ShotTile"
sleep 3
adb shell cmd statusbar expand-settings
shot 04-tiles
adb shell cmd statusbar click-tile "$pkg/$pkg.ShotTile"
shot 05-after-shot
adb logcat -d -s Shot:I | tail -n 5 >> "$out/notes.txt"

# Claude 以外（ホーム画面）ではカメラになり、押すと撮れるか
adb shell cmd statusbar collapse
adb shell appops set "$pkg" GET_USAGE_STATS allow
adb shell input keyevent HOME
shot 06-camera
adb logcat -c
adb shell input tap 68 700
shot 07-after-camera
adb logcat -d -s Shot:I | tail -n 5 >> "$out/notes.txt"
