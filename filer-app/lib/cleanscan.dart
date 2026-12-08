// 掃除の調べ方と消し方（画面を持たない。別スレッドで動かす）
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'fs.dart' show kindOf;

const int kBigSize = 100 * 1024 * 1024;
/// 種類別タブの並び（fs.dart の kindOf の名前）
const cleanKinds = ['image', 'video', 'audio', 'doc', 'zip'];

const int _dupMin = 1024 * 1024;
const int _fullHashMax = 64 * 1024 * 1024;

/// 消してはいけない最上位フォルダ（空でも残す）
const _protected = {
  'Alarms', 'Audiobooks', 'DCIM', 'Documents', 'Download', 'Movies', 'Music',
  'Notifications', 'Pictures', 'Podcasts', 'Recordings', 'Ringtones', 'Android',
};

String _name(String p) => p.substring(p.lastIndexOf('/') + 1);

String relPath(String root, String p) {
  if (p == root) return '（内部ストレージ）';
  return p.startsWith('$root/') ? p.substring(root.length + 1) : p;
}

String _parent(String p) => p.substring(0, p.lastIndexOf('/'));

/// 見つけた1件。別スレッドから送れるように中身は素の値だけ
class Found {
  Found(this.path, this.size, this.mtime, this.note, this.checked, {this.isDir = false, this.group = 0, this.emptyDir = false});
  final String path;
  final int size;
  final int mtime;
  final String note;
  bool checked;
  final bool isDir;
  final int group; // 重複のまとまり番号
  final bool emptyDir;
  String? title; // APK のアプリ名など
  Uint8List? icon;
  String get name => _name(path);
}

/// ゴミっぽいファイルなら（説明, 最初からチェックするか）
(String, bool)? _junkNote(String n, int mtime, int dayAgo) {
  final old = mtime < dayAgo;
  if (n.startsWith('.trashed-')) return ('ゴミ箱の中身（そのうち自動で消える）', true);
  if (n.endsWith('.tmp') || n.endsWith('.temp')) return ('一時ファイル', old);
  if (n.endsWith('.crdownload') || n.endsWith('.part') || n.endsWith('.partial')) {
    return (old ? '途中で止まったダウンロード' : 'ダウンロード中かも', old);
  }
  if (n.endsWith('.log')) return ('ログファイル', old);
  if (n == '.ds_store' || n == 'thumbs.db' || n == 'desktop.ini') return ('PCが作る不要ファイル', true);
  return null;
}

int _dirSize(Directory d) {
  var s = 0;
  try {
    for (final e in d.listSync(followLinks: false)) {
      if (e is Directory) {
        s += _dirSize(e);
      } else if (e is File) {
        try {
          s += e.lengthSync();
        } catch (_) {}
      }
    }
  } catch (_) {}
  return s;
}

class _Sink implements Sink<Digest> {
  Digest? value;
  @override
  void add(Digest d) => value = d;
  @override
  void close() {}
}

/// 64MBまでは全部、それより大きいと 先頭・真ん中・末尾 の 1MB ずつで比べる
String _hash(String path, int len) {
  final out = _Sink();
  final input = md5.startChunkedConversion(out);
  final r = File(path).openSync();
  try {
    final buf = Uint8List(64 * 1024);
    void take(int left) {
      while (left > 0) {
        final n = r.readIntoSync(buf, 0, left < buf.length ? left : buf.length);
        if (n <= 0) break;
        input.add(Uint8List.sublistView(buf, 0, n));
        left -= n;
      }
    }

    if (len <= _fullHashMax) {
      take(len);
    } else {
      for (final pos in [0, len ~/ 2, len - 1024 * 1024]) {
        r.setPositionSync(pos);
        take(1024 * 1024);
      }
    }
  } finally {
    r.closeSync();
  }
  input.close();
  return '${out.value}';
}

/// 送るもの: ['p', 進み具合] / ['files', apk, junk, big, empty, 種類別] / ['dup', dup]
void scanIsolate(List<Object> args) {
  final port = args[0] as SendPort;
  final root = args[1] as String;
  final apks = <Found>[];
  final junk = <Found>[];
  final big = <Found>[];
  final empties = <Found>[];
  final kinds = [for (final _ in cleanKinds) <Found>[]];
  final bySize = <int, List<(String, int)>>{};
  final dayAgo = DateTime.now().millisecondsSinceEpoch - 24 * 3600 * 1000;
  var count = 0;

  /// 戻り値: このフォルダが（空フォルダしか含まず）空かどうか
  bool walk(Directory dir, int depth, bool hidden) {
    List<FileSystemEntity> kids;
    try {
      kids = dir.listSync(followLinks: false);
    } catch (_) {
      return false;
    }
    var empty = true;
    final emptyKids = <String>[];
    for (final c in kids) {
      final name = _name(c.path);
      if (c is Directory) {
        if (depth == 0 && name == 'Android') {
          empty = false;
          continue;
        }
        if (name == '.thumbnails' || name == 'LOST.DIR') {
          empty = false;
          final s = _dirSize(c);
          if (s > 0) {
            junk.add(Found(c.path, s, 0, 'サムネイル等の作り直せるキャッシュ\n${relPath(root, c.path)}', true, isDir: true));
          }
          continue;
        }
        if (walk(c, depth + 1, hidden || name.startsWith('.'))) {
          if (depth == 0 && _protected.contains(name)) {
            empty = false;
          } else {
            emptyKids.add(c.path);
          }
        } else {
          empty = false;
        }
      } else if (c is File) {
        empty = false;
        count++;
        if (count % 300 == 0) port.send(['p', '調べています… $count件\n${relPath(root, dir.path)}']);
        int size;
        int mt;
        try {
          final st = c.statSync();
          size = st.size;
          mt = st.modified.millisecondsSinceEpoch;
        } catch (_) {
          continue;
        }
        if (size < 0) continue;
        final n = name.toLowerCase();
        final where = relPath(root, _parent(c.path));
        // 種類別には隠しファイル（アプリの内部データが多い）を出さない
        final k = hidden || name.startsWith('.') ? -1 : cleanKinds.indexOf(kindOf(name));
        if (k >= 0) kinds[k].add(Found(c.path, size, mt, where, false));
        if (n.endsWith('.apk')) apks.add(Found(c.path, size, mt, where, false));
        if (size >= kBigSize) big.add(Found(c.path, size, mt, where, false));
        final j = _junkNote(n, mt, dayAgo);
        if (j != null) junk.add(Found(c.path, size, mt, '${j.$1}\n$where', j.$2));
        if (size >= _dupMin) bySize.putIfAbsent(size, () => []).add((c.path, mt));
      } else {
        empty = false; // ショートカット(リンク)がある
      }
    }
    // このフォルダ自体が空なら親に任せる（いちばん上の空フォルダだけ並べる）
    if (empty && depth > 0) return true;
    for (final p in emptyKids) {
      empties.add(Found(p, 0, 0, relPath(root, _parent(p)), true, isDir: true, emptyDir: true));
    }
    return false;
  }

  port.send(['p', '調べています…']);
  walk(Directory(root), 0, false);
  big.sort((a, b) => b.size.compareTo(a.size));
  junk.sort((a, b) => b.size.compareTo(a.size));
  empties.sort((a, b) => a.path.compareTo(b.path));
  for (final l in kinds) {
    l.sort((a, b) => b.size.compareTo(a.size));
  }
  port.send(['files', apks, junk, big, empties, kinds]);

  final dup = <Found>[];
  final cands = bySize.entries.where((e) => e.value.length >= 2).toList()..sort((a, b) => b.key.compareTo(a.key));
  var done = 0;
  var group = 0;
  for (final c in cands) {
    done++;
    port.send(['p', '重複を調べています… $done/${cands.length}']);
    final byHash = <String, List<(String, int)>>{};
    for (final f in c.value) {
      try {
        byHash.putIfAbsent(_hash(f.$1, c.key), () => []).add(f);
      } catch (_) {}
    }
    for (final g in byHash.values) {
      if (g.length < 2) continue;
      group++;
      g.sort((a, b) => a.$2.compareTo(b.$2)); // 古い順（いちばん古いのが元のことが多い）
      for (var i = 0; i < g.length; i++) {
        var note = i == 0 ? 'グループ$group（いちばん古い）' : 'グループ$group';
        if (c.key > _fullHashMax) note += '・大きいので一部だけ比較';
        dup.add(Found(g[i].$1, c.key, g[i].$2, '$note\n${relPath(root, _parent(g[i].$1))}', false, group: group));
      }
    }
  }
  port.send(['dup', dup]);
}

/// 中にフォルダしかないときだけ消す（調べた後にファイルが増えていたら残す）
bool _deleteEmptyTree(Directory d) {
  for (final e in d.listSync(followLinks: false)) {
    if (e is! Directory || !_deleteEmptyTree(e)) return false;
  }
  d.deleteSync();
  return true;
}

/// 引数は [path, isDir, emptyDir] の並び。消せた（もう無い）path を返す
List<String> deleteFound(List<List<Object>> items) {
  final gone = <String>[];
  for (final it in items) {
    final path = it[0] as String;
    try {
      if (it[2] as bool) {
        _deleteEmptyTree(Directory(path));
      } else if (it[1] as bool) {
        Directory(path).deleteSync(recursive: true);
      } else {
        File(path).deleteSync();
      }
    } catch (_) {}
    if (FileSystemEntity.typeSync(path, followLinks: false) == FileSystemEntityType.notFound) gone.add(path);
  }
  return gone;
}

/// サーバー等から取ってきた一時ファイルのうち、1日より前のものを消す
Future<void> cleanTemp() async {
  try {
    final limit = DateTime.now().subtract(const Duration(days: 1));
    await for (final e in Directory.systemTemp.list(followLinks: false)) {
      final n = _name(e.path);
      if (!n.startsWith('fm_open_') && !n.startsWith('fm_pick')) continue;
      try {
        if ((await e.stat()).modified.isBefore(limit)) await e.delete(recursive: true);
      } catch (_) {}
    }
  } catch (_) {}
}
