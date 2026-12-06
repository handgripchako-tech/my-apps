import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:app_links/app_links.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter/services.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;
import 'package:latlong2/latlong.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'graph.dart';

const String defaultBase = 'http://100.102.7.80:5000';
const String tileUrl = 'https://cyberjapandata.gsi.go.jp/xyz/std/{z}/{x}/{y}.png'; // 国土地理院の標準地図
const String userAgent = 'com.chako.navi_app (personal offline navi)';
const int maxSavedZoom = 16;
const int maxTiles = 6000;

class Shop {
  Shop(this.name, this.point, this.icon);
  final String name;
  final LatLng point;
  final String icon;
}

class Poi {
  Poi(this.kind, this.point, this.name);
  final String kind; // c=コンビニ g=ガソリン t=トイレ
  final LatLng point;
  final String name;
  String get icon => kind == 'c' ? '🏪' : kind == 'g' ? '⛽' : '🚻';
  String get label => kind == 'c' ? 'コンビニ' : kind == 'g' ? 'ガソリンスタンド' : 'トイレ';
}

class Turn {
  Turn(this.idx, this.text, this.say, [this.road = '']);
  final int idx; // 経路の点の番号
  final String text; // 画面用（右折 など）
  final String say; // 読み上げ用
  final String road; // 曲がった先の道路名（国道9号など。なければ空）
}

class NaviRoute {
  NaviRoute(this.nodes, this.pts, this.cum, this.turns, this.totalM, this.totalSec, [this.roads = const []]);
  final List<String> roads; // 経路の各区間（点i→i+1）の道路名
  final List<int> nodes;
  final List<LatLng> pts;
  final List<double> cum; // 各点までの距離(m)
  final List<Turn> turns;
  final double totalM;
  final double totalSec;
}

String fmtDist(double m) => m < 1000 ? '${m.round()} m' : '${(m / 1000).toStringAsFixed(1)} km';
String fmtTime(double s) {
  final m = (s / 60).round();
  return m < 60 ? '$m分' : '${m ~/ 60}時間${m % 60}分';
}

double bearing(LatLng a, LatLng b) {
  final p1 = a.latitudeInRad, p2 = b.latitudeInRad, dl = b.longitudeInRad - a.longitudeInRad;
  final y = math.sin(dl) * math.cos(p2);
  final x = math.cos(p1) * math.sin(p2) - math.sin(p1) * math.cos(p2) * math.cos(dl);
  return (math.atan2(y, x) * 180 / math.pi + 360) % 360;
}

class OfflineTileProvider extends TileProvider {
  OfflineTileProvider(this.dir);
  final String dir;

  @override
  ImageProvider getImage(TileCoordinates c, TileLayer options) {
    final f = File('$dir/${c.z}/${c.x}/${c.y}.png');
    if (f.existsSync()) return FileImage(f);
    return NetworkImage(getTileUrl(c, options), headers: const {'User-Agent': userAgent});
  }
}

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(MaterialApp(
    title: 'ナビ',
    locale: const Locale('ja', 'JP'),
    supportedLocales: const [Locale('ja', 'JP')],
    localizationsDelegates: const [
      GlobalMaterialLocalizations.delegate,
      GlobalWidgetsLocalizations.delegate,
      GlobalCupertinoLocalizations.delegate,
    ],
    theme: ThemeData(colorSchemeSeed: const Color(0xFF1E88E5), useMaterial3: true),
    home: const Home(),
  ));
}

class Home extends StatefulWidget {
  const Home({super.key});

  @override
  State<Home> createState() => _HomeState();
}

class _HomeState extends State<Home> {
  final MapController _map = MapController();
  final FlutterTts _tts = FlutterTts();
  SharedPreferences? _prefs;
  String _base = defaultBase;
  String? _tileDir;
  Graph? _graph;
  String _graphErr = '';
  List<Shop> _shops = [];
  LatLng? _pos;
  StreamSubscription<Position>? _posSub;
  StreamSubscription<Uri>? _linkSub;
  bool _movedToPos = false;

  NaviRoute? _route;
  String _destName = '';
  LatLng? _dest;
  bool _guiding = false;
  bool _muted = false;
  List<Poi> _pois = [];
  bool _poiOn = true;
  double _speedKmh = 0; // 現在の速度
  double _heading = 0; // 進行方向（度）
  bool _headingKnown = false; // 進行方向が分かっているか（動いたことがあるか）
  int _prog = 0; // 経路上で今いる点の番号
  int _offCount = 0;
  final Set<String> _spoken = {};
  MapCamera? _cam;

  @override
  void initState() {
    super.initState();
    _init();
    _initLinks();
  }

  // お店マップなど他アプリから navi://go?lat=..&lng=..&name=.. で目的地を受け取る
  Future<void> _initLinks() async {
    final al = AppLinks();
    try {
      final first = await al.getInitialLink();
      if (first != null) _handleLink(first);
    } catch (_) {}
    _linkSub = al.uriLinkStream.listen(_handleLink, onError: (_) {});
  }

  Future<void> _handleLink(Uri u) async {
    if (u.scheme != 'navi') return;
    final lat = double.tryParse(u.queryParameters['lat'] ?? '');
    final lng = double.tryParse(u.queryParameters['lng'] ?? '');
    if (lat == null || lng == null) return;
    final name = (u.queryParameters['name'] ?? '').isEmpty ? '目的地' : u.queryParameters['name']!;
    // 道路データと現在地が揃うまで最大30秒待つ
    for (var i = 0; i < 60 && mounted && (_graph == null || _pos == null); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }
    if (!mounted) return;
    if (_pos == null) {
      _snack('現在地が取れませんでした');
      return;
    }
    await _pickDest(LatLng(lat, lng), name);
  }

  @override
  void dispose() {
    _posSub?.cancel();
    _linkSub?.cancel();
    _tts.stop();
    super.dispose();
  }

  Future<void> _init() async {
    final p = await SharedPreferences.getInstance();
    final dir = await getApplicationSupportDirectory();
    _prefs = p;
    _base = p.getString('base') ?? defaultBase;
    _loadShopsCached();
    if (mounted) setState(() => _tileDir = '${dir.path}/tiles_gsi');
    try {
      final d = await rootBundle.load('assets/graph.bin');
      final g = Graph.parse(d.buffer.asUint8List(d.offsetInBytes, d.lengthInBytes));
      if (mounted) setState(() => _graph = g);
    } catch (e) {
      if (mounted) setState(() => _graphErr = '道路データを読めません: $e');
    }
    try {
      final raw = await rootBundle.loadString('assets/pois.json');
      final l = jsonDecode(raw) as List;
      if (mounted) {
        setState(() => _pois = [
              for (final r in l) Poi(r[0] as String, LatLng((r[1] as num).toDouble(), (r[2] as num).toDouble()), r[3] as String),
            ]);
      }
    } catch (_) {}
    try {
      await _tts.setLanguage('ja-JP');
    } catch (_) {}
    _locate();
    _syncShops();
  }

  // ---------- お店（お店マップと同じサーバーから） ----------
  void _loadShopsCached() {
    final raw = _prefs?.getString('data');
    if (raw == null) return;
    try {
      _applyShops(jsonDecode(raw) as Map<String, dynamic>);
    } catch (_) {}
  }

  void _applyShops(Map<String, dynamic> d) {
    final icons = <String, String>{};
    final k = d['kinds'];
    if (k is Map) {
      k.forEach((key, v) {
        if (v is Map) icons['$key'] = '${v['icon'] ?? '📍'}';
      });
    }
    final out = <Shop>[];
    for (final e in (d['places'] as List)) {
      try {
        final m = e as Map<String, dynamic>;
        out.add(Shop('${m['name']}', LatLng((m['lat'] as num).toDouble(), (m['lng'] as num).toDouble()), icons['${m['kind']}'] ?? '📍'));
      } catch (_) {}
    }
    _shops = out;
  }

  Future<void> _syncShops() async {
    try {
      final r = await http.get(Uri.parse('$_base/map/api/places')).timeout(const Duration(seconds: 6));
      if (r.statusCode != 200) return;
      final d = jsonDecode(utf8.decode(r.bodyBytes)) as Map<String, dynamic>;
      await _prefs?.setString('data', jsonEncode(d));
      if (mounted) setState(() => _applyShops(d));
    } catch (_) {}
  }

  // ---------- 現在地 ----------
  Future<void> _locate() async {
    try {
      var perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.denied) perm = await Geolocator.requestPermission();
      if (perm == LocationPermission.denied || perm == LocationPermission.deniedForever) {
        _snack('位置情報が許可されていません');
        return;
      }
      final last = await Geolocator.getLastKnownPosition();
      if (last != null) _onPos(LatLng(last.latitude, last.longitude));
      _posSub?.cancel();
      _posSub = Geolocator.getPositionStream(
        locationSettings: AndroidSettings(
          accuracy: LocationAccuracy.bestForNavigation,
          distanceFilter: 0,
          intervalDuration: const Duration(seconds: 1),
        ),
      ).listen((p) => _onPos(LatLng(p.latitude, p.longitude), speed: p.speed, heading: p.heading), onError: (_) {});
    } catch (_) {
      _snack('現在地を取れませんでした');
    }
  }

  void _onPos(LatLng p, {double? speed, double? heading}) {
    if (!mounted) return;
    setState(() {
      _pos = p;
      if (speed != null && speed >= 0) _speedKmh = speed * 3.6;
      if (heading != null && heading >= 0 && (speed ?? 0) > 1.5) {
        _heading = heading;
        _headingKnown = true;
      }
    });
    if (!_movedToPos) {
      _movedToPos = true;
      try {
        _map.move(p, 15);
      } catch (_) {}
    }
    if (_guiding && _route != null) {
      _guide(p);
      try {
        _map.move(p, _map.camera.zoom); // 案内中は地図が現在地を追う
        if (_speedKmh > 5) _map.rotate(-_heading); // 進行方向が上
      } catch (_) {}
    }
  }

  void _snack(String m) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(m)));
  }

  Future<void> _say(String t) async {
    if (_muted) return;
    try {
      await _tts.speak(t);
    } catch (_) {}
  }

  // ---------- 経路づくり ----------
  NaviRoute _build(Graph g, List<int> nodes) {
    final pts = [for (final i in nodes) LatLng(g.lat[i] / 1e6, g.lng[i] / 1e6)];
    final cum = <double>[0];
    var sec = 0.0;
    for (var i = 1; i < nodes.length; i++) {
      cum.add(cum.last + Graph.distMicro(g.lat[nodes[i - 1]], g.lng[nodes[i - 1]], g.lat[nodes[i]], g.lng[nodes[i]]));
      sec += g.costBetween(nodes[i - 1], nodes[i]) / 10;
    }
    // 曲がる場所を探す（交差点で、前後15m以上離れた点どうしの向きが大きく変わるところ）
    final turns = <Turn>[];
    for (var i = 1; i < nodes.length - 1; i++) {
      var a = i - 1;
      while (a > 0 && cum[i] - cum[a] < 15) {
        a--;
      }
      var b = i + 1;
      while (b < nodes.length - 1 && cum[b] - cum[i] < 15) {
        b++;
      }
      final delta = ((bearing(pts[i], pts[b]) - bearing(pts[a], pts[i]) + 540) % 360) - 180;
      final deg = g.off[nodes[i] + 1] - g.off[nodes[i]];
      if (delta.abs() >= 50 && (deg >= 3 || delta.abs() >= 80)) {
        if (turns.isNotEmpty && cum[i] - cum[turns.last.idx] < 20) continue;
        final right = delta > 0;
        final sharp = delta.abs() >= 80;
        final text = sharp ? (right ? '右折' : '左折') : (right ? '斜め右' : '斜め左');
        final say = sharp ? (right ? '右です' : '左です') : (right ? '斜め右です' : '斜め左です');
        final road = g.roadBetween(nodes[i], nodes[i + 1]);
        turns.add(Turn(i, text, road.isEmpty ? say : '$say。$roadに入ります', road));
      }
    }
    final roads = [for (var i = 0; i < nodes.length - 1; i++) g.roadBetween(nodes[i], nodes[i + 1])];
    return NaviRoute(nodes, pts, cum, turns, cum.last, sec, roads);
  }

  Future<bool> _makeRoute(LatLng from, LatLng dest, String name) async {
    final g = _graph;
    if (g == null) {
      _snack(_graphErr.isEmpty ? '道路データを読み込み中です' : _graphErr);
      return false;
    }
    final s = g.nearest(from.latitude, from.longitude);
    final t = g.nearest(dest.latitude, dest.longitude);
    if (s < 0 || t < 0 ||
        Graph.distMicro((from.latitude * 1e6).round(), (from.longitude * 1e6).round(), g.lat[s], g.lng[s]) > 500 ||
        Graph.distMicro((dest.latitude * 1e6).round(), (dest.longitude * 1e6).round(), g.lat[t], g.lng[t]) > 500) {
      _snack('道路データの範囲外です（境港〜松江〜米子あたりだけ入っています）');
      return false;
    }
    await Future<void>.delayed(const Duration(milliseconds: 30)); // 「計算中」の表示を出すため
    // 現在地と進行方向から出発の道を選ぶ（逆向き・後ろの道は不利にして、逆走の案内を避ける）
    final starts = g.startStates(from.latitude, from.longitude, _headingKnown ? _heading : null);
    final nodes = starts.isEmpty ? g.route(s, t) : g.routeFrom(starts, t);
    if (nodes == null || nodes.length < 2) {
      _snack('道がつながっていません');
      return false;
    }
    final r = _build(g, nodes);
    setState(() {
      _route = r;
      _dest = dest;
      _destName = name;
      _prog = 0;
      _offCount = 0;
      _spoken.clear();
    });
    return true;
  }

  Future<void> _pickDest(LatLng dest, String name) async {
    if (_pos == null) {
      _snack('現在地がまだ取れていません');
      return;
    }
    setState(() => _guiding = false);
    final ok = await _makeRoute(_pos!, dest, name);
    if (ok && _route != null) {
      try {
        _map.fitCamera(CameraFit.coordinates(coordinates: _route!.pts, padding: const EdgeInsets.fromLTRB(40, 140, 40, 180)));
      } catch (_) {}
    }
  }

  void _startGuide() {
    if (_route == null) return;
    setState(() {
      _guiding = true;
      _prog = 0;
      _spoken.clear();
    });
    _say('案内を始めます。${_destName}まで、${fmtDist(_route!.totalM)}、約${fmtTime(_route!.totalSec)}です');
    if (_pos != null) {
      try {
        _map.move(_pos!, 17);
      } catch (_) {}
    }
  }

  void _stopGuide() {
    setState(() {
      _guiding = false;
      _route = null;
      _dest = null;
      _destName = '';
    });
    _tts.stop();
    try {
      _map.rotate(0);
    } catch (_) {}
  }

  // 走行中に位置が変わるたびに呼ぶ
  void _guide(LatLng p) {
    final r = _route!;
    // 経路上で今いる場所（前回の場所から少し先までの範囲で一番近い点）
    var best = _prog;
    var bd = double.infinity;
    final end = math.min(r.pts.length, _prog + 150);
    for (var i = _prog; i < end; i++) {
      final d = const Distance().as(LengthUnit.Meter, p, r.pts[i]);
      if (d < bd) {
        bd = d;
        best = i;
      }
    }
    if (bd > 70) {
      _offCount++;
      if (_offCount >= 3 && _dest != null) {
        _offCount = 0;
        _say('ルートを外れました。再検索します');
        _makeRoute(p, _dest!, _destName);
      }
      return;
    }
    _offCount = 0;
    setState(() => _prog = best);
    final remain = r.totalM - r.cum[best];
    if (remain < 30) {
      _say('目的地に到着しました');
      _stopGuide();
      return;
    }
    // 次の曲がり角の案内（300m・100m・30m手前で1回ずつ）
    for (final t in r.turns) {
      if (t.idx <= best) continue;
      final d = r.cum[t.idx] - r.cum[best];
      for (final th in const [300, 100, 30]) {
        if (d <= th && d > th - 60 && _spoken.add('${t.idx}:$th')) {
          _say(th == 30 ? t.say : 'およそ$thメートル先、${t.say}');
        }
      }
      break;
    }
    try {
      _map.move(p, _map.camera.zoom);
    } catch (_) {}
  }

  // ---------- 地図の保存（国土地理院） ----------
  static int _tx(double lng, int z) => (((lng + 180) / 360) * (1 << z)).floor();
  static int _ty(double lat, int z) {
    final r = lat * math.pi / 180;
    return (((1 - math.log(math.tan(r) + 1 / math.cos(r)) / math.pi) / 2) * (1 << z)).floor();
  }

  List<(int, int, int)> _tilesFor(double south, double north, double west, double east, int zMin, int zMax) {
    final out = <(int, int, int)>[];
    for (var z = zMin; z <= zMax; z++) {
      final n = (1 << z) - 1;
      final x0 = _tx(west, z).clamp(0, n).toInt(), x1 = _tx(east, z).clamp(0, n).toInt();
      final y0 = _ty(north, z).clamp(0, n).toInt(), y1 = _ty(south, z).clamp(0, n).toInt();
      for (var x = x0; x <= x1; x++) {
        for (var y = y0; y <= y1; y++) {
          out.add((z, x, y));
        }
      }
    }
    return out;
  }

  Future<(int, int)> _cacheInfo() async {
    final d = Directory(_tileDir!);
    var n = 0, bytes = 0;
    if (await d.exists()) {
      await for (final e in d.list(recursive: true, followLinks: false)) {
        if (e is File && e.path.endsWith('.png')) {
          n++;
          bytes += await e.length();
        }
      }
    }
    return (n, bytes);
  }

  Future<void> _openSaveDialog() async {
    if (_tileDir == null) return;
    final info = await _cacheInfo();
    if (!mounted) return;
    final g = _graph;
    final areaTiles = g == null
        ? <(int, int, int)>[]
        : _tilesFor(g.minLat / 1e6, g.maxLat / 1e6, g.minLng / 1e6, g.maxLng / 1e6, 11, maxSavedZoom);
    var viewTiles = <(int, int, int)>[];
    if (_cam != null) {
      final b = _cam!.visibleBounds;
      viewTiles = _tilesFor(b.south, b.north, b.west, b.east, 11, 17);
    }
    final mb = (info.$2 / 1048576).toStringAsFixed(1);
    final choice = await showDialog<String>(
      context: context,
      builder: (c) => SimpleDialog(
        title: const Text('地図をスマホに保存'),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
            child: Text('今の保存: ${info.$1}枚（$mb MB）\nWi-Fiなどで実行してください。'),
          ),
          SimpleDialogOption(
            onPressed: areaTiles.isEmpty || areaTiles.length > maxTiles ? null : () => Navigator.pop(c, 'area'),
            child: Text('道路データの範囲ぜんぶ（約${areaTiles.length}枚、約${(areaTiles.length * 0.015).toStringAsFixed(0)}MB）'),
          ),
          SimpleDialogOption(
            onPressed: viewTiles.isEmpty || viewTiles.length > maxTiles ? null : () => Navigator.pop(c, 'view'),
            child: Text(viewTiles.length > maxTiles
                ? '今の表示範囲（広すぎます。拡大してください）'
                : '今の表示範囲を細かく（約${viewTiles.length}枚、約${(viewTiles.length * 0.015).toStringAsFixed(0)}MB）'),
          ),
          SimpleDialogOption(
            onPressed: info.$1 == 0 ? null : () => Navigator.pop(c, 'clear'),
            child: const Text('保存した地図を全部消す', style: TextStyle(color: Colors.red)),
          ),
        ],
      ),
    );
    if (choice == null || !mounted) return;
    if (choice == 'clear') {
      final d = Directory(_tileDir!);
      if (await d.exists()) await d.delete(recursive: true);
      if (mounted) {
        setState(() {});
        _snack('保存した地図を消しました');
      }
      return;
    }
    await _runDownload(choice == 'area' ? areaTiles : viewTiles);
  }

  Future<void> _runDownload(List<(int, int, int)> tiles) async {
    final done = ValueNotifier<int>(0);
    var cancelled = false;
    var failed = 0;
    final dir = _tileDir!;
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (c) => AlertDialog(
        title: const Text('地図を保存中'),
        content: ValueListenableBuilder<int>(
          valueListenable: done,
          builder: (_, v, __) => Column(mainAxisSize: MainAxisSize.min, children: [
            LinearProgressIndicator(value: tiles.isEmpty ? 1 : v / tiles.length),
            const SizedBox(height: 10),
            Text('$v / ${tiles.length} 枚'),
          ]),
        ),
        actions: [TextButton(onPressed: () => cancelled = true, child: const Text('中止'))],
      ),
    );
    final client = http.Client();
    var i = 0;
    Future<void> worker() async {
      while (!cancelled && i < tiles.length) {
        final t = tiles[i++];
        final f = File('$dir/${t.$1}/${t.$2}/${t.$3}.png');
        if (!f.existsSync()) {
          try {
            final r = await client
                .get(Uri.parse(tileUrl.replaceAll('{z}', '${t.$1}').replaceAll('{x}', '${t.$2}').replaceAll('{y}', '${t.$3}')),
                    headers: const {'User-Agent': userAgent})
                .timeout(const Duration(seconds: 15));
            final b = r.bodyBytes;
            final isPng = b.length > 8 && b[0] == 0x89 && b[1] == 0x50 && b[2] == 0x4E && b[3] == 0x47;
            if (r.statusCode == 200 && isPng) {
              f.parent.createSync(recursive: true);
              final tmp = File('${f.path}.part');
              await tmp.writeAsBytes(b);
              await tmp.rename(f.path);
            } else if (r.statusCode != 404) {
              failed++; // 海の上などで画像がない所(404)は失敗に数えない
            }
          } catch (_) {
            failed++;
          }
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
        done.value++;
      }
    }

    await Future.wait([worker(), worker()]);
    client.close();
    if (!mounted) return;
    Navigator.of(context, rootNavigator: true).pop();
    setState(() {});
    _snack(cancelled
        ? '中止しました（${done.value}枚まで保存）'
        : failed == 0
            ? '保存しました（${tiles.length}枚）'
            : '保存しました（失敗 $failed 枚。もう一度実行すると足りない分だけ取ります）');
  }

  // ---------- 画面 ----------
  void _openDestList() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (c) {
        final list = [..._shops];
        if (_pos != null) {
          list.sort((a, b) => const Distance()
              .as(LengthUnit.Meter, _pos!, a.point)
              .compareTo(const Distance().as(LengthUnit.Meter, _pos!, b.point)));
        }
        return SizedBox(
          height: MediaQuery.of(c).size.height * 0.7,
          child: list.isEmpty
              ? const Center(child: Text('お店がありません。繋がる場所で一度開くと同期します。\n地図を長押しして目的地を決めることもできます。', textAlign: TextAlign.center))
              : ListView.builder(
                  itemCount: list.length,
                  itemBuilder: (_, i) {
                    final s = list[i];
                    final d = _pos == null ? null : const Distance().as(LengthUnit.Meter, _pos!, s.point);
                    return ListTile(
                      leading: Text(s.icon, style: const TextStyle(fontSize: 24)),
                      title: Text(s.name),
                      trailing: d == null ? null : Text(fmtDist(d)),
                      onTap: () {
                        Navigator.pop(c);
                        _pickDest(s.point, s.name);
                      },
                    );
                  },
                ),
        );
      },
    );
  }

  Future<void> _openSettings() async {
    final c = TextEditingController(text: _base);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('お店を取るサーバーのアドレス'),
        content: TextField(controller: c, keyboardType: TextInputType.url),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('やめる')),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('保存')),
        ],
      ),
    );
    if (ok == true) {
      _base = c.text.trim().replaceAll(RegExp(r'/+$'), '');
      await _prefs?.setString('base', _base);
      _syncShops();
    }
  }

  void _showPoi(Poi q) {
    final d = _pos == null ? null : const Distance().as(LengthUnit.Meter, _pos!, q.point);
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('${q.icon} ${q.name.isEmpty ? q.label : q.name}', style: Theme.of(ctx).textTheme.titleLarge),
            const SizedBox(height: 6),
            Text([q.label, if (d != null) '現在地から ${fmtDist(d)}'].join('  ·  ')),
            const SizedBox(height: 14),
            FilledButton.icon(
              onPressed: () {
                Navigator.pop(ctx);
                _pickDest(q.point, q.name.isEmpty ? q.label : q.name);
              },
              icon: const Icon(Icons.navigation),
              label: const Text('ここへ案内'),
            ),
          ]),
        ),
      ),
    );
  }

  Turn? get _nextTurn {
    final r = _route;
    if (r == null) return null;
    for (final t in r.turns) {
      if (t.idx > _prog) return t;
    }
    return null;
  }

  Widget _topBanner() {
    final r = _route;
    if (r == null) {
      return Card(
        margin: const EdgeInsets.all(8),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Text(
            _graph == null ? (_graphErr.isEmpty ? '道路データを読み込み中…' : _graphErr) : '目的地を選ぶか、地図を長押ししてください',
          ),
        ),
      );
    }
    final t = _nextTurn;
    final remain = r.totalM - r.cum[_prog];
    if (!_guiding) {
      return Card(
        margin: const EdgeInsets.all(8),
        color: Theme.of(context).colorScheme.primaryContainer,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Text('$_destName まで ${fmtDist(r.totalM)} ・ 約${fmtTime(r.totalSec)}', style: Theme.of(context).textTheme.titleLarge),
        ),
      );
    }
    final IconData icon = t == null
        ? Icons.arrow_upward
        : t.text.contains('斜め右')
            ? Icons.turn_slight_right
            : t.text.contains('斜め左')
                ? Icons.turn_slight_left
                : t.text.contains('右')
                    ? Icons.turn_right
                    : Icons.turn_left;
    final dist = t == null ? remain : r.cum[t.idx] - r.cum[_prog];
    return Card(
      margin: const EdgeInsets.all(8),
      color: const Color(0xFF00695C),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: Row(children: [
          Icon(icon, color: Colors.white, size: 56),
          const SizedBox(width: 14),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(fmtDist(dist), style: const TextStyle(color: Colors.white, fontSize: 30, fontWeight: FontWeight.bold)),
              Text(t == null ? 'このまま直進' : (t.road.isEmpty ? t.text : '${t.text}  ${t.road}'), style: const TextStyle(color: Colors.white, fontSize: 20)),
            ]),
          ),
        ]),
      ),
    );
  }

  // 下の情報パネル：残り時間・距離・到着時刻・速度
  Widget _bottomInfo() {
    final r = _route!;
    final remain = (r.totalM - r.cum[_prog]).clamp(0, double.infinity).toDouble();
    final sec = r.totalM <= 0 ? 0.0 : r.totalSec * remain / r.totalM;
    final eta = DateTime.now().add(Duration(seconds: sec.round()));
    final hh = eta.hour.toString().padLeft(2, '0');
    final mm = eta.minute.toString().padLeft(2, '0');
    const big = TextStyle(fontSize: 24, fontWeight: FontWeight.bold);
    final road = _prog < r.roads.length ? r.roads[_prog] : '';
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          if (road.isNotEmpty) Text('今いる道: $road', style: const TextStyle(fontSize: 14, fontWeight: FontWeight.bold)),
          Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
          Column(mainAxisSize: MainAxisSize.min, children: [
            Text(fmtTime(sec), style: big.copyWith(color: Colors.green.shade700)),
            const Text('残り', style: TextStyle(fontSize: 11)),
          ]),
          Column(mainAxisSize: MainAxisSize.min, children: [
            Text(fmtDist(remain), style: big),
            const Text('距離', style: TextStyle(fontSize: 11)),
          ]),
          Column(mainAxisSize: MainAxisSize.min, children: [
            Text('$hh:$mm', style: big),
            const Text('到着', style: TextStyle(fontSize: 11)),
          ]),
          Column(mainAxisSize: MainAxisSize.min, children: [
            Text(_speedKmh.round().toString(), style: big),
            const Text('km/h', style: TextStyle(fontSize: 11)),
          ]),
        ]),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final r = _route;
    return Scaffold(
      body: _tileDir == null
          ? const Center(child: CircularProgressIndicator())
          : Stack(children: [
              FlutterMap(
                mapController: _map,
                options: MapOptions(
                  initialCenter: _pos ?? const LatLng(35.5298571, 133.2382178),
                  initialZoom: 14,
                  minZoom: 5,
                  maxZoom: 19,
                  onPositionChanged: (cam, _) {
                    final was = (_cam?.zoom ?? 15) >= 14;
                    _cam = cam;
                    if (was != (cam.zoom >= 14) && mounted) setState(() {});
                  },
                  onLongPress: (_, p) => _pickDest(p, '選んだ場所'),
                ),
                children: [
                  TileLayer(
                    urlTemplate: tileUrl,
                    tileProvider: OfflineTileProvider(_tileDir!),
                    maxNativeZoom: 17,
                    userAgentPackageName: 'com.chako.navi_app',
                    errorTileCallback: (tile, error, stack) {},
                  ),
                  // 経路があるときは地図を白く薄くして、経路を目立たせる（軽い重ね塗り）
                  if (r != null) const IgnorePointer(child: ColoredBox(color: Color(0x99FFFFFF), child: SizedBox.expand())),
                  const RichAttributionWidget(
                    alignment: AttributionAlignment.bottomLeft,
                    attributions: [TextSourceAttribution('国土地理院')],
                  ),
                  if (r != null)
                    PolylineLayer(polylines: [
                      if (_guiding && _prog > 0)
                        Polyline(points: r.pts.sublist(0, _prog + 1), strokeWidth: 11, color: Colors.grey, borderStrokeWidth: 3, borderColor: Colors.white),
                      Polyline(points: r.pts.sublist(_guiding ? _prog : 0), strokeWidth: 11, color: const Color(0xFF0A5CFF), borderStrokeWidth: 3, borderColor: Colors.white),
                    ]),
                  if (_poiOn && _pois.isNotEmpty && (_cam?.zoom ?? 15) >= 14)
                    MarkerLayer(markers: [
                      for (final q in _pois.where((q) => _cam == null || _cam!.visibleBounds.contains(q.point)))
                        Marker(
                          point: q.point,
                          width: 34,
                          height: 34,
                          rotate: true,
                          child: GestureDetector(
                            onTap: () => _showPoi(q),
                            child: Container(
                              alignment: Alignment.center,
                              decoration: BoxDecoration(
                                color: Colors.white,
                                shape: BoxShape.circle,
                                border: Border.all(color: Colors.black26),
                              ),
                              child: Text(q.icon, style: const TextStyle(fontSize: 18)),
                            ),
                          ),
                        ),
                    ]),
                  MarkerLayer(markers: [
                    if (_dest != null)
                      Marker(point: _dest!, width: 40, height: 40, alignment: Alignment.topCenter, child: const Icon(Icons.location_on, color: Colors.red, size: 40)),
                    if (_pos != null)
                      Marker(
                        point: _pos!,
                        width: 26,
                        height: 26,
                        child: Container(
                          decoration: BoxDecoration(
                            color: Colors.blue,
                            shape: BoxShape.circle,
                            border: Border.all(color: Colors.white, width: 3),
                            boxShadow: const [BoxShadow(blurRadius: 4, color: Colors.black38)],
                          ),
                        ),
                      ),
                  ]),
                ],
              ),
              SafeArea(
                child: Column(children: [
                  _topBanner(),
                  Align(
                    alignment: Alignment.centerRight,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      child: Column(children: [
                        FloatingActionButton.small(heroTag: 'dl', onPressed: _openSaveDialog, child: const Icon(Icons.download_for_offline)),
                        const SizedBox(height: 6),
                        FloatingActionButton.small(heroTag: 'st', onPressed: _openSettings, child: const Icon(Icons.settings)),
                        const SizedBox(height: 6),
                        FloatingActionButton.small(
                          heroTag: 'poi',
                          onPressed: () => setState(() => _poiOn = !_poiOn),
                          child: Icon(_poiOn ? Icons.storefront : Icons.storefront_outlined),
                        ),
                        const SizedBox(height: 6),
                        FloatingActionButton.small(
                          heroTag: 'mu',
                          onPressed: () {
                            setState(() => _muted = !_muted);
                            if (_muted) _tts.stop();
                          },
                          child: Icon(_muted ? Icons.volume_off : Icons.volume_up),
                        ),
                        const SizedBox(height: 6),
                        FloatingActionButton.small(
                          heroTag: 'me',
                          onPressed: () {
                            if (_pos != null) {
                              _map.move(_pos!, 16);
                            } else {
                              _locate();
                            }
                          },
                          child: const Icon(Icons.my_location),
                        ),
                      ]),
                    ),
                  ),
                ]),
              ),
              Positioned(
                left: 12,
                right: 12,
                bottom: 0,
                child: SafeArea(
                  child: Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                      if (r != null && _guiding) ...[_bottomInfo(), const SizedBox(height: 8)],
                      Row(children: [
                      if (!_guiding)
                        Expanded(
                          child: FilledButton.tonalIcon(
                            onPressed: _openDestList,
                            icon: const Icon(Icons.store),
                            label: const Text('目的地を選ぶ'),
                          ),
                        ),
                      if (r != null && !_guiding) ...[
                        const SizedBox(width: 8),
                        Expanded(
                          child: FilledButton.icon(onPressed: _startGuide, icon: const Icon(Icons.navigation), label: const Text('案内開始')),
                        ),
                      ],
                      if (r != null) ...[
                        const SizedBox(width: 8),
                        Expanded(
                          child: FilledButton.icon(
                            style: FilledButton.styleFrom(backgroundColor: Colors.red),
                            onPressed: _stopGuide,
                            icon: const Icon(Icons.close),
                            label: Text(_guiding ? '案内終了' : 'やめる'),
                          ),
                        ),
                      ],
                      ]),
                    ]),
                  ),
                ),
              ),
            ]),
    );
  }
}
