import 'package:flutter/services.dart';

import 'fs.dart';
import 'jobs.dart';
import 'ops.dart';
import 'ui.dart';

const _suffixes = ['.zip', '.cbz', '.rar', '.cbr', '.7z', '.cb7', '.tar', '.tar.gz', '.tgz', '.tar.bz2', '.tar.xz'];

/// 解凍できる名前か
bool canExtract(FEntry e) => !e.isDir && _suffixes.any((s) => e.name.toLowerCase().endsWith(s));

/// 解凍できる場所か（サブ機の中は非対応）
bool canExtractOn(Fs fs) => fs is! ShareFs;

/// 裏の転送の列に入れる。解凍先は、圧縮ファイルと同じ場所の同じ名前のフォルダ
void extractAll(Fs fs, List<FEntry> items) {
  for (final e in items) {
    Jobs.add(Job(
      title: '解凍',
      srcFs: fs,
      srcPaths: [e.path],
      run: (p) => _run(fs, e, p),
      done: (ok, p) => Changes.bump(Object()),
    ));
  }
}

Future<void> _run(Fs fs, FEntry e, Progress p) async {
  var password = '';
  p.total = 1;
  while (true) {
    p.part = 0;
    p.text = e.name;
    p.update();
    final r = await _once(fs, e, password, p);
    if (r['cancelled'] == true) {
      p.cancel = true;
      return;
    }
    final err = '${r['error'] ?? ''}';
    if (err.isEmpty) {
      p.done = 1;
      p.part = 0;
      return;
    }
    if (r['code'] != 'password') throw FsError(err);
    // パスワードを聞いてやり直す
    final c = navKey.currentContext;
    if (c == null || !c.mounted) throw FsError(err);
    Jobs.askTitle = 'パスワードが必要です。タップして入力してください';
    Jobs.asking = true;
    String? typed;
    try {
      typed = await pcPrompt(c, password.isEmpty ? 'パスワードが必要です' : 'パスワードが違います', hint: e.name, ok: '解凍');
    } finally {
      Jobs.asking = false;
    }
    if (typed == null || typed.isEmpty) {
      p.cancel = true;
      return;
    }
    password = typed;
  }
}

Future<Map<String, dynamic>> _once(Fs fs, FEntry e, String password, Progress p) async {
  final server = fs is ServerFs ? fs : null;
  final String id;
  if (server != null) {
    id = await server.extractStart(e.path, password);
  } else {
    id = '${await channel.invokeMethod('extractStart', {'src': e.path, 'password': password})}';
  }
  var asked = false;
  var misses = 0;
  while (true) {
    await Future<void>.delayed(const Duration(milliseconds: 500));
    Map<String, dynamic> s;
    try {
      if (p.cancel && !asked) {
        asked = true;
        if (server != null) {
          await server.extractCancel(id);
        } else {
          await channel.invokeMethod('extractCancel', {'id': id});
        }
      }
      if (server != null) {
        s = await server.extractStatus(id);
      } else {
        final m = await channel.invokeMethod<Map<Object?, Object?>>('extractStatus', {'id': id});
        if (m == null) throw PlatformException(code: 'gone', message: '解凍の記録がありません');
        s = m.map((k, v) => MapEntry('$k', v));
      }
      misses = 0;
    } on FsError catch (err) {
      // 通信が一瞬切れても、サーバー側の解凍は続いている
      if (err.code != 0 || ++misses > 40) rethrow;
      continue;
    }
    final got = (s['bytes'] as num?)?.toInt() ?? 0;
    final all = (s['total'] as num?)?.toInt() ?? 0;
    p.part = all > 0 ? (got / all).clamp(0.0, 0.99) : 0;
    p.text = all > 0 ? '${e.name} ${(p.part * 100).round()}%' : '${e.name} ${fmtSize(got)}';
    p.update();
    if (s['done'] == true) return s;
  }
}
