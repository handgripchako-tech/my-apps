import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

/// 道路データ（assets/graph.bin）と、最短（最速）経路の計算
class Graph {
  Graph._(this.n, this.lat, this.lng, this.off, this.to, this.cost, this.nameId, this.names);

  final int n;
  final Int32List lat, lng, off, to; // lat/lng は 度×1e6
  final Uint16List cost; // 0.1秒単位
  final Uint16List? nameId; // 辺ごとの道路名の番号（0=なし）
  final List<String> names; // names[番号-1] が道路名

  late final int minLat, maxLat, minLng, maxLng;

  static Graph parse(Uint8List src) {
    final b = Uint8List.fromList(src); // 先頭から始まる新しい領域にして、型付き配列の位置ずれを防ぐ
    if (b.length < 12 || b[0] != 0x4E || b[1] != 0x41 || b[2] != 0x56 || b[3] != 0x47) {
      throw const FormatException('道路データの形式が違います');
    }
    final bd = ByteData.view(b.buffer);
    final n = bd.getInt32(4, Endian.little);
    final e = bd.getInt32(8, Endian.little);
    var p = 12;
    Int32List take(int len) {
      final v = b.buffer.asInt32List(p, len);
      p += len * 4;
      return v;
    }

    final lat = take(n), lng = take(n), off = take(n + 1), to = take(e);
    final cost = b.buffer.asUint16List(p, e);
    p += e * 2;
    Uint16List? nid;
    final names = <String>[];
    try {
      if (b.length >= p + e * 2 + 4) {
        nid = b.buffer.asUint16List(p, e);
        p += e * 2;
        final k = bd.getInt32(p, Endian.little);
        p += 4;
        for (var i = 0; i < k; i++) {
          final len = bd.getUint16(p, Endian.little);
          p += 2;
          names.add(utf8.decode(b.sublist(p, p + len)));
          p += len;
        }
      }
    } catch (_) {
      nid = null;
      names.clear();
    }
    final g = Graph._(n, lat, lng, off, to, cost, nid, names);
    var a = 1 << 30, c = -(1 << 30), d = 1 << 30, f = -(1 << 30);
    for (var i = 0; i < n; i++) {
      if (lat[i] < a) a = lat[i];
      if (lat[i] > c) c = lat[i];
      if (lng[i] < d) d = lng[i];
      if (lng[i] > f) f = lng[i];
    }
    g.minLat = a;
    g.maxLat = c;
    g.minLng = d;
    g.maxLng = f;
    return g;
  }

  /// 微小度（度×1e6）同士の距離(m)。近距離なら十分な精度
  static double distMicro(int la1, int ln1, int la2, int ln2) {
    final dy = (la2 - la1) * 0.11132;
    final dx = (ln2 - ln1) * 0.11132 * math.cos(la1 * 1e-6 * math.pi / 180);
    return math.sqrt(dx * dx + dy * dy);
  }

  /// 一番近い道の点。道が1つもなければ -1
  int nearest(double la, double ln) {
    final a = (la * 1e6).round(), o = (ln * 1e6).round();
    var best = -1;
    var bd = double.infinity;
    final k = math.cos(la * math.pi / 180);
    for (var i = 0; i < n; i++) {
      if (off[i + 1] == off[i]) continue; // 出ていける道がない点は避ける
      final dy = (lat[i] - a).toDouble();
      final dx = (lng[i] - o) * k;
      final d = dx * dx + dy * dy;
      if (d < bd) {
        bd = d;
        best = i;
      }
    }
    return best;
  }

  late final Int32List _src = () {
    final r = Int32List(to.length);
    for (var u = 0; u < n; u++) {
      for (var e = off[u]; e < off[u + 1]; e++) {
        r[e] = u;
      }
    }
    return r;
  }();

  /// 交差点で曲がる時の追加時間(0.1秒)。左側通行：右折は左折より重い。Uターンはかなり重い
  int _turnPen(int e, int f) {
    final u = _src[e], v = to[e], w = to[f];
    if (off[v + 1] - off[v] < 3) return 0; // 交差点でなければ（ただのカーブ）加えない
    final k = math.cos(lat[v] * 1e-6 * math.pi / 180);
    final ax = (lng[v] - lng[u]) * k, ay = (lat[v] - lat[u]).toDouble();
    final bx = (lng[w] - lng[v]) * k, by = (lat[w] - lat[v]).toDouble();
    final la = math.sqrt(ax * ax + ay * ay), lb = math.sqrt(bx * bx + by * by);
    if (la == 0 || lb == 0) return 0;
    final cosA = ((ax * bx + ay * by) / (la * lb)).clamp(-1.0, 1.0);
    final ang = math.acos(cosA) * 180 / math.pi; // 曲がる角度
    if (ang < 30) return 0;
    final right = (ax * by - ay * bx) < 0; // 外積が負なら右へ曲がる
    if (ang > 150) return 900; // Uターン
    if (ang < 60) return 50;
    return right ? 300 : 200;
  }

  /// 点u→vの進行方向（度、北=0、時計回り）
  double _bear(int u, int v) {
    final k = math.cos(lat[u] * 1e-6 * math.pi / 180);
    final dx = (lng[v] - lng[u]) * k, dy = (lat[v] - lat[u]).toDouble();
    return (math.atan2(dx, dy) * 180 / math.pi + 360) % 360;
  }

  static double _angDiff(double a, double b) {
    final d = (a - b).abs() % 360;
    return d > 180 ? 360 - d : d;
  }

  /// 現在地と進行方向から、出発の候補（道の辺と最初の追加時間）を作る。
  /// 進行方向と逆向きの道や、後ろにある点から出る道は、Uターンが必要なので大きく不利にする。
  List<(int, int)> startStates(double la, double ln, double? heading) {
    final a = (la * 1e6).round(), o = (ln * 1e6).round();
    final near = <(double, int)>[];
    for (var i = 0; i < n; i++) {
      if (off[i + 1] == off[i]) continue;
      final d = distMicro(a, o, lat[i], lng[i]);
      if (d < 120) near.add((d, i));
    }
    near.sort((x, y) => x.$1.compareTo(y.$1));
    final out = <(int, int)>[];
    for (final (d, u) in near.take(10)) {
      var behind = 0;
      if (heading != null && d > 12) {
        final k = math.cos(la * math.pi / 180);
        final bx = (lng[u] - o) * k, by = (lat[u] - a).toDouble();
        final toNode = (math.atan2(bx, by) * 180 / math.pi + 360) % 360;
        if (_angDiff(toNode, heading) > 100) behind = 600; // 点が後ろ側
      }
      for (var e = off[u]; e < off[u + 1]; e++) {
        var c = (d / 8.0 * 10).round() + behind; // 8m/sで点まで進む時間（0.1秒）
        if (heading != null && _angDiff(_bear(u, to[e]), heading) > 100) c += 900; // 逆向き
        out.add((e, c));
      }
    }
    return out;
  }

  /// A*（曲がる回数が多いと遅くなる扱い）。出発候補は startStates。点の番号の並びを返す。つながっていなければ null
  List<int>? routeFrom(List<(int, int)> starts, int t) {
    if (t < 0 || starts.isEmpty) return null;
    final m = to.length;
    final g = Int32List(m)..fillRange(0, m, 0x7fffffff);
    final prev = Int32List(m)..fillRange(0, m, -1);
    final closed = Uint8List(m);
    final heap = _Heap();
    double h(int v) => distMicro(lat[v], lng[v], lat[t], lng[t]) * 0.45; // 時速80kmで走れた場合の下限
    for (final (e, c0) in starts) {
      final c = cost[e] + c0;
      if (c < g[e]) {
        g[e] = c;
        heap.push(c + h(to[e]).round(), e);
      }
    }
    var end = -1;
    while (heap.isNotEmpty) {
      final e = heap.pop();
      if (closed[e] == 1) continue;
      closed[e] = 1;
      final v = to[e];
      if (v == t) {
        end = e;
        break;
      }
      for (var f = off[v]; f < off[v + 1]; f++) {
        if (closed[f] == 1) continue;
        final ng = g[e] + cost[f] + _turnPen(e, f);
        if (ng < g[f]) {
          g[f] = ng;
          prev[f] = e;
          heap.push(ng + h(to[f]).round(), f);
        }
      }
    }
    if (end == -1) return null;
    final out = <int>[t];
    var c = end;
    while (c != -1) {
      out.add(_src[c]);
      c = prev[c];
    }
    return out.reversed.toList();
  }

  List<int>? route(int s, int t) {
    if (s < 0 || t < 0) return null;
    if (s == t) return [s];
    return routeFrom([for (var e = off[s]; e < off[s + 1]; e++) (e, 0)], t);
  }

  /// u→v の道の名前（国道9号など）。なければ空
  String roadBetween(int u, int v) {
    final ids = nameId;
    if (ids == null) return '';
    for (var e = off[u]; e < off[u + 1]; e++) {
      if (to[e] == v) {
        final id = ids[e];
        return id == 0 || id > names.length ? '' : names[id - 1];
      }
    }
    return '';
  }

  /// 2点間の所要(0.1秒)。routeの結果から合計を出す用
  int costBetween(int u, int v) {
    for (var e = off[u]; e < off[u + 1]; e++) {
      if (to[e] == v) return cost[e];
    }
    return 0;
  }
}

class _Heap {
  final List<int> _k = [];
  final List<int> _v = [];
  bool get isNotEmpty => _k.isNotEmpty;

  void push(int key, int val) {
    _k.add(key);
    _v.add(val);
    var i = _k.length - 1;
    while (i > 0) {
      final p = (i - 1) >> 1;
      if (_k[p] <= _k[i]) break;
      _swap(i, p);
      i = p;
    }
  }

  int pop() {
    final top = _v[0];
    final lk = _k.removeLast();
    final lv = _v.removeLast();
    if (_k.isNotEmpty) {
      _k[0] = lk;
      _v[0] = lv;
      var i = 0;
      final n = _k.length;
      while (true) {
        var m = i;
        final l = 2 * i + 1, r = l + 1;
        if (l < n && _k[l] < _k[m]) m = l;
        if (r < n && _k[r] < _k[m]) m = r;
        if (m == i) break;
        _swap(i, m);
        i = m;
      }
    }
    return top;
  }

  void _swap(int a, int b) {
    final tk = _k[a];
    _k[a] = _k[b];
    _k[b] = tk;
    final tv = _v[a];
    _v[a] = _v[b];
    _v[b] = tv;
  }
}
