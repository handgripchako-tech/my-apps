# mkxp-z（RetroArch用部品）

ツクール XP / VX / VX Ace をスマホで動かすための、オープンソースの再現エンジン mkxp-z（GPLv2）の RetroArch 用部品（libretro コア）を、
Android（arm64）向けに自分でビルドする設定だけを置く。ソースはここに置かず、ビルド時に下の版を取ってくる。

- 元のリポジトリ: https://github.com/white-axe/mkxp-z （`libretro` ブランチ）
- ビルドする版: `UPSTREAM_COMMIT`
- 出来上がるもの: `mkxp-z_libretro_android.so`（RetroArch の「コアをインストール」で入れる）
- ワークフロー: `.github/workflows/build-mkxpz-core.yml`
