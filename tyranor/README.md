# Tyranor-Next（ノベル総合プレーヤー）

オープンソースのノベルゲーム用ランチャー [Tyranor-Next](https://github.com/Weiss-UltimateSavior/Tyranor-Next)（GPL-2.0）を、
自分用にビルドするための設定だけを置く。ソースはここに置かず、ビルド時に下の版を取ってくる。

- 元のリポジトリ: https://github.com/Weiss-UltimateSavior/Tyranor-Next
- ビルドする版（コミット）: `UPSTREAM_COMMIT` ファイル。版を上げるときはここを書き換えて push する
- 対応エンジン（元の説明より）: アルテミス、吉里吉里（Kirikiroid2）、ONScripter、ティラノ、RPGツクールMV/MZ など
- ワークフロー: `.github/workflows/build-tyranor.yml`（Debug ビルドを自分の鍵で署名し直して配る）
