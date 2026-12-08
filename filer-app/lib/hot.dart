import 'package:flutter/material.dart';

import 'ui.dart';

/// サーバーのホットフォルダ（入れると自動で処理される場所）。
/// 説明はサーバー側 line_bot.py / music.py の動きに合わせる。
class HotDir {
  const HotDir(this.name, this.dir, this.icon, this.use, this.note);
  final String name;
  final String dir;
  final String icon;
  final String use;
  final String note;
  String get path => '/home/chako/nas_storage/$dir';
}

const _imgUse = '画像・圧縮ファイル・フォルダを入れると、大きい画像だけ縮小（短い辺1440px）。圧縮ファイルは zip になる。';

const kHotDirs = <HotDir>[
  HotDir('動画', 'hot_movie', 'movie', 'mkv・avi・wmv・mov などを MP4 に変換。mp4 はそのまま残る（処理しない）。', '出力先: mov'),
  HotDir('画像1', 'hot_image', 'image', _imgUse, '出力先: 新しいフォルダ'),
  HotDir('画像2', 'hot_image2', 'image', _imgUse, '出力先: yr'),
  HotDir('画像3（コミック）', 'hot_image3', 'image', _imgUse, '出力先: comic'),
  HotDir('音楽', 'hot_music', 'music_note', 'FLAC・WAV・MIDI などを AAC に変換（mp3・m4a はそのまま）。音楽アプリの「ストックから追加」で取り込む。',
      '出力先: music_stock ／ 失敗は _failed へ'),
];

/// 一覧。選んだフォルダを返して閉じる
class HotPage extends StatelessWidget {
  const HotPage({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: kBg,
      body: SafeArea(
        child: Column(
          children: [
            PcBar(
              leading: BarIcon('arrow_back', onTap: () => Navigator.pop(context)),
              title: const Text('ホットフォルダ'),
            ),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.all(8),
                children: [
                  Container(
                    margin: const EdgeInsets.only(bottom: 8),
                    padding: const EdgeInsets.all(8),
                    color: kYellow,
                    child: const Text('処理できた元ファイルは消えます。残したいものは「移動」ではなく「コピー」で入れてください。',
                        style: TextStyle(color: Colors.black, fontSize: 14, fontWeight: FontWeight.bold)),
                  ),
                  for (final h in kHotDirs)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: InkWell(
                        onTap: () => Navigator.pop(context, h),
                        child: Frame98(
                          padding: const EdgeInsets.all(8),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Px(h.icon, color: kCyan, size: 32),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(h.name, style: const TextStyle(color: kTxt, fontSize: 16, fontWeight: FontWeight.bold)),
                                    Text(h.use, style: const TextStyle(color: kTxt, fontSize: 13)),
                                    Text(h.note, style: const TextStyle(color: kCyan, fontSize: 12)),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
