import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:just_audio/just_audio.dart';
import 'net.dart';
import 'package:path_provider/path_provider.dart';

// native/pmd_wav.c の関数を呼ぶ
typedef _ToWavC = Int32 Function(Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>,
    Int32, Int32, Int32, Pointer<Utf8>, Pointer<Utf8>);
typedef _ToWavD = int Function(Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>,
    int, int, int, Pointer<Utf8>, Pointer<Utf8>);
typedef _ScanC = Int32 Function(Pointer<Utf8>, Pointer<Utf8>, Int32);
typedef _ScanD = int Function(Pointer<Utf8>, Pointer<Utf8>, int);
typedef _ProbeC = Int32 Function(
    Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>);
typedef _ProbeD = int Function(
    Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>);

/// PC-98のPMD(FM音源)曲を扱う。
/// - PMD本体は「スマホ内ファイル置き場/pmdsrc/<名前>.m」に小さいまま保存する。
/// - WAVは、再生・解析のときだけ作る。作ったWAVは最近の数曲だけ残して消す。
/// - 音色ファイル(.PPC/.P86/ドラムの2608_*.WAV)は「pmdlib」フォルダに保存する。
class Pmd {
  Pmd._();

  /// PMD曲の拡張子(中身かどうかはネイティブ側でも確認する)
  static const songExts = {'m', 'm2', 'mz', 'mp', 'mdt', 'wm', 'pai', 'fal', 'mid', 'midi', 'mus', 'dew', 'bfm', 'agb', 'nsf', 'spc'};

  /// 標準MIDI(.mid)。SoundFont（GS対応）で鳴らす
  static bool _isMid(String path) {
    final p = path.toLowerCase();
    return p.endsWith('.mid') || p.endsWith('.midi');
  }

  /// Libido7 などの KIN_BGM 形式(.MUS)。中のMIDIパートを SoundFont で鳴らす
  static bool _isMus(String path) => path.toLowerCase().endsWith('.mus');

  /// MIDIで鳴らす曲か（ファイル名や local:〇〇 でも判定できる）
  static bool isMidi(String path) {
    if (_isMid(path) || _isMus(path)) return true;
    final i = path.lastIndexOf('/');
    final fn = path.startsWith('local:') ? path.substring(6) : path.substring(i + 1);
    final d = _dir;
    if (d == null) return false;
    final stem = _stemOf(fn);
    return File('${d.path}/pmdsrc/$stem.mid').existsSync() ||
        File('${d.path}/pmdsrc/$stem.mus').existsSync();
  }

  static Directory? _dir;

  static bool _isMdt(String path) => path.toLowerCase().endsWith('.mdt');

  /// silky's などの WM 曲。ゲームの MUSIC.COM を音色ファイル置き場に入れて、本物のドライバで鳴らす
  static bool _isWm(String path) => path.toLowerCase().endsWith('.wm');

  /// synthia の PAI 曲。ゲームの S20S_4.BIN を音色ファイル置き場に入れて鳴らす
  static bool _isPai(String path) => path.toLowerCase().endsWith('.pai');

  /// 日本ファルコム（英雄伝説III など）の曲。ゲームのドライバ FALOPNA.DRV と組で鳴らす
  static bool _isFal(String path) => path.toLowerCase().endsWith('.fal');

  /// DewPrism(PS1) の曲。曲データと波形をまとめた .dew を、本体の再生処理を再現して鳴らす
  static bool isDew(String path) => path.toLowerCase().endsWith('.dew');

  /// ブレイブフェンサー武蔵伝(PS1) の曲。楽譜と楽器をまとめた .bfm
  static bool isBfm(String path) => path.toLowerCase().endsWith('.bfm');

  /// GBA(MP2K) の曲。1曲ぶんの楽譜と楽器を ROM から抜いた .agb
  static bool isAgb(String path) => path.toLowerCase().endsWith('.agb');

  /// ファミコン(.nsf) と スーファミ(.spc) の曲。game-music-emu で鳴らす
  static bool isNsf(String path) => path.toLowerCase().endsWith('.nsf');
  static bool isSpc(String path) => path.toLowerCase().endsWith('.spc');

  /// 保存してある本体がゲームの元データ(.dew / .bfm / .agb / .nsf / .spc)の曲か（スマホ内ファイル名で）
  static bool isGameSrc(Directory pd, String fn) {
    final p = srcFile(pd, _stemOf(fn)).path;
    return isDew(p) || isBfm(p) || isAgb(p) || isNsf(p) || isSpc(p);
  }

  /// ネイティブ側の関数名の頭（pmd / mdt / wm）
  static String _kind(String path) =>
      isNsf(path) ? 'nsf' : isSpc(path) ? 'spc' : isAgb(path) ? 'gba' : isBfm(path) ? 'bfm' : isDew(path) ? 'dew' : _isMid(path) ? 'mid' : _isMus(path) ? 'mus' :
      _isMdt(path) ? 'mdt' : (_isWm(path) ? 'wm' : (_isPai(path) ? 'pai' : (_isFal(path) ? 'fal' : 'pmd')));

  /// 本体の保存用の拡張子
  static String _srcExt(String path) =>
      isNsf(path) ? '.nsf' : isSpc(path) ? '.spc' : isAgb(path) ? '.agb' : isBfm(path) ? '.bfm' : isDew(path) ? '.dew' : _isMid(path) ? '.mid' : _isMus(path) ? '.mus' :
      _isMdt(path) ? '.mdt' : (_isWm(path) ? '.wm' : (_isPai(path) ? '.pai' : (_isFal(path) ? '.fal' : '.m')));

  /// WM の曲を鳴らすためのドライバ(MUSIC.COM)が保存済みか
  static Future<bool> hasWmDriver() async {
    final d = await libDir();
    for (final n in const ['MUSIC.COM', 'music.com', 'Music.com']) {
      if (await File('${d.path}/$n').exists()) return true;
    }
    return false;
  }

  /// PAI の曲を鳴らすためのドライバ(S20S_4.BIN)が保存済みか
  static Future<bool> hasPaiDriver() async {
    final d = await libDir();
    for (final n in const ['S20S_4.BIN', 's20s_4.bin', 'S20S_4.bin']) {
      if (await File('${d.path}/$n').exists()) return true;
    }
    return false;
  }

  /// ファルコムの曲を鳴らすためのドライバ(FALOPNA.DRV)が保存済みか
  static Future<bool> hasFalDriver() async {
    final d = await libDir();
    for (final n in const ['FALOPNA.DRV', 'falopna.drv', 'FALOPNA.drv']) {
      if (await File('${d.path}/$n').exists()) return true;
    }
    return false;
  }

  static bool isSong(String name) {
    final dot = name.lastIndexOf('.');
    if (dot < 0) return false;
    return songExts.contains(name.substring(dot + 1).toLowerCase());
  }

  // ---- 音色ファイルの置き場 ----------------------------------------

  static Directory? _lib;

  static Future<Directory> libDir() async {
    final cached = _lib;
    if (cached != null) return cached;
    final base = await getApplicationDocumentsDirectory();
    final d = Directory('${base.path}/pmdlib');
    if (!await d.exists()) await d.create(recursive: true);
    _lib = d;
    return d;
  }

  /// 音色ファイル・ドラムWAVなどを保存する。
  /// Androidは大文字小文字を区別するので、元の名前・大文字・小文字の3通りで置く。
  static Future<void> saveCompanion(String srcPath, String name) async {
    final d = await libDir();
    final names = <String>{name, name.toUpperCase(), name.toLowerCase()};
    for (final n in names) {
      await File(srcPath).copy('${d.path}/$n');
    }
  }

  // ---- PMD本体(小さいまま保存) ------------------------------------

  static String _stemOf(String fn) {
    final i = fn.lastIndexOf('.');
    return i > 0 ? fn.substring(0, i) : fn;
  }

  /// 保存済みの本体。東方靈異伝などの .mdt は .mdt のまま、PMDは .m で保存する。
  static File srcFile(Directory pd, String stem) {
    _dir ??= pd;
    final mi = File('${pd.path}/pmdsrc/$stem.mid');
    if (mi.existsSync()) return mi;
    final mu = File('${pd.path}/pmdsrc/$stem.mus');
    if (mu.existsSync()) return mu;
    final t = File('${pd.path}/pmdsrc/$stem.mdt');
    if (t.existsSync()) return t;
    final w = File('${pd.path}/pmdsrc/$stem.wm');
    if (w.existsSync()) return w;
    final pa = File('${pd.path}/pmdsrc/$stem.pai');
    if (pa.existsSync()) return pa;
    final fa = File('${pd.path}/pmdsrc/$stem.fal');
    if (fa.existsSync()) return fa;
    final de = File('${pd.path}/pmdsrc/$stem.dew');
    if (de.existsSync()) return de;
    final bf = File('${pd.path}/pmdsrc/$stem.bfm');
    if (bf.existsSync()) return bf;
    final gb = File('${pd.path}/pmdsrc/$stem.agb');
    if (gb.existsSync()) return gb;
    final ns = File('${pd.path}/pmdsrc/$stem.nsf');
    if (ns.existsSync()) return ns;
    final sp = File('${pd.path}/pmdsrc/$stem.spc');
    if (sp.existsSync()) return sp;
    return File('${pd.path}/pmdsrc/$stem.m');
  }

  /// 全リストの絞り込みに使う曲の種類（元データが無い普通の音声は audio）
  static String kindOf(Directory? pd, String path) {
    var src = path;
    if (path.startsWith('local:') && pd != null) {
      final f = srcFile(pd, _stemOf(path.substring(6)));
      if (f.existsSync()) src = f.path;
    }
    final p = src.toLowerCase();
    if (_isMid(p) || _isMus(p)) return 'midi';
    if (isNsf(p) || p.endsWith('.nes')) return 'nes';
    if (isSpc(p)) return 'spc';
    if (isAgb(p)) return 'gba';
    if (isDew(p) || isBfm(p)) return 'ps';
    if (p.endsWith('.m') || p.endsWith('.m2') || p.endsWith('.mz') || p.endsWith('.mp')) return 'pmd';
    if (_isMdt(p) || _isWm(p) || _isPai(p) || _isFal(p)) return 'pc98';
    return 'audio';
  }

  /// PMD本体が保存されているか(同期で調べる)
  static bool hasSrc(Directory? pd, String fn) =>
      pd != null && srcFile(pd, _stemOf(fn)).existsSync();

  // ---- MIDI用の SoundFont ------------------------------------------
  // 音色置き場(pmdlib)の *.sf2 から1つを使う。どれを使うかは selected_sf2.txt に名前で書く
  // （無ければ、入れたもの優先・無ければ同梱の GeneralUser GS。ネイティブ側も同じ順で探す）

  static const _selFile = 'selected_sf2.txt';

  /// サーバーの SoundFont を選んだときの名前の頭（例: server:HiDef.sf2）。
  /// ネイティブ側はこのファイルを見つけられないので、オフラインのときはスマホ内の音色で鳴る
  static const serverPrefix = 'server:';

  /// サーバーのアドレス（main.dart が入れる）。MIDIをサーバーで音にするときに使う
  static String? serverBase;

  /// サーバーで音にして AAC(.m4a) にしたとき、曲の名前(〇〇.wav → 〇〇.m4a)を差し替えてもらう
  static void Function(String oldFn, String newFn)? onRenamed;

  /// 保存してある SoundFont の名前（同梱品が未展開でも一覧に出す）
  static Future<List<String>> soundFonts() async {
    final d = await libDir();
    final names = <String>{_bundledSf2};
    await for (final e in d.list()) {
      final n = e.uri.pathSegments.last;
      if (e is File && n.toLowerCase().endsWith('.sf2')) names.add(n);
    }
    final l = names.toList()..sort();
    l.remove(_bundledSf2);
    return [_bundledSf2, ...l];
  }

  /// いま使っている SoundFont の名前
  static Future<String> currentSoundFont() async {
    final d = await libDir();
    final sel = File('${d.path}/$_selFile');
    if (await sel.exists()) {
      final n = (await sel.readAsString()).trim();
      if (n.startsWith(serverPrefix)) return n;
      if (n == _bundledSf2 || await File('${d.path}/$n').exists()) return n;
    }
    for (final n in await soundFonts()) {
      if (n != _bundledSf2) return n;
    }
    return _bundledSf2;
  }

  static Future<void> selectSoundFont(String name) async {
    final d = await libDir();
    await File('${d.path}/$_selFile').writeAsString(name);
    if (name == _bundledSf2) await ensureSoundFont(force: true);
  }

  /// スマホ内の .sf2 を音色置き場に1つだけコピーして、それを使うようにする
  static Future<void> addSoundFont(String srcPath, String name) async {
    final d = await libDir();
    final safe = name.replaceAll('/', '_');
    final tmp = File('${d.path}/$safe.tmp');
    await File(srcPath).copy(tmp.path);
    await tmp.rename('${d.path}/$safe');
    await selectSoundFont(safe);
  }

  static Future<void> deleteSoundFont(String name) async {
    if (name == _bundledSf2) return;
    final d = await libDir();
    try {
      await File('${d.path}/$name').delete();
    } catch (_) {}
    final sel = File('${d.path}/$_selFile');
    if (await sel.exists() && (await sel.readAsString()).trim() == name) {
      await sel.writeAsString(_bundledSf2);
      await ensureSoundFont(force: true);
    }
  }

  /// MIDI/.MUS の曲か（スマホ内ファイル名で）
  static bool isMidiSrc(Directory pd, String fn) {
    final p = srcFile(pd, _stemOf(fn)).path.toLowerCase();
    return p.endsWith('.mid') || p.endsWith('.mus');
  }

  static const _bundledSf2 = 'GeneralUser-GS.sf2';

  /// 音色ファイル置き場に SoundFont が無ければ、アプリに同梱の GeneralUser GS を置く
  static Future<void> ensureSoundFont({bool force = false}) async {
    final d = await libDir();
    final bundled = File('${d.path}/$_bundledSf2');
    if (await bundled.exists() && await bundled.length() > 1024) return;
    if (!force) {
      // 選んであるもの（または入れたもの）があれば、同梱品は展開しない
      final cur = await currentSoundFont();
      if (cur != _bundledSf2 && await File('${d.path}/$cur').exists()) return;
    }
    final data = await rootBundle.load('assets/$_bundledSf2');
    final tmp = File('${d.path}/$_bundledSf2.tmp');
    await tmp.writeAsBytes(
        data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes), flush: true);
    await tmp.rename('${d.path}/$_bundledSf2');
  }

  static Future<void> addSource(
      Directory pd, String srcPath, String stem) async {
    final d = Directory('${pd.path}/pmdsrc');
    if (!await d.exists()) await d.create(recursive: true);
    await File(srcPath).copy('${d.path}/$stem${_srcExt(srcPath)}');
  }

  // ---- ネイティブ呼び出し(同時に1つだけ) --------------------------
  // pmdmini は同時に1曲しか扱えないので、順番待ちにする。

  static final List<_Job> _queue = [];
  static bool _busy = false;
  // いま聴きたい曲の変換先。順番待ちの先頭に入れる
  static String? _wanted;

  // いま変換している曲の書き出し先（途中から鳴らすのに使う）
  static String? _running;

  // 最後に曲を切り替えた時刻。裏の調査はしばらく待つ
  static DateTime _focused = DateTime.fromMillisecondsSinceEpoch(0);

  static void _abort(bool on) {
    try {
      DynamicLibrary.open('libpmdwav.so')
          .lookupFunction<Void Function(Int32), void Function(int)>(
              'render_abort')(on ? 1 : 0);
    } catch (_) {}
  }

  static Future<T> _serial<T>(Future<T> Function() job,
      {String? key, bool cancellable = false}) {
    final c = Completer<T>();
    final j = _Job(() async {
      try {
        _abort(false);
        if (key != null) {
          try {
            File(key).deleteSync(); // 前の残りを読まないように
          } catch (_) {}
          _running = key;
        }
        c.complete(await job());
      } catch (e, st) {
        c.completeError(e, st);
      } finally {
        _running = null;
      }
    }, () => c.completeError(StateError('cancelled')), key, cancellable);
    if (key != null && key == _wanted) {
      _queue.insert(0, j);
    } else {
      _queue.add(j);
    }
    _pump();
    return c.future;
  }

  static Future<void> _pump() async {
    if (_busy) return;
    _busy = true;
    while (_queue.isNotEmpty) {
      await _queue.removeAt(0).run();
    }
    _busy = false;
  }

  static String _tmpOf(Directory pd, String fn) => '${pd.path}/pmdsrc/$fn.tmp';

  /// 曲を切り替えたときに呼ぶ。[fn] の変換を先頭に回し、飛ばした曲・先読みの順番待ちは取りやめる
  static void focus(Directory? pd, String? fn) {
    _focused = DateTime.now();
    // 裏の調査は、切り替えた曲の邪魔にならないようにすぐ中止する（後でやり直す）
    if (_running?.endsWith('.len.tmp') ?? false) _abort(true);
    _wanted = pd == null || fn == null ? null : _tmpOf(pd, fn);
    final drop =
        _queue.where((j) => j.cancellable && j.key != _wanted).toList();
    for (final j in drop) {
      _queue.remove(j);
      j.cancel();
    }
    final i = _queue.indexWhere((j) => j.key != null && j.key == _wanted);
    if (i > 0) _queue.insert(0, _queue.removeAt(i));
    // 次の曲に変換が要るときは、いま変換中の別の曲を途中で打ち切る
    final r = _running;
    if (r != null && pd != null && fn != null && r != _wanted && !r.endsWith('.len.tmp') &&
        !File('${pd.path}/$fn').existsSync() &&
        !File('${pd.path}/${_stemOf(fn)}.m4a').existsSync() &&
        hasSrc(pd, fn)) {
      final name = r.substring(r.lastIndexOf('/') + 1);
      _jobs.remove(name.substring(0, name.length - 4));
      _abort(true);
    }
  }

  /// 再生用。変換が終わるのを待たず、書き出し始めたら途中から鳴らせる音源を返す。
  /// 変換済みならファイルの場所(path)を返す
  static Future<({String? path, StreamAudioSource? source})> open(
      Directory? pd, String fn) async {
    if (pd == null) return (path: null, source: null);
    var done = false;
    String? result;
    final job = ensureWav(pd, fn, cancellable: true).then((v) {
      done = true;
      return result = v;
    });
    final tmp = _tmpOf(pd, fn);
    while (!done) {
      if (_running == tmp) {
        final len = await _wavLength(tmp);
        if (len != null) {
          return (path: null, source: _GrowingWav(tmp, '${pd.path}/$fn', len, job));
        }
      }
      await Future.any(
          [job, Future<void>.delayed(const Duration(milliseconds: 10))]);
    }
    return (path: result, source: null);
  }

  /// 書き出し中のWAVの見出しから、できあがりの大きさを読む。まだ分からなければ null
  static Future<int?> _wavLength(String path) async {
    try {
      final f = File(path);
      if (await f.length() < 44 + 4096) return null;
      final r = await f.open();
      try {
        final h = await r.read(44);
        final data = h[40] | h[41] << 8 | h[42] << 16 | h[43] << 24;
        return data > 0 ? 44 + data : null;
      } finally {
        await r.close();
      }
    } catch (_) {
      return null;
    }
  }

  /// GBAのROMから、[minSec]秒以上の曲(BGMらしいもの)を1曲ずつ .agb にして outDir に書く。
  /// 返り値は曲数。-1 は対応していないROM（任天堂の標準音源でない）
  static Future<int> scanGba(String romPath, String outDir, {int minSec = 30}) {
    return _serial(() => Isolate.run(() {
          final so = DynamicLibrary.open('libpmdwav.so');
          final fn = so.lookupFunction<_ScanC, _ScanD>('gba_scan');
          final a = romPath.toNativeUtf8();
          final b = outDir.toNativeUtf8();
          try {
            return fn(a, b, minSec);
          } finally {
            calloc.free(a);
            calloc.free(b);
          }
        }));
  }

  /// .nsf か対応しているファミコンのROM(.nes)を、1曲ずつの .nsf にして outDir に書く。
  /// 返り値は曲数。-1 は対応していないROM
  static Future<int> scanNsf(String path, String outDir) {
    return _serial(() => Isolate.run(() {
          final so = DynamicLibrary.open('libpmdwav.so');
          final fn = so.lookupFunction<_ScanC, _ScanD>('nsf_scan');
          final a = path.toNativeUtf8();
          final b = outDir.toNativeUtf8();
          try {
            return fn(a, b, 0);
          } finally {
            calloc.free(a);
            calloc.free(b);
          }
        }));
  }

  /// .nsf の長さ(ループ位置)を先に調べて覚えさせる。再生のときに待たずに済む
  static Future<void> prepareNsf(Directory pd, String fn) async {
    final src = srcFile(pd, _stemOf(fn));
    final path = src.path;
    if (!isNsf(path) || !await src.exists() || await File('$path.len').exists()) return;
    // 変換がなく、曲を切り替えて10秒たつまで待つ（再生を優先する）
    while (_busy || DateTime.now().difference(_focused).inSeconds < 10) {
      await Future<void>.delayed(const Duration(seconds: 1));
    }
    try {
      // key は中止するときの目印
      await _serial(
          () => Isolate.run(() {
                final so = DynamicLibrary.open('libpmdwav.so');
                final fn = so.lookupFunction<Int32 Function(Pointer<Utf8>),
                    int Function(Pointer<Utf8>)>('nsf_prepare');
                final a = path.toNativeUtf8();
                try {
                  return fn(a);
                } finally {
                  calloc.free(a);
                }
              }),
          key: '$path.len.tmp',
          cancellable: true);
    } catch (_) {}
  }

  /// PMDとして読めて、長さがあるか調べる(変換はしない)
  static Future<bool> probe(String pmdPath) async {
    final libPath = (await libDir()).path;
    final kind = _kind(pmdPath);
    final n = await _serial(() => Isolate.run(() {
          final so = DynamicLibrary.open('libpmdwav.so');
          final fn = so.lookupFunction<_ProbeC, _ProbeD>('${kind}_probe');
          final a = pmdPath.toNativeUtf8();
          final b = libPath.toNativeUtf8();
          final title = calloc<Uint8>(256).cast<Utf8>();
          final compo = calloc<Uint8>(256).cast<Utf8>();
          try {
            return fn(a, b, title, compo);
          } finally {
            calloc.free(a);
            calloc.free(b);
            calloc.free(title);
            calloc.free(compo);
          }
        }));
    return n > 0;
  }

  /// PMD → WAV(16bit/ステレオ)。成功したら null、失敗したら理由を返す。
  static Future<String?> toWav(
    String pmdPath,
    String wavPath, {
    int loops = 2,
    int fadeSec = 4,
    int rate = 44100,
    bool cancellable = false,
  }) async {
    final libPath = (await libDir()).path;
    final kind = _kind(pmdPath);
    if (kind == 'mid' || kind == 'mus') {
      try {
        await ensureSoundFont();
      } catch (_) {
        return 'MIDI用の音色（SoundFont）を用意できませんでした';
      }
    }
    final code = await _serial(() => Isolate.run(() {
          final so = DynamicLibrary.open('libpmdwav.so');
          final fn = so.lookupFunction<_ToWavC, _ToWavD>('${kind}_to_wav');
          final a = pmdPath.toNativeUtf8();
          final b = libPath.toNativeUtf8();
          final c = wavPath.toNativeUtf8();
          final title = calloc<Uint8>(256).cast<Utf8>();
          final compo = calloc<Uint8>(256).cast<Utf8>();
          try {
            return fn(a, b, c, rate, loops, fadeSec, title, compo);
          } finally {
            calloc.free(a);
            calloc.free(b);
            calloc.free(c);
            calloc.free(title);
            calloc.free(compo);
          }
        }), key: wavPath, cancellable: cancellable);
    if (code == 0) return null;
    if (code == 1) return 'PMDとして読めませんでした';
    if (code == 2) return 'WAVを書き出せませんでした';
    if (code == 3) return 'MIDI用の音色（SoundFont）が読めませんでした';
    return '変換に失敗しました($code)';
  }

  // ---- 必要なときだけWAVを作る -------------------------------------

  static final Map<String, Future<String?>> _jobs = {};

  /// スマホ内ファイル置き場に、fn(=〇〇.wav)があればそのパスを返す。
  /// 無くてPMD本体があれば、WAVを作ってから返す。どちらも無ければ null。
  /// [cancellable] は再生・先読み用。曲を切り替えたら順番待ちから外してよい
  static Future<String?> ensureWav(Directory? pd, String fn,
      {bool cancellable = false}) async {
    if (pd == null) return null;
    final wav = File('${pd.path}/$fn');
    try {
      if (await wav.exists()) {
        try {
          await wav.setLastModified(DateTime.now());
        } catch (_) {}
        return wav.path;
      }
      final src = srcFile(pd, _stemOf(fn));
      if (!await src.exists()) return null;
      final m4a = File('${pd.path}/${_stemOf(fn)}.m4a');
      if (fn != '${_stemOf(fn)}.m4a' && await m4a.exists()) {
        onRenamed?.call(fn, '${_stemOf(fn)}.m4a');
        return m4a.path;
      }
      final running = _jobs[fn];
      if (running != null) return await running;
      final job = _render(pd, fn, src, wav, cancellable);
      _jobs[fn] = job;
      try {
        return await job;
      } finally {
        if (identical(_jobs[fn], job)) _jobs.remove(fn);
      }
    } catch (_) {
      return null;
    }
  }

  /// 頭の無音を詰める変換（v66〜）で作った曲の目印
  static File _trimMark(Directory pd, String stem) => File('${pd.path}/pmdsrc/$stem.t66');
  static bool trimDone(Directory pd, String stem) => _trimMark(pd, stem).existsSync();

  static Future<String?> _render(
      Directory pd, String fn, File src, File wav, bool cancellable) async {
    final r = await _render0(pd, fn, src, wav, cancellable);
    final low = src.path.toLowerCase();
    if (r != null && (low.endsWith('.mid') || low.endsWith('.midi') || low.endsWith('.mus'))) {
      try {
        await _trimMark(pd, _stemOf(fn)).writeAsString('1');
      } catch (_) {}
    }
    return r;
  }

  static Future<String?> _render0(
      Directory pd, String fn, File src, File wav, bool cancellable) async {
    // サーバーの SoundFont を選んでいる .mid は、サーバーで音にして AAC で受け取る
    if (_isMid(src.path)) {
      final m4a = await _serverRender(pd, fn, src);
      if (m4a != null) return m4a;
      // サーバーに届かないときは、スマホ内の音色で鳴らす
    }
    // 途中のファイルは、掃除の対象にならない pmdsrc の中に書く
    final tmp = _tmpOf(pd, fn);
    final err = await toWav(src.path, tmp, cancellable: cancellable);
    if (err != null) {
      try {
        if (_running != tmp) await File(tmp).delete();
      } catch (_) {}
      return null;
    }
    await File(tmp).rename(wav.path);
    return wav.path;
  }

  static Future<String?> _serverRender(Directory pd, String fn, File src) async {
    final base = serverBase;
    if (base == null) return null;
    final cur = await currentSoundFont();
    if (!cur.startsWith(serverPrefix)) return null;
    final stem = _stemOf(fn);
    final dst = File('${pd.path}/$stem.m4a');
    final part = File('${pd.path}/pmdsrc/$stem.m4a.part');
    try {
      final u = Uri.parse(base).replace(
          path: '/music/api/midi_render',
          queryParameters: {'sf': cur.substring(serverPrefix.length)});
      final req = http.Request('POST', u)
        ..headers['Content-Type'] = 'application/octet-stream'
        ..bodyBytes = await src.readAsBytes();
      final c = GateClient();
      try {
        final res = await c.send(req).timeout(const Duration(seconds: 15 * 60));
        if (res.statusCode != 200) {
          await res.stream.drain<void>();
          return null;
        }
        final sink = part.openWrite();
        try {
          await sink.addStream(res.stream.timeout(const Duration(minutes: 3)));
        } finally {
          await sink.close();
        }
      } finally {
        c.close();
      }
      if (await part.length() < 1024) {
        await part.delete();
        return null;
      }
      await part.rename(dst.path);
      try {
        final w = File('${pd.path}/$stem.wav');
        if (await w.exists()) await w.delete();
      } catch (_) {}
      if (fn != '$stem.m4a') onRenamed?.call(fn, '$stem.m4a');
      return dst.path;
    } catch (_) {
      try {
        if (await part.exists()) await part.delete();
      } catch (_) {}
      return null;
    }
  }

  /// PMD由来のWAVだけ消す(PMD本体があるので、また作れる)
  static Future<void> dropWav(Directory? pd, String fn) async {
    if (pd == null || !hasSrc(pd, fn)) return;
    if (!fn.toLowerCase().endsWith('.wav')) return; // AAC にして残したものは消さない
    try {
      await File('${pd.path}/$fn').delete();
    } catch (_) {}
  }

  /// PMD由来のWAVを、新しい順に max 個だけ残す(keepFn は必ず残す)
  static Future<void> trim(Directory? pd, String keepFn, {int max = 5}) async {
    if (pd == null) return;
    try {
      final files = <File>[];
      await for (final e in pd.list()) {
        if (e is! File) continue;
        final name = e.uri.pathSegments.last;
        if (name == keepFn) continue;
        if (!name.toLowerCase().endsWith('.wav')) continue; // AAC にして残したものは消さない
        if (!srcFile(pd, _stemOf(name)).existsSync()) continue;
        files.add(e);
      }
      if (files.length < max) return;
      final times = <String, DateTime>{};
      for (final f in files) {
        times[f.path] = f.lastModifiedSync();
      }
      files.sort((a, b) => times[b.path]!.compareTo(times[a.path]!));
      for (final f in files.skip(max - 1)) {
        try {
          await f.delete();
        } catch (_) {}
      }
    } catch (_) {}
  }
}

/// 書き出している途中のWAVを、できた分から再生側に渡す
// ignore: experimental_member_use
class _GrowingWav extends StreamAudioSource {
  _GrowingWav(this.tmp, this.wav, this.length, Future<String?> job) {
    job.then((v) {
      ok = v != null;
      done = true;
    });
  }

  final String tmp, wav;
  final int length;
  bool done = false, ok = false;

  @override
  Future<StreamAudioResponse> request([int? start, int? end]) async {
    final s = start ?? 0;
    final e = end ?? length;
    return StreamAudioResponse(
      sourceLength: length,
      contentLength: e - s,
      offset: s,
      stream: _read(s, e),
      contentType: 'audio/wav',
    );
  }

  Stream<List<int>> _read(int start, int end) async* {
    RandomAccessFile f;
    try {
      f = await File(tmp).open(); // 名前が変わっても、開いたままで読み続けられる
    } catch (_) {
      f = await File(wav).open();
    }
    try {
      var pos = start;
      while (pos < end) {
        final finished = done; // 大きさを見る前に覚える
        final have = await f.length();
        if (pos < have) {
          await f.setPosition(pos);
          final b = await f.read(min(65536, min(end, have) - pos));
          if (b.isEmpty) break;
          pos += b.length;
          yield b;
        } else if (finished) {
          if (!ok) break;
          final n = min(65536, end - pos); // 足りない分は無音
          pos += n;
          yield Uint8List(n);
        } else {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
      }
    } finally {
      await f.close();
    }
  }
}

class _Job {
  _Job(this.run, this.cancel, this.key, this.cancellable);
  final Future<void> Function() run;
  final void Function() cancel;
  final String? key;
  final bool cancellable;
}
