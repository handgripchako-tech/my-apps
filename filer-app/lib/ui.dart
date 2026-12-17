import 'package:flutter/material.dart';

// ---- ターミナル風の配色（音楽プレーヤーと同じ） ----
const String kMono = 'DotGothic16';
const Color kBg = Color(0xFF000000);
const Color kLine = Color(0xFFC8C8C8);
const Color kYellow = Color(0xFFFFE600);
const Color kCyan = Color(0xFF00E5E5);
const Color kGreen = Color(0xFF39FF39);
const Color kRed = Color(0xFFFF4040);
const Color kMagenta = Color(0xFFFF5CFF);
const Color kBlue = Color(0xFF5C8CFF);
const Color kBtn = Color(0xFFB4B4B4);
const Color kTxt = Color(0xFFF2F2F2);
const Color kMut = Color(0xFF9A9A9A);
const Color kSel = Color(0xFF16305A);
const Color kRule = Color(0xFF4A4A4A); // 細い区切り線
const Color kDirBlue = Color(0xFF5FA8FF); // ls のディレクトリ色
const Color kPrompt = Color(0xFF2FBF2F); // プロンプトの緑

/// 細い枠
BoxDecoration bevel({Color? fill, bool pressed = false, Color color = kRule}) {
  return BoxDecoration(
    color: fill,
    border: Border.all(color: pressed ? kPrompt : color, width: 1),
  );
}

/// 細い1本線の枠
class Frame98 extends StatelessWidget {
  const Frame98({super.key, required this.child, this.color = kRule, this.fill, this.padding = const EdgeInsets.all(8)});
  final Widget child;
  final Color color;
  final Color? fill;
  final EdgeInsets padding;
  @override
  Widget build(BuildContext context) {
    return Container(
      padding: padding,
      decoration: BoxDecoration(color: fill, border: Border.all(color: color, width: 1)),
      child: child,
    );
  }
}

/// ターミナル風の [ ボタン ]。押している間は反転する。高さは 44 以上
/// bg は「色の指定」（kBtn のままなら白）
class PcBtn extends StatefulWidget {
  const PcBtn(this.label,
      {super.key, this.onTap, this.bg = kBtn, this.fg = Colors.black, this.width, this.fontSize = 14});
  final String label;
  final VoidCallback? onTap;
  final Color bg;
  final Color fg;
  final double? width;
  final double fontSize;
  @override
  State<PcBtn> createState() => _PcBtnState();
}

class _PcBtnState extends State<PcBtn> {
  bool _down = false;
  @override
  Widget build(BuildContext context) {
    final on = widget.onTap != null;
    final accent = !on ? const Color(0xFF555555) : (widget.bg == kBtn ? kTxt : widget.bg);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: on ? (_) => setState(() => _down = true) : null,
      onTapCancel: on ? () => setState(() => _down = false) : null,
      onTapUp: on ? (_) => setState(() => _down = false) : null,
      onTap: widget.onTap,
      child: Container(
        width: widget.width,
        constraints: const BoxConstraints(minHeight: 44),
        padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 8),
        alignment: Alignment.center,
        color: _down ? accent : kBg,
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(widget.label.length <= 2 && widget.width != null ? widget.label : '[${widget.label}]',
              maxLines: 1,
              style: TextStyle(color: _down ? kBg : accent, fontSize: widget.fontSize + 1, fontFamily: kMono)),
        ),
      ),
    );
  }
}

/// ブロックで割合を見せるバー
class BlockBar extends StatelessWidget {
  const BlockBar(this.value, {super.key, this.color = kGreen, this.height = 10});
  final double value;
  final Color color;
  final double height;
  @override
  Widget build(BuildContext context) {
    const n = 16;
    final on = (value.clamp(0.0, 1.0) * n).round();
    return Row(
      children: List.generate(
        n,
        (i) => Expanded(
          child: Container(
            height: height,
            margin: const EdgeInsets.only(right: 2),
            color: i < on ? color : const Color(0xFF2A2A2A),
          ),
        ),
      ),
    );
  }
}

/// 画面上のタイトルバー（ターミナルのプロンプト風）
class PcBar extends StatelessWidget {
  const PcBar({super.key, required this.title, this.leading, this.actions = const <Widget>[], this.sub, this.height = 52});
  final Widget title;
  final Widget? leading;
  final List<Widget> actions;
  final Widget? sub;
  final double height;
  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: const BoxDecoration(color: kBg, border: Border(bottom: BorderSide(color: kRule, width: 1))),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            height: height,
            child: Row(
              children: [
                leading ?? const SizedBox(width: 12),
                Expanded(
                    child: DefaultTextStyle(
                  style: const TextStyle(color: kPrompt, fontSize: 17, fontFamily: kMono),
                  overflow: TextOverflow.ellipsis,
                  maxLines: 1,
                  child: Row(children: [const Text('\$ '), Flexible(child: title)]),
                )),
                ...actions,
              ],
            ),
          ),
          if (sub != null) sub!,
        ],
      ),
    );
  }
}

class BarIcon extends StatelessWidget {
  const BarIcon(this.icon, {super.key, this.onTap, this.color = kTxt});
  final String icon;
  final VoidCallback? onTap;
  final Color color;
  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      child: SizedBox(width: 48, height: 52, child: Center(child: Px(icon, color: color, size: 26))),
    );
  }
}

/// 文字のボタン（バーの上）
class BarLabel extends StatelessWidget {
  const BarLabel(this.label, {super.key, this.onTap});
  final String label;
  final VoidCallback? onTap;
  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      child: SizedBox(
        width: 48,
        height: 52,
        child: Center(child: Text(label, style: const TextStyle(color: kTxt, fontSize: 20))),
      ),
    );
  }
}

// ---------- ドット絵のアイコン（12x12 の升目。[x, y, 幅, 高さ, 濃さ] 濃さ 1 は薄い色） ----------
List<List<int>> _line(int x0, int y0, int x1, int y1, int w) {
  final out = <List<int>>[];
  final n = (x1 - x0).abs();
  for (var k = 0; k <= n; k++) {
    final x = x0 + (x1 >= x0 ? k : -k);
    final y = y0 + (y1 >= y0 ? k : -k);
    out.add([x, y, w, 1, 0]);
  }
  return out;
}

const List<List<int>> _ring = [
  [4, 0, 4, 1, 0], [2, 1, 2, 1, 0], [8, 1, 2, 1, 0], [1, 2, 1, 1, 0], [10, 2, 1, 1, 0],
  [0, 3, 1, 6, 0], [11, 3, 1, 6, 0], [1, 9, 1, 1, 0], [10, 9, 1, 1, 0], [2, 10, 2, 1, 0],
  [8, 10, 2, 1, 0], [4, 11, 4, 1, 0],
];

List<List<int>> _ops(String n) {
  switch (n) {
    case 'folder':
    case 'folder_open':
      return const [
        [1, 2, 4, 1, 0], [0, 3, 12, 1, 0], [0, 3, 1, 7, 0], [11, 3, 1, 7, 0], [0, 9, 12, 1, 0], [1, 4, 10, 5, 1],
      ];
    case 'insert_drive_file':
      return const [
        [2, 0, 7, 1, 0], [2, 0, 1, 11, 0], [8, 0, 1, 3, 0], [8, 2, 2, 1, 0], [9, 2, 1, 9, 0], [2, 10, 8, 1, 0],
        [3, 1, 5, 9, 1], [8, 3, 1, 7, 1],
      ];
    case 'description':
      return const [
        [2, 0, 7, 1, 0], [2, 0, 1, 11, 0], [8, 0, 1, 3, 0], [8, 2, 2, 1, 0], [9, 2, 1, 9, 0], [2, 10, 8, 1, 0],
        [4, 4, 4, 1, 0], [4, 6, 4, 1, 0], [4, 8, 3, 1, 0],
      ];
    case 'image':
      return const [
        [0, 1, 12, 1, 0], [0, 10, 12, 1, 0], [0, 1, 1, 10, 0], [11, 1, 1, 10, 0], [8, 3, 2, 2, 0],
        [3, 6, 2, 1, 0], [2, 7, 4, 1, 0], [1, 8, 6, 2, 0], [6, 8, 4, 2, 0],
      ];
    case 'music_note':
      return const [
        [5, 1, 1, 8, 0], [6, 1, 4, 2, 0], [8, 3, 2, 3, 0], [2, 8, 4, 3, 0], [3, 7, 2, 1, 0],
      ];
    case 'movie':
      return const [
        [0, 1, 12, 1, 0], [0, 10, 12, 1, 0], [0, 1, 1, 10, 0], [11, 1, 1, 10, 0],
        [4, 3, 1, 6, 0], [5, 4, 1, 4, 0], [6, 5, 1, 2, 0], [2, 3, 1, 1, 1], [2, 6, 1, 1, 1], [2, 8, 1, 1, 1],
        [9, 3, 1, 1, 1], [9, 6, 1, 1, 1], [9, 8, 1, 1, 1],
      ];
    case 'android':
      return const [
        [3, 1, 1, 1, 0], [8, 1, 1, 1, 0], [3, 2, 6, 3, 0], [4, 3, 1, 1, 1], [7, 3, 1, 1, 1],
        [2, 5, 8, 5, 0], [0, 5, 1, 4, 0], [11, 5, 1, 4, 0], [3, 10, 2, 2, 0], [7, 10, 2, 2, 0],
      ];
    case 'archive':
      return const [
        [1, 2, 10, 3, 0], [2, 5, 1, 6, 0], [9, 5, 1, 6, 0], [2, 10, 8, 1, 0], [3, 5, 6, 5, 1], [4, 6, 4, 1, 0],
      ];
    case 'article':
    case 'view_list':
      return const [
        [1, 1, 10, 1, 0], [1, 3, 10, 1, 0], [1, 5, 7, 1, 0], [1, 7, 10, 1, 0], [1, 9, 6, 1, 0],
      ];
    case 'phone':
      return const [
        [3, 0, 6, 1, 0], [3, 11, 6, 1, 0], [2, 1, 1, 10, 0], [9, 1, 1, 10, 0], [3, 2, 6, 7, 1], [5, 10, 2, 1, 0],
      ];
    case 'dns':
      return const [
        [1, 1, 10, 1, 0], [1, 4, 10, 1, 0], [1, 1, 1, 4, 0], [10, 1, 1, 4, 0], [8, 2, 2, 1, 0],
        [1, 6, 10, 1, 0], [1, 9, 10, 1, 0], [1, 6, 1, 4, 0], [10, 6, 1, 4, 0], [8, 7, 2, 1, 0],
        [2, 2, 3, 1, 1], [2, 7, 3, 1, 1], [5, 10, 2, 1, 0], [3, 11, 6, 1, 0],
      ];
    case 'sd_storage':
      return const [
        [0, 3, 12, 1, 0], [0, 8, 12, 1, 0], [0, 3, 1, 6, 0], [11, 3, 1, 6, 0], [1, 4, 10, 4, 1],
        [8, 6, 2, 1, 0], [2, 6, 4, 1, 0],
      ];
    case 'download':
      return const [
        [5, 1, 2, 6, 0], [3, 6, 6, 1, 0], [4, 7, 4, 1, 0], [5, 8, 2, 1, 0], [1, 10, 10, 1, 0], [1, 9, 1, 2, 0],
        [10, 9, 1, 2, 0],
      ];
    case 'pie_chart':
      return const [
        [6, 1, 2, 1, 0], [3, 2, 2, 1, 0], [6, 2, 4, 1, 0], [2, 3, 3, 1, 0], [6, 3, 5, 1, 0], [1, 4, 4, 1, 0],
        [6, 4, 5, 1, 0], [0, 5, 5, 1, 0], [0, 6, 11, 1, 0], [0, 7, 11, 1, 0], [1, 8, 9, 1, 0], [2, 9, 7, 1, 0],
        [4, 10, 3, 1, 0],
      ];
    case 'schedule':
      return [..._ring, const [6, 3, 1, 4, 0], const [6, 6, 3, 1, 0]];
    case 'refresh':
      return const [
        [3, 1, 6, 1, 0], [2, 2, 2, 1, 0], [7, 2, 2, 1, 0], [10, 2, 1, 1, 0], [1, 3, 2, 1, 0], [8, 3, 3, 1, 0],
        [0, 4, 2, 1, 0], [7, 4, 4, 1, 0], [0, 5, 2, 1, 0], [0, 6, 2, 1, 0], [0, 7, 2, 1, 0], [9, 7, 2, 1, 0],
        [1, 8, 2, 1, 0], [9, 8, 2, 1, 0], [2, 9, 2, 1, 0], [8, 9, 2, 1, 0], [3, 10, 6, 1, 0],
      ];
    case 'home':
      return const [
        [5, 0, 2, 1, 0], [4, 1, 4, 1, 0], [3, 2, 6, 1, 0], [2, 3, 8, 1, 0], [1, 4, 10, 1, 0], [0, 5, 12, 1, 0],
        [2, 6, 8, 2, 0], [2, 8, 3, 4, 0], [7, 8, 3, 4, 0],
      ];
    case 'arrow_back':
      return const [
        [2, 5, 1, 2, 0], [3, 4, 1, 4, 0], [4, 3, 1, 6, 0], [5, 2, 1, 8, 0], [6, 5, 5, 2, 0],
      ];
    case 'delete':
      return const [
        [4, 0, 4, 1, 0], [1, 1, 10, 2, 0], [2, 4, 1, 7, 0], [9, 4, 1, 7, 0], [2, 11, 8, 1, 0], [4, 5, 1, 5, 1],
        [7, 5, 1, 5, 1],
      ];
    case 'search':
      return const [
        [2, 0, 4, 1, 0], [1, 1, 1, 1, 0], [6, 1, 1, 1, 0], [0, 2, 1, 4, 0], [7, 2, 1, 4, 0], [1, 6, 1, 1, 0],
        [6, 6, 1, 1, 0], [2, 7, 4, 1, 0], [7, 7, 2, 2, 0], [9, 9, 3, 3, 0],
      ];
    case 'push_pin':
      return const [
        [3, 0, 6, 1, 0], [4, 1, 4, 3, 0], [2, 4, 8, 1, 0], [5, 5, 2, 6, 0],
      ];
    case 'push_pin_outlined':
      return const [
        [3, 0, 6, 1, 0], [3, 1, 1, 3, 0], [8, 1, 1, 3, 0], [2, 4, 8, 1, 0], [5, 5, 2, 6, 0],
      ];
    case 'more_vert':
      return const [
        [5, 1, 2, 2, 0], [5, 5, 2, 2, 0], [5, 9, 2, 2, 0],
      ];
    case 'close':
      return [..._line(1, 1, 10, 10, 2), ..._line(10, 1, 1, 10, 2)];
    case 'check':
      return const [
        [1, 6, 2, 2, 0], [3, 8, 2, 2, 0], [5, 6, 2, 2, 0], [7, 4, 2, 2, 0], [9, 2, 2, 2, 0],
      ];
    case 'select_all':
      return const [
        [1, 1, 10, 1, 0], [1, 10, 10, 1, 0], [1, 1, 1, 10, 0], [10, 1, 1, 10, 0], [3, 3, 6, 6, 1],
      ];
    case 'settings':
      return const [
        [4, 0, 4, 2, 0], [4, 10, 4, 2, 0], [0, 4, 2, 4, 0], [10, 4, 2, 4, 0], [2, 2, 2, 2, 0], [8, 2, 2, 2, 0],
        [2, 8, 2, 2, 0], [8, 8, 2, 2, 0], [3, 3, 6, 1, 0], [3, 8, 6, 1, 0], [3, 3, 1, 6, 0], [8, 3, 1, 6, 0],
        [4, 4, 4, 4, 1],
      ];
    case 'tab':
      return const [
        [3, 0, 9, 1, 0], [11, 0, 1, 7, 0], [3, 0, 1, 3, 0], [0, 3, 9, 1, 0], [0, 3, 1, 8, 0], [8, 3, 1, 8, 0],
        [0, 10, 9, 1, 0],
      ];
  }
  return const [
    [0, 0, 12, 1, 0], [0, 11, 12, 1, 0], [0, 0, 1, 12, 0], [11, 0, 1, 12, 0],
  ];
}

class Px extends StatelessWidget {
  const Px(this.name, {super.key, this.size = 24, this.color = kTxt});
  final String name;
  final double size;
  final Color color;
  @override
  Widget build(BuildContext context) {
    return SizedBox(width: size, height: size, child: CustomPaint(painter: _PxPainter(name, color)));
  }
}

class _PxPainter extends CustomPainter {
  _PxPainter(this.name, this.color);
  final String name;
  final Color color;
  @override
  void paint(Canvas canvas, Size size) {
    final u = size.width / 12;
    final p1 = Paint()
      ..color = color
      ..isAntiAlias = false;
    final p2 = Paint()
      ..color = color.withAlpha(105)
      ..isAntiAlias = false;
    for (final o in _ops(name)) {
      final r = Rect.fromLTRB(
        (o[0] * u).floorToDouble(),
        (o[1] * u).floorToDouble(),
        ((o[0] + o[2]) * u).ceilToDouble(),
        ((o[1] + o[3]) * u).ceilToDouble(),
      );
      canvas.drawRect(r, o[4] == 1 ? p2 : p1);
    }
  }

  @override
  bool shouldRepaint(covariant _PxPainter old) => old.name != name || old.color != color;
}

Widget pcDialog(BuildContext c, String title, Widget body, List<Widget> actions) {
  return Dialog(
    backgroundColor: kBg,
    insetPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 24),
    shape: const RoundedRectangleBorder(),
    child: Frame98(
      fill: kBg,
      padding: const EdgeInsets.all(12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: kRule, width: 1))),
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
            child: Text('\$ $title', style: const TextStyle(color: kPrompt, fontSize: 16)),
          ),
          const SizedBox(height: 12),
          Flexible(child: SingleChildScrollView(child: body)),
          const SizedBox(height: 14),
          Row(
            children: [
              for (int i = 0; i < actions.length; i++) ...[
                if (i > 0) const SizedBox(width: 10),
                Expanded(child: actions[i]),
              ]
            ],
          ),
        ],
      ),
    ),
  );
}

Future<bool> pcConfirm(BuildContext c, String title, String msg, {String ok = 'OK', bool danger = false}) async {
  final r = await showDialog<bool>(
    context: c,
    builder: (ctx) => pcDialog(
      ctx,
      title,
      Text(msg, style: const TextStyle(color: kTxt, fontSize: 15, height: 1.4)),
      [
        PcBtn('やめる', onTap: () => Navigator.pop(ctx, false)),
        PcBtn(ok, bg: danger ? kRed : kYellow, onTap: () => Navigator.pop(ctx, true)),
      ],
    ),
  );
  return r == true;
}

Future<void> pcAlert(BuildContext c, String title, String msg) async {
  await showDialog<void>(
    context: c,
    builder: (ctx) => pcDialog(
      ctx,
      title,
      Text(msg, style: const TextStyle(color: kTxt, fontSize: 15, height: 1.4)),
      [PcBtn('OK', bg: kYellow, onTap: () => Navigator.pop(ctx))],
    ),
  );
}

Future<String?> pcPrompt(BuildContext c, String title, {String initial = '', String hint = '', String ok = 'OK'}) async {
  final ctl = TextEditingController(text: initial);
  ctl.selection = TextSelection(baseOffset: 0, extentOffset: _stemLen(initial));
  final r = await showDialog<String>(
    context: c,
    builder: (ctx) => pcDialog(
      ctx,
      title,
      TextField(
        controller: ctl,
        autofocus: true,
        style: const TextStyle(color: kTxt, fontSize: 16, fontFamily: kMono),
        cursorColor: kCyan,
        decoration: InputDecoration(
          hintText: hint,
          hintStyle: const TextStyle(color: kMut),
          enabledBorder: const UnderlineInputBorder(borderSide: BorderSide(color: kLine, width: 2)),
          focusedBorder: const UnderlineInputBorder(borderSide: BorderSide(color: kCyan, width: 2)),
        ),
        onSubmitted: (v) => Navigator.pop(ctx, v),
      ),
      [
        PcBtn('やめる', onTap: () => Navigator.pop(ctx)),
        PcBtn(ok, bg: kYellow, onTap: () => Navigator.pop(ctx, ctl.text)),
      ],
    ),
  );
  return r;
}

// 名前変更のとき、拡張子の手前までを選んだ状態にする
int _stemLen(String s) {
  final i = s.lastIndexOf('.');
  return i > 0 ? i : s.length;
}

void pcToast(BuildContext c, String msg) {
  final m = ScaffoldMessenger.of(c);
  m.hideCurrentSnackBar();
  m.showSnackBar(SnackBar(
    content: Text(msg, style: const TextStyle(fontFamily: kMono, color: kTxt, fontSize: 14)),
    backgroundColor: const Color(0xFF262626),
    duration: const Duration(seconds: 3),
    shape: const RoundedRectangleBorder(),
  ));
}

/// 選ぶメニュー（長いリスト向け。大きな行）
Future<T?> pcPick<T>(BuildContext c, String title, List<MapEntry<String, T>> items) {
  return showDialog<T>(
    context: c,
    builder: (ctx) => pcDialog(
      ctx,
      title,
      Column(
        children: [
          for (final it in items)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: SizedBox(width: double.infinity, child: PcBtn(it.key, onTap: () => Navigator.pop(ctx, it.value))),
            ),
        ],
      ),
      [PcBtn('閉じる', onTap: () => Navigator.pop(ctx))],
    ),
  );
}
