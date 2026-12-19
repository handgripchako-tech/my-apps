import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

import 'fs.dart';
import 'pc98/diskfs.dart';
import 'sjis.dart';
import 'ui.dart';

/// 文字コードを自動で判定して文字にする（UTF-8 / UTF-16 / Shift_JIS）
String decodeText(List<int> b) {
  if (b.length >= 3 && b[0] == 0xEF && b[1] == 0xBB && b[2] == 0xBF) {
    return utf8.decode(b.sublist(3), allowMalformed: true);
  }
  if (b.length >= 2 && ((b[0] == 0xFF && b[1] == 0xFE) || (b[0] == 0xFE && b[1] == 0xFF))) {
    final le = b[0] == 0xFF;
    final u = <int>[];
    for (var i = 2; i + 1 < b.length; i += 2) {
      u.add(le ? (b[i] | (b[i + 1] << 8)) : ((b[i] << 8) | b[i + 1]));
    }
    return String.fromCharCodes(u);
  }
  // 途中で切れた最後の1文字は無視して、厳密にUTF-8として読めるか試す
  for (var cut = 0; cut <= 3 && cut < b.length; cut++) {
    try {
      return utf8.decode(b.sublist(0, b.length - cut));
    } on FormatException {
      continue;
    }
  }
  // UTF-8 でなければ Shift_JIS（Windows日本語のテキスト）とみなす
  return sjisDecode(b);
}

/// 画像ビューア（左右にスワイプで前後の画像へ）
class ImageViewerPage extends StatefulWidget {
  const ImageViewerPage({super.key, required this.fs, required this.items, required this.index});
  final Fs fs;
  final List<FEntry> items;
  final int index;
  @override
  State<ImageViewerPage> createState() => _ImageViewerPageState();
}

class _ImageViewerPageState extends State<ImageViewerPage> {
  late final PageController _pc = PageController(initialPage: widget.index);
  late int _cur = widget.index;

  @override
  void dispose() {
    _pc.dispose();
    super.dispose();
  }

  Widget _img(FEntry e) {
    Widget w;
    final fs = widget.fs;
    if (fs is DiskFs) {
      Uint8List? b;
      try {
        b = fs.readFile(e.path);
      } catch (_) {}
      w = b == null
          ? const Center(child: Text('表示できません', style: TextStyle(color: kRed, fontSize: 16)))
          : Image.memory(
              b,
              fit: BoxFit.contain,
              filterQuality: FilterQuality.none,
              errorBuilder: (c, err, st) =>
                  const Center(child: Text('この形式は画像として表示できません', style: TextStyle(color: kRed, fontSize: 16))),
            );
    } else if (fs is ServerFs) {
      w = Image.network(
        fs.urlFor(e.path),
        headers: fs.headers,
        fit: BoxFit.contain,
        loadingBuilder: (c, child, p) => p == null
            ? child
            : const Center(child: Text('読み込み中…', style: TextStyle(color: kMut, fontSize: 16))),
        errorBuilder: (c, err, st) => const Center(child: Text('表示できません', style: TextStyle(color: kRed, fontSize: 16))),
      );
    } else {
      w = Image.file(
        File(e.path),
        fit: BoxFit.contain,
        errorBuilder: (c, err, st) => const Center(child: Text('表示できません', style: TextStyle(color: kRed, fontSize: 16))),
      );
    }
    return InteractiveViewer(minScale: 1, maxScale: 6, child: Center(child: w));
  }

  @override
  Widget build(BuildContext context) {
    final cur = widget.items[_cur];
    return Scaffold(
      backgroundColor: kBg,
      body: SafeArea(
        child: Column(
          children: [
            PcBar(
              leading: BarIcon('arrow_back', onTap: () => Navigator.pop(context)),
              title: Text(cur.name),
              actions: [
                Padding(
                  padding: const EdgeInsets.only(right: 12),
                  child: Text('${_cur + 1}/${widget.items.length}',
                      style: const TextStyle(color: kMut, fontSize: 15)),
                ),
              ],
            ),
            Expanded(
              child: PageView.builder(
                controller: _pc,
                itemCount: widget.items.length,
                onPageChanged: (i) => setState(() => _cur = i),
                itemBuilder: (c, i) => _img(widget.items[i]),
              ),
            ),
            Container(
              width: double.infinity,
              color: const Color(0xFF111111),
              padding: const EdgeInsets.all(8),
              child: Text('${fmtSize(cur.size)}   ${fmtDate(cur.mtime)}',
                  style: const TextStyle(color: kMut, fontSize: 13)),
            ),
          ],
        ),
      ),
    );
  }
}

/// テキストビューア（2MBまで）
class TextViewerPage extends StatefulWidget {
  const TextViewerPage({super.key, required this.fs, required this.entry});
  final Fs fs;
  final FEntry entry;
  @override
  State<TextViewerPage> createState() => _TextViewerPageState();
}

class _TextViewerPageState extends State<TextViewerPage> {
  String? _text;
  String? _err;
  double _fs = 14;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      List<int> bytes;
      final fs = widget.fs;
      if (fs is DiskFs) {
        bytes = fs.readFile(widget.entry.path);
      } else if (fs is ServerFs) {
        final r = await http.get(Uri.parse(fs.urlFor(widget.entry.path)), headers: fs.headers).timeout(const Duration(seconds: 20));
        if (r.statusCode != 200) throw FsError('読み込めません (${r.statusCode})');
        bytes = r.bodyBytes;
      } else {
        bytes = await File(widget.entry.path).readAsBytes();
      }
      if (bytes.length > 2 * 1024 * 1024) bytes = bytes.sublist(0, 2 * 1024 * 1024);
      final t = decodeText(bytes);
      if (mounted) setState(() => _text = t);
    } catch (e) {
      if (mounted) setState(() => _err = '$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: kBg,
      body: SafeArea(
        child: Column(
          children: [
            PcBar(
              leading: BarIcon('arrow_back', onTap: () => Navigator.pop(context)),
              title: Text(widget.entry.name),
              actions: [
                BarLabel('小', onTap: () => setState(() => _fs = (_fs - 2).clamp(9.0, 30.0).toDouble())),
                BarLabel('大', onTap: () => setState(() => _fs = (_fs + 2).clamp(9.0, 30.0).toDouble())),
              ],
            ),
            Expanded(
              child: _err != null
                  ? Center(child: Text(_err!, style: const TextStyle(color: kRed, fontSize: 15)))
                  : _text == null
                      ? const Center(child: Text('読み込み中…', style: TextStyle(color: kMut, fontSize: 16)))
                      : Scrollbar(
                          child: SingleChildScrollView(
                            padding: const EdgeInsets.all(10),
                            child: SelectableText(_text!,
                                style: TextStyle(color: kTxt, fontSize: _fs, height: 1.35, fontFamily: kMono)),
                          ),
                        ),
            ),
          ],
        ),
      ),
    );
  }
}
