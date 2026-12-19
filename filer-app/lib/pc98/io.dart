import 'dart:io';
import 'dart:typed_data';

import '../fs.dart';

String _safe(String name) {
  final n = name.replaceAll(RegExp(r'[\\/:*?"<>|\u0000-\u001f]'), '_').trim();
  return n.isEmpty ? 'file' : n;
}

/// 端末の Download へ保存する。同じ名前があれば (1) のように番号を付ける。保存した場所を返す
Future<String?> saveToDownload(String name, Uint8List bytes) async {
  final dir = Directory('${Cfg.root}/Download');
  if (!dir.existsSync()) dir.createSync(recursive: true);
  final n = _safe(name);
  final dot = n.lastIndexOf('.');
  final stem = dot > 0 ? n.substring(0, dot) : n;
  final ext = dot > 0 ? n.substring(dot) : '';
  var path = '${dir.path}/$n';
  for (var i = 1; File(path).existsSync() && i < 1000; i++) {
    path = '${dir.path}/$stem ($i)$ext';
  }
  await File(path).writeAsBytes(bytes, flush: true);
  return path;
}

/// 他のアプリへ共有する
Future<void> shareFile(String path) async {
  await channel.invokeMethod('share', {'paths': [path]});
}
