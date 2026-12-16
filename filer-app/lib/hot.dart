import 'package:flutter/material.dart';

import 'fs.dart';
import 'ui.dart';

/// Claude が解析するホットフォルダの入口（指示は「ファイル名.memo」で渡す）
const kHotAiIn = '/home/hot/hotfolder/in';

/// 解析の指示を選ぶ。やめたら null
Future<String?> pickHotMemo(BuildContext context, List<FEntry> items) async {
  final nes = items.every((e) => !e.isDir && e.name.toLowerCase().endsWith('.nes'));
  final r = await pcPick<String>(context, '解析の指示', [
    const MapEntry('おまかせ（音楽と画像）', '音楽と画像を取り出してください。'),
    const MapEntry('音楽だけ', '音楽（BGM・効果音）だけ取り出してください。画像は不要です。'),
    const MapEntry('画像だけ', '画像だけ取り出してください。音楽は不要です。'),
    if (nes) const MapEntry('曲を .nsf にする', '音楽プレーヤーでそのまま鳴らせる .nsf を作ってください。画像は不要です。'),
    const MapEntry('自由入力', ''),
  ]);
  if (r == null || r.isNotEmpty || !context.mounted) return r;
  final t = (await pcPrompt(context, '解析の指示', hint: '例: ボス戦の曲だけ', ok: '決定'))?.trim();
  return t == null || t.isEmpty ? null : t;
}

/// name の指示を書く。書き直すと、サーバーはもう一度解析する
Future<void> writeHotMemo(ServerFs fs, String name, String text) async {
  if (name.endsWith('.memo')) return;
  final path = fs.join(kHotAiIn, '$name.memo');
  if ((await fs.list(kHotAiIn)).any((e) => e.path == path)) await fs.delete([path]);
  await fs.writeText(path, '$text\n');
}

/// サーバーのホットフォルダ（入れると自動で処理される場所）。
/// 説明はサーバー側 line_bot.py / music.py の動きに合わせる。
class HotDir {
  const HotDir(this.name, this.dir, this.icon, this.use, this.note);
  final String name;
  final String dir;
  final String icon;
  final String use;
  final String note;
  String get path => dir.startsWith('/') ? dir : '/home/chako/nas_storage/$dir';
}

const _imgUse = '画像・圧縮ファイル・フォルダを入れると、大きい画像だけ縮小（短い辺1440px）。圧縮ファイルは zip になる。';

const kHotDirs = <HotDir>[
  HotDir('ゲーム解析（Claude）', kHotAiIn, 'folder', 'ゲームのファイルを入れると、音楽や画像を取り出す。入れるときに指示を選べる。',
      '出力先: 一つ上の out ／ 元ファイルは残る'),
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
