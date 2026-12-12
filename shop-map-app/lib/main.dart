import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;
import 'package:latlong2/latlong.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

const String defaultBase = 'http://100.102.7.80:5000';
// 国土地理院の地図（標準地図）。OSMの公式サーバーは大量保存が規約違反でブロックされたため変更
const String tileUrl = 'https://cyberjapandata.gsi.go.jp/xyz/std/{z}/{x}/{y}.png';
// ふだん見る地図（MIERUNE、高精細）。見た分だけ端末に残す。まとめて保存は地理院のみ
// ※OSM公式サーバーはこのアプリをブロックするので使わない
const String mieruneUrl = 'https://tile.mierune.co.jp/mierune/{z}/{x}/{y}@2x.webp';
const Duration webFresh = Duration(days: 7);
const String userAgent = 'com.chako.shop_map_app (personal offline map)';
const int maxSavedZoom = 17; // 保存する最大ズーム（これ以上は17の画像を引き伸ばす）
const int maxTiles = 6000; // 1回で保存できる枚数の上限（広すぎる指定を防ぐ）

// サーバーに繋げないとき用の種類の初期値
const Map<String, List<String>> defaultKinds = {
  'home': ['🏠', '自宅'],
  'work': ['🏭', '職場'],
  'super': ['🛒', 'スーパー'],
  'shop100': ['🪙', '100均'],
  'pachi': ['🎰', 'パチンコ'],
  'gas': ['⛽', 'ガソリン'],
};

class Shop {
  Shop(this.id, this.kind, this.name, this.lat, this.lng, this.hours, this.note);
  final String id, kind, name, hours, note;
  final double lat, lng;
  LatLng get point => LatLng(lat, lng);

  factory Shop.fromJson(Map<String, dynamic> j) => Shop(
        '${j['id'] ?? j['name']}',
        '${j['kind'] ?? ''}',
        '${j['name'] ?? ''}',
        (j['lat'] as num).toDouble(),
        (j['lng'] as num).toDouble(),
        '${j['hours'] ?? ''}',
        '${j['note'] ?? ''}',
      );
}

/// 保存済みの地図があればそれを使い、なければネットから取る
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

/// 保存済みの地図だけを出す（無い所は透明）。MIERUNEが取れない時の下敷き
class SavedOnlyTileProvider extends TileProvider {
  SavedOnlyTileProvider(this.dir);
  final String dir;
  static final Uint8List _blank = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGNgAAIAAAUAAXpeqz8AAAAASUVORK5CYII=');

  @override
  ImageProvider getImage(TileCoordinates c, TileLayer options) {
    final f = File('$dir/${c.z}/${c.x}/${c.y}.png');
    if (f.existsSync()) return FileImage(f);
    return MemoryImage(_blank);
  }
}

/// MIERUNE: 端末に残した分（7日以内）→ネット→古い残り の順
class WebTileProvider extends TileProvider {
  WebTileProvider(this.dir);
  final String dir;

  @override
  ImageProvider getImage(TileCoordinates c, TileLayer options) =>
      CachedTileImage(getTileUrl(c, options), '$dir/${c.z}/${c.x}/${c.y}.png');
}

class CachedTileImage extends ImageProvider<CachedTileImage> {
  CachedTileImage(this.url, this.path);
  final String url, path;

  @override
  Future<CachedTileImage> obtainKey(ImageConfiguration configuration) => SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(CachedTileImage key, ImageDecoderCallback decode) =>
      MultiFrameImageStreamCompleter(codec: _load(key, decode), scale: 1);

  Future<ui.Codec> _load(CachedTileImage key, ImageDecoderCallback decode) async {
    try {
      final f = File(path);
      final has = await f.exists();
      Uint8List? bytes;
      if (has && DateTime.now().difference(await f.lastModified()) < webFresh) {
        bytes = await f.readAsBytes();
      } else {
        try {
          final r = await http
              .get(Uri.parse(url), headers: const {'User-Agent': userAgent}).timeout(const Duration(seconds: 8));
          if (r.statusCode == 200) {
            bytes = r.bodyBytes;
            await f.parent.create(recursive: true);
            await f.writeAsBytes(bytes);
          }
        } catch (_) {}
        if (bytes == null && has) bytes = await f.readAsBytes();
      }
      if (bytes == null) throw StateError('tile unavailable');
      return await decode(await ui.ImmutableBuffer.fromUint8List(bytes));
    } catch (_) {
      scheduleMicrotask(() => PaintingBinding.instance.imageCache.evict(key));
      rethrow;
    }
  }

  @override
  bool operator ==(Object other) => other is CachedTileImage && other.url == url;

  @override
  int get hashCode => url.hashCode;
}

String fmtDist(double m) => m < 1000 ? '${m.round()} m' : '${(m / 1000).toStringAsFixed(1)} km';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const ShopMapApp());
}

class ShopMapApp extends StatelessWidget {
  const ShopMapApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'お店マップ',
        locale: const Locale('ja', 'JP'),
        supportedLocales: const [Locale('ja', 'JP')],
        localizationsDelegates: const [
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        theme: ThemeData(colorSchemeSeed: const Color(0xFFE5484D), useMaterial3: true),
        home: const Home(),
      );
}

class Home extends StatefulWidget {
  const Home({super.key});

  @override
  State<Home> createState() => _HomeState();
}

class _HomeState extends State<Home> {
  final MapController _map = MapController();
  SharedPreferences? _prefs;
  String _base = defaultBase;
  String? _tileDir;
  String? _webDir;
  bool _gsiOnly = false; // true: 地理院だけ / false: MIERUNE（取れない所は保存した地理院）
  List<Shop> _shops = [];
  Map<String, List<String>> _kinds = Map.of(defaultKinds);
  final Set<String> _sel = {}; // 空なら全部表示
  LatLng? _pos;
  MapCamera? _cam;
  StreamSubscription<Position>? _posSub;
  bool _movedToPos = false;
  bool _syncing = false;
  String _syncNote = '';
  int _tab = 0;

  @override
  void initState() {
    super.initState();
    _init();
  }

  @override
  void dispose() {
    _posSub?.cancel();
    super.dispose();
  }

  Future<void> _init() async {
    final p = await SharedPreferences.getInstance();
    final dir = await getApplicationSupportDirectory();
    _prefs = p;
    _base = p.getString('base') ?? defaultBase;
    _gsiOnly = p.getBool('gsiOnly') ?? false;
    _loadCached();
    // 前の版（OSM）で保存した地図は、ブロック画面が混ざっているので捨てる
    try {
      for (final name in ['tiles', 'tiles_osm']) {
        final old = Directory('${dir.path}/$name');
        if (old.existsSync()) await old.delete(recursive: true);
      }
    } catch (_) {}
    if (mounted) setState(() {
      _tileDir = '${dir.path}/tiles_gsi';
      _webDir = '${dir.path}/tiles_mierune';
    });
    _locate();
    _sync();
  }

  void _loadCached() {
    final raw = _prefs?.getString('data');
    if (raw == null) return;
    try {
      _applyData(jsonDecode(raw) as Map<String, dynamic>);
    } catch (_) {}
  }

  void _applyData(Map<String, dynamic> d) {
    final shops = <Shop>[];
    for (final e in (d['places'] as List)) {
      try {
        shops.add(Shop.fromJson(e as Map<String, dynamic>));
      } catch (_) {}
    }
    final kinds = Map<String, List<String>>.of(defaultKinds);
    final k = d['kinds'];
    if (k is Map) {
      k.forEach((key, v) {
        if (v is Map) kinds['$key'] = ['${v['icon'] ?? '📍'}', '${v['label'] ?? key}'];
      });
    }
    _shops = shops;
    _kinds = kinds;
  }

  Future<void> _sync() async {
    if (_syncing) return;
    setState(() => _syncing = true);
    try {
      final r = await http.get(Uri.parse('$_base/map/api/places')).timeout(const Duration(seconds: 6));
      if (r.statusCode != 200) throw Exception('HTTP ${r.statusCode}');
      final d = jsonDecode(utf8.decode(r.bodyBytes)) as Map<String, dynamic>;
      await _prefs?.setString('data', jsonEncode(d));
      if (mounted) {
        setState(() {
          _applyData(d);
          _syncNote = '同期しました（${_shops.length}件）';
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() => _syncNote = _shops.isEmpty
            ? 'サーバーに繋げません。繋がる場所で一度同期してください'
            : '繋がらないので、保存済みの${_shops.length}件を表示中');
      }
    } finally {
      if (mounted) setState(() => _syncing = false);
    }
  }

  Future<void> _locate() async {
    try {
      var perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.denied) perm = await Geolocator.requestPermission();
      if (perm == LocationPermission.denied || perm == LocationPermission.deniedForever) {
        _snack('位置情報が許可されていないので、距離は出ません');
        return;
      }
      final last = await Geolocator.getLastKnownPosition();
      if (last != null) _onPos(LatLng(last.latitude, last.longitude));
      _posSub?.cancel();
      _posSub = Geolocator.getPositionStream(
        locationSettings: const LocationSettings(accuracy: LocationAccuracy.high, distanceFilter: 15),
      ).listen((p) => _onPos(LatLng(p.latitude, p.longitude)), onError: (_) {});
    } catch (_) {
      _snack('現在地を取れませんでした');
    }
  }

  void _onPos(LatLng p) {
    if (!mounted) return;
    setState(() => _pos = p);
    if (!_movedToPos) {
      _movedToPos = true;
      try {
        _map.move(p, 15);
      } catch (_) {}
    }
  }

  void _snack(String m) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(m)));
  }

  List<Shop> get _visible => _shops.where((s) => _sel.isEmpty || _sel.contains(s.kind)).toList();

  double? _distTo(Shop s) => _pos == null ? null : const Distance().as(LengthUnit.Meter, _pos!, s.point);

  // 自作ナビ（navi-app）で開く。入っていなければ Googleマップに回す
  Future<void> _navigateOwn(Shop s) async {
    final u = Uri(scheme: 'navi', host: 'go', queryParameters: {
      'lat': '${s.lat}',
      'lng': '${s.lng}',
      'name': s.name,
    });
    try {
      if (await launchUrl(u, mode: LaunchMode.externalApplication)) return;
    } catch (_) {}
    _snack('ナビアプリが入っていないのでGoogleマップで開きます');
    _navigate(s);
  }

  Future<void> _navigate(Shop s) async {
    final uris = [
      Uri.parse('google.navigation:q=${s.lat},${s.lng}&mode=d'),
      Uri.parse('https://www.google.com/maps/dir/?api=1&destination=${s.lat},${s.lng}'),
    ];
    for (final u in uris) {
      try {
        if (await launchUrl(u, mode: LaunchMode.externalApplication)) return;
      } catch (_) {}
    }
    _snack('ナビを開けませんでした');
  }

  void _showShop(Shop s) {
    final k = _kinds[s.kind] ?? ['📍', s.kind];
    final d = _distTo(s);
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (_) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('${k[0]} ${s.name}', style: Theme.of(context).textTheme.titleLarge),
              const SizedBox(height: 6),
              Text([k[1], if (d != null) '現在地から ${fmtDist(d)}', if (s.hours.isNotEmpty) '営業 ${s.hours}'].join('  ·  ')),
              if (s.note.isNotEmpty) ...[const SizedBox(height: 8), Text(s.note)],
              const SizedBox(height: 14),
              Row(children: [
                Expanded(
                  child: FilledButton.icon(
                    onPressed: () => _navigateOwn(s),
                    icon: const Icon(Icons.navigation),
                    label: const Text('ナビ（自作・圏外OK）'),
                  ),
                ),
              ]),
              const SizedBox(height: 8),
              Row(children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: () => _navigate(s),
                    icon: const Icon(Icons.map),
                    label: const Text('Googleマップで開く'),
                  ),
                ),
              ]),
              const Padding(
                padding: EdgeInsets.only(top: 6),
                child: Text('※Googleマップは電波のある所で使います', style: TextStyle(fontSize: 12, color: Colors.grey)),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // ---------- 地図の保存 ----------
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
    // 全お店のまわり（約1km余白）
    double? sS, nN, wW, eE;
    if (_shops.isNotEmpty) {
      sS = _shops.map((s) => s.lat).reduce(math.min) - 0.01;
      nN = _shops.map((s) => s.lat).reduce(math.max) + 0.01;
      wW = _shops.map((s) => s.lng).reduce(math.min) - 0.012;
      eE = _shops.map((s) => s.lng).reduce(math.max) + 0.012;
    }
    final shopTiles = sS == null ? <(int, int, int)>[] : _tilesFor(sS, nN!, wW!, eE!, 12, maxSavedZoom);
    List<(int, int, int)> viewTiles = [];
    if (_cam != null) {
      final b = _cam!.visibleBounds;
      viewTiles = _tilesFor(b.south, b.north, b.west, b.east, 12, maxSavedZoom);
    }
    final mb = (info.$2 / 1048576).toStringAsFixed(1);
    final choice = await showDialog<String>(
      context: context,
      builder: (c) => SimpleDialog(
        title: const Text('地図をスマホに保存'),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
            child: Text('今の保存: ${info.$1}枚（$mb MB）\n保存するのは国土地理院の地図です。圏外でも出ます。Wi-Fiなどで実行してください。'),
          ),
          SimpleDialogOption(
            onPressed: shopTiles.isEmpty || shopTiles.length > maxTiles ? null : () => Navigator.pop(c, 'shops'),
            child: Text('登録したお店のまわり全部（約${shopTiles.length}枚、約${(shopTiles.length * 0.015).toStringAsFixed(0)}MB）'),
          ),
          SimpleDialogOption(
            onPressed: viewTiles.isEmpty || viewTiles.length > maxTiles ? null : () => Navigator.pop(c, 'view'),
            child: Text(viewTiles.length > maxTiles
                ? '今の表示範囲（広すぎます。拡大してください）'
                : '今の表示範囲（約${viewTiles.length}枚、約${(viewTiles.length * 0.015).toStringAsFixed(0)}MB）'),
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
        setState(() {}); // 表示中のタイルを読み直す
        _snack('保存した地図を消しました');
      }
      return;
    }
    await _runDownload(choice == 'shops' ? shopTiles : viewTiles);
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
              await tmp.writeAsBytes(r.bodyBytes);
              await tmp.rename(f.path);
            } else {
              failed++;
            }
          } catch (_) {
            failed++;
          }
          await Future<void>.delayed(const Duration(milliseconds: 100)); // 相手のサーバーに優しく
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

  Future<void> _openSettings() async {
    final c = TextEditingController(text: _base);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('サーバーのアドレス'),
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
      _sync();
    }
  }

  // ---------- 画面 ----------
  Widget _mapView() {
    final shops = _visible;
    final home = _shops.where((s) => s.kind == 'home').toList();
    final center = _pos ?? (home.isNotEmpty ? home.first.point : const LatLng(35.5298571, 133.2382178));
    return FlutterMap(
      mapController: _map,
      options: MapOptions(
        initialCenter: center,
        initialZoom: 14,
        minZoom: 5,
        maxZoom: 19,
        onPositionChanged: (cam, _) => _cam = cam,
      ),
      children: [
        if (_gsiOnly)
          TileLayer(
            key: const ValueKey('gsi'),
            urlTemplate: tileUrl,
            tileProvider: OfflineTileProvider(_tileDir!),
            maxNativeZoom: maxSavedZoom,
            errorTileCallback: (tile, error, stack) {},
          )
        else ...[
          TileLayer(
            key: const ValueKey('saved'),
            urlTemplate: tileUrl,
            tileProvider: SavedOnlyTileProvider(_tileDir!),
            maxNativeZoom: maxSavedZoom,
          ),
          TileLayer(
            key: const ValueKey('mierune'),
            urlTemplate: mieruneUrl,
            tileProvider: WebTileProvider(_webDir!),
            maxNativeZoom: 18,
            evictErrorTileStrategy: EvictErrorTileStrategy.notVisibleRespectMargin,
            errorTileCallback: (tile, error, stack) {},
          ),
        ],
        RichAttributionWidget(
          alignment: AttributionAlignment.bottomLeft,
          attributions: [
            if (!_gsiOnly) const TextSourceAttribution('MIERUNE Inc. © OpenMapTiles © OpenStreetMap contributors'),
            const TextSourceAttribution('国土地理院'),
          ],
        ),
        MarkerLayer(markers: [
          for (final s in shops)
            Marker(
              point: s.point,
              width: 44,
              height: 44,
              child: GestureDetector(
                onTap: () => _showShop(s),
                child: Container(
                  decoration: BoxDecoration(
                    color: Colors.white,
                    shape: BoxShape.circle,
                    border: Border.all(color: Colors.black54, width: 1.5),
                  ),
                  alignment: Alignment.center,
                  child: Text((_kinds[s.kind] ?? const ['📍'])[0], style: const TextStyle(fontSize: 22)),
                ),
              ),
            ),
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
    );
  }

  Widget _listView() {
    final shops = _visible;
    if (_pos != null) {
      shops.sort((a, b) => (_distTo(a) ?? 0).compareTo(_distTo(b) ?? 0));
    }
    if (shops.isEmpty) {
      return Center(child: Text(_syncNote.isEmpty ? 'お店がありません' : _syncNote, textAlign: TextAlign.center));
    }
    return ListView.separated(
      itemCount: shops.length,
      separatorBuilder: (_, __) => const Divider(height: 1),
      itemBuilder: (_, i) {
        final s = shops[i];
        final d = _distTo(s);
        final k = _kinds[s.kind] ?? ['📍', s.kind];
        return ListTile(
          leading: Text(k[0], style: const TextStyle(fontSize: 26)),
          title: Text(s.name),
          subtitle: Text([if (s.hours.isNotEmpty) s.hours, if (s.note.isNotEmpty) s.note].join('  ·  '),
              maxLines: 2, overflow: TextOverflow.ellipsis),
          trailing: d == null ? null : Text(fmtDist(d), style: const TextStyle(fontWeight: FontWeight.bold)),
          onTap: () => _showShop(s),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('お店マップ'),
        actions: [
          IconButton(
            tooltip: 'お店を同期',
            onPressed: _syncing ? null : () async {
              await _sync();
              _snack(_syncNote);
            },
            icon: _syncing
                ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.sync),
          ),
          IconButton(
            tooltip: '地図の切り替え',
            onPressed: () {
              setState(() => _gsiOnly = !_gsiOnly);
              _prefs?.setBool('gsiOnly', _gsiOnly);
              _snack(_gsiOnly ? '国土地理院の地図' : 'MIERUNEの地図（圏外は保存した地図）');
            },
            icon: const Icon(Icons.layers),
          ),
          IconButton(tooltip: '地図を保存', onPressed: _openSaveDialog, icon: const Icon(Icons.download_for_offline)),
          IconButton(tooltip: '設定', onPressed: _openSettings, icon: const Icon(Icons.settings)),
        ],
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(48),
          child: SizedBox(
            height: 48,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 8),
              children: [
                for (final e in _kinds.entries)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
                    child: FilterChip(
                      label: Text('${e.value[0]} ${e.value[1]}'),
                      selected: _sel.contains(e.key),
                      onSelected: (v) => setState(() => v ? _sel.add(e.key) : _sel.remove(e.key)),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
      body: _tileDir == null
          ? const Center(child: CircularProgressIndicator())
          : IndexedStack(index: _tab, children: [_mapView(), _listView()]),
      floatingActionButton: _tab == 0 && _tileDir != null
          ? FloatingActionButton(
              onPressed: () {
                if (_pos != null) {
                  _map.move(_pos!, 16);
                } else {
                  _locate();
                }
              },
              child: const Icon(Icons.my_location),
            )
          : null,
      bottomNavigationBar: NavigationBar(
        selectedIndex: _tab,
        onDestinationSelected: (i) => setState(() => _tab = i),
        destinations: const [
          NavigationDestination(icon: Icon(Icons.map), label: '地図'),
          NavigationDestination(icon: Icon(Icons.list), label: '近い順'),
        ],
      ),
    );
  }
}
