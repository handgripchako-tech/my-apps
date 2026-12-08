import 'dart:io';

import 'fs.dart';

const int kMaxFound = 500;

/// メインストレージの下を、名前の一部で探す（大文字小文字は区別しない）。
/// 読めないフォルダは飛ばし、$kMaxFound件で打ち切る
Future<List<FEntry>> findByName(String query) async {
  final q = query.toLowerCase();
  final out = <FEntry>[];
  final queue = <String>[Cfg.root];
  for (var i = 0; i < queue.length && out.length < kMaxFound; i++) {
    try {
      await for (final e in Directory(queue[i]).list(followLinks: false)) {
        final name = e.path.substring(e.path.lastIndexOf('/') + 1);
        if (!Cfg.showHidden && name.startsWith('.')) continue;
        final isDir = e is Directory;
        if (isDir) queue.add(e.path);
        if (!name.toLowerCase().contains(q)) continue;
        try {
          final s = await e.stat();
          out.add(FEntry(name, e.path, isDir, isDir ? 0 : s.size, s.modified.millisecondsSinceEpoch));
        } catch (_) {}
        if (out.length >= kMaxFound) break;
      }
    } catch (_) {}
  }
  return out;
}
