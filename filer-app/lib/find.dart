import 'fs.dart';

const int kMaxFound = 300;

/// 打ち切る時間（長く待たせない）
const Duration kFindTime = Duration(seconds: 30);

bool _match(FEntry e, String q, String kind) =>
    e.name.toLowerCase().contains(q) && (kind.isEmpty || (!e.isDir && kindOf(e.name) == kind));

/// fs の roots の下を、名前の一部と種類で順に探す（端末・サブ機）。
/// onFound には見つかるたびに、そこまでの結果を渡す。戻り値は途中で打ち切ったか。
/// いちばん上のフォルダが読めないときは例外
Future<bool> walkFind(Fs fs, List<String> roots, String query, String kind,
    {required void Function(List<FEntry> found) onFound, required bool Function() stop}) async {
  final q = query.toLowerCase();
  final out = <FEntry>[];
  final queue = <String>[...roots];
  final clock = Stopwatch()..start();
  var shown = 0;
  for (var i = 0; i < queue.length; i++) {
    if (stop()) return true;
    if (out.length >= kMaxFound || clock.elapsed > kFindTime) return true;
    try {
      for (final e in await fs.list(queue[i])) {
        if (!Cfg.showHidden && e.name.startsWith('.')) continue;
        if (e.isDir) queue.add(e.path);
        if (_match(e, q, kind) && out.length < kMaxFound) out.add(e);
      }
    } catch (_) {
      if (i < roots.length) rethrow;
    }
    if (out.length != shown) {
      shown = out.length;
      onFound(List<FEntry>.of(out));
    }
  }
  return false;
}
