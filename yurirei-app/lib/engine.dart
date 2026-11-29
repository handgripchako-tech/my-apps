// 台本を動かす部分。台詞・選択肢で止まり、背景・立ち絵・BGM・効果音の状態を持つ。
// 台本の中の立ち絵サブルーチン（0xC8 で呼ぶもの）は中身を実行せず、種類を見分けて結果だけ反映する。
import 'gsc.dart';
import 'xfl.dart';

class Game {
  final String dir;
  final Xfl scr;
  final Map<String, Xfl?> _arc = {};
  final Map<String, Gsc> _gsc = {};

  Game._(this.dir, this.scr);

  static Game open(String dir) => Game._(dir, Xfl.open('$dir/scr.xfl'));

  Xfl? arc(String name) {
    if (_arc.containsKey(name)) return _arc[name];
    Xfl? x;
    try {
      x = Xfl.open('$dir/$name.xfl');
    } catch (_) {
      x = null;
    }
    _arc[name] = x;
    return x;
  }

  Gsc? script(int no) {
    final name = '${no.toString().padLeft(4, '0')}.gsc';
    final c = _gsc[name];
    if (c != null) return c;
    final d = scr.read(name);
    if (d == null) return null;
    final g = Gsc.parse(name, d);
    _gsc[name] = g;
    return g;
  }

  /// 本編のシーン（1000〜3999 で台詞があるもの）
  List<int> sceneNumbers() {
    final out = <int>[];
    for (final n in scr.entries.keys) {
      if (!n.endsWith('.gsc')) continue;
      final v = int.tryParse(n.substring(0, n.length - 4));
      if (v == null || v < 1000 || v >= 4000) continue;
      out.add(v);
    }
    out.sort();
    return out;
  }
}

/// 一時停止: frames コマ待つ（背景の切り替えが続くとき・0x0D）、voice=true ならボイスが終わるまで（0x45）
class BgHold {
  final int frames;
  final bool voice;
  const BgHold(this.frames, {this.voice = false});
}

class Line {
  final String name;
  final String text;
  final int voice;
  final int pos;
  final bool append;
  /// 色付きの文（台本の ^c8、ケータイのメール文）
  final bool color;
  const Line(this.name, this.text, this.voice, this.pos, {this.append = false, this.color = false});
}

class ChoiceReq {
  final String prompt;
  final List<String> options;
  final List<int> labels;
  const ChoiceReq(this.prompt, this.options, this.labels);
}

class SceneEnd {
  final int? next;
  const SceneEnd(this.next);
}

enum _Sub { show1, layout, clear, unknown }

class Engine {
  final Game game;
  late Gsc gsc;
  int scene = 0;
  int ip = 0;
  final Map<int, int> vars = {};
  final Map<int, int> temp = {};
  final Map<int, _Sub> _subKind = {};

  int bg = 0;
  final List<int> sprites = List<int>.filled(5, 0);
  /// 層 10 の重ね絵（grpo、視点切り替えの印 9001〜9016 など。0 = なし）
  int overlay = 0;
  int bgm = 0;
  int seRequest = 0;
  /// 台詞なしで鳴らすボイス（0x42、演出の途中）
  int voiceRequest = 0;

  /// 次の画面更新の切り替え時間（コマ数、0x1C や立ち絵の引数から。0 = すぐ）
  int fxFrames = 0;
  /// 背景切り替えの演出（0 = なし / 1 = 直接クロスフェード / 2 = 黒を挟む / 3 = 白を挟む）
  int bgFx = 0;
  int bgFrames = 0;
  /// ワイプのマスク番号（grps.xfl の efNN.msk、0 = なし）。0x0F 111 の演出の絶対値、または 0x1C の種類（11〜）
  int bgMask = 0;
  int fxMask = 0;

  Engine(this.game);

  bool load(int no, {int pos = 0}) {
    final g = game.script(no);
    if (g == null) return false;
    gsc = g;
    scene = no;
    ip = g.index[pos] ?? 0;
    vars.remove(7971);
    _subKind.clear();
    return true;
  }

  Map<String, dynamic> snapshot(int pos) => {
        'scene': scene,
        'pos': pos,
        'bg': bg,
        'sprites': sprites.toList(),
        'bgm': bgm,
        'vars': vars.map((k, v) => MapEntry(k.toString(), v)),
      };

  bool restore(Map<String, dynamic> s) {
    vars
      ..clear()
      ..addAll(((s['vars'] as Map?) ?? {})
          .map((k, v) => MapEntry(int.parse(k.toString()), (v as num).toInt())));
    if (!load((s['scene'] as num).toInt(), pos: (s['pos'] as num).toInt())) return false;
    bg = (s['bg'] as num?)?.toInt() ?? 0;
    final sp = (s['sprites'] as List?) ?? const [];
    for (var i = 0; i < 5; i++) {
      sprites[i] = i < sp.length ? (sp[i] as num).toInt() : 0;
    }
    bgm = (s['bgm'] as num?)?.toInt() ?? 0;
    return true;
  }

  void choose(ChoiceReq c, int i) {
    if (i < 0 || i >= c.labels.length) return;
    _jump(c.labels[i]);
  }

  void _jump(int pos) {
    final i = gsc.index[pos];
    ip = i ?? gsc.code.length;
  }

  int _t(int x) => temp[x] ?? 0;

  void _expr(int op, List<int> a) => exprOp(op, a, vars, temp);

  _Sub _kindOf(int target) {
    final k = _subKind[target];
    if (k != null) return k;
    final i = gsc.index[target];
    var kind = _Sub.unknown;
    if (i != null && i + 3 <= gsc.code.length) {
      final o0 = gsc.code[i].op, o1 = gsc.code[i + 1].op, o2 = gsc.code[i + 2].op;
      if (o0 == 0xD800 && o1 == 0x1900) {
        kind = _Sub.show1;
      } else if (o0 == 0x1A00 && o1 == 0xF100 && o2 == 0x1A00) {
        kind = _Sub.layout;
      } else if (o0 == 0x1A00 && o1 == 0xF100 && o2 == 0x4800) {
        kind = _Sub.clear;
      }
    }
    _subKind[target] = kind;
    return kind;
  }

  void _sub(List<int> a) {
    final p = a.sublist(1);
    switch (_kindOf(a[0])) {
      case _Sub.show1:
        // [番号, 位置, 演出, コマ数, コマ数]
        if (p.length > 3 && p[2] != 0 && p[3] < 65536 && p[3] > fxFrames) fxFrames = p[3];
        var slot = p[1];
        if (slot < 1 || slot > 5) slot = 3;
        sprites[slot - 1] = p[0];
      case _Sub.layout:
        for (var i = 0; i < 5; i++) {
          sprites[i] = p[i];
        }
      case _Sub.clear:
        // [位置(0=全部), 演出, コマ数, コマ数]
        if (p.length > 2 && p[1] != 0 && p[2] < 65536 && p[2] > fxFrames) fxFrames = p[2];
        // 引数 0 = 全部、1〜5 = その位置だけ消す
        final k = p.isEmpty ? 0 : p[0];
        for (var i = 0; i < 5; i++) {
          if (k < 1 || k > 5 || k == i + 1) sprites[i] = 0;
        }
      case _Sub.unknown:
        break;
    }
  }

  /// 次に止まるところ（Line / ChoiceReq / SceneEnd）まで進める
  Object step() {
    var bgDone = false;
    for (var guard = 0; guard < 200000; guard++) {
      if (ip >= gsc.code.length) return SceneEnd(vars[7971]);
      final ins = gsc.code[ip++];
      final a = ins.a;
      final op = ins.op;
      if (op >= 0x1000) {
        _expr(op, a);
        continue;
      }
      switch (op) {
        case 0x51:
          final raw = gsc.str(a[5]);
          return Line(cleanText(gsc.str(a[4])), cleanText(raw), a[1], ins.pos, color: raw.contains('^c'));
        case 0x52:
          return Line('', cleanText(gsc.str(a[4])), 0, ins.pos, append: true);
        case 0x0E:
          final n = a[0].clamp(0, 5);
          return ChoiceReq(
            cleanText(gsc.str(a[1])),
            [for (var i = 0; i < n; i++) cleanText(gsc.str(a[7 + i]))],
            [for (var i = 0; i < n; i++) a[2 + i]],
          );
        case 0x05:
          _jump(a[0]);
        case 0x03:
          if (_t(0) == 0) _jump(a[0]);
        case 0xCA:
          for (var k = a[0]; k <= a[1]; k++) {
            vars[k] = a[2];
          }
        case 0x10:
          return SceneEnd(vars[7971]);
        case 0xC8:
          _sub(a);
        case 0x0F:
          if (a[0] == 111 && bgDone) {
            // 背景の切り替えが続く（例: 場面の頭の 白888 → 校舎1031 → 屋上1181）。
            // 原作は1枚ずつ切り替えを見せるので、ここで一度止めて前の絵を見せる
            ip--;
            return BgHold((bgFrames > 0 ? bgFrames : 24) + 6);
          }
          if (a[0] == 111) {
            bgDone = true;
            // 背景の切り替え（台本 0111）: [111, ?, 背景, 演出, コマ数, 白?, BGM, 待ち, 消す層]
            // 演出 >0 = 黒（白）を挟む、<0 = 直接クロスフェード、0 = すぐ。立ち絵の層 11〜15 も消す。
            bg = a[2];
            final e = _i16(a[3]);
            bgFrames = a[4] < 65536 ? a[4] : 0;
            bgFx = e == 0 ? 0 : (e < 0 ? 1 : (a[5] != 0 ? 3 : 2));
            bgMask = e.abs() >= 11 && e.abs() < 100 ? e.abs() : 0;
            if (a.length > 6 && a[6] > 0 && a[6] < 65536) bgm = a[6];
            for (var i = 0; i < 5; i++) {
              sprites[i] = 0;
            }
          }
        case 0x14:
          bg = a[0];
          bgFx = 1;
          bgFrames = 0;
        case 0x1C:
          // 0x1A〜0x1C の間の変化を [種類, コマ数, コマ数] で見せる
          if (a.length >= 3 && a[1] < 65536 && a[2] < 65536) {
            final t = a[1] > a[2] ? a[1] : a[2];
            if (a[0] != 0 && t > fxFrames) fxFrames = t;
            if (a[0] >= 11 && a[0] < 100) fxMask = a[0];
          }
        case 0x3C:
          bgm = a[0];
        case 0x3E:
          seRequest = a[0];
        case 0x1E:
          // 絵を層に直接置く [層, 絵, x, y, ...]。変数で渡す形はサブルーチン側（_sub）で扱う
          if (a.length >= 2 && a[1] < 65536 && a[0] < 65536) {
            if (a[0] == 10) {
              overlay = a[1];
            } else if (a[0] >= 11 && a[0] <= 15) {
              sprites[a[0] - 11] = a[1];
            }
          }
        case 0x24:
          // 層を消す [層, ?]（0 = 立ち絵と重ね絵を全部）
          if (a.isNotEmpty && a[0] < 65536) {
            if (a[0] == 0) {
              overlay = 0;
              for (var i = 0; i < 5; i++) {
                sprites[i] = 0;
              }
            } else if (a[0] == 10) {
              overlay = 0;
            } else if (a[0] >= 11 && a[0] <= 15) {
              sprites[a[0] - 11] = 0;
            }
          }
        case 0x44:
          // 演出を見せる間（視点切り替えの印など）
          return const BgHold(70);
        case 0x0D:
          // n コマ待つ
          if (a.isNotEmpty && a[0] > 0 && a[0] < 600) return BgHold(a[0]);
        case 0x42:
          if (a.isNotEmpty && a[0] > 0) voiceRequest = a[0];
        case 0x45:
          // 0x42 のボイスが終わるまで待つ
          return const BgHold(0, voice: true);
        default:
          break;
      }
    }
    return SceneEnd(vars[7971]);
  }
}

int _i16(int x) => (x >= 0x8000 && x < 0x10000) ? x - 0x10000 : x;

/// 立ち絵番号 → (アーカイブ名, ファイル名)
(String, String)? spriteFile(int id) {
  if (id <= 0) return null;
  final arc = id >= 20000 ? 'grpo_bu2' : (id >= 10000 ? 'grpo_bu1' : 'grpo_bu0');
  return (arc, '${(id % 10000).toString().padLeft(4, '0')}.wcg');
}

String num4(int v) => v.toString().padLeft(4, '0');

int _opnd(int kind, int x, bool ind, Map<int, int> vars, Map<int, int> temp) {
  if (kind == 0) return x;
  if (kind == 1) return temp[x] ?? 0;
  if (ind) return vars[vars[x] ?? 0] ?? 0;
  return vars[x] ?? 0;
}

/// 式の命令（0x1000 以上）。上位バイト = 演算(上4bit) と 種類(下4bit: 第1・第2引数が 0定数/1一時/2変数)。
/// 下位バイト 0x10 = 第1引数（代入先）が間接、0x01 = 第2引数が間接。
void exprOp(int op, List<int> a, Map<int, int> vars, Map<int, int> temp) {
  final hi = op >> 8;
  final oper = hi >> 4;
  final mode = hi & 0xF;
  final lo = op & 0xFF;
  if (oper == 0xF) {
    temp[a[0]] = temp[a[1]] ?? 0;
    return;
  }
  if (a.length < 3) return;
  final r = a[0], x = a[1], y = a[2];
  final k1 = mode >> 2, k2 = mode & 3;
  final second = _opnd(k2, y, lo & 1 != 0, vars, temp);
  if (oper == 1) {
    if (k1 == 2) {
      vars[lo & 0x10 != 0 ? (vars[x] ?? 0) : x] = second;
    } else {
      temp[x] = second;
    }
    temp[r] = second;
    return;
  }
  final first = _opnd(k1, x, lo & 0x10 != 0, vars, temp);
  temp[r] = switch (oper) {
    2 => (first != 0 || second != 0) ? 1 : 0,
    3 => (first != 0 && second != 0) ? 1 : 0,
    4 => first == second ? 1 : 0,
    5 => first >= second ? 1 : 0,
    6 => first > second ? 1 : 0,
    7 => first <= second ? 1 : 0,
    8 => first < second ? 1 : 0,
    9 => first != second ? 1 : 0,
    0xA => first + second,
    0xB => first - second,
    0xC => first * second,
    0xD => second == 0 ? 0 : first ~/ second,
    0xE => second == 0 ? 0 : first.remainder(second),
    _ => 0,
  };
}

/// 式・ジャンプ・0xCA だけを実行する（カレンダーや開始設定の計算用）。戻り値は止まった命令番号。
int runCalc(Gsc g, int ip, Map<int, int> vars, Map<int, int> temp) {
  for (var guard = 0; guard < 200000 && ip < g.code.length; guard++) {
    final ins = g.code[ip++];
    final a = ins.a;
    final op = ins.op;
    if (op >= 0x1000) {
      exprOp(op, a, vars, temp);
      continue;
    }
    switch (op) {
      case 0x05:
        ip = g.index[a[0]] ?? g.code.length;
      case 0x03:
        if ((temp[0] ?? 0) == 0) ip = g.index[a[0]] ?? g.code.length;
      case 0xCA:
        for (var k = a[0]; k <= a[1]; k++) {
          vars[k] = a[2];
        }
      case 0x10:
        return ip;
      default:
        break;
    }
  }
  return ip;
}

class CalScene {
  final int scene;
  final bool isNew;
  const CalScene(this.scene, this.isNew);
}

class CalDay {
  final int month;
  final int day;
  /// カレンダーのマス番号（十の位=週 0〜5、一の位=曜日 月1〜日7）
  final int cell;
  final List<CalScene> scenes;
  const CalDay(this.month, this.day, this.cell, this.scenes);
}

class CalMonth {
  final int month;
  final List<CalDay> days;
  /// マス番号 → 絵の番号（grpo_sys2）。0 は何も描かない
  final Map<int, int> cells;
  const CalMonth(this.month, this.days, this.cells);
  bool get anyNew => days.any((d) => d.scenes.any((s) => s.isNew));
}

/// その月（4〜11）の、今選べるシーンがある日を返す。月の台本 06xx を日ごとに実行して求める。
/// 日付はカレンダーのマス（変数 4111〜4167、十の位=週、一の位=曜日 月1〜日7）から出す。
/// マスの変数の値は、そのまま grpo_sys2 の絵の番号になる（原作の 0520 と同じ）。
CalMonth calendarMonth(Game game, Map<int, int> globals, int month) {
  final g = game.script(600 + month - 3);
  if (g == null) return CalMonth(month, const [], const {});
  final vars = Map<int, int>.of(globals);
  final temp = <int, int>{};
  vars[4104] = 1;
  final first = DateTime(2012, month, 1).weekday;
  final out = <CalDay>[];
  var ip = 0;
  final seen = <int>{};
  while (ip < g.code.length && seen.add(ip)) {
    final before = [for (var k = 4111; k <= 4167; k++) vars[k] ?? 0];
    ip = runCalc(g, ip, vars, temp);
    final n = (vars[4200] ?? 0).clamp(0, 7);
    var cell = 0;
    for (var k = 4111; k <= 4167; k++) {
      if ((vars[k] ?? 0) != before[k - 4111]) {
        cell = k - 4110;
        break;
      }
    }
    if (n == 0 || cell == 0) continue;
    final day = (cell ~/ 10) * 7 + cell % 10 - (first - 1);
    final list = <CalScene>[];
    for (var i = 0; i < n; i++) {
      final sc = vars[4201 + 2 * i] ?? 0;
      if (sc >= 1000) list.add(CalScene(sc, (vars[4202 + 2 * i] ?? 0) != 0));
    }
    if (list.isNotEmpty) out.add(CalDay(month, day, cell, list));
  }
  final cells = <int, int>{};
  for (var k = 4111; k <= 4167; k++) {
    final v = vars[k] ?? 0;
    if (v > 0) cells[k - 4110] = v;
  }
  return CalMonth(month, out, cells);
}

/// 日付の絵の番号（grpo_sys1 の 24xx）。原作の 0530 を、月(7985)とマスの層番号(4100)を入れて実行する
int dateImage(Game game, int month, int cell) {
  final g = game.script(530);
  if (g == null) return 0;
  final vars = <int, int>{7985: month, 4100: 21 + (cell ~/ 10) * 7 + (cell % 10) - 1};
  runCalc(g, 0, vars, <int, int>{});
  return vars[4103] ?? 0;
}

/// 「６月から開始」の設定（台本 0590 の変数設定だけ実行）
void applyJuneStart(Game game, Map<int, int> globals) {
  final g = game.script(590);
  if (g == null) return;
  runCalc(g, 0, globals, <int, int>{});
}
