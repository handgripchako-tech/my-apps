# tools/screenshot.sh から読み込む。浮きボタンを出して、開いた窓を撮る
adb shell appops set "$pkg" SYSTEM_ALERT_WINDOW allow
if tap "ボタンを出す"; then
  shot 02-bubble
  # 浮きボタンの初期位置（左端、上から 200dp）
  adb shell input tap 68 700
  shot 03-panel
fi
