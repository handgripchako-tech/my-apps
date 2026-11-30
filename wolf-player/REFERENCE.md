# 本物（WOLF RPGエディター純正）との比べ方

自作プレーヤーの動きが正しいか確かめるため、サーバー（test-server）で**本物の悠遠物語を Wine で動かしている**。
スマホを使わずに、キー入力とスクショで本物の画面を確認できる。

## 状態（2026-12-01）

- ゲーム: `~/wolf-games/yuuen/悠遠物語/Game.exe`
- Wine（32bit）＋仮想画面 Xvfb `:99`（1280x960）、日本語ロケール
- サウンドは出ない（ALSA エラーは無視してよい）。比べるのは画面と内部状態
- 初回起動時は「初期設定：キーボード／パッド」の選択から始まる

## 使い方

キーを送ってスクショを撮る（サーバー上の `~/wk.sh`）:

```
~/wk.sh z            # 決定
~/wk.sh Down z       # 下を押してから決定
~/wk.sh w3 x         # 3秒待ってからキャンセル
```

- キー名は xdotool の名前: `z` 決定 / `x` キャンセル / `Up` `Down` `Left` `Right` / `Shift_L` / `Return` / `Escape`
- 毎回 `~/wolf-shot.png`（ゲームの窓だけ）に上書きされる
- 1キーごとに 0.12 秒押して 0.5 秒待つ。最後に 1 秒待ってから撮る

スマホで見るとき（Termux側）:

```
ssh srv "~/wk.sh z w2" && scp srv:~/wolf-shot.png ~/storage/downloads/
```

## 起動し直すとき（Termux側）

```
ssh srv "pkill -f -i game.exe; pkill Xvfb; (Xvfb :99 -screen 0 1280x960x24 &>/dev/null &); sleep 2; cd ~/wolf-games/yuuen/悠遠物語 && (DISPLAY=:99 LANG=ja_JP.UTF-8 WINEDEBUG=-all wine Game.exe &>/tmp/wolf.log &); sleep 20; ~/wk.sh"
```

## 内部状態で比べる

本物で同じ場面まで進めてセーブし、`Save/SaveData*.sav` の変数・スイッチ・位置・所持品を
自作プレーヤー側の状態と比べると、見た目では分からないずれ（変数の計算違いなど）が見つかる。
本物側のセーブはゲームフォルダの `Save/` に書かれるので、自作プレーヤーのセーブと混ぜないこと。

## スマホでの確認（参考）

Tyranor（自分用ビルド）→ Winlator-CN（自分用ビルド、`com.winlator.cn`）でも本物を動かせる。
ウディタはキーボード操作なので、Winlator の操作ボタンはキーボード配置のプロファイルを使う（ゲームパッド配置では動かない）。
