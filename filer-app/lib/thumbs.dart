import 'dart:typed_data';

import 'package:flutter/material.dart';

import 'fs.dart';
import 'ui.dart';

bool hasThumb(FEntry e) => !e.isDir && (kindOf(e.name) == 'image' || kindOf(e.name) == 'video');

// 端末の動画の絵は作るのに時間がかかるので、覚えておく（古いものから捨てる）
final Map<String, Future<Object?>> _made = <String, Future<Object?>>{};

Future<Object?> _native(FEntry e) {
  final key = '${e.path}|${e.mtime}|${e.size}';
  final hit = _made[key];
  if (hit != null) return hit;
  if (_made.length >= 200) _made.remove(_made.keys.first);
  return _made[key] = channel.invokeMethod<Object?>('thumb', {'path': e.path}).catchError((Object _) => null);
}

/// 画像・動画の中身の絵。作れないときは fallback
Widget thumbImage(Fs fs, FEntry e, {required Widget fallback, BoxFit fit = BoxFit.cover, int cache = 260}) {
  Widget fail(BuildContext c, Object err, StackTrace? st) => fallback;
  if (!hasThumb(e) || fs.isDisk) return fallback;
  if (fs is ServerFs) {
    return Image.network(fs.thumbUrl(e),
        headers: fs.headers, fit: fit, cacheWidth: cache, gaplessPlayback: true, errorBuilder: fail);
  }
  return FutureBuilder<Object?>(
    key: ValueKey<String>(e.path),
    future: _native(e),
    builder: (c, s) {
      final b = s.data;
      if (b is! Uint8List) return fallback;
      return Image.memory(b as Uint8List, fit: fit, cacheWidth: cache, gaplessPlayback: true, errorBuilder: fail);
    },
  );
}

/// 一覧の上に出すプレビュー欄
class PreviewPane extends StatelessWidget {
  const PreviewPane(
      {super.key, required this.fs, required this.entry, required this.height, required this.onOpen, required this.onClose});
  final Fs fs;
  final FEntry entry;
  final double height;
  final VoidCallback onOpen;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final video = kindOf(entry.name) == 'video';
    return Container(
      height: height,
      decoration: const BoxDecoration(color: kBg, border: Border(bottom: BorderSide(color: kRule, width: 1))),
      child: Column(
        children: [
          Expanded(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onOpen,
              child: SizedBox.expand(
                child: Padding(
                  padding: const EdgeInsets.all(4),
                  child: thumbImage(fs, entry,
                      fit: BoxFit.contain,
                      cache: 700,
                      fallback: Center(child: Px(video ? 'movie' : 'image', color: kMut, size: 48))),
                ),
              ),
            ),
          ),
          Row(
            children: [
              const SizedBox(width: 10),
              Expanded(
                child: Text('${video ? '▶ ' : ''}${entry.name}  ${fmtSize(entry.size)}',
                    maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: kMut, fontSize: 12)),
              ),
              InkWell(
                onTap: onClose,
                child: const SizedBox(width: 44, height: 30, child: Center(child: Px('close', size: 16, color: kMut))),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
