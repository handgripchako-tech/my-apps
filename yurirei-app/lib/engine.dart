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

class Line {
  final String name;
  final String text;
  final int voice;
  final int pos;
  final bool append;
  const Line(this.name, this.text, this.voice, this.pos, {this.append = false});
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
  final List<int> temp = List<int>.filled(16, 0);
  final Map<int, _Sub> _subKind = {};

  int bg = 0;
  final List<int> sprites = List<int>.filled(5, 0);
  int bgm = 0;
  int seRequest = 0;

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

  int _v(int x) => vars[x] ?? 0;
  int _t(int x) => temp[x & 15];
  void _st(int x, int v) => temp[x & 15] = v;

  void _expr(int op, List<int> a) {
    final hi = op >> 8;
    final oper = hi >> 4;
    final mode = hi & 0xF;
    if (oper == 0xF) {
      _st(a[0], _t(a[1]));
      return;
    }
    final r = a[0], x = a[1], y = a[2];
    final second = switch (mode & 3) { 1 => _t(y), 2 => _v(y), _ => y };
    if (oper == 1) {
      if (mode & 8 != 0) {
        vars[x] = second;
      } else {
        _st(x, second);
      }
      _st(r, second);
      return;
    }
    final first = (mode & 8) != 0 ? _v(x) : _t(x);
    final res = switch (oper) {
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
      0xE => second == 0 ? 0 : first % second,
      _ => 0,
    };
    _st(r, res);
  }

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
        var slot = p[1];
        if (slot < 1 || slot > 5) slot = 3;
        sprites[slot - 1] = p[0];
      case _Sub.layout:
        for (var i = 0; i < 5; i++) {
          sprites[i] = p[i];
        }
      case _Sub.clear:
        for (var i = 0; i < 5; i++) {
          sprites[i] = 0;
        }
      case _Sub.unknown:
        break;
    }
  }

  /// 次に止まるところ（Line / ChoiceReq / SceneEnd）まで進める
  Object step() {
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
          return Line(cleanText(gsc.str(a[4])), cleanText(gsc.str(a[5])), a[1], ins.pos);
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
          if (temp[0] == 0) _jump(a[0]);
        case 0x10:
          return SceneEnd(vars[7971]);
        case 0xC8:
          _sub(a);
        case 0x0F:
          if (a[0] == 111) bg = a[2];
        case 0x14:
          bg = a[0];
        case 0x3C:
          bgm = a[0];
        case 0x3E:
          seRequest = a[0];
        default:
          break;
      }
    }
    return SceneEnd(vars[7971]);
  }
}

/// 立ち絵番号 → (アーカイブ名, ファイル名)
(String, String)? spriteFile(int id) {
  if (id <= 0) return null;
  final arc = id >= 20000 ? 'grpo_bu2' : (id >= 10000 ? 'grpo_bu1' : 'grpo_bu0');
  return (arc, '${(id % 10000).toString().padLeft(4, '0')}.wcg');
}

String num4(int v) => v.toString().padLeft(4, '0');
