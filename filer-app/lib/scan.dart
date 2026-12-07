import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fs.dart';

const catKeys = ['image', 'audio', 'video', 'doc', 'apk', 'download', 'recent'];

/// 別スレッド(isolate)で端末の中を数える。返すのは送れる形（Map/List/数値/文字）だけ
Map<String, dynamic> scanStorage(String root) {
  final lists = <String, List<List<Object>>>{for (final k in catKeys) k: <List<Object>>[]};
  final sizes = <String, int>{for (final k in catKeys) k: 0};
  final top = <String, int>{};
  final big = <List<Object>>[];
  final recentFrom = DateTime.now().subtract(const Duration(days: 7)).millisecondsSinceEpoch;
  final dlPrefix = '$root/Download/';
  var files = 0;
  var bytes = 0;

  void walk(Directory d, int depth, String topName) {
    List<FileSystemEntity> kids;
    try {
      kids = d.listSync(followLinks: false);
    } catch (_) {
      return;
    }
    for (final e in kids) {
      final p = e.path;
      final name = p.substring(p.lastIndexOf('/') + 1);
      if (e is Directory) {
        if (depth == 0 && name == 'Android') continue; // 他アプリの領域は数えない
        if (name.startsWith('.')) continue;
        walk(e, depth + 1, depth == 0 ? name : topName);
      } else if (e is File) {
        if (name.startsWith('.')) continue;
        var size = 0;
        var mt = 0;
        try {
          final st = e.statSync();
          size = st.size;
          mt = st.modified.millisecondsSinceEpoch;
        } catch (_) {
          continue;
        }
        files++;
        bytes += size;
        top[depth == 0 ? '(直下のファイル)' : topName] = (top[depth == 0 ? '(直下のファイル)' : topName] ?? 0) + size;
        final item = <Object>[p, size, mt];
        if (size >= 50 * 1024 * 1024) big.add(item);
        final k = kindOf(name);
        if (k == 'image' || k == 'audio' || k == 'video' || k == 'apk') {
          lists[k]!.add(item);
          sizes[k] = sizes[k]! + size;
        } else if (isDocExt(name)) {
          lists['doc']!.add(item);
          sizes['doc'] = sizes['doc']! + size;
        }
        if (p.startsWith(dlPrefix)) {
          lists['download']!.add(item);
          sizes['download'] = sizes['download']! + size;
        }
        if (mt >= recentFrom) lists['recent']!.add(item);
      }
    }
  }

  walk(Directory(root), 0, '');

  // 新着は新しい順に 300 件まで
  final rec = lists['recent']!;
  rec.sort((a, b) => (b[2] as int).compareTo(a[2] as int));
  if (rec.length > 300) rec.removeRange(300, rec.length);
  var rs = 0;
  for (final r in rec) {
    rs += r[1] as int;
  }
  sizes['recent'] = rs;
  big.sort((a, b) => (b[1] as int).compareTo(a[1] as int));
  if (big.length > 40) big.removeRange(40, big.length);

  return {'lists': lists, 'sizes': sizes, 'top': top, 'big': big, 'files': files, 'bytes': bytes};
}

class Cat {
  final int count;
  final int size;
  const Cat(this.count, this.size);
}

/// 端末の中身の集計（ホームのタイル・分析・各カテゴリの一覧のもと）
class Scan extends ChangeNotifier {
  Scan._();
  static final Scan i = Scan._();

  bool scanning = false;
  bool ready = false; // 一覧まで揃ったか（キャッシュだけのときは false）
  Map<String, Cat> cats = {};
  Map<String, List<FEntry>> lists = {};
  Map<String, int> topDirs = {};
  List<FEntry> big = [];
  int files = 0;
  int bytes = 0;
  Completer<void>? _c;

  Future<void> whenReady() {
    if (ready) return Future<void>.value();
    _c ??= Completer<void>();
    return _c!.future;
  }

  /// 前回の数字だけ先に出す（一覧は集計が終わってから）
  Future<void> loadCache() async {
    try {
      final p = await SharedPreferences.getInstance();
      final s = p.getString('scan_sum');
      if (s == null) return;
      final m = jsonDecode(s) as Map<String, dynamic>;
      final c = <String, Cat>{};
      for (final k in catKeys) {
        final v = m[k];
        if (v is List && v.length == 2) c[k] = Cat((v[0] as num).toInt(), (v[1] as num).toInt());
      }
      if (!ready) {
        cats = c;
        notifyListeners();
      }
    } catch (_) {}
  }

  FEntry _entry(List<dynamic> a) {
    final p = '${a[0]}';
    return FEntry(p.substring(p.lastIndexOf('/') + 1), p, false, (a[1] as num).toInt(), (a[2] as num).toInt());
  }

  Future<void> run() async {
    if (scanning) return;
    scanning = true;
    notifyListeners();
    try {
      final m = await compute(scanStorage, Cfg.root);
      final ls = m['lists'] as Map;
      final sz = m['sizes'] as Map;
      final nl = <String, List<FEntry>>{};
      final nc = <String, Cat>{};
      for (final k in catKeys) {
        final l = <FEntry>[for (final a in (ls[k] as List)) _entry(a as List)];
        nl[k] = l;
        nc[k] = Cat(l.length, (sz[k] as num).toInt());
      }
      lists = nl;
      cats = nc;
      topDirs = {for (final e in (m['top'] as Map).entries) '${e.key}': (e.value as num).toInt()};
      big = [for (final a in (m['big'] as List)) _entry(a as List)];
      files = (m['files'] as num).toInt();
      bytes = (m['bytes'] as num).toInt();
      ready = true;
      try {
        final p = await SharedPreferences.getInstance();
        await p.setString('scan_sum', jsonEncode({for (final k in catKeys) k: [nc[k]!.count, nc[k]!.size]}));
      } catch (_) {}
    } catch (_) {
      // 失敗しても画面が固まらないようにする
    }
    scanning = false;
    _c?.complete();
    _c = null;
    notifyListeners();
  }

  /// 集計のあと消えたファイルを除いた一覧
  List<FEntry> listOf(String key) {
    return [
      for (final e in (lists[key] ?? const <FEntry>[]))
        if (File(e.path).existsSync()) e
    ];
  }
}
