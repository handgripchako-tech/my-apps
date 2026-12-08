import 'dart:io';
import 'package:flutter/foundation.dart';

import 'fs.dart';

/// コピー・移動の進み具合（ダイアログが見る）
class Progress {
  String text = '';
  int done = 0;
  int total = 0;
  bool cancel = false;
  final ValueNotifier<int> tick = ValueNotifier<int>(0);
  void update() => tick.value++;
}

/// コピー貼り付けの共有メモ（画面・タブをまたいで残る。変わったら tick が動く）
class Clip {
  static Fs? fs;
  static List<FEntry> items = <FEntry>[];
  static bool cut = false;
  static final ValueNotifier<int> tick = ValueNotifier<int>(0);
  static bool get has => fs != null && items.isNotEmpty;
  static void set(Fs f, List<FEntry> i, bool c) {
    fs = f;
    items = i;
    cut = c;
    tick.value++;
  }

  static void clear() {
    fs = null;
    items = <FEntry>[];
    cut = false;
    tick.value++;
  }
}

/// ファイルを変えたことを他のタブへ知らせる（他のタブは一覧を読み直す）
class Changes {
  static bool dirty = false; // ホームに戻ったとき集計し直す目印
  static Object? source;
  static final ValueNotifier<int> tick = ValueNotifier<int>(0);
  static void bump(Object src) {
    dirty = true;
    source = src;
    tick.value++;
  }
}

String _unique(String name, Set<String> exist, bool isDir) {
  if (!exist.contains(name)) return name;
  var base = name;
  var ext = '';
  final i = name.lastIndexOf('.');
  if (!isDir && i > 0) {
    base = name.substring(0, i);
    ext = name.substring(i);
  }
  for (var n = 1; n < 10000; n++) {
    final c = '$base ($n)$ext';
    if (!exist.contains(c)) return c;
  }
  return name;
}

/// src の items を dst の destDir へ。move なら元を消す
Future<void> transfer(Fs src, Fs dst, List<FEntry> items, String destDir, bool move, Progress p) async {
  final exist = <String>{};
  for (final e in await dst.list(destDir)) {
    exist.add(e.name);
  }
  final sameKind = identical(src, dst);
  p.total = items.length;
  p.update();
  for (final it in items) {
    if (p.cancel) break;
    p.text = it.name;
    p.update();
    if (sameKind) {
      if (it.isDir && (destDir == it.path || destDir.startsWith('${it.path}/'))) {
        throw FsError('フォルダを自分の中には置けません');
      }
      if (move && src.parent(it.path) == destDir) {
        p.done++;
        continue; // 同じ場所への移動は何もしない
      }
    }
    final name = _unique(it.name, exist, it.isDir);
    exist.add(name);
    final to = dst.join(destDir, name);
    if (sameKind) {
      if (move) {
        await dst.moveOne(it.path, to);
      } else {
        await dst.copyOne(it.path, to);
      }
    } else {
      await _across(src, dst, it, to, p);
      if (move && !p.cancel) await src.delete([it.path]);
    }
    p.done++;
    p.update();
  }
}

Future<void> _across(Fs src, Fs dst, FEntry e, String to, Progress p) async {
  if (p.cancel) return;
  p.text = e.name;
  p.update();
  if (e.isDir) {
    await dst.mkdir(to);
    for (final k in await src.list(e.path)) {
      await _across(src, dst, k, dst.join(to, k.name), p);
    }
    return;
  }
  if (!src.isServer && dst is ServerFs) {
    await dst.upload(e.path, to);
  } else if (src is ServerFs && !dst.isServer) {
    await src.download(e.path, to);
  } else if (src is ServerFs && dst is ServerFs) {
    // サーバーとサブ機の間は、いったんこの端末を通す
    final dir = Directory.systemTemp.createTempSync('fm_relay');
    try {
      final tmp = '${dir.path}/relay';
      await src.download(e.path, tmp);
      await dst.upload(tmp, to);
    } finally {
      dir.deleteSync(recursive: true);
    }
  } else {
    throw FsError('この組み合わせはまだ対応していません');
  }
}
