import 'dart:io';
import 'dart:typed_data';

import 'package:just_audio/just_audio.dart';
import 'package:path_provider/path_provider.dart';

/// BGM・BGS・効果音の再生。ファイルはアーカイブから取り出して一時フォルダに書いてから鳴らす。
class WolfSound {
  final Future<Uint8List?> Function(String path) read;
  WolfSound(this.read);

  final AudioPlayer _bgm = AudioPlayer(), _bgs = AudioPlayer();
  final List<AudioPlayer> _se = [];
  final Map<String, String> _files = {};
  final Map<int, String> _now = {}; // 種類 → 今鳴っているファイル
  Directory? _dir;
  double master = 1.0;
  bool muted = false;

  Future<String?> _file(String path) async {
    final hit = _files[path];
    if (hit != null) return hit;
    final b = await read(path);
    if (b == null) return null;
    _dir ??= await Directory('${(await getTemporaryDirectory()).path}/wolf_snd').create(recursive: true);
    final ext = path.contains('.') ? path.substring(path.lastIndexOf('.')) : '.ogg';
    final f = File('${_dir!.path}/${_files.length}$ext');
    await f.writeAsBytes(b, flush: true);
    return _files[path] = f.path;
  }

  /// kind: 0 BGM / 1 BGS / 2 SE。file が空なら止める
  Future<void> play(int kind, String file, {int volume = 100, int tempo = 100, int loopMs = 0}) async {
    try {
      if (kind == 2) {
        if (file.isEmpty) {
          for (final p in _se) {
            p.stop();
          }
          return;
        }
        if (muted) return;
        final path = await _file(file);
        if (path == null) return;
        AudioPlayer? p;
        for (final x in _se) {
          if (!x.playing) {
            p = x;
            break;
          }
        }
        if (p == null) {
          if (_se.length >= 8) {
            p = _se.removeAt(0);
            _se.add(p);
          } else {
            p = AudioPlayer();
            _se.add(p);
          }
        }
        await p.setFilePath(path);
        await p.setVolume(volume / 100 * master);
        if (tempo != 100) await p.setSpeed(tempo / 100);
        p.play();
        return;
      }
      final pl = kind == 0 ? _bgm : _bgs;
      if (file.isEmpty) {
        _now.remove(kind);
        await pl.stop();
        return;
      }
      if (_now[kind] == file && pl.playing) {
        await pl.setVolume(volume / 100 * master);
        return;
      }
      _now[kind] = file;
      final path = await _file(file);
      if (path == null || _now[kind] != file) return;
      await pl.stop();
      if (loopMs > 0) {
        await pl.setAudioSource(ConcatenatingAudioSource(children: [
          AudioSource.file(path),
          ClippingAudioSource(child: AudioSource.file(path), start: Duration(milliseconds: loopMs)),
        ]));
        await pl.setLoopMode(LoopMode.off);
        // 2曲目（ループ部分）に入ったら1曲ループにする
        pl.currentIndexStream.listen((i) {
          if (i == 1 && pl.loopMode != LoopMode.one) pl.setLoopMode(LoopMode.one);
        });
      } else {
        await pl.setFilePath(path);
        await pl.setLoopMode(LoopMode.one);
      }
      await pl.setVolume(muted ? 0 : volume / 100 * master);
      await pl.setSpeed(tempo <= 0 ? 1 : tempo / 100);
      pl.play();
    } catch (_) {
      // 鳴らせないファイルは無視する
    }
  }

  void pauseAll() {
    _bgm.pause();
    _bgs.pause();
  }

  void resumeAll() {
    if (_now.containsKey(0)) _bgm.play();
    if (_now.containsKey(1)) _bgs.play();
  }

  void stopAll() {
    _now.clear();
    _bgm.stop();
    _bgs.stop();
    for (final p in _se) {
      p.stop();
    }
  }

  void dispose() {
    _bgm.dispose();
    _bgs.dispose();
    for (final p in _se) {
      p.dispose();
    }
  }
}
