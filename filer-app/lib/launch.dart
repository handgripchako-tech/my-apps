import 'fs.dart';

/// どう起動されたか。他のアプリの「ファイルを選ぶ」(pick) / 「共有」(save) / ふつう(main)
class Launch {
  static String mode = 'main';
  static bool multiple = false;
  static String mime = '*/*';

  static bool get picking => mode == 'pick';
  static bool get saving => mode == 'save';

  static String get banner => picking ? '渡すファイルをタップしてください' : '保存先のフォルダを開いて「ここに保存」';

  static Future<void> load() async {
    try {
      final m = await channel.invokeMethod('intentInfo');
      if (m is Map) {
        mode = '${m['mode'] ?? 'main'}';
        multiple = m['multiple'] == true;
        mime = '${m['mime'] ?? '*/*'}';
      }
    } catch (_) {}
  }

  /// 相手が画像・音声・動画だけを求めているのに違うものを選んだとき false
  static bool accepts(String name) {
    for (final k in const ['image', 'audio', 'video']) {
      if (mime.startsWith('$k/')) return kindOf(name) == k;
    }
    return true;
  }

  static Future<void> close() async {
    await channel.invokeMethod('close');
  }
}
