import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';

import 'fs.dart';
import 'pc98/diskfs.dart';

/// コピー・移動の進み具合（ダイアログが見る）
class Progress {
  String text = '';
  int done = 0;
  int total = 0;
  double part = 0; // いまの1件がどこまで進んだか（0〜1）
  String top = ''; // いまの1件の元の場所
  bool cancel = false;
  String info = ''; // 入っていれば「件数」の代わりに出す
  int skipped = 0;
  final List<String> placed = <String>[]; // 置き終わったものの名前
  // やり直し用。元の場所 → 置き先で使った名前 / 置き終わった元の場所
  final Map<String, String> chosen = <String, String>{};
  final Set<String> finished = <String>{};
  /// もう一度やる前に、数え直す（どこまで済んだかは残す）
  void reset() {
    done = 0;
    part = 0;
    skipped = 0;
    cancel = false;
    info = '';
    text = '';
    placed.clear();
  }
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

/// 同じ名前があったときの選び方
enum Clash { both, overwrite, skip, stop }

class ClashAnswer {
  final Clash how;
  final bool all; // 残りも同じにする
  const ClashAnswer(this.how, [this.all = false]);
}

/// 画面で聞く。canOverwrite はファイル同士のときだけ true
typedef AskClash = Future<ClashAnswer> Function(String name, bool canOverwrite);

// スマホ本体やUSBは大文字・小文字を区別しないので、小文字にそろえて比べる
String _key(String name) => name.toLowerCase();

String _unique(String name, Set<String> used, bool isDir) {
  if (!used.contains(_key(name))) return name;
  var base = name;
  var ext = '';
  final i = name.lastIndexOf('.');
  if (!isDir && i > 0) {
    base = name.substring(0, i);
    ext = name.substring(i);
  }
  for (var n = 1; n < 10000; n++) {
    final c = '$base ($n)$ext';
    if (!used.contains(_key(c))) return c;
  }
  throw FsError('同じ名前が多すぎます: $name');
}

/// src の items を dst の destDir へ。move なら元を消す。
/// 同じ名前があるときは ask で聞く（ask がなければ両方残す）
Future<void> transfer(Fs src, Fs dst, List<FEntry> items, String destDir, bool move, Progress p,
    {AskClash? ask, Future<void> Function(String name)? before}) async {
  final found = <String, FEntry>{}; // もとから置き先にあるもの
  final used = <String>{};
  for (final e in await dst.list(destDir)) {
    found[_key(e.name)] = e;
    used.add(_key(e.name));
  }
  final sameKind = identical(src, dst);
  ClashAnswer? forAll;
  p.total = items.length;
  p.update();
  for (final it in items) {
    if (p.cancel) break;
    p.text = it.name;
    p.top = it.path;
    p.part = 0;
    p.update();
    if (p.finished.contains(it.path)) {
      p.done++;
      p.placed.add(p.chosen[it.path] ?? it.name);
      continue;
    }
    if (sameKind) {
      if (it.isDir && (destDir == it.path || destDir.startsWith('${it.path}/'))) {
        throw FsError('フォルダを自分の中には置けません');
      }
      if (move && src.parent(it.path) == destDir) {
        p.done++;
        continue; // 同じ場所への移動は何もしない
      }
    }
    var name = it.name;
    FEntry? old;
    // 前の回に自分で作りかけたものは、聞かずに続きから
    final again = !sameKind ? p.chosen[it.path] : null;
    final resume = again != null;
    if (again != null) {
      name = again;
    } else if (used.contains(_key(name))) {
      final hit = found[_key(name)];
      // 自分自身や、今回入れたばかりのものは上書きの相手にしない
      final self = hit != null && sameKind && _key(hit.path) == _key(it.path);
      var how = Clash.both;
      if (hit != null && !self && ask != null) {
        final can = !it.isDir && !hit.isDir;
        var a = forAll;
        if (a == null || (a.how == Clash.overwrite && !can)) {
          a = await ask(hit.name, can);
          if (a.all) forAll = a;
        }
        how = a.how;
      }
      if (how == Clash.stop) {
        p.cancel = true;
        break;
      }
      if (how == Clash.skip) {
        p.skipped++;
        p.done++;
        p.update();
        continue;
      }
      if (how == Clash.overwrite) {
        old = hit;
        found.remove(_key(name));
      } else {
        name = _unique(name, used, it.isDir);
      }
    }
    used.add(_key(name));
    // 置く直前の下準備（ホットフォルダの指示など）。上書きのときは元の名前
    await before?.call(old != null ? it.name : name);
    if (old != null && dst is DiskFs) {
      // ディスクの中は名前が 8.3 形式に限られるので、仮の名前は使わず、消してから置く
      await dst.delete([old.path]);
      old = null;
    }
    if (old != null) {
      await _replace(src, dst, it, destDir, old, move, p);
    } else {
      final to = dst.join(destDir, name);
      if (sameKind) {
        if (move) {
          await dst.moveOne(it.path, to);
        } else {
          await dst.copyOne(it.path, to);
        }
      } else {
        p.chosen[it.path] = name;
        await _across(src, dst, it, to, p, resume);
        if (move && !p.cancel) await src.delete([it.path]);
      }
    }
    if (!p.cancel) {
      p.placed.add(old != null ? it.name : name);
      p.chosen[it.path] = old != null ? it.name : name;
      p.finished.add(it.path);
    }
    p.part = 0;
    p.done++;
    p.update();
  }
}

/// 上書き。先に仮の名前で書き終えてから古いほうを消すので、途中で失敗しても古いほうは残る
Future<void> _replace(Fs src, Fs dst, FEntry it, String destDir, FEntry old, bool move, Progress p) async {
  final sameKind = identical(src, dst);
  final tmp = dst.join(destDir, '.fmtmp${DateTime.now().microsecondsSinceEpoch}');
  var removed = false;
  if (p.cancel) return;
  try {
    if (!sameKind) {
      await _across(src, dst, it, tmp, p);
    } else if (move) {
      await dst.moveOne(it.path, tmp);
    } else {
      await dst.copyOne(it.path, tmp);
    }
    // 新しいほうが書けたのを確かめてから、古いほうを消す
    final made = await dst.list(destDir);
    if (!made.any((e) => e.name == dst.basename(tmp))) {
      if (p.cancel) return; // 中止した。古いほうはそのまま
      throw FsError('書き込めませんでした');
    }
    await dst.delete([old.path]);
    removed = true;
    await dst.rename(tmp, it.name);
  } catch (e) {
    if (removed) {
      throw FsError('名前を戻せませんでした。中身は「${dst.basename(tmp)}」（隠しファイル）に残っています\n$e');
    }
    try {
      if (sameKind && move) {
        await dst.moveOne(tmp, it.path); // 元の場所へ戻す
      } else {
        await dst.delete([tmp]); // 書きかけを片づける
      }
    } catch (_) {}
    rethrow;
  }
  if (!sameKind && move) await src.delete([it.path]);
}

/// 続きから送るための目印（元のファイルが変われば別の目印になる）
String _tag(Fs src, FEntry e) =>
    sha1.convert(utf8.encode('${src.id}|${e.path}|${e.size}|${e.mtime}')).toString().substring(0, 16);

/// resume は「前の回の続き」。置き先に同じ名前・同じ大きさがあれば送り直さない
Future<void> _across(Fs src, Fs dst, FEntry e, String to, Progress p, [bool resume = false]) async {
  if (p.cancel) return;
  p.text = e.name;
  p.update();
  if (e.isDir) {
    final have = <String, FEntry>{};
    var made = false;
    if (resume) {
      try {
        for (final x in await dst.list(to)) {
          have[x.name] = x;
        }
        made = true;
      } catch (_) {} // まだ無い
    }
    if (!made) await dst.mkdir(to);
    final used = <String>{};
    final kids = await src.list(e.path)
      ..sort((a, b) => a.name.compareTo(b.name)); // やり直しでも同じ名前になるように
    for (final k in kids) {
      // 大文字・小文字だけ違う名前が並んでいても、上書きし合わないように
      final n = _unique(k.name, used, k.isDir);
      used.add(_key(n));
      final old = have[n];
      if (old != null && !k.isDir && !old.isDir && old.size == k.size) continue;
      await _across(src, dst, k, dst.join(to, n), p, resume);
    }
    return;
  }
  if (resume) {
    // 送り終わった直後に切れた場合
    try {
      final name = dst.basename(to);
      final dir = to.substring(0, to.length - name.length - 1);
      if ((await dst.list(dir)).any((x) => x.name == name && !x.isDir && x.size == e.size)) return;
    } catch (_) {}
  }
  // 通信が切れたら、少し待って続きから（4回まで）
  const waits = [3, 10, 30];
  for (var n = 0;; n++) {
    try {
      await _send(src, dst, e, to, p);
      return;
    } on FsError catch (err) {
      if (!err.net || p.cancel || n >= waits.length) rethrow;
      for (var s = waits[n]; s > 0 && !p.cancel; s--) {
        p.text = '${e.name}\n通信が切れました。$s秒後に続きから（${n + 1}/${waits.length}）';
        p.update();
        await Future<void>.delayed(const Duration(seconds: 1));
      }
      if (p.cancel) return;
    }
  }
}

/// ディスクイメージ（PC-98）の中身が出入りするときは、いったん全部読んで、置き先へ書く
Future<void> _sendDisk(Fs src, Fs dst, FEntry e, String to, Progress p) async {
  final Uint8List data;
  if (src is DiskFs) {
    data = src.readFile(e.path);
  } else if (src is ServerFs) {
    final tmp = File('${Directory.systemTemp.path}/fm_open_in_${DateTime.now().microsecondsSinceEpoch}');
    try {
      await src.download(e.path, tmp.path,
          cancelled: () => p.cancel, onBytes: (got, want) => _bytes(p, e, '取得中', got, want ?? e.size));
      if (p.cancel) return;
      data = await tmp.readAsBytes();
    } finally {
      try {
        if (tmp.existsSync()) tmp.deleteSync();
      } catch (_) {}
    }
  } else {
    data = await File(e.path).readAsBytes();
  }
  if (dst is DiskFs) {
    await dst.putFile(to, data);
  } else if (dst is ServerFs) {
    final tmp = File('${Directory.systemTemp.path}/fm_open_out_${DateTime.now().microsecondsSinceEpoch}');
    try {
      await tmp.writeAsBytes(data, flush: true);
      await dst.upload(tmp.path, to, cancelled: () => p.cancel, onBytes: (sent, want) => _bytes(p, e, '送信中', sent, want));
    } finally {
      try {
        if (tmp.existsSync()) tmp.deleteSync();
      } catch (_) {}
    }
  } else {
    await File(to).writeAsBytes(data, flush: true);
    // ディスクの中に付いていた日付を残す
    if (e.mtime > 0) {
      try {
        File(to).setLastModifiedSync(DateTime.fromMillisecondsSinceEpoch(e.mtime));
      } catch (_) {}
    }
  }
}

Future<void> _send(Fs src, Fs dst, FEntry e, String to, Progress p) async {
  if (src is DiskFs || dst is DiskFs) {
    await _sendDisk(src, dst, e, to, p);
    return;
  }
  final tag = _tag(src, e);
  if (!src.isServer && dst is ServerFs) {
    await dst.upload(e.path, to, tag: tag, cancelled: () => p.cancel, onBytes: (sent, want) {
      _bytes(p, e, '送信中', sent, want);
    });
  } else if (src is ServerFs && !dst.isServer) {
    await src.download(e.path, to, tag: tag, cancelled: () => p.cancel, onBytes: (got, want) {
      _bytes(p, e, '取得中', got, want ?? e.size);
    });
  } else if (src is ServerFs && dst is ServerFs) {
    // サーバーとサブ機の間は、まず直接。だめならこの端末を通す
    final pull = src is ShareFs && dst is! ShareFs;
    final push = dst is ShareFs && src is! ShareFs;
    if (pull || push) {
      final server = pull ? dst : src;
      final done = await server.direct(pull ? 'pull' : 'push', e.path, to, tag, () => p.cancel, (b, t) {
        _bytes(p, e, '直接転送', b, t);
      });
      if (done) return;
    }
    p.text = '${e.name}\nメイン機を経由して転送';
    p.update();
    await src.relayTo(e.path, dst, to, onBytes: (got, want) => _bytes(p, e, 'メイン機を経由して転送', got, want));
  } else {
    throw FsError('この組み合わせはまだ対応していません');
  }
}

void _bytes(Progress p, FEntry e, String how, int got, int all) {
  if (all > 0 && e.path == p.top && !e.isDir) p.part = (got / all).clamp(0.0, 1.0).toDouble();
  p.text = '${e.name}\n$how ${fmtSize(got)} / ${fmtSize(all)}';
  p.update();
}
