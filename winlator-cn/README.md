# Winlator-CN（Tyranor の外置起動用 Winlator）

Tyranor-Next が PC / YU-RIS / CatSystem2 のゲームを外部起動するときに使う Winlator の改造版
[winlator-cn](https://github.com/Weiss-UltimateSavior/winlator-cn)（MIT）を、自分用にソースからビルドするための設定だけを置く。

- 作者配布の完成品APK（RinneMobile の Releases）は使わず、C/C++ 部分も含めて自前でビルドする
- ビルドする版（コミット）: `UPSTREAM_COMMIT`
- パッケージ名は `com.winlator.cn` に変更（本家 Winlator と並べて入れるため）。自分用 Tyranor もこの名前を呼ぶようにしてある
- 注意: assets 内の rootfs などの大きな部品、jniLibs の一部 .so は元リポジトリ同梱の完成品をそのまま使う
- ワークフロー: `.github/workflows/build-winlator-cn.yml`
